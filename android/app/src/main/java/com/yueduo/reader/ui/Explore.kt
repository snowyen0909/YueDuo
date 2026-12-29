package com.yueduo.reader.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.grid.*
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.yueduo.reader.AppState
import com.yueduo.reader.browser.Web
import com.yueduo.reader.core.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

/** 發現頁的狀態；放在外面，換分頁再回來不用重載 */
private object ExploreState {
  var url by mutableStateOf(KvStore.get("exploreSource") ?: "")
  var kinds by mutableStateOf<List<ExploreKind>>(emptyList())
  var info by mutableStateOf<Map<String, String>>(emptyMap())
  var selected by mutableStateOf<ExploreKind?>(null)
  var books by mutableStateOf<List<Book>>(emptyList())
  var loadingKinds by mutableStateOf(false)
  var loadingBooks by mutableStateOf(false)
  var ended by mutableStateOf(false)
  var open by mutableStateOf(true)
  var error by mutableStateOf<String?>(null)
  var check: SiteCheck? = null
  private var page = 1
  private var job: Job? = null
  private var shelf: Job? = null
  val source get() = AppState.exploreSources.let { l -> l.firstOrNull { it.url == url } ?: l.firstOrNull() }

  fun load(refresh: Boolean) {
    val s = source ?: return
    val old = selected?.title
    job?.cancel()
    shelf?.cancel()
    url = s.url
    loadingKinds = true
    loadingBooks = false
    error = null
    if (!refresh) { kinds = emptyList(); books = emptyList(); selected = null; open = true }
    info = KvStore.get("exploreInfo_${s.url}")?.let(Json::parse).asMap().mapValues { Json.text(it.value) }
    job = AppState.scope.launch {
      try {
        val t0 = System.nanoTime()
        val k = WebBook(s, ScriptWorker.explore).kinds(refresh)
        Perf.since("發現分類", t0)
        kinds = k
        info = k.filter { it.type == "select" || it.type == "text" }.associate { it.title to it.default } + info
        val c = k.filter { it.isCategory }
        (c.firstOrNull { it.title == old } ?: c.firstOrNull())?.let(::pick) ?: run { books = emptyList() }
      } catch (e: CancellationException) { throw e } catch (e: Exception) { error = e.say; check = e as? SiteCheck }
      loadingKinds = false
    }
  }
  fun run(action: String) {
    val s = source ?: return
    if (action.isBlank()) return
    KvStore.put("exploreInfo_${s.url}", Json.string(info))
    AppState.scope.launch { try { WebBook(s, ScriptWorker.explore).action(action, info) } catch (e: CancellationException) { throw e } catch (e: Exception) { Toast.show("執行失敗：${e.say}") } }
  }
  fun pick(k: ExploreKind) { selected = k; books = emptyList(); page = 1; ended = false; error = null; shelf?.cancel(); loadingBooks = false; more() }
  fun more() {
    val s = source ?: return
    val k = selected ?: return
    if (loadingBooks || ended) return
    loadingBooks = true
    shelf = AppState.scope.launch {
      try {
        val t0 = System.nanoTime()
        val l = WebBook(s, ScriptWorker.explore).explore(k.url, page)
        Perf.since("發現一頁書", t0)
        val have = books.map { it.id }.toHashSet()
        val n = l.filter { have.add(it.id) }
        books = books + n
        page++
        ended = n.isEmpty() || "page" !in k.url
      } catch (e: CancellationException) { throw e } catch (e: Exception) { error = e.say; check = e as? SiteCheck; ended = true }
      loadingBooks = false
    }
  }
}
fun refreshExplore() = ExploreState.load(true)

