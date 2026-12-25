package com.yueduo.reader.ui

import android.graphics.Bitmap
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.grid.*
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.yueduo.reader.App
import com.yueduo.reader.AppState
import com.yueduo.reader.browser.Web
import com.yueduo.reader.browser.WebRequest
import com.yueduo.reader.core.*
import kotlinx.coroutines.*
import java.io.File
import java.util.Locale

// MARK: 發現

private sealed interface ATab { data object Home : ATab; data class Listing(val l: AListing) : ATab; data object All : ATab }

/** 上方分頁：首頁／各清單／全部，右邊「設定」。[ask] 每加一次就打開搜尋框 */
@Composable
fun AidokuExplore(source: AidokuSource, ask: Int = 0) {
  var tabs by remember { mutableStateOf<List<ATab>>(emptyList()) }
  var tab by remember { mutableStateOf<ATab?>(null) }
  var error by remember { mutableStateOf<Exception?>(null) }
  var query by remember { mutableStateOf("") }
  var filters by remember { mutableStateOf<Map<String, AFilter>>(emptyMap()) }
  var turn by remember { mutableIntStateOf(0) }
  var again by remember { mutableIntStateOf(0) }
  val all = remember(source.id, source.version) { Aidoku.filters(source) }
  LaunchedEffect(source.id, again) {
    error = null; tab = null; tabs = emptyList(); filters = emptyMap(); query = ""
    try {
      val rt = Aidoku.runtime(source.id)
      tabs = (if (rt.has("get_home")) listOf(ATab.Home) else emptyList()) + Aidoku.listings(source).map { ATab.Listing(it) } + ATab.All
      tab = tabs[0]
    } catch (e: CancellationException) { throw e } catch (e: Exception) { error = e }
  }
  LaunchedEffect(ask) { if (ask > 0) Dialog.prompt("在「${source.name}」搜尋", query, "書名、作者", "搜尋", empty = true) { query = it; tab = ATab.All } }
  Column(Modifier.fillMaxSize()) {
    Row(Modifier.height(44.dp), verticalAlignment = Alignment.CenterVertically) {
      Row(Modifier.weight(1f).horizontalScroll(rememberScrollState()).padding(start = 20.dp, end = 8.dp), Arrangement.spacedBy(18.dp)) {
        for (t in tabs) {
          val on = t == tab
          Column(Modifier.width(IntrinsicSize.Max).height(44.dp).tap { tab = t }, horizontalAlignment = Alignment.CenterHorizontally) {
            Box(Modifier.weight(1f), Alignment.Center) { T(when (t) { is ATab.Home -> "首頁"; is ATab.Listing -> t.l.name; is ATab.All -> if (query.isEmpty()) "全部" else "搜尋「$query」" }, 15f, if (on) 700 else 400, if (on) cs.ink else cs.soft, lines = 1) }
            Box(Modifier.fillMaxWidth().height(2.dp).background(if (on) cs.ink else androidx.compose.ui.graphics.Color.Transparent))
          }
        }
      }
      @Composable fun Tool(i: String, t: String, f: () -> Unit) = Row(Modifier.padding(start = 6.dp, bottom = 6.dp).clip(RoundedCornerShape(10.dp)).background(cs.deep).press(f = f).padding(12.dp, 8.dp), Arrangement.spacedBy(5.dp), Alignment.CenterVertically) { Icon(i, 16f); T(t, 13f, 600, lines = 1) }
      if (tab == ATab.All && all.isNotEmpty()) Tool("category_outlined", if (filters.isEmpty()) "篩選" else "篩選 ${filters.size}") { filterSheet(all, filters) { filters = it } }
      Tool("tune", "設定") { Nav.sheet(Layer(Layer.Kind.SHEET, height = 0.82f, gone = { turn++ }) { Column(Modifier.fillMaxSize()) { T(source.name, 17f, 700, modifier = Modifier.padding(20.dp, 0.dp, 20.dp, 8.dp)); AidokuForm(source) } }) }
      Spacer(Modifier.width(16.dp))
    }
    Line()
    val e = error
    if (e != null) Failure(e) { again++ } else when (val t = tab) {
      null -> Box(Modifier.fillMaxSize(), Alignment.Center) { Spinner() }
      is ATab.Home -> key(turn) { AidokuHome(source) }
      is ATab.Listing -> AidokuBooks("${source.id}|${t.l.id}|$turn") { Aidoku.list(source, t.l, it) }
      is ATab.All -> AidokuBooks("${source.id}|$query|${filters.hashCode()}|$turn") { Aidoku.search(source, query, it, filters.values.toList()) }
    }
  }
}

