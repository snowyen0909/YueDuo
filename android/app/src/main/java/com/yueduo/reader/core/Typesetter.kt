package com.yueduo.reader.core

/** 影響排版的參數，單位都是像素；顏色不在裡面，換主題不用重排 */
data class PageStyle(
  val fontSize: Float = 20f,
  /** 行高是字級的幾倍；段距同 */
  val lineHeight: Float = 1.6f, val paraSpacing: Float = 0.5f,
  /** 匯入字體的代號；null 用系統字 */
  val font: String? = null,
  /** 段首空兩格 */
  val indent: Boolean = true,
  /** 上下捲動：圖不獨佔一頁 */
  val scroll: Boolean = false,
  /** 字與字之間固定多留一點 */
  val kern: Float = 0f,
  val width: Float = 0f, val height: Float = 0f,
  /** 一點幾個像素，和段評氣泡的大小 */
  val dp: Float = 1f, val bubble: BubbleStyle = BubbleStyle().metrics,
) {
  val gap get() = fontSize * paraSpacing
  val big get() = fontSize * 1.35f
}

/** 量字寬；和畫字的字型分開，排版就能單獨測試 */
interface Meter {
  /** 每個 UTF-16 單位的寬度，組合字後面的單位是 0 */
  fun widths(s: String, bold: Boolean): FloatArray
  /** 字的上緣（正數）與下緣 */
  fun ascent(bold: Boolean): Float
  fun descent(bold: Boolean): Float
}

/** 排好的一行。[xs] 比字數多一個，是每個字的左緣與最後的右緣；[cuts] 是要一起畫的小段的起點 */
class Line(val start: Int, val end: Int, val top: Float, val base: Float, val bottom: Float, val xs: FloatArray, val cuts: IntArray, val bold: Boolean)
class Rect4(val l: Float, val t: Float, val r: Float, val b: Float)
class Pic(val box: Rect4, val name: String, val start: Int)
/** 段落末尾的段評氣泡，或獨立一行的評論卡片 */
class Mark(val box: Rect4, val comment: ParaComment?, val card: CommentCard? = null) { val url get() = comment?.url ?: card!!.url; val title get() = comment?.title ?: card!!.title }

class LaidPage(val start: Int, val lines: List<Line>, val pics: List<Pic>, /** 這頁實際用掉的高度（上下捲動用） */ val used: Float, val marks: List<Mark> = emptyList()) {
  /** 點到哪個段評；小的多留一點邊 */
  fun mark(x: Float, y: Float, slop: Float): Mark? = marks.firstOrNull { x >= it.box.l - slop && x <= it.box.r + slop && y >= it.box.t - slop && y <= it.box.b + slop }
  /** 一段字在畫面上的位置，一行一塊 */
  fun rects(a: Int, b: Int): List<Rect4> = lines.mapNotNull { l ->
    val s = maxOf(a, l.start)
    val e = minOf(b, l.end)
    if (e <= s) null else Rect4(l.xs[s - l.start], l.top, maxOf(l.xs[e - l.start], l.xs[s - l.start] + 1), l.bottom)
  }
  /** 離這點最近的字 */
  fun index(x: Float, y: Float): Int? {
    val l = lines.minByOrNull { if (y < it.top) it.top - y else if (y > it.bottom) y - it.bottom else 0f } ?: return pics.firstOrNull()?.start
    var i = 0
    while (i < l.end - l.start - 1 && x >= (l.xs[i + 1])) i++
    while (i > 0 && l.xs[i] == l.xs[i + 1]) i--
    return l.start + i
  }
  fun top(pos: Int): Float = lines.firstOrNull { pos < it.end }?.top ?: pics.firstOrNull { it.start >= pos }?.box?.t ?: lines.lastOrNull()?.top ?: 0f
}

class ChapterLayout(val title: String, val pages: List<LaidPage>, val text: String, private val paras: List<Para>, val style: PageStyle) {
  /** 每段在排版字串裡的起點、在共用位置算法裡的起點、段前空白數、長度 */
  class Para(val start: Int, val ext: Int, val lead: Int, val len: Int)
  val length get() = text.length

