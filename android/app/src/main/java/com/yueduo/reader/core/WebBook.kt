package com.yueduo.reader.core

import kotlinx.coroutines.*
import org.jsoup.nodes.Element
import java.io.File
import java.util.Collections
import java.util.concurrent.ConcurrentHashMap

/** 搜尋 → 詳情 → 目錄 → 正文。下載不佔用腳本執行緒，只有解析在 worker 上跑 */
class WebBook(private val source: BookSource, private val worker: ScriptWorker) {
  private suspend fun fetch(url: String, key: String = "", page: Int = 1, fail: Boolean = true, regex: String? = null, book: Book? = null, chapter: Chapter? = null): StrResponse {
    val q = worker.run { AnalyzedUrl.of(url, source.url, key, page, source, it, book, chapter) }
    val check = source.str("loginCheckJs").trim().cut("^(<js>|@js:)").cut("</js>$")
    if (check.isEmpty() || q.url.startsWith("data:")) return q.send(fail, regex)
    // 登入檢查：書源看過回應，可以換成重新取得的
    val r = q.send(false, regex)
    val out = worker.run { w ->
      val j = Json.string(mapOf("body" to r.body, "url" to r.url, "code" to r.code, "headers" to r.headers))
      val code = "result=__legado.resp($j);java.getStrResponse=function(){return __legado.resp(__legado.call('connect',[${Json.literal(url)}]));};\n" +
        "var __o=eval(${Json.literal(ScriptContext.rhino(check))});\n__o&&typeof __o.body==='function'?{body:String(__o.body()),url:String(__o.url()),code:__o.code()}:null"
      val m = w.context(source).eval(code, baseUrl = r.url, key = key, page = page) as? Map<*, *> ?: return@run r
      StrResponse(filled(m["url"]) ?: r.url, Json.text(m["body"]), (m["code"] as? Number)?.toInt() ?: r.code, r.headers)
    }
    if (out.code >= 400 && fail) throw AppError("HTTP ${out.code}  ${out.url.take(160)}")
    return out
  }
  private fun rule(w: ScriptWorker, r: StrResponse, b: Book? = null, c: Chapter? = null) = AnalyzeRule(r.body, r.url, source, w).also { it.book = b; it.chapter = c }

  // MARK: 搜尋與發現

  suspend fun search(key: String, page: Int = 1): List<Book> {
    if (source.searchUrl.isEmpty()) return emptyList()
    return SearchForms.run(key, SearchForms.charset(source), source.url, page) { k ->
      val r = fetch(source.searchUrl, k, page)
      list(r, source.rule("ruleSearch"), k).also { if (it.isEmpty()) SearchWait.find(r.body)?.let { w -> throw w } }
    }
  }
  suspend fun explore(url: String, page: Int) = list(fetch(url, page = page), source.ruleExplore, null)

  private suspend fun list(res: StrResponse, r: Map<String, String>, key: String?): List<Book> = worker.run { w ->
    val a = rule(w, res).also { it.key = key }
    a.getElements(r["bookList"] ?: "").mapNotNull { e ->
      val c = a.child(e)
      fun g(k: String) = c.getString(r[k] ?: "")
      val name = HtmlText.clean(g("name"))
      if (name.isEmpty()) return@mapNotNull null
      val links = BookLinks.inside(e, name, res.url)
      val b = Book(name = name, author = author(g("author")), bookUrl = c.getString(r["bookUrl"] ?: "", true).ifEmpty { links.firstOrNull() ?: res.url }, coverUrl = c.getString(r["coverUrl"] ?: "", true), intro = HtmlText.format(g("intro")),
        kind = g("kind").replace("\n", ","), lastChapter = g("lastChapter"), wordCount = g("wordCount"), origin = source.url, originName = source.name, type = source.type)
      // 聚合書源：一個書源裡有小說、聽書、漫畫
      (if (source.type != 0) b else b.copy(type = (e as? Map<*, *>)?.let { BookKind.of(Json.text(it["tab"])) } ?: BookKind.guess(b) ?: 0)).also { BookLinks.remember(it, links) }
    }
  }

