package com.yueduo.reader.core

import org.jsoup.Jsoup
import org.jsoup.nodes.Element
import org.jsoup.nodes.Node
import org.jsoup.nodes.TextNode
import org.jsoup.parser.Parser
import java.io.Closeable
import java.io.File
import java.util.zip.ZipFile

/** EPUB：匯入時建好目錄，章節內容用到才讀 */
class Epub(f: File) : Closeable {
  private val zip = runCatching { ZipFile(f) }.getOrElse { throw AppError("不是有效的 EPUB") }
  private val names = zip.entries().asSequence().associate { it.name.lowercase() to it.name }
  override fun close() = zip.close()

  fun data(path: String): ByteArray? = runCatching {
    val e = zip.getEntry(path) ?: names[path.lowercase()]?.let { zip.getEntry(it) } ?: return null
    zip.getInputStream(e).use { it.readBytes() }
  }.getOrNull()
  private fun text(path: String): String? {
    val d = data(path) ?: return null
    return Charsets2.decode(d, Regex("encoding=[\"']([\\w-]+)").find(String(d, 0, minOf(d.size, 200), Charsets.ISO_8859_1))?.groupValues?.get(1))
  }
  private fun xml(s: String?) = s?.let { Jsoup.parse(it, "", Parser.xmlParser()) }

  /** 找標籤，相容 `opf:item` 這類前綴 */
  private fun tags(e: Element?, name: String): List<Element> {
    val n = name.lowercase()
    return e?.allElements?.filter { val t = it.tagName().lowercase(); t == n || t.endsWith(":$n") } ?: emptyList()
  }

  class Info(val title: String, val author: String, val intro: String, val cover: ByteArray?, val chapters: List<Chapter>)
  private class Item(val id: String, val path: String, val type: String, val props: String) {
    val html get() = type.contains("html") || Regex("\\.x?html?$").containsMatchIn(path.lowercase())
  }

  fun index(): Info {
    val opfPath = tags(xml(text("META-INF/container.xml")), "rootfile").map { it.attr("full-path") }.firstOrNull { it.isNotEmpty() }
    val opf = opfPath?.let { xml(text(it)) } ?: throw AppError("不是有效的 EPUB")
    val base = dir(opfPath)
    fun meta(n: String) = tags(opf, n).map { it.text().trim() }.firstOrNull { it.isNotEmpty() } ?: ""
    val items = tags(opf, "item").map { Item(it.attr("id"), resolve(base, it.attr("href")), it.attr("media-type"), it.attr("properties")) }
    val byId = items.associateBy { it.id }

    // 封面：明確標示的優先，再來才是檔名含 cover 的圖
    val mark = tags(opf, "meta").firstOrNull { it.attr("name") == "cover" }?.attr("content") ?: ""
    val cover = (items.filter { "cover-image" in it.props } + items.filter { mark.isNotEmpty() && (it.id == mark || it.path.endsWith(mark)) } +
      items.filter { it.type.startsWith("image/") && "cover" in (it.id + it.path).lowercase() }).asSequence().mapNotNull { data(it.path) }.firstOrNull { Images.size(it) != null }

    val titles = HashMap<String, String>()
    fun add(d: String, href: String, t: String) { HtmlText.clean(t).let { if (it.isNotEmpty()) titles.putIfAbsent(resolve(d, href), it) } }
    for (i in items) if ("ncx" in i.type || i.path.lowercase().endsWith(".ncx")) for (p in tags(xml(text(i.path)), "navPoint")) {
      tags(p, "content").firstOrNull()?.let { add(dir(i.path), it.attr("src"), tags(p, "navLabel").firstOrNull()?.text() ?: "") }
    }
    for (i in items) if ("nav" in i.props) {
      val navs = tags(xml(text(i.path)), "nav")
      for (a in tags(navs.firstOrNull { "toc" in it.attr("epub:type") } ?: navs.firstOrNull(), "a")) add(dir(i.path), a.attr("href"), a.text())
    }

    val spine = tags(opf, "itemref").mapNotNull { byId[it.attr("idref")] }.filter { it.html }.ifEmpty { items.filter { it.html } }
    val out = mutableListOf<Chapter>()
    for (i in spine) {
      val (blocks, heading) = one(i.path)
      if (blocks.isEmpty()) continue
      if (titles[i.path] == null && heading == null && out.isNotEmpty()) {
        out += out.removeAt(out.size - 1).let { it.copy(url = it.url + JOIN + i.path) }
        continue
      }
      out += Chapter(titles[i.path] ?: heading ?: if (blocks.any { it is Block.Text }) "第 ${out.size + 1} 節" else "插圖", i.path, out.size)
    }
    if (out.isEmpty()) throw AppError("EPUB 裡沒有可讀的內容")
    return Info(meta("title"), meta("creator"), HtmlText.lines(Jsoup.parse(meta("description")).wholeText()), cover, out)
  }