@Composable
private fun Failure(e: Exception, retry: () -> Unit) = Box(Modifier.fillMaxWidth().padding(top = 40.dp), Alignment.Center) {
  EmptyHint("error_outline", "載入失敗", e.say) { val c = e as? SiteCheck; if (c != null) YDButton("去驗證") { AppState.scope.launch { if (Web.challenge(c.url, c.userAgent)) retry() } } else YDButton("重試", ButtonKind.OUTLINE, tap = retry) }
}
/** 封面在上、書名在下的一格 */
@Composable
private fun Tile(b: Book, modifier: Modifier = Modifier, tap: (() -> Unit)? = { Nav.push { DetailView(b) } }) = Column(modifier.let { if (tap != null) it.tap(tap) else it }) {
  BoxWithConstraints(Modifier.fillMaxWidth()) { BookCover(b, maxWidth) }
  T(b.name, 13f, 600, modifier = Modifier.padding(top = 8.dp).heightIn(min = 35.dp), lines = 2)
  if (b.author.isNotEmpty()) T(b.author, 11f, color = cs.soft, modifier = Modifier.padding(top = 2.dp), lines = 1)
}

/** 一格一格的書，捲到底載下一頁 */
@Composable
private fun AidokuBooks(id: String, fetch: suspend (Int) -> Pair<List<Book>, Boolean>) = key(id) {
  var books by remember { mutableStateOf<List<Book>>(emptyList()) }
  var page by remember { mutableIntStateOf(1) }
  var more by remember { mutableStateOf(true) }
  var busy by remember { mutableStateOf(false) }
  var error by remember { mutableStateOf<Exception?>(null) }
  val scope = rememberCoroutineScope()
  fun next() {
    if (busy || !more) return
    busy = true
    error = null
    scope.launch {
      try {
        val (l, m) = fetch(page)
        val have = books.map { it.id }.toHashSet()
        val fresh = l.filter { have.add(it.id) }
        books = books + fresh
        page++
        more = m && fresh.isNotEmpty()
      } catch (e: CancellationException) { throw e } catch (e: Exception) { error = e }
      busy = false
    }
  }
  LaunchedEffect(Unit) { next() }
  LazyVerticalGrid(GridCells.Adaptive(94.dp), Modifier.fillMaxSize(), contentPadding = PaddingValues(9.dp, 8.dp, 9.dp, 110.dp)) {
    itemsIndexed(books, key = { _, b -> b.id }) { i, b ->
      if (i >= books.size - 6) LaunchedEffect(books.size) { next() }
      Tile(b, Modifier.padding(7.dp, 8.dp))
    }
    item(span = { GridItemSpan(maxLineSpan) }) { Box(Modifier.fillMaxWidth().padding(16.dp), Alignment.Center) { val e = error; if (e != null) Failure(e) { next() } else if (busy) Spinner(24.dp, 2.dp) else if (books.isEmpty()) EmptyHint("inbox_outlined", "沒有結果") } }
  }
}

