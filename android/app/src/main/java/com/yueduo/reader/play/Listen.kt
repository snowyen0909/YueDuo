package com.yueduo.reader.play

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.yueduo.reader.AppState
import com.yueduo.reader.core.*
import com.yueduo.reader.manga.chapterSheet
import com.yueduo.reader.reader.openBook
import com.yueduo.reader.ui.*
import kotlinx.coroutines.delay

// MARK: 高亮外觀

object SpeakStyle {
  val colors = listOf(0L to "跟隨紙色", 0xFF2563EB to "靛藍", 0xFFB45309 to "琥珀", 0xFF0F766E to "松綠", 0xFFBE123C to "胭脂", 0xFF7C3AED to "紫藤")
  val kind get() = Prefs.string("ttsHighlightStyle").ifEmpty { "text" }
  val value get() = (Prefs.value("ttsHighlightColor") as? Number)?.toLong() ?: 0
  fun color(c: CS) = if (value == 0L) c.accent else Color(value)
  val summary get() = if (kind == "off") "關閉" else (if (kind == "box") "底色塊" else "文字變色") + " · " + (colors.firstOrNull { it.first == value }?.second ?: "自訂")
}
@OptIn(ExperimentalLayoutApi::class)
fun highlightSheet() = Sheet.show {
  AppState.tick
  Column(Modifier.fillMaxWidth().heightIn(min = 210.dp).padding(20.dp, 0.dp, 20.dp, 20.dp), Arrangement.spacedBy(14.dp)) {
    T("朗讀高亮", 18f, 700)
    Segmented(listOf("text" to "文字變色", "box" to "底色塊", "off" to "關閉"), SpeakStyle.kind) { Prefs.set("ttsHighlightStyle", it) }
    if (SpeakStyle.kind != "off") {
      T("高亮顏色", 13f, color = cs.soft)
      FlowRow(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        for ((v, n) in SpeakStyle.colors) {
          val on = SpeakStyle.value == v
          val r = RoundedCornerShape(10.dp)
          Row(Modifier.height(34.dp).background(if (on) cs.ink else cs.card, r).border(1.dp, if (on) cs.ink else cs.line, r).tap { Prefs.set("ttsHighlightColor", v) }.padding(horizontal = 12.dp), Arrangement.spacedBy(6.dp), Alignment.CenterVertically) { Box(Modifier.size(16.dp).background(if (v == 0L) cs.accent else Color(v), CircleShape)); T(n, 14f, 500, if (on) cs.bg else cs.ink) }
        }
      }
    }
  }
}
/** 設定頁與聽書面板共用的「文字變色 · 靛藍」 */
@Composable
fun HighlightSummary() { AppState.tick; Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) { Box(Modifier.size(10.dp).background(SpeakStyle.color(cs), CircleShape)); T(SpeakStyle.summary, 13f, color = cs.soft, lines = 1); Icon("chevron_right", 18f, cs.soft) } }

// MARK: 定時

fun sleepSheet() = sleepSheet("唸完這一章", ReadAloud.sleepAt, ReadAloud.sleepAtChapterEnd, ReadAloud::sleep)
fun sleepSheet(last: String, at: Long?, atEnd: Boolean, set: (Int?, Boolean) -> Unit) {
  val l = listOf<Triple<String, Int?, Boolean>>(Triple("不開啟", null, false), Triple("15 分鐘", 15, false), Triple("30 分鐘", 30, false), Triple("45 分鐘", 45, false), Triple("60 分鐘", 60, false), Triple("90 分鐘", 90, false), Triple(last, null, true))
  Sheet.show {
    Column(Modifier.verticalScroll(rememberScrollState()).padding(bottom = 8.dp), horizontalAlignment = Alignment.CenterHorizontally) {
      T("定時關閉", 17f, 700, modifier = Modifier.padding(bottom = 8.dp))
      for ((t, n, end) in l) { val on = if (end) atEnd else n == null && at == null && !atEnd; ListRow(t, trailing = { if (on) Icon("check") }) { Nav.close { set(n, end) } } }
    }
  }
}

