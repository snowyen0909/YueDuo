package com.yueduo.reader.core

import android.graphics.Bitmap
import android.graphics.Matrix
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import org.jsoup.nodes.Document
import org.jsoup.nodes.Element
import org.jsoup.nodes.Node
import org.jsoup.nodes.TextNode
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.zip.Inflater

/** 讀二進位檔，超出範圍一律當 0 */
internal class Bin(val d: ByteArray) {
  val size get() = d.size
  operator fun get(i: Int) = if (i in d.indices) d[i].toInt() and 255 else 0
  fun be16(i: Int) = this[i] shl 8 or this[i + 1]
  fun be32(i: Int) = be16(i) shl 16 or be16(i + 2)
  fun u32(i: Int) = be32(i).toLong() and 0xFFFFFFFFL
  fun le16(i: Int) = this[i] or (this[i + 1] shl 8)
  fun le32(i: Int) = le16(i) or (le16(i + 2) shl 16)
  fun cut(a: Int, b: Int): ByteArray { val s = a.coerceIn(0, size); return d.copyOfRange(s, b.coerceIn(s, size)) }
  fun tag(i: Int, n: Int = 4) = String(cut(i, i + n), Charsets.ISO_8859_1)
}

/** 書裡的 HTML → 一段一行的文字；[image] 把圖的位址換成存好的檔名 */
internal fun bookText(root: Node?, image: (String) -> String?): String {
  val blocks = setOf("p", "div", "br", "h1", "h2", "h3", "h4", "h5", "h6", "li", "tr", "blockquote", "section", "article", "pre", "hr")
  val s = StringBuilder()
  fun walk(n: Node) {
    if (n is TextNode) { s.append(n.wholeText.sub("[ \\t\\r\\n]+") { " " }); return }
    val e = n as? Element ?: return
    val t = e.tagName().lowercase()
    if (t in setOf("script", "style", "rt", "rp", "head")) return
    if (t == "img" || t == "image") { listOf("src", "xlink:href", "href", "recindex").map(e::attr).firstOrNull { it.isNotEmpty() }?.let(image)?.let { s.append("\n${LocalBook.imageLine(it)}\n") }; return }
    val b = t in blocks
    if (b) s.append('\n')
    e.childNodes().forEach(::walk)
    if (b) s.append('\n')
  }
  root?.let(::walk)
  return HtmlText.lines(s.toString())
}

/** MOBI／AZW／AZW3（沒有 DRM 的） */
internal object Mobi {
  private class Out(n: Int) {
    var d = ByteArray(maxOf(n, 64))
    var n = 0
    fun add(b: Int) { if (n == d.size) d = d.copyOf(n * 2); d[n++] = b.toByte() }
    fun add(b: ByteArray) { if (n + b.size > d.size) d = d.copyOf(maxOf(d.size * 2, n + b.size)); b.copyInto(d, n); n += b.size }
    fun done() = d.copyOf(n)
  }
  /** PalmDOC（LZ77 變形） */
  private fun palm(s: ByteArray): ByteArray {
    val o = Out(s.size * 2)
    var i = 0
    while (i < s.size) {
      val c = s[i++].toInt() and 255
      if (c in 1..8) { val e = minOf(i + c, s.size); o.add(s.copyOfRange(i, e)); i = e }
      else if (c < 0x80) o.add(c)
      else if (c >= 0xC0) { o.add(0x20); o.add(c xor 0x80) }
      else {
        if (i >= s.size) break
        val p = c shl 8 or (s[i++].toInt() and 255)
        val dist = p shr 3 and 0x7FF
        if (dist == 0 || dist > o.n) continue
        repeat((p and 7) + 3) { o.add(o.d[o.n - dist].toInt()) }
      }
    }
    return o.done()
  }

