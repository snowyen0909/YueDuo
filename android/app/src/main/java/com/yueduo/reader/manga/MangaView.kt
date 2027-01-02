package com.yueduo.reader.manga

import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.ValueAnimator
import android.annotation.SuppressLint
import android.content.Context
import android.graphics.*
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import android.text.TextUtils
import android.view.*
import android.view.animation.DecelerateInterpolator
import android.widget.FrameLayout
import android.widget.OverScroller
import com.yueduo.reader.core.ImageRef
import com.yueduo.reader.core.MangaTranslator
import com.yueduo.reader.core.Pictures
import com.yueduo.reader.core.Prefs
import com.yueduo.reader.core.say
import com.yueduo.reader.core.tr
import com.yueduo.reader.play.AudioHub
import com.yueduo.reader.play.ReadAloud
import com.yueduo.reader.reader.PageRef
import com.yueduo.reader.reader.Paper
import com.yueduo.reader.reader.TapZones
import com.yueduo.reader.ui.CS
import com.yueduo.reader.ui.Palette
import com.yueduo.reader.ui.Toast
import com.yueduo.reader.ui.argb
import com.yueduo.reader.ui.on
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.hypot

/** 兩種看法共用的手勢入口 */
private interface Body {
  val view: View
  fun show(r: PageRef)
  fun ready(chapter: Int)
  fun turn(forward: Boolean)
  /** 手指放下；回傳 true 表示這一下只是拿來停住 */
  fun touch(): Boolean
  fun dragStart(dx: Float, dy: Float)
  fun drag(dx: Float, dy: Float)
  fun dragEnd(vx: Float, vy: Float, cancel: Boolean)
  /** 點到重試、下一話這些按鈕 */
  fun tap(x: Float, y: Float): Boolean
  fun zoom(x: Float, y: Float)
  fun pinch(k: Float, x: Float, y: Float)
  fun pinchEnd()
  fun auto(on: Boolean) {}
  /** 手指下是哪張圖的哪裡（0～1） */
  fun find(x: Float, y: Float): Triple<ImageRef, Double, Double>?
  fun stop() {}
}

