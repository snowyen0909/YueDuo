package com.yueduo.reader.ui

import android.content.ClipData
import android.content.ClipboardManager
import android.os.Build
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.withStyle
import androidx.compose.foundation.text.BasicText
import androidx.compose.ui.unit.dp
import com.yueduo.reader.App
import com.yueduo.reader.AppState
import com.yueduo.reader.BuildConfig
import com.yueduo.reader.MainActivity
import com.yueduo.reader.core.*
import com.yueduo.reader.play.MiniPlayer
import com.yueduo.reader.play.VoicesView
import com.yueduo.reader.reader.FontChips
import com.yueduo.reader.reader.openBook
import kotlinx.coroutines.delay
import java.io.File
import java.util.Calendar

@Composable
fun Root() {
  AppState.tick
  Box { Stage { if (Prefs.string("disclaimerAcceptedVersion") == DISCLAIMER) Home() else Disclaimer(true) }; SplashLayer() }
}

private class Tab(val id: Int, val icon: String, val on: String, val name: String)
/** 做好一頁才放上來 */
private val tabs = listOf(Tab(0, "auto_stories_outlined", "auto_stories", "書架"), Tab(1, "explore_outlined", "explore", "發現"), Tab(6, "travel_explore_outlined", "travel_explore", "瀏覽"), Tab(3, "hub_outlined", "hub", "書源"), Tab(2, "rss_feed", "rss_feed", "訂閱"), Tab(5, "person_outline", "person", "我的"))
/** 編號、設定鍵和 iOS 版相同 */
object Tabs {
  const val EXPLORE = 1
  const val SOURCES = 3
  const val BROWSER = 6
  private val ids = listOf(0, 1, 6, 3, 2, 5)
  private fun ints(k: String) = Prefs.list(k)?.mapNotNull { (it as? Number)?.toInt() } ?: emptyList()
  fun required(i: Int) = i == 0 || i == 5
  val order get() = (ints("tabOrder").filter { it in ids } + ids).distinct()
  val hidden get() = ints("hiddenTabs").toSet()
  val visible get() = order.filter { required(it) || it !in hidden }
  /** 從「我的」打開的隱藏分頁 */
  var opened by mutableIntStateOf(-1)
  fun shown(i: Int) = AppState.tab == i || opened == i
}
private fun tab(i: Int) = tabs.first { it.id == i }
@Composable
private fun TabPage(i: Int) = when (i) { 0 -> ShelfView(); Tabs.EXPLORE -> ExploreView(); Tabs.SOURCES -> SourcesView(); 2 -> RssView(); Tabs.BROWSER -> com.yueduo.reader.browser.BrowserTab(); else -> SettingsView() }