  /** HUFF/CDIC（霍夫曼字典壓縮） */
  private class Huff(h: Bin, cdics: List<Bin>) {
    private val len = IntArray(256)
    private val term = BooleanArray(256)
    private val top = LongArray(256)
    private val lo = LongArray(33)
    private val hi = LongArray(33)
    private class E(val d: ByteArray, val done: Boolean)
    private val dict = ArrayList<E?>()
    init {
      if (h.tag(0) != "HUFF") throw AppError("HUFF 資料損毀")
      val a = h.be32(8)
      val b = h.be32(12)
      for (i in 0..255) { val v = h.u32(a + i * 4); val n = (v and 0x1F).toInt(); len[i] = n; term[i] = v and 0x80 != 0L; top[i] = if (n == 0) 0 else ((v shr 8) + 1 shl 32 - n) - 1 }
      for (n in 1..32) { lo[n] = h.u32(b + (n - 1) * 8) shl 32 - n; hi[n] = (h.u32(b + (n - 1) * 8 + 4) + 1 shl 32 - n) - 1 }
      for (c in cdics) if (c.tag(0) == "CDIC") for (i in 0 until minOf(1 shl c.be32(12), c.be32(8) - dict.size)) { val o = c.be16(16 + i * 2); val l = c.be16(16 + o); dict += E(c.cut(18 + o, 18 + o + (l and 0x7FFF)), l and 0x8000 != 0) }
    }
    fun unpack(d: ByteArray): ByteArray {
      val b = Bin(d)
      val o = Out(d.size * 3)
      var left = d.size * 8
      var pos = 0
      var n = 32
      // 64 位元的窗，取 32 位元出來比
      fun code(): Long { val a = b.u32(pos); val c = b.u32(pos + 4); return if (n == 32) a else (a shl 32 - n or (c ushr n)) and 0xFFFFFFFFL }
      while (true) {
        if (n <= 0) { pos += 4; n += 32 }
        val c = code()
        val k = (c ushr 24).toInt()
        var l = len[k]
        var t = top[k]
        if (l == 0) break
        if (!term[k]) { while (l < 32 && c < lo[l]) l++; t = hi[l] }
        n -= l
        left -= l
        if (left < 0) break
        val r = (t - c ushr 32 - l).toInt()
        val e = dict.getOrNull(r) ?: break
        o.add(if (e.done) e.d else { dict[r] = null /* 避免循環參照 */; unpack(e.d).also { dict[r] = E(it, true) } })
      }
      return o.done()
    }
  }
  /** 每筆文字紀錄後面的附加資料長度 */
  private fun trailing(r: ByteArray, flags: Int): Int {
    var size = 0
    for (bit in 1..15) if (flags and (1 shl bit) != 0) {
      val end = r.size - size
      if (end <= 0) break
      var v = 0
      for (i in maxOf(end - 4, 0) until end) { val x = r[i].toInt() and 255; if (x and 0x80 != 0) v = 0; v = v shl 7 or (x and 0x7F) }
      size += v
    }
    if (flags and 1 != 0 && r.size - size - 1 >= 0) size += (r[r.size - size - 1].toInt() and 3) + 1
    return size
  }

