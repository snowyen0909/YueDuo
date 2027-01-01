package com.yueduo.reader.core

import kotlinx.coroutines.*
import org.jsoup.Jsoup
import org.jsoup.nodes.Document
import org.jsoup.nodes.Element
import org.jsoup.nodes.Node
import java.text.SimpleDateFormat
import java.util.*
import java.util.concurrent.Executors

/** 需要介面配合的動作。核心不碰畫面，由 App 設定 */
object Host {
  var toast: (String) -> Unit = {}
  var openBrowser: (url: String, title: String, html: String?) -> Unit = { _, _, _ -> }
  /** 開瀏覽器等使用者完成，回傳頁面 HTML；取消回傳 null */
  var browserAwait: suspend (url: String, title: String, html: String?) -> String? = { _, _, _ -> null }
  var verificationCode: suspend (image: String) -> String? = { null }
  var webView: suspend (html: String?, url: String, headers: Map<String, String>, js: String?, sourceRegex: String?) -> String? = { _, _, _, _, _ -> null }
  var refreshExplore: () -> Unit = {}
  var searchBook: (String) -> Unit = {}
  var inShelf: (String) -> Boolean = { false }
  /** 開網頁讓使用者自己通過真人驗證；通過回傳 true */
  /** 只認使用者驗證過的網頁的網站，由那個網頁去抓 */
  var pageWants: (String) -> Boolean = { false }
  var pageFetch: suspend (url: String, method: String, headers: Map<String, String>, body: ByteArray?, seconds: Int) -> RawResponse = { _, _, _, _, _ -> throw AppError("沒有網頁元件") }
  var solveChallenge: suspend (url: String, userAgent: String) -> Boolean = { _, _ -> false }
  /** 手機現在有沒有網路 */
  var online: () -> Boolean = { true }
  /** 漢字 → 不帶聲調的拼音 */
  var pinyin: (String) -> String? = { null }
}

/** 一條專用的執行緒，跑書源 JS 與規則解析。
 *  java.ajax 是同步的，直接停下這條執行緒等網路。不同用途各用自己的，發現頁卡在網路時不會擋到開書 */
class ScriptWorker(name: String, /** 背景檢測用：不跳提示、不開網頁 */ val silent: Boolean = false) {
  private val pool = Executors.newSingleThreadExecutor { r -> Thread(null, r, "script-$name", STACK).apply { isDaemon = true } }.asCoroutineDispatcher()
  /** 書源各有自己的 JS 環境（jsLib 只載入一次） */
  private val contexts = object : LinkedHashMap<String, ScriptContext>(8, 0.75f, true) {
    override fun removeEldestEntry(e: MutableMap.MutableEntry<String, ScriptContext>) = (size > 4 && !e.value.busy).also { if (it) e.value.close() }
  }
  suspend fun <T> run(f: (ScriptWorker) -> T): T = withContext(pool) { f(this@ScriptWorker) }
  fun context(s: BookSource?): ScriptContext = contexts.getOrPut(s?.let { it.url + "#" + it.jsLib.hashCode() } ?: "") { ScriptContext(s, this) }.also { it.source = s }

  companion object {
    /** 大型 jsLib 遞迴很深，預設堆疊不夠 */
    const val STACK = 16L shl 20
    val reader = ScriptWorker("reader")
    val preload = ScriptWorker("preload")
    val explore = ScriptWorker("explore")
    /** 詳情與目錄：章節多時解析很久，不能擋到閱讀器抓正文 */
    val detail = ScriptWorker("detail")
    val search = List(4) { ScriptWorker("search$it") }
  }
}

/** QuickJS 的薄包裝，只能在建立它的執行緒上用 */
class QuickJs(private val onMessage: (String) -> String) {
  private var p = create(ScriptWorker.STACK * 3 / 4)
  private external fun create(stack: Long): Long
  private external fun destroy(p: Long)
  private external fun setText(p: Long, name: String, value: ByteArray)
  private external fun run(p: Long, code: ByteArray): ByteArray
  @Suppress("unused") // 由 bridge.c 呼叫
  fun handle(m: ByteArray): ByteArray = onMessage(String(m)).toByteArray()
  class JsError(m: String) : Exception(m)
  fun eval(code: String): String { val r = run(p, code.toByteArray()); return if (r.isNotEmpty() && r[0].toInt() == 1) throw JsError(String(r, 1, r.size - 1)) else String(r) }
  fun set(name: String, v: String) = setText(p, name, v.toByteArray())
  fun close() { if (p != 0L) destroy(p); p = 0 }
  companion object {
    init { System.loadLibrary("ydjs") }
    /** java／cookie／cache／source 物件與相容層，和 iOS 版共用同一份（打包時從 Prelude.swift 取出） */
    val prelude: String by lazy { Res.open("prelude.js").bufferedReader().readText() }
  }
}

