package com.yueduo.reader.core

import kotlinx.coroutines.CancellationException
import org.jsoup.nodes.Document
import org.jsoup.nodes.Element
import org.jsoup.nodes.Node
import org.jsoup.nodes.TextNode

/** 網頁閱讀模式：從任何小說網頁抽出正文、找下一章與目錄。不需要書源，書的 origin 是 "web"。算法與 iOS 版相同 */
class WebPageText(val url: String) {
  var title = ""; var text = ""
  var next: String? = null; var prev: String? = null; var toc: String? = null
  /** 下一個連結是同一章的「下一頁」 */
  var nextIsPage = false
  var chapters: List<Chapter> = emptyList()
  var bookName = ""; var author = ""; var cover = ""; var intro = ""
  val isToc get() = chapters.size >= 5
}

object WebReader {
  const val ORIGIN = "web"

  suspend fun fetch(url: String): String {
    val r = Http.data(UrlText.full(url), headers = mapOf("User-Agent" to Http.userAgent))
    if (r.code >= 400) throw AppError("HTTP ${r.code}")
    return Charsets2.decode(r.body, r.headers["content-type"]?.rx("charset=([\\w-]+)", true)?.get(1) ?: String(r.body, 0, minOf(r.body.size, 2048), Charsets.ISO_8859_1).rx("<meta[^>]+charset=[\"']?([\\w-]+)", true)?.get(1))
  }

  private const val NEXT = "^\\s*(下一?[章节節回话話卷集]|下一[章节節话話]\\s*[>»→]*|next\\s*chapter|下一章节|下章)\\s*[>»→]*\\s*$"
  private const val NEXT_PAGE = "^\\s*(下一?[页頁]|next(\\s*page)?|[>»→]{1,2}|下一页\\s*[>»→]*)\\s*$"
  private const val PREV = "^\\s*[<«←]*\\s*(上一?[章节節页頁回话話卷集]|previous|prev)\\s*[<«←]*\\s*$"
  private const val TOC = "^\\s*(目[录錄]|章[节節]目[录錄]|返回目[录錄]|章[节節]列表|全部章[节節]|[话話]数列表|全部[话話]|漫[画畫]目[录錄]|返回[书書][页頁]|[书書]页|目[录錄]列表|catalog|contents)\\s*$"
  private const val TITLE = "(第\\s*[\\d零〇一二三四五六七八九十百千万萬两兩]+\\s*[章节節回卷集部篇话話])|^\\s*\\d{1,5}[\\.、\\s]|chapter\\s*\\d+|\\d\\s*[话話卷]|序[章言]|楔子|番外|尾声|尾聲|后记|後記"
  private const val JUNK = "(上一[章页頁]|下一[章页頁]|返回目[录錄]|加入[书書][签籤架]|投推[荐薦]票|[书書][签籤]|章[节節][错錯]误|章[节節]報錯|章[节節]报错|点此举报|[记記]住本站|手[机機][阅閱][读讀]|最新章[节節]|一秒[记記]住|本章未完|[继繼][续續][阅閱][读讀]|[点點][击擊]下一[页頁])"

  private fun meta(d: Document, vararg l: String): String { for (n in l) for (k in listOf("property", "name")) filled(d.selectFirst("meta[$k=$n]")?.attr("content"))?.let { return it }; return "" }
  private fun link(base: String, h: String): String = if (h.isEmpty()) "" else UrlText.absolute(base, h).let { if (it.startsWith("http")) it else "" }

