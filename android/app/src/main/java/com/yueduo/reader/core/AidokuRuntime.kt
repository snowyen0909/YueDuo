package com.yueduo.reader.core

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.DashPathEffect
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
import android.graphics.Rect
import android.graphics.RectF
import kotlinx.coroutines.*
import org.jsoup.Jsoup
import org.jsoup.nodes.*
import org.jsoup.parser.Parser
import java.text.SimpleDateFormat
import java.util.Date
import java.util.IdentityHashMap
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.Executors
import kotlin.coroutines.AbstractCoroutineContextElement
import kotlin.coroutines.CoroutineContext
import kotlin.math.roundToInt

/** 背景工作（全部書源搜尋、檢查更新）遇到真人驗證時不要跳網頁 */
class Quiet private constructor() : AbstractCoroutineContextElement(Quiet) {
  companion object Key : CoroutineContext.Key<Quiet> {
    val on: CoroutineContext get() = Quiet()
    suspend fun <T> run(on: Boolean = true, f: suspend CoroutineScope.() -> T): T = if (on) withContext(Quiet(), f) else coroutineScope(f)
  }
}

/** 通過驗證的網站要沿用驗證時的 User-Agent（Cookie 綁定 UA） */
object VerifiedHosts {
  private const val KEY = "aidoku.verifiedUA"
  private val all get() = KvStore.get(KEY)?.let(Json::parse).asMap()
  fun set(url: String, ua: String) = KvStore.put(KEY, Json.string(all + (CookieStore.domain(url) to ua)))
  fun ua(url: String): String? = all[CookieStore.domain(url)]?.let { Json.text(it) }
}

/** 書源設定：鍵名與值的寫法和 iOS 版相同。小數一定是 Double、整數是 Int，書源要分得出來 */
class AidokuSettings(val id: String) {
  private val defaults = java.util.concurrent.ConcurrentHashMap<String, Any>()
  fun setDefault(k: String, v: Any?) { if (v != null && k.isNotEmpty()) defaults[k] = v }
  fun get(k: String): Any? {
    val raw = KvStore.get("aidoku.$id.$k") ?: return defaults[k]
    if (raw.has("^-?\\d+$")) return raw.toIntOrNull() ?: raw.toDoubleOrNull()
    if (raw.has("^-?[\\d.]+([eE][-+]?\\d+)?$")) raw.toDoubleOrNull()?.let { return it }
    return when (val v = Json.parse(raw)) { is Map<*, *> -> (v["__bytes"] as? String)?.let(Bytes::base64); is List<*> -> v.map { Json.text(it) }; else -> v }
  }
  fun set(k: String, v: Any?) = KvStore.put("aidoku.$id.$k", when (v) {
    null -> null
    is ByteArray -> Json.string(mapOf("__bytes" to java.util.Base64.getEncoder().encodeToString(v)))
    is Boolean, is Int, is Long, is Double -> "$v"
    else -> Json.string(v)
  })
  fun register(l: List<Any?>) {
    for (s in l.map { it.asMap() }) {
      val k = Json.text(s["key"])
      val d = s["default"]
      when (Json.text(s["type"])) {
        "group", "page" -> register(s["items"].asList())
        "select", "picker" -> setDefault(k, (d ?: s["values"].asList().firstOrNull())?.let { Json.text(it) })
        "multi-select", "editable-list" -> setDefault(k, (d as? List<*>)?.map { Json.text(it) })
        "switch", "toggle" -> setDefault(k, d as? Boolean ?: false)
        "stepper" -> setDefault(k, (d as? Number)?.toDouble())
        "segment" -> setDefault(k, (d as? Number)?.toInt())
        "text" -> setDefault(k, d?.let { Json.text(it) })
      }
    }
  }
}

/** 執行一個 Aidoku 書源（新版 SDK，Aidoku 0.7 以上）。
 *  每個書源有自己的執行緒，網路請求直接停下來等。 */
class AidokuRuntime private constructor(val id: String, private val wasm: ByteArray, val settings: AidokuSettings) {
  private val info = parse(wasm)
  private val pool = Executors.newSingleThreadExecutor { r -> Thread(null, r, "aidoku.$id", ScriptWorker.STACK).apply { isDaemon = true } }.asCoroutineDispatcher()

