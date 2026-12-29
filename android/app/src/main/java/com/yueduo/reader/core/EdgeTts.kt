package com.yueduo.reader.core

import kotlinx.coroutines.*
import kotlinx.coroutines.channels.Channel
import okhttp3.*
import okio.ByteString
import java.io.ByteArrayOutputStream
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.TimeUnit
import kotlin.math.roundToInt

/** 微軟 Edge 線上神經語音（移植自 rany2/edge-tts v7.3+ 協定）。
 *  免 Azure 金鑰；屬非官方介面，微軟調整後可能失效。內容與 iOS 版一致 */
object EdgeDrm {
  private val INITIAL = uintArrayOf(
    0x6A09E667u, 0xBB67AE85u, 0x3C6EF372u, 0xA54FF53Au, 0x510E527Fu, 0x9B05688Cu, 0x1F83D9ABu, 0x5BE0CD19u,
  )
  private val STATE = uintArrayOf(
    0xFD9FBEA2u, 0x91243CE7u, 0xBE499094u, 0xCD2E1E0Au, 0x6C006F49u, 0x04BD35ABu, 0xFEB0A7E4u, 0x03EFFBD2u,
  )
  private val SCHEDULE = uintArrayOf(
    0xEB24BF9Eu, 0x1558691Fu, 0xA0C09EE2u, 0x0CFA32BAu, 0xA622EE8Cu, 0xD1DD9491u, 0xC0DD25A0u, 0xF9E70AB6u,
    0xF0C31573u, 0x7058CE4Eu, 0x7188E606u, 0x00E5AB33u, 0xD258B060u, 0x72766564u,
  )
  private val ROUNDS = uintArrayOf(
    0x428A2F98u, 0x71374491u, 0xB5C0FBCFu, 0xE9B5DBA5u, 0x3956C25Bu, 0x59F111F1u, 0x923F82A4u, 0xAB1C5ED5u,
    0xD807AA98u, 0x12835B01u, 0x243185BEu, 0x550C7DC3u, 0x72BE5D74u, 0x80DEB1FEu, 0x9BDC06A7u, 0xC19BF174u,
    0xE49B69C1u, 0xEFBE4786u, 0x0FC19DC6u, 0x240CA1CCu, 0x2DE92C6Fu, 0x4A7484AAu, 0x5CB0A9DCu, 0x76F988DAu,
    0x983E5152u, 0xA831C66Du, 0xB00327C8u, 0xBF597FC7u, 0xC6E00BF3u, 0xD5A79147u, 0x06CA6351u, 0x14292967u,
    0x27B70A85u, 0x2E1B2138u, 0x4D2C6DFCu, 0x53380D13u, 0x650A7354u, 0x766A0ABBu, 0x81C2C92Eu, 0x92722C85u,
    0xA2BFE8A1u, 0xA81A664Bu, 0xC24B8B70u, 0xC76C51A3u, 0xD192E819u, 0xD6990624u, 0xF40E3585u, 0x106AA070u,
    0x19A4C116u, 0x1E376C08u, 0x2748774Cu, 0x34B0BCB5u, 0x391C0CB3u, 0x4ED8AA4Au, 0x5B9CCA4Fu, 0x682E6FF3u,
    0x748F82EEu, 0x78A5636Fu, 0x84C87814u, 0x8CC70208u, 0x90BEFFFAu, 0xA4506CEBu, 0xBEF9A3F7u, 0xC67178F2u,
  )
  private val COEFFICIENTS = listOf(
    0xE82E91B1u to 0xB32700D0u, 0x44DE24C6u to 0x88DFF51Du, 0x3BEB65BCu to 0x29514038u, 0xC89C5933u to 0xB328CBDFu,
    0x8D1EC211u to 0xD405B4D5u, 0x314EF5D5u to 0x26E55F3Cu, 0xE92491B1u to 0x607801C6u, 0xF0A5B9D5u to 0x82B2C1FBu,
    0x06064CF3u to 0xFA51A3DAu, 0xDA79FA60u to 0x207CC464u, 0xBED20560u to 0x3C3C74F3u, 0x89F9C9F8u to 0xD2D14B61u,
    0x35FA38C6u to 0xBB04A2C1u, 0xCB49E3C6u to 0xC5626167u,
  )
  private const val ADJUST = 0xC9DC06A7u