  /** JS 產生的分類會存起來，下次直接用；refresh 才重跑 */
  suspend fun kinds(refresh: Boolean): List<ExploreKind> {
    var raw = source.exploreUrl.trim()
    if (raw.isEmpty()) return emptyList()
    RulePiece.split(raw)?.let { ps ->
      val key = "exploreKinds_${source.url}"
      val hash = raw.md5
      val hit = if (refresh) null else KvStore.get(key)?.let(Json::parse).asMap().takeIf { it["h"] == hash }?.get("v") as? String
      raw = if (!hit.isNullOrEmpty()) hit else worker.run { w ->
        val c = w.context(source)
        c.lastError = null
        var cur: Any? = ""
        for (p in ps) cur = if (p.js) c.eval(p.text, cur, source.url) else p.text
        if (cur == null) c.lastError?.let { throw AppError(it) }
        Json.text(cur).trim()
      }.also { if (it.isNotEmpty()) KvStore.put(key, Json.string(mapOf("h" to hash, "v" to it))) }
    }
    if (raw.startsWith("[")) (Json.parse(raw) as? List<*>)?.let { l -> return l.mapNotNull { ExploreKind.of(it.asMap()) } }
    return raw.parts("(&&|\\n)+").map { it.trim() }.filter { it.isNotEmpty() }.map { l -> val i = l.indexOf("::"); if (i < 0) ExploreKind(l, "") else ExploreKind(l.substring(0, i).trim(), l.substring(i + 2).trim()) }
  }
  /** 發現頁按鈕、下拉選單的動作；登入頁按鈕也走這裡（[prefix] 放書源的登入函式） */
  suspend fun action(code: String, info: Map<String, Any?> = emptyMap(), prefix: String = "", result: Any? = null) {
    var c = code.trim()
    if (c.startsWith("{{") && c.endsWith("}}")) c = c.substring(2, c.length - 2)
    if (c.isEmpty()) return
    worker.run { w ->
      val x = w.context(source)
      x.lastError = null
      x.eval(prefix + "\n" + c, result, source.url, info = info)
      x.lastError?.let { throw AppError(it) }
    }
  }

  // MARK: 詳情與目錄

  suspend fun info(b: Book): Pair<Book, StrResponse> {
    val res = fetch(b.bookUrl, book = b)
    val r = source.rule("ruleBookInfo")
    return worker.run { w ->
      val a = rule(w, res, b)
      r["init"]?.takeIf { it.isNotEmpty() }?.let { i -> a.getElements(i).firstOrNull()?.let(a::setContent) }
      fun take(k: String, old: String, f: (String) -> String = { it }) = if (k in b.customFields) old else f(a.getString(r[k] ?: "")).ifEmpty { old }
      val n = b.copy(name = take("name", b.name, HtmlText::clean), author = take("author", b.author, ::author), intro = take("intro", b.intro) { HtmlText.format(it) }, kind = take("kind", b.kind) { it.replace("\n", ",") }, lastChapter = take("lastChapter", b.lastChapter),
        coverUrl = a.getString(r["coverUrl"] ?: "", true).let { if (it.isEmpty() || "coverUrl" in b.customFields) b.coverUrl else it }, tocUrl = a.getString(r["tocUrl"] ?: "", true).ifEmpty { res.url })
      a.out.type.let { if (it == null || "type" in b.customFields) n else n.copy(type = it) }
    } to res
  }

  /** 目錄；規則改了書的類型時一起帶回來 */
  suspend fun toc(b: Book, loaded: StrResponse? = null): Pair<Book, List<Chapter>> {
    val r = source.rule("ruleToc")
    val reverse = (r["chapterList"] ?: "").startsWith("-")
    val lr = (r["chapterList"] ?: "").let { if (reverse) it.drop(1) else it }
    val nr = r["nextTocUrl"] ?: ""
    var type: Int? = null
    suspend fun parse(res: StrResponse): Pair<List<Chapter>, List<String>> = worker.run { w ->
      val a = rule(w, res, b)
      val l = a.getElements(lr).mapNotNull { e ->
        val c = a.child(e)
        val t = c.getString(r["chapterName"] ?: "")
        if (t.isEmpty()) null else Chapter(t, c.getString(r["chapterUrl"] ?: "", true).ifEmpty { res.url }, 0)
      }
      val n = if (nr.isEmpty()) emptyList() else a.getStringList(nr, true)
      a.out.type?.let { type = it }
      l to n
    }
    val start = b.tocUrl.ifEmpty { b.bookUrl }
    var res = loaded?.takeIf { it.url == start } ?: fetch(start, book = b)
    val all = ArrayList<Chapter>()
    val seen = HashSet<String>()
    for (i in 0 until 100) {
      seen += res.url
      val (l, n) = parse(res)
      all += l
      val next = n.filter { it !in seen }
      if (next.isEmpty()) break
      if (next.size > 1) {
        // 一次給出所有分頁：同時下載、照順序解析
        coroutineScope { next.map { u -> async { fetch(u, book = b) } }.awaitAll() }.forEach { all += parse(it).first }
        break
      }
      res = fetch(next[0], book = b)
    }
    val dup = HashSet<String>()
    val out = (if (reverse) all.reversed() else all).filter { dup.add(it.url + "|" + it.title) }.mapIndexed { i, c -> c.copy(index = i) }
    val t = type ?: b.type
    return b.copy(type = if ("type" in b.customFields) b.type else if (t == 0 && type == null) BookKind.of(b, source) else t) to out
  }

