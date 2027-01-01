package com.yueduo.reader.reader

import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.ValueAnimator
import android.annotation.SuppressLint
import android.content.Context
import android.graphics.*
import android.os.Build
import android.text.TextPaint
import android.text.TextUtils
import android.text.format.DateFormat
import android.view.View
import android.view.animation.PathInterpolator
import android.widget.FrameLayout
import android.widget.OverScroller
import com.yueduo.reader.core.*
import com.yueduo.reader.ui.Backdrop.backdrop
import com.yueduo.reader.play.SpeakStyle
import com.yueduo.reader.ui.CS
import com.yueduo.reader.ui.Palette
import com.yueduo.reader.ui.argb
import com.yueduo.reader.ui.mix
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.graphics.Color as CColor
import java.util.Date
import kotlin.math.abs

private fun alpha(c: Int, a: Float) = (c and 0xFFFFFF) or ((a * 255).toInt() shl 24)
private val ease = PathInterpolator(0.215f, 0.61f, 0.355f, 1f)

/** 排好的一頁畫到畫布上，原點在文字區左上角 */
fun LaidPage.draw(c: Canvas, text: String, p: Pens, fg: Int, bubble: BubbleStyle? = null, image: (String) -> Bitmap?) {
  p.body.color = fg
  p.title.color = fg
  for (l in lines) {
    val pen = if (l.bold) p.title else p.body
    val n = l.cuts.size
    for (k in 0 until n) {
      val a = l.cuts[k]
      val b = if (k + 1 < n) l.cuts[k + 1] else l.end - l.start
      if (b > a) c.drawText(text, l.start + a, l.start + b, l.xs[a], l.base, pen)
    }
  }
  for (i in pics) image(i.name)?.let { c.drawBitmap(it, null, RectF(i.box.l, i.box.t, i.box.r, i.box.b), smooth) }
  if (bubble != null) for (x in marks) BubbleArt.draw(c, x, p.style, fg, bubble)
}
private val smooth = Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG)

/** 可以選字的畫布；座標都是這個 View 自己的 */
interface TextCanvas {
  fun index(x: Float, y: Float): Int?
  fun rects(a: Int, b: Int): List<RectF>
  fun select(r: IntRange?)
  /** 點到的段評 */
  fun mark(x: Float, y: Float): Mark?
}

/** 四周留白 */
class Edge(val l: Float, val t: Float, val r: Float, val b: Float)

/** 一個畫面：上方章名、內容、下方時間與頁碼 */
@SuppressLint("ViewConstructor")
class PageView(c: Context, private val m: ReaderModel, private val edge: () -> Edge) : View(c), TextCanvas {
  var ref = PageRef(0, 0)
    private set
  private var key: Any? = null
  private var sel: IntRange? = null
  private val d = resources.displayMetrics.density
  private val small = TextPaint(TextPaint.ANTI_ALIAS_FLAG).apply { textSize = 11.5f * d }
  private val fill = Paint()

  /** 內容真的變了才重畫，翻頁時前後頁都是事先畫好的 */
  fun show(r: PageRef) {
    val l = m.layouts[r.chapter]
    ref = if (l != null && r.page >= l.pages.size) r.copy(page = l.pages.size - 1) else r
    val k = listOf(ref, l, m.theme, m.bubble, m.errors[r.chapter], System.currentTimeMillis() / 60000, m.chapters.size)
    if (k != key) { key = k; sel = null; invalidate() }
  }
  fun forget() { key = null }
  private val page get() = m.layouts[ref.chapter]?.let { it.pages[minOf(ref.page, it.pages.size - 1)] }

