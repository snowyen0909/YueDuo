package com.yueduo.reader.play

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.PowerManager
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.yueduo.reader.App
import com.yueduo.reader.AppState
import com.yueduo.reader.core.*
import com.yueduo.reader.ui.Toast
import kotlinx.coroutines.*
import kotlin.math.ceil

/** 小說朗讀：整個 App 共用一個。離開閱讀頁也會繼續唸，閱讀頁只負責高亮與跟著翻頁 */
object ReadAloud : NowPlaying.Owner {
  var book by mutableStateOf<Book?>(null); private set
  var chapters by mutableStateOf<List<Chapter>>(emptyList()); private set
  var chapter by mutableIntStateOf(0); private set
  var index by mutableIntStateOf(0); private set
  /** 有朗讀工作（播放中或暫停中） */
  var active by mutableStateOf(false); private set
  var paused by mutableStateOf(false); private set
  var loading by mutableStateOf(false); private set
  var error by mutableStateOf<String?>(null); private set
  /** 毫秒時間；null 沒有定時 */
  var sleepAt by mutableStateOf<Long?>(null); private set
  var sleepAtChapterEnd by mutableStateOf(false); private set
  var lines by mutableStateOf<List<Sentence>>(emptyList()); private set
  private var content = ""
  /** 開著的閱讀頁數量 */
  var readers = 0
  /** 狀態變了通知閱讀頁 */
  val listeners = LinkedHashSet<() -> Unit>()
  private fun tell() = listeners.toList().forEach { it() }

  private val speaker = Speaker().also { s ->
    s.onDone = ::step
    s.onError = { e -> error = e; Log.add("朗讀失敗：$e"); pause() }
  }
  private var source: BookSource? = null
  private var interrupted = false
  private var sinceSave = 0
  private var prefetched: Int? = null
  private var sleepJob: Job? = null
  private var ticker: Job? = null
  private var work = 0
  private val scope get() = AppState.scope

  fun isBook(b: Book) = active && book?.bookUrl == b.bookUrl
  val title get() = chapters.getOrNull(chapter)?.title ?: ""
  val sentence get() = if (active) lines.getOrNull(index)?.text ?: "" else ""
  val progress get() = if (lines.isEmpty()) 0.0 else minOf(index.toDouble() / lines.size, 1.0)
  /** 目前句子在正文中的範圍 */
  val highlight: IntRange? get() = if (active) lines.getOrNull(index)?.let { it.start until it.end } else null
  /** 本章還要幾分鐘（常速約每分鐘 260 字） */
  val remaining: Int get() = if (!active || index >= lines.size) 0 else maxOf(ceil(lines.drop(index).sumOf { it.text.length } / (260 * (Prefs.num("ttsRate") / 0.5).coerceIn(0.5, 3.0))).toInt(), 1)

  /** 線上語音按整句切，系統語音到逗號就切 */
  private fun split(t: String): List<Sentence> { val on = !Voice.isSystem(Voice.current); return Sentences.ranges(t, minLen = if (on) 12 else 4, comma = !on) }

  // MARK: 控制

