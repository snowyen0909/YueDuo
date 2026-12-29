package com.yueduo.reader.play

import androidx.annotation.OptIn
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.media3.common.*
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.extractor.DefaultExtractorsFactory
import com.yueduo.reader.App
import com.yueduo.reader.AppState
import com.yueduo.reader.core.*
import com.yueduo.reader.ui.Toast
import kotlinx.coroutines.*
import java.io.File
import java.util.UUID

/** 有聲書（類型 1）和影片（類型 4）共用的播放器 */
@OptIn(UnstableApi::class)
class MediaModel(b: Book) : NowPlaying.Owner {
  var book by mutableStateOf(b); private set
  var chapters by mutableStateOf<List<Chapter>>(emptyList()); private set
  var index by mutableIntStateOf(b.durChapterIndex); private set
  var loading by mutableStateOf(true); private set
  var error by mutableStateOf<String?>(null); private set
  var playing by mutableStateOf(false); private set
  var buffering by mutableStateOf(false); private set
  /** 秒 */
  var position by mutableDoubleStateOf(0.0); private set
  var duration by mutableDoubleStateOf(0.0); private set
  /** 串流失敗改成先下載時的進度 */
  var download by mutableStateOf<Double?>(null); private set
  var speed by mutableFloatStateOf(1f); private set
  /** 畫面的寬高比 */
  var aspect by mutableFloatStateOf(16f / 9); private set
  /** 全螢幕播放中 */
  var full by mutableStateOf(false)
  val video = b.type == 4
  var detail = ""; private set
  private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
  private val requests = OkHttpDataSource.Factory(Http.follow)
  val player: ExoPlayer = ExoPlayer.Builder(App.me)
    .setMediaSourceFactory(DefaultMediaSourceFactory(DefaultDataSource.Factory(App.me, requests), DefaultExtractorsFactory().setConstantBitrateSeekingEnabled(true)))
    .setAudioAttributes(AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(if (video) C.AUDIO_CONTENT_TYPE_MOVIE else C.AUDIO_CONTENT_TYPE_SPEECH).build(), true)
    .setHandleAudioBecomingNoisy(true).setWakeMode(C.WAKE_MODE_NETWORK).build()
  private val lock = App.me.getSystemService(android.os.PowerManager::class.java).newWakeLock(android.os.PowerManager.PARTIAL_WAKE_LOCK, "yueduo:media").apply { setReferenceCounted(false) }
  private var work = 0
  private var closed = false
  /** 還沒跳到上次的位置前不存進度 */
  private var saving = false
  private var saved = -1
  private var temp: File? = null
  private var preparing: CompletableDeferred<Unit>? = null
  private var job: Job? = null

  init {
    NowPlaying.take(this)
    ReadingStats.start(b)
    player.addListener(object : Player.Listener {
      override fun onIsPlayingChanged(on: Boolean) {}
      override fun onPlayWhenReadyChanged(on: Boolean, reason: Int) = state()
      override fun onPlaybackStateChanged(s: Int) {
        buffering = s == Player.STATE_BUFFERING
        if (s == Player.STATE_READY) { preparing?.complete(Unit); length() }
        if (s == Player.STATE_ENDED && saving) ended() else state()
      }
      override fun onPlayerError(e: PlaybackException) {
        val p = preparing
        if (p != null && p.isActive) p.completeExceptionally(e) else { log("播放中錯誤：${why(e)}"); error = friendly(e); state() }
      }
      override fun onVideoSizeChanged(v: VideoSize) { if (v.width > 0 && v.height > 0) aspect = v.width * v.pixelWidthHeightRatio / v.height }
    })
    scope.launch { begin() }
    scope.launch {
      var n = 0
      while (true) { delay(250); tick(); if (++n % 60 == 0) ReadingStats.tick() }
    }
  }
  private val source get() = AppState.source(book.origin)
  private fun log(s: String) { detail += s + "\n"; Log.add((if (video) "影片：" else "聽書：") + s) }
  private fun length() { player.duration.let { if (it != C.TIME_UNSET && it > 0) duration = it / 1000.0 } }
  private fun state() {
    if (closed) return
    val on = player.playWhenReady && player.playbackState != Player.STATE_IDLE && player.playbackState != Player.STATE_ENDED
    if (on != playing) { playing = on; ReadingStats.tick(); ReadingStats.playing = on; if (!on) save() }
    now()
  }

