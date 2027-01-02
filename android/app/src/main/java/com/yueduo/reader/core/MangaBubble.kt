package com.yueduo.reader.core

import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.roundToInt
import kotlin.math.sqrt

/** 一段字的位置；座標是佔整頁的比例。算法和 iOS 版（MangaBubble.swift）相同 */
data class MangaBox(val text: String, val x: Double, val y: Double, val w: Double, val h: Double, val vertical: Boolean = false) {
  val right get() = x + w
  val bottom get() = y + h
  val cx get() = x + w / 2
  val cy get() = y + h / 2
  val area get() = w * h
  fun holds(px: Double, py: Double, k: Double = 0.0) = px >= x - w * k && px <= right + w * k && py >= y - h * k && py <= bottom + h * k
  fun overlap(b: MangaBox) = maxOf(0.0, minOf(right, b.right) - maxOf(x, b.x)) * maxOf(0.0, minOf(bottom, b.bottom) - maxOf(y, b.y))
  /** 兩框邊緣的距離 */
  fun gap(b: MangaBox) = maxOf(0.0, x - b.right, b.x - right) to maxOf(0.0, y - b.bottom, b.y - bottom)
  fun grow(dx: Double, dy: Double): MangaBox { val a = maxOf(x - dx, 0.0); val b = maxOf(y - dy, 0.0); return copy(x = a, y = b, w = minOf(right + dx, 1.0) - a, h = minOf(bottom + dy, 1.0) - b) }
  fun union(b: MangaBox): MangaBox { val x0 = minOf(x, b.x); val y0 = minOf(y, b.y); return copy(x = x0, y = y0, w = maxOf(right, b.right) - x0, h = maxOf(bottom, b.bottom) - y0) }
}
/** 偵測到的氣泡、氣泡裡的字、氣泡外的字 */
data class MangaFind(val kind: Kind, val box: MangaBox, val score: Double) { enum class Kind { BUBBLE, TEXT, FREE } }
/** 整頁的點，ARGB */
class MangaPixels(val data: IntArray, val width: Int, val height: Int)

// MARK: 字分進氣泡

object MangaGroup {
  /** 重疊很多的只留分數高的；大氣泡包著小氣泡時兩個都留 */
  fun clean(l: List<MangaFind>): List<MangaFind> {
    val out = ArrayList<MangaFind>()
    for (a in l.sortedByDescending { it.score }) {
      val bubble = a.kind == MangaFind.Kind.BUBBLE
      if (out.none { b -> if (bubble != (b.kind == MangaFind.Kind.BUBBLE)) false else { val i = a.box.overlap(b.box); i > (a.box.area + b.box.area - i) * 0.55 || !bubble && i > minOf(a.box.area, b.box.area) * 0.8 } }) out += a
    }
    return out
  }
  /** [bubble] 是所在的氣泡，null 是沒找到；[free] 是確定在氣泡外面 */
  data class Item(val box: MangaBox, val bubble: MangaBox? = null, val free: Boolean = false)
  fun bubble(x: Double, y: Double, l: List<MangaFind>) = l.filter { it.kind == MangaFind.Kind.BUBBLE && it.box.holds(x, y) }.minByOrNull { it.box.area }?.box

  // MARK: 合併文字行