  fun analyze(body: String, url: String, block: List<String> = emptyList()): WebPageText {
    val doc = HtmlText.parse(body)
    val p = WebPageText(url)
    p.author = meta(doc, "og:novel:author", "author").ifEmpty { doc.body().text().take(4000).rx("作\\s*者\\s*[:：]\\s*([^\\s|<&，,/]{1,20})")?.get(1) ?: "" }
    p.cover = link(url, meta(doc, "og:image"))
    p.intro = meta(doc, "og:description", "description")
    for (a in doc.select("a[href]")) {
      val t = a.text().cut("\\s+")
      val h = a.attr("href").trim()
      if (t.isEmpty() || h.isEmpty() || h.startsWith("javascript") || h == "#") continue
      val u = link(url, h)
      if (u.isEmpty() || u == url) continue
      if (p.next == null && t.has(NEXT, true)) p.next = u else if (p.next == null && t.has(NEXT_PAGE, true)) { p.next = u; p.nextIsPage = true }
      else if (p.prev == null && t.has(PREV, true)) p.prev = u else if (p.toc == null && t.has(TOC, true)) p.toc = u
    }
    fun rel(r: String) = filled(link(url, ((doc.selectFirst("link[rel=$r]") ?: doc.selectFirst("a[rel=$r]"))?.attr("href") ?: "").trim()))
    p.next = p.next ?: rel("next")
    p.prev = p.prev ?: rel("prev")
    // 有些網站把連結放在 script 變數裡
    val js = doc.select("script").joinToString("\n") { it.data() }
    fun variable(vararg l: String): String? { for (n in l) js.rx("$n\\s*[=:]\\s*[\"']([^\"']+)[\"']", true)?.get(1)?.let { g -> filled(link(url, g))?.let { return it } }; return null }
    p.next = p.next ?: variable("next_page", "nextpage", "next_url", "nextUrl")
    p.prev = p.prev ?: variable("prev_page", "prevpage", "preview_page", "prev_url")
    p.toc = p.toc ?: variable("index_page", "bookurl", "chapter_list", "book_url")

    p.chapters = chapters(doc, url)
    val h1 = doc.selectFirst("h1")?.text()?.trim() ?: ""
    val head = (doc.selectFirst("title")?.text() ?: "").parts("\\s*[_|｜\\-–—]\\s*").first().trim()
    p.bookName = meta(doc, "og:novel:book_name", "og:title").ifEmpty { if (p.isToc) h1.ifEmpty { head } else "" }
    for (q in listOf("script, style, noscript, iframe, form, button, select, input, textarea, nav, footer, header, aside, ins") + block) runCatching { doc.select(q).remove() }
    p.title = if (h1.isNotEmpty() && h1.length < 60) h1 else head
    content(doc)?.let { p.text = clean(raw(it), p.title) }
    return p
  }

  private val wrappers = setOf("li", "dd", "dt", "span", "td", "th", "tr", "tbody", "thead", "p", "b", "strong", "em", "font")
  /** 同一個容器裡、像章節標題的連結最多的那一組 */
  private fun chapters(doc: Document, url: String): List<Chapter> {
    val groups = java.util.IdentityHashMap<Element, ArrayList<Pair<String, String>>>()
    val host = WebData.host(url)
    for (a in doc.select("a[href]")) {
      val t = a.text().sub("\\s+") { " " }.trim()
      val h = a.attr("href").trim()
      if (t.isEmpty() || t.length > 60 || h.startsWith("javascript") || h.startsWith("#")) continue
      val u = link(url, h)
      if (u.isEmpty() || WebData.host(u) != host) continue
      var p = a.parent()
      while (p != null && p.tagName() in wrappers) p = p.parent()
      if (p != null) groups.getOrPut(p) { ArrayList() } += t to u
    }
    var best = emptyList<Pair<String, String>>()
    var score = 0
    for (g in groups.values) {
      if (g.size < 5) continue
      val hits = g.count { it.first.has(TITLE, true) }
      if (hits >= g.size * 0.3 && hits * 2 + g.size > score) { score = hits * 2 + g.size; best = g }
    }
    // 最新章節區塊常和完整目錄重複
    return best.distinctBy { it.second }.mapIndexed { i, c -> Chapter(c.first, c.second, i) }
  }