  private suspend fun begin() {
    val b = book
    val l = try {
      withContext(Dispatchers.IO) { ChapterStore.loadToc(b) } ?: run {
        AppState.ready.await()
        val (n, c) = BookLoader.update(b, source, ScriptWorker.reader)
        withContext(Dispatchers.IO) { ChapterStore.saveToc(b, c) }
        book = book.copy(tocUrl = n.tocUrl)
        c
      }
    } catch (e: CancellationException) { throw e } catch (e: Exception) { error = e.say; loading = false; return }
    AppState.ready.await()
    chapters = l
    play(index.coerceIn(0, l.size - 1), true)
  }

  // MARK: 播放一章

  fun play(i: Int, resume: Boolean = false) {
    if (i !in chapters.indices || closed) return
    if (!resume) save()
    val at = if (resume) book.durChapterPos / 1000.0 else 0.0
    val me = ++work
    job?.cancel()
    saving = false
    saved = -1
    index = i
    loading = true
    error = null
    download = null
    position = at
    duration = 0.0
    detail = ""
    player.stop()
    player.clearMediaItems()
    drop()
    val b = book
    val l = chapters
    log("第 ${i + 1} ${if (video) "集" else "章"}：${l[i].title}")
    now(true)
    // 關著螢幕換章時，抓網址這段也要醒著
    lock.acquire(180_000)
    job = scope.launch {
      try {
        val f = MediaUrl.load(b, source, l, i, ::log)
        val local = open(f.url, f.headers)
        length()
        var to = at
        if (to > 0 && duration > 5 && to >= duration - 2) to = duration - 3
        if (to > 0) player.seekTo((to * 1000).toLong())
        saving = true
        position = to
        save(to)
        player.setPlaybackSpeed(speed)
        player.play()
        if (!video && !local) fix(f.url, f.headers, me)
      } catch (e: CancellationException) { throw e } catch (e: Exception) { log("錯誤：${why(e)}"); error = friendly(e) }
      loading = false
      download = null
      if (lock.isHeld) lock.release()
      state()
    }
  }

  /** 依序換標頭試；有聲書都不行就整個下載再播。回傳是不是播本機檔 */
  private suspend fun open(link: String, head: Map<String, String>): Boolean {
    var u = link
    var h = head
    var kind = ""
    if (!video) {
      val p = probe(u, h)
      p.file?.let { temp = it; ready(android.net.Uri.fromFile(it).toString(), emptyMap(), "", 25); return true }
      u = p.url; h = p.headers; kind = p.kind
    }
    val full = agent(h.filterKeys { it.lowercase() !in setOf("accept", "accept-encoding", "host") })
    val plain = full.filterKeys { it.lowercase() !in setOf("referer", "origin") }
    var last: Exception = AppError("無法播放")
    for ((n, x) in listOf("書源標頭" to full, "不帶 Referer" to plain, "直接連線" to emptyMap())) {
      if (n == "不帶 Referer" && plain.size == full.size) continue
      try { ready(u, x, kind, if (video) 35 else 25); log("$n：成功"); return false } catch (e: CancellationException) { throw e } catch (e: Exception) { last = e; log("$n：失敗 ${why(e)}") }
    }
    if (video) throw last
    log("改成下載後播放")
    download = 0.0
    val f = fetch(u, h)
    temp = f
    ready(android.net.Uri.fromFile(f).toString(), emptyMap(), "", 25)
    return true
  }
  private fun agent(h: Map<String, String>) = if (h.keys.any { it.equals("user-agent", true) }) h else h + ("User-Agent" to Http.userAgent)