  override fun onDraw(c: Canvas) = paint(c)
  fun paint(c: Canvas) {
    val fg = m.theme.fg.argb
    c.drawColor(m.theme.bg.argb)
    c.backdrop(m.theme.look, width, height)
    val l = m.layouts[ref.chapter] ?: return
    val i = edge()
    val k = minOf(ref.page, l.pages.size - 1)
    val p = l.pages[k]
    c.save()
    c.translate(i.l, i.t)
    sel?.let { s -> fill.color = tint(m); for (r in p.rects(s.first, s.last + 1)) c.drawRect(r.l, r.t, r.r, r.b, fill) }
    c.speech(m, ref.chapter, l, p, fg)
    c.restore()

    small.color = alpha(fg, 0.45f)
    val w = width - i.l - i.r
    c.drawText(TextUtils.ellipsize(l.title, small, w, TextUtils.TruncateAt.END).toString(), i.l, i.t - 13 * d, small)
    val y = height - i.b + 18 * d
    c.drawText(DateFormat.getTimeFormat(context).format(Date()), i.l, y, small)
    val pct = (ref.chapter + (k + 1.0) / l.pages.size) / maxOf(m.chapters.size, 1) * 100
    val foot = "${k + 1}/${l.pages.size}    ${"%.1f".format(pct)}%"
    c.drawText(foot, width - i.r - small.measureText(foot), y, small)
    if (ref.chapter == m.current.chapter) m.drew()
  }
  override fun index(x: Float, y: Float) = edge().let { page?.index(x - it.l, y - it.t) }
  override fun mark(x: Float, y: Float) = edge().let { page?.mark(x - it.l, y - it.t, 6 * d) }
  override fun rects(a: Int, b: Int) = edge().let { i -> page?.rects(a, b)?.map { RectF(it.l + i.l, it.t + i.t, it.r + i.l, it.b + i.t) } ?: emptyList() }
  override fun select(r: IntRange?) { if (r != sel) { sel = r; invalidate() } }
}
/** 畫一頁，正在唸的句子換顏色或加底色 */
private fun Canvas.speech(m: ReaderModel, chapter: Int, l: ChapterLayout, p: LaidPage, fg: Int) {
  val s = m.spoken
  val kind = SpeakStyle.kind
  val hot = if (s == null || chapter != m.current.chapter || kind == "off") emptyList() else p.rects(s.first, s.last + 1)
  if (hot.isEmpty()) return p.draw(this, l.text, m.pens, fg, m.bubble, m::image)
  val color = SpeakStyle.color(CS(Palette.current, m.dark)).argb
  if (kind == "box") {
    val f = Paint().also { it.color = alpha(color, 0.28f) }
    for (r in hot) drawRect(r.l, r.t, r.r, r.b, f)
    return p.draw(this, l.text, m.pens, fg, m.bubble, m::image)
  }
  val path = Path()
  for (r in hot) path.addRect(r.l, r.t, r.r, r.b, Path.Direction.CW)
  save(); clipOutPath(path); p.draw(this, l.text, m.pens, fg, m.bubble, m::image); restore()
  save(); clipPath(path); p.draw(this, l.text, m.pens, color) { null }; restore()
}
fun tint(m: ReaderModel) = alpha(CS(Palette.current, m.dark).accent.argb, 0.28f)

/** 翻頁方式 */
@SuppressLint("ViewConstructor")
abstract class Pager(c: Context, protected val m: ReaderModel, protected val edge: () -> Edge) : FrameLayout(c) {
  abstract fun show(r: PageRef)
  abstract fun ready(chapter: Int)
  abstract fun turn(forward: Boolean)
  /** 只有高亮變了 */
  open fun redraw() { (canvas as View).invalidate() }
  /** 目前看得到、可以選字的畫布 */
  abstract val canvas: TextCanvas
  /** 跟著手指動的方向是不是上下 */
  open val vertical = false
  open fun dragStart(x: Float, y: Float) {}
  open fun drag(dx: Float, dy: Float) {}
  open fun dragEnd(vx: Float, vy: Float, cancel: Boolean) {}
  /** 手指放下：正在滑的先停住；回傳 true 表示這一下只是拿來停住 */
  open fun touch() = false
  open fun stop() {}

  protected var anim: ValueAnimator? = null
  protected fun run(from: Float, to: Float, ms: Long, step: (Float) -> Unit, end: () -> Unit) {
    anim = ValueAnimator.ofFloat(from, to).apply {
      duration = ms
      interpolator = ease
      addUpdateListener { step(it.animatedValue as Float) }
      addListener(object : AnimatorListenerAdapter() {
        private var cancelled = false
        override fun onAnimationCancel(a: Animator) { cancelled = true }
        override fun onAnimationEnd(a: Animator) { if (!cancelled) { anim = null; end() } }
      })
      start()
    }
  }
  override fun onDetachedFromWindow() { super.onDetachedFromWindow(); anim?.cancel(); anim = null }
}

