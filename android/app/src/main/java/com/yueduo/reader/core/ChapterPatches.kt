package com.yueduo.reader.core

import org.jsoup.Jsoup
import org.jsoup.nodes.Element
import org.jsoup.nodes.Node
import org.jsoup.nodes.TextNode
import org.jsoup.parser.Parser
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.charset.Charset
import java.util.zip.ZipInputStream
import kotlin.random.Random

/** 使用者匯入的章節：替換原章，或插入成新的一章。
 *  放在備份檔案區，清快取、重抓目錄、換源都不會不見，也跟著備份走；格式與 iOS 版相同 */
data class ChapterPatch(val id: String, val mode: String, val title: String, val file: String = "", val at: Long = System.currentTimeMillis(), val targetUrl: String = "", val targetTitle: String = "", val afterUrl: String = "", val targetNum: Int? = null, val afterNum: Int? = null, val num: Int? = null) {
  val replaces get() = mode == "replace"
  fun json(): Map<String, Any?> = mapOf("id" to id, "mode" to mode, "title" to title, "updatedAt" to at, "targetUrl" to targetUrl.ifEmpty { null }, "targetTitle" to targetTitle.ifEmpty { null }, "insertAfterUrl" to afterUrl.ifEmpty { null }, "sourceFile" to file.ifEmpty { null }, "targetNum" to targetNum, "insertAfterNum" to afterNum, "chapterNum" to num).filterValues { it != null }
  companion object {
    fun of(m: Map<String, Any?>): ChapterPatch {
      fun n(k: String) = (m[k] as? Number)?.toInt()
      fun s(k: String) = Json.text(m[k])
      return ChapterPatch(s("id"), m["mode"] as? String ?: "replace", s("title"), s("sourceFile"), (m["updatedAt"] as? Number)?.toLong() ?: 0, s("targetUrl"), s("targetTitle"), s("insertAfterUrl"), n("targetNum"), n("insertAfterNum"), n("chapterNum"))
    }
  }
}

object ChapterPatches {
  private const val PREFIX = "patch://"
  private val cache = java.util.concurrent.ConcurrentHashMap<String, List<ChapterPatch>>()
  fun inserted(c: Chapter) = c.url.startsWith(PREFIX)
  private fun dir(h: String) = File(Backup.filesDir, "chapter_patches/$h")
  private fun parse(d: String) = Json.parse(d).asList().map { ChapterPatch.of(it.asMap()) }
  private fun load(h: String) = cache.getOrPut(h) { runCatching { parse(File(dir(h), "index.json").readText()) }.getOrDefault(emptyList()) }
  fun of(b: Book) = load(b.bookUrl.md5)
  fun reload() = cache.clear()
  private fun save(h: String, l: List<ChapterPatch>) { cache[h] = l; if (l.isEmpty()) dir(h).deleteRecursively() else File(dir(h), "index.json").writeSafely(Json.string(l.map { it.json() })) }
  /** 還原備份時與現有的合併，同一筆取比較新的 */
  fun merge(mine: String?, theirs: String): String {
    val o = LinkedHashMap<String, ChapterPatch>()
    for (p in (mine?.let(::parse) ?: emptyList()) + parse(theirs)) if (p.at >= (o[p.id]?.at ?: Long.MIN_VALUE)) o[p.id] = p
    return Json.string(o.values.map { it.json() })
  }
  private fun norm(s: String) = SearchRank.norm(s)

  fun replacement(b: Book, c: Chapter): ChapterPatch? {
    if (inserted(c)) return null
    val l = of(b).filter { it.replaces }.ifEmpty { return null }
    l.firstOrNull { it.targetUrl.isNotEmpty() && it.targetUrl == c.url }?.let { return it }
    // 換源後網址變了：用章號、再用標題對
    val n = ChapterDoc.number(c.title)
    if (n != null && !ChapterDoc.extra(c.title)) l.firstOrNull { it.targetNum == n }?.let { return it }
    val t = norm(c.title)
    return if (t.length < 2) null else l.firstOrNull { it.targetTitle.isNotEmpty() && norm(it.targetTitle) == t }
  }
  fun content(b: Book, c: Chapter): String? {
    if (of(b).isEmpty()) return null
    val id = if (inserted(c)) c.url.substringAfterLast('/') else replacement(b, c)?.id ?: return null
    return File(dir(b.bookUrl.md5), "$id.txt").takeIf { it.exists() }?.readText()?.takeIf { it.isNotBlank() }
  }

