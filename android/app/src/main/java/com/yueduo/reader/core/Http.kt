package com.yueduo.reader.core

import kotlinx.coroutines.suspendCancellableCoroutine
import okhttp3.Call
import okhttp3.Callback
import okhttp3.CookieJar
import okhttp3.Dns
import okhttp3.Headers
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.ensureActive
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

class StrResponse(val url: String, val body: String, val code: Int = 200, val headers: Map<String, String> = emptyMap())
class RawResponse(val url: String, val body: ByteArray, val code: Int, val headers: Map<String, String>)

/** 網站規定隔幾秒才能再搜 */
class SearchWait(val seconds: Int) : Exception("網站限制 $seconds 秒才能搜一次") {
  companion object {
    fun find(body: String): SearchWait? = if (listOf("搜索", "搜尋", "检索").none { it in body }) null else
      body.rx("[间間]隔\\D{0,30}?(\\d{1,3})\\s*(?:&nbsp;|<[^>]*>|\\s)*秒")?.get(1)?.toIntOrNull()?.takeIf { it > 0 }?.let { SearchWait(minOf(it, 180)) }
  }
}
/** 網站要真人驗證；只能由使用者自己在網頁裡完成 */
class SiteCheck(val url: String, val userAgent: String) : Exception("網站要求真人驗證")

object Http {
  /** App 啟動時換成這支手機網頁元件自己的識別，和驗證網頁一致 */
  @Volatile var userAgent = "Mozilla/5.0 (Linux; Android 14; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Mobile Safari/537.36"
  private val auth = setOf("authorization", "proxy-authorization", "cookie")

  /** Cookie 與重新導向自己處理（書源常要讀中途的 Set-Cookie） */
  internal var base = OkHttpClient.Builder().followRedirects(false).followSslRedirects(false).cookieJar(CookieJar.NO_COOKIES).connectTimeout(15, TimeUnit.SECONDS).readTimeout(20, TimeUnit.SECONDS).writeTimeout(20, TimeUnit.SECONDS).build()

  /** 只走 IPv4：有些影音伺服器對 IPv6 的網址簽章不認 */
  val v4 by lazy { base.newBuilder().followRedirects(true).followSslRedirects(true).dns(object : Dns { override fun lookup(hostname: String) = Dns.SYSTEM.lookup(hostname).let { l -> l.filterIsInstance<java.net.Inet4Address>().ifEmpty { l } } }).build() }
  val follow by lazy { base.newBuilder().followRedirects(true).followSslRedirects(true).build() }

