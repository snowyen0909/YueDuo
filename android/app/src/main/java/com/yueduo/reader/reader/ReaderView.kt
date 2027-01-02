package com.yueduo.reader.reader

import android.animation.ValueAnimator
import android.annotation.SuppressLint
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Rect
import android.graphics.RectF
import android.icu.text.BreakIterator
import android.view.*
import android.widget.FrameLayout
import com.yueduo.reader.core.Prefs
import com.yueduo.reader.core.asMap
import com.yueduo.reader.core.tr
import com.yueduo.reader.play.AudioHub
import com.yueduo.reader.play.ReadAloud
import com.yueduo.reader.ui.CS
import com.yueduo.reader.ui.Palette
import com.yueduo.reader.ui.Nav
import com.yueduo.reader.ui.RuleEditor
import com.yueduo.reader.ui.Toast
import com.yueduo.reader.ui.argb
import java.util.Locale
import kotlin.math.abs
import kotlin.math.hypot

/** 點擊翻頁區，格式與 iOS 版相同 */
data class TapZones(val left: Float = 0.3f, val right: Float = 0.7f, val bottom: Float = 0.8f, val l: String = "prev", val c: String = "menu", val r: String = "next", val b: String = "next") {
  fun save(key: String = NOVEL) = Prefs.set(key, mapOf("left" to left.toDouble(), "right" to right.toDouble(), "bottom" to bottom.toDouble(), "l" to l, "c" to c, "r" to r, "b" to b))
  fun action(x: Float, y: Float): String = if (bottom < 0.995f && y > bottom) b else if (x < left) l else if (x > right) r else c
  companion object {
    const val NOVEL = "tapZones"
    const val MANGA = "mangaTapZones"
    val labels = listOf("prev" to "上一頁", "next" to "下一頁", "menu" to "顯示選單", "none" to "不動作")
    fun load(key: String = NOVEL): TapZones {
      val m = Prefs.value(key).asMap()
      fun d(k: String, v: Float) = (m[k] as? Number)?.toFloat() ?: v
      fun s(k: String, v: String) = m[k] as? String ?: v
      return TapZones(d("left", 0.3f), d("right", 0.7f), d("bottom", 0.8f), s("l", "prev"), s("c", "menu"), s("r", "next"), s("b", "next"))
    }
  }
}

/** 閱讀畫面：所有觸控都在這裡判斷，再交給翻頁方式 */
@SuppressLint("ViewConstructor")
class ReaderView(c: Context, private val m: ReaderModel) : FrameLayout(c), ReaderModel.Screen {
  private val d = resources.displayMetrics.density
  private val stage = FrameLayout(c)
  private val over = Overlay(c)
  private lateinit var pager: Pager
  /** 瀏海、挖孔要讓開的地方 */
  private var safe = Rect()
  private fun edge() = Edge(safe.left + m.pad, safe.top + 34 * d, safe.right + m.pad, safe.bottom + 30 * d)

  init {
    isFocusable = true
    addView(stage, LayoutParams(-1, -1))
    addView(over, LayoutParams(-1, -1))
    build()
    m.screen = this
    m.onSize = ::measure
  }
  private fun build() {
    if (::pager.isInitialized) { pager.stop(); stage.removeView(pager) }
    pager = when (m.mode) {
      ReaderModel.Mode.SCROLL -> ScrollPager(context, m, ::edge)
      ReaderModel.Mode.CURL -> CurlPager(context, m, ::edge)
      else -> SlidePager(context, m, ::edge)
    }
    stage.addView(pager, LayoutParams(-1, -1))
    pager.show(m.current)
  }
  private fun measure() { val e = edge(); m.setSize(width - e.l - e.r, height - e.t - e.b) }
  override fun onSizeChanged(w: Int, h: Int, ow: Int, oh: Int) { super.onSizeChanged(w, h, ow, oh); clear(); post { measure(); pager.show(m.current) } }
  override fun onApplyWindowInsets(i: WindowInsets): WindowInsets {
    val c = if (android.os.Build.VERSION.SDK_INT >= 28) i.displayCutout else null
    val n = if (c != null) Rect(c.safeInsetLeft, c.safeInsetTop, c.safeInsetRight, c.safeInsetBottom) else Rect()
    if (n != safe) { safe = n; if (width > 0) post { measure(); pager.show(m.current) } }
    return super.onApplyWindowInsets(i)
  }