  // MARK: 正文

  suspend fun content(ch: Chapter, book: Book, next: String?): String {
    val r = source.rule("ruleContent")
    val cr = r["content"] ?: ""
    val nr = r["nextContentUrl"] ?: ""
    val parts = ArrayList<String>()
    val seen = HashSet<String>()
    var url = ch.url
    for (i in 0 until 30) {
      seen += url
      val res = fetch(url, fail = RulePiece.split(cr) == null, regex = filled(r["sourceRegex"]), book = book, chapter = ch)
      val (t, n) = worker.run { w ->
        val a = rule(w, res, book, ch).also { it.nextChapterUrl = next }
        val c = w.context(source)
        c.lastError = null
        val t = a.getString(cr)
        if (t.isEmpty()) c.lastError?.let { throw AppError(it) }
        (if ('<' in t) HtmlText.format(t, res.url) else HtmlText.lines(t)) to if (nr.isEmpty()) "" else a.getString(nr, true)
      }
      parts += t
      if (n.isEmpty() || n in seen || n == next) break
      url = n
    }
    val out = parts.joinToString("\n")
    val rr = r["replaceRegex"] ?: ""
    if (rr.isEmpty()) return out
    return worker.run { w -> if (RulePiece.split(rr) != null) rule(w, StrResponse(ch.url, out), book, ch).getString(rr) else HtmlText.lines(RegexPart(if (rr.startsWith("##")) rr else "##$rr").apply(out)) }
  }

  /** 有聲、影片：規則取出來的原文，不整理 */
  suspend fun raw(ch: Chapter, book: Book): String {
    val r = source.rule("ruleContent")
    val cr = r["content"] ?: ""
    val res = fetch(ch.url, fail = RulePiece.split(cr) == null, regex = filled(r["sourceRegex"]), book = book, chapter = ch)
    if (cr.isBlank()) return if (res.body.length < 4000) res.body else ch.url
    return worker.run { w ->
      val c = w.context(source)
      c.lastError = null
      c.quiet = true
      try { rule(w, res, book, ch).getString(cr).also { t -> if (t.isEmpty()) c.lastError?.let { throw AppError(it) } } } finally { c.quiet = false }
    }
  }

  /** 漫畫的一話：正文裡的 <img>，或一行一個網址 */
  suspend fun images(ch: Chapter, book: Book, next: String?): List<ImageRef> {
    val r = source.rule("ruleContent")
    val cr = r["content"] ?: ""
    val nr = r["nextContentUrl"] ?: ""
    val h = source.headers.let { if (ch.url.startsWith("http") && "Referer" !in it) it + ("Referer" to (AnalyzedUrl.options(ch.url)?.first ?: ch.url)) else it }
    val out = ArrayList<ImageRef>()
    val seen = HashSet<String>()
    var url = ch.url
    for (i in 0 until 50) {
      seen += url
      val res = fetch(url, fail = RulePiece.split(cr) == null, regex = filled(r["sourceRegex"]), book = book, chapter = ch)
      val (l, n) = worker.run { w ->
        val a = rule(w, res, book, ch).also { it.nextChapterUrl = next }
        val c = w.context(source)
        c.lastError = null
        val t = a.getString(cr)
        if (t.isEmpty()) c.lastError?.let { throw AppError(it) }
        images(t, res.url, h) to if (nr.isEmpty()) "" else a.getString(nr, true)
      }
      out += l
      if (n.isEmpty() || n in seen || n == next) break
      url = n
    }
    return out
  }