  class Head(val code: Int, val data: ByteArray, val note: String)
  private fun request(url: String, h: Map<String, String>) = Request.Builder().url(url.toHttpUrlOrNull() ?: throw AppError("播放網址不對")).apply { for ((k, v) in h) if (!k.equals("host", true)) runCatching { header(k, v) } }.build()
  private suspend fun call(c: OkHttpClient, r: Request): Response = suspendCancellableCoroutine { k ->
    val x = c.newCall(r)
    k.invokeOnCancellation { x.cancel() }
    x.enqueue(object : Callback {
      override fun onFailure(call: Call, e: IOException) { if (k.isActive) k.resumeWithException(e) }
      override fun onResponse(call: Call, response: Response) { if (k.isActive) k.resume(response) else response.close() }
    })
  }
  /** 普通的 GET，讀到開頭就停；失敗時留下能看出原因的資訊 */
  suspend fun head(url: String, h: Map<String, String>): Head {
    val r = call(follow, request(url, h))
    return kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
      r.use { x ->
        val s = x.body!!.source()
        val n = if (x.code < 400) 64L else 300L
        runCatching { s.request(n) }
        val d = s.buffer.snapshot(minOf(s.buffer.size, n).toInt()).toByteArray()
        Head(x.code, d, if (x.code < 400) "" else (listOf("Server", "Via", "X-Cache", "x-tt-logid").mapNotNull { k -> x.header(k)?.let { "$k=${it.take(60)}" } } + String(d).replace('\n', ' ')).joinToString(" "))
      }
    }
  }
  /** 整個存成檔案；回傳狀態碼 */
  suspend fun download(url: String, h: Map<String, String>, to: java.io.File, c: OkHttpClient = follow, progress: (Double) -> Unit): Int {
    val r = call(c, request(url, h))
    return kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
      r.use { x ->
        if (x.code >= 400) return@withContext x.code
        val all = x.body!!.contentLength()
        var n = 0L
        var shown = 0L
        to.outputStream().use { o ->
          val i = x.body!!.byteStream()
          val b = ByteArray(65536)
          while (true) {
            kotlin.coroutines.coroutineContext.ensureActive()
            val k = i.read(b)
            if (k < 0) break
            o.write(b, 0, k)
            n += k
            if (all > 0 && n - shown > all / 100) { shown = n; progress(n.toDouble() / all) }
          }
        }
        x.code
      }
    }
  }

  fun sameOrigin(a: String, b: String): Boolean { val x = a.toHttpUrlOrNull(); val y = b.toHttpUrlOrNull(); return x != null && y != null && x.scheme == y.scheme && x.host == y.host && x.port == y.port }

  private suspend fun once(r: Request, seconds: Int): Response = suspendCancellableCoroutine { c ->
    val k = (if (seconds == 20) base else base.newBuilder().readTimeout(seconds.toLong(), TimeUnit.SECONDS).build()).newCall(r)
    c.invokeOnCancellation { k.cancel() }
    k.enqueue(object : Callback {
      override fun onFailure(call: Call, e: IOException) { if (c.isActive) c.resumeWithException(e) }
      override fun onResponse(call: Call, response: Response) { if (c.isActive) c.resume(response) else response.close() }
    })
  }

  private fun read(b: okhttp3.ResponseBody, f: (Double) -> Unit): ByteArray {
    val all = b.contentLength()
    if (all <= 0) return b.bytes()
    val o = java.io.ByteArrayOutputStream(minOf(all, 32L shl 20).toInt())
    val x = ByteArray(16384)
    b.byteStream().use { i -> while (true) { val k = i.read(x); if (k < 0) break; o.write(x, 0, k); f(o.size().toDouble() / all) } }
    return o.toByteArray()
  }
  suspend fun data(url: String, method: String = "GET", body: String? = null, headers: Map<String, String> = emptyMap(), seconds: Int = 20, bytes: ByteArray? = null, progress: ((Double) -> Unit)? = null): RawResponse {
    if (Host.pageWants(url)) return Host.pageFetch(url, method, headers, bytes ?: body?.toByteArray(), seconds)
    var raw = bytes
    var u = url
    var m = method
    var b = body
    var hs = headers
    repeat(10) {
      val at = u.toHttpUrlOrNull() ?: throw AppError("網址格式不對：${u.take(120)}")
      val h = Headers.Builder()
      // 壓縮交給連線元件自己談
      for ((k, v) in hs) if (k.lowercase() !in setOf("cookie", "accept-encoding", "content-length", "host")) runCatching { h.addUnsafeNonAscii(k.trim(), v.trim()) }
      val cookie = CookieStore.merge(CookieStore.get(u), hs.entries.firstOrNull { it.key.equals("cookie", true) }?.value ?: "")
      if (cookie.isNotEmpty()) h.addUnsafeNonAscii("Cookie", cookie)
      val send = if (m == "GET" || m == "HEAD") null else (raw?.let { String(it) } ?: b ?: "").let { t ->
        if (h["Content-Type"] == null) h.add("Content-Type", if (t.trim().let { it.startsWith("{") || it.startsWith("[") }) "application/json" else "application/x-www-form-urlencoded")
        (raw ?: t.toByteArray()).toRequestBody(null)
      }
      val r = once(Request.Builder().url(at).headers(h.build()).method(m, send).build(), seconds)
      val d = r.use { kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) { it.body?.let { x -> if (progress == null || it.code >= 300) x.bytes() else read(x, progress) } ?: ByteArray(0) } }
      CookieStore.saveResponse(u, r.headers.values("Set-Cookie"))
      val got = r.headers.names().associate { n -> n.lowercase() to r.headers.values(n).joinToString(", ") }
      val loc = got["location"]
      if (r.code in setOf(301, 302, 303, 307, 308) && loc != null) {
        val next = UrlText.absolute(u, UrlText.full(loc))
        if (!sameOrigin(u, next)) hs = hs.filterKeys { it.lowercase() !in auth }
        u = next
        if (r.code <= 303 && m != "GET" && m != "HEAD") { m = "GET"; b = null; raw = null }
        return@repeat
      }
      return RawResponse(u, d, r.code, got)
    }
    throw AppError("重新導向次數過多")
  }

  fun isChallenge(code: Int, h: Map<String, String>, d: ByteArray): Boolean {
    if (h["cf-mitigated"]?.lowercase() == "challenge") return true
    if (code !in setOf(403, 503, 429)) return false
    val s = String(d, 0, minOf(d.size, 20000))
    return listOf("challenge-platform", "cf-browser-verification", "cf_chl_", "<title>Just a moment", "Attention Required! | Cloudflare", "ddos-guard", "DDoS-Guard").any { it in s }
  }
}