/** 滑動、覆蓋、無動畫：三張紙輪流用，前後頁事先畫好 */
@SuppressLint("ViewConstructor")
class SlidePager(c: Context, m: ReaderModel, edge: () -> Edge) : Pager(c, m, edge) {
  private var behind = PageView(c, m, edge)
  private var cur = PageView(c, m, edge)
  private var ahead = PageView(c, m, edge)
  private var hasPrev = false
  private var hasNext = false
  private var dx = 0f
  private var target = 0
  private val cover = m.mode == ReaderModel.Mode.COVER
  private val still = m.mode == ReaderModel.Mode.NONE
  private val wide = 14 * resources.displayMetrics.density
  private val shade = Paint().apply { shader = LinearGradient(0f, 0f, wide, 0f, 0, 0x38000000, Shader.TileMode.CLAMP) }
  init { for (v in listOf(behind, cur, ahead)) addView(v, LayoutParams(-1, -1)) }
  override val canvas get() = cur

  override fun show(r: PageRef) { settle(); cur.forget(); cur.show(r); sides(); place(0f) }
  override fun ready(chapter: Int) {
    if (anim != null) return
    if (chapter == m.current.chapter && cur.ref != m.current) return show(m.current)
    if (cur.ref.chapter == chapter) cur.show(cur.ref)
    sides()
  }
  /** 前後頁換成正確的 */
  private fun sides() {
    fun set(v: PageView, r: PageRef?): Boolean { v.visibility = if (r == null) INVISIBLE else VISIBLE; r?.let { v.show(it) }; return r != null }
    hasPrev = set(behind, m.before(cur.ref))
    hasNext = set(ahead, m.after(cur.ref))
  }
  override fun onSizeChanged(w: Int, h: Int, ow: Int, oh: Int) { super.onSizeChanged(w, h, ow, oh); place(dx) }
  private fun place(x: Float) {
    dx = x
    val w = width.toFloat()
    if (cover) {
      behind.translationX = 0f
      cur.translationX = maxOf(x, 0f)
      ahead.translationX = w + minOf(x, 0f)
      behind.z = 0f; cur.z = 1f; ahead.z = 2f
      outlineProvider = null
      invalidate()
    } else { behind.translationX = x - w; cur.translationX = x; ahead.translationX = x + w }
  }
  override fun dispatchDraw(c: Canvas) {
    super.dispatchDraw(c)
    if (!cover || dx == 0f) return
    val x = if (dx > 0) dx else width + dx
    c.save()
    c.translate(x - wide, 0f)
    c.drawRect(0f, 0f, wide, height.toFloat(), shade)
    c.restore()
  }

  /** 動畫跑到一半又翻：先直接到位 */
  private fun settle() { val a = anim ?: return; a.cancel(); anim = null; finish() }
  private fun finish() {
    val t = target
    target = 0
    if (t > 0) { val x = behind; behind = cur; cur = ahead; ahead = x } else if (t < 0) { val x = ahead; ahead = cur; cur = behind; behind = x }
    place(0f)
    if (t != 0) { m.commit(cur.ref); sides() }
  }
  private fun go(t: Int, ms: Long) { target = t; run(dx, -t * width.toFloat(), ms, ::place) { finish() } }
  override fun turn(forward: Boolean) {
    settle()
    if (!(if (forward) hasNext else hasPrev)) return m.edge(forward)
    if (still) { target = if (forward) 1 else -1; finish() } else go(if (forward) 1 else -1, 280)
  }
  override fun dragStart(x: Float, y: Float) = settle()
  override fun drag(dx: Float, dy: Float) {
    if (still) return
    place(if (if (dx < 0) hasNext else hasPrev) dx.coerceIn(-width.toFloat(), width.toFloat()) else if (cover) 0f else dx * 0.25f)
  }
  override fun dragEnd(vx: Float, vy: Float, cancel: Boolean) {
    val x = dx
    val w = width.toFloat()
    val d = resources.displayMetrics.density
    if (still) { if (!cancel && abs(vx) > 200 * d) turn(vx < 0); return }
    val t = if (x < 0) 1 else -1
    if (!(if (t > 0) hasNext else hasPrev)) { if (abs(x) > 10 * d || cover) m.edge(if (x != 0f) t > 0 else vx < 0); return go(0, 200) }
    val ok = !cancel && ((abs(x) > w * 0.35f && !(abs(vx) > 300 * d && (vx < 0) != (x < 0))) || (abs(vx) > 300 * d && (vx < 0) == (x < 0)))
    go(if (ok) t else 0, if (ok) ((w - abs(x)) / maxOf(abs(vx), 900 * d) * 1000).toLong().coerceIn(160, 300) else 200)
  }
}