  private fun UInt.r(n: Int) = rotateRight(n)
  private fun rol16(v: UInt) = v.rotateLeft(16)
  private fun sigma0(v: UInt) = v.r(7) xor v.r(18) xor (v shr 3)
  private fun sigma1(v: UInt) = v.r(17) xor v.r(19) xor (v shr 10)

  private fun run(st: UIntArray, w: UIntArray, from: Int = 0): UIntArray {
    var a = st[0]; var b = st[1]; var c = st[2]; var d = st[3]; var e = st[4]; var f = st[5]; var g = st[6]; var h = st[7]
    for (i in from until 64) {
      val k = if (from == 14 && i == 14) ADJUST else ROUNDS[i]
      val s1 = e.r(6) xor e.r(11) xor e.r(25)
      val ch = g xor (e and (f xor g))
      val t1 = h + s1 + ch + k + w[i]
      val s0 = a.r(2) xor a.r(13) xor a.r(22)
      val t2 = s0 + ((a and b) or (c and (a or b)))
      h = g; g = f; f = e; e = d + t1; d = c; c = b; b = a; a = t1 + t2
    }
    return uintArrayOf(a, b, c, d, e, f, g, h)
  }
  private fun expand(w: UIntArray, from: Int = 16) { for (i in from until 64) w[i] = sigma1(w[i - 2]) + w[i - 7] + sigma0(w[i - 15]) + w[i - 16] }
  private fun start(p: ByteArray): UIntArray {
    val b = p.map { it.toUByte().toUInt() }
    val w = UIntArray(64)
    w[14] = (b[0] shl 16) or (b[1] shl 8) or b[2]
    w[15] = (b[3] shl 24) or (b[4] shl 16) or (b[5] shl 8) or b[6]
    for (i in 16 until 30) {
      var v = SCHEDULE[i - 16]
      if (i - 2 >= 14) { val s = sigma1(w[i - 2]); v += if (i == 16) s xor 0x000B92C0u else s }
      if (i - 7 >= 14) v += w[i - 7]
      if (i - 15 >= 14) { val s = sigma0(w[i - 15]); v += if (i == 29) s xor 0x059C0B80u else s }
      w[i] = v
    }
    val a = sigma1(w[28]) + w[23]
    val z = sigma0(w[15]) + w[14]
    w[30] = a + z + ADJUST - ROUNDS[14]
    expand(w, 31)
    val o = run(STATE, w, 14)
    return UIntArray(8) { INITIAL[it] + o[it] }
  }
  private fun digest(d: ByteArray): ByteArray {
    val length = 57 + d.size
    val zeros = ((55 - length) % 64 + 64) % 64
    val bits = length * 8L
    val p = d.copyOfRange(7, d.size) + byteArrayOf(0x80.toByte()) + ByteArray(zeros) + ByteArray(8) { (bits shr ((7 - it) * 8)).toByte() }
    var st = start(d.copyOf(7))
    for (o in p.indices step 64) {
      val w = UIntArray(64)
      for (j in 0 until 16) for (k in 0 until 4) w[j] = (w[j] shl 8) or p[o + j * 4 + k].toUByte().toUInt()
      expand(w)
      val n = run(st, w)
      st = UIntArray(8) { st[it] + n[it] }
    }
    return ByteArray(32) { (st[it / 4] shr (24 - it % 4 * 8)).toByte() }
  }
  private fun le(b: ByteArray, at: Int): UInt = (3 downTo 0).fold(0u) { a, k -> (a shl 8) or b[at + k].toUByte().toUInt() }