  companion object {
    fun images(t: String, base: String, headers: Map<String, String>): List<ImageRef> =
      (if ("<img" in t) HtmlText.images(t).map { it.second } else t.split('\n').flatMap { if (it.has(",\\s*\\{")) listOf(it) else it.split(',') }).map { it.trim() }.filter { it.isNotEmpty() && !it.startsWith("data:") }.map { s ->
        val (u, o) = AnalyzedUrl.options(s) ?: (s to "")
        val m = Json.lenient(o).asMap()["headers"].let { it as? Map<*, *> ?: (it as? String)?.let(Json::lenient) }.asMap().mapValues { Json.text(it.value) }
        ImageRef(UrlText.absolute(base, u), headers + m)
      }.filter { it.url.startsWith("http") }
    fun author(s: String) = HtmlText.clean(s).cut("^(作\\s*者|author)\\s*[:：]\\s*", true)
  }
}

/** 搜尋結果的一筆裡常有好幾個連結；書源指定的那個不是書頁時，從其他的找 */
object BookLinks {
  private val seen = Collections.synchronizedMap(object : LinkedHashMap<String, List<String>>() { override fun removeEldestEntry(e: MutableMap.MutableEntry<String, List<String>>) = size > 3000 })
  fun remember(b: Book, l: List<String>) { val o = l.filter { it != b.bookUrl }; if (o.isEmpty()) seen.remove(b.id + "|" + b.name) else seen[b.id + "|" + b.name] = o }
  fun inside(e: Any?, name: String, base: String) = (e as? Element)?.let { pick(it, name, base, true) } ?: emptyList()

  /** 文字就是書名的排前面 */
  private fun pick(e: Element, name: String, base: String, any: Boolean): List<String> {
    val n = SearchRank.title(name)
    val good = ArrayList<String>()
    val rest = ArrayList<String>()
    for (a in e.select("a[href]")) {
      val h = a.attr("href").trim()
      val low = h.lowercase()
      if (h.isEmpty() || h.startsWith("#") || low.startsWith("javascript:") || low.startsWith("mailto:")) continue
      if (SearchRank.title(a.text()) == n || SearchRank.title(a.attr("title")) == n) good += UrlText.absolute(base, h) else if (any) rest += UrlText.absolute(base, h)
    }
    // 沒對到書名時，像 /123.html 這種帶編號的比較可能是書頁
    return (good + rest.sortedBy { !it.has("\\d+(\\.\\w+|/)?$") }).distinct()
  }
  fun others(b: Book, page: StrResponse?, home: String): List<String> {
    if (!b.bookUrl.startsWith("http")) return emptyList()
    val l = ArrayList(seen[b.id + "|" + b.name] ?: emptyList())
    if (page != null) {
      // 停在轉址頁、分類頁或搜尋頁
      if (page.body.length < 4000) page.body.rx("location(?:\\.href)?\\s*=\\s*[\"']([^\"']+)[\"']|http-equiv=[\"']?refresh[^>]*url=([^\"'>\\s]+)", true)?.let { g -> (filled(g[1]) ?: filled(g[2]))?.let { l.add(0, UrlText.absolute(page.url, it)) } }
      l += pick(HtmlText.parse(page.body), b.name, page.url, false)
    }
    // 連到別的網域（手機版之類）：同一個路徑換回書源的網域
    home.rx("^https?://[^/?#,]+")?.get(0)?.let { o -> for (u in listOf(b.bookUrl) + l.toList()) if (!u.startsWith("$o/")) u.rx("^https?://[^/]+(/.+)$")?.get(1)?.let { l += o + it } }
    return l.filter { it.startsWith("http") && it != b.bookUrl && it != page?.url }.distinct().take(4)
  }
}

/** 書頁打得開，但網站沒放線上章節 */
class NoChapters(val txt: String) : Exception("網站上這本書沒有線上章節，只提供 TXT 下載") {
  companion object {
    /** 有 TXT 下載、又完全沒有「第幾章」的連結才算；不然多半是書源規則的問題 */
    fun find(p: StrResponse): NoChapters? {
      val l = HtmlText.parse(p.body).select("a[href]").map { it.text() to it.attr("href") }
      if (l.any { it.first.has("第\\s*[\\d一二三四五六七八九十百千零〇两兩]+\\s*[章节節回话話卷]") }) return null
      return l.firstOrNull { (t, h) -> t.has("txt\\s*(全集|全文)?\\s*下[载載]|下[载載]\\s*txt|全文下[载載]", true) && h.isNotEmpty() && !h.startsWith("#") && !h.startsWith("javascript:", true) }?.let { NoChapters(UrlText.absolute(p.url, it.second)) }
    }
  }
}