  /** 從這章第 [from] 個字（進度的算法）開始唸 */
  fun start(b: Book, s: BookSource?, l: List<Chapter>, i: Int, from: Int) {
    speaker.stop()
    if (book?.bookUrl != b.bookUrl) speaker.reset()
    NowPlaying.take(this)
    book = b
    source = s
    chapters = l
    active = true
    paused = false
    error = null
    activate()
    go(i, from)
  }
  override fun pause() = pause(false)
  /** [keep]：只是被短暫打斷，還要等系統通知可以繼續 */
  private fun pause(keep: Boolean) {
    if (!active || paused) return
    if (!keep) unfocus()
    interrupted = keep
    paused = true
    speaker.stop()
    rest()
    save()
    now()
    tell()
  }
  fun resume() {
    if (!active || !paused) return
    paused = false
    error = null
    activate()
    if (lines.isEmpty()) go(chapter, book?.durChapterPos ?: 0) else speak()
  }
  override fun play() = resume()
  fun toggle() = if (paused) resume() else pause()
  override fun stop() {
    if (!active) return
    save()
    work++
    active = false
    paused = false
    loading = false
    prefetched = null
    sleep(null)
    speaker.reset()
    rest()
    unfocus()
    if (readers == 0) ReadingStats.stop()
    NowPlaying.clear(this)
    tell()
  }
  override fun next() = jump(chapter + 1)
  override fun previous() = jump(chapter - 1)
  fun jump(i: Int) { if (active && i in chapters.indices) { speaker.stop(); go(i, 0) } }
  fun restart(pos: Int) {
    if (!active) return
    speaker.stop()
    index = lines.indexOfFirst { it.end > pos }.coerceAtLeast(0)
    paused = false
    activate()
    speak()
  }
  /** 換了聲音：線上、系統的斷句方式不同，重新切並保持位置，從目前這句重新唸 */
  fun refresh() {
    if (!active) return
    speaker.reset()
    prefetched = null
    val at = highlight?.first ?: 0
    lines = split(content)
    index = lines.indexOfFirst { it.end > at }.coerceAtLeast(0)
    if (!paused && !loading) speak()
  }
  fun applyBoost() { if (active && !paused && !loading) { speaker.reload(); speak() } }
  /** 改了語速、音量 */
  fun applyRate() { if (active && !paused && !loading) { speaker.reset(); speak() } }
  fun applyMix() { if (active && !paused) { unfocus(); focus() } }

  // MARK: 定時

  fun sleep(minutes: Int?, chapterEnd: Boolean = false) {
    sleepJob?.cancel()
    sleepAtChapterEnd = chapterEnd
    sleepAt = minutes?.let { System.currentTimeMillis() + it * 60_000L }
    val at = sleepAt ?: return
    sleepJob = scope.launch { while (System.currentTimeMillis() < at) delay(minOf(at - System.currentTimeMillis(), 20_000).coerceAtLeast(50)); sleepAt = null; pause() }
  }

  // MARK: 內部

  /** 載入一章再唸 */
  private fun go(i: Int, from: Int) {
    val b = book ?: return
    val me = ++work
    chapter = i
    index = 0
    lines = emptyList()
    content = ""
    loading = true
    prefetched = null
    now()
    tell()
    scope.launch {
      try {
        AppState.ready.await()
        val (t, l) = withContext(Dispatchers.Default) { ChapterText.spoken(b, source ?: AppState.source(b.origin), chapters, i, true).let { it to split(it) } }
        if (me != work || !active) return@launch
        content = t
        lines = l
        index = l.indexOfFirst { it.end > from }.coerceAtLeast(0)
        error = null
        loading = false
        save()
        if (paused) { now(); tell() } else speak()
      } catch (e: CancellationException) { throw e } catch (e: Exception) {
        if (me != work || !active) return@launch
        loading = false
        error = e.say
        Log.add("朗讀換章失敗：${e.say}")
        pause()
      }
    }
  }
  private fun speak() {
    if (!active || paused || loading) return
    if (index >= lines.size) return nextChapter()
    if (++sinceSave >= 8) save()
    val v = Voice.current
    speaker.speak(v, Pronunciation.apply(lines[index].text))
    now()
    tell()
    for (l in lines.drop(index + 1).take(3)) speaker.prepare(v, Pronunciation.apply(l.text))
    // 快唸完時先把下一章抓好、合成前兩句，換章幾乎沒有停頓
    val n = chapter + 1
    val b = book ?: return
    if (index + 4 >= lines.size && n < chapters.size && prefetched != n) {
      prefetched = n
      val me = work
      scope.launch {
        val l = try { withContext(Dispatchers.Default) { split(ChapterText.spoken(b, source ?: AppState.source(b.origin), chapters, n, true)) } } catch (e: CancellationException) { throw e } catch (_: Exception) { prefetched = null; return@launch }
        if (me == work && active && !paused) for (s in l.take(2)) speaker.prepare(v, Pronunciation.apply(s.text))
      }
    }
  }
  private fun step() {
    if (!active || paused) return
    index++
    // 逐句模式：唸完一句就停
    if (Prefs.bool("ttsSentenceMode") && index < lines.size) return pause()
    speak()
  }
  private fun nextChapter() {
    if (sleepAtChapterEnd) { sleepAtChapterEnd = false; index = maxOf(lines.size - 1, 0); return pause() }
    if (chapter + 1 >= chapters.size) { stop(); Toast.show("已經唸完最後一章"); return }
    ReadingStats.chapter()
    go(chapter + 1, 0)
  }
  private fun save() {
    sinceSave = 0
    val b = book ?: return
    if (chapter !in chapters.indices || lines.isEmpty()) return
    val n = b.copy(durChapterIndex = chapter, durChapterTitle = title, durChapterPos = lines.getOrNull(index)?.start ?: b.durChapterPos, totalChapters = chapters.size, lastReadTime = System.currentTimeMillis())
    book = n
    AppState.saveProgress(n)
  }
  private fun now() { val b = book ?: return; if (active) NowPlaying.show(this, NowPlaying.Info(b, title.ifEmpty { b.name }, !paused)) }

