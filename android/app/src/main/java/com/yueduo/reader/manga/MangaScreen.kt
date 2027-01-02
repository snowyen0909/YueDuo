package com.yueduo.reader.manga

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import com.yueduo.reader.AppState
import com.yueduo.reader.MainActivity
import com.yueduo.reader.core.*
import com.yueduo.reader.reader.TapZoneView
import com.yueduo.reader.reader.TapZones
import com.yueduo.reader.ui.*

/** 目錄：漫畫、聽書、朗讀共用 */
fun chapterSheet(l: List<Chapter>, current: Int, pick: (Int) -> Unit) = Sheet.show(0.75f) {
  LazyColumn(Modifier.fillMaxSize(), rememberLazyListState(maxOf(current - 5, 0))) {
    items(l.size) { i ->
      val on = i == current
      Row(Modifier.fillMaxWidth().height(48.dp).press { Nav.close { pick(i) } }.padding(horizontal = 20.dp), verticalAlignment = Alignment.CenterVertically) {
        T(l[i].title, 14f, if (on) 700 else 400, if (on) cs.accent else null, Modifier.weight(1f), lines = 1)
        if (on) Icon("check", 18f, cs.accent)
      }
    }
  }
}
/** 在閱讀頁裡加入／移出書架 */
fun toggleShelf(b: Book) {
  if (AppState.books.none { it.id == b.id }) { AppState.add(b.copy(lastReadTime = System.currentTimeMillis())); return Toast.show("已加入書架") }
  Dialog.confirm("把《${b.name}》移出書架？", "閱讀進度會一起刪除。", "移出", true) { AppState.remove(listOf(b)) }
}

