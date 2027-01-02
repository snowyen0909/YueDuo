package com.yueduo.reader.core

/** 用系統的斷詞找題材詞：要剛好落在詞的邊界才算，「大明星」裡沒有「大明」，「中原神話」裡沒有「原神」 */
object Words {
  /** 接在題材後面還是同一個意思：修仙者、末世文 */
  private const val TAILS = "者流文系向类型风"
  private val gap = Regex("[\\s\\p{P}\\p{S}]+")
  private val tool = ThreadLocal<android.icu.text.BreakIterator?>()

  /** 每個詞的開頭與結尾；系統沒有斷詞可用時是 null */
  fun cuts(s: String): Set<Int>? = try {
    val b = tool.get() ?: android.icu.text.BreakIterator.getWordInstance(java.util.Locale.SIMPLIFIED_CHINESE).also { tool.set(it) }
    b.setText(s)
    val out = HashSet<Int>()
    var i = b.first()
    while (i != android.icu.text.BreakIterator.DONE) { out += i; i = b.next() }
    out.takeIf { s.length in it }
  } catch (_: Throwable) { null }

  internal fun fits(s: String, cuts: Set<Int>, from: Int, to: Int): Boolean {
    if (from !in cuts) return false
    if (to in cuts) return true
    // 整個在同一個詞裡，後面只多一個「者、文」
    return to < s.length && s[to] in TAILS && to + 1 in cuts && (from + 1 until to).none { it in cuts }
  }
  /** 每個詞出現幾次。[text] 要先轉成簡體，標點留著 */
  fun count(text: String, words: List<String>): Map<String, Int> {
    val may = words.filter { it in text }
    if (may.isEmpty()) return emptyMap()
    val out = HashMap<String, Int>()
    for (s in text.split(gap)) {
      val l = may.filter { it in s }
      if (l.isEmpty()) continue
      val c = cuts(s)
      for (w in l) {
        var i = s.indexOf(w)
        while (i >= 0) { if (c == null || fits(s, c, i, i + w.length)) out.merge(w, 1, Int::plus); i = s.indexOf(w, i + w.length) }
      }
    }
    return out
  }
}
