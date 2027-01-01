package com.yueduo.reader.play

import android.view.TextureView
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChange
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import com.yueduo.reader.AppState
import com.yueduo.reader.MainActivity
import com.yueduo.reader.core.*
import com.yueduo.reader.manga.toggleShelf
import com.yueduo.reader.ui.*
import kotlinx.coroutines.launch
import kotlin.math.abs

private val W = Color.White

/** 短劇模式：整個螢幕播，上下滑換集，選集從下面拉出來 */
@Composable
fun ShortScreen(m: MediaModel, leave: () -> Unit, full: () -> Unit) {
  val act = LocalContext.current as MainActivity
  val scope = rememberCoroutineScope()
  DisposableEffect(Unit) { act.fullscreen(true); onDispose { act.fullscreen(false) } }
  val drag = remember { Animatable(0f) }
  /** 左右拖曳要去的時間 */
  var target by remember { mutableStateOf<Double?>(null) }
  var fast by remember { mutableStateOf(false) }
  BoxWithConstraints(Modifier.fillMaxSize().background(Color.Black).clipToBounds()) {
    val high = constraints.maxHeight.toFloat()
    val wide = constraints.maxWidth.toFloat()
    val i = m.index
    for (k in listOf(i - 1, i, i + 1)) if (k == i || k in m.chapters.indices) key(k) {
      Box(Modifier.fillMaxSize().graphicsLayer { // 留一點點在畫面裡，下一集的畫面才會先畫好
        translationY = (k - m.index) * (high - 1) + drag.value }.background(Color.Black).clipToBounds(), Alignment.Center) {
        val d = if (k == i) m.deck else m.ahead?.takeIf { it.index == k }?.deck ?: m.behind?.takeIf { it.index == k }?.deck
        if (d == null) BookCover(m.book, 120.dp, Modifier.alpha(0.5f), 10.dp, false) else if (!m.full) key(d) { Screen(d, if (k == i) m.aspect else d.player.videoSize.let { if (it.height > 0) it.width.toFloat() / it.height else m.aspect }) }
      }
    }
    fun jump(n: Int) { scope.launch { drag.snapTo(drag.value + (n - m.index) * (high - 1)); m.play(n); drag.animateTo(0f, tween(260, easing = easeOut)) } }
    // 上下換集、左右調進度、點一下暫停、按住兩倍速
    Box(Modifier.fillMaxSize().pointerInput(high, wide) {
      awaitEachGesture {
        val down = awaitFirstDown()
        var x = 0f
        var y = 0f
        val v = VelocityTracker()
        val slop = viewConfiguration.touchSlop
        /** 1 放開、2 拖曳；等太久是長按 */
        val how = withTimeoutOrNull(400) {
          while (true) {
            val c = awaitPointerEvent().changes.firstOrNull { it.id == down.id } ?: return@withTimeoutOrNull 1
            v.addPosition(c.uptimeMillis, c.position)
            x += c.positionChange().x
            y += c.positionChange().y
            if (!c.pressed) return@withTimeoutOrNull 1
            if (abs(x) > slop || abs(y) > slop) return@withTimeoutOrNull 2
          }
          @Suppress("UNREACHABLE_CODE") 0
        }
        if (how == 1) { m.toggle(); return@awaitEachGesture }
        if (how == null) {
          if (m.duration > 0 && m.playing) { fast = true; m.hold(true) }
          while (awaitPointerEvent().changes.any { it.pressed }) {}
          if (fast) { fast = false; m.hold(false) }
          return@awaitEachGesture
        }
        val up = abs(y) > abs(x)
        val from = m.position
        if (!up && m.duration <= 0) { while (awaitPointerEvent().changes.any { it.pressed }) {}; return@awaitEachGesture }
        x = 0f
        y = 0f
        while (true) {
          val c = awaitPointerEvent().changes.firstOrNull { it.id == down.id } ?: break
          v.addPosition(c.uptimeMillis, c.position)
          x += c.positionChange().x
          y += c.positionChange().y
          c.consume()
          if (!c.pressed) break
          if (up) { val edge = if (y > 0) m.index == 0 else m.index + 1 >= m.chapters.size; val to = if (edge) y * 0.25f else y; scope.launch { drag.snapTo(to) } }
          else target = (from + x / maxOf(wide, 200f) * (m.duration * 0.5).coerceIn(40.0, 120.0)).coerceIn(0.0, m.duration)
        }
        if (up) {
          val p = y + v.calculateVelocity().y * 0.15f
          val go = if (p < -high * 0.28f) 1 else if (p > high * 0.28f) -1 else 0
          if (go != 0 && m.index + go in m.chapters.indices) jump(m.index + go) else { if (go == 1) Toast.show("已經是最後一集"); scope.launch { drag.animateTo(0f, tween(220, easing = easeOut)) } }
        } else target?.let(m::to)
        target = null
      }
    })
    if (m.loading || m.buffering) Box(Modifier.align(Alignment.Center)) { Spinner(color = W) }
    val e = m.error
    if (e != null && !m.loading) Column(Modifier.align(Alignment.Center).padding(40.dp), Arrangement.spacedBy(10.dp), Alignment.CenterHorizontally) { T(e, 13f, color = W.copy(alpha = 0.75f), align = TextAlign.Center); Row { YDButton("重試", ButtonKind.TEXT) { m.play(m.index, true) }; YDButton("詳細資訊", ButtonKind.TEXT) { showDetail(m) } } }
    else if (!m.playing && !m.loading && !m.buffering) Box(Modifier.align(Alignment.Center)) { Icon("play_arrow_rounded", 72f, W.copy(alpha = 0.75f)) }
    @Composable fun Bubble(s: String, mod: Modifier) = Box(mod.background(Color.Black.copy(alpha = 0.7f), RoundedCornerShape(20.dp)).padding(16.dp, 8.dp)) { T(s, 14f, 600, W) }
    if (fast) Bubble("2.0x 倍速播放中", Modifier.align(Alignment.TopCenter).padding(top = 110.dp))
    target?.let { Bubble("${clockText(it)} / ${clockText(m.duration)}", Modifier.align(Alignment.Center)) }
    Chrome(m, leave, full, target) { target = it }
  }
}
@Composable
private fun Screen(d: MediaModel.Deck, aspect: Float) = BoxWithConstraints(Modifier.fillMaxSize().clipToBounds(), Alignment.Center) {
  // 直式鋪滿，橫式整個放進去
  val size = if ((aspect > maxWidth / maxHeight) == (aspect >= 1)) Modifier.requiredSize(maxWidth, maxWidth / aspect) else Modifier.requiredSize(maxHeight * aspect, maxHeight)
  AndroidView({ TextureView(it).also(d.player::setVideoTextureView) }, size, onRelease = { d.player.clearVideoTextureView(it) })
}