object UrlText {
  private const val PLAIN = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~"
  private val unreserved = BooleanArray(256).also { a -> PLAIN.forEach { a[it.code] = true } }
  private val whole = unreserved.copyOf().also { a -> ";,/?:@&=+$!*'()#".forEach { a[it.code] = true } }

  /** 百分比編碼；已經是 %XX 的保留 */
  private fun encode(s: String, keep: BooleanArray, charset: String?): String {
    val c = Charsets2.of(charset)
    val b = s.toByteArray(c)
    fun hex(i: Int) = i < b.size && Character.digit(b[i].toInt().toChar(), 16) >= 0
    val o = StringBuilder(b.size + 16)
    fun put(x: Int) { o.append('%').append("0123456789ABCDEF"[x shr 4]).append("0123456789ABCDEF"[x and 15]) }
    var i = 0
    while (i < b.size) {
      val x = b[i].toInt() and 255
      // GBK／Big5 的第二個位元組可能落在 ASCII 範圍，要跟前一個一起編碼
      if (c != Charsets.UTF_8 && x >= 0x80 && i + 1 < b.size) { put(x); put(b[i + 1].toInt() and 255); i += 2; continue }
      if (keep[x] || x == 37 && hex(i + 1) && hex(i + 2)) o.append(x.toChar()) else put(x)
      i++
    }
    return o.toString()
  }
  fun full(s: String) = encode(s, whole, null)
  fun component(s: String, charset: String? = null) = encode(s, unreserved, charset)
  fun form(q: String, charset: String?) = q.split('&').joinToString("&") { kv -> val i = kv.indexOf('='); if (i < 0) component(kv, charset) else component(kv.substring(0, i), charset) + "=" + component(kv.substring(i + 1), charset) }
  fun query(url: String, charset: String?): String {
    val q = url.indexOf('?')
    if (q < 0) return full(url)
    val h = url.indexOf('#', q)
    return full(url.substring(0, q)) + "?" + form(if (h < 0) url.substring(q + 1) else url.substring(q + 1, h), charset) + if (h < 0) "" else full(url.substring(h))
  }
  /** 只解 %XX；不是合法編碼就原樣還回去 */
  fun decode(s: String, charset: String? = null): String {
    if ('%' !in s) return s
    val c = Charsets2.of(charset)
    val b = s.toByteArray(c)
    val o = java.io.ByteArrayOutputStream(b.size)
    var i = 0
    while (i < b.size) {
      val v = if (b[i].toInt() == 37 && i + 2 < b.size) { val x = Character.digit(b[i + 1].toInt().toChar(), 16); val y = Character.digit(b[i + 2].toInt().toChar(), 16); if (x < 0 || y < 0) -1 else x * 16 + y } else -1
      if (v >= 0) { o.write(v); i += 3 } else { o.write(b[i].toInt()); i++ }
    }
    return String(o.toByteArray(), c)
  }