  private val known = listOf("#content", "#chaptercontent", "#chapterContent", "#htmlContent", "#BookText", "#booktxt", "#booktext", "#nr1", "#nr", "#txt", "#TextContent", "#acontent", "#article", ".read-content", ".readcontent", ".chapter-content", ".content", ".txt", "article")
  private fun content(doc: Document): Element? {
    for (q in known) doc.selectFirst(q)?.let { if (own(it) > 150) return it }
    var best: Element? = null
    var top = 0.0
    for (e in doc.select("div, article, section, td, main, body")) {
      val n = own(e)
      if (n < 30) continue
      val t = e.text()
      val density = if (t.isEmpty()) 1.0 else e.select("a").sumOf { it.text().length }.toDouble() / t.length
      val s = (n + t.count { it in "，。！？；：、“”,.!?" } * 20) * (1 - density)
      if (s > top) { top = s; best = e }
    }
    return best
  }
  /** 元素自己的文字，不含更深的區塊 */
  private fun own(e: Element): Int = e.childNodes().sumOf { c -> if (c is TextNode) c.wholeText.trim().length else if (c is Element && c.tagName() in setOf("p", "span", "font", "b", "strong", "em", "i")) c.text().length else 0 }
  private val blocks = setOf("p", "div", "br", "h1", "h2", "h3", "h4", "h5", "h6", "li", "dd", "dt", "tr", "section", "article", "blockquote")
  private fun raw(e: Element): String {
    val s = StringBuilder()
    fun walk(n: Node) {
      if (n is TextNode) s.append(n.wholeText) else if (n is Element) {
        val b = n.tagName() in blocks
        if (b) s.append('\n')
        n.childNodes().forEach(::walk)
        if (b) s.append('\n')
      }
    }
    walk(e)
    return s.toString()
  }
  /** 一段一行；去掉「上一章／加入書籤」這類雜訊和重複的章名 */
  fun clean(raw: String, title: String = ""): String {
    val t0 = title.cut("\\s+")
    val out = ArrayList<String>()
    for (x in HtmlText.lines(raw).split('\n')) {
      val l = x.sub("[ \\t\\r\u00A0\u3000]+") { " " }.trim()
      if (l.isEmpty() || l.length < 40 && l.has(JUNK)) continue
      if (out.isEmpty() && t0.isNotEmpty()) { val c = l.cut("\\s+"); if (c == t0 || t0 in c && c.length < t0.length + 30) continue }
      out += l
    }
    return out.joinToString("\n")
  }

  // MARK: 網頁書

  /** 同一章分成好幾頁時自動接下去 */
  suspend fun chapterText(ch: Chapter, html: String? = null): String {
    val block = WebData.blocks(ch.url)
    var p = analyze(html ?: fetch(ch.url), ch.url, block)
    val l = arrayListOf(p.text)
    val seen = hashSetOf(ch.url)
    repeat(12) {
      val n = p.next?.takeIf { p.nextIsPage && seen.add(it) } ?: return@repeat
      p = analyze(fetch(n), n, block)
      l += p.text
    }
    return l.filter { it.isNotEmpty() }.joinToString("\n").ifEmpty { throw AppError("這一頁抓不到正文") }
  }
  suspend fun toc(url: String, html: String? = null): List<Chapter> {
    var p = analyze(html ?: fetch(url), url)
    val l = LinkedHashMap<String, String>().apply { p.chapters.forEach { put(it.url, it.title) } }
    val seen = hashSetOf(url)
    for (k in 0 until 60) {
      val n = p.next?.takeIf { p.nextIsPage && seen.add(it) } ?: break
      p = analyze(fetch(n), n)
      if (p.chapters.isEmpty()) break
      p.chapters.forEach { l.putIfAbsent(it.url, it.title) }
    }
    return order(l.entries.mapIndexed { i, e -> Chapter(e.value, e.key, i) })
  }
  private const val DIGITS = "零〇一二三四五六七八九"
  /** 章名裡的章號 */
  fun number(t: String): Int? {
    val s = t.rx("第\\s*([0-9０-９零〇一二两兩三四五六七八九十百千万萬]+)\\s*[章节節回話话集]")?.get(1) ?: t.rx("^\\s*(\\d{1,5})[\\.、\\s]")?.get(1) ?: t.rx("^chapter\\s*(\\d+)", true)?.get(1) ?: return null
    if (s.all { it.isDigit() }) return s.map { Character.digit(it, 10) }.joinToString("").toIntOrNull()
    var all = 0
    var part = 0
    var d = 0
    for (c in s) when (c) {
      '十' -> { part += maxOf(d, 1) * 10; d = 0 }
      '百' -> { part += maxOf(d, 1) * 100; d = 0 }
      '千' -> { part += maxOf(d, 1) * 1000; d = 0 }
      '万', '萬' -> { all += (part + d) * 10000; part = 0; d = 0 }
      '两', '兩' -> d = 2
      else -> d = if (c.isDigit()) Character.digit(c, 10) else DIGITS.indexOf(c).let { if (it <= 1) 0 else it - 1 }
    }
    return all + part + d
  }
  /** 合併所有分頁後才判斷方向。整份反轉可保留相鄰的序章、番外和卷名 */
  fun order(l: List<Chapter>): List<Chapter> {
    val n = l.mapNotNull { number(it.title) }
    if (l.size < 4 || n.size < 2) return l
    val up = n.zipWithNext().count { it.second > it.first }
    val down = n.zipWithNext().count { it.second < it.first }
    return if (n.first() > n.last() && down >= 3 && down >= up * 4) l.reversed().mapIndexed { i, c -> c.copy(index = i) } else l
  }
  /** 只清理畫面上的重複章號。原始章名和網址仍用來比對書籤、進度 */
  fun displayTitle(t: String) = t.sub("^(第\\s*([0-9]+)\\s*章)\\s*\\2\\s*[:：]\\s*(?=\\S)") { it[1] + " " }