  fun isCJK(s: String) = s.has("[\\u3040-\\u30ff\\u3400-\\u9fff\\uac00-\\ud7af]")
  private fun hangul(s: String) = s.has("[\\uac00-\\ud7af]")
  private fun upright(b: MangaBox, source: String) = if (hangul(b.text) || !isCJK(b.text)) false else b.vertical || b.h > b.w * 1.35 || source == "ja" && b.h >= b.w * 1.05 && b.text.length >= 2
  /** 同一個對話框的幾行接成一段 */
  fun join(b: List<MangaBox>, source: String): MangaBox? {
    if (b.isEmpty()) return null
    val up = b.count { upright(it, source) } * 2 >= b.size && b.any { isCJK(it.text) }
    // 先分欄（行）再排，避免容差比較不一致
    val line = b.minOf { if (up) minOf(it.w, 1.0) else it.h } * 0.5
    val rows = ArrayList<ArrayList<MangaBox>>()
    for (i in if (up) b.sortedByDescending { it.cx } else b.sortedBy { it.cy }) {
      val r = rows.lastOrNull()?.first()
      if (r != null && (if (up) abs(r.cx - i.cx) else abs(r.cy - i.cy)) <= maxOf(line, 0.004)) rows.last() += i else rows += arrayListOf(i)
    }
    val l = rows.flatMap { r -> if (up) r.sortedBy { it.y } else r.sortedBy { it.x } }
    val t = l.joinToString(if (l.any { isCJK(it.text) && !hangul(it.text) }) "" else " ") { it.text.trim() }.replace(Regex("\\s+"), " ").trim()
    if (t.isEmpty()) return null
    val x = l.minOf { it.x }
    val y = l.minOf { it.y }
    val w = (l.maxOf { it.right } - x).coerceIn(0.01, 1.0)
    val h = (l.maxOf { it.bottom } - y).coerceIn(0.01, 1.0)
    return MangaBox(t, x, y, w, h, up && (h > w * 1.15 || b.any { it.vertical }) && !hangul(t))
  }
  /** 沒有氣泡可以參考時：距離近的行併成一句 */
  fun merge(b: List<MangaBox>, source: String, aspect: Double): List<MangaBox> {
    // 距離門檻是照一般頁面定的，條漫先換算成一般頁面的高度
    val k = maxOf(aspect / 1.5, 1.0)
    val l = b.map { it.copy(y = it.y * k, h = it.h * k) }
    val vert = l.map { upright(it, source) }
    val parent = IntArray(l.size) { it }
    fun find(a: Int): Int { var x = a; while (parent[x] != x) x = parent[x]; return x }
    for (i in l.indices) for (j in i + 1 until l.size) {
      val p = l[i]
      val q = l[j]
      val (gx, gy) = p.gap(q)
      val near = if (vert[i] && vert[j]) minOf(p.bottom, q.bottom) - maxOf(p.y, q.y) > -minOf(p.h, q.h) * 0.15 && gx <= maxOf(maxOf(p.w, q.w) * 1.35, 0.032)
      else if (!vert[i] && !vert[j]) minOf(p.right, q.right) - maxOf(p.x, q.x) > -minOf(p.w, q.w) * 0.12 && gy <= maxOf(maxOf(p.h, q.h) * 1.15, 0.025)
      else { val c = minOf(p.w, p.h, minOf(q.w, q.h)) * 0.8; gx <= c && gy <= c }
      if (near) parent[find(i)] = find(j)
    }
    return l.indices.groupBy(::find).values.mapNotNull { g -> join(g.map { l[it] }, source) }.map { it.copy(y = it.y / k, h = it.h / k) }
  }
  /** 閱讀順序：日文右到左，其他左到右 */
  fun sort(l: List<Item>, source: String): List<Item> {
    val ja = source == "ja" || l.any { it.box.text.has("[\\u3040-\\u30ff]") }
    return l.sortedWith(compareBy({ (it.box.y * 4).toInt() }, { if (ja) -it.box.x else it.box.x }, { it.box.y }))
  }

  // MARK: 一句話拆在兩格

