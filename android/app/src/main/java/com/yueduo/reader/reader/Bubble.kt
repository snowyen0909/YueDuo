package com.yueduo.reader.reader

import android.graphics.*
import android.net.Uri
import android.text.TextPaint
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import com.yueduo.reader.App
import com.yueduo.reader.AppState
import com.yueduo.reader.browser.Web
import com.yueduo.reader.browser.WebRequest
import com.yueduo.reader.core.*
import com.yueduo.reader.core.BubbleStyle.Shape
import com.yueduo.reader.ui.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

/** 畫段評氣泡，閱讀頁和設定預覽共用 */
object BubbleArt {
  private val fill = Paint(Paint.ANTI_ALIAS_FLAG)
  private val edge = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE }
  private val smooth = Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG)
  private val pen = TextPaint(TextPaint.ANTI_ALIAS_FLAG)
  private val icons = TextPaint(TextPaint.ANTI_ALIAS_FLAG).apply { runCatching { typeface = Typeface.createFromAsset(App.me.assets, "YDIcons.otf") } }
  private var last: Pair<String, Bitmap?>? = null
  fun picture(s: BubbleStyle): Bitmap? { if (s.file.isEmpty()) return null; last?.let { if (it.first == s.file) return it.second }; return BitmapFactory.decodeFile(s.image.path).also { last = s.file to it } }
  private fun a(c: Int, x: Float) = Color.argb((Color.alpha(c) * x).toInt(), Color.red(c), Color.green(c), Color.blue(c))
  private fun dark(c: Int) = (0.299 * Color.red(c) + 0.587 * Color.green(c) + 0.114 * Color.blue(c)) < 150
  private fun icon(c: Canvas, n: String, size: Float, x: Float, mid: Float, color: Int) {
    val t = String(Character.toChars(iconMap[n] ?: return))
    icons.textSize = size
    icons.color = color
    val f = icons.fontMetrics
    c.drawText(t, x, mid - (f.ascent + f.descent) / 2, icons)
  }

  fun draw(c: Canvas, m: Mark, p: PageStyle, fg: Int, s: BubbleStyle) { val r = RectF(m.box.l, m.box.t, m.box.r, m.box.b); if (m.card != null) card(c, r, m.card, p.dp, fg) else badge(c, r, m.comment!!, p.fontSize, p.dp, fg, s) }
  private fun card(c: Canvas, r: RectF, x: CommentCard, d: Float, fg: Int) {
    fill.color = a(fg, 0.07f)
    edge.color = a(fg, 0.2f)
    edge.strokeWidth = 0.9f * d
    r.inset(d / 2, d / 2)
    c.drawRoundRect(r, 14 * d, 14 * d, fill)
    c.drawRoundRect(r, 14 * d, 14 * d, edge)
    icon(c, if ("本章" in x.title) "forum_outlined" else "auto_awesome_outlined", 19 * d, r.left + 14 * d, r.centerY(), a(fg, 0.78f))
    icon(c, "chevron_right", 18 * d, r.right - 32 * d, r.centerY(), a(fg, 0.55f))
    val w = r.width() - 79 * d
    fun line(t: String, size: Float, bold: Boolean, al: Float, mid: Float) {
      pen.textSize = size * d
      pen.typeface = if (bold) Typeface.DEFAULT_BOLD else Typeface.DEFAULT
      pen.color = a(fg, al)
      val f = pen.fontMetrics
      c.drawText(android.text.TextUtils.ellipsize(tr(t), pen, w, android.text.TextUtils.TruncateAt.END).toString(), r.left + 43 * d, mid - (f.ascent + f.descent) / 2, pen)
    }
    if (x.subtitle.isEmpty()) line(x.label, 14f, true, 0.88f, r.centerY()) else { line(x.label, 14f, true, 0.88f, r.centerY() - 9 * d); line(x.subtitle, 12f, false, 0.62f, r.centerY() + 10 * d) }
  }
  fun badge(c: Canvas, r: RectF, x: ParaComment, size: Float, d: Float, fg: Int, s: BubbleStyle) {
    val tint = s.color ?: fg
    val k = s.scale.toFloat()
    val fs = (size * 0.58f).coerceIn(10 * d, 15 * d) * k
    var ink = a(tint, 0.8f)
    val body = RectF(r)
    when (s.shape) {
      Shape.IMAGE -> { picture(s)?.let { c.drawBitmap(it, null, r, smooth) }; ink = tint }
      Shape.PLAIN -> {}
      else -> {
        val h = r.height()
        val path = if (s.shape == Shape.TAIL) { body.bottom -= h * 0.14f; tail(RectF(body).apply { inset(d / 2, d / 2) }, h * 0.14f) } else Path().apply { val q = if (s.shape == Shape.BOX) h * 0.22f else h / 2; addRoundRect(RectF(r).apply { inset(d / 2, d / 2) }, q, q, Path.Direction.CW) }
        fill.color = a(tint, s.fill.toFloat())
        edge.color = a(tint, maxOf(0.28f, s.fill.toFloat()))
        edge.strokeWidth = 0.9f * d
        c.drawPath(path, fill)
        c.drawPath(path, edge)
        // 底色夠濃時改用看得清楚的字
        if (s.fill > 0.5) ink = if (dark(tint)) Color.WHITE else 0xFF1A1A1A.toInt()
      }
    }
    val icon = s.showsIcon && s.shape != Shape.IMAGE
    pen.textSize = fs
    pen.typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
    pen.color = ink
    val w = if (s.count) pen.measureText(x.shown) else 0f
    val all = w + (if (icon) fs else 0f) + if (icon && s.count) 3 * d * k else 0f
    // 圖比較窄時字縮小，不超出去
    val fit = minOf(1f, (body.width() - 2 * d) / maxOf(all, 1f))
    c.save()
    c.translate(body.centerX(), body.centerY())
    c.scale(fit, fit)
    if (icon) icon(c, "chat_bubble_outline_rounded", fs, -all / 2, 0f, ink)
    if (s.count) { val f = pen.fontMetrics; c.drawText(x.shown, all / 2 - w, -(f.ascent + f.descent) / 2, pen) }
    c.restore()
  }
  /** 左下角有小尾巴的對話框 */
  private fun tail(r: RectF, t: Float) = Path().apply {
    val q = r.height() * 0.4f
    addRoundRect(r, q, q, Path.Direction.CW)
    op(Path().apply { moveTo(r.left + q * 0.7f, r.bottom - q * 0.3f); lineTo(r.left + q + t * 1.8f, r.bottom - 0.5f); lineTo(r.left + q * 0.8f, r.bottom + t); close() }, Path.Op.UNION)
  }

  /** 縮小後存成有透明背景的圖 */
  fun add(d: ByteArray, s: BubbleStyle): BubbleStyle {
    val b = Covers.decode(d, 300) ?: throw AppError("不是可用的圖片")
    val n = "${System.currentTimeMillis()}.png"
    File(BubbleStyle.folder, n).writeSafely { f -> f.outputStream().use { b.compress(Bitmap.CompressFormat.PNG, 100, it) } }
    if (s.file.isNotEmpty()) s.image.delete()
    return s.copy(shape = Shape.IMAGE, file = n, aspect = (b.width.toDouble() / b.height).coerceIn(0.4, 3.0))
  }
}

