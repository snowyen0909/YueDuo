package com.yueduo.reader.play

import android.content.ClipData
import android.content.ClipboardManager
import android.content.pm.ActivityInfo
import android.view.TextureView
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.grid.*
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import com.yueduo.reader.App
import com.yueduo.reader.AppState
import com.yueduo.reader.MainActivity
import com.yueduo.reader.core.*
import com.yueduo.reader.manga.chapterSheet
import com.yueduo.reader.manga.toggleShelf
import com.yueduo.reader.ui.*
import kotlinx.coroutines.delay
import kotlin.math.abs

fun clockText(s: Double): String { val n = abs(s).toInt(); val h = n / 3600; return (if (s < 0) "-" else "") + (if (h > 0) "$h:" else "") + "%02d:%02d".format(n / 60 % 60, n % 60) }
internal fun speedText(s: Float) = if (s % 1 == 0f) "%.1f".format(s) else "$s"

/** 離開、背景、返回鍵：聽書和影片共用 */
@Composable
private fun host(book: Book): Pair<MediaModel, () -> Unit> {
  val layer = LocalLayer.current
  val act = LocalContext.current as MainActivity
  val m = remember { if (book.type == 1) AudioHub.open(book) else MediaModel(book) }
  fun leave() { AudioHub.leave(m); Nav.close { askAddToShelf(m.book) } }
  layer?.back = ::leave
  DisposableEffect(Unit) { act.onStopHook = { m.background() }; onDispose { act.onStopHook = null; AudioHub.leave(m) } }
  return m to ::leave
}
@Composable
private fun Bar(m: MediaModel, leave: () -> Unit) {
  AppState.tick
  val b = m.book
  val on = AppState.books.any { it.id == b.id }
  Row(Modifier.statusBarsPadding().displayCutoutPadding().height(56.dp).padding(horizontal = 6.dp), verticalAlignment = Alignment.CenterVertically) {
    IconButton("arrow_back_ios_new", "返回", 20f) { leave() }
    T(b.name, 20f, 800, lines = 1, modifier = Modifier.weight(1f).padding(start = 4.dp))
    if (m.video) IconButton("phone_iphone", "短劇模式") { m.shorts(true) }
    if (!m.web) {
      IconButton(if (on) "library_add_check" else "library_add_outlined", if (on) "移出書架" else "加入書架", color = if (on) cs.accent else cs.ink) { toggleShelf(b) }
      IconButton("swap_horiz", "換源") { changeSource(b, m::change) }
    }
    if (!m.video) IconButton("receipt_long_outlined", "聽書紀錄") { showDetail(m) }
  }
}
internal fun showDetail(m: MediaModel) {
  val t = m.detail
  Dialog.show("詳細資訊", listOf(Dialog.Action("複製") { App.me.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("", t)); Toast.show("已複製") }, Dialog.Action("關閉", true))) { T(t, 12f, lineHeight = 1.5f) }
}

// MARK: 有聲書