class ScriptContext(var source: BookSource?, private val worker: ScriptWorker) {
  private class Frame(val rule: AnalyzeRule?, val baseUrl: String, val bind: () -> Unit)
  private val js = QuickJs(::handle)
  private val stack = ArrayDeque<Frame>()
  private val nodes = HashMap<Int, Node>()
  private var seq = 0
  val busy get() = stack.isNotEmpty()
  var lastError: String? = null
  /** 取播放網址時不讓書源自己開網頁 */
  var quiet = false
  /** 額外的全域變數（朗讀引擎的 speakText 等） */
  private var extra: Map<String, Any?> = emptyMap()
  fun <T> with(v: Map<String, Any?>, f: () -> T): T { extra = v; try { return f() } finally { extra = emptyMap() } }

  init {
    script(QuickJs.prelude)
    source?.jsLib?.takeIf { it.isNotBlank() }?.let { val t = System.nanoTime(); script(rhino(it.replace("\uFEFF", ""))); Perf.since("載入 jsLib", t) }
  }
  fun close() = js.close()
  private fun script(s: String): String? = try { js.eval(s) } catch (e: QuickJs.JsError) { Log.add("JS：${e.message}"); null }

  fun eval(code: String, result: Any? = null, baseUrl: String = "", rule: AnalyzeRule? = null, key: String? = null, page: Int? = null, info: Map<String, Any?>? = null): Any? {
    val res = plain(result)
    val book = rule?.book
    val ch = rule?.chapter
    val vars = "baseUrl=${Json.literal(baseUrl)};key=${Json.literal(key ?: rule?.key ?: "")};page=${page ?: rule?.page ?: 1};" +
      "source=__mkSource(${source?.let(::sourceJson) ?: "null"});book=__mkBook(${book?.let { Json.string(it.json() + ("order" to if (Host.inShelf(it.bookUrl)) 1 else 0)) } ?: "null"});" +
      "chapter=__mkChapter(${ch?.let { Json.string(mapOf("title" to it.title, "url" to it.url, "index" to it.index)) } ?: "null"});" +
      "title=${Json.literal(ch?.title ?: "")};nextChapterUrl=${Json.literal(rule?.nextChapterUrl ?: "")};" + (info?.let { "infoMap=__mkInfo(${Json.string(it)});" } ?: "") + extra.entries.joinToString("") { "globalThis[${Json.literal(it.key)}]=${Json.string(it.value)};" }
    val bind = {
      // 字串直接交給引擎，不必把整頁 HTML 變成程式碼再解析一次
      if (res is String) { js.set("result", res); js.set("src", res) } else script("result=__mapify(${Json.string(res)});src='';")
      script(vars)
      Unit
    }
    stack += Frame(rule, baseUrl, bind)
    try {
      bind()
      js.set("__code", rhino(code))
      val o = script(RUN) ?: "N"
      if (book != null && "book." in code) script("String(book&&typeof book.type==='number'?book.type:-1)")?.toIntOrNull()?.let { if (it >= 0 && it != book.type) rule.out.type = BookKind.script(it) }
      val body = o.drop(1)
      return when (o.firstOrNull()) {
        'S' -> body
        'J' -> Json.parse(body)
        'E' -> { Log.add("JS 錯誤（${source?.name ?: ""}）：${body.take(400)}\n程式碼：${code.take(200)}"); lastError = body.substringBefore('\n'); null }
        else -> null
      }
    } finally {
      stack.removeLast()
      val outer = stack.lastOrNull()
      if (outer != null) outer.bind() else nodes.clear()
    }
  }

  // header 也可能呼叫 java.ajax。內層請求不要遞迴執行同一段 header
  private var inHeader = false
  fun header(code: String, base: String, rule: AnalyzeRule?, key: String, page: Int): Map<String, String> {
    if (inHeader) return emptyMap()
    inHeader = true
    val old = lastError
    try {
      val v = eval(code, baseUrl = base, rule = rule, key = key, page = page)
      return (v as? Map<*, *> ?: (v as? String)?.let(Json::lenient)).asMap().mapValues { Json.text(it.value) }
    } finally { inHeader = false; lastError = old }
  }