/** 同一件事同時只做一次，後來的等同一份結果 */
class Single<T> {
  private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
  private val running = ConcurrentHashMap<String, Deferred<T>>()
  suspend fun run(k: String, f: suspend () -> T): T = synchronized(running) { running[k] ?: scope.async { try { f() } finally { running.remove(k) } }.also { if (!it.isCompleted) running[k] = it } }.await()
}

object BookLoader {
  private val single = Single<Pair<Book, List<Chapter>>>()
  /** 同一本正在抓就等同一份結果（詳情頁還在載入就點開始閱讀） */
  suspend fun update(b: Book, s: BookSource?, w: ScriptWorker) = currentCoroutineContext()[Quiet].let { q -> single.run(b.id) {
    if (Aidoku.isAidoku(b.origin)) Quiet.run(q != null) { Aidoku.toc(b) }
    else if (b.origin == WebReader.ORIGIN) { if (b.tocUrl.isEmpty()) b to (ChapterStore.loadToc(b) ?: emptyList()) else b to WebReader.toc(b.tocUrl).ifEmpty { throw AppError("抓不到目錄") } }
    else fetch(b, s ?: throw AppError("找不到這本書的書源"), w)
  } }

  private suspend fun fetch(b: Book, s: BookSource, w: ScriptWorker): Pair<Book, List<Chapter>> {
    val web = WebBook(s, w)
    var page: StrResponse? = null
    var bad: Exception? = null
    try {
      val (i, res) = web.info(b)
      page = res
      val r = web.toc(i, res)
      if (r.second.isNotEmpty()) return r
    } catch (e: CancellationException) { throw e } catch (e: Exception) { bad = e }
    // 書源給的連結不是書頁（搜尋頁常把分類、封面連結放前面）：換同一筆裡的其他連結
    for (u in BookLinks.others(b, page, s.url)) {
      val r = try { val (i, res) = web.info(b.copy(bookUrl = u, tocUrl = "")); web.toc(i, res) } catch (e: CancellationException) { throw e } catch (_: Exception) { continue }
      if (r.second.isEmpty()) continue
      Log.add("《${b.name}》改用 $u，原本的 ${b.bookUrl.take(160)} 沒有目錄")
      return r
    }
    if (bad != null) throw bad
    page?.let { NoChapters.find(it)?.let { e -> throw e } }
    val t = (page?.body?.rx("<title[^>]*>([^<]*)", true)?.get(1) ?: "").trim().take(30)
    throw AppError("目錄是空的（${(page?.url ?: b.bookUrl).take(90)}${if (t.isEmpty()) "" else "「$t」"}，${page?.body?.length ?: 0} 字）")
  }
}