  private class Probe(val url: String, val headers: Map<String, String>, val kind: String = "", /** 只有 IPv4 拿得到，已經下載好的檔案 */ val file: File? = null)
  /** 先用普通的 GET 看開頭一小段：認格式，也找出伺服器肯給的連線方式。
   *  剛產生的音檔會先回 404／5xx，等一下再試；中途重新向書源要一次網址 */
  private suspend fun probe(link: String, head: Map<String, String>): Probe {
    var u = link
    var h = head
    var last = ""
    for (n in 0..6) {
      if (n > 0) { log("音訊還沒準備好（$last），重試 $n/6"); delay(3000) }
      if (n == 2 || n == 4) try { MediaUrl.load(book, source, chapters, index) {}.let { log(if (it.url == u) "重新要網址：一樣" else "重新要網址：${it.url}"); u = it.url; h = it.headers } } catch (e: CancellationException) { throw e } catch (_: Exception) {}
      for ((name, x) in listOf("書源標頭" to agent(h), "不帶標頭" to emptyMap())) {
        if (name != "書源標頭" && n >= 2) continue
        try {
          val r = Http.head(u, x)
          if (r.code < 400) return Probe(u, x, if (String(r.data, Charsets.ISO_8859_1).trimStart().startsWith("#EXTM3U")) "m3u8" else "")
          last = "HTTP ${r.code}"
          if (n < 2) log("$name：$last　${r.note}")
        } catch (e: CancellationException) { throw e } catch (e: Exception) { last = e.say; log("$name：$last") }
      }
      if (n == 0 || n == 2 || n == 6) {
        val f = File(App.me.cacheDir, "audio-${UUID.randomUUID()}")
        try {
          val c = Http.download(u, agent(h), f, Http.v4) { p -> scope.launch { download = p } }
          log("IPv4：HTTP $c")
          if (c < 300) return Probe(u, h, file = f)
          last = "HTTP $c"
        } catch (e: CancellationException) { f.delete(); throw e } catch (e: Exception) { log("IPv4：${e.say}") }
        f.delete()
        download = null
      }
    }
    throw AppError("音訊伺服器不給這支手機檔案（$last），換過標頭、IPv4 和新網址都一樣。可以切換 Wi-Fi／行動網路，或在書源裡換一個音色或來源。")
  }
  private suspend fun fetch(u: String, h: Map<String, String>): File {
    val f = File(App.me.cacheDir, "audio-${UUID.randomUUID()}")
    try { val c = Http.download(u, agent(h), f) { p -> scope.launch { if (download != null) download = p } }; if (c >= 400) throw AppError("HTTP $c"); return f } catch (e: Exception) { f.delete(); throw e }
  }
  private suspend fun ready(u: String, h: Map<String, String>, kind: String, seconds: Int) {
    val d = CompletableDeferred<Unit>()
    preparing = d
    requests.setDefaultRequestProperties(h)
    player.playWhenReady = false
    player.setMediaItem(MediaItem.Builder().setUri(u).apply { if (kind == "m3u8" || ".m3u8" in u) setMimeType(MimeTypes.APPLICATION_M3U8) else if (".mpd" in u) setMimeType(MimeTypes.APPLICATION_MPD) }.build())
    player.prepare()
    try { if (withTimeoutOrNull(seconds * 1000L) { d.await(); true } == null) throw AppError("連線逾時") } finally { preparing = null }
  }

  /** 伺服器沒給總長度時進度條不能拖：背景下載完換成本機檔 */
  private fun fix(u: String, h: Map<String, String>, me: Int) {
    scope.launch {
      delay(2500)
      length()
      if (me != work || closed || duration > 0) return@launch
      log("串流沒有總時長，下載完再換成本機檔")
      val f = try { fetch(u, h) } catch (e: CancellationException) { throw e } catch (_: Exception) { return@launch }
      if (me != work || closed || duration > 0) { f.delete(); return@launch }
      val was = playing
      temp = f
      saving = false
      try { ready(android.net.Uri.fromFile(f).toString(), emptyMap(), "", 25) } catch (e: CancellationException) { throw e } catch (_: Exception) { return@launch }
      length()
      player.seekTo((position * 1000).toLong())
      saving = true
      if (was) player.play()
    }
  }
  private fun drop() { temp?.delete(); temp = null }

