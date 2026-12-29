package com.yueduo.reader.core

import org.jsoup.Jsoup
import org.jsoup.nodes.Document
import org.jsoup.nodes.Element
import org.jsoup.nodes.Node
import org.jsoup.nodes.TextNode
import org.jsoup.parser.Parser

/** 規則裡的一般片段與 JS 片段 */
class RulePiece(val text: String, val js: Boolean) {
  companion object {
    private val rx = Regex("<js>([\\s\\S]*?)</js>|@js:([\\s\\S]*)$", RegexOption.IGNORE_CASE)
    /** 沒有 JS 時回傳 null */
    fun split(rule: String): List<RulePiece>? {
      if (!rule.contains("js", true)) return null
      val out = ArrayList<RulePiece>()
      var last = 0
      for (m in rx.findAll(rule)) {
        rule.substring(last, m.range.first).trim().let { if (it.isNotEmpty()) out += RulePiece(it, false) }
        out += RulePiece(m.groups[1]?.value ?: m.groups[2]?.value ?: "", true)
        last = m.range.last + 1
      }
      if (out.isEmpty()) return null
      rule.substring(last).trim().let { if (it.isNotEmpty()) out += RulePiece(it, false) }
      return out
    }
  }
}

/** Legado 書源規則：預設語法、@css:、@json:／$.、XPath、&& || %%、##正則##替換、{{ }}、JS 串接。
 *  只能在建立它的 ScriptWorker 執行緒上使用 */
class AnalyzeRule(content: Any?, var baseUrl: String, val source: BookSource?, val script: ScriptWorker, parent: AnalyzeRule? = null) {
  var book: Book? = parent?.book
  var chapter: Chapter? = parent?.chapter
  var key: String? = parent?.key
  var page: Int? = parent?.page
  var nextChapterUrl: String? = parent?.nextChapterUrl
  /** 腳本改了 book.type 時記在這裡（子規則共用） */
  class Out { var type: Int? = null }
  val out: Out = parent?.out ?: Out()

  private var root: Any? = null
  /** 原始文字：JS 的 result 用這個 */
  private var raw: String? = null
  private var json = false
  init { setContent(content) }
  fun child(c: Any?) = AnalyzeRule(c, baseUrl, source, script, this)

  fun setContent(c: Any?) {
    raw = c as? String
    json = false
    val s = raw
    if (s != null) {
      root = null  // 用到 HTML 規則時才解析，純 JS 規則不必付這個成本
      val t = s.trimStart()
      if (t.startsWith("{") || t.startsWith("[")) Json.parse(s)?.let { root = it; json = true }
    } else { root = c; json = c !is Node }
  }
  private val node: Node? get() { if (root == null) raw?.let { root = HtmlText.parse(it) }; return root as? Node }
  private val input: Any? get() = raw ?: root

  // MARK: 對外

  fun getElements(r: String): List<Any> {
    var rule = r.trim()
    if (rule.isEmpty()) return emptyList()
    val reverse = rule.startsWith("-")
    if (reverse || rule.startsWith("+")) rule = rule.drop(1)
    val p = RulePiece.split(rule)
    val o = if (p != null) elements(pipeline(p, true)) else each(rule) { single(it) }
    return if (reverse) o.reversed() else o
  }
  fun getString(rule: String, isUrl: Boolean = false): String { val l = getStringList(rule, isUrl); return if (isUrl) l.firstOrNull() ?: "" else l.joinToString("\n").trim() }
  fun getStringList(r: String, isUrl: Boolean = false): List<String> {
    var rule = r.trim()
    if (rule.isEmpty()) return emptyList()
    RulePiece.split(rule)?.let { p -> val v = strings(pipeline(p, false)); return if (isUrl) absolute(v) else v }
    val rx = RegexPart(rule)
    rule = rx.rule
    val v = if ("{{" in rule && "}}" in rule) listOf(template(rule))
      else if (json && "{$" in rule && !rule.startsWith("$")) listOf(rule.sub("\\{(\\$[^{}]+)\\}") { g -> JsonPath.read(root, g[1]!!).flatMap(::strings).joinToString(",") })
      else each(rule) { p -> texts(p).filter { it.isNotEmpty() } }
    return v.map(rx::apply).let { if (isUrl) absolute(it) else it }
  }
  private fun absolute(v: List<String>) = v.flatMap { it.split('\n') }.map { it.trim() }.filter { it.isNotEmpty() && it != "#" && !it.has("^(javascript|about|mailto|tel):", true) }.map { UrlText.absolute(baseUrl, it) }