  /** 相對網址 → 絕對網址；保留 Legado 的 `,{...}` 選項 */
  fun absolute(base: String, raw: String): String {
    var url = raw.trim()
    val low = url.take(12).lowercase()
    if (url.isEmpty() || url.startsWith("<") || low.startsWith("data:") || low.startsWith("javascript:")) return url
    var suffix = ""
    Rx.make(",\\s*\\{[\\s\\S]*\\}$")!!.find(url)?.let { suffix = url.substring(it.range.first); url = url.substring(0, it.range.first).trim() }
    if (url.has("^[a-zA-Z][\\w+.-]*://") || !base.has("^[a-zA-Z][\\w+.-]*://")) return url + suffix
    val u = full(url)
    return ((full(base).toHttpUrlOrNull()?.resolve(u)?.toString()) ?: runCatching { java.net.URI(full(base)).resolve(u).toString() }.getOrDefault(url)) + suffix
  }
}

/** 解析好的請求：處理 @js、{{key}}、{{page}}、<1,2>、以及網址後面的 `,{"method":…}` */
class AnalyzedUrl private constructor() {
  var url = ""; private set
  var method = "GET"; private set
  var body: String? = null; private set
  private var charset: String? = null
  var headers: Map<String, String> = emptyMap(); private set
  private var webView = false
  private var webJs: String? = null

  suspend fun send(fail: Boolean = true, sourceRegex: String? = null): StrResponse {
    // data: 網址不連網，位元組轉成十六進位交給規則（與 Legado 相同）
    if (url.startsWith("data:")) return url.rx("^data:[^,]*?;base64,([^,]*)")?.let { StrResponse(url, Bytes.hex(Bytes.base64(it[1]!!))) } ?: StrResponse(url, if (',' in url) UrlText.decode(url.substringAfter(',')) else "")
    if (webView) Host.webView(null, url, headers, webJs, sourceRegex)?.let { return StrResponse(url, it) }
    val r = Http.data(url, method, body, headers)
    if (r.code >= 400 && fail) {
      // 驗證是整站的，開首頁就好（搜尋頁多半要 POST）
      if (Http.isChallenge(r.code, r.headers, r.body)) throw SiteCheck(r.url.rx("^https?://[^/?#]+")?.get(0)?.plus("/") ?: r.url, headers.entries.firstOrNull { it.key.equals("user-agent", true) }?.value ?: Http.userAgent)
      throw AppError("HTTP ${r.code}  ${r.url.take(160)}")
    }
    val cs = charset ?: r.headers["content-type"]?.rx("charset=([\\w-]+)", true)?.get(1) ?: String(r.body, 0, minOf(r.body.size, 2048), Charsets.ISO_8859_1).rx("<meta[^>]+charset=[\"']?([\\w-]+)", true)?.get(1)
    return StrResponse(r.url, Charsets2.loose(r.body, cs), r.code, r.headers)
  }

  private class Merge { val m = LinkedHashMap<String, String>() }
  private fun Merge.add(f: Map<String, String>, login: Boolean = true) {
    for ((k, v) in f) {
      val n = k.lowercase()
      if (!login && n in setOf("authorization", "proxy-authorization", "cookie")) continue
      if (n.isEmpty() || k.any { it == '\n' || it == '\r' } || v.any { it == '\n' || it == '\r' }) continue
      m.keys.firstOrNull { it.lowercase() == n }?.let { m.remove(it) }
      m[k] = v
    }
  }