  private fun cs64(data: ByteArray, sha: ByteArray): Pair<UInt, UInt> {
    val ka = le(sha, 0) or 1u
    val kb = le(sha, 4) or 1u
    val factors = listOf(ka * 0x82893933u, kb * 0x82893933u)
    val terms = COEFFICIENTS.mapIndexed { i, c -> c.first * factors[i % 2] }.toMutableList()
    val offsets = COEFFICIENTS.map { it.second }.toMutableList()
    var buf = byteArrayOf(0) + data
    while (buf.size % 4 != 0) buf += 0
    val words = (buf.indices step 4).map { le(buf, it) }.toMutableList()
    if (words.size % 2 == 1) words += 0u
    words.forEachIndexed { i, w ->
      var t = w * (if (i % 2 == 0) ka else kb)
      var o = rol16(w) * (if (i % 2 == 0) 0xEF0569FBu else 0xC31713DBu)
      if (i == 0) { t += 0xF2F90B1Au * factors[0]; o += 0x0B1A0000u }
      terms += t
      offsets += o
    }
    var swapAcc = 0u; var swapLast = 0u; var st = 0u; var acc = 0u
    for (i in terms.indices step 2) {
      val x = terms[i]
      val y = terms[i + 1]
      var t = rol16(offsets[i] + x)
      var q = t * 0x76F50F34u
      swapAcc += rol16(q) * 0xC3EFEA97u + q
      t = rol16(offsets[i + 1] + y)
      q = t * 0x1881CE3Cu
      swapLast = rol16(q) * 0x35BD1EC9u + q
      swapAcc += swapLast
      st = st * ka + x
      for (k in listOf(0xCF98B111u, 0x87085B9Fu, 0x12CEB96Du, 0x257E1D83u)) st = rol16(st) * k
      acc += st
      t = st * kb + y
      for (k in listOf(0xA27416F5u, 0xD38396FFu, 0x7C932B89u, 0xBFA49F69u)) t = rol16(t) * k
      st = t
      acc += st
    }
    return (swapLast xor st) to (swapAcc xor acc)
  }

  /** 手機時間和伺服器差幾秒 */
  @Volatile private var skew = 0.0
  private val now get() = System.currentTimeMillis() / 1000.0 + skew
  fun syncClock(date: String?): Boolean {
    val f = SimpleDateFormat("EEE, dd MMM yyyy HH:mm:ss 'GMT'", Locale.US).apply { timeZone = TimeZone.getTimeZone("GMT") }
    val d = runCatching { f.parse(date!!.trim()) }.getOrNull() ?: return false
    skew += d.time / 1000.0 - now
    return true
  }
  private fun hex(b: ByteArray) = b.joinToString("") { "%02X".format(it) }
  fun token(t: Double = now): String {
    var ticks = Math.floor(t).toLong() + 11_644_473_600
    ticks -= ticks % 300
    val data = "${ticks * 10_000_000}${EdgeTts.CLIENT}".toByteArray()
    val sha = digest(data)
    val (a, b) = cs64(data, sha)
    return hex(ByteArray(8) { ((if (it < 4) a else b) shr (it % 4 * 8)).toByte() }) + "-" + hex(sha)
  }
  fun muid() = hex(ByteArray(16).also { java.security.SecureRandom().nextBytes(it) })
}

class CloudVoice(val id: String, val name: String, val locale: String, val female: Boolean?, val styles: List<String> = emptyList()) {
  val localeLabel get() = LABELS[locale] ?: locale
  companion object {
    private val LABELS = mapOf("zh-CN" to "普通話", "zh-TW" to "台灣", "zh-HK" to "粵語", "zh-CN-liaoning" to "東北話", "zh-CN-shaanxi" to "陝西話", "zh-CN-henan" to "河南話",
      "zh-CN-shandong" to "山東話", "zh-CN-sichuan" to "四川話", "wuu-CN" to "吳語", "yue-CN" to "粵語（簡）")
    fun gender(s: String): Boolean? = when (s.trim().lowercase()) { "female", "f", "女" -> true; "male", "m", "男" -> false; else -> null }
    fun chinese(locale: String) = listOf("zh", "wuu", "yue").any(locale::startsWith)
  }
}