/** 畫圖、載入中、錯誤與話末；圖片的載入也在這裡 */
private class Ink(private val v: View, private val m: MangaModel, private val dark: () -> Boolean, private val onLoad: (ImageRef) -> Unit) {
  class Slot { var pic: Picture? = null; var error: String? = null; var job: Job? = null; var since = System.nanoTime(); var shown = 0f }
  val d = v.resources.displayMetrics.density
  private val slots = HashMap<String, Slot>()
  private val smooth = Paint(Paint.FILTER_BITMAP_FLAG)
  private val text = TextPaint(Paint.ANTI_ALIAS_FLAG).apply { textSize = 14 * d }
  private val ring = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE; strokeWidth = 3 * d; strokeCap = Paint.Cap.ROUND }
  private val fill = Paint(Paint.ANTI_ALIAS_FLAG)
  private val colors get() = CS(Palette.current, dark())
  val bg get() = if (dark()) Color.BLACK else colors.bg.argb
  val fg get() = if (dark()) Color.WHITE else colors.ink.argb
  private val dim get() = (fg and 0xFFFFFF) or (0x80 shl 24)
  /** 這一輪畫出來的按鈕 */
  private val hits = ArrayList<Pair<RectF, () -> Unit>>()

  private val bubbles = BubbleCache(d)
  /** 這一輪畫出來的圖和位置，長按時找得到是哪一句 */
  private val spots = ArrayList<Pair<ImageRef, RectF>>()
  fun find(x: Float, y: Float) = spots.firstOrNull { it.second.contains(x, y) }?.let { (r, b) -> Triple(r, ((x - b.left) / b.width()).toDouble(), ((y - b.top) / b.height()).toDouble()) }
  /** 譯文有沒有變；仿真翻頁先轉成圖，要知道什麼時候重轉 */
  fun stamp(r: ImageRef?): Any? = if (r == null || !MangaTr.on) null else listOf(MangaTr.shown, MangaTranslator.peek(m.book.bookUrl, r.url)?.let(System::identityHashCode), MangaTranslator.error(m.book.bookUrl, r.url))
  /** 譯文蓋在圖上；還沒翻的順便開始翻 */
  fun translate(c: Canvas, r: ImageRef, x: Float, y: Float, w: Float, h: Float) {
    if (!MangaTr.on) return
    spots += r to RectF(x, y, x + w, y + h)
    val b = m.book.bookUrl
    val l = MangaTranslator.peek(b, r.url)
    if (l != null) { if (MangaTr.shown) bubbles.draw(c, r.url, l, x, y, w, h); return }
    val bad = MangaTranslator.error(b, r.url)
    if (bad == null && !MangaTranslator.busy(b, r.url)) MangaTr.go(r, m.book)
    // 右上角的狀態；長圖要跟著看得到的地方
    val t = tr(if (bad == null) "翻譯中…" else "翻譯失敗，點此重試")
    text.color = Color.WHITE
    val old = text.textSize
    text.textSize = 11.5f * d
    val tw = text.measureText(t) + 20 * d
    val top = maxOf(y, c.clipBounds.top.toFloat()) + 8 * d
    val p = RectF(x + w - tw - 8 * d, top, x + w - 8 * d, top + 26 * d)
    fill.color = if (bad == null) 0xA6000000.toInt() else 0xD9B71C1C.toInt()
    c.drawRoundRect(p, 13 * d, 13 * d, fill)
    c.drawText(t, p.left + 10 * d, p.centerY() + 4 * d, text)
    text.textSize = old
    if (bad != null) hits += p to { Toast.show(bad); MangaTr.go(r, m.book, true) }
  }

  fun begin() { hits.clear(); spots.clear() }
  fun hit(x: Float, y: Float): Boolean { val h = hits.firstOrNull { it.first.contains(x, y) } ?: return false; h.second(); return true }

  fun slot(r: ImageRef): Slot {
    val k = PictureCache.key(r, m.book)
    val s = slots.getOrPut(k) { Slot() }
    if (s.pic == null) s.pic = PictureCache.cached(r, m.book)
    if (s.pic == null && s.error == null && s.job == null && !m.closed) s.job = m.scope.launch {
      s.since = System.nanoTime()
      s.shown = 0f
      try { s.pic = PictureCache.load(r, m.book) } catch (e: CancellationException) { throw e } catch (e: Throwable) { s.error = if (e is OutOfMemoryError) "圖片太大，記憶體不夠" else e.say } finally { s.job = null }
      if (s.pic != null) onLoad(r)
      v.invalidate()
    }
    return s
  }
  /** 只留還看得到的，其餘交給快取決定要不要丟 */
  fun keep(l: Collection<ImageRef>) { if (slots.size > l.size + 8) { val k = l.map { PictureCache.key(it, m.book) }.toSet(); slots.entries.removeAll { it.key !in k && it.value.job == null } } }
  fun clear() = slots.clear()

  private val src = RectF()
  fun picture(c: Canvas, p: Picture, x: Float, y: Float, w: Float) {
    val k = w / p.width
    var t = y
    for (b in p.slices) {
      val h = b.height * k
      // 接縫多畫半點，不會露出底色
      src.set(x, t, x + w, t + h + 0.5f)
      if (src.bottom > c.clipBounds.top && src.top < c.clipBounds.bottom) c.drawBitmap(b, null, src, smooth)
      t += h
    }
    m.shown()
  }
  /** 灰色的圈，下載多少填多少；網站沒給大小才轉 */
  fun spinner(c: Canvas, x: Float, y: Float, s: Slot? = null, url: String = "") {
    val r = 13 * d
    ring.color = 0x47808080
    c.drawCircle(x, y, r, ring)
    ring.color = colors.accent.argb
    val got = Pictures.progress[url] ?: 0.0
    if (s != null && got > 0) {
      // 慢慢補上，不要一格一格跳
      s.shown += (got.toFloat() - s.shown) * 0.25f
      c.drawArc(x - r, y - r, x + r, y + r, -90f, 360 * s.shown, false, ring)
    } else if (s == null || System.nanoTime() - s.since > 1_200_000_000L) c.drawArc(x - r, y - r, x + r, y + r, (System.nanoTime() / 2_800_000L % 360).toFloat(), 80f, false, ring)
    v.postInvalidateOnAnimation()
  }
  private fun block(s: String, w: Float): StaticLayout = text.let { StaticLayout.Builder.obtain(s, 0, s.length, it, maxOf(w.toInt(), 1)).setAlignment(Layout.Alignment.ALIGN_CENTER).setLineSpacing(4 * d, 1f).build() }
  fun message(c: Canvas, x: Float, y: Float, w: Float, s: String, f: (() -> Unit)? = null) {
    text.color = dim
    val l = block(tr(s), w - 48 * d)
    c.save()
    c.translate(x - l.width / 2f, y - l.height / 2f)
    l.draw(c)
    c.restore()
    if (f != null) hits += RectF(x - w / 2, y - l.height / 2f - 40 * d, x + w / 2, y + l.height / 2f + 40 * d) to f
  }
  fun title(c: Canvas, s: String, x: Float, y: Float, w: Float) { text.color = dim; val t = TextUtils.ellipsize(s, text, w, TextUtils.TruncateAt.END).toString(); c.drawText(t, x - text.measureText(t) / 2, y, text) }
  /** 一話的結尾 */
  fun end(c: Canvas, chapter: Int, x: Float, y: Float, w: Float) {
    val n = chapter + 1
    if (n >= m.chapters.size) return message(c, x, y, w, "已經是最後一話")
    if (MangaModel.autoNext) { val e = m.errors[n]; return if (e != null) message(c, x, y, w, "${tr(e)}\n\n${tr("點這裡重試")}") { m.retry(n) } else message(c, x, y, w, "載入下一話…") }
    message(c, x, y - 34 * d, w, "本話完")
    val t = TextUtils.ellipsize(tr("下一話：") + m.chapters[n].title, text, w - 110 * d, TextUtils.TruncateAt.END).toString()
    val a = colors.accent
    val half = text.measureText(t) / 2 + 24 * d
    val r = RectF(x - half, y - 8 * d, x + half, y + 36 * d)
    fill.color = a.argb
    c.drawRoundRect(r, 22 * d, 22 * d, fill)
    text.color = a.on.argb
    c.drawText(t, x - text.measureText(t) / 2, r.centerY() + 5 * d, text)
    hits += r to { m.jump(n) }
  }
}