/** 書源自己排的首頁 */
@Composable
private fun AidokuHome(source: AidokuSource) {
  var sections by remember { mutableStateOf<List<AHomeSection>>(emptyList()) }
  var busy by remember { mutableStateOf(true) }
  var error by remember { mutableStateOf<Exception?>(null) }
  var again by remember { mutableIntStateOf(0) }
  LaunchedEffect(again) {
    busy = true
    error = null
    try { sections = Aidoku.runtime(source.id).home { p -> launch { if (busy) sections = p } } } catch (e: CancellationException) { throw e } catch (e: Exception) { error = e }
    busy = false
  }
  val e = error
  if (e != null && sections.all { it.isEmpty }) return Failure(e) { again++ }
  LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(top = 10.dp, bottom = 110.dp), verticalArrangement = Arrangement.spacedBy(20.dp)) {
    items(sections.filter { !it.isEmpty }) { Section(source, it) }
    if (busy) item { Box(Modifier.fillMaxWidth().padding(24.dp), Alignment.Center) { Spinner() } }
  }
}
private fun ALink.book(s: AidokuSource): Book = manga?.let { m -> Aidoku.book(s, m).let { it.copy(name = it.name.ifEmpty { title }, coverUrl = it.coverUrl.ifEmpty { image ?: "" }) } } ?: Book(origin = s.origin, bookUrl = image ?: title, name = title, coverUrl = image ?: "")
private fun ALink.open(s: AidokuSource): (() -> Unit)? = when {
  manga != null -> ({ Nav.push { DetailView(book(s)) } })
  listing != null -> ({ Nav.push { AidokuPlace(s, listing.name, listing) } })
  url != null -> ({ Web.open(WebRequest(url, title)) })
  else -> null
}
@Composable
private fun Section(s: AidokuSource, x: AHomeSection) = Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
  if (!x.title.isNullOrEmpty()) Row(Modifier.padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
    Column(Modifier.weight(1f), Arrangement.spacedBy(2.dp)) { T(x.title, 18f, 700, serif = true); if (!x.subtitle.isNullOrEmpty()) T(x.subtitle, 12f, color = cs.soft) }
    x.listing?.let { l -> YDButton("更多", ButtonKind.TEXT, height = 30) { Nav.push { AidokuPlace(s, l.name, l) } } }
  }
  @Composable fun Row1(b: Book, title: String, note: String?, n: Int?, f: (() -> Unit)?) = Row(Modifier.fillMaxWidth().let { if (f != null) it.press(f = f) else it }.padding(16.dp, 6.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
    if (n != null) T("$n", 17f, 800, if (n <= 3) cs.accent else cs.soft, Modifier.width(26.dp))
    BookCover(b, 46.dp, radius = 5.dp)
    Column(Modifier.weight(1f), Arrangement.spacedBy(3.dp)) { T(title, 15f, 600, lines = 1); if (!note.isNullOrEmpty()) T(note, 12f, color = cs.soft, lines = 1) }
  }
  @Composable fun Chips(w: Dp, l: List<Pair<String, (() -> Unit)?>>) = BoxWithConstraints(Modifier.padding(horizontal = 16.dp)) {
    val n = maxOf(((maxWidth + 8.dp) / (w + 8.dp)).toInt(), 1)
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
      for (r in l.chunked(n)) Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        for ((t, f) in r) Box(Modifier.weight(1f).clip(RoundedCornerShape(10.dp)).background(cs.deep).press(f != null) { f?.invoke() }.padding(6.dp, 9.dp), Alignment.Center) { T(t, 13f, 500, lines = 1) }
        repeat(n - r.size) { Spacer(Modifier.weight(1f)) }
      }
    }
  }
  when (x.kind) {
    0, 2 -> LazyRow(contentPadding = PaddingValues(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) { items(x.links) { l -> Tile(l.book(s), Modifier.width(if (x.kind == 0) 150.dp else 104.dp), l.open(s)) } }
    1 -> LazyRow(contentPadding = PaddingValues(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) { items(x.mangas) { Tile(Aidoku.book(s, it), Modifier.width(150.dp)) } }
    3 -> Column { x.links.forEachIndexed { i, l -> Row1(l.book(s), l.title, l.subtitle, if (x.ranking) i + 1 else null, l.open(s)) } }
    4 -> Column { for ((m, c) in x.latest) Aidoku.book(s, m).let { b -> Row1(b, b.name, c.displayTitle, null) { Nav.push { DetailView(b) } } } }
    5 -> Chips(80.dp, x.filters.map { (t, f) -> t to { Nav.push { AidokuPlace(s, t, null, f ?: emptyList()) } } })
    else -> Chips(120.dp, x.links.map { it.title to it.open(s) })
  }
}

/** 首頁的「更多」和分類標籤點進去的清單 */
@Composable
private fun AidokuPlace(s: AidokuSource, title: String, l: AListing?, f: List<AFilter> = emptyList()) = Page(title) { AidokuBooks(title) { p -> if (l != null) Aidoku.list(s, l, p) else Aidoku.search(s, "", p, f) } }

private fun filterSheet(all: List<AidokuFilter>, old: Map<String, AFilter>, done: (Map<String, AFilter>) -> Unit) {
  var d by mutableStateOf(old)
  fun put(f: AidokuFilter, v: AFilter?) { d = if (v == null) d - f.id else d + (f.id to v) }
  Sheet.show(0.8f) {
    Row(Modifier.padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
      YDButton("清除", ButtonKind.TEXT) { d = emptyMap() }
      Box(Modifier.weight(1f), Alignment.Center) { T("篩選", 17f, 700) }
      YDButton("完成", ButtonKind.TEXT) { Nav.close { done(d) } }
    }
    Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(bottom = 24.dp)) {
      for (f in all) when (f.type) {
        "select" -> { val at = (d[f.id] as? AFilter.Select)?.let { v -> f.options.indices.firstOrNull { f.value(it) == v.value } } ?: f.index; ListRow(f.title, trailing = { T(f.options[at], 14f, color = cs.soft, lines = 1, modifier = Modifier.widthIn(max = 180.dp)) }) { Sheet.pick(f.options.map { null to it }, at) { put(f, if (it == f.index) null else AFilter.Select(f.id, f.value(it))) } } }
        "sort" -> {
          val v = d[f.id] as? AFilter.Sort ?: AFilter.Sort(f.id, f.index, f.ascending)
          ListRow(f.title, trailing = { T(f.options.getOrElse(v.index) { "" }, 14f, color = cs.soft, lines = 1) }) { Sheet.pick(f.options.map { null to it }, v.index) { put(f, v.copy(index = it)) } }
          SwitchRow("由小到大", on = v.ascending) { put(f, v.copy(ascending = it)) }
        }
        "check" -> SwitchRow(f.title, on = f.id in d) { put(f, if (it) AFilter.Check(f.id, 1) else null) }
        "multi-select" -> Many(f.title, f.options.indices.map { f.value(it) to f.options[it] }, (d[f.id] as? AFilter.Multi)?.on ?: emptyList()) { put(f, if (it.isEmpty()) null else AFilter.Multi(f.id, it, emptyList())) }
        else -> Box(Modifier.padding(16.dp, 6.dp)) { Labeled(f.title, (d[f.id] as? AFilter.Text)?.value ?: "") { put(f, if (it.isEmpty()) null else AFilter.Text(f.id, it)) } }
      }
    }
  }
}
/** 可以展開、選好幾個 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Many(title: String, all: List<Pair<String, String>>, on: List<String>, set: (List<String>) -> Unit) {
  var open by remember { mutableStateOf(false) }
  ListRow(title, trailing = { Row(verticalAlignment = Alignment.CenterVertically) { if (on.isNotEmpty()) T("${on.size}", 13f, color = cs.soft); Icon(if (open) "expand_less" else "expand_more", color = cs.soft) } }) { open = !open }
  if (open) FlowRow(Modifier.padding(18.dp, 0.dp, 18.dp, 12.dp), Arrangement.spacedBy(8.dp), Arrangement.spacedBy(8.dp)) { for ((k, t) in all) Chip(t, k in on) { set(if (k in on) on - k else on + k) } }
}

// MARK: 書源設定

/** 依書源的 settings.json 產生 */
@Composable
fun AidokuForm(s: AidokuSource) {
  val items = remember(s.id) { Aidoku.settings(s) }
  var version by remember { mutableIntStateOf(0) }
  var busy by remember { mutableStateOf(false) }
  version
  val set = remember(s.id) { AidokuSettings(s.id).also { it.register(items) } }
  fun text(i: Map<String, Any?>, k: String) = Json.text(i[k])
  fun strings(i: Map<String, Any?>, k: String) = i[k].asList().map { Json.text(it) }
  fun title(i: Map<String, Any?>) = text(i, "title").ifEmpty { text(i, "key") }
  fun value(i: Map<String, Any?>): Any? = set.get(text(i, "key")) ?: strings(i, "values").firstOrNull()?.let { if (text(i, "type") == "multi-select") emptyList<String>() else it }
  fun put(i: Map<String, Any?>, v: Any?) {
    set.set(text(i, "key"), v)
    version++
    val n = text(i, "notification")
    if (n.isNotEmpty()) AppState.scope.launch { runCatching { Aidoku.runtime(s.id).notify(n) } }
  }
  fun work(ok: String, bad: String, f: suspend () -> Boolean) {
    busy = true
    AppState.scope.launch {
      try { Toast.show(if (f()) ok else bad) } catch (e: CancellationException) { throw e } catch (e: Exception) { Toast.show(e.say) }
      busy = false
      version++
    }
  }
  /** 要先登入或先開某個開關才能用 */
  fun allowed(i: Map<String, Any?>): Boolean {
    val r = text(i, "requires").ifEmpty { return true }
    items.firstOrNull { text(it, "key") == r && text(it, "type") == "login" }?.let { return Aidoku.loginName(s, it) != null }
    val v = items.firstOrNull { text(it, "key") == r }?.let(::value) ?: set.get(r)
    return v == true || (v as? String)?.isNotEmpty() == true
  }
  fun press(i: Map<String, Any?>) = work("已執行", "") { Aidoku.runtime(s.id).notify(text(i, "notification").ifEmpty { text(i, "key") }); true }
  fun signIn(i: Map<String, Any?>) {
    when (text(i, "method")) {
      "", "basic" -> {
        var u by mutableStateOf("")
        var p by mutableStateOf("")
        Dialog.show(title(i), listOf(Dialog.Action("取消"), Dialog.Action("登入", true, enabled = { u.isNotBlank() }) { work("登入成功", "登入失敗：帳號或密碼不對") { Aidoku.basicLogin(s, i, u.trim(), p) } })) {
          Column(verticalArrangement = Arrangement.spacedBy(10.dp)) { Labeled(if (i["useEmail"] == true) "電子郵件" else "帳號", u) { u = it }; Labeled("密碼", p, true) { p = it }; T("帳號只存在這台裝置。", 12f, color = cs.soft) }
        }
      }
      "oauth" -> work("已登入", "還沒登入") { Aidoku.oauth(s, i) { u, scheme -> Web.await(u, title(i), scheme = scheme) } }
      else -> {
        val u = (set.get(text(i, "urlKey")) as? String)?.takeIf { it.startsWith("http") } ?: text(i, "url").ifEmpty { s.urls.firstOrNull() ?: return }
        val keys = Json.string(strings(i, "localStorageKeys"))
        work("登入成功", "還沒登入成功，請再試一次") {
          val r = Web.await(u, title(i), script = "JSON.stringify($keys.reduce(function(o,k){var v=localStorage.getItem(k);if(v!==null)o[k]=v;return o},{}))") ?: return@work false
          Aidoku.webLogin(s, i, CookieStore.parse(CookieStore.get(u)), Json.parse(r).asMap().mapValues { Json.text(it.value) })
        }
      }
    }
  }
  Box {
    ListPage {
      Column(Modifier.padding(horizontal = 16.dp).clip(RoundedCornerShape(16.dp)).background(cs.card)) {
        for (i in items) Box(Modifier.alpha(if (allowed(i)) 1f else 0.4f)) {
          val t = title(i)
          val ok = allowed(i) && !busy
          when (text(i, "type")) {
            "header" -> Box(Modifier.padding(18.dp, 18.dp, 18.dp, 4.dp)) { SectionLabel(t) }
            "footer" -> T(t, 12f, color = cs.soft, modifier = Modifier.padding(18.dp, 4.dp))
            "switch", "toggle" -> SwitchRow(t, text(i, "subtitle"), on = value(i) == true) { if (ok) put(i, it) }
            "select", "picker" -> { val v = strings(i, "values"); val n = strings(i, "titles"); val at = v.indexOf(Json.text(value(i))); val name = { k: Int -> n.getOrNull(k) ?: v.getOrNull(k)?.let { if (text(i, "key") == "language") langName(it) else it } ?: "" }; ListRow(t, trailing = { T(name(at), 14f, color = cs.soft, lines = 1, modifier = Modifier.widthIn(max = 180.dp)) }) { if (ok) Sheet.pick(v.indices.map { null to name(it) }, at) { put(i, v[it]) } } }
            "segment" -> { val o = strings(i, "options"); Column(Modifier.padding(18.dp, 10.dp), Arrangement.spacedBy(8.dp)) { T(t, 16f, 600); Segmented(o.indices.map { it to o[it] }, (value(i) as? Int) ?: 0) { if (ok) put(i, it) } } }
            "multi-select" -> { val v = strings(i, "values"); val n = strings(i, "titles"); Column { Many(t, v.indices.map { v[it] to (n.getOrNull(it) ?: if (text(i, "key") == "languages") langName(v[it]) else v[it]) }, value(i).asList().map { Json.text(it) }) { if (ok) put(i, it) } } }
            "editable-list" -> { val l = value(i).asList().map { Json.text(it) }; Column { ListRow(t, trailing = { IconButton("add", "新增") { if (ok) Dialog.prompt("新增", hint = text(i, "placeholder"), ok = "新增") { w -> if (w !in l) put(i, l + w) } } }); for (w in l) ListRow(w, trailing = { IconButton("close", "刪除", 18f, cs.soft) { put(i, l - w) } }) } }
            "text" -> Box(Modifier.padding(16.dp, 6.dp)) { Labeled(t, Json.text(value(i)), i["secure"] == true) { set.set(text(i, "key"), it); version++ } }
            "stepper" -> {
              fun n(k: String) = (i[k] as? Number)?.toDouble()
              val v = (value(i) as? Number)?.toDouble() ?: n("minimumValue") ?: 0.0
              fun by(d: Double) { if (ok) put(i, (v + d * (n("stepValue") ?: 1.0)).coerceIn(n("minimumValue") ?: -1e6, n("maximumValue") ?: 1e6)) }
              ListRow(t, trailing = { Row(verticalAlignment = Alignment.CenterVertically) { IconButton("remove", "減少") { by(-1.0) }; T(Json.text(v), 15f, 600); IconButton("add", "增加") { by(1.0) } } })
            }
            "button" -> { val red = i["destructive"] == true; ListRow(t, titleColor = if (red) cs.error else cs.accent) { if (!ok) return@ListRow; if (i["confirmTitle"] != null || i["confirmText"] != null) Dialog.confirm(text(i, "confirmTitle").ifEmpty { t }, filled(i["confirmText"]), danger = red) { press(i) } else press(i) } }
            "link" -> ListRow(t, trailing = { Icon("open_in_new", 18f, cs.soft) }) { Web.open(WebRequest(text(i, "url"), t)) }
            "login" -> { val name = Aidoku.loginName(s, i); if (name != null) ListRow(if (name.isEmpty()) "登出" else "登出（$name）", titleColor = cs.error) { if (ok) work("已登出", "") { Aidoku.logout(s, i); true } } else ListRow(t, titleColor = cs.accent) { if (ok) signIn(i) } }
            else -> ListRow(t)
          }
        }
        s.urls.firstOrNull { it.startsWith("http") }?.let { u -> ListRow("通過網站的真人驗證", icon = "verified_user_outlined") { AppState.scope.launch { Web.challenge(u, VerifiedHosts.ua(u) ?: Http.userAgent) } } }
      }
    }
    if (busy) Box(Modifier.matchParentSize(), Alignment.Center) { Spinner() }
  }
}