/** 段評的網頁，從下面拉出來 */
fun showComments(url: String, title: String) = Sheet.show(0.84f) {
  val ctx = LocalContext.current
  val web = remember { Web.make(ctx, Http.userAgent).apply { webViewClient = object : android.webkit.WebViewClient() { override fun shouldOverrideUrlLoading(v: android.webkit.WebView, r: android.webkit.WebResourceRequest) = r.url.scheme !in setOf("http", "https", "about") }; Web.load(url); loadUrl(UrlText.full(url)) } }
  DisposableEffect(Unit) { onDispose { web.destroy() } }
  Row(Modifier.height(46.dp).padding(start = 18.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
    T(title.ifEmpty { "段評" }, 16f, 700, modifier = Modifier.weight(1f), lines = 1)
    IconButton("refresh", "重新整理", 20f) { web.reload() }
    IconButton("open_in_full", "全螢幕開啟", 19f) { val u = web.url ?: url; Nav.close { Web.open(WebRequest(u, title)) } }
    IconButton("close", "關閉", 20f) { Nav.close() }
  }
  com.yueduo.reader.ui.Line()
  AndroidView({ web }, Modifier.fillMaxSize())
}

private val shapes = listOf(Shape.PILL to "膠囊", Shape.TAIL to "對話框", Shape.BOX to "方框", Shape.PLAIN to "無框", Shape.IMAGE to "圖片")
/** 閱讀設定 → 段評氣泡 */
fun bubbleSheet(theme: ReaderTheme) = Sheet.show {
  var s by remember { mutableStateOf(BubbleStyle.saved) }
  fun put(n: BubbleStyle) { s = n; Prefs.set(BubbleStyle.KEY, n.json()) }
  fun pick() = Files.pick(listOf("image/*")) { l: List<Uri> -> val u = l.firstOrNull() ?: return@pick; AppState.scope.launch { try { put(withContext(Dispatchers.IO) { BubbleArt.add(AppState.bytes(u), s) }) } catch (e: Exception) { Toast.show(e.say) } } }
  val fs = Prefs.num("fontSize").toFloat()
  val d = LocalDensity.current.density
  Column(Modifier.padding(20.dp, 0.dp, 20.dp, 16.dp), Arrangement.spacedBy(12.dp)) {
    Row(verticalAlignment = Alignment.CenterVertically) { T("段評氣泡", 16f, 700, modifier = Modifier.weight(1f)); YDButton("還原", ButtonKind.TEXT, height = 32) { put(BubbleStyle(file = s.file, aspect = s.aspect)) } }
    Column(Modifier.fillMaxWidth().background(theme.bg, RoundedCornerShape(16.dp)).padding(16.dp), Arrangement.spacedBy((fs * 0.7f).dp)) {
      for ((t, n) in listOf("天色漸暗，街燈亮起來。" to "8", "他翻開書，紙頁沙沙作響。" to "126")) Row(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
        T(t, fs, color = theme.fg, lines = 1, modifier = Modifier.weight(1f, false))
        val c = ParaComment(n, "", "")
        val (w, h) = s.size(c, fs * d, d)
        Canvas(Modifier.size((w / d).dp, (h / d).dp)) { drawIntoCanvas { BubbleArt.badge(it.nativeCanvas, RectF(0f, 0f, w, h), c, fs * d, d, theme.fg.toArgb(), s) } }
      }
    }
    Segmented(shapes, s.shape) { v -> if (v == Shape.IMAGE && BubbleArt.picture(s) == null) pick() else put(s.copy(shape = v)) }
    if (s.shape == Shape.IMAGE) YDButton("換一張", ButtonKind.NEUTRAL, Modifier.fillMaxWidth(), "photo_library_outlined") { pick() }
    @Composable fun Slide(t: String, v: Double, r: ClosedFloatingPointRange<Double>, step: Double, f: (Double) -> Unit) = Row(Modifier.height(36.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
      T(t, 14f, modifier = Modifier.width(40.dp))
      // 放手才存，免得邊拖邊重排整章
      YDSlider(v, r, Modifier.weight(1f), step, { put(s) }, f)
      T("${Math.round(v * 100)}%", 13f, color = cs.soft, modifier = Modifier.width(44.dp), align = TextAlign.End)
    }
    Slide("大小", s.scale, 0.7..1.4, 0.05) { s = s.copy(scale = it) }
    if (s.shape != Shape.IMAGE && s.shape != Shape.PLAIN) Slide("濃淡", s.fill, 0.0..1.0, 0.02) { s = s.copy(fill = it) }
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
      T(if (s.shape == Shape.IMAGE) "數字" else "顏色", 14f, modifier = Modifier.width(40.dp))
      Chip("跟隨文字", s.color == null) { put(s.copy(color = null)) }
      val now = s.color?.let { androidx.compose.ui.graphics.Color(it) } ?: theme.fg
      Row(Modifier.height(34.dp).clip(RoundedCornerShape(10.dp)).background(cs.card).border(if (s.color == null) 1.dp else 1.5.dp, if (s.color == null) cs.line else cs.ink, RoundedCornerShape(10.dp)).press { pickColor(now, "氣泡顏色") { put(s.copy(color = it.toArgb())) } }.padding(horizontal = 12.dp), Arrangement.spacedBy(6.dp), Alignment.CenterVertically) { Box(Modifier.size(16.dp).background(now, CircleShape)); T("自訂", 14f, 500) }
    }
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
      T("顯示", 14f, modifier = Modifier.width(40.dp))
      Chip("數量", s.count) { put(s.copy(count = !s.count, icon = s.icon || s.count)) }
      if (s.shape != Shape.IMAGE) Chip("圖示", s.icon) { put(s.copy(icon = !s.icon, count = s.count || s.icon)) }
    }
  }
}