  // MARK: JS → App

  private fun handle(m: String): String {
    val j = Json.parse(m).asMap()
    val n = j["n"] as? String ?: return "N"
    return try {
      when (val r = call(n, Args(j["a"].asList()))) { null, Unit -> "N"; is String -> "S$r"; else -> "J" + Json.string(r) }
    } catch (e: Throwable) { "E" + e.say }
  }
  private class Args(private val a: List<Any?>) {
    operator fun get(i: Int) = a.getOrNull(i)
    fun s(i: Int, d: String = "") = this[i]?.let { Json.text(it) } ?: d
    fun n(i: Int) = (this[i] as? Number)?.toDouble() ?: 0.0
    fun flag(i: Int) = this[i] == true
    fun bytes(i: Int) = this[i].asList().let { l -> ByteArray(l.size) { ((l[it] as? Number)?.toInt() ?: 0).toByte() } }
  }
  private fun ints(b: ByteArray) = b.map { it.toInt() and 255 }
  private val base get() = stack.lastOrNull()?.baseUrl ?: ""
  private val home get() = base.ifEmpty { source?.url ?: "" }
  private fun <T> wait(f: suspend CoroutineScope.() -> T): T = runBlocking(block = f)

  private fun ajax(spec: String): StrResponse {
    val q = AnalyzedUrl.of(spec, home, source = source, worker = worker)
    val r = wait { try { q.send(false) } catch (e: Exception) { Log.add("ajax 失敗 ${q.url.take(160)}：${e.say}"); StrResponse(q.url, "", 0) } }
    if (quiet || source?.type == 1 || source?.type == 4) Log.add("回應 HTTP ${r.code}，${r.body.length} 字：${r.body.take(200).replace("\n", " ")}")
    return r
  }
  private fun pack(r: StrResponse) = mapOf("body" to r.body, "url" to r.url, "code" to r.code, "headers" to r.headers)
  private fun rule(c: Any?): AnalyzeRule? { val r = stack.lastOrNull()?.rule; return if (c == null) r else AnalyzeRule(c, r?.baseUrl ?: base, source, worker, r) }
  private fun keep(n: Node): Int { nodes[++seq] = n; return seq }