  private inline fun <T> last(l: List<T>, v: Int, f: (T) -> Int): Int {
    var lo = 0
    var hi = l.size
    while (lo < hi) { val m = (lo + hi) ushr 1; if (f(l[m]) <= v) lo = m + 1 else hi = m }
    return lo - 1
  }
  /** 排版位置 → 共用位置 */
  fun ext(pos: Int): Int {
    val p = paras.getOrNull(last(paras, pos) { it.start }) ?: return 0
    return if (pos == p.start) p.ext else p.ext + p.lead + minOf(pos - p.start, p.len)
  }
  /** 共用位置 → 排版位置 */
  fun pos(ext: Int): Int {
    if (ext <= 0) return 0
    val p = paras.getOrNull(last(paras, ext) { it.ext }) ?: return 0
    return p.start + (ext - p.ext - p.lead).coerceIn(0, p.len)
  }
  fun page(pos: Int) = maxOf(last(pages, pos) { it.start }, 0)
  fun string(a: Int, b: Int) = text.substring(a.coerceIn(0, length), b.coerceIn(0, length)).replace("\uFFFC", "")
}

/** 斷行規則 */
object Breaks {
  /** 不能放在行首 */
  private const val NO_START = "，。、；：？！）」』】》〉〕｝”’…—～·‧・,.!?:;)]}%‰℃°々〻ー︰﹐﹑﹒﹔﹕﹖﹗ぁぃぅぇぉっゃゅょァィゥェォッャュョ"
  /** 不能放在行尾 */
  private const val NO_END = "（「『【《〈〔｛“‘([{$￥#＃"
  private val start = BooleanArray(65536).also { a -> NO_START.forEach { a[it.code] = true } }
  private val end = BooleanArray(65536).also { a -> NO_END.forEach { a[it.code] = true } }

  /** 西文單字的一部分：中間不斷開也不撐開 */
  fun word(c: Char): Boolean = c.code < 0x2E80 && (c.isLetterOrDigit() || c == '\'' || c == '_' || c == '’') || c.code in 0x0300..0x036F
  /** 這兩個字要黏在一起：西文單字、破折號、刪節號 */
  fun glue(p: Char, n: Char) = (word(p) && word(n)) || (p == n && (p == '—' || p == '…' || p == '─'))
  /** [b] 前面能不能斷行 */
  fun ok(s: CharSequence, b: Int): Boolean {
    val p = s[b - 1]
    val n = s[b]
    if (n == ' ') return false  // 空白留在上一行尾
    if (start[n.code] || end[p.code]) return false
    return !glue(p, n)
  }
}