  private val hang = listOf("けど", "けれど", "のに", "から", "ので", "なら", "たら", "って", "でも", "して", "は", "が", "を", "に", "と", "で", "も", "の", "는데", "지만", "면서", "니까", "해서", "려고", "다가", "은", "는", "이", "가", "을", "를")
  private val glue = setOf("and", "but", "so", "or", "because", "that", "if", "when", "to", "of", "with", "for", "the", "a", "my", "your", "is", "are")
  fun unfinished(s: String): Boolean {
    val t = s.trim()
    if (t.length < 2) return false
    if (t.has("[,，、—–\\-~～]$|(\\.\\.\\.|…)$")) return true
    if (t.has("[.!?。！？」』”\"）)♪♥]$")) return false
    return t.substringAfterLast(' ').lowercase() in glue || hang.any(t::endsWith)
  }
  /** 哪一格要接著下一格一起翻；回傳每組的編號 */
  fun pairs(l: List<Item>): List<List<Int>> {
    val out = ArrayList<List<Int>>()
    var i = 0
    while (i < l.size) {
      if (i + 1 < l.size && !l[i].free && !l[i + 1].free && l[i].box.text.length + l[i + 1].box.text.length <= 120 && unfinished(l[i].box.text)) {
        val a = l[i].bubble ?: l[i].box
        val b = l[i + 1].bubble ?: l[i + 1].box
        val (gx, gy) = a.gap(b)
        if (gx <= maxOf(a.w, b.w) * 0.6 && gy <= maxOf(a.h, b.h) * 0.6) { out += listOf(i, i + 1); i += 2; continue }
      }
      out += listOf(i++)
    }
    return out
  }
  fun join(a: String, b: String): String {
    val c = a.trim()
    val d = b.trim().cut("^(\\.{2,}|…+|[—–-]+)\\s*")
    return if (c.has("[\\u3040-\\u30ff\\u3400-\\u9fff，、…]$")) c + d else "$c $d"
  }
  /** 照原文長短切回兩格，盡量切在標點後面 */
  fun split(t: String, a: Int, b: Int): Pair<String, String> {
    val c = t.trim()
    if (c.length < 4) return c to ""
    val at = (c.length * maxOf(a, 1).toDouble() / (maxOf(a, 1) + maxOf(b, 1))).roundToInt().coerceIn(1, c.length - 1)
    val far = maxOf(3, c.length / 4)
    val mark = "，、。！？…—；,.!?; "
    // 沒有標點就切在詞的邊界，不把一個詞切開
    val cuts = MangaLayout.pieces(c).runningFold(0) { n, x -> n + x.length }.toSet()
    fun near(f: (Int) -> Boolean) = (1 until c.length).filter { abs(it - at) <= far && f(it) }.minByOrNull { abs(it - at) }
    val k = near { c[it - 1] in mark && c[it] !in mark } ?: near { it in cuts } ?: at
    return c.substring(0, k).trim() to c.substring(k).trim()
  }
}

// MARK: 氣泡形狀、擦字

/** 一塊縮小過的圖 */
private class Tile(p: MangaPixels, b: MangaBox, side: Int) {
  val x0 = (b.x * p.width).toInt().coerceIn(0, p.width - 1)
  val y0 = (b.y * p.height).toInt().coerceIn(0, p.height - 1)
  val x1 = minOf(maxOf(ceil(b.right * p.width).toInt(), x0 + 1), p.width)
  val y1 = minOf(maxOf(ceil(b.bottom * p.height).toInt(), y0 + 1), p.height)
  private val fw = x1 - x0
  private val fh = y1 - y0
  val ok = fw >= 8 && fh >= 8
  private val k = minOf(1.0, side.toDouble() / maxOf(fw, fh))
  val w = maxOf((fw * k).roundToInt(), 8)
  val h = maxOf((fh * k).roundToInt(), 8)
  /** 0～255 的 R、G、B */
  val c = FloatArray(w * h * 3)
  val sx = w.toDouble() / (x1 - x0)
  val sy = h.toDouble() / (y1 - y0)
  init {
    if (ok) for (y in 0 until h) {
      val a = y0 + y * fh / h
      val z = maxOf(y0 + (y + 1) * fh / h, a + 1)
      for (x in 0 until w) {
        val l = x0 + x * fw / w
        val r = maxOf(x0 + (x + 1) * fw / w, l + 1)
        var s0 = 0; var s1 = 0; var s2 = 0
        for (yy in a until z) for (xx in l until r) { val v = p.data[yy * p.width + xx]; s0 += v shr 16 and 255; s1 += v shr 8 and 255; s2 += v and 255 }
        val n = ((z - a) * (r - l)).toFloat()
        val o = (y * w + x) * 3
        c[o] = s0 / n; c[o + 1] = s1 / n; c[o + 2] = s2 / n
      }
    }
  }
}
private class Stack(n: Int) { private var a = IntArray(maxOf(n, 64)); var size = 0; private set; fun push(v: Int) { if (size == a.size) a = a.copyOf(size * 2); a[size++] = v }; fun pop() = a[--size] }

