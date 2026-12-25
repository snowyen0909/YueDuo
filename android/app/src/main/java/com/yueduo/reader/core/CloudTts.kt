// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// 雲端語音：Azure（官方 API）、OpenAI 相容（/audio/speech）、小米 MiMo，以及 Legado 的 httpTTS 朗讀引擎。
//
// 部分移植自 Yuedu-reader（MPL-2.0，© CHANG-JUI-LIN 與貢獻者）：
//   Modules/Core/TTS/OpenAICompatibleTTS.swift、ImportedTTSSource.swift、TTSSourceImport.swift、TTSAudioProvider.swift
// https://github.com/CHANG-JUI-LIN/Yuedu-reader
package com.yueduo.reader.core

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay

/** 依檔頭判斷音訊格式；認不出來回傳空字串 */
object AudioKind {
  fun ext(d: ByteArray): String {
    fun at(i: Int, s: String) = d.size >= i + s.length && s.indices.all { d[i + it] == s[it].code.toByte() }
    fun u(i: Int) = d[i].toInt() and 255
    if (at(0, "ID3")) return "mp3"
    if (d.size > 1 && u(0) == 0xFF && u(1) and 0xE0 == 0xE0) return if (u(1) and 0xF6 == 0xF0) "aac" else "mp3"
    if (at(0, "RIFF") && at(8, "WAVE")) return "wav"
    if (at(0, "OggS")) return "ogg"
    if (at(0, "fLaC")) return "flac"
    return if (at(4, "ftyp")) "m4a" else ""
  }
  /** 看起來是文字（錯誤訊息、額度用完的網頁） */
  fun isText(d: ByteArray, type: String): Boolean {
    val t = type.lowercase()
    if ("json" in t || t.startsWith("text/")) return true
    return String(d, 0, minOf(d.size, 64)).trim().let { it.startsWith("{") || it.startsWith("[") || it.startsWith("<") }
  }
}
private fun brief(d: ByteArray, n: Int) = String(d).take(n)

object AzureTts {
  val key get() = Prefs.string("azureKey").trim()
  val region get() = Prefs.string("azureRegion").trim().lowercase()
  val configured get() = key.isNotEmpty() && region.isNotEmpty()
  private val builtin = listOf(Triple("zh-CN-XiaoxiaoNeural", "曉曉", true), Triple("zh-CN-XiaoyiNeural", "曉伊", true), Triple("zh-CN-YunxiNeural", "雲希", false), Triple("zh-CN-YunjianNeural", "雲健", false),
    Triple("zh-CN-YunyangNeural", "雲揚", false), Triple("zh-CN-YunxiaNeural", "雲夏", false), Triple("zh-CN-XiaomoNeural", "曉墨", true), Triple("zh-TW-HsiaoChenNeural", "曉臻", true), Triple("zh-TW-HsiaoYuNeural", "曉雨", true),
    Triple("zh-TW-YunJheNeural", "雲哲", false), Triple("zh-HK-HiuMaanNeural", "曉曼", true), Triple("zh-HK-WanLungNeural", "雲龍", false)).map { CloudVoice(it.first, it.second, it.first.take(5), it.third) }
  @Volatile private var fetched: List<CloudVoice> = emptyList()
  val known get() = fetched.ifEmpty { builtin }

  private fun check(r: RawResponse) = when (r.code) {
    200 -> Unit
    401, 403 -> throw AppError("Azure 金鑰或地區不正確（HTTP ${r.code}）")
    429 -> throw AppError("太頻繁或超過免費額度，稍後再試（HTTP 429）")
    400 -> throw AppError("這個聲音不存在或文字格式有誤（HTTP 400）")
    else -> throw AppError("Azure 語音服務錯誤（HTTP ${r.code}）${brief(r.body, 120)}")
  }
  suspend fun synthesize(text: String, ref: String, speed: Double, pitch: Double): ByteArray {
    if (!configured) throw AppError("還沒有設定 Azure 金鑰")
    val voice = ref.substringBefore('|')
    fun pct(v: Double) = EdgeTts.signed((v - 1) * 100) + "%"
    val ssml = "<speak version='1.0' xmlns='http://www.w3.org/2001/10/synthesis' xml:lang='${voice.take(5)}'><voice name='$voice'>" +
      "<prosody rate='${pct(speed.coerceIn(0.4, 2.5))}' pitch='${pct(pitch.coerceIn(0.5, 1.5))}'>${EdgeTts.escape(text)}</prosody></voice></speak>"
    val r = Http.data("https://$region.tts.speech.microsoft.com/cognitiveservices/v1", "POST", ssml,
      mapOf("Ocp-Apim-Subscription-Key" to key, "Content-Type" to "application/ssml+xml", "X-Microsoft-OutputFormat" to "audio-24khz-48kbitrate-mono-mp3", "User-Agent" to "legado-flutter"), 30)
    check(r)
    return r.body
  }
  /** 這個地區可用的中文聲音 */
  suspend fun voices(k: String = key, r0: String = region): List<CloudVoice> {
    val r = Http.data("https://$r0.tts.speech.microsoft.com/cognitiveservices/voices/list", headers = mapOf("Ocp-Apim-Subscription-Key" to k))
    check(r)
    val l = Json.parse(String(r.body)).asList().map { it.asMap() }.filter { CloudVoice.chinese(Json.text(it["Locale"])) }
      .map { j -> Json.text(j["ShortName"]).let { id -> CloudVoice(id, filled(j["LocalName"]) ?: filled(j["DisplayName"]) ?: id, Json.text(j["Locale"]), CloudVoice.gender(Json.text(j["Gender"]))) } }
    if (l.isNotEmpty()) fetched = l
    return l
  }
}