/** 點、拖、甩、雙指與雙擊都在這裡判斷 */
@SuppressLint("ViewConstructor")
class MangaView(c: Context, private val m: MangaModel, private val dark: () -> Boolean) : FrameLayout(c), MangaModel.Screen {
  private var body: Body = make()
  private val slop = ViewConfiguration.get(c).scaledTouchSlop
  private val maxFling = ViewConfiguration.get(c).scaledMaximumFlingVelocity.toFloat()
  init { addView(body.view, LayoutParams(-1, -1)); m.screen = this; body.show(m.current) }
  private fun make(): Body = if (m.mode == MangaModel.Mode.scroll) Strip(context, m, dark) else Flip(context, m, dark)
  override fun rebuild() { body.stop(); removeAllViews(); body = make(); addView(body.view, LayoutParams(-1, -1)); body.show(m.current) }
  override fun ready(chapter: Int) = body.ready(chapter)
  override fun show(r: PageRef) = body.show(r)
  override fun auto(on: Boolean) = body.auto(on)
  override fun repaint() = recolor()
  /** 日夜切換 */
  fun recolor() { body.view.invalidate(); (body.view as? ViewGroup)?.let { for (i in 0 until it.childCount) it.getChildAt(i).invalidate() } }
  override fun onSizeChanged(w: Int, h: Int, ow: Int, oh: Int) {
    super.onSizeChanged(w, h, ow, oh)
    // 平板、摺疊機橫放才並排兩頁
    val d = resources.displayMetrics.density
    val x = w / d >= 700 && w > h * 1.05f
    post { val old = m.step; m.wide = x; if (m.step != old) rebuild() else body.show(m.current) }
  }

  private enum class Touch { NONE, WAIT, DRAG, PINCH }
  private var touch = Touch.NONE
  private var x0 = 0f
  private var y0 = 0f
  private var stopped = false
  private var speed: VelocityTracker? = null
  private var tapped: Runnable? = null
  private var tapX = 0f
  private var tapY = 0f
  private val scale = ScaleGestureDetector(c, object : ScaleGestureDetector.SimpleOnScaleGestureListener() {
    override fun onScale(g: ScaleGestureDetector): Boolean { if (touch == Touch.PINCH) body.pinch(g.scaleFactor, g.focusX, g.focusY); return true }
  }).apply { isQuickScaleEnabled = false }