// MARK: 朗讀頁

object ListenPage { fun open(fromReader: Boolean) = Nav.push { Page(fromReader) } }

@Composable
private fun Page(fromReader: Boolean) {
  val a = ReadAloud
  val layer = LocalLayer.current
  LaunchedEffect(a.active) { if (!a.active && layer?.closing == false) Nav.close() }
  AppState.tick
  val act = androidx.compose.ui.platform.LocalContext.current as? com.yueduo.reader.MainActivity
  val day = !cs.dark
  DisposableEffect(Unit) {
    // 深色底：狀態列圖示換成淺色，離開時換回來
    fun light(on: Boolean) { act?.window?.let { androidx.core.view.WindowCompat.getInsetsController(it, it.decorView).run { isAppearanceLightStatusBars = on; isAppearanceLightNavigationBars = on } } }
    light(false)
    onDispose { light(day) }
  }
  val b = a.book ?: Book()
  val fg = Color.White
  val dim = fg.copy(alpha = 0.62f)
  val base = Color(0xFF2B3544)
  fun text() { if (fromReader) Nav.close() else Nav.close { a.book?.let(::openBook) } }
  BoxWithConstraints(Modifier.fillMaxSize().background(base).clip(RoundedCornerShape(0.dp)), Alignment.TopCenter) {
    // 把封面縮到很小再放大，效果像模糊，但不用每一格都重算
    var tiny by remember(b.id, b.coverUrl) { mutableStateOf<android.graphics.Bitmap?>(null) }
    LaunchedEffect(b.id, b.coverUrl) { tiny = Covers.load(b)?.let { c -> kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.Default) { android.graphics.Bitmap.createScaledBitmap(android.graphics.Bitmap.createScaledBitmap(c, 48, 66, true), 6, 8, true) } } }
    tiny?.let { Image(it.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop, filterQuality = FilterQuality.High) }
    Box(Modifier.fillMaxSize().background(Brush.verticalGradient(listOf(Color.Black.copy(alpha = 0.45f), base.copy(alpha = 0.82f), Color(0xFF1C232E)))))
    val w = minOf(maxWidth * 0.52f, maxHeight * 0.3f, 260.dp).coerceAtLeast(120.dp)
    Column(Modifier.fillMaxSize().widthIn(max = 560.dp).systemBarsPadding().displayCutoutPadding().padding(bottom = 16.dp), horizontalAlignment = Alignment.CenterHorizontally) {
      Row(Modifier.padding(horizontal = 6.dp)) { IconButton("keyboard_arrow_down", "收起", 30f, fg) { Nav.close() }; Spacer(Modifier.weight(1f)); IconButton("tune", "聽書設定", color = fg) { listenSheet(true, ::text) } }
      Column(Modifier.fillMaxWidth().padding(horizontal = 24.dp), Arrangement.spacedBy(4.dp)) { T(a.title, 21f, 700, fg, lines = 2); T(b.name, 14f, color = dim, lines = 1) }
      Spacer(Modifier.weight(1f))
      BookCover(b, w, Modifier.shadow(20.dp, RoundedCornerShape(14.dp)), 14.dp, false)
      Box(Modifier.fillMaxWidth().padding(32.dp, 16.dp, 32.dp, 0.dp).height(74.dp), Alignment.Center) { T(if (a.loading) "載入下一章…" else a.sentence.trim(), 15f, color = fg.copy(alpha = 0.85f), align = TextAlign.Center, lines = 3, lineHeight = 1.5f) }
      Spacer(Modifier.weight(1f))
      Row(Modifier.padding(horizontal = 28.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
        val p = a.progress.toFloat()
        Canvas(Modifier.weight(1f).height(3.dp).clip(CircleShape)) { drawRect(fg.copy(alpha = 0.18f)); drawRect(fg, size = size.copy(width = size.width * p)) }
        T("${a.chapter + 1}/${a.chapters.size} ${tr("章")}", 12f, color = dim)
      }
      Row(Modifier.padding(8.dp, 18.dp, 8.dp, 0.dp)) {
        @Composable fun RowScope.Act(i: String, t: String, on: Boolean = false, f: () -> Unit) = Column(Modifier.weight(1f).tap(f).padding(vertical = 6.dp), Arrangement.spacedBy(6.dp), Alignment.CenterHorizontally) { val c = Color(0xFF7CB8FF); Icon(i, 25f, if (on) c else fg.copy(alpha = 0.88f)); T(t, 12f, color = if (on) c else dim, lines = 1) }
        var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
        LaunchedEffect(a.sleepAt) { while (a.sleepAt != null) { now = System.currentTimeMillis(); delay(1000) } }
        val left = a.sleepAt?.let { maxOf((it - now) / 1000, 0) }
        Act("timer_outlined", if (a.sleepAtChapterEnd) "本章結束" else left?.let { "%d:%02d".format(it / 60, it % 60) } ?: "定時", left != null || a.sleepAtChapterEnd) { sleepSheet() }
        Act("speed", "%.1f×".format(rate())) { listenSheet(true, ::text) }
        Act("format_list_bulleted", "章節") { chapterSheet(a.chapters, a.chapter, a::jump) }
        Act("article_outlined", "原文") { text() }
      }
      Row(Modifier.padding(top = 22.dp), Arrangement.spacedBy(32.dp), Alignment.CenterVertically) {
        IconButton("skip_previous_rounded", "上一章", 34f, fg, a.chapter > 0) { a.previous() }
        Box(Modifier.size(78.dp).border(2.dp, fg.copy(alpha = 0.5f), CircleShape).tap { a.toggle() }.semantics { contentDescription = tr(if (a.paused) "繼續" else "暫停") }, Alignment.Center) { if (a.loading) Spinner(74.dp, 2.dp, fg); Icon(if (a.paused) "play_arrow_rounded" else "pause_rounded", 40f, fg) }
        IconButton("skip_next_rounded", "下一章", 34f, fg, a.chapter + 1 < a.chapters.size) { a.next() }
      }
      Row(Modifier.padding(top = 22.dp).clip(CircleShape).background(fg.copy(alpha = 0.12f)).tap { voicePicker() }.padding(16.dp, 10.dp), Arrangement.spacedBy(6.dp), Alignment.CenterVertically) { T(Voice.name(Voice.current), 13.5f, 500, fg.copy(alpha = 0.9f), lines = 1); Icon("swap_horiz", 18f, fg.copy(alpha = 0.72f)) }
      a.error?.let { if (a.paused) T(it, 12f, color = Color(0xFFFFB4A9), align = TextAlign.Center, lines = 3, modifier = Modifier.padding(24.dp, 10.dp, 24.dp, 0.dp)) }
    }
  }
}
private fun rate() = (Prefs.num("ttsRate") / 0.5).coerceIn(0.8, 3.0)
fun setRate(x: Double) = Prefs.set("ttsRate", (x * 0.5).coerceIn(0.2, 1.5))