// MARK: 安裝與管理

private val langs = mapOf("zh" to "中文", "zh-hans" to "簡體中文", "zh-hant" to "繁體中文", "en" to "英文", "ja" to "日文", "ko" to "韓文", "multi" to "多語", "es" to "西班牙文", "fr" to "法文", "de" to "德文", "pt" to "葡萄牙文", "pt-br" to "葡萄牙文", "ru" to "俄文", "vi" to "越南文", "id" to "印尼文", "th" to "泰文", "it" to "義大利文", "ar" to "阿拉伯文", "tr" to "土耳其文", "pl" to "波蘭文")
fun langName(l: String): String = langs[l.lowercase()] ?: Locale.forLanguageTag(l).getDisplayName(Locale.TAIWAN).ifEmpty { l }

@Composable
private fun SourceIcon(key: String, load: suspend () -> ByteArray?) {
  var img by remember(key) { mutableStateOf<Bitmap?>(null) }
  LaunchedEffect(key) { img = withContext(Dispatchers.IO) { try { load()?.let { Covers.decode(it, 160) } } catch (e: CancellationException) { throw e } catch (_: Exception) { null } } }
  Box(Modifier.size(40.dp).clip(RoundedCornerShape(10.dp)), Alignment.Center) { img?.let { Image(it.asImageBitmap(), null, Modifier.fillMaxSize()) } ?: Icon("extension_outlined", color = cs.soft) }
}