  // MARK: 系統

  private val audio get() = App.me.getSystemService(AudioManager::class.java)
  private var request: AudioFocusRequest? = null
  private fun focus(): Boolean {
    if (Prefs.bool("ttsMixWithOthers") || request != null) return true
    val r = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN).setAudioAttributes(Speaker.attributes).setWillPauseWhenDucked(true).setOnAudioFocusChangeListener { c ->
      when (c) {
        AudioManager.AUDIOFOCUS_GAIN -> if (interrupted) { interrupted = false; resume() }
        AudioManager.AUDIOFOCUS_LOSS -> pause()
        else -> pause(true)
      }
    }.build()
    if (audio.requestAudioFocus(r) != AudioManager.AUDIOFOCUS_REQUEST_GRANTED) return false
    request = r
    return true
  }
  private fun unfocus() { request?.let(audio::abandonAudioFocusRequest); request = null }

  /** 拔掉耳機就暫停 */
  private val noisy = object : BroadcastReceiver() { override fun onReceive(c: Context, i: Intent) { pause() } }
  private var listening = false
  /** 關螢幕後 CPU 會睡著，合成和換章就停了；只在唸的時候醒著 */
  private val lock by lazy { App.me.getSystemService(PowerManager::class.java).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "yueduo:aloud").apply { setReferenceCounted(false) } }
  private fun activate() {
    interrupted = false
    focus()
    if (!listening) { listening = true; androidx.core.content.ContextCompat.registerReceiver(App.me, noisy, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY), androidx.core.content.ContextCompat.RECEIVER_EXPORTED) }
    ReadingStats.playing = true
    ticker?.cancel()
    ticker = scope.launch { while (true) { lock.acquire(120_000); delay(30_000); ReadingStats.tick() } }
  }
  private fun rest() {
    ticker?.cancel()
    ticker = null
    ReadingStats.tick()
    ReadingStats.playing = false
    if (listening) { listening = false; App.me.unregisterReceiver(noisy) }
    if (lock.isHeld) lock.release()
  }
}

/** 試聽 */
object VoicePreview {
  private val speaker = Speaker()
  fun play(id: String) {
    if (ReadAloud.active && !ReadAloud.paused || AudioHub.playing) return Toast.show("朗讀中，先暫停再試聽")
    speaker.onError = { Toast.show("試聽失敗：$it") }
    speaker.reset()
    speaker.speak(id, "天色漸暗，街燈一盞一盞亮起來。他翻開書，紙頁發出細微的聲響。")
  }
  fun stop() = speaker.reset()
  /** 換成這個聲音 */
  fun use(id: String) { Prefs.set("ttsVoice", id); ReadAloud.refresh() }
}
