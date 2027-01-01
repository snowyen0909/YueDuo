package com.yueduo.reader.ui

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.LruCache
import androidx.compose.animation.core.*
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.horizontalDrag
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.zIndex
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.boundsInWindow
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.LineHeightStyle
import androidx.compose.ui.text.PlatformTextStyle
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.yueduo.reader.AppState
import com.yueduo.reader.core.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

private var iconFont: FontFamily? = null

/** Material 圖示，名稱同 iOS 版 */
@Composable
fun Icon(name: String, size: Float = 24f, color: Color = cs.ink, modifier: Modifier = Modifier) {
  val am = LocalContext.current.assets
  val f = iconFont ?: FontFamily(Font("YDIcons.otf", am)).also { iconFont = it }
  Box(modifier.size(size.dp), Alignment.Center) {
    BasicText(String(Character.toChars(iconMap[name] ?: iconMap["error_outline"]!!)), style = TextStyle(color = color, fontSize = size.sp, lineHeight = size.sp, fontFamily = f,
      platformStyle = PlatformTextStyle(includeFontPadding = false), lineHeightStyle = LineHeightStyle(LineHeightStyle.Alignment.Center, LineHeightStyle.Trim.None)), softWrap = false)
  }
}

@Composable
fun Spinner(size: Dp = 36.dp, width: Dp = 4.dp, color: Color = cs.accent) {
  val a by rememberInfiniteTransition(label = "").animateFloat(0f, 360f, infiniteRepeatable(tween(900, easing = LinearEasing)), label = "")
  Canvas(Modifier.size(size)) { drawArc(color, a - 90, 252f, false, style = Stroke(width.toPx(), cap = StrokeCap.Round)) }
}
@Composable
fun ThinProgress(value: Double, modifier: Modifier = Modifier, track: Color = cs.deep) {
  val c = cs.accent
  Canvas(modifier.fillMaxWidth().height(3.dp).clip(CircleShape)) { drawRect(track); drawRect(c, size = Size(size.width * value.coerceIn(0.0, 1.0).toFloat(), size.height)) }
}
@Composable fun Line(indent: Dp = 0.dp) = Box(Modifier.padding(start = indent).fillMaxWidth().height(0.6.dp).background(cs.line))

/** 按下時底色變深一點 */
@Composable
fun Modifier.press(enabled: Boolean = true, label: String? = null, f: () -> Unit): Modifier {
  val i = remember { MutableInteractionSource() }
  val on by i.collectIsPressedAsState()
  return clickable(i, null, enabled, label, Role.Button, f).background(if (on) cs.ink.copy(alpha = 0.06f) else Color.Transparent)
}

@Composable
fun IconButton(icon: String, label: String, size: Float = 24f, color: Color = cs.ink, enabled: Boolean = true, width: Dp = 44.dp, tap: () -> Unit) {
  Box(Modifier.size(width, 44.dp).clip(CircleShape).press(enabled, f = tap).semantics { contentDescription = tr(label) }.alpha(if (enabled) 1f else 0.35f), Alignment.Center) { Icon(icon, size, color) }
}
/** 白色圓形按鈕 */
@Composable
fun RoundButton(icon: String, label: String, size: Dp = 44.dp, tap: () -> Unit) {
  Box(Modifier.size(size).clip(CircleShape).background(cs.card).border(1.dp, cs.line, CircleShape).press(f = tap).semantics { contentDescription = tr(label) }, Alignment.Center) { Icon(icon, 22f) }
}