@Composable
private fun Home() {
  AppState.tick
  val items = Tabs.visible
  if (AppState.tab !in items) LaunchedEffect(items) { AppState.tab = 0 }
  Box(Modifier.fillMaxSize().background(cs.bg)) {
    var opened by remember { mutableStateOf(setOf(0)) }
    LaunchedEffect(AppState.tab) { opened = opened + AppState.tab }
    for (i in (opened + AppState.tab).filter { it in items }) key(i) {
      val on = AppState.tab == i
      Box(Modifier.fillMaxSize().drawWithContent { if (on) drawContent() }.let { if (on) it else it.offset(x = 5000.dp) }) { TabPage(i) }
    }
    if (!ShelfSelect.active) MiniPlayer(Modifier.align(Alignment.BottomStart).navigationBarsPadding().padding(start = 16.dp, bottom = 84.dp))
    if (ShelfSelect.active) ShelfActionBar(Modifier.align(Alignment.BottomCenter)) else NavPill(Modifier.align(Alignment.BottomCenter), items)
  }
}
/** 浮在底部的膠囊導覽列 */
@Composable
private fun NavPill(modifier: Modifier, items: List<Int>) {
  val mode = Prefs.string("navLabels").ifEmpty { "all" }
  Row(modifier.navigationBarsPadding().padding(20.dp, 0.dp, 20.dp, 10.dp).widthIn(max = 520.dp).fillMaxWidth().height(64.dp).shadow(12.dp, CircleShape).background(cs.navBg, CircleShape).block().padding(if (mode == "all") 6.dp else 8.dp)) {
    for (t in items.map(::tab)) {
      val i = t.id
      val on = AppState.tab == i
      if (mode == "all") {
        val c = if (on) cs.navFg else cs.navFg.copy(alpha = 0.6f)
        Column(Modifier.weight(1f).fillMaxHeight().clip(CircleShape).background(cs.navFg.copy(alpha = if (on) 0.14f else 0f)).tap { AppState.tab = i }, Arrangement.spacedBy(2.dp, Alignment.CenterVertically), Alignment.CenterHorizontally) {
          Icon(if (on) t.on else t.icon, 22f, c)
          T(t.name, 11f, if (on) 700 else 500, c, lines = 1)
        }
      } else {
        // 淺色導覽列選中的是淡主色底，深色反白
        val light = cs.navBg.luminance() > 0.5f
        val c = if (on) (if (light) cs.accent else cs.navBg) else if (light) cs.soft else cs.navFg.copy(alpha = 0.7f)
        Row(Modifier.weight(if (on && mode == "selected") 1.6f else 1f).fillMaxHeight().clip(CircleShape).background(if (!on) androidx.compose.ui.graphics.Color.Transparent else if (light) mix(cs.navBg, cs.accent, 0.12f) else cs.navFg).tap { AppState.tab = i }.semantics { contentDescription = tr(t.name) }, Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally), Alignment.CenterVertically) {
          Icon(if (on) t.on else t.icon, 22f, c)
          if (on && mode == "selected") T(t.name, 14f, 700, c, lines = 1)
        }
      }
    }
  }
}
@Composable
private fun NavTabsView() {
  AppState.tick
  Page("調整導覽列", actions = { YDButton("恢復預設", ButtonKind.TEXT) { Prefs.merge(mapOf("tabOrder" to null, "navLabels" to null, "hiddenTabs" to null)) } }) {
    ListPage {
      SectionTitle("導覽列文字")
      Segmented(listOf("selected" to "選中時", "all" to "全部", "none" to "不顯示"), Prefs.string("navLabels").ifEmpty { "all" }, Modifier.padding(horizontal = 16.dp)) { Prefs.set("navLabels", it) }
      SectionTitle("分頁")
      Reorder(Tabs.order, { it }, 60.dp, { Prefs.set("tabOrder", it) }) { i, handle ->
        val must = Tabs.required(i)
        val on = must || i !in Tabs.hidden
        Row(Modifier.fillMaxSize().padding(start = 8.dp, end = 20.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
          handle()
          Icon(tab(i).icon, color = if (on) cs.soft else cs.soft.copy(alpha = 0.5f))
          Column(Modifier.weight(1f)) { T(tab(i).name, 16f, 600, if (on) null else cs.soft); if (must) T("一定會顯示", 12f, color = cs.soft) }
          if (!must) YDSwitch(on) { v -> Prefs.set("hiddenTabs", Tabs.hidden.let { if (v) it - i else it + i }.sorted()) }
        }
      }
    }
  }
}
/** 從「我的」打開隱藏的分頁時補一個返回鍵 */
@Composable
private fun HiddenTab(i: Int) {
  DisposableEffect(Unit) { Tabs.opened = i; onDispose { Tabs.opened = -1 } }
  CompositionLocalProvider(LocalTabBack provides true) { Box(Modifier.fillMaxSize().background(cs.bg)) { TabPage(i) } }
}

// MARK: 我的

@Composable
private fun SettingsView() {
  AppState.tick
  Page("我的", back = false, big = true) {
    ListPage(96.dp) {
      WeekCard()
      val gap = Modifier.padding(bottom = 14.dp)
      // 從導覽列收起來的頁面放最上面
      val off = Tabs.order.filter { it !in Tabs.visible }
      if (off.isNotEmpty()) GroupCard(*off.map { i -> @Composable { Row1(tab(i).icon, tab(i).name, "") { Nav.push { HiddenTab(i) } } } }.toTypedArray(), modifier = gap)
      GroupCard(
        { Row1("schedule", "閱讀紀錄", "${ReadingStats.history().size} 本") { Nav.push { HistoryView() } } },
        { Row1("bookmark_border", "書籤與劃線", "${Bookmarks.all.size}") { Nav.push { MarksView() } } },
        { Row1("download_outlined", "下載管理", "") { Nav.push { DownloadsView() } } }, modifier = gap)
      GroupCard(
        { Row1("contrast", "外觀與配色", mapOf("light" to "日間", "dark" to "夜間")[Prefs.string("themeMode")] ?: "跟隨系統") { Nav.push { AppearanceView() } } },
        { Row1("font_download_outlined", "字體設定", CustomFonts.all.firstOrNull { it.family == Prefs.string("readerFont") }?.name ?: "系統字體") { Nav.push { FontView() } } },
        { Row1("photo_library_outlined", "開屏圖片", if (Prefs.bool("splashOn")) "" else "關閉") { Nav.push { SplashSettings() } } },
        { Row1("auto_stories_outlined", "多閱 AI", if (Prefs.bool("readerCompanion")) AIChat.config?.label ?: "未設定" else "關閉") { Nav.push { CompanionSettings() } } },
        { Row1("translate_outlined", "介面語言", AppLocale.label) {
          val l = listOf("system" to "跟隨系統", "zh_Hant" to "繁體中文", "zh_Hans" to "簡體中文")
          Sheet.pick(l.map { null to it.second }, l.indexOfFirst { it.first == AppLocale.code }) { Prefs.set("appLanguage", l[it].first) }
        } },
        { Row1("translate", "漫畫翻譯", MangaTrans.service) { Nav.push { com.yueduo.reader.manga.MangaTransSettings() } } },
        { Row1("menu_book_outlined", "小說翻譯", if (NovelTrans.ai) "AI 翻譯" else "Google 翻譯") { Nav.push { NovelTransSettings() } } },
        { Row1("headphones_outlined", "朗讀聲音", Voice.name(Voice.current)) { Nav.push { VoicesView() } } },
        { Row1("notes", "淨化規則", "${ReplaceRules.all.count { it.enabled }} 條") { Nav.push { ReplaceRulesView() } } },
        { Row1("travel_explore_outlined", "瀏覽器", if (com.yueduo.reader.browser.AdBlocker.on) "去廣告" else "") { Nav.push { com.yueduo.reader.browser.BrowserSettings() } } },
        { Row1("cookie_outlined", "Cookie 管理", "") { Nav.push { CookieView() } } },
        { val n = AppState.discoverSources.count { it.url in Discover.blocked }; Row1("auto_awesome_outlined", "綜合發現", if (n == 0) "" else "關閉 $n 個書源") { Nav.push { DiscoverSettings() } } },
        { Row1("format_list_numbered", "TXT 目錄規則", "") { Nav.push { TocRulesView() } } },
        { Row1("space_dashboard_outlined", "調整導覽列", "") { Nav.push { NavTabsView() } } }, modifier = gap)
      GroupCard({ Row1("cloud_outlined", "備份與同步", if (com.yueduo.reader.AutoBackup.on) "自動備份" else "") { Nav.push { BackupView() } } }, { Row1("info_outline", "關於・日誌", versionText) { Nav.push { AboutView() } } })
    }
  }
}
@Composable
private fun Row1(icon: String, title: String, value: String, f: () -> Unit) {
  Row(Modifier.fillMaxWidth().height(50.dp).press(f = f).padding(horizontal = 16.dp), Arrangement.spacedBy(15.dp), Alignment.CenterVertically) {
    Icon(icon, 21f, cs.accent)
    T(title, 15f, modifier = Modifier.weight(1f), lines = 1)
    T(value, 12.5f, color = cs.soft, lines = 1)
    Icon("chevron_right", 20f, cs.soft.copy(alpha = 0.6f))
  }
}
/** 本週每天讀了多久 */
@Composable
private fun WeekCard() {
  val c = Calendar.getInstance()
  val today = (c[Calendar.DAY_OF_WEEK] + 5) % 7
  c.add(Calendar.DAY_OF_MONTH, -today)
  val week = List(7) { (ReadingStats.days[ReadingStats.key(c)]?.seconds ?: 0).also { c.add(Calendar.DAY_OF_MONTH, 1) } }
  val total = week.sum() / 60
  Column(Modifier.padding(16.dp, 8.dp, 16.dp, 14.dp).fillMaxWidth().clip(RoundedCornerShape(20.dp)).background(cs.heroBg).press(label = "閱讀統計") { Nav.push { StatsView() } }.padding(18.dp, 14.dp)) {
    Row {
      Column(Modifier.weight(1f)) {
        T("本週閱讀", 12f, color = cs.heroFg.copy(alpha = 0.7f), spacing = 1.5f)
        T(if (total >= 60) "${total / 60} 小時 ${total % 60} 分" else "$total 分", 22f, 800, cs.heroFg)
      }
      val s = ReadingStats.streak
      if (s > 1) Box(Modifier.background(cs.heroFg.copy(alpha = 0.16f), CircleShape).padding(10.dp, 4.dp)) { T("連續 $s 天", 12f, 700, androidx.compose.ui.graphics.Color(0xFFF2C46D)) }
    }
    Row(Modifier.fillMaxWidth().height(64.dp).padding(top = 10.dp), verticalAlignment = Alignment.Bottom) {
      val most = maxOf(week.max(), 60)
      week.forEachIndexed { i, s ->
        Column(Modifier.weight(1f), Arrangement.spacedBy(6.dp), Alignment.CenterHorizontally) {
          Box(Modifier.size(18.dp, (4 + 32f * s / most).dp).background(if (i == today) androidx.compose.ui.graphics.Color(0xFFF2C46D) else cs.heroFg.copy(alpha = 0.3f), RoundedCornerShape(4.dp)))
          T("一二三四五六日"[i].toString(), 10f, color = cs.heroFg.copy(alpha = 0.7f))
        }
      }
    }
  }
}

@Composable
private fun MarksView() {
  AppState.tick
  val l = Bookmarks.all.sortedByDescending { it.time }
  Page("書籤與劃線") {
    if (l.isEmpty()) EmptyHint("bookmark_border", "還沒有書籤", "閱讀時下拉頁面就能加") else ListPage {
      GroupCard(*l.map { b -> @Composable {
        ListRow(b.text.ifEmpty { b.chapterTitle }, "${b.bookName} · ${b.chapterTitle}", "bookmark", cs.accent, lines = 1, trailing = { IconButton("delete_outline", "刪除", 20f, cs.soft) { Bookmarks.remove(b.id) } }) {
          val k = AppState.books.firstOrNull { it.bookUrl == b.bookUrl }
          if (k == null) Toast.show("這本書已經不在書架上") else openBook(k.copy(durChapterIndex = b.chapter, durChapterPos = b.pos))
        }
      } }.toTypedArray())
    }
  }
}

@Composable
private fun AppearanceView() {
  AppState.tick
  Page("外觀與配色") {
    ListPage {
      SectionTitle("配色")
      val mine = Prefs.map("customPalette")
      Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 2.dp), Arrangement.spacedBy(12.dp)) {
        @Composable fun Swatch(p: Palette, on: Boolean, f: () -> Unit) {
          val s = if (cs.dark) p.night else p.day
          Column(Modifier.tap(f), Arrangement.spacedBy(6.dp), Alignment.CenterHorizontally) {
            Column(Modifier.size(64.dp, 60.dp).background(s.bg, RoundedCornerShape(16.dp)).border(if (on) 2.5.dp else 1.dp, if (on) cs.accent else cs.line, RoundedCornerShape(16.dp)).padding(12.dp), Arrangement.spacedBy(5.dp)) {
              Box(Modifier.size(34.dp, 8.dp).background(s.ink, CircleShape))
              Box(Modifier.size(24.dp, 8.dp).background(s.soft, CircleShape))
              Box(Modifier.size(18.dp, 8.dp).background(s.accent, CircleShape))
            }
            T(p.name, 12f, if (on) 700 else 400)
          }
        }
        val own = Palette.usesCustom
        for ((k, p) in listOf("paper" to Palette.paper, "plain" to Palette.plain)) Swatch(p, !own && p === Palette.base) { Prefs.merge(mapOf("basePalette" to k, "useCustomPalette" to false)) }
        if (mine.isNotEmpty()) Swatch(Palette.custom(mine), own) { if (own) Nav.push { PaletteEditor() } else Prefs.set("useCustomPalette", true) }
        Column(Modifier.tap { Nav.push { PaletteEditor() } }, Arrangement.spacedBy(6.dp), Alignment.CenterHorizontally) {
          Box(Modifier.size(64.dp, 60.dp).border(1.dp, cs.line, RoundedCornerShape(16.dp)), Alignment.Center) { Icon(if (mine.isEmpty()) "add" else "palette_outlined", color = cs.soft) }
          T(if (mine.isEmpty()) "自訂" else "編輯自訂", 12f)
        }
      }
      Segmented(listOf("system" to "跟隨系統", "light" to "日間", "dark" to "夜間"), Prefs.string("themeMode"), Modifier.padding(16.dp)) { Prefs.set("themeMode", it) }
      GroupCard(
        { PrefSwitch("書架顯示「繼續閱讀」卡片", null, "play_circle_outline", "showContinueCard") },
        { PrefSwitch("開書動畫", "從書架打開時，封面像書一樣翻開", "auto_stories_outlined", "bookOpenAnim") },
        { PrefSwitch("無痕模式", "不算進閱讀統計", "visibility_off_outlined", "incognito") })
    }
  }
}
@Composable
private fun FontView() = Page("字體設定") {
  ListPage {
    SectionTitle("閱讀字體")
    Box(Modifier.padding(horizontal = 16.dp)) { FontChips("readerFont") }
    SectionTitle("介面字體")
    Box(Modifier.padding(horizontal = 16.dp)) { FontChips("appFont") }
  }
}