  // 以下只在 pool 的執行緒上使用
  private var p = 0L
  private var mem = 0L
  private val objects = HashMap<Int, Any>()
  private var next = 1
  private var partial: ((ByteArray) -> Unit)? = null
  private var challenge: SiteCheck? = null
  private var quiet = false
  private var broken = false
  private var permits = 0
  private var period = 0L
  private val sent = ArrayDeque<Long>()

  class Info(val imports: List<String>, val exports: Set<String>)
  companion object {
    fun parse(d: ByteArray): Info {
      val l = try { String(Native.wasmInfo(d)).split('\n') } catch (_: NativeError) { throw AppError("這不是 Aidoku 書源檔") }
      return Info(l.filter { it.startsWith("i ") }.map { it.drop(2) }, l.filter { it.startsWith("e ") }.map { it.drop(2) }.toSet())
    }
    suspend fun open(id: String, wasm: ByteArray, s: AidokuSettings) = AidokuRuntime(id, wasm, s).also { r -> withContext(r.pool) { r.boot() } }
    fun jpeg(b: Bitmap): ByteArray = java.io.ByteArrayOutputStream().also { b.compress(Bitmap.CompressFormat.JPEG, 92, it) }.toByteArray()
  }
  fun has(n: String) = n in info.exports
  private fun log(s: String) = Log.add("[$id] $s")
  /** 重新安裝或移除後，等手上的事做完就收掉 */
  fun close() { runCatching { pool.executor.execute { if (p != 0L) Native.wasmClose(p); p = 0; clean(emptySet()) }; pool.close() } }

  private inner class Bridge {
    private val names = HashMap<Int, List<String>>()
    private val signs = HashMap<Int, String>()
    @Suppress("unused") fun define(i: Int, name: String, sign: String) { names[i] = name.split('.', limit = 2); signs[i] = sign }
    @Suppress("unused") fun call(i: Int, a: LongArray): Long {
      if (p == 0L && mem == 0L) throw AppError("書源還沒準備好")
      val s = signs[i]!!
      val r = dispatch(names[i]!!, Args(a, s))
      return when (s.substringAfter('>').firstOrNull()) {
        null -> 0
        'd' -> ((r as? Number)?.toDouble() ?: 0.0).toRawBits()
        'f' -> ((r as? Number)?.toFloat() ?: 0f).toRawBits().toLong()
        'l' -> (r as? Number)?.toLong() ?: 0
        else -> ((r as? Number)?.toInt() ?: -1).toLong()
      }
    }
  }
  private class Args(val a: LongArray, val s: String) {
    operator fun get(i: Int): Int = if (i < a.size) a[i].toInt() else 0
    fun f(i: Int): Double = if (i >= a.size) 0.0 else when (s[i]) { 'f' -> Float.fromBits(a[i].toInt()).toDouble(); 'd' -> Double.fromBits(a[i]); else -> a[i].toDouble() }
  }

  private fun boot() {
    if (p != 0L) Native.wasmClose(p)
    p = 0; mem = 0
    clean(emptySet())
    next = 1
    broken = false
    p = Native.wasmOpen(wasm, Bridge())
    mem = Native.wasmView(p)
    if (has("start")) call("start")
  }

  // MARK: 記憶體與物件

  private fun read(at: Int, n: Int) = if (n <= 0) ByteArray(0) else Native.wasmRead(mem, at, n)
  private fun write(at: Int, d: ByteArray, n: Int = d.size) { if (n > 0) Native.wasmWrite(mem, at, d, n) }
  private fun u32(at: Int): Int { val b = read(at, 4); return (b[0].toInt() and 255) or (b[1].toInt() and 255 shl 8) or (b[2].toInt() and 255 shl 16) or (b[3].toInt() shl 24) }
  private fun text(at: Int, n: Int) = String(read(at, n))
  /** 書源放在記憶體裡的資料：前 4 位元組是含標頭的總長度 */
  private fun encoded(at: Int) = read(at + 8, u32(at) - 8)
  private fun clean(keep: Set<Int>) { val i = objects.entries.iterator(); while (i.hasNext()) { val e = i.next(); if (e.key !in keep) { (e.value as? QuickJs)?.close(); i.remove() } } }
  private fun put(o: Any): Int { objects[next] = o; return next++ }
  private fun pack(f: PostcardWriter.() -> Unit) = put(PostcardWriter().apply(f).data)