object MangaPaint {
  /** 氣泡裡面的輪廓，x、y 交錯，佔整頁的比例；空的是找不到，改蓋圓角方塊 */
  class Shape(val points: DoubleArray, val bg: Int)
  fun rgb(r: Float, g: Float, b: Float): Int = 0xFF000000.toInt() or (r.toInt().coerceIn(0, 255) shl 16) or (g.toInt().coerceIn(0, 255) shl 8) or b.toInt().coerceIn(0, 255)
  fun light(c: Int) = (0.299 * (c shr 16 and 255) + 0.587 * (c shr 8 and 255) + 0.114 * (c and 255)) / 255

  /** 從字旁邊的底色往外填，碰到框線就停；底色不是單色回傳 null */
  fun shape(p: MangaPixels, text: MangaBox, bubble: MangaBox?): Shape? {
    val a = shape(p, text, bubble, 0.6)
    // 不知道氣泡多大：先看附近，不夠再看遠一點
    return if (bubble == null && a?.points?.isEmpty() == true) shape(p, text, null, 1.8) else a
  }
  private fun shape(p: MangaPixels, text: MangaBox, bubble: MangaBox?, wide: Double): Shape? {
    val pw = p.width.toDouble()
    val ph = p.height.toDouble()
    val area = if (bubble != null) { val m = maxOf(3.0, minOf(bubble.w * pw, bubble.h * ph) * 0.04); bubble.union(text).grow(m / pw, m / ph) } else { val m = minOf(text.w * pw, text.h * ph) * wide; text.grow(m / pw, m / ph) }
    val t = Tile(p, area, 200)
    if (!t.ok) return null
    val w = t.w
    val h = t.h
    fun cx(v: Double) = ((v * pw - t.x0) * t.sx).roundToInt().coerceIn(0, w - 1)
    fun cy(v: Double) = ((v * ph - t.y0) * t.sy).roundToInt().coerceIn(0, h - 1)
    val l = cx(text.x); val r = cx(text.right); val a = cy(text.y); val z = cy(text.bottom)
    // 字框裡最多的顏色就是底色
    val bins = HashMap<Int, FloatArray>()
    for (y in a..z) for (x in l..r) {
      val o = (y * w + x) * 3
      val b = bins.getOrPut(t.c[o].toInt() / 24 or (t.c[o + 1].toInt() / 24 shl 4) or (t.c[o + 2].toInt() / 24 shl 8)) { FloatArray(4) }
      b[0]++; b[1] += t.c[o]; b[2] += t.c[o + 1]; b[3] += t.c[o + 2]
    }
    val top = bins.values.maxByOrNull { it[0] } ?: return null
    val b0 = top[1] / top[0]; val b1 = top[2] / top[0]; val b2 = top[3] / top[0]
    val flat = BooleanArray(w * h) { i -> val d0 = t.c[i * 3] - b0; val d1 = t.c[i * 3 + 1] - b1; val d2 = t.c[i * 3 + 2] - b2; (d0 * d0 + d1 * d1 + d2 * d2) / 3 <= 46 * 46 }
    val inside = BooleanArray(w * h)
    val q = Stack(w * h)
    var same = 0
    for (y in a..z) for (x in l..r) if (flat[y * w + x]) { same++; inside[y * w + x] = true; q.push(y * w + x) }
    if (same < (r - l + 1) * (z - a + 1) * 0.45) return null
    spread(inside, q, w, h) { flat[it] }
    val color = rgb(b0, b1, b2)
    val bg = if (light(color) > 0.97) 0xFFFFFFFF.toInt() else color
    val none = Shape(DoubleArray(0), bg)
    var edge = 0
    for (x in 0 until w) { if (inside[x]) edge++; if (inside[(h - 1) * w + x]) edge++ }
    for (y in 0 until h) { if (inside[y * w]) edge++; if (inside[y * w + w - 1]) edge++ }
    // 框線沒有封閉，顏色流到外面去了
    if (edge > 2 * (w + h) * 0.3) return none
    // 外面走不到的洞（字的筆畫）都算裡面
    val outside = BooleanArray(w * h)
    fun out(i: Int) { if (!inside[i] && !outside[i]) { outside[i] = true; q.push(i) } }
    for (x in 0 until w) { out(x); out((h - 1) * w + x) }
    for (y in 0 until h) { out(y * w); out(y * w + w - 1) }
    spread(outside, q, w, h) { !inside[it] }
    // 半透明的氣泡會流到旁邊：不超過偵測到的範圍（橢圓角），但字一定要蓋到
    val e = bubble?.let { b -> val el = cx(b.x).toDouble(); val er = cx(b.right).toDouble(); val et = cy(b.y).toDouble(); val ed = cy(b.bottom).toDouble(); doubleArrayOf((el + er) / 2, (et + ed) / 2, (er - el) * 0.52, (ed - et) * 0.52) }
    val full = BooleanArray(w * h)
    for (y in 1 until h - 1) for (x in 1 until w - 1) {
      val i = y * w + x
      // 內縮一點，框線完整留著
      if (outside[i] || outside[i - 1] || outside[i + 1] || outside[i - w] || outside[i + w]) continue
      if (e != null && (x !in l..r || y !in a..z)) { val u = abs(x - e[0]) / maxOf(e[2], 1.0); val v = abs(y - e[1]) / maxOf(e[3], 1.0); if (u * u * u + v * v * v > 1) continue }
      full[i] = true
    }
    val c = contour(full, w, h)
    if (c.size < 6) return none
    return Shape(DoubleArray(c.size * 2) { i -> val (x, y) = c[i / 2]; if (i % 2 == 0) (t.x0 + (x + 0.5) / t.sx) / pw else (t.y0 + (y + 0.5) / t.sy) / ph }, bg)
  }
  private inline fun spread(m: BooleanArray, q: Stack, w: Int, h: Int, ok: (Int) -> Boolean) {
    while (q.size > 0) {
      val i = q.pop()
      val x = i % w
      val y = i / w
      if (x > 0 && !m[i - 1] && ok(i - 1)) { m[i - 1] = true; q.push(i - 1) }
      if (x + 1 < w && !m[i + 1] && ok(i + 1)) { m[i + 1] = true; q.push(i + 1) }
      if (y > 0 && !m[i - w] && ok(i - w)) { m[i - w] = true; q.push(i - w) }
      if (y + 1 < h && !m[i + w] && ok(i + w)) { m[i + w] = true; q.push(i + w) }
    }
  }
  private val dx = intArrayOf(1, 1, 0, -1, -1, -1, 0, 1)
  private val dy = intArrayOf(0, 1, 1, 1, 0, -1, -1, -1)
  /** 最大一塊的外圍（順著邊走一圈），再簡化掉在同一條線上的點 */
  fun contour(m: BooleanArray, w: Int, h: Int): List<Pair<Int, Int>> {
    val seen = BooleanArray(w * h)
    val q = Stack(w * h)
    var best = 0
    var start = -1
    for (i in 0 until w * h) if (m[i] && !seen[i]) {
      var n = 1
      seen[i] = true
      q.push(i)
      spread(seen, q, w, h) { k -> m[k].also { if (it) n++ } }
      if (n > best) { best = n; start = i }
    }
    if (start < 0 || best < 12) return emptyList()
    fun on(x: Int, y: Int) = x >= 0 && y >= 0 && x < w && y < h && m[y * w + x]
    var x = start % w
    var y = start / w
    val fx = x
    val fy = y
    var d = 6
    val l = ArrayList<Pair<Int, Int>>()
    for (n in 0 until w * h * 2) {
      l += x to y
      // 從來的方向往回轉兩格開始找，走的就是外緣
      var k = (d + 6) % 8
      var moved = false
      for (j in 0 until 8) { if (on(x + dx[k], y + dy[k])) { x += dx[k]; y += dy[k]; d = k; moved = true; break }; k = (k + 1) % 8 }
      if (!moved || x == fx && y == fy) break
    }
    return thin(l)
  }
  private fun thin(l: List<Pair<Int, Int>>): List<Pair<Int, Int>> {
    if (l.size < 8) return l
    // 分成兩半各自簡化，不然頭尾同一點算不出距離
    val far = l.indices.maxByOrNull { val a = l[it].first - l[0].first; val b = l[it].second - l[0].second; a * a + b * b }!!
    val keep = sortedSetOf(0, far)
    val jobs = ArrayList(listOf(0 to far, far to l.size))
    while (jobs.isNotEmpty()) {
      val (a, b) = jobs.removeAt(jobs.size - 1)
      val p = l[a]
      val q = l[b % l.size]
      val ex = (q.first - p.first).toDouble()
      val ey = (q.second - p.second).toDouble()
      val len = maxOf(sqrt(ex * ex + ey * ey), 1e-6)
      var top = 0.8
      var at = -1
      for (i in a + 1 until b) { val v = abs(ex * (l[i].second - p.second) - ey * (l[i].first - p.first)) / len; if (v > top) { top = v; at = i } }
      if (at > 0) { keep += at; jobs += a to at; jobs += at to b }
    }
    return keep.map { l[it] }
  }

