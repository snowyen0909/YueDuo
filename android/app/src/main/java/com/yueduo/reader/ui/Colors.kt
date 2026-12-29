package com.yueduo.reader.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.horizontalDrag
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.unit.dp
import com.yueduo.reader.AppState
import com.yueduo.reader.core.*
import kotlin.math.abs

val Color.hex get() = "#%06X".format(argb and 0xFFFFFF)
/** 色相、飽和、明度 */
val Color.hsl: Triple<Float, Float, Float>
  get() {
    val mx = maxOf(red, green, blue)
    val mn = minOf(red, green, blue)
    val d = mx - mn
    val l = (mx + mn) / 2
    if (d == 0f) return Triple(0f, 0f, l)
    val h = if (mx == red) (green - blue) / d + (if (green < blue) 6 else 0) else if (mx == green) (blue - red) / d + 2 else (red - green) / d + 4
    return Triple(h * 60, d / (1 - abs(2 * l - 1)), l)
  }
private fun wheel(h: Float, c: Float, m: Float): Color {
  val k = h % 360 / 60
  val x = c * (1 - abs(k % 2 - 1))
  val (r, g, b) = if (k < 1) Triple(c, x, 0f) else if (k < 2) Triple(x, c, 0f) else if (k < 3) Triple(0f, c, x) else if (k < 4) Triple(0f, x, c) else if (k < 5) Triple(x, 0f, c) else Triple(c, 0f, x)
  return Color((r + m).coerceIn(0f, 1f), (g + m).coerceIn(0f, 1f), (b + m).coerceIn(0f, 1f))
}
fun hsl(h: Float, s: Float, l: Float): Color { val c = (1 - abs(2 * l - 1)) * s; return wheel(h, c, l - c / 2) }
private fun hsv(h: Float, s: Float, v: Float) = wheel(h, v * s, v - v * s)

private val swatches = listOf(0xF7F8FA, 0xFFFFFF, 0xF3EEE5, 0xFFF6F7, 0xF4F6F2, 0xEEF3FA, 0xFDF6E3, 0xE8E4DA, 0x15181E, 0x2B2B2B, 0x3C3A36, 0x1F2A44, 0x0E1014, 0x1C1A17, 0x26302B, 0x4A4458,
  0x2F6FED, 0x0A84FF, 0x2E7D5B, 0x34A853, 0xDC5A7A, 0xE0457B, 0x6E56CF, 0xAF52DE, 0xB5452F, 0xE07A5F, 0xF29D38, 0xC9A227, 0x00A6A6, 0x5B8C85, 0x8D6E63, 0x607D8B).map { Color(0xFF000000 or it.toLong()) }

@OptIn(ExperimentalLayoutApi::class)
fun pickColor(start: Color, title: String, done: (Color) -> Unit) = Sheet.show {
  var h by remember { mutableFloatStateOf(start.hsl.first) }
  var s by remember { mutableFloatStateOf(0f) }
  var v by remember { mutableFloatStateOf(0f) }
  var text by remember { mutableStateOf("") }
  fun set(c: Color, t: Boolean = true) { val m = maxOf(c.red, c.green, c.blue); h = c.hsl.first; v = m; s = if (m == 0f) 0f else (m - minOf(c.red, c.green, c.blue)) / m; if (t) text = c.hex }
  remember { set(start) }
  val c = hsv(h, s, v)
  @Composable fun Bar(t: String, x: Float, max: Float, l: List<Color>, f: (Float) -> Unit) = Row(verticalAlignment = Alignment.CenterVertically) {
    T(t, 13f, modifier = Modifier.width(44.dp))
    BoxWithConstraints(Modifier.weight(1f).height(32.dp).pointerInput(Unit) {
      fun at(p: Float) { f(((p - 11.dp.toPx()) / (size.width - 22.dp.toPx())).coerceIn(0f, 1f) * max); text = hsv(h, s, v).hex }
      awaitEachGesture { val d = awaitFirstDown(); d.consume(); at(d.position.x); horizontalDrag(d.id) { it.consume(); at(it.position.x) } }
    }, Alignment.CenterStart) {
      Box(Modifier.fillMaxWidth().height(14.dp).background(Brush.horizontalGradient(l), CircleShape))
      Box(Modifier.offset((maxWidth - 22.dp) * (x / max)).size(22.dp).shadow(2.dp, CircleShape).background(Color.White, CircleShape))
    }
  }
  Column(Modifier.padding(20.dp, 0.dp, 20.dp, 16.dp), Arrangement.spacedBy(14.dp)) {
    Row(horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
      Box(Modifier.size(52.dp).background(c, RoundedCornerShape(14.dp)).border(1.dp, cs.line, RoundedCornerShape(14.dp)))
      T(title, 16f, 700, modifier = Modifier.weight(1f))
      Box(Modifier.width(116.dp).background(cs.deep, RoundedCornerShape(12.dp)).padding(12.dp, 9.dp)) { TextArea(text, "#", mono = true) { t -> text = t; t.removePrefix("#").takeIf { it.length == 6 }?.toLongOrNull(16)?.let { set(Color(0xFF000000 or it), false) } } }
    }
    FlowRow(Modifier, Arrangement.spacedBy(10.dp), Arrangement.spacedBy(10.dp)) { for (x in swatches) Box(Modifier.size(34.dp).background(x, CircleShape).border(if (x.hex == c.hex) 2.5.dp else 1.dp, if (x.hex == c.hex) cs.accent else cs.line, CircleShape).tap { set(x) }) }
    Bar("色相", h, 360f, (0..6).map { hsv(it * 60f % 360, 1f, 1f) }) { h = minOf(it, 359.9f) }
    Bar("飽和", s, 1f, listOf(hsv(h, 0f, v), hsv(h, 1f, v))) { s = it }
    Bar("亮度", v, 1f, listOf(Color.Black, hsv(h, s, 1f))) { v = it }
    YDButton("確定", modifier = Modifier.fillMaxWidth()) { Nav.close { done(c) } }
  }
}