  // MARK: 呼叫書源

  private fun call(n: String, vararg a: Int): Int = try { Native.wasmCall(p, n, a) } catch (e: Throwable) { broken = true; throw e }
  private fun result(n: String, vararg a: Int): PostcardReader {
    if (!has(n)) throw AppError("書源沒有 $n")
    val r = call(n, *a)
    if (r < 0) throw AppError(mapOf(-2 to "書源沒有這個功能", -3 to "網路錯誤", -4 to "網頁解析錯誤", -5 to "JavaScript 錯誤", -6 to "圖片處理錯誤", -8 to "JSON 解析錯誤", -9 to "資料格式錯誤")[r] ?: "書源沒有回傳結果（$r）")
    try {
      val len = u32(r)
      if (len == -1) throw AppError(text(r + 12, u32(r + 8) - 12))
      return PostcardReader(read(r + 8, len - 8))
    } finally { if (has("free_result")) runCatching { call("free_result", r) } }
  }

  /** 在書源的執行緒上跑一件事。途中產生的東西用完就清掉；執行中崩潰就重開書源。 */
  private suspend fun <T> run(name: String, empty: (T) -> Boolean = { false }, f: () -> T): T {
    val q = currentCoroutineContext()[Quiet] != null
    return withContext(pool) {
      quiet = q
      challenge = null
      if (p == 0L) boot()
      val t0 = System.nanoTime()
      val keep = objects.keys.toHashSet()
      try {
        val v = f()
        challenge?.let { if (empty(v)) throw it }
        v
      } catch (e: Throwable) {
        if (broken) { log("$name 執行中斷：${e.say}"); runCatching { boot() } }
        challenge?.let { throw it }
        throw if (e is NativeError) AppError("書源執行出錯，已重新啟動") else e
      } finally { clean(keep); Perf.since("Aidoku $name", t0) }
    }
  }

  private fun mangas(r: PostcardReader) = r.list { AManga.read(this) } to r.bool()
  suspend fun search(q: String, page: Int, filters: List<AFilter> = emptyList()) = run("搜尋", { it.first.isEmpty() }) { mangas(result("get_search_manga_list", put(q), page, pack { list(filters) { it.write(this) } })) }
  suspend fun list(l: AListing, page: Int) = run("清單", { it.first.isEmpty() }) { mangas(result("get_manga_list", pack { l.write(this) }, page)) }
  suspend fun update(m: AManga) = run("詳情與目錄") { AManga.read(result("get_manga_update", pack { m.write(this) }, 1, 1)) }
  suspend fun pages(m: AManga, c: AChapter): List<APage> = run("章節內容", { it.isEmpty() }) {
    result("get_page_list", pack { m.write(this) }, pack { c.write(this) }).list { APage.read(this) }.mapNotNull { x -> if (x !is APage.Raw) x else ((objects[x.id] as? ByteArray) ?: image(x.id)?.let(::jpeg))?.let { APage.Data(it) } }
  }
  suspend fun home(onPartial: (List<AHomeSection>) -> Unit): List<AHomeSection> = run("首頁", { l -> l.all { it.isEmpty } }) {
    var cur = emptyList<AHomeSection>()
    partial = { d -> try { cur = AHomeSection.merge(cur, d); onPartial(cur) } catch (e: Exception) { log("首頁資料解析失敗：${e.say}") } }
    try { result("get_home").list { AHomeSection.read(this) }.ifEmpty { cur } } finally { partial = null }
  }
  suspend fun listings() = run("清單列表") { result("get_listings").list { AListing.read(this) } }
  suspend fun imageRequest(url: String, ctx: Map<String, String>?): Pair<String, Map<String, String>> = if (!has("get_image_request")) url to emptyMap() else run("圖片請求") {
    val q = objects[result("get_image_request", pack { string(url) }, ctx?.let { c -> pack { map(c) } } ?: -1).i32()] as? NetRequest
    (q?.url ?: url) to (q?.headers?.toMap() ?: emptyMap())
  }
  /** 書源自己重組被打亂的圖 */
  suspend fun process(d: ByteArray, code: Int, headers: Map<String, String>, url: String, request: Map<String, String>, ctx: Map<String, String>?): Bitmap = run("重組圖片") {
    val img = put(d)
    val resp = pack { int(code); map(headers); option(url) { string(it) }; map(request); i32(img) }
    image(result("process_page_image", resp, ctx?.let { c -> pack { map(c) } } ?: -1).i32())?.let { if (it.isMutable) it.copy(Bitmap.Config.ARGB_8888, false) else it } ?: throw AppError("書源處理圖片失敗")
  }
  suspend fun basicLogin(k: String, u: String, w: String) = run("登入") { result("handle_basic_login", pack { string(k) }, pack { string(u) }, pack { string(w) }).bool() }
  suspend fun webLogin(k: String, c: Map<String, String>): Boolean { val l = c.toSortedMap(); return run("登入") { result("handle_web_login", pack { string(k) }, pack { strings(l.keys.toList()) }, pack { strings(l.values.toList()) }).bool() } }
  suspend fun notify(n: String) { if (n.isNotEmpty() && has("handle_notification")) run("通知") { call("handle_notification", pack { string(n) }) } }