  /** 把插入的章節合併進目錄；重複做也不會多插 */
  fun toc(b: Book, raw: List<Chapter>): List<Chapter> {
    val h = b.bookUrl.md5
    val base = raw.filter { !inserted(it) }
    val ins = load(h).filter { !it.replaces }.sortedWith(compareBy({ it.num ?: it.afterNum ?: Int.MAX_VALUE }, { it.at }))
    if (ins.isEmpty()) return if (base.size == raw.size) raw else base.mapIndexed { i, c -> c.copy(index = i) }
    val nums = base.map { if (ChapterDoc.extra(it.title)) null else ChapterDoc.number(it.title) }
    val after = HashMap<Int, ArrayList<ChapterPatch>>()
    val tail = ArrayList<ChapterPatch>()
    for (p in ins) {
      val n = p.afterNum ?: p.num
      val at = (if (p.afterUrl.isEmpty()) -1 else base.indexOfFirst { it.url == p.afterUrl }).takeIf { it >= 0 } ?: p.afterNum?.let { nums.indexOf(it) }?.takeIf { it >= 0 } ?: n?.let { near(nums, it) }
      if (at != null) after.getOrPut(at) { ArrayList() } += p else tail += p
    }
    val out = ArrayList<Chapter>()
    fun add(t: String, u: String) { out += Chapter(t, u, out.size) }
    base.forEachIndexed { i, c -> add(c.title, c.url); after[i]?.forEach { add(it.title, "$PREFIX$h/${it.id}") } }
    tail.forEach { add(it.title, "$PREFIX$h/${it.id}") }
    return out
  }
  /** 章號不超過 [n] 的最後一章 */
  private fun near(nums: List<Int?>, n: Int) = nums.indices.filter { nums[it]?.let { x -> x <= n } == true }.maxByOrNull { nums[it]!! }

  private fun put(b: Book, p: ChapterPatch, text: String) {
    val h = b.bookUrl.md5
    File(dir(h), p.id + ".txt").writeSafely(text)
    save(h, load(h).let { l -> if (l.any { it.id == p.id }) l.map { if (it.id == p.id) p else it } else l + p })
  }
  private fun newId() = "p_${System.currentTimeMillis()}_${Random.nextInt(1_000_000)}"
  fun replace(b: Book, c: Chapter, text: String, file: String) { val n = ChapterDoc.number(c.title); put(b, ChapterPatch(replacement(b, c)?.id ?: newId(), "replace", c.title, file, targetUrl = c.url, targetTitle = c.title, targetNum = n, num = n), text) }
  fun insert(b: Book, title: String, text: String, after: Chapter?, num: Int?, file: String) {
    val t = title.trim().ifEmpty { "自訂章節" }
    put(b, ChapterPatch(of(b).firstOrNull { !it.replaces && norm(it.title) == norm(t) }?.id ?: newId(), "insert", t, file, afterUrl = after?.url ?: "", afterNum = after?.let { ChapterDoc.number(it.title) }, num = num ?: ChapterDoc.number(t)), text)
  }
  fun remove(b: Book, id: String) { val h = b.bookUrl.md5; File(dir(h), "$id.txt").delete(); save(h, load(h).filter { it.id != id }) }
  fun clear(b: Book) = save(b.bookUrl.md5, emptyList())
  /** 換源：帶到新書，之後改用章號與標題對 */
  fun move(a: Book, b: Book) {
    val x = a.bookUrl.md5
    val y = b.bookUrl.md5
    val old = load(x)
    if (x == y || old.isEmpty()) return
    val l = load(y).toMutableList()
    for (p in old) if (l.none { it.id == p.id }) { val f = File(dir(x), p.id + ".txt"); if (f.exists()) { f.copyTo(File(dir(y), p.id + ".txt"), true); l += p.copy(targetUrl = "", afterUrl = "") } }
    save(y, l)
  }

  // MARK: 配對計畫