enum class ButtonKind { PRIMARY, NEUTRAL, OUTLINE, TEXT, DANGER }
@Composable
fun YDButton(title: String, kind: ButtonKind = ButtonKind.PRIMARY, modifier: Modifier = Modifier, icon: String? = null, height: Int = 44, enabled: Boolean = true, tap: () -> Unit) {
  val filled = kind == ButtonKind.PRIMARY || kind == ButtonKind.DANGER
  val fg = if (!enabled) cs.ink.copy(alpha = 0.38f) else when (kind) { ButtonKind.PRIMARY -> cs.accent.on; ButtonKind.DANGER -> cs.error.on; ButtonKind.TEXT -> cs.accent; ButtonKind.OUTLINE, ButtonKind.NEUTRAL -> cs.ink }
  val bg = if (kind == ButtonKind.NEUTRAL) cs.deep else if (!filled) Color.Transparent else if (!enabled) cs.ink.copy(alpha = 0.12f) else if (kind == ButtonKind.DANGER) cs.error else cs.accent
  val shape = RoundedCornerShape(14.dp)
  Row(modifier.height(height.dp).clip(shape).background(bg).let { if (kind == ButtonKind.OUTLINE) it.border(1.dp, cs.line, shape) else it }.press(enabled, f = tap).padding(horizontal = if (kind == ButtonKind.TEXT) 12.dp else 18.dp),
    Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally), Alignment.CenterVertically) {
    if (icon != null) Icon(icon, 18f, fg)
    T(title, if (filled) 15f else 14f, if (filled || kind == ButtonKind.NEUTRAL) 700 else 600, fg, lines = 1)
  }
}

@Composable
fun Chip(text: String, on: Boolean = false, icon: String? = null, modifier: Modifier = Modifier, tap: () -> Unit) {
  val shape = RoundedCornerShape(10.dp)
  val fg = if (on) cs.bg else cs.ink
  Row(modifier.height(34.dp).clip(shape).background(if (on) cs.ink else cs.card).border(1.dp, if (on) cs.ink else cs.line, shape).press(f = tap).padding(horizontal = 14.dp), Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally), Alignment.CenterVertically) {
    if (icon != null) Icon(icon, 16f, fg)
    T(text, 14f, 500, fg, lines = 1)
  }
}
@Composable
fun <V> Segmented(items: List<Pair<V, String>>, value: V, modifier: Modifier = Modifier, icons: List<String> = emptyList(), pick: (V) -> Unit) {
  Row(modifier.fillMaxWidth().height(40.dp).clip(CircleShape).border(1.dp, cs.line, CircleShape)) {
    items.forEachIndexed { i, (k, t) ->
      val on = k == value
      Row(Modifier.weight(1f).fillMaxHeight().background(if (on) cs.ink else Color.Transparent).press { pick(k) }, Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally), Alignment.CenterVertically) {
        icons.getOrNull(i)?.let { Icon(it, 18f, if (on) cs.bg else cs.ink) }
        T(t, 14f, 600, if (on) cs.bg else cs.ink, lines = 1)
      }
      if (i < items.size - 1) Box(Modifier.width(1.dp).fillMaxHeight().background(cs.line))
    }
  }
}

@Composable
fun YDSwitch(on: Boolean, set: (Boolean) -> Unit) {
  val p by animateFloatAsState(if (on) 1f else 0f, tween(150), label = "")
  val track = mix(cs.deep, cs.accent, p)
  val knob = mix(cs.soft, Color.White, p)
  Canvas(Modifier.size(52.dp, 32.dp).clip(CircleShape).clickable(remember { MutableInteractionSource() }, null, role = Role.Switch) { set(!on) }) {
    drawRect(track)
    drawCircle(knob, (8 + 4 * p).dp.toPx(), Offset((16 + 20 * p).dp.toPx(), size.height / 2))
  }
}

@Composable
fun YDSlider(value: Double, range: ClosedFloatingPointRange<Double>, modifier: Modifier = Modifier, step: Double = 0.0, end: () -> Unit = {}, set: (Double) -> Unit) {
  val deep = cs.deep
  val accent = cs.accent
  val now by rememberUpdatedState(set)
  val done by rememberUpdatedState(end)
  val span = maxOf(range.endInclusive - range.start, 1e-9)
  Canvas(modifier.height(32.dp).pointerInput(range, step) {
    fun at(x: Float) {
      var v = range.start + ((x - 10.dp.toPx()) / (size.width - 20.dp.toPx())).coerceIn(0f, 1f) * span
      if (step > 0) v = range.start + Math.round((v - range.start) / step) * step
      now(v.coerceIn(range.start, range.endInclusive))
    }
    awaitEachGesture {
      val d = awaitFirstDown()
      d.consume()
      at(d.position.x)
      horizontalDrag(d.id) { it.consume(); at(it.position.x) }
      done()
    }
  }) {
    val r = 10.dp.toPx()
    val t = ((value.coerceIn(range.start, range.endInclusive) - range.start) / span).toFloat()
    val x = r + (size.width - 2 * r) * t
    val y = size.height / 2
    drawLine(deep, Offset(1.5f, y), Offset(size.width, y), 3.dp.toPx(), StrokeCap.Round)
    drawLine(accent, Offset(1.5f, y), Offset(x, y), 3.dp.toPx(), StrokeCap.Round)
    drawCircle(accent, r, Offset(x, y))
  }
}