// MARK: 迷你播放器

@Composable
fun MiniPlayer(modifier: Modifier = Modifier, fromReader: Boolean = false) {
  val m = AudioHub.model
  if (m != null) return Capsuled(modifier, m.book, !m.playing && !m.loading, if (m.loading || m.duration <= 0) 0.25f else (m.position / m.duration).toFloat().coerceAtMost(1f), "播放", m::toggle, AudioHub::stop) { Nav.push { AudioScreen(m.book) } }
  val a = ReadAloud
  val b = a.book ?: return
  if (a.active) Capsuled(modifier, b, a.paused, if (a.loading) 0.25f else a.progress.toFloat(), "朗讀", a::toggle, a::stop) { ListenPage.open(fromReader) }
}
/** 左下角有膠囊時，捲到底要能把最後一排推到它上面 */
val capsuleSpace get() = if (AudioHub.model != null || ReadAloud.active) 64.dp else 0.dp
/** 封面、播放／暫停加進度圈、關閉；點其他地方回到完整的頁面 */
@Composable
private fun Capsuled(modifier: Modifier, b: Book, paused: Boolean, p: Float, word: String, toggle: () -> Unit, stop: () -> Unit, open: () -> Unit) {
  val fg = Color.White
  Box(modifier.height(62.dp).width(170.dp)) {
    Row(Modifier.align(Alignment.BottomStart).shadow(4.dp, CircleShape).fillMaxWidth().height(52.dp).background(Color(0xEE2A2D33), CircleShape).tap(open), verticalAlignment = Alignment.CenterVertically) {
      Spacer(Modifier.width(64.dp))
      Box(Modifier.size(44.dp, 48.dp).tap(toggle).semantics { contentDescription = tr((if (paused) "繼續" else "暫停") + word) }, Alignment.Center) {
        Canvas(Modifier.size(36.dp)) { val s = Stroke(2.2.dp.toPx(), cap = StrokeCap.Round); drawCircle(fg.copy(alpha = 0.2f), style = s); drawArc(fg, -90f, 360 * p, false, style = s) }
        Icon(if (paused) "play_arrow" else "pause", 22f, fg)
      }
      IconButton("close", "停止$word", 20f, fg.copy(alpha = 0.7f)) { stop() }
    }
    BookCover(b, 42.dp, Modifier.align(Alignment.BottomStart).padding(start = 10.dp, bottom = 6.dp).tap(open).requiredSize(42.dp, 58.dp), 4.dp, false)
  }
}