  /** [at]：替換哪章，或插在哪章後面；null 是目錄尾端 */
  data class Plan(val doc: ChapterDoc, val replaces: Boolean, val at: Int?, val on: Boolean = true, val conflict: Boolean = false)
  fun plan(docs: List<ChapterDoc>, toc: List<Chapter>): List<Plan> {
    val nums = toc.map { ChapterDoc.number(it.title) }
    val byNum = HashMap<Int, Int>()
    nums.forEachIndexed { i, n -> if (n != null && !ChapterDoc.extra(toc[i].title)) byNum.putIfAbsent(n, i) }
    fun anchor(n: Int?): Int? = if (toc.isEmpty()) null else if (n == null) toc.size - 1 else byNum[n] ?: near(nums, n) ?: (toc.size - 1)
    val names = toc.map { norm(it.title) }
    val l = docs.map { d ->
      if (d.extra) return@map Plan(d, false, anchor(d.num))
      val t = norm(d.title)
      val hit = d.num?.let { byNum[it] } ?: if (t.length >= 2) names.indexOfFirst { it.isNotEmpty() && (it == t || t in it || it in t) }.takeIf { it >= 0 } else null
      Plan(d, hit != null, hit ?: anchor(d.num))
    }.sortedWith(compareBy({ it.doc.num ?: Int.MAX_VALUE }, { it.doc.extra }, { it.doc.file })).toMutableList()
    // 同一章有好幾個檔：優先不是 (1) 副本、不是合章、字數多的
    for (g in l.indices.filter { l[it].replaces }.groupBy { l[it].at }.values) if (g.size > 1) {
      val best = g.minWith(compareBy({ l[it].doc.file.has("\\(\\d+\\)") }, { l[it].doc.end != null }, { -l[it].doc.text.length }))
      for (i in g) l[i] = l[i].copy(conflict = true, on = i == best)
    }
    return l
  }
  /** 回傳 (替換, 插入) 章數 */
  fun apply(b: Book, plan: List<Plan>, toc: List<Chapter>): Pair<Int, Int> {
    var r = 0
    var n = 0
    for (p in plan) if (p.on && p.doc.text.isNotBlank()) {
      val c = p.at?.let(toc::getOrNull)
      if (p.replaces && c != null) { replace(b, c, p.doc.text, p.doc.file); r++ } else { insert(b, p.doc.title, p.doc.text, c, p.doc.num, p.doc.file); n++ }
    }
    return r to n
  }
}