  /** 章名能唯一對應時，用章名修正記住的位置 */
  fun index(old: Int, title: String, l: List<Chapter>): Int {
    if (title.isEmpty() || l.getOrNull(old)?.title == title) return old
    return l.indexOfFirst { it.title == title }.takeIf { i -> i >= 0 && l.indexOfLast { it.title == title } == i } ?: old
  }

  /** 目前的網頁做成一本書；找不到目錄就從這一章開始，讀的時候沿著「下一章」接下去 */
  suspend fun book(url: String, html: String): Triple<Book, List<Chapter>, Int> {
    val p = analyze(html, url)
    var tocUrl = ""
    var tp: WebPageText? = null
    var l = emptyList<Chapter>()
    if (p.isToc) { tocUrl = url; tp = p; l = toc(url, html) } else p.toc?.let { u ->
      val h = try { fetch(u) } catch (e: CancellationException) { throw e } catch (_: Exception) { return@let }
      tp = analyze(h, u).also { if (it.isToc) { tocUrl = u; l = toc(u, h) } }
    }
    val comic = if (p.isToc) WebManga.looks(l) else WebManga.looks(html, p)
    if (l.isEmpty()) {
      if (p.text.isEmpty() && !comic) throw AppError("這一頁沒有正文、漫畫圖片，也不是目錄")
      l = listOf(Chapter(p.title.ifEmpty { "第 1 章" }, url, 0))
    }
    val i = l.indexOfFirst { it.url == url }.takeIf { it >= 0 } ?: if (p.isToc) 0 else index(0, p.title, l)
    val host = WebData.host(url)
    return Triple(Book(name = listOf(tp?.bookName, p.bookName, tp?.title, p.title).firstNotNullOfOrNull { filled(it) } ?: host, author = filled(tp?.author) ?: p.author, coverUrl = filled(tp?.cover) ?: p.cover, intro = tp?.intro ?: p.intro,
      bookUrl = tocUrl.ifEmpty { url }, tocUrl = tocUrl, origin = ORIGIN, originName = host, totalChapters = l.size, lastChapter = l.last().title, durChapterIndex = i, durChapterTitle = l[i].title, type = if (comic) 2 else 0), l, i)
  }

  /** 沒有目錄的網頁書讀到最後時，把下一章接進來 */
  suspend fun extend(l: List<Chapter>): Chapter? = try {
    var p = analyze(fetch(l.last().url), l.last().url)
    var next = p.next
    for (k in 0 until 12) { val n = next?.takeIf { p.nextIsPage } ?: break; p = analyze(fetch(n), n); next = p.next }
    next?.takeIf { n -> l.none { it.url == n } }?.let { n -> analyze(fetch(n), n).takeIf { it.text.length >= 50 }?.let { Chapter(it.title.ifEmpty { "第 ${l.size + 1} 章" }, n, l.size) } }
  } catch (e: CancellationException) { throw e } catch (_: Exception) { null }
}