@Composable fun Tag(text: String, color: Color? = null) = Box(Modifier.background(color ?: cs.deep, RoundedCornerShape(6.dp)).padding(7.dp, 3.dp)) { T(text, 11f, 600, cs.soft, lines = 1) }

@Composable
private fun Field(value: String, hint: String, secure: Boolean, number: Boolean, search: Boolean, focus: Boolean, done: (() -> Unit)?, modifier: Modifier, change: (String) -> Unit) {
  val me = remember { FocusRequester() }
  val board = LocalSoftwareKeyboardController.current
  // 游標位置由輸入框自己記，外面只管文字
  var v by remember { mutableStateOf(TextFieldValue(value, TextRange(value.length))) }
  if (v.text != value) v = TextFieldValue(value, TextRange(value.length))
  BasicTextField(v, { val t = it.text != v.text; v = it; if (t) change(it.text) }, modifier.focusRequester(me), singleLine = true, textStyle = textStyle(16f), cursorBrush = SolidColor(cs.accent),
    keyboardOptions = KeyboardOptions(keyboardType = if (number) KeyboardType.Number else if (secure) KeyboardType.Password else KeyboardType.Text, imeAction = if (search) ImeAction.Search else ImeAction.Done, autoCorrectEnabled = false),
    keyboardActions = KeyboardActions { board?.hide(); done?.invoke() }, visualTransformation = if (secure) PasswordVisualTransformation() else VisualTransformation.None,
    decorationBox = { f -> Box(contentAlignment = Alignment.CenterStart) { if (value.isEmpty()) T(hint, 16f, color = cs.soft.copy(alpha = 0.7f), lines = 1); f() } })
  if (focus) LaunchedEffect(Unit) { kotlinx.coroutines.delay(320); me.requestFocus() }
}
/** 灰底圓角輸入框 */
@Composable
fun InputBox(value: String, hint: String, icon: String? = null, focus: Boolean = false, search: Boolean = false, done: (() -> Unit)? = null, trailing: @Composable () -> Unit = {}, change: (String) -> Unit) {
  Row(Modifier.fillMaxWidth().heightIn(min = 46.dp).background(cs.deep, RoundedCornerShape(14.dp)).padding(horizontal = 14.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
    if (icon != null) Icon(icon, 22f, cs.soft)
    Field(value, hint, false, false, search, focus, done, Modifier.weight(1f), change)
    trailing()
  }
}
/** 有標題的輸入框 */
@Composable
fun Labeled(label: String, value: String, secure: Boolean = false, number: Boolean = false, change: (String) -> Unit) {
  Column(Modifier.fillMaxWidth().background(cs.deep, RoundedCornerShape(12.dp)).padding(14.dp, 9.dp), Arrangement.spacedBy(4.dp)) {
    T(label, 12f, color = cs.soft)
    Field(value, "", secure, number, false, false, null, Modifier.fillMaxWidth(), change)
  }
}

@Composable fun SectionLabel(t: String) = T(t, 12f, 700, cs.soft, spacing = 2.4f)
@Composable fun SectionTitle(t: String) = Box(Modifier.padding(22.dp, 24.dp, 12.dp, 8.dp)) { SectionLabel(t) }

/** 分組卡片；項目之間自動加分隔線 */
@Composable
fun GroupCard(vararg rows: (@Composable () -> Unit)?, modifier: Modifier = Modifier) {
  Column(modifier.padding(horizontal = 16.dp).clip(RoundedCornerShape(16.dp)).background(cs.card)) {
    rows.filterNotNull().forEachIndexed { i, r -> if (i > 0) Line(56.dp); r() }
  }
}
/** 設定頁的一列 */
@Composable
fun ListRow(title: String, subtitle: String? = null, icon: String? = null, iconColor: Color? = null, titleColor: Color? = null, side: Dp = 18.dp, lines: Int = 2, trailing: @Composable () -> Unit = {}, tap: (() -> Unit)? = null) {
  Row(Modifier.fillMaxWidth().let { if (tap != null) it.press(f = tap) else it }.heightIn(min = 56.dp).padding(horizontal = side, vertical = 9.dp), Arrangement.spacedBy(16.dp), Alignment.CenterVertically) {
    if (icon != null) Icon(icon, color = iconColor ?: cs.soft)
    Column(Modifier.weight(1f), Arrangement.spacedBy(3.dp)) {
      T(title, 16f, 600, titleColor, lines = 2)
      if (!subtitle.isNullOrEmpty()) T(subtitle, 12f, color = cs.soft, lines = lines)
    }
    trailing()
  }
}
@Composable fun SwitchRow(title: String, subtitle: String? = null, icon: String? = null, side: Dp = 18.dp, on: Boolean, set: (Boolean) -> Unit) = ListRow(title, subtitle, icon, side = side, trailing = { YDSwitch(on, set) }) { set(!on) }
/** 直接綁設定鍵 */
@Composable fun PrefSwitch(title: String, subtitle: String?, icon: String?, key: String, side: Dp = 18.dp) { AppState.tick; SwitchRow(title, subtitle, icon, side, Prefs.bool(key)) { Prefs.set(key, it) } }

@Composable
fun EmptyHint(icon: String, title: String, message: String? = null, color: Color? = null, action: @Composable () -> Unit = {}) {
  Column(Modifier.fillMaxWidth().padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally) {
    Icon(icon, 44f, (color ?: cs.soft).copy(alpha = 0.6f))
    T(title, 16f, 700, color, Modifier.padding(top = 16.dp))
    if (message != null) T(message, 14f, color = color?.copy(alpha = 0.7f) ?: cs.soft, modifier = Modifier.padding(top = 8.dp), align = androidx.compose.ui.text.style.TextAlign.Center, lineHeight = 1.6f)
    Box(Modifier.padding(top = 20.dp)) { action() }
  }
}

/** 分頁從「我的」打開時，標題列自己放返回鍵 */
val LocalTabBack = compositionLocalOf { false }
@Composable fun TabBack() { if (LocalTabBack.current) IconButton("arrow_back_ios_new", "返回", 20f) { Nav.pop() } }

/** 一般頁面：上方標題列（返回、標題靠左、右邊按鈕） */
@Composable
fun Page(title: String, back: Boolean = true, big: Boolean = false, actions: @Composable () -> Unit = {}, content: @Composable () -> Unit) {
  Column(Modifier.fillMaxSize().background(cs.bg).statusBarsPadding().displayCutoutPadding()) {
    Row(Modifier.height(if (big) 64.dp else 56.dp).padding(horizontal = 6.dp), verticalAlignment = Alignment.CenterVertically) {
      val hosted = LocalTabBack.current && !back
      if (back || hosted) IconButton("arrow_back_ios_new", "返回", 20f) { Nav.pop() }
      T(title, if (big) 30f else if (back) 20f else 22f, if (big) 700 else 800, modifier = Modifier.weight(1f).padding(start = if (back || hosted) 4.dp else 16.dp), lines = 1, serif = big, spacing = if (big) 1f else 0f)
      actions()
    }
    content()
  }
}
/** 可捲動的設定類頁面，寬螢幕置中 */
@Composable
fun ListPage(bottom: Dp = 32.dp, content: @Composable ColumnScope.() -> Unit) {
  Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()), horizontalAlignment = Alignment.CenterHorizontally) { Column(Modifier.widthIn(max = 720.dp).fillMaxWidth().navigationBarsPadding().padding(bottom = bottom), content = content) }
}