// MARK: 自訂配色

private val rows = listOf(Triple("accent", "主色", "按鈕、進度條、選取狀態"), Triple("bg", "背景", "整個畫面的底色"), Triple("card", "卡片", "書籍卡片、設定群組"), Triple("ink", "文字", "標題與內文"), Triple("nav", "下方導覽列", "最下面那排膠囊"), Triple("hero", "繼續閱讀卡片", "書架最上方的大卡片"))
private fun seed(p: Palette) = mapOf<String, Any?>("accent" to p.day.accent.argb, "bg" to p.day.bg.argb, "card" to p.day.card.argb, "ink" to p.day.ink.argb)
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun PaletteEditor() {
  var m by remember { mutableStateOf(Prefs.map("customPalette").ifEmpty { seed(Palette.base) }) }
  var night by remember { mutableStateOf(false) }
  fun key(k: String) = if (night) "n" + k.replaceFirstChar { it.uppercase() } else k
  val p = Palette.custom(m)
  @Composable fun Dot(c: Color, s: Int) = Box(Modifier.size(s.dp).background(c, CircleShape).border(1.dp, cs.line, CircleShape))
  @Composable fun RowScope.Preview(n: Boolean) {
    val s = if (n) p.night else p.day
    val on = n == night
    Column(Modifier.weight(1f).height(190.dp).background(s.bg, RoundedCornerShape(18.dp)).border(if (on) 2.5.dp else 1.dp, if (on) cs.accent else cs.line, RoundedCornerShape(18.dp)).tap { night = n }.padding(12.dp)) {
      T(if (n) "夜間" else "日間", 10f, 700, s.soft)
      T("今天讀點什麼？", 13f, 800, s.ink, Modifier.padding(top = 4.dp), lines = 1)
      Row(Modifier.padding(top = 8.dp).fillMaxWidth().background(s.card, RoundedCornerShape(10.dp)).padding(8.dp), Arrangement.spacedBy(8.dp)) {
        Box(Modifier.size(22.dp, 30.dp).background(s.deep, RoundedCornerShape(3.dp)))
        Column(verticalArrangement = Arrangement.spacedBy(5.dp)) { Box(Modifier.size(54.dp, 7.dp).background(s.ink, CircleShape)); Box(Modifier.size(34.dp, 5.dp).background(s.soft, CircleShape)); Box(Modifier.size(44.dp, 3.dp).background(s.accent, CircleShape)) }
      }
      Spacer(Modifier.weight(1f))
      Box(Modifier.fillMaxWidth().height(22.dp).background(s.accent, CircleShape), Alignment.Center) { T("開始閱讀", 10f, 700, s.accent.on) }
      Box(Modifier.padding(top = 8.dp).fillMaxWidth().height(20.dp).background(s.nav ?: s.ink, CircleShape))
    }
  }
  Page("自訂配色", actions = { YDButton("套用", height = 38) { Prefs.merge(mapOf("customPalette" to m, "useCustomPalette" to true)); Nav.pop() }; Spacer(Modifier.width(8.dp)) }) {
    ListPage {
      Row(Modifier.padding(16.dp, 8.dp), Arrangement.spacedBy(12.dp)) { Preview(false); Preview(true) }
      Segmented(listOf(false to "日間", true to "夜間"), night, Modifier.padding(16.dp, 4.dp, 16.dp, 12.dp), listOf("light_mode_outlined", "dark_mode_outlined")) { night = it }
      val s = if (night) p.night else p.day
      GroupCard(*rows.map { (k, n, hint) -> @Composable {
        val c = when (k) { "accent" -> s.accent; "bg" -> s.bg; "card" -> s.card; "nav" -> s.nav ?: s.ink; "hero" -> s.hero ?: s.ink; else -> s.ink }
        val free = k == "nav" || k == "hero"
        val auto = m[key(k)] == null
        Row(Modifier.fillMaxWidth().press { pickColor(c, (if (night) "夜間" else "日間") + n) { x -> m = m + (key(k) to x.argb) } }.heightIn(min = 60.dp).padding(18.dp, 9.dp), Arrangement.spacedBy(16.dp), Alignment.CenterVertically) {
          Dot(c, 32)
          Column(Modifier.weight(1f), Arrangement.spacedBy(3.dp)) { T(n, 16f, 600); T(if (auto && (free || night)) "自動" else hint, 12f, color = cs.soft, lines = 1) }
          T(c.hex, 13f, color = cs.soft)
          if ((night || free) && !auto) IconButton("restart_alt", "改回自動", 20f) { m = m - key(k) } else Icon("chevron_right", color = cs.soft)
        }
      } }.toTypedArray())
      SectionTitle("從範本開始")
      FlowRow(Modifier.padding(horizontal = 16.dp), Arrangement.spacedBy(8.dp), Arrangement.spacedBy(8.dp)) {
        for (x in Palette.samples) Row(Modifier.clip(RoundedCornerShape(10.dp)).background(cs.card).border(1.dp, cs.line, RoundedCornerShape(10.dp)).tap { m = seed(x) }.height(34.dp).padding(horizontal = 12.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) { Dot(x.day.accent, 16); T(x.name, 14f, 500) }
      }
    }
  }
}

/** 閱讀頁日間、夜間各自的自訂背景與文字顏色，有預覽 */
fun readerColors(start: Boolean) {
  fun keys(n: Boolean) = if (n) "readerNightCustomBg" to "readerNightCustomFg" else "readerCustomBg" to "readerCustomFg"
  /** 第一次用：從目前的配色開始改 */
  fun prepare(n: Boolean) { val k = keys(n); if (Prefs.value(k.first) == null) { val t = ReaderTheme.of(if (n) ReaderTheme.nightId else ReaderTheme.dayId); Prefs.merge(mapOf(k.first to t.bg.argb, k.second to t.fg.argb)) } }
  fun use(n: Boolean) { prepare(n); ReaderTheme.pick(if (n) ReaderTheme.NIGHT else ReaderTheme.DAY, n) }
  /** 切到圖片時，有圖就馬上套用 */
  fun turn(p: Boolean, n: Boolean) { if (!p) use(n) else if (Backdrop.look(n) != null) ReaderTheme.pick(ReaderTheme.image(n), n) }
  val first = (if (start) ReaderTheme.nightId else ReaderTheme.dayId) >= ReaderTheme.IMAGE_DAY
  if (!first) use(start)
  Sheet.show {
    AppState.tick
    var photo by remember { mutableStateOf(first) }
    var night by remember { mutableStateOf(start) }
    val t = ReaderTheme.of(if (night) ReaderTheme.NIGHT else ReaderTheme.DAY)
    val k = keys(night)
    @Composable fun One(n: String, key: String, c: Color) = Row(Modifier.fillMaxWidth().press { pickColor(c, n) { Prefs.set(key, it.argb); use(night) } }.height(56.dp), Arrangement.spacedBy(16.dp), Alignment.CenterVertically) {
      Box(Modifier.size(30.dp).background(c, CircleShape).border(1.dp, cs.line, CircleShape)); T(n, 16f, modifier = Modifier.weight(1f)); T(c.hex, 14f, color = cs.soft); Icon("chevron_right", color = cs.soft)
    }
    Column(Modifier.padding(16.dp, 0.dp, 16.dp, 12.dp), Arrangement.spacedBy(12.dp)) {
      Segmented(listOf(false to "日間自訂", true to "夜間自訂"), night, icons = listOf("light_mode_outlined", "dark_mode_outlined")) { if (!photo) prepare(it); night = it }
      Segmented(listOf(false to "純色", true to "圖片"), photo, icons = listOf("palette_outlined", "photo_library_outlined")) { photo = it; turn(it, night) }
      if (photo) { BackdropEditor(night); return@Column }
      Box(Modifier.fillMaxWidth().background(t.bg, RoundedCornerShape(16.dp)).padding(16.dp)) { T("　　天色漸暗，街燈一盞一盞亮起來。他翻開書，紙頁發出細微的聲響。", 17f, color = t.fg, lineHeight = 1.7f) }
      Column { One("背景顏色", k.first, t.bg); One("文字顏色", k.second, t.fg) }
    }
  }
}