  // MARK: 書源呼叫 App

  private class NetRequest(val method: String) {
    var url: String? = null
    val headers = LinkedHashMap<String, String>()
    var body: ByteArray? = null
    var seconds = 30.0
    @Volatile var reply: RawResponse? = null
  }
  private class Board(val bitmap: Bitmap) { val canvas = Canvas(bitmap); var transform: (Canvas) -> Unit = {} ; inline fun draw(f: Canvas.() -> Unit) { val n = canvas.save(); transform(canvas); canvas.f(); canvas.restoreToCount(n) } }

  private fun decode(d: ByteArray): Bitmap? = BitmapFactory.decodeByteArray(d, 0, d.size)
  /** 圖片第一次用到才解碼 */
  private fun image(i: Int): Bitmap? = when (val o = objects[i]) { is Board -> o.bitmap; is Bitmap -> o; is ByteArray -> decode(o)?.also { objects[i] = it }; else -> null }

  private fun dispatch(n: List<String>, a: Args): Any? = when (n[0]) {
    "env" -> env(n[1], a)
    "std" -> std(n[1], a)
    "defaults" -> defaults(n[1], a)
    "net" -> net(n[1], a)
    "html" -> html(n[1], a)
    "canvas" -> canvas(n[1], a)
    "js" -> js(n[1], a)
    else -> { log("不支援 ${n.joinToString(".")}"); -1 }
  }

  private fun env(n: String, a: Args): Any? {
    when (n) {
      "print" -> log(text(a[0], a[1]))
      "sleep" -> Thread.sleep(a[0].coerceIn(0, 30) * 1000L)
      "send_partial_result" -> partial?.let { if (a[0] != 0) it(encoded(a[0])) }
      "abort" -> throw AppError("書源自己停下來了")
    }
    return null
  }
  private fun bytes(i: Int) = objects[i].let { it as? ByteArray ?: (it as? String)?.toByteArray() }

  private fun std(n: String, a: Args): Any? = when (n) {
    "destroy" -> { (objects.remove(a[0]) as? QuickJs)?.close(); null }
    "buffer_len" -> bytes(a[0])?.size ?: -1
    "read_buffer" -> bytes(a[0])?.let { b -> if (a[2] > b.size) -2 else { write(a[1], b, a[2]); 0 } } ?: -1
    "current_date" -> System.currentTimeMillis() / 1000.0
    "utc_offset" -> -TimeZone.getDefault().getOffset(System.currentTimeMillis()) / 1000
    "parse_date" -> {
      val loc = text(a[4], a[5])
      val tz = text(a[6], a[7])
      runCatching { SimpleDateFormat(text(a[2], a[3]), if (loc.isEmpty() || loc == "current") Locale.US else Locale.forLanguageTag(loc.replace('_', '-'))).apply { timeZone = if (tz.isEmpty() || tz == "current") TimeZone.getDefault() else TimeZone.getTimeZone(tz) }.parse(text(a[0], a[1]).trim())?.time?.div(1000.0) }.getOrNull() ?: -5.0
    }
    else -> -1
  }