// MARK: 書封

/** 在背景縮圖並快取，捲動時主執行緒只負責貼圖 */
object Covers {
  private val cache = object : LruCache<String, Bitmap>(24 shl 20) { override fun sizeOf(k: String, v: Bitmap) = v.byteCount }
  private fun key(b: Book) = b.id + b.coverUrl
  fun cached(b: Book): Bitmap? = cache[key(b)]
  suspend fun load(b: Book): Bitmap? = cached(b) ?: withContext(Dispatchers.IO) {
    val d = try { if (b.coverUrl == "cover:local" || b.coverUrl.startsWith("localfile:")) (Backup.customCover(b) ?: File(ChapterStore.dir(b), "cover")).readBytes() else remote(b) } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (_: Exception) { null }
    d?.let { decode(it, 420) }?.also { cache.put(key(b), it) }
  }
  /** 網路封面：抓過就存在快取資料夾，空間不夠時系統會自己清 */
  private suspend fun remote(b: Book): ByteArray? {
    val u = AnalyzedUrl.options(b.coverUrl)?.first ?: b.coverUrl
    if (u.startsWith("data:")) return Bytes.base64(u.substringAfter(','))
    if (!u.startsWith("http")) return null
    val f = File(File(com.yueduo.reader.App.me.cacheDir, "covers"), b.coverUrl.md5)
    if (f.exists()) return f.readBytes()
    if (Aidoku.isAidoku(b.origin)) return Aidoku.cover(b)?.also { d -> f.writeSafely { it.writeBytes(d) } }
    val own = AnalyzedUrl.options(b.coverUrl)?.second?.let(Json::lenient).asMap()["headers"].asMap().mapValues { Json.text(it.value) }
    val r = Http.data(UrlText.full(u), headers = mapOf("User-Agent" to Http.userAgent) + (if (b.origin.startsWith("http")) mapOf("Referer" to b.origin) else emptyMap()) + own)
    if (r.code >= 400 || Images.size(r.body) == null) return null
    f.writeSafely { it.writeBytes(r.body) }
    return r.body
  }
  /** 訂閱源圖示、文章縮圖 */
  fun net(u: String): Bitmap? = cache["net|$u"]
  suspend fun net(u: String, from: String): Bitmap? = net(u) ?: withContext(Dispatchers.IO) {
    try { Http.data(UrlText.full(u), headers = mapOf("User-Agent" to Http.userAgent) + if (from.startsWith("http")) mapOf("Referer" to from) else emptyMap()).takeIf { it.code < 400 }?.let { decode(it.body, 400) } } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (_: Exception) { null }
  }?.also { cache.put("net|$u", it) }
  /** 解碼並縮到長邊不超過 [max] */
  fun decode(d: ByteArray, max: Int): Bitmap? {
    val o = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeByteArray(d, 0, d.size, o)
    val m = maxOf(o.outWidth, o.outHeight)
    if (m <= 0) return null
    o.inJustDecodeBounds = false
    o.inSampleSize = 1
    while (m / (o.inSampleSize * 2) >= max) o.inSampleSize *= 2
    val b = BitmapFactory.decodeByteArray(d, 0, d.size, o) ?: return null
    val k = max.toFloat() / maxOf(b.width, b.height)
    return if (k >= 1) b else Bitmap.createScaledBitmap(b, maxOf((b.width * k).toInt(), 1), maxOf((b.height * k).toInt(), 1), true)
  }
  /** 封面在螢幕上的位置，開書動畫用 */
  val places = HashMap<String, LayoutCoordinates>()
  fun place(b: Book) = places[b.id]?.takeIf { it.isAttached }?.boundsInWindow()?.takeIf { it.width > 1 }
}

