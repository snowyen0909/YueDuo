package com.yueduo.reader.play

import android.media.AudioAttributes
import android.media.MediaPlayer
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import com.yueduo.reader.App
import com.yueduo.reader.AppState
import com.yueduo.reader.core.*
import kotlinx.coroutines.*
import java.io.File
import java.util.Locale
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/** 手機自己的語音引擎 */
object SystemTts {
  class Info(val id: String, val name: String, val note: String)
  private var engine: TextToSpeech? = null
  private var state: Deferred<TextToSpeech>? = null
  private val main = Handler(Looper.getMainLooper())
  private var token = 0
  private var end: ((String?) -> Unit)? = null

  /** 第一次用到才啟動；沒有引擎或沒有中文時說明原因 */
  private suspend fun ready(): TextToSpeech {
    val d = state ?: AppState.scope.async {
      val ok = CompletableDeferred<Boolean>()
      val t = TextToSpeech(App.me) { ok.complete(it == TextToSpeech.SUCCESS) }
      if (withTimeoutOrNull(12_000) { ok.await() } != true) { t.shutdown(); throw AppError("這支手機沒有可用的語音引擎，請在「我的 → 朗讀聲音」改用微軟 Edge 語音") }
      if (listOf(Locale.TAIWAN, Locale.CHINA, Locale.CHINESE).none { runCatching { t.setLanguage(it) }.getOrDefault(-2) >= 0 }) Log.add("系統語音：沒有中文語音資料")
      t.setAudioAttributes(Speaker.attributes)
      t.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
        override fun onStart(id: String?) {}
        override fun onDone(id: String?) = over(id, null)
        @Deprecated("") override fun onError(id: String?) = over(id, "系統語音唸不出來，可能沒有安裝中文語音")
        override fun onError(id: String?, code: Int) = over(id, "系統語音唸不出來（$code），可能沒有安裝中文語音")
      })
      engine = t
      t
    }.also { state = it }
    try { return d.await() } catch (e: CancellationException) { throw e } catch (e: Exception) { state = null; throw e }
  }
  private fun over(id: String?, e: String?) { main.post { if (id == "$token") { val f = end; end = null; f?.invoke(e) } } }

  /** 放大時要用自己的聲道，放大器才接得上 */
  private val session by lazy { App.me.getSystemService(android.media.AudioManager::class.java).generateAudioSessionId() }
  private var loud: android.media.audiofx.LoudnessEnhancer? = null
  /** 唸完回傳 null，不然是失敗的原因 */
  suspend fun speak(text: String, voice: String, speed: Double, pitch: Double, volume: Double, boost: Double = 1.0): String? {
    loud?.release()
    loud = if (boost > 1) Booster.attach(session, boost) else null
    val own = loud != null
    val t = ready()
    return suspendCancellableCoroutine { c ->
      val me = ++token
      end = { if (c.isActive) c.resume(it) }
      c.invokeOnCancellation { main.post { if (token == me) stop() } }
      if (voice.isNotEmpty()) runCatching { t.voices?.firstOrNull { it.name == voice }?.let { t.voice = it } } else runCatching { t.defaultVoice?.takeIf { it.locale.language in setOf("zh", "yue") }?.let { t.voice = it } ?: t.setLanguage(Locale.TAIWAN).let { if (it < 0) t.setLanguage(Locale.CHINA) } }
      t.setSpeechRate(speed.toFloat())
      t.setPitch(pitch.toFloat())
      if (t.speak(text, TextToSpeech.QUEUE_FLUSH, Bundle().apply { putFloat(TextToSpeech.Engine.KEY_PARAM_VOLUME, volume.toFloat()); if (own) putInt(TextToSpeech.Engine.KEY_PARAM_SESSION_ID, session) }, "$me") != TextToSpeech.SUCCESS) { end = null; state = null; engine?.shutdown(); if (c.isActive) c.resume("系統語音沒有回應，請再試一次") }
    }
  }
  fun stop() { token++; end = null; engine?.stop() }
  suspend fun voices(): List<Info> = ready().let { t ->
    val l = withContext(Dispatchers.IO) { runCatching { t.voices }.getOrNull() ?: emptySet() }
    l.filter { it.locale.language in setOf("zh", "yue", "cmn", "zho") && TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED !in it.features }.sortedWith(compareBy({ it.locale.toString() }, { -it.quality }, { it.name }))
      .groupBy { it.locale.getDisplayName(Locale.TAIWAN) }.flatMap { (g, vs) -> vs.mapIndexed { i, v -> Info(v.name, "$g ${i + 1}", v.name + if (v.isNetworkConnectionRequired) "・需要網路" else "") } }
  }
}

/** 系統內建的放大器：超過 100%，大聲處自動壓住。少數手機沒有，就照原本的音量 */
object Booster {
  fun attach(session: Int, x: Double): android.media.audiofx.LoudnessEnhancer? = runCatching { android.media.audiofx.LoudnessEnhancer(session).apply { setTargetGain((2000 * kotlin.math.log10(x)).toInt()); enabled = true } }.onFailure { Log.add("這支手機不能放大音量：${it.say}") }.getOrNull()
}