  companion object {
    /** 只能在 ScriptWorker 的執行緒上呼叫 */
    fun of(rule: String, base: String = "", key: String = "", page: Int = 1, source: BookSource? = null, worker: ScriptWorker, book: Book? = null, chapter: Chapter? = null): AnalyzedUrl {
      val o = AnalyzedUrl()
      var s = rule.trim()
      val r = book?.let { b -> AnalyzeRule("", base, source, worker).also { it.book = b; it.chapter = chapter } }
      fun js(c: String, v: Any?) = worker.context(source).eval(c, v, base, r, key, page)
      RulePiece.split(s)?.let { ps -> var cur: Any? = ""; for (p in ps) cur = if (p.js) js(p.text, cur) else p.text; s = Json.text(cur).trim() }
      if (!s.startsWith("data:")) {
        s = s.sub("<([^<>]*,[^<>]*)>") { g -> g[1]!!.split(',').let { it[(page - 1).coerceIn(0, it.size - 1)].trim() } }
        s = s.replace("searchKey", key).sub("searchPage([-+]\\d+)?") { g -> "${page + (g[1]?.replace("+", "")?.toIntOrNull() ?: 0)}" }
      }
      s = s.sub("\\{\\{([\\s\\S]*?)\\}\\}") { g -> when (val e = g[1]!!.trim()) { "key" -> key; "page" -> "$page"; else -> Json.text(js(e, null)) } }
      var own = emptyMap<String, String>()
      options(s)?.let { (head, t) ->
        val opt = Json.lenient(t).asMap()
        s = head
        opt["method"]?.let { o.method = Json.text(it).uppercase() }
        opt["body"]?.let { o.body = Json.text(it) }
        opt["charset"]?.let { o.charset = Json.text(it) }
        own = opt["headers"].let { it as? Map<*, *> ?: (it as? String)?.let(Json::lenient) }.asMap().mapValues { Json.text(it.value) }
        filled(opt["js"])?.let { c -> filled(js(c, s))?.let { s = it } }
        o.webView = Json.text(opt["webView"]).trim().lowercase().let { it.isNotEmpty() && it != "false" }
        o.webJs = filled(opt["webJs"])
      }
      val full = UrlText.absolute(base, s.trim())
      o.url = if (full.startsWith("data:")) full else UrlText.query(full, o.charset)
      // 預設 → 書源 → 登入 → 本次請求。欄位名稱不分大小寫
      val m = Merge()
      with(o) {
        m.add(mapOf("User-Agent" to Http.userAgent))
        if (source != null) {
          val h = source.str("header").trim()
          val dynamic = h.lowercase().let { it.startsWith("@js:") || it.startsWith("<js>") }
          val same = Http.sameOrigin(source.url, url)
          val piece = if (dynamic) RulePiece.split(h)?.firstOrNull()?.takeIf { it.js } else null
          if (piece != null) { if (!url.startsWith("data:")) m.add(worker.context(source).header(piece.text, base, r, key, page), same) } else m.add(source.headers)
          KvStore.get("loginHeader_${source.url}")?.let { m.add(Json.parse(it).asMap().mapValues { x -> Json.text(x.value) }, !dynamic || same) }
        }
        m.add(own)
      }
      o.headers = m.m
      o.body = o.body?.let { b -> if (b.trim().let { it.startsWith("{") || it.startsWith("[") }) b else UrlText.form(b, o.charset) }
      return o
    }
    /** 網址本身可能有逗號（data:;base64,…），所以取第一個能解析成物件的 `,{` */
    fun options(s: String): Pair<String, String>? {
      if (!s.endsWith("}") && !s.endsWith("%7d", true)) return null
      for (m in Rx.make(",\\s*(?:\\{|%7[bB])")!!.findAll(s)) {
        var rest = s.substring(m.range.first + 1).trim()
        if (rest.startsWith("%7b", true)) rest = UrlText.decode(rest)
        if (rest.endsWith("}") && Json.lenient(rest) is Map<*, *>) return s.substring(0, m.range.first).trim() to rest
      }
      return null
    }
  }
}

/** 一張網路圖片；存成一行「網址⇥標頭」 */
data class ImageRef(val url: String, val headers: Map<String, String> = emptyMap(), /** Aidoku 書源要自己重組的圖：null 不用；"null" 沒有參數 */ val process: String? = null) {
  val line get() = if (process != null) "$url\t${Json.string(headers)}\tP:$process" else if (headers.isEmpty()) url else "$url\t${Json.string(headers)}"
  companion object {
    fun of(line: String): ImageRef? { val p = line.trim().split('\t'); return if (p[0].startsWith("http") || p[0].startsWith("epubfile:") || p[0].startsWith("bookfile:") || p[0].startsWith("pdfpage:")) ImageRef(p[0], p.getOrNull(1)?.let { Json.parse(it) }.asMap().mapValues { Json.text(it.value) }, p.getOrNull(2)?.takeIf { it.startsWith("P:") }?.drop(2)) else null }
  }
}