/** OpenAI 相容端點（也能接自架的伺服器）與小米 MiMo */
enum class CloudTts(val id: String, private val baseKey: String, private val keyKey: String, val defaultBase: String) {
  OPENAI("openai", "openaiTtsBase", "openaiTtsKey", "https://api.openai.com/v1"), MIMO("mimo", "mimoTtsBase", "mimoTtsKey", "https://api.xiaomimimo.com/v1");

  val prefBase get() = baseKey
  val prefKey get() = keyKey
  val key get() = Prefs.string(keyKey).trim()
  val base get() = Prefs.string(baseKey).trim().ifEmpty { defaultBase }
  /** 自架伺服器可以不需要金鑰，只要填了端點就算設定好 */
  val configured get() = key.isNotEmpty() || (this == OPENAI && Prefs.string(baseKey).isNotBlank())
  /** 聲音 ID → 名稱；自己加的排前面 */
  val voices: List<Pair<String, String>>
    get() = if (this == MIMO) listOf("冰糖" to "冰糖・中文女聲", "茉莉" to "茉莉・中文女聲", "苏打" to "蘇打・中文男聲", "白桦" to "白樺・中文男聲", "mimo_default" to "MiMo 預設")
      else own.map { it to it } + listOf("coral" to "女", "nova" to "女", "shimmer" to "女", "sage" to "女", "alloy" to "女", "marin" to "女", "ash" to "男", "echo" to "男", "onyx" to "男", "fable" to "男", "ballad" to "男", "verse" to "男", "cedar" to "男")
        .map { (k, g) -> k to "${k.replaceFirstChar { it.uppercase() }}・${g}聲" }
  fun label(v: String) = voices.firstOrNull { it.first == v }?.second ?: v

  suspend fun synthesize(voice: String, text: String, speed: Double): Pair<ByteArray, String> {
    if (!configured) throw AppError(if (this == MIMO) "還沒設定 MiMo 金鑰" else "還沒設定 OpenAI 相容語音")
    val tone = "以平穩自然、適合長時間聆聽的語氣朗讀小說旁白。"
    val k = key
    val h = HashMap<String, String>().apply { put("Content-Type", "application/json"); if (this@CloudTts == MIMO) put("api-key", k) else if (k.isNotEmpty()) put("Authorization", "Bearer $k") }
    val body: Map<String, Any?> = if (this == MIMO) mapOf("model" to "mimo-v2.5-tts", "messages" to listOf(mapOf("role" to "user", "content" to tone), mapOf("role" to "assistant", "content" to text)), "audio" to mapOf("format" to "wav", "voice" to voice))
      else mapOf("model" to model, "voice" to voice, "input" to text, "instructions" to tone, "response_format" to "mp3") + if (kotlin.math.abs(speed - 1) > 0.01) mapOf("speed" to Math.round(speed.coerceIn(0.25, 4.0) * 100) / 100.0) else emptyMap()
    val r = Http.data(base.trimEnd('/') + if (this == MIMO) "/chat/completions" else "/audio/speech", "POST", Json.string(body), h, 60)
    if (r.code >= 400) throw AppError("${if (this == MIMO) "MiMo" else "OpenAI"} 語音 HTTP ${r.code}：${brief(r.body, 200)}")
    val out = if (this == OPENAI) r.body else Json.text(Json.parse(String(r.body)).asMap()["choices"].asList().firstOrNull().asMap()["message"].asMap()["audio"].asMap()["data"]).let { if (it.isEmpty()) throw AppError("MiMo 沒有回傳音訊") else Bytes.base64(it) }
    val e = AudioKind.ext(out)
    if (e.isEmpty()) throw AppError("雲端語音回傳的不是音訊")
    return out to e
  }
  companion object {
    const val MODEL = "gpt-4o-mini-tts"
    val model get() = Prefs.string("openaiTtsModel").trim().ifEmpty { MODEL }
    /** 自己填的聲音名稱 */
    val own get() = Prefs.string("openaiTtsCustomVoices").parts("[,，\\n]").map { it.trim() }.filter { it.isNotEmpty() }
    val presets = listOf(Triple("OpenAI 官方", "https://api.openai.com/v1", MODEL), Triple("SiliconFlow（CosyVoice2 / Fish）", "https://api.siliconflow.cn/v1", "FunAudioLLM/CosyVoice2-0.5B"),
      Triple("自架 CosyVoice / IndexTTS", "http://192.168.1.100:9880/v1", "cosyvoice-v2"), Triple("自架 GPT-SoVITS（OpenAI 橋接）", "http://192.168.1.100:9880/v1", "gpt-sovits"))
  }
}