  /** 一章可能由好幾個檔案接成 */
  fun content(path: String): Pair<List<Block>, String?> = path.split(JOIN).map { one(it) }.let { l -> l.flatMap { it.first } to l.first().second }

  private fun one(path: String): Pair<List<Block>, String?> {
    val doc = Jsoup.parse(text(path) ?: return emptyList<Block>() to null)
    val d = dir(path)
    val out = mutableListOf<Block>()
    val buf = StringBuilder()
    var heading: String? = null
    fun flush() {
      HtmlText.lines(buf.toString()).split('\n').filter { it.isNotEmpty() }.forEach { out += Block.Text(it) }
      buf.clear()
    }
    fun walk(n: Node) {
      if (n is TextNode) { buf.append(n.wholeText.replace(SPACE, " ")); return }
      if (n !is Element) return
      val t = n.tagName().lowercase()
      if (t in SKIP) return
      if (t == "br") return flush()
      if (t == "img" || t == "image") {
        val src = listOf("src", "xlink:href", "href").map { n.attr(it) }.firstOrNull { it.isNotEmpty() }
        if (src != null && !src.startsWith("data:")) { flush(); out += Block.Image(resolve(d, src)) }
        return
      }
      val block = t in BLOCKS
      if (block) flush()
      n.childNodes().forEach { walk(it) }
      if (block) {
        if (heading == null && t in HEADS && buf.isNotBlank()) heading = HtmlText.clean(buf.toString())
        flush()
      }
    }
    walk(doc.body())
    flush()
    return out to (heading ?: doc.title().trim().ifEmpty { null }?.let { HtmlText.clean(it) })
  }

  companion object {
    const val JOIN = "\u001F"
    private val SPACE = Regex("[\\r\\n\\t]+")
    private val SKIP = setOf("script", "style", "rt", "rp", "head", "title")
    private val HEADS = setOf("h1", "h2", "h3")
    private val BLOCKS = setOf("p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "li", "tr", "section", "article", "blockquote", "ul", "ol", "table", "figure", "body", "hr", "dt", "dd")

    private fun dir(p: String) = p.substring(0, p.lastIndexOf('/') + 1)
    fun resolve(dir: String, href: String): String {
      val h = percent(href.substringBefore('#'))
      val out = ArrayList<String>()
      for (p in (if (h.startsWith("/")) h else dir + h).split('/')) when (p) { "", "." -> {}; ".." -> out.removeLastOrNull(); else -> out += p }
      return out.joinToString("/")
    }
    /** 只解 %XX，不動加號 */
    fun percent(s: String): String {
      if ('%' !in s) return s
      val o = java.io.ByteArrayOutputStream()
      var i = 0
      while (i < s.length) {
        val v = if (s[i] == '%' && i + 2 < s.length) s.substring(i + 1, i + 3).toIntOrNull(16) else null
        if (v != null) { o.write(v); i += 3 } else {
          val n = Character.charCount(s.codePointAt(i))
          o.write(s.substring(i, i + n).toByteArray())
          i += n
        }
      }
      return o.toString("UTF-8")
    }
  }
}

/** 只讀檔頭就知道圖片大小 */
object Images {
  fun size(d: ByteArray): Pair<Int, Int>? {
    fun u(i: Int) = if (i < d.size) d[i].toInt() and 255 else 0
    fun be(i: Int) = u(i) shl 8 or u(i + 1)
    fun le(i: Int) = u(i) or (u(i + 1) shl 8)
    if (d.size < 24) return null
    val r = when {
      u(0) == 0x89 && u(1) == 0x50 -> (be(16) shl 16 or be(18)) to (be(20) shl 16 or be(22))
      u(0) == 0x47 && u(1) == 0x49 -> le(6) to le(8)
      u(8) == 0x57 && u(9) == 0x45 && u(10) == 0x42 -> when (u(15)) {
        0x58 -> (1 + (le(24) or (u(26) shl 16))) to (1 + (le(27) or (u(29) shl 16)))
        0x4C -> (1 + (le(21) and 0x3FFF)) to (1 + ((u(22) shr 6) or (u(23) shl 2) or ((u(24) and 15) shl 10)))
        else -> (le(26) and 0x3FFF) to (le(28) and 0x3FFF)
      }
      u(0) == 0xFF && u(1) == 0xD8 -> {
        var i = 2
        var found: Pair<Int, Int>? = null
        while (i + 9 < d.size) {
          if (u(i) != 0xFF) { i++; continue }
          val m = u(i + 1)
          if (m == 0xFF) { i++; continue }
          if (m in 0xC0..0xCF && m != 0xC4 && m != 0xC8 && m != 0xCC) { found = be(i + 7) to be(i + 5); break }
          i += if (m == 0x01 || m in 0xD0..0xD9) 2 else 2 + be(i + 2)
        }
        found
      }
      else -> null
    }
    return r?.takeIf { it.first > 0 && it.second > 0 }
  }
}
