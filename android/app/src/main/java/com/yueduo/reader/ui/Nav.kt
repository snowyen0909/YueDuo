package com.yueduo.reader.ui

import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.activity.compose.PredictiveBackHandler
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.runtime.snapshots.SnapshotStateList
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.unit.dp
import com.yueduo.reader.core.tr
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

val easeOut = CubicBezierEasing(0.215f, 0.61f, 0.355f, 1f)

/** 一層畫面。頁面、面板、對話框都疊在同一個清單裡，返回鍵從最上面開始關 */
class Layer(val kind: Kind, val dismissable: Boolean = true, val height: Float? = null, /** 開書動畫：自己擺姿勢，不用滑入 */ val plain: Boolean = false, /** 關掉之後（不管怎麼關的） */ val gone: () -> Unit = {}, val content: @Composable () -> Unit) {
  enum class Kind { PAGE, SHEET, DIALOG }
  /** 0 在外面，1 完全打開 */
  val shown = Animatable(0f)
  var closing by mutableStateOf(false)
  var then: (() -> Unit)? = null
  /** 給了就由它決定怎麼離開 */
  var back by mutableStateOf<(() -> Unit)?>(null)
}

/** 用法和 iOS 版的 Nav、Sheet、Dialog、Overlay 一樣 */
object Nav {
  val layers: SnapshotStateList<Layer> = mutableStateListOf()
  private fun add(l: Layer) { layers += l }

  fun push(onGone: () -> Unit = {}, content: @Composable () -> Unit) = add(Layer(Layer.Kind.PAGE, gone = onGone, content = content))
  /** 翻開一本書；書架上找不到封面、或關掉動畫時一般滑入 */
  fun open(b: com.yueduo.reader.core.Book) {
    val rect = { if (com.yueduo.reader.core.Prefs.bool("bookOpenAnim")) Covers.place(b) else null }
    add(Layer(Layer.Kind.PAGE, plain = rect() != null) { com.yueduo.reader.reader.BookScreen(b, rect) })
  }
  /** 關掉最上面一層，動畫結束後做 [then] */
  fun close(then: (() -> Unit)? = null) {
    val l = layers.lastOrNull { !it.closing } ?: return
    l.then = then
    l.closing = true
  }
  fun pop() = close()
  fun back() { layers.lastOrNull { !it.closing }?.let { if (it.back != null) it.back?.invoke() else if (it.dismissable) close() } }
  /** 上面蓋著別的東西 */
  fun covered(l: Layer?) = layers.lastOrNull { !it.closing } !== l
  internal fun sheet(l: Layer) = add(l)
}
val LocalLayer = compositionLocalOf<Layer?> { null }

object Sheet {
  /** [height] 是佔螢幕的比例；null 依內容高度 */
  fun show(height: Float? = null, onGone: () -> Unit = {}, content: @Composable ColumnScope.() -> Unit) = Nav.sheet(Layer(Layer.Kind.SHEET, height = height, gone = onGone) { Column(if (height == null) Modifier else Modifier.fillMaxSize(), content = content) })
  /** 選一項 */
  fun pick(items: List<Pair<String?, String>>, on: Int = -1, f: (Int) -> Unit) = show {
    Column(Modifier.verticalScroll(rememberScrollState()).padding(bottom = 8.dp)) {
      items.forEachIndexed { i, (icon, t) -> ListRow(t, icon = icon, trailing = { if (i == on) Icon("check", color = cs.accent) }) { Nav.close { f(i) } } }
    }
  }
}