  private fun call(name: String, a: Args): Any? = when (name) {
    "ajax" -> ajax(a.s(0)).body
    "connect" -> pack(ajax(a.s(0)))
    "ajaxAll" -> {
      // 網址先在這條執行緒上解析好（可能含 JS），再同時下載
      val q = a[0].asList().map { AnalyzedUrl.of(Json.text(it), home, source = source, worker = worker) }
      wait { q.map { u -> async(Dispatchers.IO) { runCatching { u.send(false) }.getOrDefault(StrResponse(u.url, "", 0)) } }.awaitAll() }.map(::pack)
    }
    "get" -> vars["${source?.url ?: ""}|${a.s(0)}"] ?: ""
    "put" -> { val k = "${source?.url ?: ""}|${a.s(0)}"; a[1]?.let { vars[k] = Json.text(it) } ?: vars.remove(k); null }
    "getString" -> rule(a[1])?.getString(a.s(0), a.flag(2)) ?: ""
    "getStringList" -> rule(a[1])?.getStringList(a.s(0), a.flag(2)) ?: emptyList<String>()
    "getElements" -> { val l = rule(null)?.getElements(a.s(0)) ?: emptyList(); if (l.isNotEmpty() && l.all { it is Node }) mapOf("__ids" to l.map { keep(it as Node) }) else l.map(::plain) }
    "setContent" -> { stack.lastOrNull()?.rule?.let { it.setContent(a[0] ?: ""); if (a[1] != null) it.baseUrl = a.s(1) }; null }

    "base64Decode" -> Charsets2.loose(Bytes.base64(a.s(0)), a.s(1))
    "base64Encode" -> Bytes.base64(a.s(0).toByteArray())
    "md5Encode" -> a.s(0).md5
    "md5Encode16" -> a.s(0).md5.substring(8, 24)
    "digestHex" -> Bytes.hex(Hash.digest(a.s(0).toByteArray(), a.s(1, "MD5")))
    "encodeURI" -> UrlText.component(a.s(0), a.s(1))
    "hexDecodeToString" -> String(Bytes.hex(a.s(0)))
    "hexEncodeToString" -> Bytes.hex(a.s(0).toByteArray())
    "strToBytes" -> ints(a.s(0).toByteArray(Charsets2.of(a.s(1))))
    "bytesToStr" -> Charsets2.loose(a.bytes(0), a.s(1))
    "b64ToBytes" -> ints(Bytes.base64(a.s(0)))
    "bytesToB64" -> Bytes.base64(a.bytes(0))
    "urlDecode" -> UrlText.decode(a.s(0).replace("+", " "), a.s(1))
    "hexToBytes" -> ints(Bytes.hex(a.s(0)))
    "t2s" -> ChineseConvert.convert(a.s(0), "t2s")
    "s2t" -> ChineseConvert.convert(a.s(0), "s2t")
    "webView" -> { val h = filled(a[0]); val u = filled(a[1]) ?: home; val j = filled(a[2]); val r = filled(a[3]); val hs = source?.headers ?: emptyMap(); wait { Host.webView(h, u, hs, j, r) } ?: "" }
    "htmlFormat" -> HtmlText.format(a.s(0))
    "timeFormat" -> time(a.n(0), "yyyy-MM-dd HH:mm:ss", TimeZone.getDefault())
    "timeFormatUTC" -> time(a.n(0), a.s(1, "yyyy-MM-dd HH:mm:ss"), SimpleTimeZone(a.n(2).toInt() * 3600_000, "x"))
    "uuid" -> UUID.randomUUID().toString()
    "ua" -> Http.userAgent
    "sleep" -> { Thread.sleep(a.n(0).coerceIn(0.0, 10_000.0).toLong()); null }
    "log" -> { Log.add("[js] ${a.s(0).take(500)}"); null }
    "toast" -> { a.s(0).trim().let { if (it.isNotEmpty() && !worker.silent) Host.toast(it) }; null }
    "startBrowser" -> { if (!quiet && !worker.silent) Host.openBrowser(a.s(0), a.s(1), dataHtml(a.s(0))); null }
    "startBrowserAwait" -> { if (worker.silent) throw AppError(SourceCheck.NEED_PAGE); val u = a.s(0); val b = wait { Host.browserAwait(u, a.s(1), dataHtml(u)) } ?: throw AppError("使用者取消"); pack(StrResponse(u, b)) }
    "getVerificationCode" -> if (worker.silent) throw AppError(SourceCheck.NEED_PAGE) else wait { Host.verificationCode(a.s(0)) } ?: ""
    "refreshExplore" -> { if (!worker.silent) Host.refreshExplore(); null }
    "searchBook" -> { if (!worker.silent) Host.searchBook(a.s(0)); null }
    "deviceId" -> KvStore.get("deviceId") ?: UUID.randomUUID().toString().replace("-", "").take(16).also { KvStore.put("deviceId", it) }

    "cookieGet" -> CookieStore.get(a.s(0))
    "cookieKey" -> CookieStore.key(a.s(0), a.s(1))
    "cookieSet" -> CookieStore.set(a.s(0), a.s(1))
    "cookieReplace" -> CookieStore.replace(a.s(0), a.s(1))
    "cookieRemove" -> CookieStore.remove(a.s(0))
    "cacheGet" -> KvStore.get("cache_${a.s(0)}")
    "cachePut" -> KvStore.put("cache_${a.s(0)}", a[1]?.let { Json.text(it) }, a.n(2).toInt())
    "srcVarGet" -> KvStore.get("srcVar_${a.s(0)}") ?: ""
    "srcVarSet" -> KvStore.put("srcVar_${a.s(0)}", a[1]?.let { Json.text(it) })
    "srcGet" -> KvStore.get("src_${a.s(0)}_${a.s(1)}") ?: ""
    "srcPut" -> KvStore.put("src_${a.s(0)}_${a.s(1)}", a.s(2))
    "loginHeaderGet" -> KvStore.get("loginHeader_${a.s(0)}")
    "loginHeaderPut" -> KvStore.put("loginHeader_${a.s(0)}", a.s(1))
    "loginInfoGet" -> KvStore.get("loginInfo_${a.s(0)}")
    "loginInfoPut" -> KvStore.put("loginInfo_${a.s(0)}", a.s(1))

    "symDecrypt" -> sym(a).decrypt(SymmetricCrypto.input(a[3])).let { if (a.s(5) == "bytes") ints(it) else String(it) }
    "symEncrypt" -> sym(a).encrypt(if (a[3] is List<*>) a.bytes(3) else a.s(3).toByteArray()).let { when (a.s(5)) { "hex" -> Bytes.hex(it); "bytes" -> ints(it); "raw" -> String(it, Charsets.ISO_8859_1); else -> Bytes.base64(it) } }
    "hmac" -> Hash.hmac(a.s(1), a.s(2).toByteArray(), a.s(0).toByteArray()).let { if (a.s(3) == "base64") Bytes.base64(it) else Bytes.hex(it) }

    "jsoupParse" -> listOf(keep(HtmlText.parse(a.s(0))))
    "jsoupSelect" -> list(a[0]).filterIsInstance<Element>().flatMap { it.select(a.s(1)) }.map(::keep)
    "jsoupGet" -> node(list(a[0]), a.s(1), a.s(2))
    else -> throw AppError("不支援的函式 java.$name")
  }.let { if (it == Unit) null else it }

