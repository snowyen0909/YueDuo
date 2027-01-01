package com.yueduo.reader.reader

import android.app.Activity
import android.view.KeyEvent
import android.view.WindowManager
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import com.yueduo.reader.AppState
import com.yueduo.reader.MainActivity
import com.yueduo.reader.core.*
import com.yueduo.reader.manga.PdfMode
import com.yueduo.reader.play.ListenPage
import com.yueduo.reader.play.MiniPlayer
import com.yueduo.reader.ui.*

/** 打開書：檔案不在的先請使用者重選 */
fun openBook(b: Book) {
  if (ChapterStore.missing(b)) { Toast.show("重新選這本書的檔案，會接回原本的進度"); AppState.pickBooks(); return }
  // 聚合書源的聽書、漫畫、短劇，以前可能被存成小說
  val k = BookKind.of(b, AppState.source(b.origin))
  val n = if (k == b.type) b else b.copy(type = k).also(AppState::updateType)
  if (k == 0) Nav.open(n) else Nav.push { BookScreen(n) { null } }
}
/** 小說、漫畫、聽書、影片共用的入口；漫畫書源送來文字時自動換成小說閱讀器 */
@Composable
fun BookScreen(b: Book, from: () -> Rect?) {
  var novel by remember { mutableStateOf<Book?>(null) }
  val n = novel
  when {
    n != null -> ReaderScreen(n, from)
    b.isPdf -> {
      var now by remember { mutableStateOf(b) }
      AppState.tick
      val manga = PdfMode.manga(b)
      // 換模式時接著同一頁
      val at = remember(manga) { AppState.books.firstOrNull { it.id == b.id && it.lastReadTime > now.lastReadTime } ?: now }
      if (manga) com.yueduo.reader.manga.MangaScreen(at) {} else com.yueduo.reader.manga.PdfScreen(at) { now = it }
    }
    b.type == 1 -> com.yueduo.reader.play.AudioScreen(b)
    b.type == 4 -> com.yueduo.reader.play.VideoScreen(b)
    b.type == 2 -> com.yueduo.reader.manga.MangaScreen(b) { AppState.updateType(it); novel = it }
    else -> ReaderScreen(b, from)
  }
}