/** 有圖用圖，沒有就畫一張線裝書風格的封面 */
@Composable
fun BookCover(book: Book, width: Dp, modifier: Modifier = Modifier, radius: Dp = 6.dp, anchor: Boolean = true) {
  val h = width * 1.38f
  var img by remember(book.id, book.coverUrl) { mutableStateOf(Covers.cached(book)) }
  LaunchedEffect(book.id, book.coverUrl) { if (img == null) img = Covers.load(book) }
  Box(modifier.size(width, h).shadow(width * 0.05f, RoundedCornerShape(radius)).clip(RoundedCornerShape(radius)).let { m -> if (anchor) m.onGloballyPositioned { Covers.places[book.id] = it } else m }) {
    val i = img
    if (i != null) Image(i.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop) else Bound(book, width.value, h.value)
    // 書脊的光影
    Box(Modifier.width(width * 0.07f).fillMaxHeight().background(Brush.horizontalGradient(listOf(Color.Black.copy(alpha = 0.18f), Color.White.copy(alpha = 0.1f), Color.Transparent))))
  }
}
private val bindings = listOf(0xFF3E5468, 0xFF6B3A30, 0xFF465843, 0xFF5C4867, 0xFF7D6440, 0xFF2F5552, 0xFF7A3440, 0xFF45484D)
@Composable
private fun Bound(b: Book, w: Float, h: Float) {
  val k = b.name.fold(7L) { a, c -> (a * 31 + c.code) and 0x7FFFFFFF }
  val small = w < 56
  val label = w * 0.26f
  val chars = b.name.replace(Regex("[\\s（(].*$"), "").let { s -> s.codePoints().limit(if (small) 4 else 7).toArray().map { String(Character.toChars(it)) } }
  // 名字長的字縮小一點，不超出封面
  val cell = minOf(label * 0.72f, (h * 0.84f - label * 0.5f) / maxOf(chars.size, 1))
  Box(Modifier.fillMaxSize().background(Color(bindings[(k % 8).toInt()]))) {
    if (!small) {
      Column(Modifier.fillMaxHeight().padding(start = (w * 0.09f).dp, top = (h * 0.06f).dp, bottom = (h * 0.06f).dp), Arrangement.SpaceAround) { repeat(4) { Box(Modifier.size(3.dp).background(Color.Black.copy(alpha = 0.35f), CircleShape)) } }
      T(b.author, w * 0.085f, color = Color.White.copy(alpha = 0.7f), modifier = Modifier.align(Alignment.BottomStart).padding(start = (w * 0.2f).dp, end = (w * 0.08f).dp, bottom = (h * 0.06f).dp), lines = 1)
    }
    Column(Modifier.align(Alignment.TopEnd).padding(top = (h * 0.08f).dp, end = (w * 0.12f).dp).width(label.dp).background(Color(0xFFF4EDE0)).border(0.6.dp, Color.Black.copy(alpha = 0.25f)).padding(vertical = (label * 0.25f).dp), horizontalAlignment = Alignment.CenterHorizontally) {
      for (c in chars) Box(Modifier.height(cell.dp), Alignment.Center) { BasicText(c, style = textStyle(cell * 0.86f, 700, Color(0xFF2A241E), lineHeight = 1f)) }
    }
  }
}

