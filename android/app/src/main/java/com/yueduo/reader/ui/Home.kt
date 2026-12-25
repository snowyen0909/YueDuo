package com.yueduo.reader.ui

import android.content.ClipData
import android.content.ClipboardManager
import android.os.Build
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.platform.LocalContext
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
  Stage { if (Prefs.string("disclaimerAcceptedVersion") == DISCLAIMER) Home() else Disclaimer(true) }
}

/** 做好一頁才放上導覽列 */
private class Tab(val id: Int, val icon: String, val on: String, val name: String)
private val tabs = listOf(Tab(0, "auto_stories_outlined", "auto_stories", "書架"), Tab(1, "explore_outlined", "explore", "發現"), Tab(6, "travel_explore_outlined", "travel_explore", "瀏覽"), Tab(3, "hub_outlined", "hub", "書源"), Tab(5, "person_outline", "person", "我的"))
/** 編號和 iOS 版相同 */
object Tabs { const val EXPLORE = 1; const val SOURCES = 3; const val BROWSER = 6 }

@Composable
private fun Home() {
  Box(Modifier.fillMaxSize().background(cs.bg)) {
    var opened by remember { mutableStateOf(setOf(0)) }
    LaunchedEffect(AppState.tab) { opened = opened + AppState.tab }
    for (i in opened + AppState.tab) key(i) {
      val on = AppState.tab == i
      Box(Modifier.fillMaxSize().drawWithContent { if (on) drawContent() }.let { if (on) it else it.offset(x = 5000.dp) }) { when (i) { 0 -> ShelfView(); Tabs.EXPLORE -> ExploreView(); Tabs.SOURCES -> SourcesView(); Tabs.BROWSER -> com.yueduo.reader.browser.BrowserTab(); else -> SettingsView() } }
    }
    if (!ShelfSelect.active) MiniPlayer(Modifier.align(Alignment.BottomStart).navigationBarsPadding().padding(start = 16.dp, bottom = 84.dp))
    if (ShelfSelect.active) ShelfActionBar(Modifier.align(Alignment.BottomCenter)) else NavPill(Modifier.align(Alignment.BottomCenter))
  }
}
/** 浮在底部的膠囊導覽列 */
@Composable
private fun NavPill(modifier: Modifier) {
  Row(modifier.navigationBarsPadding().padding(20.dp, 0.dp, 20.dp, 10.dp).widthIn(max = 520.dp).fillMaxWidth().height(64.dp).shadow(12.dp, CircleShape).background(cs.navBg, CircleShape).block().padding(6.dp)) {
    for (t in tabs) {
      val i = t.id
      val on = AppState.tab == i
      val c = if (on) cs.navFg else cs.navFg.copy(alpha = 0.6f)
      Column(Modifier.weight(1f).fillMaxHeight().clip(CircleShape).background(cs.navFg.copy(alpha = if (on) 0.14f else 0f)).tap { AppState.tab = i }, Arrangement.spacedBy(2.dp, Alignment.CenterVertically), Alignment.CenterHorizontally) {
        Icon(if (on) t.on else t.icon, 22f, c)
        T(t.name, 11f, if (on) 700 else 500, c, lines = 1)
      }
    }
  }
}

// MARK: 我的

@Composable
private fun SettingsView() {
  AppState.tick
  Page("我的", back = false, big = true) {
    ListPage(96.dp) {
      WeekCard()
      GroupCard(
        { Row1("bookmark_border", "書籤與劃線", "${Bookmarks.all.size}") { Nav.push { MarksView() } } },
        { Row1("contrast", "外觀與配色", mapOf("light" to "日間", "dark" to "夜間")[Prefs.string("themeMode")] ?: "跟隨系統") { Nav.push { AppearanceView() } } },
        { Row1("font_download_outlined", "字體設定", CustomFonts.all.firstOrNull { it.family == Prefs.string("readerFont") }?.name ?: "系統字體") { Nav.push { FontView() } } },
        { Row1("headphones_outlined", "朗讀聲音", Voice.name(Voice.current)) { Nav.push { VoicesView() } } },
        { Row1("travel_explore_outlined", "瀏覽器", if (com.yueduo.reader.browser.AdBlocker.on) "去廣告" else "") { Nav.push { com.yueduo.reader.browser.BrowserSettings() } } },
        { Row1("translate_outlined", "介面語言", AppLocale.label) {
          val l = listOf("system" to "跟隨系統", "zh_Hant" to "繁體中文", "zh_Hans" to "簡體中文")
          Sheet.pick(l.map { null to it.second }, l.indexOfFirst { it.first == AppLocale.code }) { Prefs.set("appLanguage", l[it].first) }
        } },
        modifier = Modifier.padding(bottom = 14.dp))
      GroupCard({ Row1("cloud_outlined", "備份與同步", "") { Nav.push { BackupView() } } }, { Row1("info_outline", "關於・日誌", "v${BuildConfig.VERSION_NAME}") { Nav.push { AboutView() } } })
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
  Column(Modifier.padding(16.dp, 8.dp, 16.dp, 14.dp).fillMaxWidth().background(cs.heroBg, RoundedCornerShape(20.dp)).padding(18.dp, 14.dp)) {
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
      Row(Modifier.padding(horizontal = 16.dp), Arrangement.spacedBy(12.dp)) {
        for ((k, p) in listOf("paper" to Palette.paper, "plain" to Palette.plain)) {
          val s = if (cs.dark) p.night else p.day
          val on = p === Palette.current
          Column(Modifier.tap { Prefs.set("basePalette", k) }, Arrangement.spacedBy(6.dp), Alignment.CenterHorizontally) {
            Column(Modifier.size(64.dp, 60.dp).background(s.bg, RoundedCornerShape(16.dp)).border(if (on) 2.dp else 1.dp, if (on) cs.accent else cs.line, RoundedCornerShape(16.dp)).padding(12.dp), Arrangement.spacedBy(5.dp)) {
              Box(Modifier.size(34.dp, 8.dp).background(s.ink, CircleShape))
              Box(Modifier.size(24.dp, 8.dp).background(s.soft, CircleShape))
              Box(Modifier.size(18.dp, 8.dp).background(s.accent, CircleShape))
            }
            T(p.name, 12f, if (on) 700 else 400)
          }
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
  val head = "閱多 Android ${BuildConfig.VERSION_NAME} · ${Build.MANUFACTURER} ${Build.MODEL} · Android ${Build.VERSION.RELEASE}"
  val text = listOf(head, perf.joinToString("\n") { "${it.name}：最近 ${it.last.toInt()} ms，平均 ${it.average.toInt()}，最慢 ${it.worst.toInt()}（${it.count} 次）" }, Log.all.joinToString("\n"), crash?.let { "上次閃退：\n$it" } ?: "").filter { it.isNotBlank() }.joinToString("\n\n")
  Page("關於・日誌", actions = {
    YDButton("複製", ButtonKind.TEXT) { ctx.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("", text)); Toast.show("已複製") }
  }) {
    ListPage {
      GroupCard({ ListRow("免責協議", icon = "gavel_outlined".takeIf { it in iconMap } ?: "info_outline", trailing = { Icon("chevron_right", color = cs.soft) }) { Nav.push { Disclaimer(false) } } }, modifier = Modifier.padding(top = 8.dp))
      BasicText(text, Modifier.padding(20.dp), textStyle(12.5f, color = cs.soft, lineHeight = 1.6f))
    }
  }
}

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