@Composable
fun AudioScreen(book: Book) {
  val (m, leave) = host(book)
  val i = m.index
  val n = m.chapters.size
  var drag by remember { mutableStateOf<Double?>(null) }
  Column(Modifier.fillMaxSize().background(cs.bg).navigationBarsPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
    Bar(m, leave)
    Column(Modifier.weight(1f).verticalScroll(rememberScrollState()), horizontalAlignment = Alignment.CenterHorizontally) {
      BookCover(m.book, 180.dp, Modifier.padding(vertical = 24.dp), 16.dp, false)
      T(m.chapters.getOrNull(i)?.title ?: m.book.durChapterTitle, 22f, 700, align = TextAlign.Center, lines = 2, modifier = Modifier.padding(horizontal = 32.dp))
      T(m.book.author, 14f, color = cs.soft, modifier = Modifier.padding(top = 4.dp))
      m.error?.let { e ->
        T(e, 14f, color = cs.error, align = TextAlign.Center, modifier = Modifier.padding(24.dp, 16.dp, 24.dp, 4.dp))
        YDButton("詳細資訊", ButtonKind.TEXT, icon = "info_outline") { showDetail(m) }
      }
      m.download?.let { d -> Column(Modifier.padding(32.dp, 12.dp), Arrangement.spacedBy(6.dp), Alignment.CenterHorizontally) { ThinProgress(d); T("改為下載後播放 ${(d * 100).toInt()}%", 12f, color = cs.soft) } }
    }
    Column(Modifier.widthIn(max = 560.dp).padding(horizontal = 24.dp)) {
      YDSlider(drag ?: m.position, 0.0..maxOf(m.duration, 1.0), Modifier.fillMaxWidth().alpha(if (m.duration > 0) 1f else 0.4f), end = { drag?.let(m::to); drag = null }) { if (m.duration > 0) drag = it }
      Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween) { T(clockText(drag ?: m.position), 14f); T(if (m.duration > 0) clockText(m.duration) else "--:--", 14f) }
    }
    Row(Modifier.widthIn(max = 560.dp).padding(12.dp, 8.dp, 12.dp, 0.dp), verticalAlignment = Alignment.CenterVertically) {
      @Composable fun RowScope.Big(icon: String, t: String, on: Boolean = true, f: () -> Unit) = Box(Modifier.weight(1f), Alignment.Center) { IconButton(icon, t, 32f, enabled = on, width = 52.dp, tap = f) }
      Big("skip_previous_rounded", "上一章", i > 0) { m.play(i - 1) }
      Big("replay_10", "倒退 10 秒") { m.skip(-10) }
      if (m.loading) Box(Modifier.size(76.dp), Alignment.Center) { Spinner() } else Box(Modifier.size(76.dp).clip(CircleShape).background(cs.accent).press { m.toggle() }.semantics { contentDescription = tr(if (m.playing) "暫停" else "播放") }, Alignment.Center) { Icon(if (m.playing) "pause_rounded" else "play_arrow_rounded", 44f, cs.accent.on) }
      Big("forward_30", "前進 30 秒") { m.skip(30) }
      Big("skip_next_rounded", "下一章", i + 1 < n) { m.play(i + 1) }
    }
    Row(Modifier.padding(vertical = 12.dp), Arrangement.spacedBy(2.dp)) {
      val l = listOf(0.75f, 1f, 1.25f, 1.5f, 2f)
      YDButton("${speedText(m.speed)}x", ButtonKind.TEXT, icon = "speed") { m.rate(l[(l.indexOf(m.speed) + 1) % l.size]) }
      AppState.tick
      val b = Prefs.num("mediaBoost")
      YDButton(if (b > 1) Loudness.label(b) else "放大音量", ButtonKind.TEXT, icon = "volume_up_outlined") { Sheet.pick(Loudness.steps.map { null to if (it <= 1) "不放大" else Loudness.label(it) }, Loudness.steps.indexOf(b)) { m.boost(Loudness.steps[it]) } }
      var now by remember { mutableLongStateOf(0) }
      LaunchedEffect(m.sleepAt) { while (m.sleepAt != null) { now = System.currentTimeMillis(); delay(1000) } }
      YDButton(m.sleepAt?.let { clockText(maxOf(it - maxOf(now, 1), 0).let { d -> if (now == 0L) 0.0 else d / 1000.0 }) } ?: if (m.sleepAtEnd) "播完" else "定時", ButtonKind.TEXT, icon = "timer_outlined") { sleepSheet("播完這一集", m.sleepAt, m.sleepAtEnd, m::sleep) }
      YDButton("章節", ButtonKind.TEXT, icon = "format_list_bulleted") { chapterSheet(m.chapters, i) { m.play(it) } }
    }
  }
}

// MARK: 影片