// MARK: 多行輸入、左滑刪除、拖曳排序

/** 沒有底色的輸入區，可多行 */
@Composable
fun TextArea(value: String, hint: String, modifier: Modifier = Modifier, max: Int = 1, min: Int = 1, size: Float = 15f, mono: Boolean = false, end: Boolean = false, number: Boolean = false, change: (String) -> Unit) {
  var v by remember { mutableStateOf(TextFieldValue(value, TextRange(value.length))) }
  if (v.text != value) v = TextFieldValue(value, TextRange(value.length))
  val st = textStyle(size, lineHeight = 1.45f).let { if (mono) it.copy(fontFamily = FontFamily.Monospace) else it }.let { if (end) it.copy(textAlign = androidx.compose.ui.text.style.TextAlign.End) else it }
  BasicTextField(v, { val t = it.text != v.text; v = it; if (t) change(it.text) }, modifier.fillMaxWidth().semantics { contentDescription = tr(hint) }, singleLine = max == 1, minLines = min, maxLines = max, textStyle = st, cursorBrush = SolidColor(cs.accent),
    keyboardOptions = KeyboardOptions(keyboardType = if (number) KeyboardType.Number else KeyboardType.Text, autoCorrectEnabled = false),
    decorationBox = { f -> Box(Modifier.fillMaxWidth(), if (end) Alignment.CenterEnd else Alignment.TopStart) { if (value.isEmpty()) T(hint, size, color = cs.soft.copy(alpha = 0.6f), lines = max); f() } })
}
/** 有標題、可多行的輸入框 */
@Composable
fun LabeledArea(label: String, value: String, hint: String = "", max: Int = 1, min: Int = 1, change: (String) -> Unit) = Column(Modifier.fillMaxWidth().background(cs.deep, RoundedCornerShape(12.dp)).padding(14.dp, 9.dp), Arrangement.spacedBy(4.dp)) {
  T(label, 12f, color = cs.soft)
  TextArea(value, hint, max = max, min = min, change = change)
}