  /** 處理 && || %%：逐段求值再合併 */
  private fun <T> each(rule: String, f: (String) -> List<T>): List<T> {
    val (parts, op) = splitTop(rule)
    val rs = ArrayList<List<T>>()
    for (p in parts) { val r = f(p.trim()); if (r.isNotEmpty()) { rs += r; if (op == "||") break } }
    return if (op != "%%") rs.flatten() else (0 until (rs.maxOfOrNull { it.size } ?: 0)).flatMap { i -> rs.mapNotNull { it.getOrNull(i) } }
  }

  // MARK: JS

  fun eval(code: String, result: Any?): Any? = script.context(source).eval(code, result, baseUrl, this)
  private fun pipeline(ps: List<RulePiece>, els: Boolean): Any? {
    var cur = input
    ps.forEachIndexed { i, p ->
      if (p.js) { cur = eval(p.text, cur); return@forEachIndexed }
      val r = if (i == 0) this else child(cur)
      if (els && i == ps.size - 1) return r.getElements(p.text)
      val l = r.getStringList(p.text)
      cur = if (l.size == 1) l[0] else if (l.isEmpty()) "" else l
    }
    return cur
  }
  private fun template(rule: String) = rule.sub("\\{\\{([\\s\\S]*?)\\}\\}") { g ->
    val e = g[1]!!.trim()
    if (e.startsWith("@") || e.startsWith("$.") || e.startsWith("$[") || e.startsWith("//")) getString(e) else strings(eval(e, input)).joinToString("\n")
  }

  // MARK: 分派

  private enum class Mode { DEF, CSS, JSON, XPATH }
  private fun mode(r: String): Mode {
    val l = r.take(8).lowercase()
    return if (l.startsWith("@css:")) Mode.CSS else if (l.startsWith("@json:") || r.startsWith("$.") || r.startsWith("$[") || r == "$") Mode.JSON else if (l.startsWith("@xpath:") || r.startsWith("/")) Mode.XPATH else if (json) Mode.JSON else Mode.DEF
  }
  private fun xpath(r: String): List<Pair<String, String>> {
    val n = (if (json) raw?.let { HtmlText.parse(it) } else node) ?: return emptyList()
    return XPathQuery.run(n, if (r.lowercase().startsWith("@xpath:")) r.drop(7).trim() else r)
  }

  private fun single(rule: String): List<Any> = when (mode(rule)) {
    Mode.CSS -> node?.let { select(it, rule.drop(5).trim()) } ?: emptyList()
    // 整份就是清單時，`$` 指的是裡面每一項
    Mode.JSON -> JsonPath.read(root, rule).let { r -> (r.singleOrNull() as? List<*>)?.filterNotNull() ?: r }
    Mode.XPATH -> xpath(rule).map { it.first }
    Mode.DEF -> node?.let { walk(it, rule.split('@')) } ?: emptyList()
  }
  private fun texts(rule: String): List<String> = when (mode(rule)) {
    Mode.XPATH -> xpath(rule).map { it.second }
    Mode.JSON -> JsonPath.read(root, rule).flatMap(::strings)
    Mode.CSS -> { val b = rule.drop(5).trim(); val at = b.lastIndexOf('@'); node?.let { n -> select(n, if (at < 0) b else b.substring(0, at)).map { attr(it, if (at < 0) "text" else b.substring(at + 1)) } } ?: emptyList() }
    Mode.DEF -> { val n = node; if (n == null) strings(root) else { val s = rule.split('@'); walk(n, s.dropLast(1)).map { attr(it, s.last().trim()) } } }
  }
  private fun walk(n: Node, segs: List<String>): List<Node> = segs.filter { it.isNotBlank() }.fold(listOf(n)) { cur, s -> cur.flatMap { segment(it, s.trim()) } }