  // MARK: 模型要畫面做的事

  override fun ready(chapter: Int) = pager.ready(chapter)
  override fun restyled(rebuild: Boolean) { clear(); if (rebuild) build() else pager.show(m.current) }
  override fun jump(r: PageRef) { clear(); pager.show(r) }
  override fun turn(forward: Boolean) { clear(); pager.turn(forward) }
  override fun autoScroll(px: Float) = (pager as? ScrollPager)?.auto(px) ?: true
  override fun marked() = over.invalidate()
  override fun spoken() = pager.redraw()
  override fun follow(pos: Int) { if (touch == Touch.NONE) (pager as? ScrollPager)?.follow(pos) }

  // MARK: 觸控

  private enum class Touch { NONE, WAIT, DRAG, PULL, SELECT, HANDLE, IGNORE }
  private var touch = Touch.NONE
  private var x0 = 0f
  private var y0 = 0f
  private var stopped = false
  private val slop = ViewConfiguration.get(c).scaledTouchSlop.toFloat()
  private val maxFling = ViewConfiguration.get(c).scaledMaximumFlingVelocity.toFloat()
  private var speed: VelocityTracker? = null
  private val press = Runnable { longPress() }

  @SuppressLint("ClickableViewAccessibility")
  override fun onTouchEvent(e: MotionEvent): Boolean {
    when (e.actionMasked) {
      MotionEvent.ACTION_DOWN -> {
        x0 = e.x
        y0 = e.y
        speed?.recycle()
        speed = VelocityTracker.obtain().also { it.addMovement(e) }
        stopped = pager.touch()
        val h = handleAt(e.x, e.y)
        if (h != 0) { touch = Touch.HANDLE; grab(h) } else { touch = Touch.WAIT; if (sel == null && !m.menu) postDelayed(press, 400) }
      }
      MotionEvent.ACTION_POINTER_DOWN -> if (touch == Touch.WAIT) { removeCallbacks(press); touch = Touch.IGNORE }
      MotionEvent.ACTION_MOVE -> {
        speed?.addMovement(e)
        val dx = e.x - x0
        val dy = e.y - y0
        when (touch) {
          Touch.WAIT -> if (hypot(dx, dy) > slop) {
            removeCallbacks(press)
            touch = if (sel != null) Touch.IGNORE else if (pager.vertical) Touch.DRAG
              else if (dy > 0 && dy > abs(dx) * 1.7f && !m.menu) Touch.PULL else if (abs(dx) > abs(dy)) Touch.DRAG else Touch.IGNORE
            if (touch == Touch.DRAG || touch == Touch.PULL) {
              // 從這裡開始算位移，才不會跳一下
              x0 = e.x
              y0 = e.y
              if (m.menu) m.menu = false
              if (touch == Touch.DRAG) { pager.dragStart(e.x, e.y); if (pager.vertical) m.detach() }
            }
          }
          Touch.DRAG -> pager.drag(dx, dy)
          Touch.PULL -> pull(dy)
          Touch.SELECT -> extend(e.x, e.y)
          Touch.HANDLE -> extend(e.x, e.y - 28 * d)
          else -> {}
        }
      }
      MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
        removeCallbacks(press)
        val cancel = e.actionMasked == MotionEvent.ACTION_CANCEL
        speed?.addMovement(e)
        speed?.computeCurrentVelocity(1000, maxFling)
        when (touch) {
          Touch.WAIT -> if (!cancel && !stopped) tapped(e.x, e.y)
          Touch.DRAG -> pager.dragEnd(speed?.xVelocity ?: 0f, speed?.yVelocity ?: 0f, cancel)
          Touch.PULL -> release(!cancel && e.y - y0 >= TRIGGER * d)
          Touch.SELECT, Touch.HANDLE -> popup()
          else -> {}
        }
        speed?.recycle()
        speed = null
        touch = Touch.NONE
      }
    }
    return true
  }
  private fun tapped(x: Float, y: Float) {
    if (clear()) return
    if (m.menu) { m.menu = false; return }
    pager.canvas.mark(x, y)?.let { return showComments(it.url, it.title) }
    when (TapZones.load().action(x / width, y / height)) { "prev" -> pager.turn(false); "next" -> pager.turn(true); "menu" -> { pager.stop(); m.menu = true } }
  }
  /** 音量鍵；回傳 true 表示這個鍵由閱讀頁處理 */
  fun key(e: KeyEvent): Boolean {
    val f = when (e.keyCode) {
      KeyEvent.KEYCODE_VOLUME_DOWN -> true
      KeyEvent.KEYCODE_VOLUME_UP -> false
      // 藍牙翻頁器、鍵盤
      KeyEvent.KEYCODE_PAGE_DOWN, KeyEvent.KEYCODE_DPAD_RIGHT, KeyEvent.KEYCODE_SPACE -> { if (e.action == KeyEvent.ACTION_DOWN) turn(true); return true }
      KeyEvent.KEYCODE_PAGE_UP, KeyEvent.KEYCODE_DPAD_LEFT -> { if (e.action == KeyEvent.ACTION_DOWN) turn(false); return true }
      else -> return false
    }
    // 朗讀時音量鍵要拿來調音量
    if (!Prefs.bool("volumeKeyTurn") || ReadAloud.active && !ReadAloud.paused || AudioHub.playing) return false
    if (e.action == KeyEvent.ACTION_DOWN && (e.repeatCount == 0 || e.repeatCount % 6 == 0)) turn(f)
    return true
  }

  // MARK: 下拉書籤

  private var pulled = 0f
  private fun pull(dy: Float) {
    pulled = dy.coerceIn(0f, 160 * d)
    setBackgroundColor(m.theme.bg.argb)
    stage.translationY = pulled * 0.45f
    over.invalidate()
  }
  private fun release(go: Boolean) {
    if (go) { performHapticFeedback(HapticFeedbackConstants.LONG_PRESS); m.toggleMark() }
    ValueAnimator.ofFloat(pulled, 0f).apply { duration = 180; addUpdateListener { pulled = it.animatedValue as Float; stage.translationY = pulled * 0.45f; over.invalidate() }; start() }
  }

  // MARK: 選字

  private var sel: IntRange? = null
  private var anchor = 0..0
  private var mode: ActionMode? = null
  private val layout get() = m.layouts[m.current.chapter]

  private fun longPress() {
    if (touch != Touch.WAIT || m.menu) return
    pager.stop()
    val l = layout ?: return
    val i = pager.canvas.index(x0, y0) ?: return
    val w = word(l.text, i)
    if (l.string(w.first, w.last + 1).isBlank()) return
    performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
    m.stopAuto()
    touch = Touch.SELECT
    anchor = w
    select(w)
  }
  private fun word(t: String, i: Int): IntRange {
    var a = i
    var b = i
    while (a > 0 && t[a - 1] != '\n') a--
    while (b < t.length && t[b] != '\n') b++
    val it = BreakIterator.getWordInstance(Locale.TRADITIONAL_CHINESE)
    it.setText(t.substring(a, b))
    val e = it.following(minOf(i - a, maxOf(b - a - 1, 0)))
    val s = it.previous()
    return if (s == BreakIterator.DONE || e == BreakIterator.DONE || e <= s) i..i else a + s until a + e
  }
  private fun select(r: IntRange?) { sel = r; pager.canvas.select(r); over.invalidate() }
  private fun extend(x: Float, y: Float) {
    val i = pager.canvas.index(x, y) ?: return
    if (touch == Touch.HANDLE || i !in anchor) mode?.hide(300)
    select(minOf(anchor.first, i)..maxOf(anchor.last, i))
  }
  fun clear(): Boolean {
    if (sel == null) return false
    select(null)
    mode?.finish()
    mode = null
    return true
  }
  private fun spots(): Pair<RectF, RectF>? { val s = sel ?: return null; val l = pager.canvas.rects(s.first, s.last + 1); return if (l.isEmpty()) null else l.first() to l.last() }
  private fun handleAt(x: Float, y: Float): Int {
    val (a, b) = spots() ?: return 0
    fun near(px: Float, py: Float) = hypot(x - px, y - py) < 26 * d
    return if (near(b.right, b.bottom + 9 * d)) 2 else if (near(a.left, a.bottom + 9 * d)) 1 else 0
  }
  private fun grab(h: Int) { val s = sel ?: return; anchor = if (h == 1) s.last..s.last else s.first..s.first }

  private fun popup() {
    if (sel == null) return
    val old = mode
    if (old != null) { old.invalidateContentRect(); old.hide(0); return }
    mode = startActionMode(object : ActionMode.Callback2() {
      private val items = listOf("複製", "書籤", "從這裡唸", "淨化", "分享", "網路搜尋")
      override fun onCreateActionMode(a: ActionMode, n: Menu): Boolean { items.forEachIndexed { i, t -> n.add(0, i, i, tr(t)) }; return true }
      override fun onPrepareActionMode(a: ActionMode, n: Menu) = false
      override fun onDestroyActionMode(a: ActionMode) { mode = null }
      override fun onGetContentRect(a: ActionMode, v: View, o: Rect) {
        val s = sel ?: return
        val u = RectF()
        pager.canvas.rects(s.first, s.last + 1).forEach { u.union(it) }
        o.set(u.left.toInt(), u.top.toInt(), u.right.toInt(), (u.bottom + 20 * d).toInt())
      }
      override fun onActionItemClicked(a: ActionMode, i: MenuItem): Boolean {
        val s = sel ?: return true
        val t = layout?.string(s.first, s.last + 1)?.trim() ?: return true
        clear()
        when (i.itemId) {
          0 -> { context.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("", t)); Toast.show("已複製") }
          1 -> m.addMark(s.first, t)
          2 -> m.speak(s.first)
          3 -> {
            val all = layout?.text ?: ""
            val para = all.substring(all.lastIndexOf('\n', maxOf(s.first - 1, 0)) + 1, all.indexOf('\n', s.first).let { if (it < 0) all.length else it }).replace("\uFFFC", "").trim()
            Nav.push { RuleEditor(pattern = t, book = m.book, sample = para) { n -> m.refilter(); Toast.show("已套用淨化規則「$n」") } }
          }
          4 -> open(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, t), null))
          5 -> open(Intent(Intent.ACTION_WEB_SEARCH).putExtra(android.app.SearchManager.QUERY, t))
        }
        return true
      }
    }, ActionMode.TYPE_FLOATING)
  }
  private fun open(i: Intent) = runCatching { context.startActivity(i) }.onFailure { Toast.show("手機上沒有可以處理的 App") }

  /** 書籤緞帶、下拉提示、選字的兩個把手 */
  private inner class Overlay(c: Context) : View(c) {
    private val p = Paint(Paint.ANTI_ALIAS_FLAG)
    private val path = Path()
    override fun onDraw(c: Canvas) {
      val accent = CS(Palette.current, m.dark).accent.argb
      val on = m.mark != null
      val go = pulled >= TRIGGER * d
      if ((on || go) && m.mode != ReaderModel.Mode.SCROLL) {
        val w = 16 * d
        val h = 30 * d
        val x = width - safe.right - m.pad - 20 * d
        path.reset()
        path.moveTo(x, 0f); path.lineTo(x + w, 0f); path.lineTo(x + w, h); path.lineTo(x + w / 2, h - w * 0.45f); path.lineTo(x, h); path.close()
        p.color = accent
        c.save()
        c.translate(0f, pulled * 0.45f)
        c.drawPath(path, p)
        c.restore()
      }
      if (pulled > 0) {
        p.color = m.theme.fg.argb
        p.alpha = (minOf(pulled / (TRIGGER * d), 1f) * 178).toInt()
        p.textSize = 13 * d
        p.textAlign = Paint.Align.CENTER
        c.drawText(tr(if (go) (if (on) "放開移除書籤" else "放開加入書籤") else if (on) "下拉移除書籤" else "下拉加入書籤"), width / 2f, safe.top + 18 * d, p)
      }
      val (a, b) = spots() ?: return
      p.color = accent
      val r = 7 * d
      c.drawCircle(a.left, a.bottom + r, r, p)
      c.drawRect(a.left - d, a.top, a.left + d, a.bottom + 2 * d, p)
      c.drawCircle(b.right, b.bottom + r, r, p)
      c.drawRect(b.right - d, b.top, b.right + d, b.bottom + 2 * d, p)
    }
  }
  companion object { private const val TRIGGER = 90f }
}