/** 小說閱讀頁：內容＋浮動選單，版面同 iOS 版 */
@Composable
fun ReaderScreen(book: Book, from: () -> Rect?) {
  val layer = LocalLayer.current
  val ctx = LocalContext.current
  val density = LocalDensity.current.density
  val appDark = cs.dark
  val m = remember { ReaderModel(book, appDark, density).also { it.covered = { Nav.covered(layer) } } }
  val view = remember { ReaderView(ctx, m) }
  LaunchedEffect(appDark) { m.appearance(appDark) }
  fun leave() { m.menu = false; m.close(); Nav.close { askAddToShelf(m.book) } }
  layer?.back = { if (!view.clear()) { if (m.menu) m.menu = false else leave() } }

  // 全螢幕、螢幕不熄滅、亮度；離開時都還原
  val act = ctx as MainActivity
  val top = !Nav.layers.any { it.kind == Layer.Kind.PAGE && !it.closing && Nav.layers.indexOf(it) > Nav.layers.indexOf(layer) } && layer?.closing != true
  DisposableEffect(top) {
    if (top) { act.fullscreen(true); act.keys = view::key }
    onDispose { act.fullscreen(false); act.keys = null }
  }
  DisposableEffect(Unit) { act.onStopHook = { m.flush() }; onDispose { act.onStopHook = null; m.close() } }
  AppState.tick
  val bright = (Prefs.value("readerBrightness") as? Number)?.toFloat()
  LaunchedEffect(bright, top) { act.brightness(if (top) bright else null) }

  val p = layer?.shown?.value ?: 1f
  val start = remember { from() }
  // 闔上時書架可能重新排過，要重問一次封面在哪
  val rect = remember(layer?.closing) { if (layer?.closing == true) from() ?: start else start }
  Box(Modifier.fillMaxSize()) {
    Box(Modifier.fillMaxSize().graphicsLayer {
      if (p < 1f) {
        val r = rect
        if (r == null) alpha = p else {
          transformOrigin = TransformOrigin(0f, 0f)
          scaleX = (r.width + (size.width - r.width) * p) / size.width
          scaleY = (r.height + (size.height - r.height) * p) / size.height
          translationX = r.left * (1 - p)
          translationY = r.top * (1 - p)
        }
      }
    }.background(m.theme.bg)) {
      AndroidView({ view }, Modifier.fillMaxSize())
      (m.fatal ?: m.failure)?.let { f ->
        Box(Modifier.fillMaxSize().background(m.theme.bg).tap { m.menu = !m.menu }, Alignment.Center) {
          EmptyHint("cloud_off_outlined", if (m.fatal == null) "這章載入失敗" else "打不開這本書", f, m.theme.fg) {
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
              if (m.check != null) YDButton("去驗證") { m.verify() } else if (m.fatal == null) YDButton("重試") { m.retry() } else if (m.book.isLocal) YDButton("返回") { leave() } else YDButton("重試") { m.begin() }
              if (!m.book.isLocal) YDButton("換源", ButtonKind.OUTLINE) { changeSource(m.book, m::changeSource) }
            }
          }
        }
      }
      if (Prefs.bool("eyeCare")) Box(Modifier.fillMaxSize().background(Color(0x2EFF9A3C)))
    }
    if (p < 1f && rect != null) {
      // 封面沿著書脊翻開
      val w = with(LocalDensity.current) { rect.width.toDp() }
      Box(Modifier.graphicsLayer {
        transformOrigin = TransformOrigin(0f, 0f)
        translationX = rect.left * (1 - p)
        translationY = rect.top * (1 - p)
        val full = act.window.decorView
        scaleX = (rect.width + (full.width - rect.width) * p) / rect.width
        scaleY = (rect.height + (full.height - rect.height) * p) / rect.height
        rotationY = -112f * minOf(p * 1.15f, 1f)
        cameraDistance = 14 * density
        alpha = if (p > 0.8f) (1 - p) / 0.2f else 1f
      }) { BookCover(m.book, w, anchor = false) }
    }
    if (m.busy || m.chapters.isEmpty() && m.fatal == null && p >= 1f && !m.book.isLocal) Box(Modifier.fillMaxSize(), Alignment.Center) { Spinner(color = m.theme.fg.copy(alpha = 0.5f)) }
    if (!m.menu && p >= 1f) Box(Modifier.fillMaxSize().navigationBarsPadding().padding(14.dp, 0.dp, 14.dp, 30.dp)) {
      MiniPlayer(Modifier.align(Alignment.BottomStart), true)
      // 自己翻走時，問要回去還是從這裡唸
      if (m.speaking && m.detached) Row(Modifier.align(Alignment.BottomEnd).padding(bottom = 64.dp), Arrangement.spacedBy(8.dp)) {
        @Composable fun Pill(t: String, f: () -> Unit) = Box(Modifier.background(cs.ink.copy(alpha = 0.88f), CircleShape).tap(f).padding(14.dp, 8.dp)) { T(t, 13f, color = cs.bg) }
        Pill("回到朗讀處") { m.reattach() }
        Pill("從本頁讀") { m.speak() }
      }
    }
    m.transStep?.let { s -> if (!m.menu) Row(Modifier.align(Alignment.TopCenter).displayCutoutPadding().padding(top = 10.dp).background(cs.card.copy(alpha = 0.95f), CircleShape).padding(12.dp, 7.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) { Spinner(14.dp, 2.dp); T(tr("翻譯中") + if (s.second > 1) " ${s.first + 1}/${s.second}" else "", 12.5f) } }
    if (m.auto && !m.menu) Box(Modifier.align(Alignment.BottomCenter).padding(bottom = 40.dp)) { AutoPill(m) }
    Menu(m, ::leave)
  }
}

private class TopItem(val key: String, val name: String, val icon: String)
private val topButtons = listOf(TopItem("shelf", "加入書架", "library_add_outlined"), TopItem("bookmark", "書籤", "bookmark_add_outlined"), TopItem("download", "下載", "download_outlined"), TopItem("source", "換源", "swap_horiz"), TopItem("refresh", "重新載入", "refresh"))
private fun shownButtons() = Prefs.list("readerTopButtons")?.map { Json.text(it) } ?: topButtons.map { it.key }
@Composable
private fun TopButton(m: ReaderModel, k: String) {
  val b = m.book
  @Composable fun Small(i: String, t: String, on: Boolean = false, f: () -> Unit) = IconButton(i, t, color = if (on) cs.accent else cs.ink, width = 40.dp, tap = f)
  if (b.isLocal && k != "bookmark") return
  when (k) {
    "shelf" -> {
      val on = AppState.books.any { it.id == b.id }
      Small(if (on) "library_add_check" else "library_add_outlined", if (on) "移出書架" else "加入書架", on) {
        if (on) Dialog.confirm("把《${b.name}》移出書架？", "閱讀進度會一起刪除。", "移出", true) { AppState.remove(listOf(b)) } else { AppState.add(b.copy(lastReadTime = System.currentTimeMillis())); Toast.show("已加入書架") }
      }
    }
    "bookmark" -> (m.mark != null).let { on -> Small(if (on) "bookmark" else "bookmark_add_outlined", if (on) "移除這頁的書籤" else "加書籤", on) { m.toggleMark() } }
    "download" -> Small("download_outlined", "下載章節", Downloader.progress[b.id] != null) { downloadSheet(b, m.chapters, m.current.chapter) {} }
    "source" -> Small("swap_horiz", "換源") { changeSource(b, m::changeSource) }
    else -> Small("refresh", "重新載入本章") { m.reload() }
  }
}