  /** 中間不透明的小圖（ARGB，還沒乘透明度） */
  class Patch(val data: IntArray, val width: Int, val height: Int, val box: MangaBox, val dark: Boolean)
  /** 氣泡外的字：只蓋掉筆畫和它的描邊，用旁邊的顏色補 */
  fun erase(p: MangaPixels, text: MangaBox): Patch? {
    val pw = p.width.toDouble()
    val ph = p.height.toDouble()
    val m = minOf(text.w * pw, text.h * ph) * 0.18
    val t = Tile(p, text.grow(m / pw, m / ph), 256)
    if (!t.ok) return null
    val w = t.w
    val h = t.h
    val n = w * h
    val v = FloatArray(n) { 0.299f * t.c[it * 3] + 0.587f * t.c[it * 3 + 1] + 0.114f * t.c[it * 3 + 2] }
    val dark = BooleanArray(n) { v[it] < 70 }
    val pale = BooleanArray(n) { v[it] > 225 }
    val nd = dark.count { it }
    val np = pale.count { it }
    // 字是黑的，外面常有一圈白邊；暗的畫面反過來
    val black = nd >= n * 0.04 && !(nd > n / 2 && np >= n * 0.04)
    val core = if (black) dark else pale
    val halo = if (black) pale else dark
    val near = grow(core, w, h, 3)
    val wide = grow(core, w, h, 6)
    val ink = grow(BooleanArray(n) { near[it] || wide[it] && halo[it] }, w, h, 1)
    val q = maxOf(2, minOf(w, h) / 20)
    for (y in 0 until h) for (x in 0 until w) if (x < q || y < q || x >= w - q || y >= h - q) ink[y * w + x] = false
    if (ink.none { it }) return null
    val paint = fill(t.c, ink, w, h)
    val soft = blur(FloatArray(n) { if (ink[it]) 1f else 0f }, w, h)
    val d = IntArray(n) { i -> rgb(paint[i * 3], paint[i * 3 + 1], paint[i * 3 + 2]) and 0xFFFFFF or ((minOf(soft[i] * 1.6f, 1f) * 255).toInt() shl 24) }
    return Patch(d, w, h, MangaBox("", t.x0 / pw, t.y0 / ph, (t.x1 - t.x0) / pw, (t.y1 - t.y0) / ph), black)
  }
  private fun grow(m: BooleanArray, w: Int, h: Int, r: Int): BooleanArray {
    val a = m.copyOf()
    for (y in 0 until h) for (x in 0 until w) if (m[y * w + x]) for (k in maxOf(x - r, 0)..minOf(x + r, w - 1)) a[y * w + k] = true
    val b = a.copyOf()
    for (y in 0 until h) for (x in 0 until w) if (a[y * w + x]) for (k in maxOf(y - r, 0)..minOf(y + r, h - 1)) b[k * w + x] = true
    return b
  }
  private fun blur(m: FloatArray, w: Int, h: Int): FloatArray {
    val o = m.copyOf()
    for (y in 1 until h - 1) for (x in 1 until w - 1) { val i = y * w + x; o[i] = (m[i - w] + m[i + w] + m[i - 1] + m[i + 1] + m[i] * 2) / 6 }
    return o
  }
  /** 縮小再放大，把缺的地方從粗到細補起來 */
  private fun fill(c: FloatArray, hole: BooleanArray, w: Int, h: Int): FloatArray {
    if (w <= 2 || h <= 2 || hole.none { it }) return mean(c, hole)
    val w2 = (w + 1) / 2
    val h2 = (h + 1) / 2
    val s = FloatArray(w2 * h2 * 3)
    val n = FloatArray(w2 * h2)
    for (y in 0 until h) for (x in 0 until w) if (!hole[y * w + x]) { val o = y / 2 * w2 + x / 2; n[o]++; for (k in 0..2) s[o * 3 + k] += c[(y * w + x) * 3 + k] }
    for (i in n.indices) if (n[i] > 0) for (k in 0..2) s[i * 3 + k] /= n[i]
    val low = fill(s, BooleanArray(n.size) { n[it] == 0f }, w2, h2)
    val out = c.copyOf()
    for (y in 0 until h) for (x in 0 until w) if (hole[y * w + x]) {
      val fx = maxOf((x - 0.5f) / 2, 0f)
      val fy = maxOf((y - 0.5f) / 2, 0f)
      val x0 = minOf(fx.toInt(), w2 - 1)
      val y0 = minOf(fy.toInt(), h2 - 1)
      val x1 = minOf(x0 + 1, w2 - 1)
      val y1 = minOf(y0 + 1, h2 - 1)
      val ax = fx - x0
      val ay = fy - y0
      for (k in 0..2) {
        val a = low[(y0 * w2 + x0) * 3 + k] * (1 - ax) + low[(y0 * w2 + x1) * 3 + k] * ax
        val b = low[(y1 * w2 + x0) * 3 + k] * (1 - ax) + low[(y1 * w2 + x1) * 3 + k] * ax
        out[(y * w + x) * 3 + k] = a * (1 - ay) + b * ay
      }
    }
    return out
  }
  private fun mean(c: FloatArray, hole: BooleanArray): FloatArray {
    val s = FloatArray(3)
    var n = 0
    for (i in hole.indices) if (!hole[i]) { n++; for (k in 0..2) s[k] += c[i * 3 + k] }
    val o = c.copyOf()
    for (i in hole.indices) if (hole[i]) for (k in 0..2) o[i * 3 + k] = if (n > 0) s[k] / n else 200f
    return o
  }
  /** 對話框外緣的底色，與看得清楚的字色 */
  fun colors(p: MangaPixels, b: MangaBox): Pair<Int, Int> {
    fun at(v: Double, n: Int) = (v.coerceIn(0.0, 1.0) * (n - 1)).roundToInt()
    val x0 = at(b.x - 0.008, p.width); val x1 = at(b.right + 0.008, p.width); val y0 = at(b.y - 0.008, p.height); val y1 = at(b.bottom + 0.008, p.height)
    val l = ArrayList<Int>()
    for (k in 0..6) { val sx = x0 + (x1 - x0) * k / 6; val sy = y0 + (y1 - y0) * k / 6; for ((x, y) in listOf(sx to y0, sx to y1, x0 to sy, x1 to sy)) l += p.data[y * p.width + x] }
    val v = intArrayOf(16, 8, 0).map { s -> l.map { it shr s and 255 }.sorted()[(l.size * 0.7).toInt()] }
    val c = 0xFF000000.toInt() or (v[0] shl 16) or (v[1] shl 8) or v[2]
    val k = light(c)
    return (if (k > 0.88 && abs(v[0] - v[1]) < 18 && abs(v[1] - v[2]) < 18) 0xFFFCFCFC.toInt() else c) to ink(k)
  }
  fun ink(light: Double) = if (light >= 0.48) 0xFF111111.toInt() else 0xFFF7F7F7.toInt()
}