  @SuppressLint("ClickableViewAccessibility")
  override fun onTouchEvent(e: MotionEvent): Boolean {
    scale.onTouchEvent(e)
    if (e.actionMasked != MotionEvent.ACTION_DOWN && (e.actionMasked != MotionEvent.ACTION_MOVE || hypot(e.x - x0, e.y - y0) > slop)) removeCallbacks(held)
    when (e.actionMasked) {
      MotionEvent.ACTION_DOWN -> {
        x0 = e.x; y0 = e.y
        speed?.recycle()
        speed = VelocityTracker.obtain().also { it.addMovement(e) }
        stopped = body.touch()
        touch = Touch.WAIT
        if (MangaTr.on && MangaTr.shown && !stopped) postDelayed(held, 450)
      }
      MotionEvent.ACTION_POINTER_DOWN -> if (touch == Touch.WAIT || touch == Touch.DRAG) { if (touch == Touch.DRAG) body.dragEnd(0f, 0f, true); touch = Touch.PINCH; if (m.menu) m.menu = false }
      MotionEvent.ACTION_POINTER_UP -> if (touch == Touch.PINCH && e.pointerCount == 2) {
        body.pinchEnd()
        // 放開一指後，剩下那指接著拖
        val k = 1 - e.actionIndex
        x0 = e.getX(k); y0 = e.getY(k)
        speed?.clear()
        body.dragStart(0f, 0f)
        touch = Touch.DRAG
      }
      MotionEvent.ACTION_MOVE -> {
        speed?.addMovement(e)
        if (touch == Touch.WAIT && hypot(e.x - x0, e.y - y0) > slop) {
          body.dragStart(e.x - x0, e.y - y0)
          x0 = e.x; y0 = e.y
          touch = Touch.DRAG
          if (m.menu) m.menu = false
        } else if (touch == Touch.DRAG) { body.drag(e.x - x0, e.y - y0); x0 = e.x; y0 = e.y }
      }
      MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
        val cancel = e.actionMasked == MotionEvent.ACTION_CANCEL
        speed?.addMovement(e)
        speed?.computeCurrentVelocity(1000, maxFling)
        when (touch) {
          Touch.WAIT -> if (!cancel && !stopped) click(e.x, e.y)
          Touch.DRAG -> body.dragEnd(speed?.xVelocity ?: 0f, speed?.yVelocity ?: 0f, cancel)
          Touch.PINCH -> body.pinchEnd()
          else -> {}
        }
        speed?.recycle()
        speed = null
        touch = Touch.NONE
      }
    }
    return true
  }
  /** 長按譯文：看原文、重翻、改、藏 */
  private val held = Runnable {
    if (touch != Touch.WAIT) return@Runnable
    val (r, x, y) = body.find(x0, y0) ?: return@Runnable
    val n = MangaTranslator.peek(m.book.bookUrl, r.url)?.let { l -> l.indices.filter { l[it].zone.union(l[it].box).holds(x, y, 0.05) }.minByOrNull { l[it].zone.area } } ?: return@Runnable
    touch = Touch.NONE
    performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
    bubbleSheet(m.book.bookUrl, r.url, n)
  }
  /** 捲動模式不分區，點一下就是選單；右到左時上一頁、下一頁對調 */
  private fun action(x: Float, y: Float): String {
    if (m.mode == MangaModel.Mode.scroll) return "menu"
    val a = TapZones.load(TapZones.MANGA).action(x / width, y / height)
    return if (!m.mode.reversed) a else if (a == "prev") "next" else if (a == "next") "prev" else a
  }
  private fun click(x: Float, y: Float) {
    val old = tapped
    if (old != null) {
      removeCallbacks(old)
      tapped = null
      if (hypot(x - tapX, y - tapY) < 60 * resources.displayMetrics.density) { if (!m.menu) body.zoom(x, y); return }
      old.run()
    }
    if (m.auto) return m.stopAuto()
    if (m.menu) { m.menu = false; return }
    if (body.tap(x, y)) return
    when (val a = action(x, y)) {
      "prev" -> body.turn(false)
      "next" -> body.turn(true)
      // 兩側點擊要立刻翻頁；中間才等是不是雙擊
      else -> { tapX = x; tapY = y; val r = Runnable { tapped = null; if (a == "menu") m.menu = true }; tapped = r; postDelayed(r, 220) }
    }
  }
  fun turn(forward: Boolean) = body.turn(forward)
  fun key(e: KeyEvent): Boolean {
    val f = when (e.keyCode) { KeyEvent.KEYCODE_VOLUME_DOWN -> true; KeyEvent.KEYCODE_VOLUME_UP -> false; KeyEvent.KEYCODE_PAGE_DOWN, KeyEvent.KEYCODE_SPACE -> true; KeyEvent.KEYCODE_PAGE_UP -> false; else -> return false }
    val volume = e.keyCode == KeyEvent.KEYCODE_VOLUME_DOWN || e.keyCode == KeyEvent.KEYCODE_VOLUME_UP
    if (volume && (!Prefs.bool("volumeKeyTurn") || ReadAloud.active && !ReadAloud.paused || AudioHub.playing)) return false
    if (e.action == KeyEvent.ACTION_DOWN && (e.repeatCount == 0 || e.repeatCount % 6 == 0)) turn(f)
    return true
  }
}

// MARK: 上下捲動

/** 高度一張一張知道；上方的圖載入後變高時，畫面停在原處 */
@SuppressLint("ViewConstructor")
private class Strip(c: Context, private val m: MangaModel, dark: () -> Boolean) : View(c), Body {
  override val view get() = this
  private val ink = Ink(this, m, dark, ::loaded)
  private val d = resources.displayMetrics.density
  private val head = 44 * d
  private val foot = 150 * d
  private var items = ArrayList<PageRef>()
  private var tops = DoubleArray(1)
  /** 畫面上緣在內容裡的位置（沒放大時的座標） */
  private var y = 0.0
  private var z = 1f
  private var px = 0f
  private var pull = 0f
  private val scroller = OverScroller(c)
  private var lastX = 0
  private var lastY = 0
  private var anim: ValueAnimator? = null

  private fun tall(r: PageRef): Double {
    val a = m.image(r)?.let { PictureCache.aspects[PictureCache.key(it, m.book)] } ?: 1.42f
    return Math.ceil((width * a).toDouble()) + if (r.page == 0) head else 0f
  }
  private fun rebuild() { val t = DoubleArray(items.size + 1); for (i in items.indices) t[i + 1] = t[i] + tall(items[i]); tops = t }
  private fun index(v: Double): Int { var a = 0; var b = maxOf(items.size - 1, 0); while (a < b) { val k = (a + b + 1) / 2; if (tops[k] <= v) a = k else b = k - 1 }; return a }
  private val end get() = maxOf(tops.last() + foot - height / z, 0.0)

  override fun show(r: PageRef) {
    if (width == 0) return
    stop()
    ink.clear()
    items = ArrayList()
    pull = 0f
    val l = m.pages[r.chapter]
    if (l != null) l.indices.forEach { items += PageRef(r.chapter, it) } else if (r.chapter !in m.errors) m.load(r.chapter)
    append(r.chapter + 1)
    rebuild()
    y = if (items.isEmpty() || l == null) 0.0 else tops[minOf(r.page, l.size - 1)]
    clamp()
    invalidate()
  }
  private fun append(ch: Int) { val n = m.pages[ch]; if (MangaModel.autoNext && items.isNotEmpty() && items.last().chapter == ch - 1 && n != null) n.indices.forEach { items += PageRef(ch, it) } }
  override fun ready(chapter: Int) {
    if (items.isEmpty()) { if (chapter == m.current.chapter) show(m.current) } else { append(items.last().chapter + 1); rebuild(); clamp() }
    invalidate()
  }
  /** 圖載入後才知道真正的高度 */
  private fun loaded(r: ImageRef) {
    val i = index(y)
    val top = tops[i]
    val f = y - top
    val old = tops.getOrElse(i + 1) { top } - top
    rebuild()
    if (i >= items.size) return
    // 目前這張自己變高時，照原本的比例停住
    val now = tops[i + 1] - tops[i]
    y = tops[i] + if (old > 0 && m.image(items[i]) == r) f * now / old else f
    clamp()
  }
  private fun clamp() { y = y.coerceIn(0.0, end); px = px.coerceIn(width * (1 - z), 0f) }