@Composable
fun VideoScreen(book: Book) {
  val (m, leave) = host(book)
  val act = LocalContext.current as MainActivity
  val i = m.index
  val l = m.chapters
  val view = LocalView.current
  DisposableEffect(m.playing) { view.keepScreenOn = m.playing; onDispose { view.keepScreenOn = false } }
  if (m.short) return ShortScreen(m, leave) { openFull(m, act) }
  BoxWithConstraints(Modifier.fillMaxSize().background(cs.bg)) {
    val high = minOf(maxWidth * 9 / 16, maxHeight * 0.45f)
    Column(Modifier.fillMaxSize()) {
      Bar(m, leave)
      Box(Modifier.fillMaxWidth().height(high).background(Color.Black)) { if (!m.full) VideoPanel(m, false) { openFull(m, act) } }
      Row(Modifier.padding(16.dp, 14.dp, 8.dp, 4.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f), Arrangement.spacedBy(2.dp)) { T(l.getOrNull(i)?.title ?: "", 17f, 600, lines = 2); T(m.book.originName + if (m.web) "" else "・共 ${l.size} 集", 13f, color = cs.soft, lines = 1) }
        SpeedButton(m, cs.ink)
        IconButton("skip_next", "下一集", enabled = i + 1 < l.size) { m.play(i + 1) }
      }
      if (m.web) return@Column
      Box(Modifier.padding(vertical = 8.dp)) { Line() }
      T("選集", 14f, 600, cs.soft, Modifier.padding(16.dp, 0.dp, 16.dp, 8.dp))
      val st = rememberLazyGridState()
      LaunchedEffect(l.size) { if (l.isNotEmpty()) st.scrollToItem(maxOf(i - 6, 0)) }
      LazyVerticalGrid(GridCells.Adaptive(84.dp), Modifier.weight(1f), st, contentPadding = PaddingValues(16.dp, 0.dp, 16.dp, 24.dp + WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        items(l.size) { k ->
          val on = k == i
          Box(Modifier.fillMaxWidth().height(44.dp).clip(RoundedCornerShape(10.dp)).background(if (on) cs.tint else cs.deep).press(!on) { m.play(k) }.padding(horizontal = 6.dp), Alignment.Center) { T(l[k].title, 13f, if (on) 600 else 400, if (on) cs.accent else null, lines = 1) }
        }
      }
    }
  }
}
private fun openFull(m: MediaModel, act: MainActivity) {
  m.full = true
  act.requestedOrientation = if (m.aspect < 1) ActivityInfo.SCREEN_ORIENTATION_SENSOR_PORTRAIT else ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
  Nav.push({ m.full = false }) {
    val layer = LocalLayer.current
    fun close() { act.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED; Nav.close() }
    layer?.back = ::close
    DisposableEffect(Unit) { act.fullscreen(true); onDispose { act.fullscreen(false); act.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED } }
    Box(Modifier.fillMaxSize().background(Color.Black)) { VideoPanel(m, true, ::close) }
  }
}
private val speeds = listOf(0.5f, 0.75f, 1f, 1.25f, 1.5f, 2f, 3f)
@Composable
private fun SpeedButton(m: MediaModel, color: Color) = Row(Modifier.tap { Sheet.pick(speeds.map { null to "${speedText(it)}x" }, speeds.indexOf(m.speed)) { m.rate(speeds[it]) } }.padding(8.dp), Arrangement.spacedBy(4.dp), Alignment.CenterVertically) { Icon("speed", 20f, color); T("${speedText(m.speed)}x", 14f, color = color) }

@Composable
private fun Picture(m: MediaModel, fit: Int) {
  BoxWithConstraints(Modifier.fillMaxSize().clipToBounds(), Alignment.Center) {
    val box = maxWidth / maxHeight
    val a = m.aspect
    val size = if (fit == 2) Modifier.fillMaxSize() else if ((a > box) == (fit == 0)) Modifier.requiredSize(maxWidth, maxWidth / a) else Modifier.requiredSize(maxHeight * a, maxHeight)
    key(m.player) { val p = m.player; AndroidView({ TextureView(it).also(p::setVideoTextureView) }, size, onRelease = { p.clearVideoTextureView(it) }) }
  }
}