  private fun why(e: Throwable): String = generateSequence(e) { it.cause }.take(4).map { it.say }.distinct().joinToString("／")
  private fun friendly(e: Exception): String {
    val s = why(e)
    if ("403" in s) return "伺服器拒絕存取（HTTP 403），可能是來源站限制地區或 VPN。可以切換網路，或換源。"
    if ("404" in s) return "找不到檔案，連結可能已失效。按播放會重新取得網址再試。"
    if ("Unable to resolve host" in s) return "沒有網路連線，或這個網站連不上"
    return if (e is PlaybackException) "播不出來（${e.errorCodeName}）" else e.say
  }

  // MARK: 控制

  private fun ended() { ReadingStats.chapter(); if (index + 1 < chapters.size) play(index + 1) else { save(duration); state() } }
  fun toggle() { if (error != null) play(index, true) else if (playing) player.pause() else play() }
  override fun play() { if (player.playbackState == Player.STATE_ENDED) player.seekTo(0); if (player.mediaItemCount > 0) player.play() }
  override fun pause() = player.pause()
  override fun next() = play(index + 1)
  override fun previous() = play(index - 1)
  override fun seek(ms: Long) = to(ms / 1000.0)
  fun to(s: Double) {
    val t = if (duration > 0) s.coerceIn(0.0, duration) else maxOf(s, 0.0)
    position = t
    player.seekTo((t * 1000).toLong())
    save(t)
    now()
  }
  fun skip(d: Int) = to(position + d)
  fun rate(v: Float) { speed = v; player.setPlaybackSpeed(v); now() }
  /** 長按兩倍速 */
  fun hold(on: Boolean) { player.setPlaybackSpeed(if (on) 2f else speed) }

  private fun tick() {
    if (!saving || !playing) return
    if (duration <= 0) length()
    position = player.currentPosition / 1000.0
    val k = position.toInt()
    if (k != saved && k % 3 == 0) { saved = k; save() }
  }
  private fun save(s: Double? = null) {
    if (!saving) return
    val c = chapters.getOrNull(index) ?: return
    book = book.copy(durChapterIndex = index, durChapterTitle = c.title, durChapterPos = ((s ?: position) * 1000).toInt(), totalChapters = chapters.size, lastReadTime = System.currentTimeMillis())
    AppState.saveProgress(book)
  }
  fun change(p: Book) {
    loading = true
    save()
    player.pause()
    scope.launch {
      try {
        val old = book
        val (n, l) = ChangeSource.move(old, p, AppState.source(p.origin))
        AppState.replace(old, n)
        book = n
        chapters = l
        Toast.show("已換到「${n.originName}」")
        saving = false
        play(n.durChapterIndex)
      } catch (e: CancellationException) { throw e } catch (e: Exception) { loading = false; Toast.show("換源失敗：${e.say}") }
    }
  }
  /** 影片在背景時暫停，聽書繼續 */
  fun background() { save(); if (video) player.pause() }
  override fun stop() { if (!closed) { player.pause(); NowPlaying.clear(this) } }
  fun close() {
    if (closed) return
    save()
    closed = true
    work++
    scope.cancel()
    if (lock.isHeld) lock.release()
    player.release()
    drop()
    ReadingStats.playing = false
    ReadingStats.stop()
    NowPlaying.clear(this)
  }
  private fun now(wait: Boolean = false) {
    if (video || closed) return
    val c = chapters.getOrNull(index) ?: return
    if (playing || wait) NowPlaying.take(this)
    NowPlaying.show(this, NowPlaying.Info(book, c.title, playing || wait, (position * 1000).toLong(), (duration * 1000).toLong(), speed))
  }
}