@Composable
private fun BoxScope.Menu(m: ReaderModel, leave: () -> Unit) {
  val a by animateFloatAsState(if (m.menu) 1f else 0f, tween(220, easing = easeOut), label = "")
  LaunchedEffect(m.menu) { if (!m.menu) m.panel = false }
  if (a <= 0f) return
  var seek by remember { mutableStateOf<Int?>(null) }
  val i = seek ?: m.current.chapter
  Column(Modifier.fillMaxSize().displayCutoutPadding().padding(12.dp, 8.dp, 12.dp, 12.dp)) {
    val top = RoundedCornerShape(22.dp)
    Row(Modifier.graphicsLayer { translationY = -(1 - a) * 200 * density }.shadow(8.dp, top).clip(top).background(cs.card).block().fillMaxWidth().height(60.dp).padding(horizontal = 6.dp), verticalAlignment = Alignment.CenterVertically) {
      IconButton("arrow_back_ios_new", "返回", 20f) { leave() }
      Column(Modifier.weight(1f), Arrangement.spacedBy(2.dp)) {
        T(m.book.name, 14f, 700, lines = 1)
        T(m.title(i).let { if (it.isEmpty()) "" else "$it · " } + m.book.originName, 12f, color = cs.soft, lines = 1)
      }
      AppState.tick
      if (seek == null && m.patched(i)) Box(Modifier.padding(end = 2.dp).height(28.dp).clip(RoundedCornerShape(8.dp)).background(if (m.original) cs.deep else cs.tint).tap { m.toggleOriginal() }.padding(horizontal = 8.dp), Alignment.Center) { T(if (m.original) "原版" else "替換版", 11.5f, 600, if (m.original) cs.soft else cs.accent) }
      if (m.foreign || m.translate) Box(Modifier.padding(end = 2.dp).height(28.dp).clip(RoundedCornerShape(8.dp)).background(if (m.translate) cs.tint else cs.deep).tap { if (m.translate) transSheet(m) else m.setTranslation(true) }.padding(horizontal = 8.dp), Alignment.Center) { T("翻譯", 11.5f, 600, if (m.translate) cs.accent else cs.soft) }
      for (b in topButtons) if (b.key in shownButtons()) TopButton(m, b.key)
    }
    Spacer(Modifier.weight(1f))
    if (Prefs.bool("readerCompanion") && !m.panel && m.chapters.isNotEmpty()) Box(Modifier.align(Alignment.End).padding(end = 6.dp, bottom = 12.dp).graphicsLayer { translationX = (1 - a) * 120 * density }.shadow(7.dp, CircleShape).background(cs.card, CircleShape).press(label = "多閱") { showCompanion(Companion.Span(m.book, AppState.source(m.book.origin), m.chapters, m.current.chapter, m.readSoFar)) }.padding(5.dp)) { Duoyue(46.dp) }
    val low = RoundedCornerShape(26.dp)
    Column(Modifier.align(Alignment.CenterHorizontally).graphicsLayer { translationY = (1 - a) * 620 * density }.widthIn(max = 620.dp).shadow(10.dp, low).clip(low).background(cs.card).block().padding(8.dp, 8.dp, 8.dp, 4.dp)) {
      if (m.panel) Panel(m) else Row(Modifier.height(48.dp), Arrangement.spacedBy(4.dp), Alignment.CenterVertically) {
        val n = m.chapters.size
        YDButton("上一章", ButtonKind.TEXT, height = 40, enabled = m.current.chapter > 0) { m.open(m.current.chapter - 1) }
        YDSlider(i.toDouble(), 0.0..maxOf(n - 1, 0).toDouble(), Modifier.weight(1f), 1.0, { seek?.let { if (it != m.current.chapter) m.open(it) }; seek = null }) { seek = it.toInt() }
        YDButton("下一章", ButtonKind.TEXT, height = 40, enabled = m.current.chapter + 1 < n) { m.open(m.current.chapter + 1) }
      }
      Row {
        Tool("format_list_bulleted", "目錄") { toc(m) }
        Tool(if (m.speaking) "graphic_eq" else "headphones_outlined", if (m.speaking) "朗讀頁" else "朗讀", m.speaking) { if (m.speaking) { m.menu = false; ListenPage.open(true) } else m.speak() }
        Tool(if (m.dark) "light_mode_outlined" else "dark_mode_outlined", if (m.dark) "日間" else "夜間") { m.toggleNight() }
        Tool("text_fields", "設定", m.panel) { m.panel = !m.panel }
      }
    }
  }
}
@Composable
private fun RowScope.Tool(icon: String, title: String, on: Boolean = false, f: () -> Unit) {
  Column(Modifier.weight(1f).clip(RoundedCornerShape(16.dp)).press(f = f).padding(vertical = 8.dp), Arrangement.spacedBy(4.dp), Alignment.CenterHorizontally) {
    val c = if (on) cs.accent else cs.ink
    Icon(icon, color = c)
    T(title, 12f, color = c)
  }
}