  override fun onDraw(c: Canvas) {
    ink.begin()
    c.drawColor(ink.bg)
    val w = width.toFloat()
    if (items.isEmpty()) {
      val ch = m.current.chapter
      val e = m.errors[ch]
      if (e != null) ink.message(c, w / 2, height / 2f, w, "${tr(e)}\n\n${tr("點這裡重試")}") { m.retry(ch) } else if (m.fatal == null) ink.spinner(c, w / 2, height / 2f)
      return
    }
    c.save()
    c.translate(px, pull)
    c.scale(z, z)
    val seen = ArrayList<ImageRef>()
    var i = index(y)
    val low = y + height / z
    while (i < items.size && tops[i] < low) {
      val r = items[i]
      var t = (tops[i] - y).toFloat()
      val b = (tops[i + 1] - y).toFloat()
      if (r.page == 0) { ink.title(c, m.chapters.getOrNull(r.chapter)?.title ?: "", w / 2, t + head * 0.62f, w - 32 * d); t += head }
      m.image(r)?.let { p ->
        seen += p
        val s = ink.slot(p)
        val pic = s.pic
        val mid = ((maxOf(t, 0f) + minOf(b, height / z)) / 2)
        if (pic != null) { ink.picture(c, pic, 0f, t, w); ink.translate(c, p, 0f, t, w, w * pic.height / pic.width) } else if (s.error != null) ink.message(c, w / 2, mid, w, "${tr(s.error!!)}\n\n${tr("點這裡重試")}") { s.error = null; invalidate() } else ink.spinner(c, w / 2, mid, s, p.url)
      }
      i++
    }
    // 再往下一個畫面的先準備好
    while (i < items.size && tops[i] < low + height) { m.image(items[i])?.let { seen += it; ink.slot(it) }; i++ }
    if (tops.last() < low) ink.end(c, items.last().chapter, w / 2, (tops.last() - y).toFloat() + foot / 2, w)
    c.restore()
    ink.keep(seen)
    if (pull > 0 && m.current.chapter > 0) ink.message(c, w / 2, pull / 2 + 8 * d, w, if (pull > 80 * d) "放開看上一話" else "下拉看上一話")
  }

  /** 回傳還動不動得了 */
  private fun move(dx: Float, dy: Float): Boolean {
    val old = y
    y += dy / z
    px -= dx
    clamp()
    seen()
    postInvalidateOnAnimation()
    return y != old || dx != 0f && z > 1
  }
  private fun seen() {
    if (items.isEmpty()) return
    val i = index(y + height / z * 0.4)
    m.commit(items[i])
    if (MangaModel.autoNext && i + 6 >= items.size) m.load(items.last().chapter + 1)
  }
  override fun touch(): Boolean { val was = !scroller.isFinished || anim != null; scroller.forceFinished(true); anim?.cancel(); anim = null; return was }
  override fun stop() { touch() }
  override fun dragStart(dx: Float, dy: Float) {}
  override fun drag(dx: Float, dy: Float) {
    if (pull > 0 || (dy > 0 && y <= 0 && z == 1f)) { pull = (pull + dy * 0.6f).coerceAtLeast(0f); invalidate() } else move(-dx, -dy)
  }
  override fun dragEnd(vx: Float, vy: Float, cancel: Boolean) {
    if (pull > 0) {
      val go = !cancel && pull > 80 * d && items.isNotEmpty() && items[0].chapter > 0
      if (go) { pull = 0f; return m.jump(items[0].chapter - 1, PageRef.LAST) }
      return animate(pull, 0f, 180) { pull = it; invalidate() }
    }
    if (cancel || items.isEmpty()) return
    lastX = 0; lastY = 0
    scroller.fling(0, 0, if (z > 1) -vx.toInt() else 0, -vy.toInt(), Int.MIN_VALUE / 2, Int.MAX_VALUE / 2, Int.MIN_VALUE / 2, Int.MAX_VALUE / 2)
    postInvalidateOnAnimation()
  }
  override fun computeScroll() {
    if (scroller.isFinished || !scroller.computeScrollOffset()) return
    val dx = scroller.currX - lastX
    val dy = scroller.currY - lastY
    lastX = scroller.currX; lastY = scroller.currY
    if (!move(dx.toFloat(), dy.toFloat()) && dy != 0) scroller.forceFinished(true)
  }
  private fun animate(a: Float, b: Float, ms: Long, f: (Float) -> Unit) {
    anim?.cancel()
    anim = ValueAnimator.ofFloat(a, b).apply { duration = ms; interpolator = DecelerateInterpolator(1.6f); addUpdateListener { f(it.animatedValue as Float) }; addListener(object : AnimatorListenerAdapter() { override fun onAnimationEnd(x: Animator) { if (anim === x) anim = null } }); start() }
  }
  override fun turn(forward: Boolean) {
    if (items.isEmpty()) return
    touch()
    var done = 0f
    val h = height * 0.85f
    animate(0f, if (forward) h else -h, 260) { move(0f, it - done); done = it }
  }
  override fun find(x: Float, y: Float) = ink.find((x - px) / z, y / z)
  override fun tap(x: Float, y: Float) = ink.hit((x - px) / z, y / z) || items.isEmpty() && ink.hit(x, y)
  private fun scaleTo(k: Float, x: Float, yy: Float) {
    val n = k.coerceIn(1f, 3f)
    // 手指下的那一點不動
    val cx = (x - px) / z
    val cy = y + yy / z
    z = n
    px = x - cx * n
    y = cy - yy / n
    clamp()
    invalidate()
  }
  override fun pinch(k: Float, x: Float, y: Float) = scaleTo(z * k, x, y)
  override fun pinchEnd() { if (z < 1.05f) { z = 1f; clamp(); invalidate() } }
  override fun zoom(x: Float, y: Float) { touch(); animate(z, if (z > 1f) 1f else 2f, 220) { scaleTo(it, x, y) } }