@Composable
private fun AboutView() {
  val ctx = LocalContext.current
  val crash = remember { File(Paths.root, "crash.txt").takeIf { it.exists() }?.readText() }
  val perf = Perf.all
  val head = "閱多 Android $versionText · ${Build.MANUFACTURER} ${Build.MODEL} · Android ${Build.VERSION.RELEASE}"
  val text = listOf(head, perf.joinToString("\n") { "${it.name}：最近 ${it.last.toInt()} ms，平均 ${it.average.toInt()}，最慢 ${it.worst.toInt()}（${it.count} 次）" }, Log.all.joinToString("\n"), crash?.let { "上次閃退：\n$it" } ?: "").filter { it.isNotBlank() }.joinToString("\n\n")
  Page("關於・日誌", actions = {
    YDButton("複製", ButtonKind.TEXT) { ctx.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("", text)); Toast.show("已複製") }
  }) {
    ListPage {
      GroupCard({ ListRow("閱多（YueDuo）", "GPL-3.0 開源", "auto_stories", cs.accent, trailing = { Icon("open_in_new", 18f, cs.soft) }) { runCatching { ctx.startActivity(android.content.Intent(android.content.Intent.ACTION_VIEW, android.net.Uri.parse(REPO))) } } },
        { ListRow("開源專案與參考致謝", "Legado、Aidoku、Yuedu-reader 等", "code_outlined", trailing = { Icon("chevron_right", color = cs.soft) }) { Dialog.show("開源專案與參考致謝", listOf(Dialog.Action("關閉", filled = true))) { T(CREDITS, 13f, lineHeight = 1.7f) } } },
        { ListRow("免責協議", icon = "gavel_outlined".takeIf { it in iconMap } ?: "info_outline", trailing = { Icon("chevron_right", color = cs.soft) }) { Nav.push { Disclaimer(false) } } }, modifier = Modifier.padding(top = 8.dp))
      BasicText(text, Modifier.padding(20.dp), textStyle(12.5f, color = cs.soft, lineHeight = 1.6f))
    }
  }
}