@Composable
fun MangaScreen(book: Book, toNovel: (Book) -> Unit) {
  val layer = LocalLayer.current
  val act = LocalContext.current as MainActivity
  val dark = rememberUpdatedState(cs.dark)
  val m = remember { MangaModel(book) }
  val view = remember { MangaView(act, m) { dark.value } }
  LaunchedEffect(cs.dark) { view.recolor() }
  fun leave() { m.menu = false; m.close(); Nav.close { askAddToShelf(m.book) } }
  layer?.back = { if (m.menu) m.menu = false else leave() }
  val top = !Nav.layers.any { it.kind == Layer.Kind.PAGE && !it.closing && Nav.layers.indexOf(it) > Nav.layers.indexOf(layer) } && layer?.closing != true
  DisposableEffect(top) { if (top) { act.fullscreen(true); act.keys = view::key }; onDispose { act.fullscreen(false); act.keys = null } }
  DisposableEffect(Unit) { act.onStopHook = { m.stopAuto(); m.flush() }; onDispose { act.onStopHook = null; m.close() } }
  LaunchedEffect(m.novel) { if (m.novel) { val b = m.book.copy(type = 0); m.close(); toNovel(b) } }
  AppState.tick
  m.version
  val bg = if (cs.dark) Color.Black else cs.bg
  val fg = if (cs.dark) Color.White else cs.ink
  val ch = m.current.chapter
  val count = m.pages[ch]?.size ?: 0
  fun title(i: Int) = m.chapters.getOrNull(i)?.title ?: ""
  Box(Modifier.fillMaxSize().background(bg)) {
    AndroidView({ view }, Modifier.fillMaxSize())
    m.fatal?.let { f -> Box(Modifier.fillMaxSize().background(bg), Alignment.Center) { EmptyHint("cloud_off_outlined", "打不開這本書", f, fg) { Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) { if (m.check != null) YDButton("去驗證") { m.verify() } else YDButton("重試") { m.begin() }; if (!m.book.isLocal) YDButton("換源", ButtonKind.OUTLINE) { changeSource(m.book, m::changeSource) } } } } }
    if (m.fatal == null && m.check != null) Box(Modifier.align(Alignment.BottomCenter).padding(bottom = 90.dp)) { YDButton("去驗證") { m.verify() } }
    if (m.busy) Box(Modifier.align(Alignment.Center).background(cs.card, RoundedCornerShape(18.dp)).padding(24.dp)) { Spinner() }
    if (!m.menu && count > 0) Box(Modifier.align(Alignment.BottomStart).padding(14.dp, 0.dp, 60.dp, 8.dp).background(bg.copy(alpha = 0.72f), RoundedCornerShape(10.dp)).padding(10.dp, 4.dp)) { T((if (m.book.isPdf) "" else title(ch) + "：") + "${minOf(m.current.page, count - 1) + 1}/$count", 13f, color = fg.copy(alpha = 0.85f), lines = 1) }
    val a by animateFloatAsState(if (m.menu) 1f else 0f, tween(180), label = "")
    if (a > 0f) {
      Row(Modifier.align(Alignment.TopCenter).graphicsLayer { translationY = (a - 1) * size.height }.background(cs.card).block().statusBarsPadding().displayCutoutPadding().fillMaxWidth().height(52.dp).padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        val b = m.book
        val on = AppState.books.any { it.id == b.id }
        IconButton("arrow_back_ios_new", "返回", 20f) { leave() }
        T(if (b.isPdf) b.name else "${b.name} · ${title(ch)}", 14f, lines = 1, modifier = Modifier.weight(1f).tap { if (m.chapters.isNotEmpty() && !b.isPdf) chapterSheet(m.chapters, ch) { m.menu = false; m.jump(it) } })
        IconButton(if (on) "library_add_check" else "library_add_outlined", if (on) "移出書架" else "加入書架", color = if (on) cs.accent else cs.ink, width = 40.dp) { toggleShelf(b) }
        if (b.isPdf) IconButton("article_outlined", "切換為文件模式", width = 40.dp) { m.menu = false; m.close(); PdfMode.set(b, false) }
        if (!b.isLocal) {
          IconButton("download_outlined", "下載章節", color = if (Downloader.progress[b.id] != null) cs.accent else cs.ink, width = 40.dp) { downloadSheet(b, m.chapters, ch) {} }
          IconButton("swap_horiz", "換源", width = 40.dp) { changeSource(b, m::changeSource) }
        }
      }
      Bottom(m, Modifier.align(Alignment.BottomCenter).graphicsLayer { translationY = (1 - a) * size.height })
    }
  }
}