  // MARK: 預設語法

  private fun segment(n: Node, seg: String): List<Node> {
    var base = seg
    var index: ((Int) -> List<Int>)? = null
    var exclude = false
    val i = seg.lastIndexOf('[')
    if (seg.endsWith("]") && i >= 0 && seg.substring(i + 1, seg.length - 1).has("^!?[\\s\\d:,\\-]+$")) {
      base = seg.substring(0, i)
      var spec = seg.substring(i + 1, seg.length - 1).trim()
      if (spec.startsWith("!")) { exclude = true; spec = spec.drop(1) }
      index = { range(spec, it) }
    } else seg.rx("^(.*?)([.!])(-?\\d+(?::-?\\d+)*)$")?.let { g ->
      val b = g[1]!!
      if ('.' in b || b == "children" || b !in setOf("class", "id", "tag", "text")) {
        base = b
        exclude = g[2] == "!"
        val ids = g[3]!!.split(':').mapNotNull { it.toIntOrNull() }
        index = { len -> ids.map { if (it < 0) len + it else it } }
      }
    }
    val dot = base.indexOf('.')
    val type = if (dot > 0) base.substring(0, dot) else base
    val name = if (dot > 0) base.substring(dot + 1) else ""
    val el = n as? Element
    val found: List<Node> = when (type) {
      "class" -> name.split(' ', '\t', '\n').filter { it.isNotEmpty() }.let { c -> if (c.isEmpty()) emptyList() else select(n, c.joinToString("") { "." + it.sub("([^\\w-])") { g -> "\\" + g[1] } }) }
      "tag" -> runCatching { el?.getElementsByTag(name) }.getOrNull() ?: emptyList()
      "id" -> select(n, "[id=\"$name\"]")
      "text" -> runCatching { el?.getElementsContainingOwnText(name) }.getOrNull() ?: emptyList()
      "children" -> el?.children() ?: emptyList()
      else -> if (base.isEmpty()) listOf(n) else select(n, base)
    }
    val ids = index?.invoke(found.size) ?: return found
    return if (exclude) { val ex = ids.toSet(); found.filterIndexed { k, _ -> k !in ex } } else ids.mapNotNull { found.getOrNull(it) }
  }