// MARK: 聽書面板

fun listenSheet(inPage: Boolean = false, text: () -> Unit = {}) = Sheet.show {
  AppState.tick
  val a = ReadAloud
  val id = Voice.current
  val follow = Prefs.bool("ttsVolumeFollowSystem")
  Column(Modifier.verticalScroll(rememberScrollState()).padding(18.dp, 0.dp, 18.dp, 16.dp)) {
    Row(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
      T("聽書", 20f, 700, modifier = Modifier.weight(1f))
      if (a.active) { IconButton(if (a.paused) "play_arrow_rounded" else "pause_rounded", if (a.paused) "繼續" else "暫停") { a.toggle() }; IconButton("stop_circle_outlined", "停止朗讀") { Nav.close { a.stop() } } }
      val on = a.sleepAt != null || a.sleepAtChapterEnd
      Box(Modifier.size(36.dp).background(if (on) cs.tint else cs.deep, CircleShape).tap { sleepSheet() }.semantics { contentDescription = tr("定時關閉") }, Alignment.Center) { Icon("timer_outlined", 20f, if (on) cs.accent else cs.soft) }
    }
    Row(Modifier.padding(top = 12.dp).fillMaxWidth().background(cs.deep, RoundedCornerShape(16.dp)).tap { voicePicker() }.padding(12.dp, 11.dp), Arrangement.spacedBy(11.dp), Alignment.CenterVertically) {
      Box(Modifier.size(38.dp).background(cs.card, RoundedCornerShape(10.dp)), Alignment.Center) { Icon("graphic_eq", 20f, cs.accent) }
      Column(Modifier.weight(1f), Arrangement.spacedBy(2.dp)) { T(Voice.name(id), 15f, 700, lines = 1); T(Voice.origin(id), 12f, color = cs.soft, lines = 1) }
      Row(Modifier.height(32.dp).background(cs.card, CircleShape).tap { VoicePreview.play(id) }.padding(horizontal = 10.dp), Arrangement.spacedBy(2.dp), Alignment.CenterVertically) { Icon("play_arrow_rounded", 16f); T("試聽", 12.5f, 600) }
      Icon("chevron_right", 17f, cs.soft)
    }
    var sp by remember { mutableStateOf<Double?>(null) }
    val v = sp ?: rate()
    Row(Modifier.padding(top = 16.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) { T("速度", 14f, 600); T("%.1f×".format(v), 18f, 800); Tag("不變調"); Spacer(Modifier.weight(1f)); if (a.remaining > 0) T("本章約剩 ${a.remaining} 分鐘", 12.5f, color = cs.soft) }
    YDSlider(v, 0.8..3.0, Modifier.fillMaxWidth().padding(top = 4.dp), 0.1, { sp?.let { setRate(it); a.applyRate() }; sp = null }) { sp = it }
    Row(Modifier.fillMaxWidth().padding(horizontal = 2.dp), Arrangement.SpaceBetween) { for (x in listOf(0.8, 1.0, 1.5, 2.0, 2.5, 3.0)) { val on = kotlin.math.abs(v - x) < 0.06; T("%.1f".format(x), 11.5f, if (on) 700 else 400, if (on) cs.ink else cs.soft, Modifier.tap { setRate(x); a.applyRate() }.padding(4.dp)) } }
    Row(Modifier.padding(top = 8.dp), Arrangement.spacedBy(6.dp), Alignment.CenterVertically) {
      T("音量", 14f, 600, modifier = Modifier.weight(1f))
      T("跟隨系統", 13f, color = cs.soft)
      Box(Modifier.scale(0.8f)) { YDSwitch(follow) { Prefs.merge(if (it) mapOf("ttsVolumeFollowSystem" to true, "ttsVolume" to 1.0) else mapOf("ttsVolumeFollowSystem" to false)); if (it) a.applyRate() } }
    }
    var vol by remember { mutableStateOf<Double?>(null) }
    val u = vol ?: if (follow) 1.0 else Prefs.num("ttsVolume")
    Row(Modifier.fillMaxWidth().height(42.dp).background(cs.deep, CircleShape).padding(horizontal = 12.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
      Icon(if (follow) "volume_mute_outlined" else if (u <= 0.01) "volume_off_outlined" else "volume_up_outlined", 19f, cs.soft)
      YDSlider(u, 0.0..1.0, Modifier.weight(1f).alpha(if (follow) 0.45f else 1f), end = { vol?.let { Prefs.set("ttsVolume", it); a.applyRate() }; vol = null }) { if (!follow) vol = it }
    }
    Row(Modifier.padding(top = 10.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
      T("放大音量", 14f, 600, modifier = Modifier.weight(1f))
      for (x in Loudness.steps) Chip(Loudness.label(x), kotlin.math.abs(Prefs.num("ttsBoost") - x) < 0.01) { Prefs.set("ttsBoost", x); a.applyBoost() }
    }
    Row(Modifier.padding(top = 8.dp).fillMaxWidth().tap { highlightSheet() }.padding(4.dp, 12.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) { Icon("edit_outlined", 19f); T("朗讀高亮", 14.5f, 600, modifier = Modifier.weight(1f)); HighlightSummary() }
    val one = Prefs.bool("ttsSentenceMode")
    val mix = Prefs.bool("ttsMixWithOthers")
    @Composable fun RowScope.Card(i: String, t: String, s: String, on: Boolean = false, f: () -> Unit) {
      val r = RoundedCornerShape(14.dp)
      Row(Modifier.weight(1f).background(if (on) cs.accent.copy(alpha = 0.13f) else cs.deep, r).border(1.dp, if (on) cs.accent.copy(alpha = 0.32f) else Color.Transparent, r).tap(f).padding(13.dp, 11.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) { Icon(i, 21f, if (on) cs.accent else cs.ink); Column { T(t, 14f, 600, if (on) cs.accent else cs.ink, lines = 1); T(s, 12f, color = cs.soft, lines = 1) } }
    }
    Row(Modifier.padding(top = 6.dp), Arrangement.spacedBy(10.dp)) {
      Card("arrow_downward_rounded", "逐句模式", if (one) "每句唸完暫停" else "關", one) { Prefs.set("ttsSentenceMode", !one) }
      Card(if (mix) "music_note" else "music_off_outlined", "背景混音", if (mix) "與音樂同播中" else "關", mix) { Prefs.set("ttsMixWithOthers", !mix); a.applyMix() }
    }
    if (a.active) Row(Modifier.padding(top = 10.dp)) { if (inPage) Card("article_outlined", "看原文", "返回閱讀頁") { Nav.close(text) } else Card("visibility_off_outlined", "只聽", "隱藏原文") { Nav.close { ListenPage.open(true) } } }
  }
}