/** 仿真翻頁：把這一頁畫成圖，貼在捲起來的紙上 */
@SuppressLint("ViewConstructor")
class CurlPager(c: Context, m: ReaderModel, edge: () -> Edge) : Pager(c, m, edge) {
  private val under = PageView(c, m, edge)
  private val cur = PageView(c, m, edge)
  private val paper = Paper(c)
  /** 正在翻：1 往後、-1 往前 */
  private var dir = 0
  private var from = 0f
  private var tilt = 0f
  private var target: PageRef? = null
  init { addView(under, LayoutParams(-1, -1)); addView(cur, LayoutParams(-1, -1)); addView(paper, LayoutParams(-1, -1)); paper.visibility = INVISIBLE }
  override val canvas get() = cur

  override fun show(r: PageRef) { settle(); cur.forget(); cur.show(r); warm() }
  override fun ready(chapter: Int) {
    if (dir != 0) return
    if (chapter == m.current.chapter && cur.ref != m.current) return show(m.current)
    cur.show(cur.ref)
    warm()
  }
  /** 停下來時先把下一頁畫好，把這一頁轉成圖，翻的時候就不用等 */
  private val prepare = Runnable { if (dir == 0 && isAttachedToWindow) { m.after(cur.ref)?.let { under.show(it) }; snap(cur) } }
  private fun warm() { removeCallbacks(prepare); postDelayed(prepare, 60) }

  private fun begin(d: Int, y: Float): Boolean {
    val r = (if (d > 0) m.after(cur.ref) else m.before(cur.ref)) ?: return false
    dir = d
    target = r
    tilt = ((y / maxOf(height, 1)) * 2 - 1).coerceIn(-1f, 1f)
    if (d > 0) { under.show(r); snap(cur); cur.visibility = INVISIBLE; paper.at(width.toFloat(), tilt) } else {
      val t = PageView(context, m, edge)
      t.layout(0, 0, width, height)
      t.show(r)
      snap(t)
      paper.at(paper.far, tilt)
    }
    paper.visibility = VISIBLE
    return true
  }
  private fun settle() { val a = anim ?: return; a.cancel(); anim = null; done(going) }
  private fun snap(v: PageView) { paper.bg = m.theme.bg.argb; paper.fg = m.theme.fg.argb; paper.snap(listOf(v.ref, m.layouts[v.ref.chapter], m.theme), v::paint) }
  private var going = false
  private fun done(ok: Boolean) {
    val r = target
    if (dir == 0 || r == null) return
    dir = 0
    target = null
    if (ok) cur.show(r)
    cur.visibility = VISIBLE
    paper.visibility = INVISIBLE
    if (ok) m.commit(r)
    warm()
  }
  private fun go(ok: Boolean, ms: Long) {
    going = ok
    val end = if ((dir > 0) == ok) paper.far else width.toFloat()
    run(paper.x0, end, ms, { paper.at(it, tilt) }) { done(ok) }
  }
  override fun turn(forward: Boolean) {
    settle()
    if (!begin(if (forward) 1 else -1, height * 0.86f)) return m.edge(forward)
    go(true, 420)
  }
  private var edgeHit = 0
  override fun dragStart(x: Float, y: Float) { settle(); from = y; edgeHit = 0 }
  override fun drag(dx: Float, dy: Float) {
    if (dir == 0) {
      val d = if (dx < 0) 1 else -1
      if (!begin(d, from)) { edgeHit = d; return }
      edgeHit = 0
    }
    val w = width.toFloat()
    paper.at((if (dir > 0) w + dx * 1.7f else -w * 0.95f + dx * 1.7f).coerceIn(paper.far, w), tilt)
  }
  override fun dragEnd(vx: Float, vy: Float, cancel: Boolean) {
    if (dir == 0) { if (edgeHit != 0) m.edge(edgeHit > 0); return }
    val v = 300 * resources.displayMetrics.density
    val far = if (dir > 0) paper.x0 < width * 0.35f else paper.x0 > -width * 0.35f
    val ok = !cancel && if (abs(vx) > v) (vx < 0) == (dir > 0) else far
    go(ok, if (ok) 320 else 240)
  }
}