  private fun list(v: Any?) = (v as? List<*> ?: listOf(v)).mapNotNull { nodes[(it as? Number)?.toInt()] }
  private fun node(ns: List<Node>, what: String, k: String): Any? {
    val e = ns.mapNotNull { (it as? Document)?.body() ?: it as? Element }
    return when (what) {
      "text" -> e.joinToString(" ") { it.text() }
      "ownText" -> e.joinToString(" ") { it.ownText() }
      "html" -> e.joinToString("\n") { it.html() }
      "outerHtml" -> e.joinToString("\n") { it.outerHtml() }
      "attr" -> e.firstOrNull { it.hasAttr(k) }?.attr(k) ?: ""
      "absUrl" -> e.firstOrNull { it.hasAttr(k) }?.let { UrlText.absolute(base, it.attr(k)) } ?: ""
      "tagName" -> e.firstOrNull()?.tagName() ?: ""
      "children" -> e.flatMap { it.children() }.map(::keep)
      "parent" -> e.mapNotNull { it.parent() }.map(::keep)
      "eachText" -> e.map { it.text() }
      "eachAttr" -> e.map { it.attr(k) }
      "hasClass" -> e.any { it.hasClass(k) }.toString()
      else -> null
    }
  }
  private fun sym(a: Args): SymmetricCrypto {
    val enc = a.s(4, "utf8")
    fun b(i: Int): ByteArray? { val v = a[i] ?: return null; if (v is List<*>) return a.bytes(i); val s = Json.text(v); return if (s.isEmpty()) null else if (enc == "base64") Bytes.base64(s) else if (enc == "hex") Bytes.hex(s) else s.toByteArray() }
    return SymmetricCrypto(a.s(0, "AES/ECB/PKCS5Padding"), b(1) ?: ByteArray(0), b(2))
  }

  companion object {
    /** java.put／get：同一個書源在不同 worker 之間共用 */
    private val vars = java.util.concurrent.ConcurrentHashMap<String, String>()
    private const val RUN = """(function(){var __r;try{__r=eval(__code);}catch(e){return 'E'+String((e&&e.message)||e)+((e&&e.stack)?'\n'+e.stack:'');}
if(__r===undefined||__r===null)return 'N';
if(typeof __r==='object'){try{return 'J'+JSON.stringify(__r);}catch(e){return 'S'+String(__r);}}
return 'S'+String(__r);})()"""

    /** Rhino 接受、標準 JS 不接受的寫法：箭頭函式的解構參數沒加括號 */
    fun rhino(c: String): String = if ("=>" !in c) c else
      Rx.make("(^|[(,=:?&|!;\\s])(\\[[^\\[\\]()=;]*\\]|\\{[^{}()=;]*\\})(\\s*)=>", RegexOption.MULTILINE)!!.replace(c) { it.groupValues.let { g -> "${g[1]}(${g[2]})${g[3]}=>" } }
    /** HTML 節點轉成字串，其餘照 JSON */
    fun plain(v: Any?): Any? = when (v) { is Node -> v.outerHtml(); is List<*> -> v.map(::plain); else -> v }
    fun dataHtml(u: String): String? = u.trim().rx("^data:[^,]*?;base64,([^,]+)")?.let { String(Bytes.base64(it[1]!!)) }
    private fun sourceJson(s: BookSource) = Json.string(mapOf("bookSourceUrl" to s.url, "bookSourceName" to s.name, "bookSourceGroup" to s.group, "header" to s.str("header"), "loginUrl" to s.loginUrl))
    private fun time(ms: Double, f: String, z: TimeZone) = runCatching { SimpleDateFormat(f, Locale.US).apply { timeZone = z }.format(Date(ms.toLong())) }.getOrDefault("")
  }
}