@Composable
private fun BoxScope.Chrome(m: MediaModel, leave: () -> Unit, full: () -> Unit, target: Double?, aim: (Double?) -> Unit) {
  AppState.tick
  val b = m.book
  val on = AppState.books.any { it.id == b.id }
  val l = m.chapters
  var more by remember { mutableStateOf(false) }
  Row(Modifier.align(Alignment.TopCenter).fillMaxWidth().statusBarsPadding().displayCutoutPadding().padding(horizontal = 6.dp), verticalAlignment = Alignment.CenterVertically) {
    IconButton("arrow_back_ios_new", "返回", 20f, W) { leave() }
    T(l.getOrNull(m.index)?.title ?: "", 16f, 600, W, Modifier.weight(1f), lines = 1)
    IconButton("more_vert", "更多", color = W) { val a = listOf("一般播放頁", "詳細資訊") + if (m.web) emptyList() else listOf("換源"); Sheet.pick(a.map { null to it }) { when (it) { 0 -> m.shorts(false); 1 -> showDetail(m); else -> changeSource(b, m::change) } } }
  }
  Column(Modifier.align(Alignment.BottomCenter).fillMaxWidth().background(Brush.verticalGradient(listOf(Color.Transparent, Color.Black.copy(alpha = 0.6f)))).navigationBarsPadding().padding(top = 40.dp, bottom = 14.dp)) {
    Row(Modifier.padding(16.dp, 0.dp, 16.dp, 10.dp), Arrangement.spacedBy(12.dp), Alignment.Bottom) {
      Column(Modifier.weight(1f), Arrangement.spacedBy(6.dp)) {
        T(b.name, 16f, 700, W, lines = 2)
        if (b.intro.isNotBlank()) T(b.intro.trim(), 13f, color = W.copy(alpha = 0.8f), modifier = Modifier.tap { more = !more }, lines = if (more) 9 else 2, lineHeight = 1.5f)
      }
      @Composable fun Side(i: String, t: String, c: Color = W, f: () -> Unit) = Column(Modifier.width(52.dp).tap(f), Arrangement.spacedBy(3.dp), Alignment.CenterHorizontally) { Icon(i, 30f, c); T(t, 11.5f, color = W, lines = 1) }
      Column(verticalArrangement = Arrangement.spacedBy(18.dp)) {
        if (!m.web) Side(if (on) "star" else "star_border", if (on) "已追" else "追劇", if (on) Color(0xFFF2C46D) else W) { toggleShelf(b) }
        val s = listOf(0.75f, 1f, 1.25f, 1.5f, 2f, 3f)
        Side("speed", if (m.speed == 1f) "倍速" else "${speedText(m.speed)}x") { Sheet.pick(s.map { null to "${speedText(it)}x" }, s.indexOf(m.speed)) { m.rate(s[it]) } }
        if (!m.portrait) Side("fullscreen", "全螢幕", f = full)
      }
    }
    Box(Modifier.padding(horizontal = 10.dp).alpha(if (m.duration > 0) 1f else 0.4f)) { YDSlider(target ?: m.position, 0.0..maxOf(m.duration, 1.0), Modifier.fillMaxWidth(), end = { target?.let(m::to); aim(null) }) { if (m.duration > 0) aim(it) } }
    if (l.size > 1) Row(Modifier.padding(16.dp, 4.dp, 16.dp, 0.dp).fillMaxWidth().height(44.dp).clip(RoundedCornerShape(12.dp)).background(W.copy(alpha = 0.14f)).press { episodes(m) }.padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) { T("選集・共 ${l.size} 集", 14f, 600, W, Modifier.weight(1f)); Icon("expand_less", 22f, W) }
  }
}
/** 選集：數字格子，30 集一組 */
fun episodes(m: MediaModel) = Sheet.show(0.62f) {
  val l = m.chapters
  val parts = (l.size + 29) / 30
  var part by remember { mutableIntStateOf(m.index / 30) }
  Row(Modifier.padding(16.dp, 0.dp, 16.dp, 10.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) { BookCover(m.book, 40.dp, anchor = false); Column(Modifier.weight(1f), Arrangement.spacedBy(3.dp)) { T(m.book.name, 16f, 700, lines = 1); T("共 ${l.size} 集", 12.5f, color = cs.soft) } }
  if (parts > 1) ChipRow(Modifier.padding(bottom = 10.dp)) { for (p in 0 until parts) Chip("${p * 30 + 1}–${minOf(p * 30 + 30, l.size)}", p == part) { part = p } }
  LazyVerticalGrid(GridCells.Fixed(6), Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp, 0.dp, 16.dp, 20.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
    items(minOf(30, l.size - part * 30)) { n ->
      val i = part * 30 + n
      val on = i == m.index
      Box(Modifier.fillMaxWidth().height(48.dp).clip(RoundedCornerShape(10.dp)).background(if (on) cs.tint else cs.deep).press(label = l[i].title) { Nav.close { if (!on) m.play(i) } }, Alignment.Center) { T("${i + 1}", 15f, if (on) 700 else 500, if (on) cs.accent else cs.ink) }
    }
  }
}
