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
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.BaseAudioProcessor
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.audio.DefaultAudioSink
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.extractor.DefaultExtractorsFactory
import com.yueduo.reader.App
import com.yueduo.reader.AppState
import com.yueduo.reader.core.*
import com.yueduo.reader.ui.Toast
import kotlinx.coroutines.*
import java.io.File
import java.util.UUID

/** 播放時在輸出前放大音量，大聲處自動壓住 */
@OptIn(UnstableApi::class)
class BoostProcessor : BaseAudioProcessor() {
  @Volatile var gain = Prefs.num("mediaBoost").toFloat().coerceIn(1f, 3f)
  private val live = Loudness.Live()
  /** 測試用：處理過幾段 */
  var runs = 0
  override fun onConfigure(f: AudioProcessor.AudioFormat) = if (f.encoding == C.ENCODING_PCM_16BIT) f else throw AudioProcessor.UnhandledAudioFormatException(f)
  override fun queueInput(b: java.nio.ByteBuffer) {
    val n = b.remaining() / 2
    if (n == 0) return
    val s = ShortArray(n)
    b.asShortBuffer().get(s)
    b.position(b.limit())
    runs++
    live.run(s, n, inputAudioFormat.channelCount, inputAudioFormat.sampleRate, gain)
    replaceOutputBuffer(n * 2).also { o -> o.asShortBuffer().put(s); o.position(o.position() + n * 2); o.flip() }
  }
}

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
  /** 一台播放器和它自己的連線標頭；短劇換集時整台換掉 */
  inner class Deck {
    val requests = OkHttpDataSource.Factory(Http.follow)
    val loud = BoostProcessor()
    val player: ExoPlayer = ExoPlayer.Builder(App.me, object : DefaultRenderersFactory(App.me) {
      override fun buildAudioSink(c: android.content.Context, float: Boolean, params: Boolean) = DefaultAudioSink.Builder(c).setEnableFloatOutput(float).setEnableAudioTrackPlaybackParams(params).setAudioProcessors(arrayOf(loud)).build()
    }).setMediaSourceFactory(DefaultMediaSourceFactory(DefaultDataSource.Factory(App.me, requests), DefaultExtractorsFactory().setConstantBitrateSeekingEnabled(true)))
      .setAudioAttributes(AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(if (video) C.AUDIO_CONTENT_TYPE_MOVIE else C.AUDIO_CONTENT_TYPE_SPEECH).build(), true)
      .setHandleAudioBecomingNoisy(true).setWakeMode(C.WAKE_MODE_NETWORK).build()
    init { player.addListener(Ear(this)) }
  }
  var deck by mutableStateOf(Deck()); private set
  val player get() = deck.player
  private val requests get() = deck.requests
  /** 短劇模式：直式、上下滑換集 */
  var short by mutableStateOf(false); private set
  private var picked = false
  val portrait get() = aspect < 1
  /** 先準備好的下一集，和剛滑走的那一集（等動畫走完再收） */
  class Ahead(val index: Int, val deck: Deck, val time: Long = System.currentTimeMillis())
  var ahead by mutableStateOf<Ahead?>(null); private set
  var behind by mutableStateOf<Ahead?>(null); private set
  val web get() = book.origin == WebVideo.ORIGIN
  private val lock = App.me.getSystemService(android.os.PowerManager::class.java).newWakeLock(android.os.PowerManager.PARTIAL_WAKE_LOCK, "yueduo:media").apply { setReferenceCounted(false) }
  private var work = 0
  private var closed = false
  /** 播起來過 */
  var started = false; private set
  /** 播放頁開著；沒開的時候進度少存一點、不搶書架第一個位置 */
  var onPage = true
    set(v) { if (v != field) { field = v; save() } }
  var sleepAt by mutableStateOf<Long?>(null); private set
  var sleepAtEnd by mutableStateOf(false); private set
  private var sleepJob: Job? = null
  /** 定時停在一集的結尾：再按播放就接下一集 */
  private var nextUp = false
  /** 還沒跳到上次的位置前不存進度 */
  private var saving = false
  private var saved = -1
  private var temp: File? = null
  private var preparing: CompletableDeferred<Unit>? = null
  private var job: Job? = null

  init {
    // 看影片時有聲書先暫停，膠囊留著
    if (video) AudioHub.model?.let { it.player.pause(); NowPlaying.clear(it) }
    NowPlaying.take(this)
    if (video) {
      val s = KvStore.get(shortKey)
      picked = s != null
      short = if (s != null) s == "1" else listOf(b.kind, b.originName, source?.group ?: "").joinToString(" ").has("短[剧劇]")
    }
    if (!web) ReadingStats.start(b)
    scope.launch { begin() }
    scope.launch {
      var n = 0
      while (true) { delay(250); tick(); if (++n % 60 == 0) ReadingStats.tick() }
    }
  }
  private inner class Ear(private val d: Deck) : Player.Listener {
    private val mine get() = d === deck
    override fun onPlayWhenReadyChanged(on: Boolean, reason: Int) { if (mine) state() }
    override fun onPlaybackStateChanged(s: Int) {
        if (!mine) return
        buffering = s == Player.STATE_BUFFERING
        if (s == Player.STATE_READY) { preparing?.complete(Unit); length() }
        if (s == Player.STATE_ENDED && saving) ended() else state()
      }
      override fun onPlayerError(e: PlaybackException) {
        if (!mine) { if (ahead?.deck === d) drop(ahead).also { ahead = null }; return }
        val p = preparing
        if (p != null && p.isActive) p.completeExceptionally(e) else { log("播放中錯誤：${why(e)}"); error = friendly(e); state() }
      }
      override fun onVideoSizeChanged(v: VideoSize) { if (mine) resized(v) }
  }
  private fun resized(v: VideoSize) {
    if (v.width <= 0 || v.height <= 0) return
    aspect = v.width * v.pixelWidthHeightRatio / v.height
    // 直式影片自動用短劇模式；自己選過的照選的
    if (video && portrait && !picked && !short && !web) shorts(true)
  }

  // MARK: 短劇

  private val shortKey get() = "short_" + book.id.md5
  fun shorts(on: Boolean) {
    picked = true
    short = on
    KvStore.put(shortKey, if (on) "1" else "0")
    if (on) prepare() else { drop(ahead); ahead = null }
  }
  private fun drop(a: Ahead?) { a?.deck?.player?.release() }
  /** 先把下一集載好，滑過去就能播 */
  private fun prepare() {
    val i = index + 1
    val me = work
    if (!short || !video || closed || i !in chapters.indices || ahead?.index == i) return
    drop(ahead)
    ahead = null
    val b = book
    val s = source
    val l = chapters
    scope.launch {
      delay(800)
      if (me != work || closed || !short) return@launch
      val f = try { MediaUrl.load(b, s, l, i) {} } catch (e: CancellationException) { throw e } catch (_: Exception) { return@launch }
      if (me != work || closed || !short || ahead != null) return@launch
      val d = Deck()
      d.requests.setDefaultRequestProperties(manners(f.headers)[manner])
      d.player.setMediaItem(item(f.url, ""))
      d.player.prepare()
      ahead = Ahead(i, d)
    }
  }
  /** 有準備好就直接換過去；放太久網址可能過期 */
  private fun take(i: Int): Boolean {
    val a = ahead ?: return false
    if (a.index != i || a.deck.player.playbackState != Player.STATE_READY || System.currentTimeMillis() - a.time > 480_000) return false
    player.pause()
    val old = Ahead(shownIndex, deck)
    drop(behind)
    behind = old
    scope.launch { delay(600); if (behind === old) { behind = null; drop(old) } }
    deck = a.deck
    ahead = null
    length()
    resized(player.videoSize)
    loading = false
    buffering = false
    saving = true
    player.setPlaybackSpeed(speed)
    player.play()
    save(0.0)
    log("接上準備好的這一集")
    prepare()
    return true
  }
  /** 換集前看的是哪一集 */
  private var shownIndex = b.durChapterIndex
  private val source get() = AppState.source(book.origin)
  private fun log(s: String) { detail += s + "\n"; Log.add((if (video) "影片：" else "聽書：") + s) }
  private fun length() { player.duration.let { if (it != C.TIME_UNSET && it > 0) duration = it / 1000.0 } }
  private fun state() {
    if (closed) return
    val on = player.playWhenReady && player.playbackState != Player.STATE_IDLE && player.playbackState != Player.STATE_ENDED
    if (on != playing) {
      playing = on
      ReadingStats.tick()
      if (video) ReadingStats.playing = on else {
        ReadingStats.background(if (on) book else null)
        if (ReadingStats.isOn(book)) ReadingStats.playing = on
      }
      if (!on) save()
    }
    now()
  }

  private suspend fun begin() {
    val b = book
    val l = try {
      local?.takeIf { web && it.first == b.bookUrl }?.second ?: withContext(Dispatchers.IO) { ChapterStore.loadToc(b) } ?: run {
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
    nextUp = false
    val at = if (resume) book.durChapterPos / 1000.0 else 0.0
    val me = ++work
    job?.cancel()
    saving = false
    saved = -1
    shownIndex = index
    index = i
    loading = true
    error = null
    download = null
    position = at
    duration = 0.0
    detail = ""
    if (!resume && take(i)) { state(); return }
    drop(ahead)
    ahead = null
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
        started = true
        player.play()
        prepare()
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
    val ways = manners(h)
    var last: Exception = AppError("無法播放")
    for ((i, x) in ways.withIndex()) {
      if (i == 1 && ways[1].size == ways[0].size) continue
      val n = listOf("書源標頭", "不帶 Referer", "直接連線")[i]
      try { ready(u, x, kind, if (video) 35 else 25); log("$n：成功"); manner = i; return false } catch (e: CancellationException) { throw e } catch (e: Exception) { last = e; log("$n：失敗 ${why(e)}") }
    }
    if (video) throw last
    log("改成下載後播放")
    download = 0.0
    val f = fetch(u, h)
    temp = f
    ready(android.net.Uri.fromFile(f).toString(), emptyMap(), "", 25)
    return true
  }
  /** 哪一種標頭連得上；下一集先用同一種 */
  private var manner = 0
  private fun manners(h: Map<String, String>): List<Map<String, String>> {
    // 標頭只能是英數符號，書源寫了中文就整個連不上
    val full = agent(h.filter { (k, v) -> k.lowercase() !in setOf("accept", "accept-encoding", "host") && v.all { it == '\t' || it in ' '..'~' } })
    return listOf(full, full.filterKeys { it.lowercase() !in setOf("referer", "origin") }, emptyMap())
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
  private fun item(u: String, kind: String) = MediaItem.Builder().setUri(u).apply { if (kind == "m3u8" || ".m3u8" in u) setMimeType(MimeTypes.APPLICATION_M3U8) else if (".mpd" in u) setMimeType(MimeTypes.APPLICATION_MPD) }.build()
  private suspend fun ready(u: String, h: Map<String, String>, kind: String, seconds: Int) {
    val d = CompletableDeferred<Unit>()
    preparing = d
    requests.setDefaultRequestProperties(h)
    player.playWhenReady = false
    player.setMediaItem(item(u, kind))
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

  private fun ended() {
    if (video || ReadingStats.isOn(book)) ReadingStats.chapter()
    val more = index + 1 < chapters.size
    if (sleepAtEnd) {
      sleep(null)
      player.pause()
      if (more) mark(index + 1) else save(duration)
      return state()
    }
    if (more) return play(index + 1)
    save(duration)
    state()
    // 整本聽完、也不在播放頁：膠囊收掉
    if (!video && !onPage && AudioHub.model === this) AudioHub.stop()
  }
  /** 停在這集的結尾，進度記成下一集的開頭 */
  private fun mark(i: Int) {
    if (!saving) return
    nextUp = true
    book = book.copy(durChapterIndex = i, durChapterTitle = chapters[i].title, durChapterPos = 0, lastReadTime = System.currentTimeMillis())
    AppState.saveProgress(book, onPage)
  }
  fun sleep(minutes: Int?, atEnd: Boolean = false) {
    sleepJob?.cancel()
    sleepAtEnd = atEnd
    sleepAt = minutes?.let { System.currentTimeMillis() + it * 60_000L }
    val at = sleepAt ?: return
    sleepJob = scope.launch { while (System.currentTimeMillis() < at) delay(minOf(at - System.currentTimeMillis(), 20_000).coerceAtLeast(50)); sleepAt = null; player.pause() }
  }
  fun toggle() { if (error != null) play(index, true) else if (playing) player.pause() else play() }
  override fun play() { if (nextUp) return play(index + 1); if (player.playbackState == Player.STATE_ENDED) player.seekTo(0); if (player.mediaItemCount > 0) player.play() }
  override fun pause() = player.pause()
  override fun next() = play(index + 1)
  override fun previous() = play(index - 1)
  override fun seek(ms: Long) = to(ms / 1000.0)
  fun to(s: Double) {
    val t = if (duration > 0) s.coerceIn(0.0, duration) else maxOf(s, 0.0)
    position = t
    nextUp = false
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
    if (k != saved && k % (if (onPage) 3 else 60) == 0) { saved = k; save() }
  }
  private fun save(s: Double? = null) {
    if (!saving || nextUp) return
    val c = chapters.getOrNull(index) ?: return
    book = book.copy(durChapterIndex = index, durChapterTitle = c.title, durChapterPos = ((s ?: position) * 1000).toInt(), totalChapters = chapters.size, lastReadTime = System.currentTimeMillis())
    if (web) { if (!Prefs.bool("browserIncognito")) WebVideo.save(book.bookUrl, if (duration > 0 && book.durChapterPos / 1000.0 > duration - 5) 0 else book.durChapterPos) } else AppState.saveProgress(book, onPage)
  }
  fun boost(x: Double) { Prefs.set("mediaBoost", x); deck.loud.gain = x.toFloat() }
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
  /** 從通知列關閉，或換別的東西播：在背景的整個收掉，頁面開著的先停 */
  override fun stop() {
    if (closed) return
    if (AudioHub.model === this && !onPage) return AudioHub.stop()
    player.pause()
    NowPlaying.clear(this)
  }
  fun close() {
    if (closed) return
    save()
    closed = true
    work++
    scope.cancel()
    if (lock.isHeld) lock.release()
    drop(ahead)
    drop(behind)
    player.release()
    playing = false
    drop()
    if (video) { ReadingStats.playing = false; ReadingStats.stop() } else {
      ReadingStats.background(null)
      if (ReadingStats.isOn(book)) { ReadingStats.playing = false; ReadingStats.stop() }
    }
    NowPlaying.clear(this)
  }
  private fun now(wait: Boolean = false) {
    if (video || closed) return
    val c = chapters.getOrNull(index) ?: return
    if (playing || wait) NowPlaying.take(this)
    NowPlaying.show(this, NowPlaying.Info(book, c.title, playing || wait, (position * 1000).toLong(), (duration * 1000).toLong(), speed))
  }

  companion object {
    /** 瀏覽器裡的影片只有一集，不用存目錄：網頁網址 → 那一集 */
    var local: Pair<String, List<Chapter>>? = null
  }
}