object Typesetter {
  /** 可以在背景執行緒呼叫。[raw]：本機檔的原文，自帶縮排與空行 */
  fun layout(title: String, blocks: List<Block>, s: PageStyle, m: Meter, extBase: Int = 0, raw: Boolean = false, imageSize: (String) -> Pair<Int, Int>?): ChapterLayout {
    val t0 = System.nanoTime()
    val text = StringBuilder()
    val paras = ArrayList<ChapterLayout.Para>()
    val pages = ArrayList<LaidPage>()
    var lines = ArrayList<Line>()
    var pics = ArrayList<Pic>()
    var marks = ArrayList<Mark>()
    var y = 0f
    var pageStart = 0
    val width = maxOf(s.width, s.fontSize * 2)
    val height = maxOf(s.height, s.fontSize * s.lineHeight)

    fun turn(next: Int) {
      if (lines.isEmpty() && pics.isEmpty() && marks.isEmpty()) return
      pages += LaidPage(pageStart, lines, pics, y, marks)
      lines = ArrayList()
      pics = ArrayList()
      marks = ArrayList()
      y = 0f
      pageStart = next
    }

    fun para(p: String, indent: Float, lineH: Float, after: Float, bold: Boolean, mark: ParaComment? = null) {
      val at = text.length
      text.append(p).append('\n')
      val w = m.widths(p, bold)
      val asc = m.ascent(bold)
      val rise = (lineH - asc - m.descent(bold)) / 2 + asc
      val n = p.length
      var i = 0
      do {
        val x0 = if (i == 0) indent else 0f
        val avail = width - x0
        // 先塞到放不下為止
        var j = i
        var x = 0f
        while (j < n) {
          val add = w[j]
          if (x + add > avail + 0.5f && j > i) break
          x += add
          if (add > 0 && !(j + 1 < n && Breaks.glue(p[j], p[j + 1]))) x += s.kern
          j++
        }
        val done = j >= n
        if (!done) {
          while (j < n && w[j] == 0f) j--  // 不拆開組合字
          var b = j
          while (b > i && (w[b] == 0f || !Breaks.ok(p, b))) b--
          if (b > i) j = b else {
            // 整行都不能斷（長網址之類）：硬拆
            j = maxOf(j, i + 1)
            while (j < n && w[j] == 0f) j++
          }
        }
        var e = j
        while (!done && e > i && p[e - 1] == ' ') e--  // 行尾空白不佔位
        // 可以撐開的縫
        var gaps = 0
        var used = 0f
        for (k in i until e) {
          used += w[k]
          if (k > i && w[k] > 0 && !Breaks.glue(p[k - 1], p[k])) gaps++
        }
        val rest = avail - used
        val each = when {
          done || gaps == 0 || bold -> s.kern
          rest / gaps > s.fontSize * 0.5f -> s.kern  // 差太多就不硬撐
          else -> rest / gaps
        }
        if (y + lineH > height + 0.5f && y > 0) turn(at + i)
        val xs = FloatArray(j - i + 1)
        val cuts = ArrayList<Int>()
        x = x0
        for (k in i until j) {
          val word = k > i && Breaks.glue(p[k - 1], p[k])
          if (k in (i + 1) until e && w[k] > 0 && !word) x += each
          if (k == i || (w[k] > 0 && !word && k < e)) cuts += k - i
          xs[k - i] = x
          if (k < e) x += w[k]
        }
        xs[j - i] = x
        lines += Line(at + i, at + j, y, y + rise, y + lineH, xs, cuts.toIntArray(), bold)
        y += lineH
        i = j
      } while (i < n)
      if (mark != null) {
        // 接在最後一個字後面；放不下就自己一行
        val (mw, mh) = s.bubble.size(mark, s.fontSize, s.dp)
        var x = (lines.lastOrNull()?.takeIf { it.end == at + n }?.let { it.xs.last() } ?: indent) + 6 * s.dp
        if (x + mw > width + 0.5f || lines.isEmpty()) { if (y + lineH > height + 0.5f && y > 0) turn(at + n); x = 0f; y += lineH }
        val mid = y - lineH + rise - (asc - m.descent(bold)) / 2
        marks += Mark(Rect4(x, mid - mh / 2, x + mw, mid + mh / 2), mark)
      }
      y += after
    }

    val big = s.big
    if (title.isNotEmpty()) para(title, 0f, big * 1.5f, s.gap * 2, true)
    var ext = extBase
    val lineH = s.fontSize * s.lineHeight
    for (b in blocks) when (b) {
      is Block.Text -> {
        val t = b.s
        if (raw && t.isBlank()) { ext += t.length + 1; continue }
        val lead = if (raw) t.indexOfFirst { it !in " \t\u3000\u00A0" }.coerceAtLeast(0) else 2
        val card = ParaComments.card(t)
        if (card != null) {
          val h = (if (card.subtitle.isEmpty()) 44 else 56) * s.dp
          if (y + h > height + 0.5f && y > 0) turn(text.length)
          paras += ChapterLayout.Para(text.length, ext, if (raw) 0 else 2, 0)
          marks += Mark(Rect4(0f, y, width, y + h), null, card)
          text.append("\uFFFC\n")
          y += h + s.gap
          ext += t.length + if (raw) 1 else 3
          continue
        }
        val (whole, note) = if (raw) t.substring(lead).trimEnd() to null else ParaComments.split(t)
        val clean = whole
        paras += ChapterLayout.Para(text.length, ext, lead, clean.length)
        para(clean, if (raw && lead == 0 && !s.indent) 0f else s.fontSize * 2, lineH, s.gap, false, note)
        ext += t.length + if (raw) 1 else 3
      }
      is Block.Image -> {
        val (pw, ph) = imageSize(b.name) ?: continue
        val fit = minOf(width / pw, height / ph)
        val k = minOf(width / pw, height * 0.92f / ph, 2 * s.fontSize / 20f)
        var w = pw * k
        var h = ph * k
        var box = h
        // 夠大的插圖自己一頁、置中
        if (!s.scroll && h > height * 0.55f) { w = pw * fit; h = ph * fit; box = height }
        if (y > 0 && y + box > height + 0.5f) turn(text.length)
        val x = (width - w) / 2
        val top = y + (box - h) / 2
        pics += Pic(Rect4(x, top, x + w, top + h), b.name, text.length)
        text.append("\uFFFC\n")
        y += box + s.gap
      }
    }
    if (lines.isEmpty() && pics.isEmpty() && marks.isEmpty()) { if (pages.isEmpty()) pages += LaidPage(0, lines, pics, lineH) } else turn(text.length)
    Perf.since("排版一章", t0)
    return ChapterLayout(title, pages, text.toString(), paras, s)
  }
}