// MARK: Legado httpTTS

class HttpTtsSource(val raw: Map<String, Any?>) {
  fun str(k: String) = Json.text(raw[k]).trim()
  val name get() = str("name").ifEmpty { "TTS" }
  val url get() = str("url")
  val id get() = str("id").ifEmpty { "$name|$url" }
  /** 給 JS 引擎用的書源外殼：jsLib、header、登入資訊都掛在這上面 */
  val source: BookSource by lazy { BookSource(mapOf("bookSourceUrl" to "httptts://$id", "bookSourceName" to name) + listOf("jsLib", "header", "loginUrl", "loginUi", "concurrentRate").filter { raw[it] != null }.associateWith { raw[it] }) }
}
object HttpTts {
  private const val KEY = "httpTtsSources"
  val sources get() = Json.parse(KvStore.get(KEY) ?: "[]").asList().map { HttpTtsSource(it.asMap()) }
  fun find(id: String) = sources.firstOrNull { it.id == id }
  private fun save(l: List<HttpTtsSource>) = KvStore.put(KEY, Json.string(l.sortedBy { it.name }.map { it.raw }))
  /** 單一物件、陣列、或一行一個物件 */
  fun parse(t: String): List<HttpTtsSource> {
    fun take(v: Any?): List<HttpTtsSource> = when (v) { is List<*> -> v.flatMap(::take); is Map<*, *> -> if (filled(v["url"]) != null) listOf(HttpTtsSource(v.asMap())) else emptyList(); else -> emptyList() }
    val s = t.trim('\uFEFF', ' ', '\n', '\r', '\t')
    return Json.parse(s)?.let(::take) ?: s.split('\n').flatMap { take(Json.parse(it.trim())) }
  }
  /** 同一個網址視為同一個引擎（覆蓋更新） */
  fun add(l: List<HttpTtsSource>) { var all = sources; for (s in l) all = all.filter { it.url != s.url && it.id != s.id } + s; save(all) }
  fun remove(id: String) = save(sources.filter { it.id != id })

  /** `次數/毫秒`，或單一數字＝每次間隔毫秒 */
  private val gate = HashMap<String, List<Long>>()
  private fun reserve(k: String, rate: String): Long = synchronized(gate) {
    val p = rate.split('/')
    val count = if (p.size > 1) p[0].trim().toIntOrNull() ?: 1 else 1
    val window = p.last().trim().toLongOrNull() ?: 0
    if (window <= 0 || count <= 0) return 0
    val h = (gate[k] ?: emptyList()).takeLast(count)
    val now = System.currentTimeMillis()
    val at = if (h.size >= count) maxOf(now, h[0] + window) else now
    gate[k] = h + at
    at - now
  }
  private val worker = ScriptWorker("tts")