object Dialog {
  class Action(val title: String, val filled: Boolean = false, val danger: Boolean = false, val enabled: () -> Boolean = { true }, val run: () -> Unit = {})
  fun show(title: String?, actions: List<Action>, dismissable: Boolean = true, onGone: () -> Unit = {}, content: @Composable () -> Unit) = Nav.sheet(Layer(Layer.Kind.DIALOG, dismissable = dismissable, gone = onGone) {
    Column(Modifier.padding(24.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
      if (title != null) T(title, 22f, 800)
      Box(Modifier.weight(1f, false).verticalScroll(rememberScrollState())) { content() }
      Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp, Alignment.End)) {
        for (a in actions) YDButton(a.title, if (a.filled) (if (a.danger) ButtonKind.DANGER else ButtonKind.PRIMARY) else ButtonKind.TEXT, height = 40, enabled = a.enabled()) { Nav.close(a.run) }
      }
    }
  })
  fun confirm(title: String, message: String? = null, ok: String = "確定", danger: Boolean = false, f: () -> Unit) =
    show(title, listOf(Action("取消"), Action(ok, filled = true, danger = danger, run = f))) { if (message != null) T(message, lineHeight = 1.6f) }
  fun prompt(title: String, value: String = "", hint: String = "", ok: String = "確定", empty: Boolean = false, f: (String) -> Unit) {
    val v = mutableStateOf(TextFieldValue(value, TextRange(0, value.length)))
    show(title, listOf(Action("取消"), Action(ok, filled = true, enabled = { empty || v.value.text.isNotBlank() }) { f(v.value.text.trim()) })) {
      val focus = remember { FocusRequester() }
      BasicTextField(v.value, { v.value = it }, Modifier.fillMaxWidth().focusRequester(focus).background(cs.deep, RoundedCornerShape(14.dp)).padding(14.dp, 13.dp), singleLine = true, textStyle = textStyle(16f), cursorBrush = SolidColor(cs.accent), decorationBox = { f -> Box { if (v.value.text.isEmpty()) T(hint, 16f, color = cs.soft.copy(alpha = 0.7f), lines = 1); f() } })
      LaunchedEffect(Unit) { delay(80); focus.requestFocus() }
    }
  }
}

object Toast {
  internal var text by mutableStateOf<Pair<String, Long>?>(null)
  fun show(s: String) { text = s to System.nanoTime() }
}

/** 系統的檔案挑選器，由 MainActivity 接上 */
object Files {
  lateinit var picker: (Array<String>, Boolean, (List<Uri>) -> Unit) -> Unit
  lateinit var saver: (String, (java.io.OutputStream) -> Unit) -> Unit
  /** 讓使用者選地方存一個檔 */
  fun save(name: String, write: (java.io.OutputStream) -> Unit) = saver(name, write)
  fun pick(types: List<String>, multiple: Boolean = false, f: (List<Uri>) -> Unit) = picker(types.toTypedArray(), multiple, f)
}

/** 最外層：首頁加上疊在上面的每一層 */
@Composable
fun Stage(home: @Composable () -> Unit) {
  val scope = rememberCoroutineScope()
  val layers = Nav.layers
  var drag by remember { mutableFloatStateOf(0f) }
  val top = layers.lastOrNull { !it.closing }
  // 返回手勢拉到一半時，頁面跟著手指縮一點
  if (top != null && top.kind == Layer.Kind.PAGE && top.back == null) PredictiveBackHandler { p ->
    try { p.collect { drag = it.progress }; Nav.back() } catch (_: CancellationException) {} finally { scope.launch { Animatable(drag).animateTo(0f, tween(180)) { drag = value } } }
  } else BackHandler(top != null) { Nav.back() }

  Box(Modifier.fillMaxSize().background(cs.bg)) {
    val pages = layers.filter { it.kind == Layer.Kind.PAGE }
    val cover = pages.lastOrNull { it.shown.value >= 1f && !it.closing }
    val base = pages.firstOrNull { it === cover || cover == null || pages.indexOf(it) >= pages.indexOf(cover) }
    // 完全被蓋住的不畫，但留著狀態
    Hidden(cover != null) { Under(base) { home() } }
    layers.forEachIndexed { i, l ->
      key(l) {
        LaunchedEffect(l.closing) {
          if (l.closing) {
            l.shown.animateTo(0f, tween(if (l.kind == Layer.Kind.DIALOG) 120 else if (l.plain) 340 else 220, easing = easeOut))
            layers.remove(l)
            // 對話框先做按下的那個動作，才算關掉；不然會被當成取消
            if (l.kind == Layer.Kind.DIALOG) { l.then?.invoke(); l.gone() } else { l.gone(); l.then?.invoke() }
          } else l.shown.animateTo(1f, tween(if (l.kind == Layer.Kind.DIALOG) 160 else if (l.plain) 460 else 300, easing = easeOut))
        }
        CompositionLocalProvider(LocalLayer provides l) {
          when (l.kind) {
            Layer.Kind.PAGE -> {
              val k = pages.indexOf(l)
              val next = pages.getOrNull(k + 1)
              Hidden(cover != null && k < pages.indexOf(cover)) {
                Under(next) {
                  Box(Modifier.fillMaxSize().graphicsLayer {
                    if (!l.plain) translationX = (1 - l.shown.value) * size.width
                    if (l === top && drag > 0) { val s = 1 - 0.08f * drag; scaleX = s; scaleY = s; translationX = drag * size.width * 0.06f; clip = true; shape = RoundedCornerShape((28 * drag).dp) }
                  }.let { if (l.plain) it else it.background(cs.bg) }.block()) { l.content() }
                }
              }
            }
            Layer.Kind.SHEET -> SheetFrame(l)
            Layer.Kind.DIALOG -> Box(Modifier.fillMaxSize().graphicsLayer { alpha = l.shown.value }.background(Color.Black.copy(alpha = 0.54f)).tap { if (l.dismissable) Nav.back() }.safeDrawingPadding().imePadding(), Alignment.Center) {
              Box(Modifier.padding(horizontal = 32.dp).widthIn(max = 420.dp).fillMaxWidth().heightIn(max = 640.dp).graphicsLayer { val s = 0.94f + 0.06f * l.shown.value; scaleX = s; scaleY = s }.clip(RoundedCornerShape(24.dp)).background(cs.card).block()) { l.content() }
            }
          }
        }
      }
    }
    ToastPill()
  }
}
/** 上一頁滑進來時，下面這頁往左退一點 */
@Composable private fun Under(next: Layer?, content: @Composable () -> Unit) = Box(Modifier.fillMaxSize().graphicsLayer { translationX = -(next?.takeIf { !it.plain }?.shown?.value ?: 0f) * size.width * 0.25f }) { content() }
@Composable private fun Hidden(on: Boolean, content: @Composable () -> Unit) = Box(Modifier.fillMaxSize().drawWithContent { if (!on) drawContent() }) { content() }
/** 吃掉點擊，不穿到下面 */
fun Modifier.block() = pointerInput(Unit) { detectTapGestures { } }
@Composable fun Modifier.tap(f: () -> Unit): Modifier = clickable(remember { MutableInteractionSource() }, null, onClick = f)