/** 捲起來的一張紙；內容由 [snap] 先畫成圖。小說和漫畫共用 */
class Paper(c: Context) : View(c) {
  /** 紙的顏色與字的顏色，背面用 */
  var bg = Color.WHITE
  var fg = Color.BLACK
  private var bmp: Bitmap? = null
  private var snapped: Any? = null
  private var curl = Curl(1f, 1f)
  var x0 = 0f
    private set
  val far get() = curl.end
  private val face = Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG)
  private val ghost = Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG).apply { alpha = 40 }
  private val plain = Paint(Paint.ANTI_ALIAS_FLAG)
  private val shade = Paint()
  private val tinted = IntArray(2400)
  // 這種畫法 Android 10 才有硬體加速
  init { if (Build.VERSION.SDK_INT < 29) setLayerType(LAYER_TYPE_SOFTWARE, null) }

  /** [key] 一樣就不重畫 */
  fun snap(key: Any, paint: (Canvas) -> Unit) {
    if (width <= 0 || height <= 0) return
    if (key == snapped) return
    snapped = key
    var b = bmp
    if (b == null || b.width != width || b.height != height) {
      b = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
      bmp = b
      val s = BitmapShader(b, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP)
      face.shader = s
      ghost.shader = s
      curl = Curl(width.toFloat(), height.toFloat())
    }
    paint(Canvas(b))
  }
  fun at(x: Float, tilt: Float) { x0 = x; curl.set(x, tilt); invalidate() }

  private fun mesh(c: Canvas, k: Curl.Mesh, colors: IntArray?, p: Paint) {
    if (k.n >= 3) c.drawVertices(Canvas.VertexMode.TRIANGLES, k.n * 2, k.xy, 0, if (p.shader != null) k.uv else null, 0, colors, 0, null, 0, 0, p)
  }
  override fun onDraw(c: Canvas) {
    val k = curl
    if (bmp == null) return
    val h = height.toFloat()
    val w = width.toFloat()
    // 捲起來的紙在下一頁投下的影子，沿著軸線方向漸淡
    val near = (k.a - k.r * 0.2f)
    val out = k.a + k.r + w * 0.09f
    shade.shader = LinearGradient(k.nx * near, k.ny * near, k.nx * out, k.ny * out, 0x52000000, 0, Shader.TileMode.CLAMP)
    c.save()
    c.clipRect(0f, 0f, w, h)
    // 軸線以外才有影子；整片畫下去，前面的紙會蓋住其餘部分
    c.drawRect(0f, 0f, w, h, shade)
    mesh(c, k.front, k.front.color, face)
    // 背面：先是有明暗的素紙，再淡淡透出這一頁的字
    // 夜間的紙太黑，明暗看不出來：背面調亮一點
    val bg = CColor(bg).let { if (it.luminance() < 0.2f) mix(it, CColor(fg), 0.22f) else it }.argb
    for (i in 0 until k.back.n) {
      val g = k.back.color[i] and 255
      tinted[i] = -0x1000000 or ((bg shr 16 and 255) * g / 255 shl 16) or ((bg shr 8 and 255) * g / 255 shl 8) or ((bg and 255) * g / 255)
    }
    // 翻過去那一片的邊緣在這一頁投下的影子
    lip(c, k, h, w)
    mesh(c, k.back, tinted, plain)
    mesh(c, k.back, null, ghost)
    c.restore()
  }
  private val lipXy = FloatArray(12)
  private val lipC = IntArray(12)
  private fun lip(c: Canvas, k: Curl, h: Float, w: Float) {
    fun put(i: Int, y: Float, off: Float, col: Int) {
      val d = w * k.nx + y * k.ny - k.a
      val t = k.map(d) - d - off
      lipXy[i * 2] = w + k.nx * t
      lipXy[i * 2 + 1] = y + k.ny * t
      lipC[i] = col
    }
    if (w * k.nx + h / 2 * k.ny - k.a < k.r * 1.6f) return
    val s = w * 0.035f
    put(0, 0f, 0f, 0x34000000); put(1, h, 0f, 0x34000000); put(2, 0f, s, 0)
    put(3, h, 0f, 0x34000000); put(4, 0f, s, 0); put(5, h, s, 0)
    c.drawVertices(Canvas.VertexMode.TRIANGLES, 12, lipXy, 0, null, 0, lipC, 0, null, 0, 0, plain)
  }
}