/** 畫面、手勢、控制列；一般與全螢幕共用 */
@Composable
private fun VideoPanel(m: MediaModel, full: Boolean, toggleFull: () -> Unit) {
  val w = Color.White
  var controls by remember { mutableStateOf(true) }
  var locked by remember { mutableStateOf(false) }
  var drawer by remember { mutableStateOf(false) }
  var fit by remember { mutableIntStateOf(0) }
  var hint by remember { mutableStateOf<String?>(null) }
  /** 左右拖曳要去的時間 */
  var target by remember { mutableStateOf<Double?>(null) }
  var from by remember { mutableDoubleStateOf(0.0) }
  var fast by remember { mutableStateOf(false) }
  var slide by remember { mutableStateOf<Double?>(null) }
  /** 每次操作加一，四秒沒動就收起控制列 */
  var touch by remember { mutableIntStateOf(0) }
  LaunchedEffect(touch, m.playing) { delay(4000); if (m.playing && !drawer && slide == null) controls = false }
  LaunchedEffect(hint) { if (hint != null) { delay(1400); hint = null } }
  fun say(s: String) { hint = s; touch++ }
  val fits = listOf("原始比例", "鋪滿畫面", "拉伸填滿")
  val ok = !locked && !drawer && m.duration > 0
  Box(Modifier.fillMaxSize().background(Color.Black).clipToBounds()) {
    Picture(m, fit)
    // 左右拖曳調進度、按住兩倍速、點一下收放控制列、點兩下暫停
    Box(Modifier.fillMaxSize().pointerInput(ok) {
      if (ok) detectHorizontalDragGestures({ from = m.position; target = from }, { target?.let(m::to); target = null; touch++ }, { target = null }) { c, d ->
        c.consume()
        target = ((target ?: from) + d / maxOf(size.width, 200) * (m.duration * 0.12).coerceIn(60.0, 180.0)).coerceIn(0.0, m.duration)
      }
    }.pointerInput(ok, locked) {
      detectTapGestures(onDoubleTap = { if (!locked) m.toggle() }, onLongPress = { if (ok && m.playing) { fast = true; m.hold(true) } }, onPress = { tryAwaitRelease(); if (fast) { fast = false; m.hold(false) } }) { if (drawer) drawer = false else controls = !controls; touch++ }
    })
    if (m.loading || m.buffering) Box(Modifier.align(Alignment.Center)) { Spinner(color = w) }
    m.error?.let { e ->
      if (!m.loading) Column(Modifier.align(Alignment.Center).padding(20.dp), Arrangement.spacedBy(10.dp), Alignment.CenterHorizontally) {
        T(e, 13f, color = w.copy(alpha = 0.7f), align = TextAlign.Center)
        Row { YDButton("重試", ButtonKind.TEXT) { m.play(m.index, true) }; YDButton("詳細資訊", ButtonKind.TEXT) { showDetail(m) } }
      }
    }
    @Composable fun Bubble(s: String, modifier: Modifier = Modifier) = Box(modifier.background(Color.Black.copy(alpha = 0.87f), CircleShape).padding(14.dp, 7.dp)) { T(s, 13f, 600, w) }
    if (fast) Bubble("2.0x 倍速播放中", Modifier.align(Alignment.TopCenter).padding(12.dp))
    val t = target
    if (t != null) Column(Modifier.align(Alignment.Center).background(Color.Black.copy(alpha = 0.87f), RoundedCornerShape(14.dp)).padding(18.dp, 10.dp), horizontalAlignment = Alignment.CenterHorizontally) { T("${clockText(t)} / ${clockText(m.duration)}", 18f, 700, w); T((if (t >= from) "+" else "") + clockText(t - from), 13f, color = w.copy(alpha = 0.8f)) }
    else hint?.let { if (!fast) Bubble(it, Modifier.align(Alignment.Center)) }

    if (controls && m.error == null) {
      if (locked) Box(Modifier.align(Alignment.CenterStart).padding(16.dp).background(Color.Black.copy(alpha = 0.54f), CircleShape)) { IconButton("lock_outline", "解除鎖定", color = w) { locked = false; touch++ } } else {
        if (full) Row(Modifier.align(Alignment.TopCenter).fillMaxWidth().background(Brush.verticalGradient(listOf(Color.Black.copy(alpha = 0.87f), Color.Transparent))).displayCutoutPadding().padding(8.dp, 4.dp), verticalAlignment = Alignment.CenterVertically) {
          IconButton("close", "退出全螢幕", 26f, w) { toggleFull() }
          T("${m.book.name} · ${m.chapters.getOrNull(m.index)?.title ?: ""}", 16f, 600, w, Modifier.weight(1f), lines = 1)
          IconButton("aspect_ratio_outlined", fits[fit], color = w) { fit = (fit + 1) % 3; say(fits[fit]) }
          IconButton("lock_open_outlined", "鎖定螢幕", color = w) { locked = true; touch++ }
          if (m.chapters.size > 1) IconButton("video_library_outlined", "選集", color = w) { drawer = !drawer }
        }
        Column(Modifier.align(Alignment.BottomCenter).fillMaxWidth().background(Brush.verticalGradient(listOf(Color.Transparent, Color.Black.copy(alpha = 0.87f)))).let { if (full) it.displayCutoutPadding() else it }.padding(if (full) 16.dp else 4.dp, 10.dp, if (full) 16.dp else 4.dp, 0.dp)) {
          val p = target ?: slide ?: m.position
          Row(Modifier.padding(horizontal = 8.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
            T(clockText(p), 12f, color = w)
            YDSlider(p, 0.0..maxOf(m.duration, 1.0), Modifier.weight(1f), end = { slide?.let(m::to); slide = null; touch++ }) { slide = it }
            T(clockText(m.duration), 12f, color = w)
          }
          Row(verticalAlignment = Alignment.CenterVertically) {
            IconButton(if (m.playing) "pause_rounded" else "play_arrow_rounded", if (m.playing) "暫停" else "播放", 28f, w) { m.toggle(); touch++ }
            IconButton("replay_10", "快退 10 秒", 22f, w) { m.skip(-10); say("快退 10 秒") }
            IconButton("forward_10", "快進 10 秒", 22f, w) { m.skip(10); say("快進 10 秒") }
            if (full && m.index + 1 < m.chapters.size) IconButton("skip_next", "下一集", color = w) { m.play(m.index + 1) }
            Spacer(Modifier.weight(1f))
            SpeedButton(m, w)
            IconButton(if (full) "fullscreen_exit" else "fullscreen", if (full) "退出全螢幕" else "全螢幕", color = w) { toggleFull() }
          }
        }
      }
    }
    if (drawer) Column(Modifier.align(Alignment.CenterEnd).fillMaxHeight().width(300.dp).background(Color.Black.copy(alpha = 0.9f)).block()) {
      Row(verticalAlignment = Alignment.CenterVertically) { T("選集", 16f, 700, w, Modifier.weight(1f).padding(start = 16.dp)); IconButton("close", "關閉", 20f, w.copy(alpha = 0.7f)) { drawer = false } }
      LazyColumn(Modifier.fillMaxSize(), rememberLazyListState(maxOf(m.index - 2, 0)), PaddingValues(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        items(m.chapters.size) { k ->
          val on = k == m.index
          Box(Modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp)).background(w.copy(alpha = if (on) 0.24f else 0.1f)).tap { if (!on) { drawer = false; m.play(k) } }.padding(12.dp, 10.dp)) { T(m.chapters[k].title, 13f, if (on) 700 else 400, w.copy(alpha = if (on) 1f else 0.7f), lines = 1) }
        }
      }
    }
  }
}