// MARK: 排字

object MangaLayout {
  private const val CLOSE = "，。、！？…：；」』）)》〉】”’,.!?:;~～—%％"
  private const val OPEN = "「『（(《〈【“‘"
  /** 切成不該拆開的小段：一個詞一段，標點跟著前面的字，左引號跟著後面的字 */
  fun pieces(t: String): List<String> {
    val s = t.trim().replace(Regex("\\s*\\n\\s*"), " ")
    if (s.isEmpty()) return emptyList()
    // 斷詞對簡體比較準；字數不變，位置就對得上
    val q = ChineseConvert.convert(s, "t2s").let { if (it.length == s.length) it else s }
    val cut = ((Words.cuts(q) ?: (0..s.length).toSet()) + setOf(0, s.length)).sorted()
    val raw = ArrayList<String>()
    for ((a, b) in cut.zipWithNext()) if (a < b) {
      val x = s.substring(a, b)
      // 斷詞沒切開的標點一個一個來
      if (x.any { it in CLOSE || it in OPEN || it == ' ' } && !x.has("[A-Za-z0-9]")) x.forEach { raw += it.toString() } else raw += x
    }
    val out = ArrayList<String>()
    var head = ""
    for (x in raw) {
      if (x.isBlank()) { if (out.isNotEmpty() && head.isEmpty()) out[out.size - 1] += " " }
      else if (x.all { it in CLOSE } && out.isNotEmpty() && head.isEmpty()) out[out.size - 1] += x
      else if (x.all { it in OPEN }) head += x
      else { out += head + x; head = "" }
    }
    if (head.isNotEmpty()) out += head
    return out
  }
  /** 太長的詞還是得拆；標點照樣不放行首 */
  fun letters(p: List<String>): List<String> = p.flatMap { w ->
    if (w.has("^[\\x21-\\x7e ]+$")) return@flatMap listOf(w)
    val o = ArrayList<String>()
    for (c in w) if ((c in CLOSE || c == ' ') && o.isNotEmpty() || o.isNotEmpty() && o.last().all { it in OPEN }) o[o.size - 1] += c.toString() else o += c.toString()
    o
  }
  /** 排進 [n] 行；[room] 是每一行有多寬。放不下回傳 null */
  fun fill(p: List<String>, n: Int, width: (String) -> Float, room: (Int) -> Float): List<String>? {
    val out = ArrayList<String>()
    var line = ""
    for (w in p) {
      if (line.isEmpty() || width((line + w).trim()) <= room(out.size)) line += w else { out += line.trim(); if (out.size >= n) return null; line = w }
      if (width(line.trim()) > room(out.size)) return null
    }
    out += line.trim()
    return out.takeIf { it.size <= n }
  }
  /** 輪廓（x、y 交錯）在 [a]～[b] 這一條裡，從 [center] 往兩邊各能走多遠（取小的）；[flip] 是改看直的 */
  fun half(l: FloatArray, a: Float, b: Float, center: Float, flip: Boolean = false): Float {
    var best = Float.POSITIVE_INFINITY
    val n = l.size / 2
    for (k in 0..4) {
      val v = a + (b - a) * (k + 0.02f) / 4.04f
      var left = Float.NEGATIVE_INFINITY
      var right = Float.POSITIVE_INFINITY
      var count = 0
      for (i in 0 until n) {
        val j = (i + 1) % n
        val py = l[i * 2 + if (flip) 0 else 1]; val qy = l[j * 2 + if (flip) 0 else 1]
        if ((py <= v) == (qy <= v)) continue
        val px = l[i * 2 + if (flip) 1 else 0]; val qx = l[j * 2 + if (flip) 1 else 0]
        val x = px + (qx - px) * (v - py) / (qy - py)
        if (x < center) { count++; left = maxOf(left, x) } else right = minOf(right, x)
      }
      // 中心不在輪廓裡面
      if (count % 2 == 0) return 0f
      best = minOf(best, center - left, right - center)
    }
    return if (best.isFinite()) maxOf(best, 0f) else 0f
  }
}