/** 導航捷徑、收藏、瀏覽紀錄、每個網站遮蔽的區塊；跟著備份走 */
object WebData {
  data class Link(val title: String, val url: String, val time: Long = 0)
  var onChange: () -> Unit = {}
  const val SHORTCUTS = "shortcuts"
  const val BOOKMARKS = "bookmarks"
  const val HISTORY = "history"

  private val raw get() = Backup.part("webData").asMap()
  private fun save(k: String, v: Any) { Backup.setPart("webData", raw + (k to v)); onChange() }
  fun host(u: String): String = u.rx("^[a-zA-Z][\\w+.-]*://(?:[^/?#@]*@)?(\\[[^\\]]+\\]|[^/:?#]+)")?.get(1)?.lowercase() ?: ""

  fun list(k: String) = raw[k].asList().map { it.asMap() }.map { Link(Json.text(it["t"]), Json.text(it["u"]), (it["at"] as? Number)?.toLong() ?: 0) }
  fun set(k: String, l: List<Link>) = save(k, l.map { mapOf("t" to it.title, "u" to it.url, "at" to it.time) })

  fun blocks(url: String) = raw["blocks"].asMap()[host(url)].asList().map { Json.text(it) }
  fun setBlocks(url: String, l: List<String>) = save("blocks", raw["blocks"].asMap().let { if (l.isEmpty()) it - host(url) else it + (host(url) to l) })
  /** 手動遮蔽過的網站 → 區塊數 */
  val blockedHosts get() = raw["blocks"].asMap().map { it.key to it.value.asList().size }.sortedBy { it.first }

  /** 不擋廣告的網站，含子網域 */
  val noAds get() = raw["noAds"].asList().map { Json.text(it) }
  fun allowsAds(url: String): Boolean { val h = host(url); return h.isNotEmpty() && noAds.any { h == it || h.endsWith(".$it") } }
  fun setAds(url: String, allowed: Boolean) { val h = host(url); val rest = noAds.filter { h != it && !h.endsWith(".$it") }; save("noAds", if (allowed) rest + h.cut("^(www|m|wap)\\.") else rest) }
  fun removeNoAds(h: String) = save("noAds", noAds.filter { it != h })

  /** 網頁縮放（百分比），每個網站各自記 */
  fun zoom(url: String): Int = ((raw["zoom"].asMap()[host(url)] as? Number)?.toInt() ?: Prefs.int("browserZoom")).coerceIn(50, 200)
  fun setZoom(url: String, n: Int) { val h = host(url); if (h.isNotEmpty()) save("zoom", raw["zoom"].asMap().let { if (n == Prefs.int("browserZoom")) it - h else it + (h to n) }) }

  fun visit(t: String, u: String) { if (u.startsWith("http")) set(HISTORY, (listOf(Link(t, u, System.currentTimeMillis())) + list(HISTORY).filter { it.url != u }).take(300)) }
  fun marked(u: String) = list(BOOKMARKS).any { it.url == u }
  fun toggleMark(t: String, u: String) = set(BOOKMARKS, list(BOOKMARKS).let { l -> if (l.any { it.url == u }) l.filter { it.url != u } else listOf(Link(t, u, System.currentTimeMillis())) + l })
  fun addShortcut(t: String, u: String) = set(SHORTCUTS, list(SHORTCUTS).filter { it.url != u } + Link(t, u))

  class Engine(val key: String, val name: String, val url: String)
  val engines = listOf(Engine("bing", "Bing", "https://www.bing.com/search?q="), Engine("google", "Google", "https://www.google.com/search?q="), Engine("baidu", "百度", "https://www.baidu.com/s?wd="), Engine("ddg", "DuckDuckGo", "https://duckduckgo.com/?q="))
  val engine get() = engines.firstOrNull { it.key == Prefs.string("searchEngine") } ?: engines[0]
  /** 網址列輸入的文字 → 要開的網址 */
  fun resolve(s: String): String {
    val t = s.trim()
    if (t.isEmpty() || t.has("^https?://", true)) return t
    return if (' ' !in t && t.has("^[\\w-]+(\\.[\\w-]+)+(:\\d+)?(/.*)?$")) "https://$t" else engine.url + UrlText.component(t)
  }
}