private val presets = listOf(Triple("寬鬆", listOf(2.2, 1.0, 28.0), 0), Triple("適中", listOf(1.8, 0.6, 22.0), 0), Triple("緊湊", listOf(1.5, 0.3, 16.0), 0))

@Composable
private fun Panel(m: ReaderModel) {
  AppState.tick
  val act = LocalContext.current as Activity
  @Composable fun Label(t: String) = T(t, 13.5f, color = cs.soft, modifier = Modifier.width(46.dp))
  @Composable fun Pill(content: @Composable RowScope.() -> Unit, modifier: Modifier) = Row(modifier.height(42.dp).clip(CircleShape).background(cs.deep), verticalAlignment = Alignment.CenterVertically, content = content)
  @Composable fun Soft(t: String, modifier: Modifier, icon: String? = null, on: Boolean = false, f: () -> Unit) = Row(modifier.height(42.dp).clip(CircleShape).background(if (on) cs.tint else cs.deep).press(f = f).padding(horizontal = 8.dp), Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally), Alignment.CenterVertically) {
    if (icon != null) Icon(icon, 17f, if (on) cs.accent else cs.ink)
    T(t, 13.5f, color = if (on) cs.accent else cs.ink, lines = 1)
  }
  Column(Modifier.padding(10.dp, 10.dp, 10.dp, 12.dp), Arrangement.spacedBy(12.dp)) {
    Row(verticalAlignment = Alignment.CenterVertically) {
      Label("亮度")
      val b = (Prefs.value("readerBrightness") as? Number)?.toDouble()
      Pill({
        IconButton("brightness_auto_outlined", "跟隨系統亮度", 18f, if (b == null) cs.accent else cs.soft) { Prefs.set("readerBrightness", null) }
        YDSlider(b ?: (android.provider.Settings.System.getInt(act.contentResolver, "screen_brightness", 128) / 255.0), 0.01..1.0, Modifier.weight(1f)) { Prefs.set("readerBrightness", it) }
        Icon("light_mode_outlined", 20f, cs.soft, Modifier.padding(horizontal = 12.dp))
      }, Modifier.weight(1f))
      T("護眼", 13.5f, color = cs.soft, modifier = Modifier.padding(start = 10.dp, end = 6.dp))
      YDSwitch(Prefs.bool("eyeCare")) { Prefs.set("eyeCare", it) }
    }
    Row(verticalAlignment = Alignment.CenterVertically) {
      val fs = Prefs.num("fontSize")
      Label("字號")
      Pill({
        IconButton("remove", "縮小字", 20f, enabled = fs > 12) { Prefs.set("fontSize", Math.rint(fs - 1)) }
        T("${Math.round(fs)}", 15f, modifier = Modifier.weight(1f), align = TextAlign.Center)
        IconButton("add", "放大字", 20f, enabled = fs < 36) { Prefs.set("fontSize", Math.rint(fs + 1)) }
      }, Modifier.weight(1f))
      Spacer(Modifier.width(10.dp))
      Soft("字體與間距", Modifier.width(118.dp)) { spacing(m) }
    }
    Row(Modifier, Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
      T("布局", 13.5f, color = cs.soft, modifier = Modifier.width(38.dp))
      val now = listOf(Prefs.num("lineHeight"), Prefs.num("paraSpacing"), Prefs.num("padding"))
      for ((t, v) in presets) Soft(t + "排版", Modifier.weight(1f), on = v.zip(now).all { Math.abs(it.first - it.second) < 0.01 }) { Prefs.merge(mapOf("lineHeight" to v[0], "paraSpacing" to v[1], "padding" to v[2])) }
    }
    Row(verticalAlignment = Alignment.CenterVertically) {
      Label(if (m.dark) "夜間" else "日間")
      Row(Modifier.weight(1f).horizontalScroll(rememberScrollState()).padding(horizontal = 2.dp), Arrangement.spacedBy(10.dp)) {
        for (i in (if (m.dark) ReaderTheme.night + (if (Prefs.value("readerNightCustomBg") == null) emptyList() else listOf(ReaderTheme.NIGHT)) else ReaderTheme.day + (if (Prefs.value("readerCustomBg") == null) emptyList() else listOf(ReaderTheme.DAY))) + (if (Backdrop.look(m.dark) == null) emptyList() else listOf(ReaderTheme.image(m.dark)))) {
          val t = ReaderTheme.of(i)
          val on = i == m.theme.id
          Box(Modifier.size(44.dp).clip(CircleShape).background(t.bg).border(if (on) 2.5.dp else 1.dp, if (on) cs.accent else cs.line, CircleShape).press(label = t.name) { ReaderTheme.pick(i, m.dark) }, Alignment.Center) {
            t.look?.let { l -> remember(l) { Backdrop.image(l, 96, 96)?.asImageBitmap() } }?.let { androidx.compose.foundation.Image(it, null, Modifier.fillMaxSize()) }
            if (on) Icon("check", 20f, t.fg) else T(if (i >= ReaderTheme.IMAGE_DAY) "圖" else if (i >= 100) "自" else "文", 13f, 700, t.fg)
          }
        }
      }
    }
    Row(Modifier, Arrangement.spacedBy(8.dp)) {
      Soft(if (m.auto) "停止自動" else "自動閱讀", Modifier.weight(1f), "slow_motion_video", m.auto) { m.toggleAuto() }
      Soft("翻頁設定", Modifier.weight(1f), "auto_stories_outlined") { pageSettings(m) }
      Soft("更多設定", Modifier.weight(1f), "tune") { more(m) }
    }
  }
}