  companion object {
    private fun range(spec: String, len: Int): List<Int> = spec.split(',').map { it.trim() }.filter { it.isNotEmpty() }.flatMap { p ->
      fun norm(s: String, d: Int) = s.trim().toIntOrNull()?.let { if (it < 0) len + it else it } ?: d
      if (':' !in p) return@flatMap listOf(norm(p, 0))
      val q = p.split(':')
      val a = norm(q[0], 0)
      val b = minOf(norm(q[1], len - 1), len)
      val step = maxOf(Math.abs(q.getOrNull(2)?.trim()?.toIntOrNull() ?: 1), 1)
      if (a <= b) (a..b step step).toList() else (a downTo b step step).toList()
    }
    fun select(n: Node, css: String): List<Node> = (n as? Element)?.let { e -> runCatching { e.select(css) }.getOrNull() } ?: emptyList()
    fun attr(n: Node, a: String): String {
      val e = (n as? Document)?.body() ?: n as? Element
      return when (a) {
        "text" -> e?.text() ?: (n as? TextNode)?.text() ?: ""
        "textNodes" -> e?.textNodes()?.map { it.text().trim() }?.filter { it.isNotEmpty() }?.joinToString("\n") ?: ""
        "ownText" -> e?.ownText()?.trim() ?: ""
        "html" -> e?.clone()?.also { it.select("script,style").remove() }?.outerHtml() ?: ""
        "all" -> n.outerHtml()
        else -> e?.attr(a) ?: ""
      }
    }
    fun strings(v: Any?): List<String> = when (v) { null -> emptyList(); is List<*> -> v.flatMap(::strings); is Node -> listOf(v.outerHtml()); else -> Json.text(v).let { if (it.isEmpty()) emptyList() else listOf(it) } }
    fun elements(v: Any?): List<Any> = when (v) { null -> emptyList(); is List<*> -> v.filterNotNull(); is String -> if (v.isBlank()) emptyList() else if (v.trim().startsWith("[")) (Json.parse(v) as? List<*>)?.filterNotNull() ?: listOf(v) else listOf(v); else -> listOf(v) }

    private fun splitTop(r: String): Pair<List<String>, String> {
      for (op in listOf("&&", "||", "%%")) if (op in r) splitOutside(r, op).let { if (it.size > 1) return it to op }
      return listOf(r) to ""
    }
    /** 依運算子切開，忽略括號與引號裡的內容 */
    private fun splitOutside(s: String, op: String): List<String> {
      val out = ArrayList<String>()
      var depth = 0
      var last = 0
      var i = 0
      var q: Char? = null
      while (i < s.length) {
        val c = s[i]
        if (q != null) { if (c == q && (i == 0 || s[i - 1] != '\\')) q = null } else if (c == '"' || c == '\'') q = c else if (c in "[({") depth++ else if (c in "])}") depth--
        else if (depth == 0 && s.startsWith(op, i)) { out += s.substring(last, i); i += 2; last = i; continue }
        i++
      }
      out += s.substring(last)
      return out
    }
  }
}

/** 規則尾端的 `##正則##替換`（`###` 結尾＝只取第一個） */
class RegexPart(r: String) {
  val rule: String
  private var re: Regex? = null
  private var repl = ""
  private var first = false
  init {
    val i = if ("##" in r) find(r) else null
    if (i == null) rule = r else {
      rule = r.substring(0, i)
      var t = r.substring(i + 2)
      if (t.endsWith("###")) { first = true; t = t.dropLast(3) }
      val j = find(t)
      if (j != null) repl = t.substring(j + 2)
      re = Rx.make(if (j == null) t else t.substring(0, j), RegexOption.MULTILINE, RegexOption.DOT_MATCHES_ALL)
    }
  }
  /** 找 ##，略過 {{ }} 裡面的 */
  private fun find(s: String): Int? {
    var depth = 0
    var k = 0
    while (k + 1 < s.length) {
      if (s[k] == '{' && s[k + 1] == '{') { depth++; k += 2 } else if (s[k] == '}' && s[k + 1] == '}' && depth > 0) { depth--; k += 2 } else if (depth == 0 && s[k] == '#' && s[k + 1] == '#') return k else k++
    }
    return null
  }
  fun apply(s: String): String {
    val re = re ?: return s
    fun expand(m: MatchResult) = repl.sub("\\$(\\d)") { d -> m.groups.let { g -> val n = d[1]!!.toInt(); if (n < g.size) g[n]?.value ?: "" else "" } }
    return if (first) re.find(s)?.let(::expand) ?: "" else re.replace(s) { expand(it) }
  }
}