  // MARK: 自動捲動

  private var on = false
  private var last = 0L
  private val step = object : Choreographer.FrameCallback {
    override fun doFrame(t: Long) {
      if (!on || !isAttachedToWindow) return
      val dt = if (last == 0L) 0f else minOf((t - last) / 1e9f, 0.1f)
      last = t
      if (items.isNotEmpty() && scroller.isFinished && !m.menu) {
        move(0f, (MangaModel.speed * d * dt).toFloat())
        if (y >= end && (!MangaModel.autoNext || items.last().chapter + 1 >= m.chapters.size)) { m.stopAuto(); Toast.show("已經到底了") }
      }
      Choreographer.getInstance().postFrameCallback(this)
    }
  }
  override fun auto(on: Boolean) { this.on = on; last = 0; if (on) Choreographer.getInstance().postFrameCallback(step) }
}

// MARK: 翻頁

/** 滑動與仿真；一個畫面一張圖，橫放的大螢幕並排兩張 */
@SuppressLint("ViewConstructor")
private class Flip(c: Context, private val m: MangaModel, dark: () -> Boolean) : FrameLayout(c), Body {
  override val view get() = this
  private val ink = Ink(this, m, dark) { if (!busy) warm() }
  private val curl = m.mode.style == "curl"
  private val rev = m.mode.reversed
  private val d = resources.displayMetrics.density
  private val paper = if (curl) Paper(c) else null
  private var cur = PageRef(0, 0)
  /** 仿真翻頁時墊在下面的那頁 */
  private var under: PageRef? = null
  private var dx = 0f
  private var dir = 0
  private var tilt = 0f
  private var anim: ValueAnimator? = null
  private var then: (() -> Unit)? = null
  private val busy get() = anim != null || dir != 0
  // 放大與頁內捲動
  private var z = 1f
  private var px = 0f
  private var py = 0f
  private val scroller = OverScroller(c)
  init {
    setWillNotDraw(false)
    paper?.let { addView(it, LayoutParams(-1, -1)); it.visibility = INVISIBLE; if (rev) it.scaleX = -1f }
  }
  private fun base(r: PageRef) = if (r.page == PageRef.LAST) r else r.copy(page = r.page - r.page % m.step)
  private fun next(forward: Boolean) = m.near(cur, forward)

  override fun show(r: PageRef) { settle(); cur = base(r); fix(); reset(); if (r.chapter !in m.pages && r.chapter !in m.errors) m.load(r.chapter); invalidate(); warm() }
  private fun fix() { val n = m.slots(cur.chapter) ?: return; if (cur.page == PageRef.LAST || cur.page > n) cur = cur.copy(page = maxOf(n - m.step, 0)) }
  override fun ready(chapter: Int) {
    if (busy) return invalidate()
    if (chapter == m.current.chapter && cur.chapter != chapter) cur = base(m.current)
    if (chapter == cur.chapter) { val was = cur; fix(); if (cur != was) m.commit(cur) }
    invalidate()
    warm()
  }
  private fun reset() { z = 1f; px = 0f; py = 0f }

  // MARK: 畫