  fun parse(d: ByteArray, file: String): LocalBook.Parsed {
    val b = Bin(d)
    if (b.size < 78) throw AppError("檔案太小，不是 MOBI")
    val count = b.be16(76)
    fun rec(i: Int): ByteArray = if (i in 0 until count) b.cut(b.be32(78 + i * 8), if (i + 1 < count) b.be32(78 + (i + 1) * 8) else b.size) else ByteArray(0)
    var (name, author) = LocalBook.names(file)
    val h = Bin(rec(0))
    if (h.be16(12) != 0) throw AppError("這本書有 DRM 保護，沒辦法開啟")
    if (h.tag(16) != "MOBI") throw AppError("不是 MOBI 格式")
    val zip = h.be16(0)
    val textLen = h.be32(4)
    val texts = h.be16(8)
    val head = h.be32(20)
    val utf8 = h.be32(28) == 65001
    val version = h.be32(36)
    val first = (if (h.size > 112) h.be32(108) else -1).let { if (it in 1 until count) it else -1 }
    val flags = if (head >= 0xE4 && h.size > 0xF4) h.be16(0xF2) else 0
    fun str(x: ByteArray) = if (utf8) String(x) else Charsets2.decode(x, "gbk")
    val off = h.be32(84)
    val len = h.be32(88)
    if (len > 0 && off > 0 && off + len <= h.size) str(h.cut(off, off + len)).trim().let { if (it.isNotEmpty()) name = it }
    var intro = ""
    var cover = -1
    if (h.be32(128) and 0x40 != 0 && h.tag(16 + head) == "EXTH") {
      var p = 16 + head + 12
      for (k in 0 until h.be32(16 + head + 8)) {
        if (p + 8 > h.size) break
        val n = h.be32(p + 4)
        if (n < 8 || p + n > h.size) break
        val x = h.cut(p + 8, p + n)
        val s = str(x).trim()
        when (h.be32(p)) { 100 -> if (s.isNotEmpty()) author = s; 103 -> intro = HtmlText.format(s); 503 -> if (s.isNotEmpty()) name = s; 201 -> cover = Bin(x).be32(0) }
        p += n
      }
    }
    val huff = if (zip == 17480) { val r = h.be32(112); val n = h.be32(116); if (r == 0 || n == 0) throw AppError("MOBI 壓縮資料不完整"); Huff(Bin(rec(r)), (1 until n).map { Bin(rec(r + it)) }) } else if (zip != 1 && zip != 2) throw AppError("不支援的 MOBI 壓縮方式（$zip）") else null
    val all = Out(maxOf(textLen, 1024).coerceAtMost(64 shl 20))
    for (i in 1..texts) {
      var r = rec(i)
      val t = trailing(r, flags)
      if (t in 1 until r.size) r = r.copyOf(r.size - t)
      all.add(if (zip == 2) palm(r) else huff?.unpack(r) ?: r)
    }
    val raw = all.done().let { if (textLen in 1 until it.size) it.copyOf(textLen) else it }

    val p = LocalBook.Parsed(name, author)
    p.intro = intro
    if (cover >= 0 && first >= 0) rec(first + cover).let { if (LocalBook.imageExt(it).isNotEmpty()) p.cover = it }
    // 書裡的圖：MOBI 6 用 recindex，KF8 用 kindle:embed:XXXX（32 進位，從 1 起算）
    val have = HashMap<Int, String>()
    fun img(s: String): String? {
      val k = s.rx("kindle:embed:([0-9A-Va-v]+)")?.get(1)?.toIntOrNull(32) ?: s.trim().toIntOrNull()
      if (first < 0 || k == null || k < 1) return null
      have[k]?.let { return it }
      val x = rec(first + k - 1)
      val e = LocalBook.imageExt(x).ifEmpty { return null }
      return "%04d.%s".format(p.images.size + 1, e).also { p.images += it to x; have[k] = it }
    }
    p.chapters += if (version >= 8) kf8(str(raw), ::img) else mobi6(raw, ::str, ::img)
    // 圖沒被引用到（少數漫畫檔）：依序全收
    if (p.images.isEmpty() && first >= 0 && p.chapters.sumOf { it.second.trim().length } < 200) {
      val l = ArrayList<String>()
      for (r in first until count) l += LocalBook.imageLine(img("${r - first + 1}") ?: break)
      if (l.isNotEmpty()) { p.chapters.clear(); p.chapters += name to l.joinToString("\n") }
    }
    p.comic = p.images.size >= 5 && p.chapters.sumOf { c -> c.second.split('\n').sumOf { if (LocalBook.imageOf(it) == null) it.trim().length else 0 } } < p.images.size * 30
    if (p.comic && p.chapters.size > 1) {
      // 沒有圖的章（版權頁之類）略過；一頁一章的合成一章
      p.chapters.removeAll { "<img" !in it.second }
      if (p.images.size < p.chapters.size * 2) { val one = p.chapters.joinToString("\n") { it.second }; p.chapters.clear(); p.chapters += name to one }
    }
    if (p.chapters.size < 2 && !p.comic) { val t = bookText(HtmlText.parse(str(raw)).body(), ::img); p.chapters.clear(); p.chapters += LocalBook.split(t, name, author).chapters }
    return p
  }
  private fun title(d: Document, body: String, n: Int): String = (d.selectFirst("h1, h2, h3")?.text()?.trim() ?: "").ifEmpty { body.split('\n').firstOrNull { it.isNotBlank() && LocalBook.imageOf(it) == null } ?: "第 $n 部分" }.let { if (it.length > 40) it.take(40) + "…" else it }
  private fun drop(b: String, t: String) = b.trim().removePrefix(t).trim()