private class RepoState(val url: String, val repo: AidokuRepo?, val error: String)

@Composable
fun AidokuSourcesView(start: Int = 0) {
  AppState.tick
  var tab by remember { mutableIntStateOf(start) }
  var repos by remember { mutableStateOf<List<RepoState>?>(null) }
  var turn by remember { mutableIntStateOf(0) }
  LaunchedEffect(turn) {
    repos = null
    repos = coroutineScope { Aidoku.repos.map { u -> async { try { RepoState(u, Aidoku.repo(u), "") } catch (e: CancellationException) { throw e } catch (e: Exception) { RepoState(u, null, e.say) } } }.awaitAll() }
  }
  fun edit() {
    var t by mutableStateOf(Aidoku.repos.joinToString("\n"))
    Dialog.show("書源清單網址", listOf(Dialog.Action("取消"), Dialog.Action("儲存", true) { Aidoku.repos = t.split('\n').map { it.trim() }.filter { it.isNotEmpty() }.distinct(); turn++ })) {
      Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        T("一行一個書源清單網址。", 13f)
        BasicTextField(t, { t = it }, Modifier.fillMaxWidth().background(cs.deep, RoundedCornerShape(14.dp)).padding(14.dp), textStyle = textStyle(13f), minLines = 3, maxLines = 5, cursorBrush = SolidColor(cs.accent), decorationBox = { f -> Box { if (t.isEmpty()) T("https://…/index.min.json", 13f, color = cs.soft.copy(alpha = 0.7f)); f() } })
      }
    }
  }
  Page("Aidoku 漫畫源", actions = {
    IconButton("file_open_outlined", "從檔案安裝 .aix") { AppState.pickSources() }
    IconButton("playlist_add", "書源清單") { edit() }
  }) {
    Row(Modifier.height(46.dp)) { listOf("已安裝", "可安裝").forEachIndexed { i, t -> Column(Modifier.weight(1f).fillMaxHeight().tap { tab = i }, horizontalAlignment = Alignment.CenterHorizontally) { Box(Modifier.weight(1f), Alignment.Center) { T(t, 14f, 700, if (tab == i) cs.accent else cs.soft) }; if (tab == i) Box(Modifier.size(48.dp, 3.dp).background(cs.accent, CircleShape)) } } }
    Line()
    if (tab == 0) Installed() else Available(repos, ::edit)
  }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun Installed() {
  val l = Aidoku.installed
  if (l.isEmpty()) return EmptyHint("extension_outlined", "還沒有安裝 Aidoku 漫畫源", "到「可安裝」挑選書源，安裝後就能搜尋、看漫畫。")
  ListPage(40.dp) {
    GroupCard(*l.map { s -> @Composable {
      fun more() = Sheet.pick(listOf("tune" to "書源設定", "delete_outline" to "移除")) { if (it == 0) Nav.push { Page(s.name) { AidokuForm(s) } } else Dialog.confirm("移除「${s.name}」？", ok = "移除", danger = true) { Aidoku.uninstall(s) } }
      Row(Modifier.fillMaxWidth().combinedClickable(onLongClick = ::more) { Nav.push { AidokuBrowse(s) } }.padding(18.dp, 8.dp, 4.dp, 8.dp), Arrangement.spacedBy(14.dp), Alignment.CenterVertically) {
        SourceIcon("${s.id}|${s.version}") { s.icon.takeIf { it.exists() }?.readBytes() }
        Column(Modifier.weight(1f), Arrangement.spacedBy(3.dp)) { T(s.name, 16f, 600, lines = 1); T("${s.languages.joinToString("、", transform = ::langName)}　v${s.version}", 12f, color = cs.soft, lines = 1) }
        YDSwitch(s.enabled) { v -> Aidoku.set(s.id) { it.copy(enabled = v) } }
        IconButton("more_vert", "更多", width = 32.dp) { more() }
      }
    } }.toTypedArray(), modifier = Modifier.padding(top = 8.dp))
  }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Available(repos: List<RepoState>?, edit: () -> Unit) {
  if (repos == null) return Box(Modifier.fillMaxSize(), Alignment.Center) { Spinner() }
  if (repos.isEmpty()) return EmptyHint("playlist_add", "還沒有書源清單", "加入清單網址後，這裡會列出可安裝的書源。") { YDButton("加入清單", icon = "add", tap = edit) }
  var q by remember { mutableStateOf("") }
  var lang by remember { mutableStateOf("") }
  var adult by remember { mutableStateOf(false) }
  var busy by remember { mutableStateOf<Set<String>>(emptySet()) }
  val all = remember(repos) { repos.flatMap { it.repo?.items ?: emptyList() } }
  val order = listOf("zh", "zh-Hant", "zh-Hans", "en", "ja", "ko")
  val names = remember(all) { all.flatMap { it.languages }.distinct().filter { it != "multi" }.sortedWith(compareBy({ order.indexOf(it).let { i -> if (i < 0) 99 else i } }, { it })) }
  val shown = remember(all, q, lang, adult) { all.filter { s -> (adult || s.contentRating < 2) && (lang.isEmpty() || s.languages.any { it == lang || it.startsWith("$lang-") || it == "multi" }) && (q.isBlank() || s.name.contains(q.trim(), true) || s.id.contains(q.trim(), true)) }.distinctBy { it.download }.sortedBy { it.name } }
  fun install(s: AidokuRepoItem) {
    busy = busy + s.id
    AppState.scope.launch {
      try { Toast.show("已安裝「${Aidoku.install(s.download).name}」") } catch (e: CancellationException) { throw e } catch (e: Exception) { Toast.show("安裝失敗：${e.say}") }
      busy = busy - s.id
    }
  }
  Box(Modifier.padding(16.dp, 10.dp, 16.dp, 8.dp)) { InputBox(q, "搜尋書源名稱", icon = "search") { q = it } }
  ChipRow { Chip("18+", adult) { adult = !adult }; for (l in listOf("") + names) Chip(if (l.isEmpty()) "全部" else langName(l), lang == l) { lang = l } }
  LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(top = 4.dp, bottom = 60.dp)) {
    items(repos.filter { it.repo == null }) { T("${it.url}\n讀取失敗：${it.error}", 13f, color = cs.error, modifier = Modifier.padding(18.dp, 12.dp)) }
    items(shown, key = { it.download }) { s ->
      val cur = Aidoku.installed.firstOrNull { it.id == s.id }
      val label = if (cur == null) "安裝" else if (cur.version < s.version) "更新" else "已安裝"
      Row(Modifier.fillMaxWidth().padding(18.dp, 8.dp), Arrangement.spacedBy(14.dp), Alignment.CenterVertically) {
        SourceIcon(s.icon) { if (s.icon.isEmpty()) null else File(File(App.me.cacheDir, "covers"), s.icon.md5).let { f -> if (f.exists()) f.readBytes() else Http.data(UrlText.full(s.icon), headers = mapOf("User-Agent" to Http.userAgent)).takeIf { it.code < 400 }?.body?.also { d -> f.writeSafely { it.writeBytes(d) } } } }
        Column(Modifier.weight(1f), Arrangement.spacedBy(4.dp)) {
          T(s.name, 16f, 600, lines = 1)
          FlowRow(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Tag(s.languages.take(3).joinToString("、", transform = ::langName) + if (s.languages.size > 3) " 等 ${s.languages.size} 種" else "")
            Tag("v${s.version}")
            if (s.contentRating >= 2) Tag("18+", cs.error.copy(alpha = 0.2f)) else if (s.contentRating == 1) Tag("含暗示內容")
          }
        }
        if (s.id in busy) Spinner(24.dp, 2.5.dp) else YDButton(label, ButtonKind.NEUTRAL, height = 38, enabled = label != "已安裝") { Dialog.confirm("${label}書源？", "確定要$label「${s.name}」（v${s.version}）？", label) { install(s) } }
      }
    }
  }
}

/** 只看一個 Aidoku 書源 */
@Composable
fun AidokuBrowse(s: AidokuSource) {
  var ask by remember { mutableIntStateOf(0) }
  Page(s.name, actions = { IconButton("search", "在這個書源搜尋") { ask++ } }) { AidokuExplore(s, ask) }
}