// MARK: 面板

@Composable
private fun PanelBody(title: String, content: @Composable ColumnScope.() -> Unit) = Column(Modifier.verticalScroll(rememberScrollState()).padding(20.dp, 0.dp, 20.dp, 16.dp), Arrangement.spacedBy(8.dp)) { T(title, 16f, 700); content() }
@Composable
private fun NumRow(label: String, key: String, range: ClosedFloatingPointRange<Double>, step: Double, text: (Double) -> String) {
  AppState.tick
  // 拖的時候只動數字，放開才重排
  var v by remember { mutableStateOf<Double?>(null) }
  val now = v ?: Prefs.num(key)
  Row(Modifier.height(44.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
    T(label, 14f, modifier = Modifier.width(60.dp))
    YDSlider(now, range, Modifier.weight(1f), step, { v?.let { Prefs.set(key, it) }; v = null }) { v = Math.round(it * 100) / 100.0 }
    T(text(now), 14f, modifier = Modifier.width(44.dp), align = TextAlign.End)
  }
}
private fun one(v: Double) = "%.1f".format(v)

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun FontChips(key: String) {
  AppState.tick
  val cur = Prefs.string(key)
  FlowRow(Modifier, Arrangement.spacedBy(8.dp), Arrangement.spacedBy(8.dp)) {
    Chip("系統字體", CustomFonts.usable(cur) == null) { Prefs.set(key, "") }
    for (f in CustomFonts.all) Chip(if (CustomFonts.has(f.family)) f.name else f.name + "（缺檔）", f.family == cur && CustomFonts.has(f.family)) { AppState.useFont(f, key) }
    Chip("匯入字體", icon = "add") { AppState.pickFont(key) }
    CustomFonts.all.firstOrNull { it.family == cur }?.let { f -> Chip("刪除「${f.name}」", icon = "delete_outline") { Dialog.confirm("刪除字體「${f.name}」？", ok = "刪除", danger = true) { CustomFonts.remove(f) } } }
  }
}
private fun spacing(m: ReaderModel) = Sheet.show {
  AppState.tick
  PanelBody("字體與間距") {
    FontChips("readerFont")
    NumRow("字級", "fontSize", 12.0..36.0, 1.0) { "${it.toInt()}" }
    NumRow("行距", "lineHeight", 1.2..2.8, 0.1, ::one)
    NumRow("段距", "paraSpacing", 0.0..2.0, 0.1, ::one)
    NumRow("邊距", "padding", 8.0..48.0, 2.0) { "${it.toInt()}" }
    Line()
    val url = m.book.bookUrl
    SwitchRow("全域段首縮排兩格", "已有空兩格的段落不重複縮排", "format_indent_increase", 0.dp, Prefs.bool("globalParaIndent")) {
      Prefs.merge(mapOf("globalParaIndent" to it, "bookParaIndentMap" to Prefs.map("bookParaIndentMap") - url, "bookParaIndent" to Prefs.strings("bookParaIndent") - url))
    }
    SwitchRow("本書段首縮排兩格", null, "menu_book_outlined", 0.dp, ReaderModel.indented(m.book)) { Prefs.set("bookParaIndentMap", Prefs.map("bookParaIndentMap") + (url to it)) }
  }
}
@OptIn(ExperimentalLayoutApi::class)
private fun pageSettings(m: ReaderModel) = Sheet.show {
  AppState.tick
  PanelBody("翻頁設定") {
    FlowRow(Modifier, Arrangement.spacedBy(8.dp), Arrangement.spacedBy(8.dp)) {
      for ((k, t, i) in listOf(Triple("slide", "滑動", "swipe_outlined"), Triple("cover", "覆蓋", "layers_outlined"), Triple("curl", "仿真", "auto_stories_outlined"), Triple("scroll", "捲動", "swap_vert"), Triple("none", "無", "crop_portrait")))
        Chip(t, m.mode.key == k, i) { Prefs.set("pageMode", k) }
    }
    ListRow("點擊翻頁區", "調整各區大小與動作", "touch_app_outlined", side = 0.dp, trailing = { Icon("chevron_right", color = cs.soft) }) { val t = m.theme; Nav.close { m.menu = false; Nav.push { TapZoneView(t.bg, t.fg) } } }
    PrefSwitch("音量鍵翻頁", "音量－下一頁，＋上一頁", "volume_up_outlined", "volumeKeyTurn", 0.dp)
    PrefSwitch("開書動畫", "從書架翻開與闔上封面", "auto_stories_outlined", "bookOpenAnim", 0.dp)
    if (m.mode == ReaderModel.Mode.SCROLL) NumRow("自動捲動", "autoScrollSpeed", 10.0..200.0, 10.0) { "${it.toInt()}" } else NumRow("自動翻頁", "autoReadSec", 3.0..60.0, 1.0) { "${it.toInt()} 秒" }
  }
}
@OptIn(ExperimentalLayoutApi::class)
private fun more(m: ReaderModel) = Sheet.show {
  AppState.tick
  PanelBody("更多設定") {
    if (!m.book.isLocal) {
      ListRow("上方按鈕", "選要放在閱讀頁上方的按鈕", "view_week_outlined", side = 0.dp)
      val on = shownButtons()
      FlowRow(Modifier, Arrangement.spacedBy(8.dp), Arrangement.spacedBy(8.dp)) { for (b in topButtons) Chip(b.name, b.key in on, b.icon) { Prefs.set("readerTopButtons", topButtons.map { it.key }.filter { (it in on) != (it == b.key) }) } }
      val steps = listOf(0, 1, 2, 3, 5, 10, 20)
      val n = Prefs.int("preloadChapters")
      val k = steps.indexOfFirst { it >= n }.let { if (it < 0) steps.size - 1 else it }
      ListRow("預先載入", if (n == 0) "關閉；讀到哪章才抓哪章" else "先抓好後面 $n 章", "downloading_outlined", side = 0.dp, trailing = {
        Row(verticalAlignment = Alignment.CenterVertically) {
          IconButton("remove_circle_outline", "少一點", enabled = k > 0) { Prefs.set("preloadChapters", steps[k - 1]) }
          T(if (n == 0) "關" else "$n 章", 14f, 600, modifier = Modifier.width(44.dp), align = TextAlign.Center)
          IconButton("add_circle_outline", "多一點", enabled = k < steps.size - 1) { Prefs.set("preloadChapters", steps[k + 1]) }
        }
      })
    }
    PrefSwitch("跟隨 App 的日夜模式", "和 App 一起切換日夜", "brightness_6_outlined", "readerFollowApp", 0.dp)
    ListRow("簡繁轉換", "再點一次取消", "translate", side = 0.dp, trailing = {
      val c = ChineseConvert.mode
      Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) { for ((k, t) in listOf("s2tw" to "繁體", "t2s" to "簡體")) Chip(t, c == k) { Prefs.set("chineseConvert", if (c == k) "" else k) } }
    })
    val more: @Composable () -> Unit = { Icon("chevron_right", color = cs.soft) }
    ListRow("淨化規則", "已啟用 ${ReplaceRules.all.count { it.enabled }} 條", "cleaning_services_outlined", side = 0.dp, trailing = more) { Nav.close { Nav.push({ m.refilter() }) { ReplaceRulesView() } } }
    val n2 = ChapterPatches.of(m.book).size
    ListRow("替換章節（匯入未刪減）", if (n2 == 0) "支援單檔、多檔、ZIP 匯入或貼上正文" else "已套用 $n2 章", "auto_fix_high_outlined", side = 0.dp, trailing = more) { Nav.close { patches(m) } }
    ListRow("自訂背景與文字顏色", icon = "palette_outlined", side = 0.dp, trailing = more) { val d = m.dark; Nav.close { readerColors(d) } }
    PrefSwitch("多閱", "前情提要、問答與 AI 推書", "auto_awesome_outlined", "readerCompanion", 0.dp)
    ListRow("小說翻譯", if (m.translate) "這本書會翻成中文" else null, "translate_outlined", side = 0.dp, trailing = more) { Nav.close { transSheet(m) } }
    ListRow("段評氣泡", icon = "chat_bubble_outline_rounded", side = 0.dp, trailing = more) { Nav.close { bubbleSheet(m.theme) } }
    if (m.book.isTxt) ListRow("目錄規則", "章節拆錯時換一條規則", "format_list_numbered", side = 0.dp, trailing = { Icon("chevron_right", color = cs.soft) }) { Nav.close { rules(m) } }
  }
}
/** 這本書要不要翻、怎麼顯示 */
private fun transSheet(m: ReaderModel) = Sheet.show {
  Column(Modifier.padding(20.dp, 0.dp, 20.dp, 24.dp), Arrangement.spacedBy(14.dp)) {
    Row(verticalAlignment = Alignment.CenterVertically) { T("翻譯這本書", 17f, 700, modifier = Modifier.weight(1f)); YDSwitch(m.translate) { m.setTranslation(it) } }
    NovelTransForm { m.retranslate() }
    if (m.translate) YDButton("重新翻譯這本書", ButtonKind.NEUTRAL, Modifier.fillMaxWidth()) { NovelTrans.clear(m.book); m.retranslate(); Nav.close() }
  }
}
private fun patches(m: ReaderModel) = patchSheet(m.book, m.chapters, m.current.chapter) { m.retoc() }
/** 換目錄規則：先看每條能拆出幾章 */
private fun rules(m: ReaderModel) = Sheet.show(0.75f) {
  Column(Modifier.verticalScroll(rememberScrollState()).padding(bottom = 12.dp)) {
    Box(Modifier.padding(18.dp, 0.dp, 18.dp, 8.dp)) { T("目錄規則", 16f, 700) }
    ListRow("自動", "挑找到最多章的那條") { Nav.close { m.resplit(null) } }
    for (r in TocRules.all) if (r.valid) ListRow(r.name, if (r.bySize) "按長度分段" else r.example.replace('\n', '　'), lines = 1) { Nav.close { m.resplit(r) } }
  }
}