  /** 依書內目錄（<a filepos=…>）切章；沒有就依分頁符號 */
  private fun mobi6(raw: ByteArray, str: (ByteArray) -> String, img: (String) -> String?): List<Pair<String, String>> {
    // 位置是位元組，用 Latin-1 找連結才對得上
    val marks = java.util.TreeMap<Int, String>()
    for (m in Rx.make("<a[^>]*filepos=[\"']?0*(\\d+)[\"']?[^>]*>([\\s\\S]*?)</a>", RegexOption.IGNORE_CASE)!!.findAll(String(raw, Charsets.ISO_8859_1))) {
      val t = HtmlText.format(str(m.groupValues[2].toByteArray(Charsets.ISO_8859_1))).replace('\n', ' ').trim()
      val p = m.groupValues[1].toIntOrNull() ?: continue
      if (p in 1 until raw.size && t.isNotEmpty() && t.length < 60) marks.putIfAbsent(p, t)
    }
    val out = ArrayList<Pair<String, String>>()
    if (marks.size >= 2) {
      val k = marks.keys.toList()
      k.forEachIndexed { i, a -> val b = bookText(HtmlText.parse(str(raw.copyOfRange(a, k.getOrNull(i + 1) ?: raw.size))).body(), img); if (b.isNotBlank()) out += marks[a]!! to drop(b, marks[a]!!) }
      return out
    }
    for (x in str(raw).parts("(?i)<mbp:pagebreak\\s*/?>")) { val d = HtmlText.parse(x); val b = bookText(d.body(), img); if (b.isNotBlank()) out += title(d, b, out.size + 1).let { it to drop(b, it) } }
    return out
  }
  /** KF8（AZW3）：每個內部 HTML 檔當成一章 */
  private fun kf8(s: String, img: (String) -> String?): List<Pair<String, String>> {
    val out = ArrayList<Pair<String, String>>()
    for (x in s.parts("(?i)(?=<\\?xml|<html)")) { val d = HtmlText.parse(x); val b = bookText(d.body(), img); if (b.trim().length >= 2) out += title(d, b, out.size + 1).let { it to drop(b, it) } }
    return out
  }
}