/** 從 doc／docx／txt／md／rtf／zip 讀出來的一章。[end]：合章（第 214–216 章）的最後一章 */
data class ChapterDoc(val file: String, val title: String, val text: String, val num: Int? = null, val end: Int? = null, val extra: Boolean = false) {
  companion object {
    private const val D = "0-9零〇○一二两兩三四五六七八九十百千万萬"
    fun integer(raw: String): Int? {
      val s = raw.trim().ifEmpty { return null }
      s.toIntOrNull()?.let { return it }
      var total = 0
      var section = 0
      var n = 0
      for (c in s) when (c) {
        '十', '百', '千' -> { section += maxOf(n, 1) * (if (c == '十') 10 else if (c == '百') 100 else 1000); n = 0 }
        '万', '萬' -> { total += (section + n) * 10000; section = 0; n = 0 }
        '零', '〇', '○' -> n = 0
        '两', '兩' -> n = 2
        else -> n = "一二三四五六七八九".indexOf(c).let { if (it >= 0) it + 1 else Character.digit(c, 10).takeIf { d -> d >= 0 } ?: return null }
      }
      return total + section + n
    }
    fun range(t: String): Pair<Int, Int>? = t.rx("第\\s*([$D]+)\\s*章?\\s*(?:[-~～至到]+)\\s*第?\\s*([$D]+)\\s*[章节節回話话集]")?.let { g -> (integer(g[1]!!) ?: return null) to (integer(g[2]!!) ?: return null) }
    fun number(t: String): Int? = range(t)?.first ?: t.rx("第\\s*([$D]+)\\s*[章节節回話话集]")?.let { integer(it[1]!!) } ?: t.rx("^\\s*(\\d{1,5})(?:[\\s._\\-、：:]+|$)")?.get(1)?.toIntOrNull()
    fun extra(t: String) = t.has("番外|後記|后记|特別篇|特别篇|彩蛋|外傳|外传|if線|if线", true)

    fun read(file: String, d: ByteArray, outer: String? = null, depth: Int = 0): List<ChapterDoc> {
      if (zip(d) && !file.lowercase().endsWith(".docx") && depth < 4 && entry(d, "word/document.xml") == null) return unzip(file, d, depth)
      val t = tidy(plain(d)).ifEmpty { return emptyList() }
      fun clean(s: String) = s.substringAfterLast('/').cut("\\.(docx?|txt|md|rtf|zip)$", true).cut("\\s*\\(\\d+\\)\\s*$").trim()
      val base = clean(file)
      val hint = outer?.let(::clean) ?: ""
      // 壓縮包裡的檔名沒有章號時，用外層檔名
      val title = if (number(base) != null || hint.isEmpty()) base else hint
      val r = range(title)
      val name = file.substringAfterLast('/')
      merged(t, name, r != null)?.let { return it }
      return listOf(ChapterDoc(if (outer != null) "$outer / $name" else name, title.ifEmpty { base }, t, number(title) ?: number(t.lineSequence().firstOrNull { it.isNotBlank() } ?: ""), r?.let { (a, b) -> if (b > a) b else null }, extra(title) || extra(hint)))
    }
    private fun zip(d: ByteArray) = d.size > 3 && d[0].toInt() == 0x50 && d[1].toInt() == 0x4B && d[2].toInt() == 3
    private fun entry(d: ByteArray, n: String): ByteArray? = runCatching { ZipInputStream(ByteArrayInputStream(d), Charsets2.gb18030).use { z -> while (true) { val e = z.nextEntry ?: break; if (e.name == n) return z.readBytes() } }; null }.getOrNull()
    /** Windows 打包的檔名多半是 GBK，沒有標記時照 GBK 解 */
    private fun unzip(name: String, d: ByteArray, depth: Int): List<ChapterDoc> {
      val l = ArrayList<Pair<String, ByteArray>>()
      runCatching { ZipInputStream(ByteArrayInputStream(d), Charsets2.gb18030).use { z -> while (true) {
        val e = z.nextEntry ?: break
        if (e.isDirectory || e.name.startsWith("__MACOSX/") || e.name.substringAfterLast('/').startsWith("._") || !e.name.has("\\.(docx?|txt|md|rtf|zip)$", true)) continue
        // 其實是 UTF-8 卻沒標記的，照 GBK 解會變亂碼：能還原就還原
        val raw = e.name.toByteArray(Charsets2.gb18030)
        val n = String(raw, Charsets.UTF_8).takeIf { '\uFFFD' !in it } ?: e.name
        val b = z.readBytes()
        if (b.isNotEmpty()) l += n to b
      } } }
      return l.flatMap { (n, b) -> read(n, b, if (l.size == 1) name else null, depth + 1) }
    }
    /** 一個檔裡有好幾章：依標題行拆開 */
    private fun merged(t: String, file: String, expect: Boolean): List<ChapterDoc>? {
      val lines = t.split('\n')
      val at = lines.mapIndexedNotNull { i, x -> x.trim().takeIf { it.isNotEmpty() && it.length <= 52 && it.has("^第\\s*[$D]+\\s*[章节節回話话集]") }?.let { l -> number(l)?.let { Triple(i, l, it) } } }
      if (at.size < 2 || !expect && at.size == 2 && at[0].third == at[1].third) return null
      return at.mapIndexedNotNull { k, (i, l, n) -> lines.subList(i + 1, at.getOrNull(k + 1)?.first ?: lines.size).joinToString("\n").trim().takeIf { it.length >= 20 }?.let { ChapterDoc("$file（自動拆章）", l, tidy(it), n, null, extra(l)) } }.takeIf { it.size >= 2 }
    }
    fun tidy(s: String): String {
      val out = ArrayList<String>()
      for (l in s.replace("\r\n", "\n").replace('\r', '\n').split('\n')) if (l.isBlank()) { if (out.isNotEmpty() && out.last().isNotEmpty()) out += "" } else out += l.trimEnd()
      return out.joinToString("\n").trim()
    }
    fun plain(d: ByteArray): String {
      if (zip(d)) return docx(d)
      if (d.size > 8 && d[0] == 0xD0.toByte() && d[1] == 0xCF.toByte() && d[2].toInt() == 0x11) return Word97.text(d)
      if (d.size > 5 && String(d, 0, 5, Charsets.ISO_8859_1) == "{\\rtf") return rtf(d)
      val t = Charsets2.decode(d)
      return if (t.trimStart().take(40).has("^(<!doctype html|<html|<body)", true)) HtmlText.format(t) else t
    }
    private fun docx(d: ByteArray): String {
      val x = entry(d, "word/document.xml") ?: return ""
      fun walk(n: Node, s: StringBuilder) {
        val e = n as? Element ?: return
        when (e.tagName()) { "w:t" -> e.childNodes().forEach { if (it is TextNode) s.append(it.wholeText) }; "w:tab" -> s.append('\t'); "w:br", "w:cr" -> s.append('\n'); else -> e.childNodes().forEach { walk(it, s) } }
      }
      return Jsoup.parse(String(x), "", Parser.xmlParser()).getElementsByTag("w:p").joinToString("\n") { StringBuilder().also { s -> walk(it, s) }.toString() }
    }
    private fun rtf(b: ByteArray): String {
      val out = StringBuilder()
      val hex = ByteArrayOutputStream()
      var i = 0
      var depth = 0
      var skip = 0
      fun flush() { if (hex.size() > 0) out.append(String(hex.toByteArray(), Charsets2.gb18030)); hex.reset() }
      fun at(s: String) = s.indices.all { i + it < b.size && b[i + it].toInt() == s[it].code }
      fun alpha(k: Int) = k < b.size && (b[k].toInt() or 32) in 97..122
      while (i < b.size) {
        val c = b[i].toInt() and 255
        if (c == 123) { flush(); depth++; if (skip == 0 && listOf("{\\*", "{\\fonttbl", "{\\colortbl", "{\\stylesheet", "{\\info").any(::at)) skip = depth; i++ }
        else if (c == 125) { flush(); if (skip == depth) skip = 0; depth = maxOf(depth - 1, 0); i++ }
        else if (skip > 0) i++
        else if (c == 92) {
          i++
          if (i >= b.size) break
          val n = b[i].toInt() and 255
          if (n == 39 && i + 2 < b.size) { String(b, i + 1, 2, Charsets.ISO_8859_1).toIntOrNull(16)?.let(hex::write); i += 3; continue }
          flush()
          if (!alpha(i)) { if (n == 92 || n == 123 || n == 125) out.append(n.toChar()) else if (n == 10 || n == 13) out.append('\n'); i++; continue }
          val s = i
          while (alpha(i)) i++
          val word = String(b, s, i - s, Charsets.ISO_8859_1)
          val t = i
          if (i < b.size && b[i].toInt() == 45) i++
          while (i < b.size && b[i] in 48..57) i++
          val num = String(b, t, i - t, Charsets.ISO_8859_1).toIntOrNull()
          if (i < b.size && b[i].toInt() == 32) i++
          when (word) { "par", "line" -> out.append('\n'); "tab" -> out.append("  "); "u" -> { if (num != null) out.append((num and 0xFFFF).toChar()); if (i < b.size && b[i].toInt() == 63) i++ } }
        } else { if (c != 10 && c != 13) { flush(); out.append(c.toChar()) }; i++ }
      }
      flush()
      return out.toString()
    }
  }
}