object EdgeTts {
  private const val HOST = "speech.platform.bing.com/consumer/speech/synthesize/readaloud"
  const val CLIENT = "6A5AA1D4EAFF4E9FB37E23D68491D6F4"
  private const val VERSION = "143.0.3650.75"
  private const val AGENT = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 Edg/143.0.0.0"
  private val LIST_HEADERS = mapOf("Sec-CH-UA" to "\" Not;A Brand\";v=\"99\", \"Microsoft Edge\";v=\"143\", \"Chromium\";v=\"143\"", "Sec-CH-UA-Mobile" to "?0", "Accept" to "*/*",
    "Sec-Fetch-Site" to "none", "Sec-Fetch-Mode" to "cors", "Sec-Fetch-Dest" to "empty", "User-Agent" to AGENT, "Accept-Language" to "en-US,en;q=0.9",)

  /** 不用等清單也能直接選 */
  private val table = listOf(
    Triple("zh-CN-XiaoxiaoNeural", "曉曉", "曉曉・溫暖自然女聲"), Triple("zh-CN-XiaoyiNeural", "曉伊", "曉伊・靈動活潑女聲"),
    Triple("zh-CN-YunjianNeural", "雲健", "雲健・沉穩播講男聲"), Triple("zh-CN-YunxiNeural", "雲希", "雲希・陽光清朗男聲"),
    Triple("zh-CN-YunxiaNeural", "雲夏", "雲夏・少年清亮男聲"), Triple("zh-CN-YunyangNeural", "雲揚", "雲揚・新聞播報男聲"),
    Triple("zh-CN-liaoning-XiaobeiNeural", "曉北", "曉北・東北風趣女聲"), Triple("zh-CN-shaanxi-XiaoniNeural", "曉妮", "曉妮・陝西溫婉女聲"),
    Triple("zh-HK-HiuGaaiNeural", "曉佳", "曉佳・粵語溫柔女聲"), Triple("zh-HK-HiuMaanNeural", "曉曼", "曉曼・粵語自然女聲"),
    Triple("zh-HK-WanLungNeural", "雲龍", "雲龍・粵語穩重男聲"), Triple("zh-TW-HsiaoChenNeural", "曉臻", "曉臻・台灣溫潤女聲"),
    Triple("zh-TW-HsiaoYuNeural", "曉雨", "曉雨・台灣清新女聲"), Triple("zh-TW-YunJheNeural", "雲哲", "雲哲・台灣沉穩男聲"),
  )
  val builtin = table.map { (id, name, style) -> CloudVoice(id, name, id.substringBeforeLast('-'), CloudVoice.gender(style.takeLast(2).take(1)), listOf(style)) }
  fun styleLabel(v: CloudVoice) = v.styles.firstOrNull() ?: "${v.name}・${v.localeLabel}"

  /** zh-CN-liaoning-XiaobeiNeural → 服務要的完整名稱 */
  fun fullName(voice: String): String {
    val v = voice.trim()
    v.rx("^([a-z]{2,}(?:-[A-Z][a-z]{3})?)-([A-Z]{2,})-(.+Neural)$")?.let { g ->
      var region = g[2]!!
      var name = g[3]!!
      val i = name.indexOf('-')
      if (i >= 0) { region += "-" + name.substring(0, i); name = name.substring(i + 1) }
      return "Microsoft Server Speech Text to Speech Voice (${g[1]}-$region, $name)"
    }
    if (v.has("^Microsoft Server Speech Text to Speech Voice \\(.+,.+\\)$")) return v
    throw AppError("無效的 Edge 語音名稱：$voice")
  }
  fun escape(s: String) = s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace("\"", "&quot;").replace("'", "&apos;")
  fun signed(v: Double) = "%+d".format(Locale.US, v.roundToInt())
  private fun ssml(escaped: String, full: String, speed: Double, pitch: Double) =
    "<speak version='1.0' xmlns='http://www.w3.org/2001/10/synthesis' xml:lang='en-US'><voice name='$full'>" +
      "<prosody pitch='${signed((pitch.coerceIn(0.5, 1.5) - 1) * 50)}Hz' rate='${signed((speed.coerceIn(0.5, 2.5) - 1) * 100)}%' volume='+0%'>$escaped</prosody></voice></speak>"