/** 上下捲動：前後章接在一起，只畫看得到的 */
@SuppressLint("ViewConstructor")
class ScrollPager(c: Context, m: ReaderModel, edge: () -> Edge) : Pager(c, m, edge), TextCanvas {
  private var chapter = 0
  /** 畫面上緣在這一章裡的位置 */
  private var y = 0f
  private var shown: ChapterLayout? = null
  private val scroller = OverScroller(c)
  private var last = 0
  private var sel: IntRange? = null
  private val fill = Paint()
  private val gap = 56 * resources.displayMetrics.density
  private var lastSave = 0L
  init { setWillNotDraw(false) }
  override val vertical = true
  override val canvas get() = this

  private fun tall(l: ChapterLayout) = l.pages.fold(0f) { a, p -> a + p.used } + gap
  private fun layout(i: Int) = m.layouts[i]
  private val top get() = edge().t

  override fun show(r: PageRef) {
    scroller.forceFinished(true)
    chapter = r.chapter
    val l = layout(chapter)
    shown = l
    y = 0f
    sel = null
    if (l != null) {
      val at = m.at ?: 0
      if (at > 0) { val k = l.page(at); y = l.pages.take(k).fold(0f) { a, p -> a + p.used } + l.pages[k].top(at) }
      fix()
    }
    invalidate()
  }
  override fun ready(chapter: Int) { if (chapter == m.current.chapter && layout(chapter) !== shown) show(m.current) else invalidate() }

  /** 超出這一章就換成前後章；回傳有沒有撞到頭尾 */
  private fun fix(): Boolean {
    var l = layout(chapter) ?: return true
    while (y < 0) {
      val p = layout(chapter - 1)
      if (p == null) { y = 0f; return true }
      chapter--
      l = p
      y += tall(p)
    }
    while (y >= tall(l)) {
      val n = layout(chapter + 1) ?: break
      y -= tall(l)
      l = n
      chapter++
    }
    // 後面沒有了：停在最後一行剛好在畫面底部
    if (layout(chapter + 1) == null) {
      val max = maxOf(tall(l) - gap - (height - top - edge().b), 0f)
      if (y > max) { y = max; return true }
    }
    return false
  }
  private fun move(d: Float): Boolean {
    y += d
    val hit = fix()
    if (chapter != m.current.chapter) save() else if (System.currentTimeMillis() - lastSave > 1000) save()
    postInvalidateOnAnimation()
    return !hit
  }
  /** 記下畫面最上面是哪個字 */
  private fun save() {
    lastSave = System.currentTimeMillis()
    val l = layout(chapter) ?: return
    shown = l
    var at = y + 4
    for ((k, p) in l.pages.withIndex()) {
      if (at < p.used || k == l.pages.size - 1) return m.commit(PageRef(chapter, k), if (y < 1) 0 else p.index(0f, at) ?: p.start)
      at -= p.used
    }
  }

  private inline fun each(f: (Int, ChapterLayout, LaidPage, Float) -> Unit) {
    var i = chapter
    var at = top - y
    // 上方留白那一段也要接著前一章
    while (at > 0) { val p = layout(i - 1) ?: break; i--; at -= tall(p) }
    while (at < height) {
      val l = layout(i) ?: break
      for (p in l.pages) { if (at + p.used > 0 && at < height) f(i, l, p, at); at += p.used }
      at += gap
      i++
    }
  }
  private val nodes = HashMap<LaidPage, RenderNode>()
  private var nodeKey: Any? = null
  override fun onDraw(c: Canvas) {
    c.drawColor(m.theme.bg.argb)
    // 圖片背景固定不動，只有字在捲
    c.backdrop(m.theme.look, width, height)
    val fg = m.theme.fg.argb
    val x = edge().l
    val nk = m.theme to m.bubble
    if (nodeKey != nk) { nodeKey = nk; nodes.clear() }
    val seen = HashSet<LaidPage>()
    each { i, l, p, at ->
      c.save()
      c.translate(x, at)
      sel?.let { s -> if (i == m.current.chapter) { fill.color = tint(m); for (r in p.rects(s.first, s.last + 1)) c.drawRect(r.l, r.t, r.r, r.b, fill) } }
      val s = m.spoken
      if (s != null && i == m.current.chapter && s.first < p.lines.lastOrNull()?.end ?: 0 && s.last >= (p.lines.firstOrNull()?.start ?: 0)) c.speech(m, i, l, p, fg)
      else if (Build.VERSION.SDK_INT >= 29 && c.isHardwareAccelerated) {
        // 每一塊的繪圖指令只錄一次，捲動時只是移動位置
        seen += p
        val n = nodes.getOrPut(p) {
          RenderNode("p").apply {
            setPosition(0, 0, width, (p.used + gap).toInt() + 1)
            clipToBounds = false
            val rc = beginRecording()
            p.draw(rc, l.text, m.pens, fg, m.bubble, m::image)
            endRecording()
          }
        }
        c.drawRenderNode(n)
      } else p.draw(c, l.text, m.pens, fg, m.bubble, m::image)
      c.restore()
    }
    if (nodes.size > 12) nodes.keys.retainAll(seen)
    if (layout(m.current.chapter) != null) m.drew()
  }

