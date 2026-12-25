package com.yueduo.reader.core

import org.jsoup.Jsoup
import org.jsoup.nodes.Element
import org.jsoup.parser.Parser

/** 閱讀（Legado）的訂閱源；沒寫 ruleArticles 的就是一般 RSS／Atom */
class RssSource(val raw: Map<String, Any?>) {
  fun str(k: String) = Json.text(raw[k])
  val url = str("sourceUrl")
  val name = filled(raw["sourceName"]) ?: url
  val icon get() = str("sourceIcon")
  val group get() = str("sourceGroup")
  val single get() = raw["singleUrl"] as? Boolean ?: false
  val enabled get() = raw["enabled"] as? Boolean ?: true
  fun enable(v: Boolean) = RssSource(raw + ("enabled" to v))
  /** 用書源的引擎跑訂閱源 */
  val source: BookSource by lazy { BookSource(mapOf("bookSourceUrl" to url, "bookSourceName" to name, "bookSourceGroup" to group, "enabledCookieJar" to (raw["enabledCookieJar"] ?: true)) + listOf("header", "jsLib", "loginUrl", "loginUi", "loginCheckJs").mapNotNull { k -> raw[k]?.let { k to it } }) }

  companion object {
    fun parse(t: String): List<RssSource> = Json.parse(t.trim('\uFEFF', ' ', '\n', '\r', '\t')).let { if (it is List<*>) it else listOf(it) }.map { it.asMap() }.filter { it["sourceUrl"] != null && it["bookSourceUrl"] == null }.map(::RssSource).filter { it.url.isNotEmpty() }
    val all: List<RssSource> get() = Backup.part("rssSources").asList().map { RssSource(it.asMap()) }.filter { it.url.isNotEmpty() }
    fun save(l: List<RssSource>) = Backup.setPart("rssSources", l.map { it.raw })
    /** 回傳（新增, 更新） */
    fun add(l: List<RssSource>): Pair<Int, Int> {
      val m = LinkedHashMap<String, RssSource>()
      all.forEach { m[it.url] = it }
      val n = m.size
      l.forEach { m[it.url] = it }
      save(m.values.toList())
      return m.size - n to l.size - (m.size - n)
    }
  }
}
data class RssArticle(val title: String, val link: String, val date: String = "", val text: String = "", val image: String = "")

class RssEngine(private val s: RssSource) {
  private val src = s.source
  /** 一行一個「名稱::網址」，也可以是 JS 算出來的 */
  suspend fun sorts(): List<Pair<String, String>> {
    var t = s.str("sortUrl").trim()
    RulePiece.split(t)?.let { l ->
      val v = worker.run { w -> l.fold("" as Any?) { cur, p -> if (p.js) w.context(src).eval(p.text, cur, s.url) else p.text } }
      t = if (v is List<*>) v.joinToString("\n") { Json.text(it) } else Json.text(v)
    }
    return t.parts("\\n|&&").map { it.trim() }.filter { it.isNotEmpty() }.map { l -> l.indexOf("::").let { if (it < 0) s.name to l else l.substring(0, it).trim() to l.substring(it + 2).trim() } }.ifEmpty { listOf(s.name to s.url) }
  }
  /** 回傳（文章, 下一頁網址） */
  suspend fun articles(url: String, page: Int): Pair<List<RssArticle>, String?> {
    val res = worker.run { AnalyzedUrl.of(url, s.url, page = page, source = src, worker = it) }.send()
    var rule = s.str("ruleArticles").trim()
    if (rule.isEmpty()) return feed(res.body, res.url) to null
    val reverse = rule.startsWith("-")
    if (reverse || rule.startsWith("+")) rule = rule.drop(1)
    return worker.run { w ->
      val a = AnalyzeRule(res.body, res.url, src, w)
      val l = a.getElements(rule).mapNotNull { e ->
        val c = a.child(e)
        val t = c.getString(s.str("ruleTitle"))
        val k = c.getString(s.str("ruleLink"), true)
        if (t.isEmpty() && k.isEmpty()) null else RssArticle(t, k, c.getString(s.str("rulePubDate")), plain(c.getString(s.str("ruleDescription"))), if (s.str("ruleImage").isEmpty()) "" else c.getString(s.str("ruleImage"), true))
      }
      val np = s.str("ruleNextPage").trim()
      val next = if (np.isEmpty()) null else if (np.equals("PAGE", true)) url.takeIf { "{{page" in it || "<" in it } else a.getString(np, true).takeIf { it.isNotEmpty() && it != res.url }
      (if (reverse) l.reversed() else l) to next
    }
  }
  suspend fun content(a: RssArticle): String {
    val res = worker.run { AnalyzedUrl.of(a.link, s.url, source = src, worker = it) }.send()
    return worker.run { AnalyzeRule(res.body, res.url, src, it).getString(s.str("ruleContent")) }
  }

  companion object {
    private val worker by lazy { ScriptWorker("rss") }
    fun plain(h: String) = Parser.unescapeEntities(h.cut("<(script|style)[\\s\\S]*?</\\1>", true).sub("<[^>]+>") { " " }, false).sub("[\\s\\u00A0]+") { " " }.trim()
    fun feed(body: String, base: String): List<RssArticle> {
      val doc = Jsoup.parse(body.trim(), base, Parser.xmlParser())
      val nodes = doc.allElements
      fun text(e: Element, vararg l: String): String { for (n in l) e.allElements.firstOrNull { it !== e && it.tagName().equals(n, true) }?.text()?.takeIf { it.isNotBlank() }?.let { return it }; return "" }
      fun image(e: Element, html: String): String = e.allElements.firstNotNullOfOrNull { x ->
        val n = x.tagName().lowercase()
        val t = x.attr("type")
        if (n == "media:thumbnail" || n == "enclosure" && t.startsWith("image") || n == "media:content" && (x.attr("medium") == "image" || t.startsWith("image"))) x.attr("url").ifEmpty { null } else null
      } ?: html.rx("<img[^>]+src=[\"']([^\"']+)")?.get(1) ?: ""
      val items = nodes.filter { it.tagName().equals("item", true) }
      if (items.isNotEmpty()) return items.map { e -> val d = text(e, "content:encoded", "description"); RssArticle(plain(text(e, "title")), UrlText.absolute(base, text(e, "link", "guid")), text(e, "pubDate", "dc:date"), plain(d), image(e, d)) }
      return nodes.filter { it.tagName().equals("entry", true) }.map { e ->
        val links = e.children().filter { it.tagName().equals("link", true) }
        val l = links.firstOrNull { it.attr("rel") in setOf("", "alternate") } ?: links.firstOrNull()
        val d = text(e, "content", "summary")
        RssArticle(plain(text(e, "title")), UrlText.absolute(base, l?.attr("href") ?: ""), text(e, "updated", "published"), plain(d), image(e, d))
      }
    }
  }
}