internal object Umd {
  private fun u16(x: ByteArray) = String(x, 0, x.size / 2 * 2, Charsets.UTF_16LE)
  private fun inflate(x: ByteArray): ByteArray? { val z = Inflater(); return try { z.setInput(x); val o = ByteArrayOutputStream(); val b = ByteArray(65536); while (!z.finished()) { val n = z.inflate(b); if (n == 0) break; o.write(b, 0, n) }; o.toByteArray() } catch (_: Exception) { null } finally { z.end() } }
  fun parse(d: ByteArray, file: String): LocalBook.Parsed {
    val b = Bin(d)
    if (b[0] != 0x89 || b[1] != 0x9B || b[2] != 0x9A || b[3] != 0xDE) throw AppError("不是 UMD 格式")
    var (name, author) = LocalBook.names(file)
    var i = 4
    var last = 0
    var type = 1
    val offs = ArrayList<Int>()
    val titles = ArrayList<String>()
    val text = ByteArrayOutputStream()
    var cover: ByteArray? = null
    while (i < b.size) {
      if (b[i] == 0x23 && i + 5 <= b.size) {
        val n = b[i + 4]
        val x = b.cut(i + 5, i + n)
        last = b.le16(i + 1)
        when (last) { 1 -> x.firstOrNull()?.let { type = it.toInt() }; 2 -> u16(x).trim().let { if (it.isNotEmpty()) name = it }; 3 -> author = u16(x).trim() }
        i += maxOf(n, 5)
      } else if (b[i] == 0x24 && i + 9 <= b.size) {
        val e = (i.toLong() + (b.le32(i + 5).toLong() and 0xFFFFFFFFL)).coerceIn(i + 9L, b.size.toLong()).toInt()
        val x = b.cut(i + 9, e)
        when (last) {
          0x83 -> for (k in 0..x.size - 4 step 4) offs += Bin(x).le32(k)
          0x84 -> { var k = 0; while (k < x.size) { val l = x[k].toInt() and 255; titles += u16(Bin(x).cut(k + 1, k + 1 + l)).trim(); k += 1 + l } }
          0x82 -> cover = cover ?: x
          else -> if (x.size > 2 && x[0].toInt() == 0x78) inflate(x)?.let(text::write)
        }
        if (last in setOf(0x82, 0x83, 0x84)) last = -1
        i = e
      } else i++
    }
    if (type != 1) throw AppError("只支援文字版 UMD（漫畫版 UMD 不支援）")
    // U+2029 是段落分隔
    fun tidy(s: String) = s.replace('\u2029', '\n').replace("\r\n", "\n").replace('\r', '\n')
    val raw = u16(text.toByteArray())
    if (raw.isBlank()) throw AppError("讀不到 UMD 的內容")
    val p = LocalBook.Parsed(name, author)
    p.cover = cover?.takeIf { LocalBook.imageExt(it).isNotEmpty() }
    if (offs.size >= 2 && offs.size == titles.size) for (k in offs.indices) {
      val a = (offs[k] / 2).coerceIn(0, raw.length)
      val body = tidy(raw.substring(a, offs.getOrNull(k + 1)?.let { (it / 2).coerceIn(a, raw.length) } ?: raw.length)).trim()
      if (body.isNotEmpty()) p.chapters += titles[k].ifEmpty { "第 ${k + 1} 章" } to body
    }
    if (p.chapters.size < 2) { p.chapters.clear(); p.chapters += LocalBook.split(tidy(raw), name, author).chapters }
    return p
  }
}

/** PDF 一頁畫成一張圖。系統的繪製元件一次只能開一頁，所以排隊 */
object PdfPages {
  private var open: Pair<String, PdfRenderer>? = null
  private fun <T> use(f: File, act: (PdfRenderer) -> T): T = synchronized(this) {
    val r = open?.takeIf { it.first == f.path }?.second ?: try { close(); PdfRenderer(ParcelFileDescriptor.open(f, ParcelFileDescriptor.MODE_READ_ONLY)).also { open = f.path to it } } catch (e: SecurityException) { throw AppError("這個 PDF 有密碼，沒辦法開啟") } catch (e: java.io.IOException) { throw AppError("打不開這個 PDF，檔案可能壞了") }
    act(r)
  }
  fun close() = synchronized(this) { runCatching { open?.second?.close() }; open = null }
  fun count(f: File) = use(f) { it.pageCount }
  /** 每一頁的高寬比 */
  fun aspects(f: File): List<Float> = use(f) { r -> List(r.pageCount) { i -> r.openPage(i).use { it.height.toFloat() / maxOf(it.width, 1) } } }
  fun render(f: File, i: Int, width: Int): Bitmap = use(f) { r ->
    if (i !in 0 until r.pageCount) throw AppError("沒有第 ${i + 1} 頁")
    r.openPage(i).use { p ->
      val k = minOf(width.toFloat() / maxOf(p.width, 1), 6000f / maxOf(p.height, 1))
      val b = Bitmap.createBitmap(maxOf((p.width * k).toInt(), 1), maxOf((p.height * k).toInt(), 1), Bitmap.Config.ARGB_8888)
      b.eraseColor(android.graphics.Color.WHITE)
      p.render(b, null, Matrix().apply { setScale(k, k) }, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
      b
    }
  }
  fun jpeg(f: File, i: Int, width: Int): ByteArray { val b = render(f, i, width); return ByteArrayOutputStream().also { b.compress(Bitmap.CompressFormat.JPEG, 90, it); b.recycle() }.toByteArray() }
}