  override fun touch(): Boolean { val was = !scroller.isFinished; scroller.forceFinished(true); anim?.cancel(); anim = null; return was }
  private var dragged = 0f
  override fun dragStart(x: Float, y: Float) { dragged = 0f }
  override fun drag(dx: Float, dy: Float) { move(dragged - dy); dragged = dy }
  override fun dragEnd(vx: Float, vy: Float, cancel: Boolean) {
    if (cancel) return save()
    last = 0
    scroller.fling(0, 0, 0, -vy.toInt(), 0, 0, Int.MIN_VALUE / 2, Int.MAX_VALUE / 2)
    postInvalidateOnAnimation()
  }
  override fun computeScroll() {
    if (scroller.isFinished) return
    if (scroller.computeScrollOffset()) {
      val d = scroller.currY - last
      last = scroller.currY
      if (!move(d.toFloat())) scroller.forceFinished(true)
      if (scroller.isFinished) save() else postInvalidateOnAnimation()
    } else save()
  }
  override fun stop() { touch(); save() }
  override fun turn(forward: Boolean) {
    if (layout(chapter) == null) return
    touch()
    val h = height - 100 * resources.displayMetrics.density
    var done = 0f
    var hit = false
    run(0f, if (forward) h else -h, 260, { v -> if (!hit && !move(v - done)) { hit = true; if (abs(v) < 2 || v == 0f) m.edge(forward) }; done = v }) { save() }
  }
  /** 正在唸的字捲到畫面上方三分之一 */
  fun follow(pos: Int) {
    val r = rects(pos, pos + 1).firstOrNull()
    if (r != null && r.top > top && r.bottom < height * 0.72f) return
    if (!scroller.isFinished || anim != null) return
    val by = if (r != null) r.top - height * 0.3f else { val l = layout(m.current.chapter) ?: return; val k = l.page(pos); val at = l.pages.take(k).fold(0f) { a, p -> a + p.used } + l.pages[k].top(pos); if (chapter != m.current.chapter) { chapter = m.current.chapter; y = at; fix(); invalidate(); return }; at - y - height * 0.2f }
    var done = 0f
    run(0f, by, 320, { v -> move(v - done); done = v }) { save() }
  }
  fun auto(px: Float): Boolean = if (!scroller.isFinished || anim != null) true else move(px) || layout(chapter + 1) == null && chapter + 1 < m.chapters.size

  override fun index(x: Float, y: Float): Int? {
    var best: Int? = null
    each { i, _, p, at -> if (i == m.current.chapter && (best == null || y >= at)) p.index(x - edge().l, y - at)?.let { best = it } }
    return best
  }
  override fun mark(x: Float, y: Float): Mark? {
    var hit: Mark? = null
    each { _, _, p, at -> if (hit == null) hit = p.mark(x - edge().l, y - at, 6 * resources.displayMetrics.density) }
    return hit
  }
  override fun rects(a: Int, b: Int): List<RectF> {
    val out = ArrayList<RectF>()
    val x = edge().l
    each { i, _, p, at -> if (i == m.current.chapter) p.rects(a, b).forEach { out += RectF(it.l + x, it.t + at, it.r + x, it.b + at) } }
    return out
  }
  override fun select(r: IntRange?) { if (r != sel) { if (r != null) save(); sel = r; invalidate() } }
}