private fun toc(m: ReaderModel) = Sheet.show(0.78f) {
  AppState.tick
  var tab by remember { mutableIntStateOf(0) }
  val marks = Bookmarks.of(m.book.bookUrl)
  @Composable fun RowScope.Head(t: String, i: Int) = Column(Modifier.weight(1f).tap { tab = i }, horizontalAlignment = Alignment.CenterHorizontally) {
    Box(Modifier.height(43.dp), Alignment.Center) { T(t, 14f, 600, if (tab == i) cs.accent else cs.soft) }
    Box(Modifier.size(72.dp, 3.dp).background(if (tab == i) cs.accent else Color.Transparent, CircleShape))
  }
  Row { Head("目錄（${m.chapters.size}）", 0); Head("書籤（${marks.size}）", 1) }
  Line()
  if (tab == 0) {
    Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp), Arrangement.End) {
      YDButton("替換章節", ButtonKind.TEXT, icon = "auto_fix_high_outlined", height = 40) { Nav.close { patches(m) } }
      if (m.book.isTxt) YDButton("目錄規則", ButtonKind.TEXT, icon = "format_list_numbered", height = 40) { Nav.close { rules(m) } }
    }
    val patched = remember(m.chapters) { if (ChapterPatches.of(m.book).isEmpty()) emptyMap() else m.chapters.withIndex().mapNotNull { (i, c) -> if (ChapterPatches.inserted(c)) i to "已插入" else if (ChapterPatches.replacement(m.book, c) != null) i to "已替換" else null }.toMap() }
    val now = m.current.chapter
    val state = rememberLazyListState(maxOf(now - 5, 0))
    LazyColumn(Modifier.fillMaxSize(), state) {
      itemsIndexed(m.chapters) { i, _ -> Box(Modifier.fillMaxWidth().height(48.dp).press { Nav.close { m.menu = false; m.open(i) } }.padding(horizontal = 18.dp), Alignment.CenterStart) { Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) { T(m.title(i), 14f, if (i == now) 700 else 400, if (i == now) cs.accent else null, Modifier.weight(1f), lines = 1); patched[i]?.let { Tag(it, cs.tint) } } } }
    }
  } else if (marks.isEmpty()) T("還沒有書籤\n下拉頁面或點上方書籤圖示就能加", 14f, color = cs.soft, modifier = Modifier.fillMaxWidth().padding(32.dp), align = TextAlign.Center, lineHeight = 1.7f)
  else LazyColumn(Modifier.fillMaxSize()) {
    itemsIndexed(marks, key = { _, b -> b.id }) { _, b ->
      ListRow(b.text.ifEmpty { b.chapterTitle }, b.chapterTitle, "bookmark", cs.accent, lines = 1, trailing = { IconButton("delete_outline", "刪除", 20f, cs.soft) { Bookmarks.remove(b.id) } }) { Nav.close { m.menu = false; m.open(minOf(b.chapter, m.chapters.size - 1), b.pos) } }
    }
  }
}