/** 測試版才有：B1、B2… */
val versionText = "v${BuildConfig.VERSION_NAME}"
private const val REPO = "https://github.com/snowyen0909/YueDuo"
private const val CREDITS = """本專案以 GNU GPL-3.0 授權開源，按「現狀」提供，不附帶任何擔保。
$REPO

參考項目：
・gedoor/legado（GPL-3.0）
・Aminark/legado-ios
・Aidoku/Aidoku（MIT）
・CHANG-JUI-LIN/Yuedu-reader（MPL-2.0）
・autobcb/read、autobcb/qysg

第三方開源元件：
・QuickJS-ng（MIT）
・brave/adblock-rust（MPL-2.0）
・lingeringsound/adblock_auto（GPL-3.0）
・wasmi、jni-rs（MIT／Apache-2.0）
・jsoup（MIT）
・OkHttp、Kotlin、AndroidX、Media3（Apache-2.0）
・OpenCC 字典（Apache-2.0）
・ONNX Runtime（MIT）
・PaddleOCR PP-OCRv6、Kellenok/PP-OCRv6_manga、monkt/paddleocr-onnx（Apache-2.0）
・ogkalu/comic-text-and-bubble-detector（Apache-2.0）
・Material Icons（Apache-2.0）"""

// MARK: 免責協議