@Composable
private fun SheetFrame(l: Layer) {
  val scope = rememberCoroutineScope()
  var tall by remember { mutableIntStateOf(1) }
  Box(Modifier.fillMaxSize()) {
    Box(Modifier.fillMaxSize().graphicsLayer { alpha = l.shown.value }.background(Color.Black.copy(alpha = 0.32f)).tap { Nav.back() })
    BoxWithConstraints(Modifier.fillMaxSize().statusBarsPadding().padding(top = 24.dp), Alignment.BottomCenter) {
      val h = maxHeight
      Column(Modifier.widthIn(max = 640.dp).fillMaxWidth().let { m -> l.height?.let { m.height(h * it) } ?: m.heightIn(max = h * 0.9f) }
        .onSizeChanged { tall = maxOf(it.height, 1) }.graphicsLayer { translationY = (1 - l.shown.value) * size.height }
        .clip(RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp)).background(cs.card).block()
        .navigationBarsPadding().imePadding()) {
        Box(Modifier.fillMaxWidth().height(32.dp).pointerInput(l) {
          detectVerticalDragGestures(onDragEnd = { if (l.shown.value < 0.75f) Nav.back() else scope.launch { l.shown.animateTo(1f, tween(160)) } }) { _, d ->
            scope.launch { l.shown.snapTo((l.shown.value - d / tall).coerceIn(0f, 1f)) }
          }
        }, Alignment.Center) { Box(Modifier.size(32.dp, 4.dp).background(cs.soft.copy(alpha = 0.6f), CircleShape)) }
        l.content()
      }
    }
  }
}

@Composable
private fun BoxScope.ToastPill() {
  val t = Toast.text ?: return
  val a = remember { Animatable(0f) }
  LaunchedEffect(t) { a.snapTo(1f); delay(2500); a.animateTo(0f, tween(300)); Toast.text = null }
  Box(Modifier.align(Alignment.BottomCenter).navigationBarsPadding().padding(24.dp, 0.dp, 24.dp, 84.dp).graphicsLayer { alpha = a.value }.background(cs.ink, RoundedCornerShape(14.dp)).padding(16.dp, 10.dp)) { T(tr(t.first), 14f, color = cs.bg, lines = 8) }
}