/** Word 97–2003 的 .doc：OLE2 容器＋分段表 */
private object Word97 {
  private class B(val d: ByteArray) {
    val size get() = d.size
    operator fun get(i: Int) = if (i in d.indices) d[i].toInt() and 255 else 0
    fun u16(i: Int) = this[i] or (this[i + 1] shl 8)
    fun u32(i: Int) = u16(i).toLong() or (u16(i + 2).toLong() shl 16)
    fun i32(i: Int) = u32(i).toInt()
    fun cut(a: Int, b: Int): ByteArray { val s = a.coerceIn(0, size); return d.copyOfRange(s, b.coerceIn(s, size)) }
  }
  private const val END = 0xFFFFFFFAL

  fun text(x: ByteArray): String {
    val st = streams(B(x))
    val w = st["WordDocument"]?.let(::B) ?: return ""
    if (w.size < 0x1AA) return ""
    val tbl = (st[if (w.u16(0x0A) and 0x200 != 0) "1Table" else "0Table"] ?: st["1Table"] ?: st["0Table"])?.let(::B)
    fun wide(o: Int, n: Int) = String(w.cut(o, o + n), Charsets.UTF_16LE)
    val off = w.i32(0x1A2)
    val len = w.i32(0x1A6)
    val limit = w.i32(0x4C)
    if (tbl != null && len > 0 && off >= 0 && off + len <= tbl.size) {
      val c = B(tbl.cut(off, off + len))
      var p = 0
      while (p < c.size) {
        if (c[p] == 1) { p += 3 + c.u16(p + 1); continue }
        if (c[p] != 2) break
        val s = p + 5
        val n = (c.i32(p + 1) - 4) / 12
        if (n <= 0) break
        val out = StringBuilder()
        for (i in 0 until n) {
          val cnt = c.i32(s + (i + 1) * 4) - c.i32(s + i * 4)
          val fc = c.i32(s + (n + 1) * 4 + i * 8 + 2)
          if (cnt <= 0) continue
          if (fc and 0x40000000 != 0) { val o = (fc and 0x3FFFFFFF) shr 1; out.append(String(w.cut(o, o + cnt), Charset.forName("windows-1252"))) } else out.append(wide(fc and 0x3FFFFFFF, cnt * 2))
        }
        return clean(if (limit > 0) out.take(limit).toString() else out.toString())
      }
    }
    val a = w.i32(0x18)
    val b = w.i32(0x1C)
    return if (b > a && b <= w.size) clean(wide(a, b - a)) else ""
  }
  /** 欄位代碼只留顯示的部分 */
  private fun clean(s: String) = buildString {
    var depth = 0
    var shown = false
    for (c in s) when (c.code) {
      0x13 -> { depth++; shown = false }
      0x14 -> if (depth > 0) shown = true
      0x15 -> { depth = maxOf(depth - 1, 0); if (depth == 0) shown = false }
      else -> if (depth == 0 || shown) when (c.code) { 7, 0x0A, 0x0B, 0x0D -> append('\n'); 9 -> append("  "); else -> if (c.code >= 0x20) append(c) }
    }
  }
  private fun streams(d: B): Map<String, ByteArray> {
    val ss = d.u16(30)
    val ms = d.u16(32)
    if (ss !in 7..16 || ms !in 4..ss) return emptyMap()
    val sec = 1 shl ss
    val mini = 1 shl ms
    fun at(s: Long) = (s + 1) * sec
    val difat = (0 until 109).map { d.u32(76 + it * 4) }.toMutableList()
    var s = d.u32(68)
    val seen = HashSet<Long>()
    while (s < END && seen.add(s) && at(s) + sec <= d.size) { val o = at(s).toInt(); for (i in 0 until sec / 4 - 1) difat += d.u32(o + i * 4); s = d.u32(o + sec - 4) }
    val fat = ArrayList<Long>()
    for (f in difat) if (f < END && at(f) + sec <= d.size) { val o = at(f).toInt(); for (i in 0 until sec / 4) fat += d.u32(o + i * 4) }
    fun chain(start: Long, size: Int? = null): ByteArray {
      val out = ByteArrayOutputStream()
      var k = start
      val had = HashSet<Long>()
      while (k < END && k < fat.size && had.add(k) && at(k) < d.size) { out.write(d.cut(at(k).toInt(), (at(k) + sec).toInt())); if (size != null && out.size() >= size) break; k = fat[k.toInt()] }
      return out.toByteArray().let { if (size != null && size in 0..it.size) it.copyOf(size) else it }
    }
    val mf = B(if (d.u32(60) < END) chain(d.u32(60)) else ByteArray(0))
    val dir = B(chain(d.u32(48)))
    class E(val name: String, val type: Int, val start: Long, val size: Int)
    val l = (0 until dir.size - 127 step 128).mapNotNull { i -> val n = dir.u16(i + 64); if (dir[i + 66] == 0 || n !in 2..64) null else E(String(dir.cut(i, i + n - 2), Charsets.UTF_16LE), dir[i + 66], dir.u32(i + 116), dir.i32(i + 120)) }
    val small = B(l.firstOrNull { it.type == 5 }?.let { chain(it.start, it.size) } ?: ByteArray(0))
    val out = HashMap<String, ByteArray>()
    for (e in l) if (e.type == 2) {
      if (e.size >= d.u32(56)) { out[e.name] = chain(e.start, e.size); continue }
      val x = ByteArrayOutputStream()
      var k = e.start
      val had = HashSet<Long>()
      while (k < END && k * 4 < mf.size && x.size() < e.size && had.add(k)) { x.write(small.cut((k * mini).toInt(), ((k + 1) * mini).toInt())); k = mf.u32((k * 4).toInt()) }
      out[e.name] = x.toByteArray().let { if (e.size in 0..it.size) it.copyOf(e.size) else it }
    }
    return out
  }
}