/** 往左滑出刪除鈕 */
@Composable
fun SwipeDelete(del: () -> Unit, content: @Composable () -> Unit) {
  val x = remember { Animatable(0f) }
  val scope = rememberCoroutineScope()
  val w = with(androidx.compose.ui.platform.LocalDensity.current) { 76.dp.toPx() }
  Box {
    if (x.value < 0) Box(Modifier.matchParentSize(), Alignment.CenterEnd) { Box(Modifier.width(76.dp).fillMaxHeight().background(cs.error).press(label = "刪除", f = del), Alignment.Center) { Icon("delete_outline", color = cs.error.on) } }
    Box(Modifier.offset { androidx.compose.ui.unit.IntOffset(x.value.toInt(), 0) }.background(cs.card).draggable(rememberDraggableState { d -> scope.launch { x.snapTo((x.value + d).coerceIn(-w, 0f)) } }, Orientation.Horizontal, onDragStopped = { x.animateTo(if (x.value < -w / 2) -w else 0f, tween(160)) })) { content() }
  }
}

/** 按住把手上下拖曳排序；放開才回報新順序 */
@Composable
fun <V> Reorder(items: List<V>, id: (V) -> Any, height: Dp, done: (List<V>) -> Unit, row: @Composable (V, @Composable () -> Unit) -> Unit) {
  var list by remember { mutableStateOf(items) }
  var held by remember { mutableStateOf<Any?>(null) }
  var off by remember { mutableFloatStateOf(0f) }
  LaunchedEffect(items) { if (held == null) list = items }
  val now by rememberUpdatedState(done)
  Column {
    for (v in list) key(id(v)) {
      val k = id(v)
      val on = held == k
      Box(Modifier.fillMaxWidth().height(height).zIndex(if (on) 1f else 0f).graphicsLayer { translationY = if (on) off else 0f }.background(if (on) cs.deep else Color.Transparent), Alignment.CenterStart) {
        row(v) {
          Box(Modifier.size(44.dp).semantics { contentDescription = tr("拖曳排序") }.pointerInput(k) {
            detectVerticalDragGestures({ held = k; off = 0f }, { held = null; off = 0f; now(list) }, { held = null; off = 0f; now(list) }) { c, d ->
              c.consume()
              off += d
              val h = height.toPx()
              val i = list.indexOfFirst { id(it) == k }
              val to = i + if (off > h / 2) 1 else if (off < -h / 2) -1 else 0
              if (to != i && to in list.indices) { list = list.toMutableList().apply { add(to, removeAt(i)) }; off -= (to - i) * h }
            }
          }, Alignment.Center) { Icon("drag_handle", color = cs.soft) }
        }
      }
    }
  }
}
/** 右下角的長條按鈕 */
@Composable
fun BoxScope.Fab(icon: String, text: String, f: () -> Unit) = Row(Modifier.align(Alignment.BottomEnd).navigationBarsPadding().padding(16.dp).shadow(6.dp, RoundedCornerShape(18.dp)).background(cs.ink, RoundedCornerShape(18.dp)).tap(f).height(56.dp).padding(horizontal = 20.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) { Icon(icon, 18f, cs.bg); T(text, 14f, 700, cs.bg) }