/** 換源：比對書名作者、對應章節 */
object ChangeSource {
  private fun norm(s: String) = SearchRank.norm(s)
  /** 2 完全同名、1 書名前綴一致（漫畫常帶後綴）、0 不符 */
  fun score(t: Book, c: Book): Int {
    val a = norm(t.name)
    val b = norm(c.name)
    if (a.isEmpty() || b.isEmpty()) return 0
    val x = norm(t.author)
    val y = norm(c.author)
    val ok = x.isEmpty() || y.isEmpty() || y in x || x in y
    if (a == b) return if (t.type == 2 || ok) 2 else 0
    return if (t.type == 2 && a.length >= 2 && b.length >= 2 && (b.startsWith(a) || a.startsWith(b)) && ok) 1 else 0
  }
  fun match(title: String, index: Int, toc: List<Chapter>): Int {
    fun n(s: String) = s.cut("[\\s\\p{P}]").lowercase()
    val t = n(title)
    if (t.isNotEmpty()) {
      toc.indexOfFirst { n(it.title) == t }.let { if (it >= 0) return it }
      title.rx("第?[\\d零一二三四五六七八九十百千萬两]+[章节節回话話]")?.get(0)?.let { k -> toc.indexOfFirst { k in it.title }.let { if (it >= 0) return it } }
      title.rx("\\d+")?.get(0)?.let { d -> toc.indexOfFirst { it.title.rx("\\d+")?.get(0) == d }.let { if (it >= 0) return it } }
    }
    return index.coerceIn(0, toc.size - 1)
  }
  /** 帶著進度、資料夾和自訂欄位換到新來源 */
  suspend fun move(old: Book, p: Book, s: BookSource?): Pair<Book, List<Chapter>> {
    fun keep(k: String, a: String, o: String) = if (k in old.customFields || a.isEmpty()) o else a
    val b = p.copy(group = old.group, lastReadTime = old.lastReadTime, customFields = old.customFields, name = keep("name", p.name, old.name), author = keep("author", p.author, old.author), kind = keep("kind", p.kind, old.kind), intro = keep("intro", p.intro, old.intro),
      coverUrl = keep("coverUrl", p.coverUrl, old.coverUrl.takeIf { it.startsWith("http") || "coverUrl" in old.customFields } ?: ""), type = if ("type" in old.customFields) old.type else p.type)
    Backup.customCover(old)?.let { c -> Backup.customCover(b)?.let { d -> if (c != d && c.exists()) c.copyTo(d, true) } }
    ChapterPatches.move(old, b)
    val (n, raw) = BookLoader.update(b, s, ScriptWorker.reader)
    val toc = ChapterPatches.toc(n, raw)
    if (toc.isEmpty()) throw AppError("新書源的目錄是空的")
    val i = match(old.durChapterTitle, old.durChapterIndex, toc)
    ChapterStore.saveToc(n, toc)
    return n.copy(durChapterPos = if (i == old.durChapterIndex) old.durChapterPos else 0, durChapterIndex = i, durChapterTitle = if (old.durChapterTitle.isEmpty()) "" else toc[i].title, totalChapters = toc.size, lastChapter = toc.last().title) to toc
  }
}

/** 背景下載章節，一本書同時抓 3 章 */
object Downloader {
  data class Progress(val done: Int, val total: Int)
  private val state = ConcurrentHashMap<String, Progress>()
  private val stop = Collections.synchronizedSet(HashSet<String>())
  /** 有變動就通知畫面與常駐通知 */
  var onChange: () -> Unit = {}
  /** 給外面的是當下的複本：下載在別的執行緒跑，讀到一半剛好結束會閃退 */
  val progress: Map<String, Progress> get() = HashMap(state)
  fun cancel(b: Book) { stop += b.id }

  /** 漫畫的圖也存進書的資料夾，斷網才看得到 */
  private suspend fun save(l: List<ImageRef>, b: Book) { for (r in l) ChapterStore.keep(r, b) }

  /** 回傳完成後要告訴使用者的標題與內容 */
  suspend fun run(b: Book, s: BookSource?, chapters: List<Chapter>, from: Int = 0, count: Int? = null): Pair<String, String>? {
    val end = minOf(if (count == null) chapters.size else from + count, chapters.size)
    val have = ChapterStore.cached(b)
    val todo = (from until end).filter { !ChapterPatches.inserted(chapters[it]) && chapters[it].url.md5 !in have }
    if (todo.isEmpty()) return "《${b.name}》" to "選的章節都已經下載過了"
    if (state.putIfAbsent(b.id, Progress(0, todo.size)) != null) return null
    onChange()
    val next = java.util.concurrent.atomic.AtomicInteger()
    val bad = java.util.concurrent.atomic.AtomicInteger()
    val done = java.util.concurrent.atomic.AtomicInteger()
    try {
      coroutineScope {
        repeat(3) { k ->
          launch(Dispatchers.Default) {
            while (b.id !in stop) {
              val n = next.getAndIncrement()
              if (n >= todo.size) break
              try { if (b.type == 2) ChapterStore.manga(b, s, chapters, todo[n], ScriptWorker.search[k])?.let { l -> save(l, b) } else ChapterStore.load(b, s, chapters, todo[n], ScriptWorker.search[k]) } catch (e: CancellationException) { throw e } catch (_: Exception) { bad.incrementAndGet() }
              state[b.id] = Progress(done.incrementAndGet(), todo.size)
              onChange()
            }
          }
        }
      }
    } finally { state.remove(b.id); onChange() }
    val f = bad.get()
    if (stop.remove(b.id)) return "《${b.name}》已停止下載" to "完成 ${done.get() - f} 章"
    return "《${b.name}》下載完成" to if (f == 0) "共 ${todo.size} 章" else "成功 ${done.get() - f} 章，失敗 $f 章（可以再下載一次補上）"
  }
}