  suspend fun synthesize(s: HttpTtsSource, text: String, speed: Double): Pair<ByteArray, String> {
    val vars = mapOf("speakText" to text, "speakSpeed" to Math.round(speed * 10).toInt().coerceIn(0, 50), "emotion" to "neutral", "emotionDesc" to "平靜自然", "emotionIntensity" to 2, "instruct" to "", "speaker" to "")
    val q = worker.run { w -> w.context(s.source).with(vars) { AnalyzedUrl.of(s.url, source = s.source, worker = w) } }
    delay(reserve(s.id, s.str("concurrentRate")))
    val r = Http.data(q.url, q.method, q.body, q.headers, 30)
    if (r.code >= 400) throw AppError("朗讀引擎回應 HTTP ${r.code}")
    if (r.body.isEmpty()) throw AppError("朗讀引擎回傳空的內容")
    var audio = r.body
    if (AudioKind.isText(audio, r.headers["content-type"] ?: "")) audio = extract(s, String(audio), r.code) ?: run { Log.add("${s.name} 回傳文字：${brief(audio, 120)}"); throw AppError("朗讀引擎回傳的不是音訊") }
    val e = AudioKind.ext(audio)
    if (e.isEmpty()) throw AppError("認不出朗讀引擎的音訊格式")
    return audio to e
  }
  /** 有些引擎回 JSON，交給 loginCheckJs 取出音訊（base64 或網址） */
  private suspend fun extract(s: HttpTtsSource, body: String, code: Int): ByteArray? {
    val js = s.str("loginCheckJs")
    if (js.isEmpty()) return null
    val wrapped = "(function(){var __b=${Json.literal(body)};var result={code:function(){return $code;},body:function(){return {string:function(){return __b;}};}};result.body.string=function(){return __b;};return (function(){$js\n})();})()"
    try {
      val v = worker.run { w -> Json.text(w.context(s.source).eval(wrapped)).trim() }
      if (v.isEmpty()) return null
      if (!v.startsWith("http")) return Bytes.base64(if (v.startsWith("data:")) v.substringAfter(',') else v).takeIf { it.isNotEmpty() }
      val q = worker.run { w -> AnalyzedUrl.of(v, source = s.source, worker = w) }
      return Http.data(q.url, q.method, q.body, q.headers, 30).takeIf { it.code < 400 && it.body.isNotEmpty() }?.body
    } catch (e: CancellationException) { throw e } catch (e: Exception) { Log.add("${s.name}：${e.say}"); return null }
  }
}

/** 聲音 ID 的寫法和 iOS 版相同：空字串＝系統語音，`edge:` `azure:` `openai:` `mimo:` `http:` `sys:` */
object Voice {
  val current get() = Prefs.string("ttsVoice")
  fun isSystem(id: String) = listOf("edge:", "azure:", "http:", "openai:", "mimo:").none(id::startsWith)
  fun name(id: String): String {
    val v = id.substringAfter(':')
    fun find(l: List<CloudVoice>) = l.firstOrNull { it.id == v }?.let { "${it.name}（${it.localeLabel}）" } ?: v
    return when (id.substringBefore(':', "")) {
      "sys" -> Prefs.string("ttsSysVoiceName_$v").ifEmpty { "系統聲音" }
      "edge" -> find(EdgeTts.builtin)
      "azure" -> find(AzureTts.known)
      "http" -> HttpTts.find(v)?.name ?: "朗讀引擎"
      "openai" -> "OpenAI " + CloudTts.OPENAI.label(v)
      "mimo" -> "MiMo " + CloudTts.MIMO.label(v)
      else -> "系統語音"
    }
  }
  fun origin(id: String) = when (id.substringBefore(':', "")) { "edge" -> "雲端 · 微軟 Edge"; "azure" -> "雲端 · Azure 語音"; "openai" -> "雲端 · OpenAI 相容"; "mimo" -> "雲端 · 小米 MiMo"; "http" -> "雲端 · 匯入朗讀引擎"; else -> "中文 · 系統語音" }
  /** 一次合成最多幾個字 */
  fun limit(id: String) = if (id.startsWith("openai:") || id.startsWith("mimo:")) 200 else 120

  suspend fun clip(id: String, text: String, speed: Double, pitch: Double): Pair<ByteArray, String> {
    val v = id.substringAfter(':')
    return when (id.substringBefore(':')) {
      "edge" -> EdgeTts.synthesize(text, v, speed.coerceIn(0.4, 2.5), pitch.coerceIn(0.5, 1.5)) to "mp3"
      "azure" -> AzureTts.synthesize(text, v, speed, pitch) to "mp3"
      "openai" -> CloudTts.OPENAI.synthesize(v, text, speed)
      "mimo" -> CloudTts.MIMO.synthesize(v, text, speed)
      else -> HttpTts.synthesize(HttpTts.find(v) ?: throw AppError("找不到這個朗讀引擎"), text, speed)
    }
  }
}