/** 發現：選書源 → 工具列與分類 → 書單 */
@Composable
fun ExploreView() {
  AppState.tick
  val m = ExploreState
  val aid = Aidoku.installed.filter { it.enabled }
  val none = AppState.exploreSources.isEmpty()
  val a = aid.firstOrNull { it.origin == m.url } ?: if (none) aid.firstOrNull() else null
  fun choose(u: String) { KvStore.put(if (Aidoku.isAidoku(u)) "exploreAidoku" else "exploreLegado", u.removePrefix(Aidoku.PREFIX)); KvStore.put("exploreSource", u); m.url = u; if (!Aidoku.isAidoku(u)) m.load(false) }
  var mixed by remember { mutableStateOf(KvStore.get("exploreMixed") == "1") }
  // 一般書源／綜合發現／Aidoku 切換，各自回到上次看的
  val modes: @Composable () -> Unit = { Row(Modifier.padding(end = 6.dp).background(cs.deep, CircleShape).padding(3.dp)) {
    for (v in listOfNotNull(if (none) null else 0, 1, if (aid.isEmpty()) null else 2)) { val on = (if (mixed) 1 else if (a != null) 2 else 0) == v; Box(Modifier.height(34.dp).clip(CircleShape).background(if (on) cs.card else Color.Transparent).tap {
      if (on) return@tap
      mixed = v == 1
      KvStore.put("exploreMixed", if (mixed) "1" else "0")
      if (v == 0 && a != null) choose(KvStore.get("exploreLegado")?.takeIf { u -> AppState.exploreSources.any { it.url == u } } ?: AppState.exploreSources[0].url)
      if (v == 2 && a == null) choose((aid.firstOrNull { it.id == KvStore.get("exploreAidoku") } ?: aid[0]).origin)
    }.padding(horizontal = 11.dp), Alignment.Center) { T(listOf("一般書源", "綜合發現", "Aidoku")[v], 13f, if (on) 700 else 400, if (on) cs.ink else cs.soft, lines = 1) } }
  } }
  if (mixed && (!none || aid.isNotEmpty())) return Page("發現", back = false, big = true, actions = modes) { DiscoverView() }
  if (a != null) return key(a.id) {
    var ask by remember { mutableIntStateOf(0) }
    Page("發現", back = false, big = true, actions = modes) {
      Row(Modifier.padding(16.dp, 0.dp, 16.dp, 10.dp), Arrangement.spacedBy(8.dp)) {
        Picker(a.name, if (a.novel) "小說" else "漫畫", false, Modifier.weight(1f)) { pickSource(emptyList(), aid, a.origin, ::choose) }
        RoundButton("search", "搜尋", 48.dp) { ask++ }
      }
      AidokuExplore(a, ask)
    }
  }
  val s = m.source
  if (s == null) { Box(Modifier.fillMaxSize().padding(bottom = 90.dp), Alignment.Center) { EmptyHint("explore_off_outlined", "沒有可用的發現頁", "匯入有「發現」的書源後，這裡會出現書單。") }; return }
  LaunchedEffect(s.url, Tabs.shown(Tabs.EXPLORE)) { if (Tabs.shown(Tabs.EXPLORE) && (m.url != s.url || m.kinds.isEmpty() && m.error == null && !m.loadingKinds)) m.load(false) }
  val listed = Prefs.string("exploreLayout") == "list"
  Page("發現", back = false, big = true, actions = modes) {
    LazyVerticalGrid(if (listed) GridCells.Fixed(1) else GridCells.Adaptive(94.dp), Modifier.fillMaxSize(), contentPadding = WindowInsets.navigationBars.asPaddingValues().let { PaddingValues(13.dp, 0.dp, 13.dp, it.calculateBottomPadding() + 96.dp) }) {
      val whole: LazyGridItemSpanScope.() -> GridItemSpan = { GridItemSpan(maxLineSpan) }
      item(span = whole) { Row(Modifier.padding(3.dp, 0.dp, 3.dp, 10.dp), Arrangement.spacedBy(8.dp)) {
        Picker(s.name, s.groups.firstOrNull() ?: "", m.loadingKinds, Modifier.weight(1f)) { pickSource(AppState.exploreSources, emptyList(), s.url, ::choose) }
        RoundButton(if (listed) "grid_view_outlined" else "view_agenda_outlined", "切換版面", 48.dp) { Prefs.set("exploreLayout", if (listed) "grid" else "list") }
        RoundButton("search", "搜尋", 48.dp) { Nav.push { SearchView() } }
        RoundButton("refresh", "重新整理", 48.dp) { m.load(true) }
      } }
      val items = m.kinds.filter { it.title.isNotBlank() && it.title.trim() != "--" }
      if (items.isNotEmpty()) item(span = whole) {
        if (m.open) Column(Modifier.padding(3.dp, 6.dp, 3.dp, 4.dp), horizontalAlignment = Alignment.CenterHorizontally) {
          FlowColumns(items.map(::columns)) { for (k in items) KindCell(k) }
          if (m.selected != null) YDButton("收起分類", ButtonKind.TEXT, icon = "expand_less") { m.open = false }
        } else Row(Modifier.padding(3.dp, 6.dp, 3.dp, 2.dp).clip(RoundedCornerShape(22.dp)).background(cs.deep).press { m.open = true }.padding(18.dp, 12.dp, 14.dp, 12.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
          Icon("category_outlined", 18f, cs.soft)
          T(m.selected?.title ?: "選擇分類", 14f, 700, modifier = Modifier.weight(1f), lines = 1)
          T("全部分類", 13f, color = cs.soft)
          Icon("expand_more", color = cs.soft)
        }
      }
      if (m.books.isEmpty()) item(span = whole) { Box(Modifier.fillMaxWidth().padding(top = 60.dp), Alignment.Center) {
        if (m.error != null) EmptyHint("cloud_off", "載入失敗", m.error) {
          fun again() { m.selected?.let(m::pick) ?: m.load(false) }
          val c = m.check
          if (c != null) YDButton("去驗證") { AppState.scope.launch { if (Web.challenge(c.url, c.userAgent)) again() } } else YDButton("重試", ButtonKind.OUTLINE) { again() }
        }
        else if (m.loadingBooks || m.loadingKinds) Spinner() else EmptyHint("inbox_outlined", if (m.selected == null) "選一個分類開始" else "這個分類沒有內容", if (m.selected == null && m.kinds.isNotEmpty()) "有些書源要先登入或設定才有書單。" else null)
      } } else {
        item(span = whole) { T(m.selected?.title ?: "", 16f, 700, modifier = Modifier.padding(7.dp, 12.dp, 7.dp, 4.dp)) }
        itemsIndexed(m.books, key = { _, b -> b.id }) { i, b ->
          if (i >= m.books.size - 9) LaunchedEffect(m.books.size) { m.more() }
          if (listed) BookCard(b) else Column(Modifier.tap { Nav.push { DetailView(b) } }.padding(7.dp, 8.dp)) {
            BoxWithConstraints(Modifier.fillMaxWidth()) { BookCover(b, maxWidth) }
            T(b.name, 13f, 600, modifier = Modifier.padding(top = 8.dp).heightIn(min = 35.dp), lines = 2)
            T(b.author, 11f, color = cs.soft, modifier = Modifier.padding(top = 2.dp), lines = 1)
          }
        }
        if (!m.ended) item(span = whole) { Box(Modifier.fillMaxWidth().padding(24.dp), Alignment.Center) { Spinner(24.dp, 2.dp) } }
      }
    }
  }
}
@Composable
private fun Picker(name: String, kind: String, busy: Boolean, modifier: Modifier, tap: () -> Unit) = Row(modifier.height(48.dp).clip(RoundedCornerShape(14.dp)).background(cs.card).press(f = tap).padding(horizontal = 12.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
  val hue = name.fold(0) { a, c -> (a * 31 + c.code) % 360 }.toFloat()
  Box(Modifier.size(26.dp).background(Color.hsl(hue, 0.32f, 0.36f), RoundedCornerShape(7.dp)), Alignment.Center) { T(name.take(1), 13f, 600, Color.White) }
  T(name, 14.5f, 600, modifier = Modifier.weight(1f), lines = 1)
  if (busy) Spinner(16.dp, 2.dp)
  T(kind, 11.5f, color = cs.soft, lines = 1, modifier = Modifier.widthIn(max = 80.dp))
  Icon("expand_more", 20f, cs.soft)
}
/** 0 依文字寬度，其餘是一行幾欄（書源可以指定比例，同 Legado） */
private fun columns(k: ExploreKind) = if (k.basis >= 1) 1 else if (k.basis > 0) (1 / k.basis).toInt().coerceIn(1, 5) else if (k.type == "select" || k.type == "text") 1 else if (k.type == "button" || k.type == "toggle" || k.isScriptLink) 2 else if (k.isCategory) 0 else 1

@Composable
private fun KindCell(k: ExploreKind) {
  val m = ExploreState
  when (k.type) {
    "select" -> {
      val v = m.info[k.title] ?: k.default
      Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(cs.deep).press { Sheet.pick(k.chars.map { null to it }, k.chars.indexOf(v)) { m.info = m.info + (k.title to k.chars[it]); m.run(k.action) } }.padding(12.dp, 6.dp, 8.dp, 6.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) { T(k.title, 11f, color = cs.soft); T(v.ifEmpty { k.label }, 16f, lines = 1) }
        Icon("arrow_drop_down", color = cs.soft)
      }
    }
    "text" -> InputBox(m.info[k.title] ?: k.default, k.label, icon = "edit_outlined", done = { m.run(k.action) }) { m.info = m.info + (k.title to it) }
    "button", "toggle" -> YDButton(k.label, ButtonKind.NEUTRAL, Modifier.fillMaxWidth(), height = 42) { m.run(k.action) }
    else -> if (k.isScriptLink) YDButton(k.title, ButtonKind.OUTLINE, Modifier.fillMaxWidth(), icon = "open_in_new", height = 42) { m.run(k.url) } else {
      val head = !k.isCategory
      val on = !head && m.selected?.let { it.title == k.title && it.url == k.url } == true
      Box(Modifier.heightIn(min = 42.dp).clip(RoundedCornerShape(21.dp)).background(if (on) cs.accent else cs.highest.copy(alpha = if (head) 0.6f else 1f)).press(!head) { m.pick(k); m.open = false }.padding(16.dp, 8.dp), Alignment.Center) { T(k.title, 15f, if (head) 700 else 500, if (on) cs.accent.on else if (head) cs.soft else cs.ink, align = TextAlign.Center) }
    }
  }
}

/** 清單卡片 */
@Composable
fun BookCard(b: Book) {
  Row(Modifier.padding(3.dp, 5.dp).fillMaxWidth().clip(RoundedCornerShape(20.dp)).background(cs.card).press { Nav.push { DetailView(b) } }.padding(12.dp), Arrangement.spacedBy(14.dp)) {
    BookCover(b, 70.dp)
    Column(Modifier.weight(1f)) {
      T(b.name, 16f, 700, lines = 1)
      T(b.author, 12.5f, 600, cs.accent, Modifier.padding(top = 3.dp), lines = 1)
      Kinds(b.kind, 3)
      if (b.intro.isNotEmpty()) T(HtmlText.clean(b.intro), 12.5f, color = cs.soft, modifier = Modifier.padding(top = 6.dp), lines = 2, lineHeight = 1.5f)
    }
  }
}
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun Kinds(kind: String, n: Int, color: Color? = null) {
  val l = kind.parts("[,，\\s]+").filter { it.isNotEmpty() && ':' !in it }.take(n)
  if (l.isNotEmpty()) FlowRow(Modifier.padding(top = 6.dp), Arrangement.spacedBy(4.dp), Arrangement.spacedBy(4.dp)) { for (k in l) Tag(k, color) }
}

/** 挑書源：可打字、可依類型篩選 */
private fun pickSource(all: List<BookSource>, aid: List<AidokuSource>, current: String, f: (String) -> Unit) = Sheet.show(0.75f) {
  class Item(val id: String, val name: String, val note: String, val type: Int, val find: String)
  val l = all.map { Item(it.url, it.name, it.group, if (it.type == 3) 0 else it.type, it.name + "\n" + it.group + "\n" + it.url) } + aid.map { Item(it.origin, it.name, (listOf(if (it.novel) "小說" else "漫畫") + it.languages.map(::langName)).joinToString(" · "), if (it.novel) 0 else 2, it.name + "\n" + it.id) }
  var q by remember { mutableStateOf("") }
  var type by remember { mutableIntStateOf(KvStore.get("explorePickType")?.toIntOrNull() ?: -1) }
  val have = l.map { it.type }.toSet()
  val t = if (type in have) type else -1
  Box(Modifier.padding(16.dp, 0.dp, 16.dp, 8.dp)) { InputBox(q, "搜尋 ${l.size} 個書源", icon = "search") { q = it } }
  if (have.size > 1) ChipRow(Modifier.padding(bottom = 6.dp)) { for ((k, n) in listOf(-1 to "全部", 0 to "小說", 1 to "聽書", 2 to "漫畫", 4 to "影片")) if (k < 0 || k in have) Chip(n, t == k) { type = k; KvStore.put("explorePickType", "$k") } }
  LazyColumn(Modifier.fillMaxSize()) {
    items(l.filter { s -> (t < 0 || s.type == t) && (q.isBlank() || s.find.contains(q.trim(), true)) }, key = { it.id }) { s ->
      ListRow(s.name, s.note, if (s.id == current) "radio_button_checked" else "radio_button_unchecked", if (s.id == current) cs.accent else null, lines = 1) { Nav.close { f(s.id) } }
    }
  }
}