  private fun defaults(n: String, a: Args): Any? {
    val k = text(a[0], a[1])
    if (n == "get") {
      val v = settings.get(k) ?: return -2
      if (v is ByteArray) return put(v)
      return pack { when (v) { is Int -> i32(v); is Double -> f32(v); is List<*> -> strings(v.map { Json.text(it) }); is Boolean -> bool(v); else -> string(Json.text(v)) } }
    }
    if (a[2] == 6) { settings.set(k, null); return 0 }
    val d = encoded(a[3])
    val r = PostcardReader(d)
    settings.set(k, when (a[2]) { 0 -> d; 1 -> r.bool(); 2 -> r.i32(); 3 -> r.f32(); 4 -> r.string(); 5 -> r.strings(); else -> return -4 })
    return 0
  }

  // MARK: net

  private fun net(n: String, a: Args): Any? {
    when (n) {
      "init" -> return listOf("GET", "POST", "PUT", "HEAD", "DELETE", "PATCH", "OPTIONS", "CONNECT", "TRACE").getOrNull(a[0])?.let { put(NetRequest(it)) } ?: -3
      "set_rate_limit" -> { permits = a[0]; period = a[1] * 1000L * (if (a[2] == 1) 60 else if (a[2] == 2) 3600 else 1); return null }
      "send_all" -> {
        val rs = (0 until maxOf(a[1], 0)).map { objects[u32(a[0] + it * 4)] as? NetRequest }
        val ready = rs.filterNotNull().filter { it.url != null }
        ready.forEach { _ -> waitRate() }
        runBlocking(Dispatchers.IO) { ready.map { r -> launch { fetch(r) } }.joinAll() }
        ready.forEach(::recheck)
        var bad = false
        rs.forEachIndexed { k, r -> val c = if (r == null) -1 else if (r.url == null) -9 else if (r.reply != null) 0 else -10; if (c != 0) bad = true; write(a[0] + k * 4, ByteArray(4) { (c shr (8 * it)).toByte() }) }
        return if (bad) -10 else 0
      }
    }
    val r = objects[a[0]] as? NetRequest ?: return -1
    val g = r.reply
    return when (n) {
      "set_url" -> text(a[1], a[2]).let { if (it.isEmpty()) -2 else { r.url = UrlText.full(it); 0 } }
      "set_header" -> text(a[1], a[2]).let { if (it.isEmpty()) -2 else { r.headers[it] = text(a[3], a[4]); 0 } }
      "set_body" -> if (a[2] <= 0) -2 else { r.body = read(a[1], a[2]); 0 }
      "set_timeout" -> { r.seconds = a.f(1); 0 }
      "send" -> if (r.url == null) -9 else { waitRate(); runBlocking { fetch(r) }; if (r.reply == null) -10 else { recheck(r); 0 } }
      "data_len" -> g?.body?.size ?: -7
      "read_data" -> g?.body?.let { if (a[2] > it.size) -6 else { write(a[1], it, a[2]); 0 } } ?: -7
      "get_image" -> g?.let { put(it.body) } ?: -7
      "get_status_code" -> g?.code ?: -8
      "get_url" -> g?.let { put(it.url) } ?: -8
      "get_header" -> if (g == null) -8 else g.headers[text(a[1], a[2]).lowercase()]?.let(::put) ?: -7
      "html" -> g?.let { put(plain(Jsoup.parse(Charsets2.decode(it.body, it.headers["content-type"]?.rx("charset=([\\w-]+)", true)?.get(1)), it.url))) } ?: -7
      else -> -1
    }
  }
  private fun plain(d: Document) = d.apply { outputSettings().prettyPrint(false) }
  private fun waitRate() {
    if (permits <= 0 || period <= 0) return
    while (true) {
      val now = System.currentTimeMillis()
      while (sent.isNotEmpty() && now - sent.first() >= period) sent.removeFirst()
      if (sent.size < permits) { sent += now; return }
      Thread.sleep(maxOf(period - (now - sent.first()), 50))
    }
  }
  private suspend fun fetch(r: NetRequest) {
    val url = r.url!!
    val h = LinkedHashMap(r.headers)
    val k = h.keys.firstOrNull { it.equals("user-agent", true) } ?: "User-Agent"
    h[k] = VerifiedHosts.ua(url) ?: h[k] ?: Http.userAgent
    r.reply = try { Http.data(url, r.method, headers = h, seconds = r.seconds.coerceIn(1.0, 120.0).toInt(), bytes = r.body) } catch (e: Exception) { if (e is CancellationException) throw e; log("網路錯誤 ${url.take(160)}：${e.say}"); null }
  }
  /** 被擋下來要求驗證：開網頁讓使用者自己通過，過了才重送 */
  private fun recheck(r: NetRequest) {
    val g = r.reply ?: return
    if (!Http.isChallenge(g.code, g.headers, g.body)) return
    val u = r.url!!
    // 驗證頁會核對瀏覽器的真實版本，所以用手機網頁元件自己的識別，不用書源寫的
    val ua = Http.userAgent
    log("網站要求真人驗證：${u.take(160)}")
    if (challenge == null && !quiet && runBlocking { Host.solveChallenge(u, ua) }) {
      VerifiedHosts.set(u, ua)
      runBlocking { fetch(r) }
      if (r.reply?.let { Http.isChallenge(it.code, it.headers, it.body) } != true) return
      log("驗證頁通過了，但網站仍然擋 App 的連線（HTTP ${r.reply?.code}，Cookie：${CookieStore.parse(CookieStore.get(u)).keys.joinToString(",")}）")
      throw AppError("驗證通過了，但網站仍然擋下 App 的連線，請稍後再試")
    }
    challenge = SiteCheck(u, ua)
  }