const val DISCLAIMER = "v1.0"

@Composable
private fun Disclaimer(blocking: Boolean) {
  val act = LocalContext.current as? MainActivity
  var left by remember { mutableIntStateOf(if (blocking) 30 else 0) }
  LaunchedEffect(Unit) { while (left > 0) { delay(1000); left-- } }
  Column(Modifier.fillMaxSize().background(cs.bg).safeDrawingPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
    Row(Modifier.fillMaxWidth().height(56.dp).padding(horizontal = 6.dp), if (blocking) Arrangement.Center else Arrangement.Start, Alignment.CenterVertically) {
      if (!blocking) IconButton("arrow_back_ios_new", "返回", 20f) { Nav.pop() }
      T("免責協議", 20f, 800)
    }
    if (left > 0) ThinProgress((30 - left) / 30.0)
    Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).widthIn(max = 680.dp).padding(20.dp, 16.dp, 20.dp, 28.dp)) {
      Box(Modifier.fillMaxWidth().background(cs.highest.copy(alpha = 0.55f), RoundedCornerShape(12.dp)).padding(14.dp, 10.dp)) { T("協議版本：$DISCLAIMER · 更新日期：2026-12-19", 12.5f, 600, cs.soft) }
      T("閱讀前的重要說明", 20f, 800, modifier = Modifier.padding(top = 16.dp, bottom = 12.dp))
      for ((h, t) in disclaimerBlocks) if (h) T(t, 16f, 700, modifier = Modifier.padding(top = 18.dp, bottom = 8.dp)) else BasicText(bold(tr(t)), Modifier.padding(bottom = 10.dp), textStyle(14f, color = cs.ink.copy(alpha = 0.9f), lineHeight = 1.65f))
    }
    Line()
    Row(Modifier.widthIn(max = 680.dp).padding(16.dp, 12.dp), Arrangement.spacedBy(12.dp)) {
      if (blocking) {
        YDButton("不同意並退出", ButtonKind.OUTLINE, Modifier.weight(1f)) { act?.finish() }
        YDButton(if (left > 0) "請閱讀協議（$left 秒）" else "我已閱讀並同意", modifier = Modifier.weight(1f), enabled = left == 0) { Prefs.set("disclaimerAcceptedVersion", DISCLAIMER) }
      } else YDButton("我知道了", modifier = Modifier.weight(1f)) { Nav.pop() }
    }
  }
}
/** 只認得 **粗體** */
private fun bold(s: String): AnnotatedString = buildAnnotatedString {
  s.replace("***", "**").split("**").forEachIndexed { i, p -> if (i % 2 == 1) withStyle(SpanStyle(fontWeight = FontWeight.Bold)) { append(p) } else append(p) }
}