@Composable
private fun Bottom(m: MangaModel, modifier: Modifier) {
  val mode = m.mode
  val scroll = mode == MangaModel.Mode.scroll
  @Composable fun Line1(t: String, content: @Composable RowScope.() -> Unit) = Row(Modifier.padding(14.dp, 8.dp, 8.dp, 0.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) { T(t, 14f); content() }
  @Composable fun RowScope.Toggle(t: String, on: Boolean, f: (Boolean) -> Unit) = Row(Modifier.weight(1f).padding(start = 10.dp), Arrangement.spacedBy(4.dp), Alignment.CenterVertically) { T(t, 14f, lines = 1, modifier = Modifier.weight(1f)); Box(Modifier.scale(0.8f)) { YDSwitch(on, f) } }
  Column(modifier.fillMaxWidth().background(cs.card).block().navigationBarsPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
    Column(Modifier.widthIn(max = 620.dp)) {
      if (!m.book.isPdf) Line1("翻譯") {
        val go = MangaTr.loading[MangaPack.base.id]
        Row(Modifier.weight(1f).horizontalScroll(rememberScrollState()), Arrangement.spacedBy(8.dp)) {
          Chip(if (go != null) "下載中 ${(go * 100).toInt()}%" else if (MangaTr.on) "已開啟" else "即時翻譯", MangaTr.on) { m.toggleTranslate() }
          if (MangaTr.on) {
            Chip(if (MangaTr.shown) "看原文" else "看譯文") { m.toggleShown() }
            Chip(MangaTranslator.progress?.let { "${it.first}/${it.second}" } ?: "翻譯本話") { m.translateChapter() }
          }
        }
        val b = m.book
        IconButton("tune", "漫畫翻譯設定", 20f) { Nav.push { MangaTransSettings(b) } }
      }
      Line1("翻頁") {
        Segmented(listOf("scroll" to "上下捲動", "slide" to "滑動", "curl" to "仿真"), mode.style, Modifier.weight(1f)) { m.set(MangaModel.Mode.make(it, mode.reversed)) }
        IconButton(if (m.locked) "lock" else "lock_open_outlined", if (m.locked) "已固定本書翻頁模式（點一下取消）" else "固定本書翻頁模式", 20f, if (m.locked) cs.accent else cs.soft) { m.toggleLock() }
      }
      if (!scroll) Line1("方向") { Segmented(listOf(false to "左→右", true to "右→左（日漫）"), mode.reversed, Modifier.weight(1f).padding(end = 6.dp), listOf("arrow_forward", "arrow_back")) { m.set(MangaModel.Mode.make(mode.style, it)) } }
      Row(Modifier.padding(4.dp, 4.dp, 4.dp, 0.dp), verticalAlignment = Alignment.CenterVertically) {
        Toggle("音量鍵翻頁", Prefs.bool("volumeKeyTurn")) { Prefs.set("volumeKeyTurn", it) }
        if (m.wide && !scroll) Toggle("橫放雙頁", Prefs.bool("mangaSpread")) { Prefs.set("mangaSpread", it); m.screen?.rebuild() }
        if (!scroll) YDButton("點擊翻閱區", ButtonKind.TEXT, icon = "touch_app_outlined", height = 40) { m.menu = false; Nav.push { TapZoneView(Color(0xFF111110), Color(0xFFD0CEC8), TapZones.MANGA) } }
      }
      if (!m.book.isPdf) Line1("換話") { Segmented(listOf(true to "自動接續", false to "手動點下一話"), MangaModel.autoNext, Modifier.weight(1f).padding(end = 6.dp)) { Prefs.set("mangaChapterMode", if (it) "auto" else "manual"); m.screen?.rebuild() } }
      if (scroll) Row(Modifier.padding(4.dp, 4.dp, 14.dp, 0.dp), Arrangement.spacedBy(4.dp), Alignment.CenterVertically) {
        YDButton("自動捲動", ButtonKind.TEXT, icon = if (m.auto) "pause" else "play_arrow", height = 40) { m.toggleAuto() }
        Icon("slow_motion_video", 18f)
        YDSlider(MangaModel.speed, 20.0..400.0, Modifier.weight(1f)) { Prefs.set("mangaAutoSpeed", it) }
        Icon("speed", 18f)
      }
      var seek by remember { mutableStateOf<Int?>(null) }
      val pdf = m.book.isPdf
      val i = if (pdf) m.current.page else m.current.chapter
      val n = if (pdf) m.pages[0]?.size ?: 0 else m.chapters.size
      fun go(k: Int) = if (pdf) m.jump(0, k) else m.jump(k)
      seek?.let { T(if (pdf) "第 ${it + 1} 頁" else m.chapters.getOrNull(it)?.title ?: "", 12f, color = cs.soft, lines = 1, modifier = Modifier.padding(horizontal = 16.dp)) }
      Row(Modifier.padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        YDButton(if (pdf) "上一頁" else "上一話", ButtonKind.TEXT, enabled = i > 0) { go(i - 1) }
        YDSlider((seek ?: i).toDouble(), 0.0..maxOf(n - 1, 1).toDouble(), Modifier.weight(1f), 1.0, { seek?.let { if (it != i && it < n) go(it) }; seek = null }) { seek = it.toInt() }
        YDButton(if (pdf) "下一頁" else "下一話", ButtonKind.TEXT, enabled = i + 1 < n) { go(i + 1) }
      }
    }
  }
}
