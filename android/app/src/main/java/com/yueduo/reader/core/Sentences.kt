package com.yueduo.reader.core

/** 朗讀用的一小段；位置對應正文 */
data class Sentence(val start: Int, val text: String) { val end get() = start + text.length }

object Sentences {
  private fun letters(s: String) = s.any { it.isLetterOrDigit() }

  /** [comma] 為 true 時逗號就切（系統語音較快）；為 false 時整句才切（線上語音自己會停頓） */
  fun ranges(content: String, max: Int = 120, minLen: Int = 4, comma: Boolean = true): List<Sentence> {
    val p = if (comma) "[^。！？!?；;…，,\\n]+[。！？!?；;…，,」』”\"）)]*" else "[^。！？!?；;…\\n]+[。！？!?；;…」』”\"）)]*"
    val soft = if (comma) "、：:" else "，,、：:"
    val raw = ArrayList<Sentence>()
    for (m in Rx.make(p)!!.findAll(content)) {
      var start = m.range.first + m.value.indexOfFirst { !it.isWhitespace() }.coerceAtLeast(0)
      var text = m.value.trim()
      while (text.length > max) {
        var cut = text.take(max).indexOfLast { it in soft }.let { if (it >= max / 3) it + 1 else max }
        // 不要把一個字切成兩半
        if (text[cut].isLowSurrogate()) cut--
        raw += Sentence(start, text.substring(0, cut))
        val rest = text.substring(cut)
        start += cut + rest.takeWhile { it.isWhitespace() }.length
        text = rest.trim()
      }
      if (text.isNotEmpty()) raw += Sentence(start, text)
    }
    // 太短、或只有標點的接到後面那段；同一段落內才合併
    val out = ArrayList<Sentence>()
    var carry: Sentence? = null
    for (r in raw) {
      var cur = r
      carry?.let { c -> if ('\n' in content.substring(c.end, cur.start)) out += c else cur = Sentence(c.start, content.substring(c.start, cur.end)) }
      carry = null
      if (cur.text.count { it.isLetterOrDigit() } < minLen) carry = cur else out += cur
    }
    carry?.let { if (letters(it.text)) out += it }
    return out.filter { letters(it.text) }
  }

  /** 合成用的短句（一次合成整段會等太久） */
  fun parts(text: String, max: Int = 80): List<String> {
    val out = ArrayList<String>()
    for (m in Rx.make("[^。！？!?；;…\\n]+[。！？!?；;…」』”\"）)]*")!!.findAll(text)) {
      var s = m.value.trim()
      while (s.length > max) {
        var cut = s.take(max).indexOfLast { it in "，,、：:" }.let { if (it >= max / 3) it + 1 else max }
        if (s[cut].isLowSurrogate()) cut--
        out += s.substring(0, cut).trim()
        s = s.substring(cut).trim()
      }
      if (s.isNotEmpty()) out += s
    }
    // 合併太短的句子，減少停頓
    val merged = ArrayList<String>()
    for (s in out) if (merged.isNotEmpty() && merged.last().length + s.length <= 24) merged[merged.size - 1] += s else merged += s
    return merged.filter(::letters)
  }
}

/** 讀音替換：只改唸出來的字，正文、高亮與進度都不動 */
object Pronunciation {
  @Volatile private var cache: Pair<String, List<Pair<String, String>>> = "" to emptyList()
  val rules: List<Pair<String, String>>
    get() {
      val raw = Prefs.string("ttsPronunciation")
      cache.let { if (it.first == raw) return it.second }
      val l = Json.parse(raw).asList().map { it.asMap() }.map { Json.text(it["from"]) to Json.text(it["to"]) }.filter { it.first.isNotEmpty() }.sortedByDescending { it.first.length }
      cache = raw to l
      return l
    }
  fun save(l: List<Pair<String, String>>) = Prefs.set("ttsPronunciation", Json.string(l.map { mapOf("from" to it.first, "to" to it.second) }))
  /** 長的詞優先，同一位置只換一次 */
  fun apply(text: String, rs: List<Pair<String, String>> = rules): String {
    if (rs.isEmpty()) return text
    val o = StringBuilder()
    var i = 0
    while (i < text.length) {
      val r = rs.firstOrNull { text.startsWith(it.first, i) }
      if (r != null) { o.append(r.second); i += r.first.length } else o.append(text[i++])
    }
    return o.toString()
  }
}

/** 朗讀用的一章：簡繁和閱讀頁相同，位置就是進度的算法 */
object ChapterText {
  /** 排好要顯示的一章：淨化、翻譯、簡繁。[old]：對照模式裡是原文的那幾段；[todo]：要拿去翻譯的段落，已經翻好或不用翻是空的 */
  class Ready(val title: String, val blocks: List<Block>, val skipped: Int, val old: Set<Int>, val todo: List<String>, val translated: Boolean, val foreign: Boolean)
  fun ready(b: Book, ch: Chapter, source: List<Block>, raw: Boolean, cv: String, original: Boolean = false): Ready {
    val name = ReplaceRules.title(b, ch.title)
    var (blocks, skipped) = ChapterStore.withoutTitle(ReplaceRules.content(b, source, raw), name, raw)
    var title = if (b.origin == WebReader.ORIGIN) WebReader.displayTitle(name) else name
    val src = NovelTrans.source(blocks)
    val foreign = NovelTrans.foreign(src)
    var old = emptySet<Int>()
    var todo = emptyList<String>()
    var done = false
    if (foreign && !original && NovelTrans.on(b)) {
      val t = NovelTrans.cached(b, ch, src)
      if (t == null) todo = src else {
        NovelTrans.apply(blocks, t, NovelTrans.both, raw).let { blocks = it.first; old = it.second }
        if (t.title.isNotEmpty()) title = t.title
        done = true
      }
    }
    if (cv.isNotEmpty()) {
      blocks = blocks.mapIndexed { i, x -> if (x is Block.Text && i !in old) Block.Text(ChineseConvert.convert(x.s, cv)) else x }
      title = ChineseConvert.convert(title, cv)
    }
    return Ready(title, blocks, skipped, old, todo, done, foreign)
  }
  /** [translate]：還沒翻的先翻好 */
  suspend fun spoken(b: Book, s: BookSource?, l: List<Chapter>, i: Int, translate: Boolean = false): String {
    val blocks = ChapterStore.load(b, s, l, i, ScriptWorker.preload)
    val raw = b.isLocal && !b.isEpub
    val cv = ChineseConvert.mode
    var r = ready(b, l[i], blocks, raw, cv)
    if (translate && r.todo.isNotEmpty()) try { NovelTrans.run(b, l[i], r.todo); r = ready(b, l[i], blocks, raw, cv) } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (_: Exception) {}
    // 對照時只唸譯文，原文換成一樣長的空白，位置才不會跑掉
    return spoken(r.blocks.mapIndexed { k, x -> if (x is Block.Text && k in r.old) Block.Text(" ".repeat(ParaComments.mask(x.s).length)) else x }, r.skipped, raw)
  }
  fun spoken(blocks: List<Block>, extBase: Int = 0, raw: Boolean = false): String = buildString {
    append(" ".repeat(extBase))
    for (b in blocks) when (b) {
      is Block.Text -> { if (!raw) append("　　"); append(ParaComments.mask(b.s)); append('\n') }
      is Block.Image -> if (raw) { append(" ".repeat(b.name.length + 12)); append('\n') }
    }
  }
}