object XPathQuery {
  /** 元素回傳 HTML，屬性與文字節點回傳文字 */
  fun run(root: Node, xpath: String): List<Pair<String, String>> = try {
    val doc = (root as? Document) ?: HtmlText.parse(root.outerHtml())
    val w3 = org.jsoup.helper.W3CDom().namespaceAware(false).fromJsoup(doc)
    val x = javax.xml.xpath.XPathFactory.newInstance().newXPath()
    val value = xpath.has("string\\(.*\\)\\s*$")
    if (value) listOf(x.evaluate(xpath, w3).trim().let { it to it }) else {
      val l = x.evaluate(xpath, w3, javax.xml.xpath.XPathConstants.NODESET) as org.w3c.dom.NodeList
      List(l.length) { i ->
        val n = l.item(i)
        val t = (n.textContent ?: n.nodeValue ?: "").trim()
        ((n.getUserData("jsoupSource") as? Node)?.takeIf { it is Element }?.outerHtml() ?: t) to t
      }
    }
  } catch (e: Exception) { Log.add("XPath 看不懂：$xpath"); emptyList() }
}

object HtmlText {
  fun parse(h: String): Document = Jsoup.parse(h).also { it.outputSettings().prettyPrint(false) }
  fun clean(s: String) = s.replace(Regex("\\s+"), " ").trim()
  private val edge = charArrayOf('\u200B', '\uFEFF')
  /** 去頭尾空白（含全形）、去空行；一行一段 */
  fun lines(s: String): String = s.split('\n', '\r', '\u2028', '\u2029', '\u0085').map { l -> l.trim { it.isWhitespace() || it in edge } }.filter { it.isNotEmpty() }.joinToString("\n")

  /** 正文 HTML → 一行一段的文字。[base] 給了這頁的網址時，插圖留成獨立一行的 <img src="…"> */
  fun format(h: String, base: String? = null): String {
    var html = if (base == null) h else ParaComments.preprocess(h)
    val pics = ArrayList<String>()
    if (base != null && "<img" in html) for ((tag, src) in images(html)) {
      // 段評圖示之類的（data: 圖、帶點擊動作或當文字排的小圖）不是插圖
      val skip = '/' !in src || src.startsWith("data:") || src.has("[\"'](js|click)[\"']\\s*:|[\"']style[\"']\\s*:\\s*[\"']text", true)
      if (!skip) pics += UrlText.absolute(base, AnalyzedUrl.options(src)?.first ?: src)
      html = html.replace(tag, if (skip) "" else "\n\uE002${pics.size - 1}\uE003\n")
    }
    val s = html.cut("<(script|style)[\\s\\S]*?</\\1>", true).sub("<br\\s*/?>|</?(p|div|h\\d|li|tr|section|article|blockquote)(\\s[^>]*)?>", true) { "\n" }.cut("<!--[\\s\\S]*?-->").cut("<[^>]+>")
    val t = lines(Parser.unescapeEntities(s, false))
    return if (pics.isEmpty()) t else t.sub("\uE002(\\d+)\uE003") { "<img src=\"${pics[it[1]!!.toInt()]}\">" }
  }
  /** 所有 <img> 標籤和圖片網址（延遲載入的屬性優先；網址可能帶 `,{"headers":…}`） */
  fun images(html: String, all: Boolean = false): List<Pair<String, String>> =
    Rx.make("<img(?:[^>\"']|\"[^>]*?\\}\\s*\"|\"[^\"]*\"|'[^>]*?\\}\\s*'|'[^']*')*>", RegexOption.IGNORE_CASE)!!.findAll(html).mapNotNull { m ->
      val tag = m.value
      if (all) return@mapNotNull tag to ""
      fun attr(n: String) = tag.rx("\\s(?:$n)\\s*=\\s*(?:\"([^\"]*?,\\s*\\{[\\s\\S]*?\\})\\s*\"\\s*(?=[/>\\s])|'([^']*?,\\s*\\{[\\s\\S]*?\\})\\s*'\\s*(?=[/>\\s])|\"([^\"]*)\"|'([^']*)')", true)?.drop(1)?.firstOrNull { !it.isNullOrEmpty() }
      (attr("data-original|data-src|data-lazy") ?: attr("src"))?.takeIf { !it.startsWith("data:image/gif") }?.let { tag to it.replace("&amp;", "&") }
    }.toList()
}