  /** 條漫塞進一頁會小到看不見：撐滿寬度，在頁內上下捲 */
  private fun long(r: PageRef): Float? {
    if (m.step == 2) return null
    val a = m.image(r)?.let { PictureCache.aspects[PictureCache.key(it, m.book)] } ?: return null
    return if (a > maxOf(3f, height.toFloat() / maxOf(width, 1) * 1.4f)) width * a else null
  }
  private val tall get() = long(cur) ?: height.toFloat()
  private fun paint(c: Canvas, r: PageRef) {
    val w = width.toFloat()
    val h = height.toFloat()
    val n = m.slots(r.chapter)
    if (n == null) {
      val e = m.errors[r.chapter]
      if (e != null) ink.message(c, w / 2, h / 2, w, "${tr(e)}\n\n${tr("點這裡重試")}") { m.retry(r.chapter) } else if (m.fatal == null) ink.spinner(c, w / 2, h / 2)
      return
    }
    val p0 = if (r.page == PageRef.LAST) maxOf(n - m.step, 0) else r.page
    if (p0 >= n) return ink.end(c, r.chapter, w / 2, h / 2, w)
    val k = m.step
    val bw = w / k
    for (i in 0 until k) {
      val ref = m.image(PageRef(r.chapter, p0 + i)) ?: continue
      // 右到左時第一張在右邊
      val right = k == 2 && (i == 0) == rev
      val x = if (right) bw else 0f
      val s = ink.slot(ref)
      val pic = s.pic
      if (pic == null) { if (s.error != null) ink.message(c, x + bw / 2, h / 2, bw, "${tr(s.error!!)}\n\n${tr("點這裡重試")}") { s.error = null; invalidate() } else ink.spinner(c, x + bw / 2, h / 2, s, ref.url); continue }
      if (long(r) != null) { ink.picture(c, pic, 0f, 0f, w); ink.translate(c, ref, 0f, 0f, w, w * pic.height / pic.width); continue }
      val f = minOf(bw / pic.width, h / pic.height)
      val pw = pic.width * f
      val left = x + (bw - pw) * (if (k == 1) 0.5f else if (right) 0f else 1f)
      ink.picture(c, pic, left, (h - pic.height * f) / 2, pw)
      ink.translate(c, ref, left, (h - pic.height * f) / 2, pw, pic.height * f)
    }
  }
  override fun onDraw(c: Canvas) {
    ink.begin()
    c.drawColor(ink.bg)
    val w = width.toFloat()
    fun at(r: PageRef, x: Float) { c.save(); c.translate(x, 0f); c.clipRect(0f, 0f, w, height.toFloat()); paint(c, r); c.restore() }
    if (curl) { at2(c, under ?: cur, under == null) } else {
      if (dx != 0f) { val r = next((dx < 0) != rev); if (r != null) at(r, if (dx < 0) dx + w else dx - w) }
      c.save()
      c.translate(dx, 0f)
      at2(c, cur, true)
      c.restore()
    }
    // 旁邊兩頁先準備好
    val near = ArrayList<ImageRef>()
    for (r in listOf(cur, next(true), next(false))) if (r != null && r.page != PageRef.LAST) for (i in 0 until m.step) m.image(r.copy(page = r.page + i))?.let { near += it; ink.slot(it) }
    ink.keep(near)
  }
  private fun at2(c: Canvas, r: PageRef, zoomed: Boolean) {
    c.save()
    if (zoomed) { c.translate(px, py); c.scale(z, z) }
    paint(c, r)
    c.restore()
  }

  // MARK: 仿真

  private fun snap(r: PageRef) {
    val p = paper ?: return
    p.bg = ink.bg
    p.fg = ink.fg
    val key = listOf(r, ink.bg, (0 until m.step).map { m.image(r.copy(page = if (r.page == PageRef.LAST) 0 else r.page + it))?.let { i -> listOf(ink.slot(i).pic, ink.stamp(i)) } }, m.slots(r.chapter))
    p.snap(key) { c -> if (rev) c.scale(-1f, 1f, width / 2f, 0f); c.drawColor(ink.bg); paint(c, r) }
  }
  /** 停下來時先把這一頁轉成圖，翻的時候就不用等 */
  private val prepare = Runnable { if (!busy && isAttachedToWindow && z == 1f && py == 0f) snap(cur) }
  private fun warm() { if (paper != null) { removeCallbacks(prepare); postDelayed(prepare, 60) } }
  private fun lift(d: Int, y: Float): Boolean {
    val p = paper!!
    val r = next(d > 0) ?: return false
    reset()
    dir = d
    tilt = ((y / maxOf(height, 1)) * 2 - 1).coerceIn(-1f, 1f)
    if (d > 0) { snap(cur); under = r; p.at(width.toFloat(), tilt) } else { snap(r); under = cur; p.at(p.far, tilt) }
    p.visibility = VISIBLE
    invalidate()
    return true
  }
  private fun drop(ok: Boolean) {
    val r = if (dir > 0) under else if (dir < 0) next(false) else null
    dir = 0
    under = null
    paper?.visibility = INVISIBLE
    if (ok && r != null) land(r) else { invalidate(); warm() }
  }
  private fun land(r: PageRef) { cur = r; fix(); reset(); dx = 0f; m.commit(cur); if (cur.chapter !in m.pages) m.load(cur.chapter); invalidate(); warm() }

  // MARK: 動