  // MARK: html

  private fun attr(e: Element, k: String): String? {
    if (k.startsWith("abs:")) return attr(e, k.drop(4))?.let { if (it.isEmpty()) it else UrlText.absolute(e.baseUri(), it) }
    return if (e.hasAttr(k)) e.attr(k) else null
  }
  private fun whole(n: Node): String = if (n is TextNode) n.wholeText else n.childNodes().joinToString("", transform = ::whole)

  private fun html(n: String, a: Args): Any? {
    when (n) {
      "parse", "parse_fragment" -> { val s = text(a[0], a[1]); val b = text(a[2], a[3]); return put(plain(if (n == "parse") Jsoup.parse(s, b) else Jsoup.parseBodyFragment(s, b))) }
      "escape" -> return put(text(a[0], a[1]).replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;"))
      "unescape" -> return put(Parser.unescapeEntities(text(a[0], a[1]), false))
    }
    val o = objects[a[0]] ?: return -1
    @Suppress("UNCHECKED_CAST") val list = o as? List<Node>
    val node = o as? Node
    val el = o as? Element
    fun one(x: Node?) = x?.let(::put) ?: -5
    val all = list ?: listOfNotNull(node)
    when (n) {
      "kind" -> return when (o) { is Document -> 7; is Element -> 5; is List<*> -> 6; is Comment -> 4; is TextNode -> 2; is Node -> 1; else -> 0 }
      "size" -> return list?.size ?: -1
      "first" -> return if (list == null) -1 else one(list.firstOrNull())
      "last" -> return if (list == null) -1 else one(list.lastOrNull())
      "get" -> return if (list == null) -1 else one(list.getOrNull(a[1]))
      "select", "select_first" -> {
        val q = text(a[1], a[2])
        if (q.isEmpty()) return -2
        if (all.isEmpty()) return -5
        try {
          if (n == "select_first") return one(all.firstNotNullOfOrNull { (it as? Element)?.selectFirst(q) })
          val seen = IdentityHashMap<Node, Unit>()
          return put(all.filterIsInstance<Element>().flatMap { it.select(q) }.filter { seen.put(it, Unit) == null })
        } catch (e: Exception) { log("選擇器錯誤「$q」：${e.say}"); return -4 }
      }
      "attr" -> { val k = text(a[1], a[2]); return put(all.firstNotNullOfOrNull { (it as? Element)?.let { e -> attr(e, k) } } ?: "") }
      "text" -> return put(all.map { (it as? Element)?.text() ?: (it as? TextNode)?.text() ?: "" }.filter { it.isNotEmpty() || list == null }.joinToString(" "))
      "untrimmed_text" -> return put(all.joinToString("", transform = ::whole))
      "outer_html" -> return put(all.joinToString("\n") { it.outerHtml() })
      "html" -> return if (list == null && el == null) -5 else put(all.filterIsInstance<Element>().joinToString("\n") { it.html() })
      "remove" -> { all.forEach { it.remove() }; return 0 }
      "base_uri" -> return put((node ?: list?.firstOrNull())?.baseUri() ?: "")
    }
    if (node == null) return -1
    when (n) {
      "child_nodes" -> return put(node.childNodes().toList())
      "parent" -> return one(node.parent())
      "siblings" -> return put(if (el != null) el.siblingElements().toList() else node.parent()?.childNodes()?.filter { it !== node } ?: emptyList())
      "next" -> return one(if (el != null) el.nextElementSibling() else node.nextSibling())
      "previous" -> return one(if (el != null) el.previousElementSibling() else node.previousSibling())
      "data" -> return when (node) { is Comment -> put(node.data); is TextNode -> put(node.wholeText); is Element -> put(node.data().ifEmpty { node.text() }); else -> -1 }
    }
    if (el == null) return if (n == "has_attr") 0 else -1
    fun s(i: Int) = text(a[i], a[i + 1])
    when (n) {
      "children" -> return put(el.children().toList())
      "has_attr" -> return if (attr(el, s(1)) == null) 0 else 1
      "set_attr" -> s(3).let { if (it.isEmpty()) el.removeAttr(s(1)) else el.attr(s(1), it) }
      "remove_attr" -> el.removeAttr(s(1))
      "set_text" -> el.text(s(1))
      "set_html" -> el.html(s(1))
      "prepend" -> el.prepend(s(1))
      "append" -> el.append(s(1))
      "own_text" -> return put(el.ownText())
      "id" -> return put(el.id())
      "tag_name" -> return put(el.tagName())
      "class_name" -> return put(el.className())
      "has_class" -> return if (el.hasClass(s(1))) 1 else 0
      "add_class" -> el.addClass(s(1))
      "remove_class" -> el.removeClass(s(1))
      else -> return -1
    }
    return 0
  }

  // MARK: canvas

  private fun canvas(n: String, a: Args): Any? {
    when (n) {
      "new_context" -> { val w = a.f(0).roundToInt(); val h = a.f(1).roundToInt(); return if (w !in 1..20000 || h !in 1..60000) -6 else try { put(Board(Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888))) } catch (_: OutOfMemoryError) { -6 } }
      "new_font", "system_font", "load_font" -> return put("font")
      "new_image" -> return decode(read(a[0], a[1]))?.let(::put) ?: -3
      "get_image_data" -> return (objects[a[0]] as? ByteArray)?.let(::put) ?: image(a[0])?.let { b -> put(java.io.ByteArrayOutputStream().also { b.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()) } ?: -2
      "get_image_width" -> return (image(a[0])?.width ?: 0).toDouble()
      "get_image_height" -> return (image(a[0])?.height ?: 0).toDouble()
    }
    val c = objects[a[0]] as? Board ?: return -1
    fun argb(r: Double, g: Double, b: Double, o: Double): Int { fun x(v: Double): Int { return (v * 255).roundToInt().coerceIn(0, 255) }; return Color.argb(x(o), x(r), x(g), x(b)) }
    fun put(b: Bitmap, from: Rect?, x: Double, y: Double, w: Double, h: Double, copy: Boolean) {
      val same = (from?.width() ?: b.width).toDouble() == w && (from?.height() ?: b.height).toDouble() == h
      c.draw { drawBitmap(b, from, RectF(x.toFloat(), y.toFloat(), (x + w).toFloat(), (y + h).toFloat()), Paint(if (same) 0 else Paint.FILTER_BITMAP_FLAG).apply { if (copy) xfermode = PorterDuffXfermode(PorterDuff.Mode.SRC) }) }
    }
    when (n) {
      "set_transform" -> { val x = a.f(1).toFloat(); val y = a.f(2).toFloat(); val sx = a.f(3).toFloat(); val sy = a.f(4).toFloat(); val r = Math.toDegrees(a.f(5)).toFloat(); c.transform = { it.translate(x, y); it.scale(sx, sy); it.rotate(r) } }
      "copy_image" -> {
        val i = image(a[1]) ?: return -2
        val x = a.f(2).roundToInt()
        val y = a.f(3).roundToInt()
        val s = Rect(x, y, x + a.f(4).roundToInt(), y + a.f(5).roundToInt())
        if (s.width() <= 0 || s.height() <= 0) return -4
        if (s.intersect(0, 0, i.width, i.height)) put(i, s, a.f(6), a.f(7), a.f(8), a.f(9), true)
      }
      "draw_image" -> put(image(a[1]) ?: return -2, null, a.f(2), a.f(3), a.f(4), a.f(5), false)
      "fill" -> { val k = path(encoded(a[1])); c.draw { drawPath(k, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = argb(a.f(2), a.f(3), a.f(4), a.f(5)) }) } }
      "stroke" -> {
        val k = path(encoded(a[1]))
        val r = PostcardReader(encoded(a[2]))
        val q = Paint(Paint.ANTI_ALIAS_FLAG).apply {
          style = Paint.Style.STROKE
          color = argb(r.f32(), r.f32(), r.f32(), r.f32())
          strokeWidth = r.f32().toFloat()
          strokeCap = when (r.int()) { 0 -> Paint.Cap.ROUND; 1 -> Paint.Cap.SQUARE; else -> Paint.Cap.BUTT }
          strokeJoin = when (r.int()) { 0 -> Paint.Join.ROUND; 1 -> Paint.Join.BEVEL; else -> Paint.Join.MITER }
          strokeMiter = r.f32().toFloat()
          val dash = r.list { f32().toFloat() }
          val phase = r.f32().toFloat()
          if (dash.size > 1) pathEffect = DashPathEffect(dash.let { if (it.size % 2 == 1) it + it else it }.toFloatArray(), phase)
        }
        c.draw { drawPath(k, q) }
      }
      "draw_text" -> { val q = Paint(Paint.ANTI_ALIAS_FLAG).apply { textSize = a.f(3).toFloat(); color = argb(a.f(7), a.f(8), a.f(9), a.f(10)) }; val t = text(a[1], a[2]); c.draw { drawText(t, a.f(4).toFloat(), a.f(5).toFloat() - q.ascent(), q) } }
      "get_image" -> return put(c.bitmap.copy(Bitmap.Config.ARGB_8888, false))
      else -> return -1
    }
    return 0
  }
  private fun path(d: ByteArray): Path {
    val r = PostcardReader(d)
    val p = Path()
    fun f() = r.f32().toFloat()
    repeat(r.int()) {
      when (r.int()) {
        0 -> p.moveTo(f(), f())
        1 -> p.lineTo(f(), f())
        2 -> { val x = f(); val y = f(); p.quadTo(f(), f(), x, y) }
        3 -> { val x = f(); val y = f(); p.cubicTo(f(), f(), f(), f(), x, y) }
        4 -> { val x = f(); val y = f(); val k = f(); p.arcTo(RectF(x - k, y - k, x + k, y + k), Math.toDegrees(r.f32()).toFloat(), Math.toDegrees(r.f32()).toFloat()) }
        5 -> p.close()
        else -> throw AppError("路徑格式錯誤")
      }
    }
    return p
  }

  // MARK: js

  private fun js(n: String, a: Args): Any? {
    if (n == "context_create") return put(QuickJs { "null" })
    val c = objects[a[0]] as? QuickJs ?: run { log("尚未支援 js.$n"); return -1 }
    val s = text(a[1], a[2])
    return try {
      when (n) {
        "context_eval" -> put(c.eval(s))
        "context_eval_async" -> {
          c.set("__code", s)
          c.eval("globalThis.__r=null;Promise.resolve((0,eval)(__code)).then(function(v){__r=[v]},function(e){__r=null})")
          if (c.eval("__r!==null") == "true") put(c.eval("__r[0]")) else -3
        }
        "context_get" -> { val k = Json.literal(s); if (c.eval("typeof globalThis[$k]") == "undefined") (-3) else put(c.eval("globalThis[$k]")) }
        else -> -1
      }
    } catch (e: QuickJs.JsError) { log("JS 錯誤：${e.message}"); -3 }
  }
}