/** 把一段文字變成聲音播出來。雲端語音先合成成音檔再播，下一段事先備好。只在主執行緒用 */
class Speaker {
  var onDone: () -> Unit = {}
  var onError: (String) -> Unit = {}
  private val scope get() = AppState.scope
  private var job: Job? = null
  private val clips = HashMap<String, Deferred<File>>()
  /** 已經載入好、按了就響的播放器 */
  private val ready = HashMap<String, Deferred<MediaPlayer>>()
  private var player: MediaPlayer? = null

  private val rate get() = Prefs.num("ttsRate")
  private val speed get() = (rate / 0.5).coerceIn(0.5, 2.5)
  private val pitch get() = Prefs.num("ttsPitch")
  private val volume get() = Prefs.num("ttsVolume").coerceIn(0.0, 1.0)

  /** 放大幾倍 */
  private val boost get() = Prefs.num("ttsBoost").coerceIn(1.0, 3.0)
  /** 改了放大倍數：合成好的留著，從這一句重唸 */
  fun reload() = stop()

  private fun key(voice: String, part: String) = "$voice|$speed|$pitch|$part"
  private fun clip(voice: String, part: String): Deferred<File> {
    val k = key(voice, part)
    clips[k]?.let { return it }
    val sp = speed
    val pi = pitch
    val d = scope.async(Dispatchers.IO) {
      val t0 = System.nanoTime()
      val (b, ext) = Voice.clip(voice, part, sp, pi)
      Perf.since("語音合成", t0)
      File(folder, "${System.nanoTime()}.$ext").also { it.writeBytes(b) }
    }
    clips[k] = d
    // 失敗的不留著，下次重試
    d.invokeOnCompletion { e -> if (e != null) scope.launch { if (clips[k] === d) clips.remove(k) } }
    return d
  }
  private fun load(voice: String, part: String): Deferred<MediaPlayer> = ready.getOrPut(key(voice, part)) {
    val f = clip(voice, part)
    scope.async(Dispatchers.IO + SupervisorJob()) { val x = f.await(); MediaPlayer().apply { try { setAudioAttributes(attributes); setDataSource(x.path); prepare() } catch (e: Exception) { release(); throw AppError("這段聲音播不出來") } } }
  }
  fun prepare(voice: String, text: String) {
    if (Voice.isSystem(voice)) return
    Sentences.parts(text, Voice.limit(voice)).forEachIndexed { i, p -> if (i == 0) load(voice, p) else clip(voice, p) }
  }

  fun speak(voice: String, text: String) {
    stop()
    job = scope.launch {
      try {
        if (Voice.isSystem(voice)) SystemTts.speak(text, voice.removePrefix("sys:"), (rate / 0.5).coerceIn(0.3, 3.0), pitch.coerceIn(0.5, 2.0), volume, boost)?.let { throw AppError(it) } else {
          val parts = Sentences.parts(text, Voice.limit(voice))
          parts.forEachIndexed { i, p ->
            val k = key(voice, p)
            // 等到一半被停掉時留著，繼續時馬上能播
            val x = try { load(voice, p).await() } catch (e: Exception) { if (e !is CancellationException || isActive) ready.remove(k); throw e }
            ready.remove(k)
            if (i + 1 < parts.size) load(voice, parts[i + 1])
            play(x)
            clips.remove(k)?.let { d -> launch(Dispatchers.IO) { runCatching { d.await().delete() } } }
          }
        }
        job = null
        onDone()
      } catch (e: CancellationException) { if (isActive) { job = null; onError("聲音合成被中斷") } } catch (e: Exception) { job = null; onError(e.say) }
    }
  }
  private suspend fun play(p: MediaPlayer) {
    player = p
    val loud = if (boost > 1) Booster.attach(p.audioSessionId, boost) else null
    try {
      suspendCancellableCoroutine { c ->
        p.setVolume(volume.toFloat(), volume.toFloat())
        p.setOnCompletionListener { if (c.isActive) c.resume(Unit) }
        p.setOnErrorListener { _, a, b -> if (c.isActive) c.resumeWithException(AppError("這段聲音播不出來（$a/$b）")); true }
        p.start()
      }
    } finally { if (player === p) player = null; loud?.release(); p.release() }
  }
  /** 停下目前這段；備好的聲音留著 */
  fun stop() { job?.cancel(); job = null; player?.let { runCatching { it.pause() } } }
  /** 不唸了：全部丟掉 */
  fun reset() {
    stop()
    for (d in ready.values) scope.launch { runCatching { d.await().release() } }
    for (d in clips.values) { d.cancel(); scope.launch(Dispatchers.IO) { runCatching { d.await().delete() } } }
    ready.clear()
    clips.clear()
  }
  companion object {
    val attributes: AudioAttributes = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build()
    private val folder by lazy { File(App.me.cacheDir, "tts").also { it.deleteRecursively(); it.mkdirs() } }
  }
}