  private fun animate(a: Float, b: Float, ms: Long, f: (Float) -> Unit, end: () -> Unit = {}) {
    anim?.cancel()
    then = end
    anim = ValueAnimator.ofFloat(a, b).apply {
      duration = ms
      interpolator = DecelerateInterpolator(1.6f)
      addUpdateListener { f(it.animatedValue as Float) }
      addListener(object : AnimatorListenerAdapter() {
        private var off = false
        override fun onAnimationCancel(x: Animator) { off = true }
        override fun onAnimationEnd(x: Animator) { if (!off) { anim = null; then = null; end() } }
      })
      start()
    }
  }
  /** 動畫跑到一半又翻：先直接到位 */
  private fun settle() { val a = anim ?: return; val t = then; anim = null; then = null; a.cancel(); t?.invoke() }
  private fun go(ok: Boolean, forward: Boolean, ms: Long) {
    val p = paper
    if (p != null) { val e = if ((dir > 0) == ok) p.far else width.toFloat(); return animate(p.x0, e, ms, { p.at(it, tilt) }) { drop(ok) } }
    val r = if (ok) next(forward) else null
    animate(dx, if (r == null) 0f else if (forward != rev) -width.toFloat() else width.toFloat(), ms, { dx = it; invalidate() }) { if (r != null) land(r) else { dx = 0f; invalidate() } }
  }
  private fun edge(forward: Boolean) { if (cur.chapter in m.pages) Toast.show(if (forward) "已經是最後一話" else "已經是第一話") }
  override fun turn(forward: Boolean) {
    settle()
    if (next(forward) == null) return edge(forward)
    if (z != 1f || py != 0f) { reset(); invalidate() }
    if (paper != null) { if (lift(if (forward) 1 else -1, height * 0.86f)) go(true, forward, 420) } else go(true, forward, 280)
  }
  override fun touch(): Boolean { val was = !scroller.isFinished; scroller.forceFinished(true); if (z == 1f || anim != null) settle(); return was }
  override fun stop() { scroller.forceFinished(true); settle() }

  private var pan = false
  private var sum = 0f
  private var from = 0f
  override fun dragStart(dx: Float, dy: Float) { pan = z > 1.01f || long(cur) != null && abs(dy) > abs(dx); sum = 0f; from = height * 0.86f; missed = 0 }
  private var missed = 0
  override fun drag(dx: Float, dy: Float) {
    if (pan) { px += dx; py += dy; bound(); invalidate(); return }
    sum += dx
    val f = (sum < 0) != rev
    val p = paper
    if (p == null) { this.dx = if (next(f) != null) sum.coerceIn(-width.toFloat(), width.toFloat()) else sum * 0.25f; invalidate(); return }
    if (dir == 0 && sum != 0f && !lift(if (f) 1 else -1, from)) { missed = if (f) 1 else -1; return }
    val s = if (rev) -sum else sum
    val w = width.toFloat()
    if (dir != 0) p.at((if (dir > 0) w + s * 1.7f else -w * 0.95f + s * 1.7f).coerceIn(p.far, w), tilt)
  }
  override fun dragEnd(vx: Float, vy: Float, cancel: Boolean) {
    if (pan) {
      if (!cancel) { scroller.fling(px.toInt(), py.toInt(), vx.toInt(), vy.toInt(), minX.toInt(), 0, minY.toInt(), 0); postInvalidateOnAnimation() }
      return
    }
    val w = width.toFloat()
    val fast = 300 * d
    val p = paper
    if (p != null) {
      if (dir == 0) { if (missed != 0) edge(missed > 0); return }
      val v = if (rev) -vx else vx
      val far = if (dir > 0) p.x0 < w * 0.35f else p.x0 > -w * 0.35f
      val ok = !cancel && if (abs(v) > fast) (v < 0) == (dir > 0) else far
      return go(ok, dir > 0, if (ok) 320 else 240)
    }
    if (sum == 0f) return
    val f = (sum < 0) != rev
    if (next(f) == null) { edge(f); return go(false, f, 200) }
    val same = (vx < 0) == (sum < 0)
    val ok = !cancel && ((abs(sum) > w * 0.35f && !(abs(vx) > fast && !same)) || (abs(vx) > fast && same))
    go(ok, f, if (ok) ((w - abs(dx)) / maxOf(abs(vx), 900 * d) * 1000).toLong().coerceIn(160, 300) else 200)
  }
  private val minX get() = width * (1 - z)
  private val minY get() = minOf(height - tall * z, 0f)
  private fun bound() { px = px.coerceIn(minOf(minX, 0f), 0f); py = py.coerceIn(minY, 0f) }
  override fun computeScroll() { if (scroller.computeScrollOffset()) { px = scroller.currX.toFloat(); py = scroller.currY.toFloat(); bound(); postInvalidateOnAnimation() } }

  override fun find(x: Float, y: Float) = ink.find((x - px) / z, (y - py) / z)
  override fun tap(x: Float, y: Float) = ink.hit((x - px) / z, (y - py) / z)
  private fun scaleTo(k: Float, x: Float, y: Float) {
    val n = k.coerceIn(1f, 4f)
    val cx = (x - px) / z
    val cy = (y - py) / z
    z = n
    px = x - cx * n
    py = y - cy * n
    bound()
    invalidate()
  }
  override fun pinch(k: Float, x: Float, y: Float) { if (dir == 0 && dx == 0f) scaleTo(z * k, x, y) }
  override fun pinchEnd() { if (z < 1.05f) { z = 1f; bound(); invalidate(); warm() } }
  override fun zoom(x: Float, y: Float) { settle(); animate(z, if (z > 1f) 1f else 2.2f, 220, { scaleTo(it, x, y) }) { if (z == 1f) warm() } }
}