@Composable
private fun AutoPill(m: ReaderModel) {
  AppState.tick
  val scroll = m.mode == ReaderModel.Mode.SCROLL
  val k = if (scroll) "autoScrollSpeed" else "autoReadSec"
  val v = Prefs.num(k)
  fun change(d: Int) { Prefs.set(k, if (scroll) (v + d * 10).coerceIn(10.0, 200.0) else (v + d).coerceIn(3.0, 60.0)); if (!scroll) m.startAuto() }
  Row(Modifier.clip(CircleShape).background(cs.ink.copy(alpha = 0.88f)), verticalAlignment = Alignment.CenterVertically) {
    IconButton("remove", if (scroll) "慢一點" else "秒數減少", 18f, cs.bg) { change(-1) }
    T(if (scroll) "自動捲動・${v.toInt()}" else "自動翻頁・${v.toInt()} 秒", 13f, color = cs.bg)
    IconButton("add", if (scroll) "快一點" else "秒數增加", 18f, cs.bg) { change(1) }
    IconButton("close", "停止自動閱讀", 18f, cs.bg) { m.stopAuto() }
  }
}

/** 拖線調整點擊區大小，點一下改動作 */
@Composable
fun TapZoneView(bg: Color, fg: Color, key: String = TapZones.NOVEL) {
  var z by remember { mutableStateOf(TapZones.load(key)) }
  BoxWithConstraints(Modifier.fillMaxSize().background(bg)) {
    val w = maxWidth
    val h = maxHeight
    val has = z.bottom < 0.995f
    val top = if (has) h * z.bottom else h
    @Composable fun Zone(k: String, set: (String) -> Unit, m: Modifier, a: Float) = Box(m.background(fg.copy(alpha = a)).tap { Sheet.pick(TapZones.labels.map { null to it.second }, TapZones.labels.indexOfFirst { it.first == k }) { set(TapZones.labels[it].first) } }, Alignment.Center) {
      T("點擊\n" + (TapZones.labels.firstOrNull { it.first == k }?.second ?: ""), 14f, color = fg, align = TextAlign.Center, lineHeight = 1.6f)
    }
    Zone(z.l, { z = z.copy(l = it) }, Modifier.size(w * z.left, top), 0.10f)
    Zone(z.c, { z = z.copy(c = it) }, Modifier.offset(w * z.left).size(w * (z.right - z.left), top), 0.22f)
    Zone(z.r, { z = z.copy(r = it) }, Modifier.offset(w * z.right).size(w * (1 - z.right), top), 0.06f)
    if (has) Zone(z.b, { z = z.copy(b = it) }, Modifier.offset(y = top).size(w, h - top), 0.14f)
    @Composable fun Bar(m: Modifier, line: Modifier, f: (Float, Float) -> Unit) = Box(m.pointerInput(Unit) { detectDragGestures { c, d -> c.consume(); f(d.x / w.toPx(), d.y / h.toPx()) } }, Alignment.Center) { Box(line.background(fg.copy(alpha = 0.6f), CircleShape)) }
    Bar(Modifier.offset(w * z.left - 16.dp).size(32.dp, top), Modifier.width(3.dp).fillMaxHeight()) { x, _ -> z = z.copy(left = (z.left + x).coerceIn(0.08f, z.right - 0.12f)) }
    Bar(Modifier.offset(w * z.right - 16.dp).size(32.dp, top), Modifier.width(3.dp).fillMaxHeight()) { x, _ -> z = z.copy(right = (z.right + x).coerceIn(z.left + 0.12f, 0.92f)) }
    var raw by remember { mutableFloatStateOf(z.bottom) }
    Bar(Modifier.offset(y = (if (has) top else h - 40.dp) - 16.dp).size(w, 32.dp), if (has) Modifier.height(3.dp).fillMaxWidth() else Modifier.size(60.dp, 5.dp)) { _, y -> raw = (raw + y).coerceIn(0.5f, 1f); z = z.copy(bottom = if (raw > 0.97f) 1f else raw) }
    Row(Modifier.fillMaxWidth().statusBarsPadding().height(48.dp).padding(horizontal = 8.dp), Arrangement.SpaceBetween, Alignment.CenterVertically) {
      @Composable fun B(t: String, bold: Boolean = false, f: () -> Unit) = Box(Modifier.clip(CircleShape).press(f = f).padding(14.dp, 10.dp)) { T(t, 14f, if (bold) 700 else 600, fg) }
      B("取消") { Nav.pop() }
      B("恢復預設") { z = TapZones(); raw = 0.8f }
      B("完成", true) { z.save(key); Nav.pop() }
    }
  }
}