  /** 長文依位元組上限分段（先切好再跳脫，不會切到實體中間） */
  fun chunks(text: String, max: Int = 4096): List<String> {
    val out = ArrayList<String>()
    var cur = StringBuilder()
    var size = 0
    var i = 0
    val s = text.replace(Regex("[\\x00-\\x08\\x0B\\x0C\\x0E-\\x1F]"), " ")
    while (i < s.length) {
      val c = s.substring(i, s.offsetByCodePoints(i, 1))
      i += c.length
      val e = escape(c)
      val n = e.toByteArray().size
      if (size + n > max) {
        // 盡量切在換行或空白
        val k = cur.lastIndexOf("\n").let { if (it >= 0) it else cur.lastIndexOf(" ") }
        if (k > 0) { out += cur.substring(0, k).trim(); cur = StringBuilder(cur.substring(k + 1)) } else { out += cur.toString().trim(); cur = StringBuilder() }
        size = cur.toString().toByteArray().size
      }
      cur.append(e)
      size += n
    }
    out += cur.toString().trim()
    return out.filter { it.isNotEmpty() }
  }

  /** 音訊幀；結尾的空幀回傳 null */
  private fun frame(b: ByteArray): ByteArray? {
    if (b.size < 2) throw AppError("Edge 語音的資料不完整")
    val n = (b[0].toInt() and 255 shl 8) or (b[1].toInt() and 255)
    if (b.size < 2 + n) throw AppError("Edge 語音的資料不完整")
    val h = String(b, 2, n).split("\r\n").filter { ':' in it }.associate { it.substringBefore(':').trim() to it.substringAfter(':').trim() }
    val body = b.copyOfRange(2 + n, b.size)
    if (h["Path"] != "audio") throw AppError("Edge 語音回傳了別的內容")
    if (h["Content-Type"] == null && body.isEmpty()) return null
    if (h["Content-Type"] != "audio/mpeg" || body.isEmpty()) throw AppError("Edge 語音的格式不對")
    return body
  }

  private fun query() = "&Sec-MS-GEC=${EdgeDrm.token()}&Sec-MS-GEC-Version=2-$VERSION"
  private suspend fun list() = Http.data("https://$HOST/voices/list?trustedclienttoken=$CLIENT${query()}", headers = LIST_HEADERS + ("Cookie" to "muid=${EdgeDrm.muid()};"))
  /** 線上的中文聲音清單 */
  suspend fun voices(): List<CloudVoice> {
    var r = list()
    if (r.code == 403 && EdgeDrm.syncClock(r.headers["date"])) r = list()
    if (r.code != 200) throw AppError(if (r.code == 403) "Edge 語音驗證被拒絕（HTTP 403，可能是系統時間偏差或微軟改版）" else if (r.code == 429) "Edge 語音請求過於頻繁，請稍後再試（HTTP 429）" else "Edge 語音服務錯誤（HTTP ${r.code}）")
    return Json.parse(String(r.body)).asList().map { it.asMap() }.filter { CloudVoice.chinese(Json.text(it["Locale"])) }.map { j ->
      val id = Json.text(j["ShortName"])
      builtin.firstOrNull { it.id == id } ?: CloudVoice(id, filled(j["LocalName"]) ?: id.substringAfterLast('-').replace("Neural", ""), Json.text(j["Locale"]), CloudVoice.gender(Json.text(j["Gender"])))
    }
  }

  suspend fun synthesize(text: String, voice: String, speed: Double = 1.0, pitch: Double = 1.0): ByteArray {
    val full = fullName(voice)
    val l = chunks(text)
    if (l.isEmpty()) throw AppError("Edge 語音沒有可朗讀的文字")
    val out = ByteArrayOutputStream()
    for (c in l) out.write(chunk(ssml(c, full, speed, pitch)))
    return out.toByteArray()
  }

  private class ClosedEarly : Exception()
  private suspend fun chunk(body: String): ByteArray {
    var synced = false
    var retries = 0
    while (true) {
      try { return once(body) } catch (_: ClosedEarly) {
        if (retries >= 2) throw AppError("Edge 語音連線在送出音訊前中斷，請稍後再試")
        delay(500L shl retries)
        retries++
      } catch (e: AppError) { throw e } catch (e: TimeoutCancellationException) { throw AppError("Edge 語音太久沒有回應") } catch (e: CancellationException) { throw e } catch (e: Exception) {
        // 連不上多半是手機時間不準：對一次時間再試
        if (!synced) {
          synced = true
          val r = try { list() } catch (x: CancellationException) { throw x } catch (_: Exception) { null }
          if (EdgeDrm.syncClock(r?.headers?.get("date"))) continue
        }
        throw AppError("Edge 語音連線失敗：${e.say}")
      }
    }
  }

  private suspend fun once(body: String): ByteArray = withTimeout(45_000) {
    val r = Request.Builder().url("https://$HOST/edge/v1?TrustedClientToken=$CLIENT&ConnectionId=${EdgeDrm.muid().lowercase()}${query()}")
      .header("Pragma", "no-cache").header("Origin", "chrome-extension://jdiccldimpdaibmpdkjnbmckianbfold").header("User-Agent", AGENT).header("Accept-Language", "en-US,en;q=0.9").header("Cookie", "muid=${EdgeDrm.muid()};").build()
    // 文字、位元組、或結束的原因
    val got = Channel<Any>(Channel.UNLIMITED)
    val ws = client.newWebSocket(r, object : WebSocketListener() {
      override fun onMessage(webSocket: WebSocket, text: String) { got.trySend(text) }
      override fun onMessage(webSocket: WebSocket, bytes: ByteString) { got.trySend(bytes.toByteArray()) }
      override fun onClosing(webSocket: WebSocket, code: Int, reason: String) { got.trySend(ClosedEarly()) }
      override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) { got.trySend(if (response != null && response.code != 101) java.io.IOException("HTTP ${response.code}") else t) }
    })
    try {
      val ts = SimpleDateFormat("EEE MMM dd yyyy HH:mm:ss", Locale.US).apply { timeZone = TimeZone.getTimeZone("GMT") }.format(Date()) + " GMT+0000 (Coordinated Universal Time)"
      ws.send("X-Timestamp:$ts\r\nContent-Type:application/json; charset=utf-8\r\nPath:speech.config\r\n\r\n" +
        """{"context":{"synthesis":{"audio":{"metadataoptions":{"sentenceBoundaryEnabled":"true","wordBoundaryEnabled":"false"},"outputFormat":"audio-24khz-48kbitrate-mono-mp3"}}}}""" + "\r\n")
      ws.send("X-RequestId:${EdgeDrm.muid().lowercase()}\r\nContent-Type:application/ssml+xml\r\nX-Timestamp:${ts}Z\r\nPath:ssml\r\n\r\n$body")
      val audio = ByteArrayOutputStream()
      for (m in got) when (m) {
        is String -> if (m.substringBefore("\r\n\r\n").has("(^|\n)Path:\\s*turn\\.end")) {
          if (audio.size() == 0) throw AppError("Edge 語音沒有回傳任何音訊（可能是文字無法朗讀或暫時不可用）")
          return@withTimeout audio.toByteArray()
        }
        is ByteArray -> frame(m)?.let(audio::write)
        is ClosedEarly -> if (audio.size() == 0) throw m else throw AppError("Edge 語音連線提早中斷，音訊不完整")
        is Throwable -> throw m
      }
      throw ClosedEarly()
    } finally { ws.cancel() }
  }
  private val client by lazy { OkHttpClient.Builder().connectTimeout(15, TimeUnit.SECONDS).readTimeout(30, TimeUnit.SECONDS).build() }
}
