package com.yueduo.reader.ui

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.unit.dp
import com.yueduo.reader.AppState
import com.yueduo.reader.core.*
import com.yueduo.reader.browser.Web
import kotlinx.coroutines.*
import kotlinx.coroutines.channels.Channel

/** 搜尋的進行與整理；只在主執行緒改 */
private class SearchModel {
  class Job(val id: String, val name: String, val key: String, val kind: String, val pages: Boolean, val run: suspend (String, Int) -> List<Book>)
  class Group(val id: Int, val level: Int, val title: SearchRank.Title, val books: List<Book>) {
    /** 優先用有封面又有作者的那筆 */
    val best = books.firstOrNull { it.coverUrl.isNotEmpty() && it.author.isNotEmpty() } ?: books.firstOrNull { it.coverUrl.isNotEmpty() } ?: books.firstOrNull { it.author.isNotEmpty() } ?: books[0]
    val sources = books.map { it.origin }.toSet().size
  }
  enum class State { WAITING, RUNNING, OK, FAILED, COOLING }
  data class Row(val id: String, val name: String, val state: State = State.WAITING, val note: String = "", val count: Int = 0, val related: Int = 0, val seconds: Double = 0.0, val page: Int = 0,
    /** 最後一次有沒有拿到新書；沒有就不用再翻頁 */ val fresh: Boolean = false, val check: SiteCheck? = null)
  enum class Filter(val label: String) { ALL("全部"), CONTAINS("書名包含"), SAME("書名相同") }

  var key by mutableStateOf(""); private set
  var rows by mutableStateOf<List<Row>>(emptyList()); private set
  var shown by mutableStateOf<List<Group>>(emptyList()); private set
  var others by mutableStateOf<List<Group>>(emptyList()); private set
  /** 捲下去之後才來的新結果，先不插進來 */
  var fresh by mutableIntStateOf(0); private set
  var words by mutableStateOf<List<String>>(emptyList()); private set
  var searching by mutableStateOf(false); private set
  var filter by mutableStateOf(Filter.ALL)
  var from by mutableStateOf<String?>(null)
  var away = false; set(v) { val old = field; field = v; if (old && !v) refresh(true) }

  private var mined = emptyList<String>()
  private var jobs = emptyList<Job>()
  /** 使用者特別指定要搜的 */
  private var chosen = emptySet<String>()
  private val groups = ArrayList<Group>()
  private val byName = HashMap<String, MutableList<Int>>()
  private val authors = ArrayList<String>()
  private val have = HashSet<String>()
  private var rank = SearchRank("")
  private var task: kotlinx.coroutines.Job? = null
  private var pending = false
  private var turn = 0
  private var queued = 0

  val asked get() = rows.count { it.state != State.WAITING } + if (searching) queued else 0
  val left get() = rows.count { it.state == State.WAITING }
  val done get() = rows.count { it.state == State.OK || it.state == State.FAILED || it.state == State.COOLING }
  val failed get() = rows.count { it.state == State.FAILED }
  val found get() = shown.size + others.size
  private fun more(i: Int) = jobs[i].pages && rows[i].let { it.state == State.OK && it.fresh && it.related > 0 }
  val canPage get() = rows.indices.any(::more)
  private fun set(i: Int, f: (Row) -> Row) { rows = rows.toMutableList().also { it[i] = f(it[i]) } }

  fun reset() { task?.cancel(); turn++; jobs = emptyList(); groups.clear(); rows = emptyList(); byName.clear(); authors.clear(); have.clear(); queued = 0; searching = false; away = false; from = null; shown = emptyList(); others = emptyList(); fresh = 0 }
  fun start(k: String, l: List<Job>, batch: Int, c: Set<String>) {
    reset()
    chosen = c
    key = k
    // 平常快的先搜，常失敗的排最後
    jobs = l.sortedBy { SearchHealth.cost(it.id) }
    rows = jobs.map { Row(it.id, it.name) }
    rank = SearchRank(k)
    mined = emptyList()
    words = SearchWords.all(k, emptyList())
    goOn(batch)
  }
  fun stop() { task?.cancel(); turn++; searching = false; queued = 0; rows = rows.map { if (it.state == State.RUNNING) it.copy(state = State.WAITING) else it }; refresh(!away); if (groups.isNotEmpty()) think() }
  fun goOn(batch: Int) { val l = rows.indices.filter { rows[it].state == State.WAITING }; work(if (batch > 0) l.take(batch) else l) }
  fun nextPage() = work(rows.indices.filter(::more))
  fun retry(id: String) { if (!searching) rows.indexOfFirst { it.id == id }.let { if (it >= 0) work(listOf(it)) } }
  /** 使用者自己在網頁裡通過驗證後，再搜一次 */
  fun verify(id: String) { val c = rows.firstOrNull { it.id == id }?.check ?: return; AppState.scope.launch { if (Web.challenge(c.url, c.userAgent)) retry(id) } }
  fun hide(w: String) { SearchWords.hide(w); words = SearchWords.all(key, mined) }
  /** 從目前的結果統計相關詞 */
  private fun think() {
    val me = turn
    val k = key
    val (a, b) = groups.partition { it.level < SearchRank.UNRELATED }
    AppState.scope.launch { val l = withContext(Dispatchers.Default) { SearchWords.mine(k, a.map { SearchWords.Doc(it.best) }, b.map { SearchWords.Doc(it.best) }) }; if (me == turn) { mined = l; words = SearchWords.all(k, l) } }
  }

  private fun work(l: List<Int>) {
    if (l.isEmpty()) return
    task?.cancel()
    val me = ++turn
    val t0 = System.nanoTime()
    searching = true
    queued = l.size
    task = AppState.scope.launch {
      // 同時 8 個；逾時的排到最後再試一次，網站要冷卻的等時間到再搜、不佔名額
      val line = Channel<Pair<Int, Boolean>>(Channel.UNLIMITED)
      var open = l.size
      l.forEach { line.trySend(it to false) }
      fun close() { if (--open == 0) line.close() }
      coroutineScope {
        repeat(8) {
          launch {
            for ((i, last) in line) when (val w = one(i, me, last)) {
              0 -> close()
              -1 -> line.trySend(i to true)
              else -> this@coroutineScope.launch { delay((w + 1) * 1000L); one(i, me, true); close() }
            }
          }
        }
      }
      if (turn != me) return@launch
      searching = false
      queued = 0
      refresh()
      think()
      SearchHealth.save()
      Perf.since("搜尋全部書源", t0)
    }
  }
  /** 0 好了、-1 晚點再試、其餘是要等幾秒 */
  private suspend fun one(i: Int, me: Int, last: Boolean): Int {
    if (me != turn) return 0
    val j = jobs[i]
    val page = rows[i].page + 1
    val t0 = System.nanoTime()
    val id = "${j.id}|${j.kind}|${j.key}|$page"
    if (queued > 0) queued--
    set(i) { it.copy(state = State.RUNNING, check = null) }
    try {
      val old = cache[id]
      // 只搜一個書源時可能要使用者操作網頁，不限時
      val l = if (old != null && System.currentTimeMillis() - old.first < 300_000) old.second else (if (jobs.size == 1) j.run(j.key, page) else limit { j.run(j.key, page) }).also { if (cache.size > 400) cache.clear(); if (it.isNotEmpty()) cache[id] = System.currentTimeMillis() to it }
      val r = rank
      val hits = withContext(Dispatchers.Default) { l.map { b -> Hit(b, r.hit(b), SearchRank.title(b.name) + "|${b.type}", SearchRank.author(b.author)) } }
      if (me != turn) return 0
      val s = (System.nanoTime() - t0) / 1e9
      var n = 0
      for (h in hits) if (have.add(h.b.origin + "|" + h.b.bookUrl + "|" + h.b.name)) { n++; add(h) }
      set(i) { it.copy(state = State.OK, page = page, count = it.count + n, related = it.related + hits.count { h -> h.h.level < SearchRank.UNRELATED }, fresh = n > 0, seconds = s) }
      SearchHealth.note(j.id, (s * 1000).toInt(), true)
      later()
    } catch (e: SearchWait) {
      if (me != turn) return 0
      set(i) { it.copy(state = if (last) State.FAILED else State.COOLING, note = if (last) e.say else "網站限制搜尋頻率，${e.seconds} 秒後自動再搜") }
      return if (last) 0 else e.seconds
    } catch (e: TimeoutCancellationException) { return slow(i, me, last, j) } catch (e: CancellationException) { throw e } catch (e: java.io.IOException) { return slow(i, me, last, j, e.say) } catch (e: Exception) {
      if (me != turn) return 0
      set(i) { it.copy(state = State.FAILED, note = e.say, check = e as? SiteCheck) }
      SearchHealth.note(j.id, 0, false)
    }
    return 0
  }
  /** 書源腳本卡住時停不下來，時間到就不等它了 */
  private suspend fun limit(f: suspend () -> List<Book>): List<Book> { val d = AppState.scope.async(Dispatchers.Default) { runCatching { f() } }; try { return withTimeout(25_000) { d.await() }.getOrThrow() } finally { d.cancel() } }
  private fun slow(i: Int, me: Int, last: Boolean, j: Job, note: String = "等太久沒有回應"): Int {
    if (me != turn) return 0
    if (!last) return -1
    set(i) { it.copy(state = State.FAILED, note = note) }
    SearchHealth.note(j.id, 0, false)
    return 0
  }
  private class Hit(val b: Book, val h: SearchRank.Hit, val name: String, val author: String)
  /** 同名同作者合成一筆；有的書源沒給作者，就併進同名的那筆 */
  private fun add(x: Hit) {
    val same = byName.getOrPut(x.name) { ArrayList() }
    val g = same.firstOrNull { authors[it] == x.author } ?: same.firstOrNull { x.author.isEmpty() || authors[it].isEmpty() }
    if (g != null) {
      val o = groups[g]
      groups[g] = Group(g, minOf(o.level, x.h.level), if (x.h.title < o.title) x.h.title else o.title, o.books + x.b)
      if (authors[g].isEmpty()) authors[g] = x.author
      return
    }
    same += groups.size
    authors += x.author
    groups += Group(groups.size, x.h.level, x.h.title, listOf(x.b))
  }
  private fun later() { if (pending) return; pending = true; AppState.scope.launch { delay(350); pending = false; refresh() } }
  fun refresh(force: Boolean = false) {
    // 剛排除的書源，已經搜到的也收起來；特別指定要搜的不受影響
    val out = Prefs.strings("searchExclude").toSet() - chosen
    val f = from
    val l = groups.mapNotNull { g ->
      if (filter == Filter.SAME && g.title != SearchRank.Title.SAME || filter == Filter.CONTAINS && g.title == SearchRank.Title.NONE) return@mapNotNull null
      if (f == null && out.isEmpty()) return@mapNotNull g
      val b = g.books.filter { (f == null || it.origin == f) && it.origin !in out }
      if (b.isEmpty()) null else if (b.size == g.books.size) g else Group(g.id, g.level, g.title, b)
    }
    val (good, rest) = l.partition { it.level < SearchRank.UNRELATED }
    if (away && !force && shown.isNotEmpty()) {
      // 正在往下看：只更新已經在畫面上的
      val m = good.associateBy { it.id }
      shown = shown.map { m[it.id] ?: it }
      fresh = good.size - shown.size
      return
    }
    val order = compareBy<Group>({ it.level }, { -it.sources }, { it.id })
    shown = good.sortedWith(order)
    others = rest.sortedWith(order)
    fresh = 0
  }
  companion object { private val cache = HashMap<String, Pair<Long, List<Book>>>() }
}

private val kinds = listOf("all" to "全部", "text" to "小說", "comic" to "漫畫", "audio" to "有聲", "video" to "影片")
private val typeOf = mapOf("comic" to 2, "audio" to 1, "video" to 4)
private val hints = mapOf("text" to listOf("小說", "小说", "文字", "轻小说", "輕小說"), "comic" to listOf("漫畫", "漫画", "comic", "manga"), "audio" to listOf("有聲", "有声", "听书", "聽書", "音頻", "音频"), "video" to listOf("影視", "影视", "影院", "視頻", "视频", "電影", "电影", "短劇", "短剧"))
/** 書源類型相符，或分組、名稱有對應字；「聚合」都算 */
private fun suits(s: BookSource, k: String): Boolean { if (k == "all" || s.type == (typeOf[k] ?: 0)) return true; val t = "${s.group} ${s.name}".lowercase(); return "聚合" in t || (hints[k] ?: emptyList()).any { it in t } }
/** 聚合書源自己有「t:書名」這類寫法時，依目前的篩選自動加上 */
private fun prefix(s: BookSource, k: String): String { if (s.type != 0) return ""; val w = mapOf("comic" to "漫画", "audio" to "听书", "video" to "短剧", "text" to "小说")[k] ?: return ""; return s.jsLib.rx("['\"]$w['\"]\\s*:\\s*['\"]([a-z]:)['\"]")?.get(1) ?: "" }

/** 多書源同時搜尋，同名同作者合成一筆 */
@OptIn(ExperimentalFoundationApi::class, ExperimentalLayoutApi::class)
@Composable
fun SearchView(initial: String = "", only: String? = null) {
  AppState.tick
  val m = remember { SearchModel() }
  var key by remember { mutableStateOf(initial) }
  var group by remember { mutableStateOf("") }
  /** 只搜這些書源；空的不限 */
  var picked by remember { mutableStateOf<Set<String>>(emptySet()) }
  var more by remember { mutableStateOf(false) }
  val focus = LocalFocusManager.current
  val board = LocalSoftwareKeyboardController.current
  val kind = Prefs.string("searchKind").ifEmpty { "all" }
  val skip = Prefs.strings("searchExclude").toSet()
  val batch = Prefs.int("searchBatch")

  fun run(k0: String = key) {
    val k = k0.trim()
    if (k.isEmpty()) return
    key = k
    focus.clearFocus()
    board?.hide()
    Prefs.set("searchHistory", (listOf(k) + Prefs.strings("searchHistory").filter { it != k }).take(30))
    val now = Prefs.string("searchKind").ifEmpty { "all" }
    val out = Prefs.strings("searchExclude").toSet()
    val src = AppState.sources.filter { s -> if (only != null) s.url == only else if (picked.isNotEmpty()) s.url in picked else s.enabled && s.url !in out && s.searchUrl.isNotEmpty() && (group.isEmpty() || group in s.group) && suits(s, now) }
    val aid = if (only != null) emptyList() else Aidoku.installed.filter { s -> if (picked.isNotEmpty()) s.origin in picked else s.enabled && s.origin !in out && (group.isEmpty() || group == "Aidoku") && (now == "all" || now == if (s.novel) "text" else "comic") }
    // 一次搜很多書源時，不要一直跳驗證網頁
    val quiet = src.size + aid.size > 1
    val kd = if (k.has("^[a-z][:：]") || only != null) "all" else now
    more = false
    if (src.isEmpty() && aid.isEmpty()) { m.reset(); Toast.show("沒有可用的書源，先到「書源」匯入"); return }
    if (k != m.key) SearchWords.searched(k)
    m.start(k, src.mapIndexed { i, s ->
      SearchModel.Job(s.url, s.name, prefix(s, kd) + k, kd, s.searchUrl.contains("page", true)) { q, p ->
        WebBook(s, ScriptWorker.search[i % ScriptWorker.search.size]).search(q, p).filter { kd == "all" || s.type != 0 || "聚合" !in s.name && "聚合" !in s.group || it.type == (typeOf[kd] ?: 0) }
      }
    } + aid.map { s -> SearchModel.Job(s.origin, s.name, k, "", true) { q, p -> Quiet.run(quiet) { Aidoku.find(s, q, p) } } }, if (only == null && picked.isEmpty()) batch else 0, only?.let { setOf(it) } ?: picked)
  }
  fun related(w: String) { SearchWords.tapped(w, m.key); run(w) }
  fun choose(exclude: Boolean) {
    val l = AppState.sources.filter { it.searchUrl.isNotEmpty() }.sortedBy { !suits(it, kind) }.map { Triple(it.url, it.name, listOf(if (it.enabled) "" else "已停用", it.group).filter { x -> x.isNotEmpty() }.joinToString(" · ")) } + Aidoku.installed.map { Triple(it.origin, it.name, "Aidoku" + if (it.enabled) "" else " · 已停用") }
    pickMany(if (exclude) "不搜這些書源" else "只搜這些書源", if (exclude) "不排除" else "全部", l, if (exclude) skip else picked) { if (exclude) Prefs.set("searchExclude", it.sorted()) else picked = it; m.refresh(true) }
  }
  LaunchedEffect(Unit) { if (initial.isNotEmpty()) run() }
  LaunchedEffect(m.filter, m.from) { m.refresh(true) }
  DisposableEffect(Unit) { onDispose { m.stop() } }

  val next: @Composable () -> Unit = {
    if (!m.searching) {
      if (m.left > 0 && m.asked > 0) YDButton("繼續搜（還有 ${m.left} 個書源）", ButtonKind.NEUTRAL, height = 40) { m.goOn(batch) } else if (m.canPage) YDButton("載入更多", ButtonKind.NEUTRAL, height = 40) { m.nextPage() }
    }
  }
  Column(Modifier.fillMaxSize().background(cs.bg).statusBarsPadding().displayCutoutPadding()) {
    Row(Modifier.height(56.dp).padding(start = 6.dp, end = 12.dp), Arrangement.spacedBy(4.dp), Alignment.CenterVertically) {
      IconButton("arrow_back_ios_new", "返回", 20f) { Nav.close() }
      Box(Modifier.weight(1f)) { InputBox(key, "書名、作者或關鍵字", icon = "search", focus = initial.isEmpty(), search = true, done = { run() }, trailing = { if (m.searching) IconButton("stop_circle_outlined", "停止", 22f, cs.soft, width = 32.dp) { m.stop() } else if (key.isNotEmpty()) IconButton("close", "清除", 18f, cs.soft, width = 32.dp) { key = "" } }) { key = it } }
    }
    Box(Modifier.height(3.dp)) { if (m.searching) ThinProgress(m.done.toDouble() / maxOf(m.asked, 1)) }
    if (only == null) {
      Segmented(kinds, kind, Modifier.padding(16.dp, 6.dp, 16.dp, 0.dp)) { Prefs.set("searchKind", it); if (key.isNotBlank()) run() }
      ChipRow(Modifier.padding(vertical = 8.dp)) {
        Chip(if (picked.isEmpty()) "指定書源" else "已選 ${picked.size} 個", picked.isNotEmpty(), "tune") { choose(false) }
        Chip(if (skip.isEmpty()) "排除書源" else "已排除 ${skip.size} 個", skip.isNotEmpty(), "close") { choose(true) }
        Chip(if (batch == 0) "一次搜全部" else "一次搜 $batch 個", batch > 0) { val l = listOf(0, 20, 50, 100); Sheet.pick(l.map { null to if (it == 0) "一次搜全部書源" else "一次搜 $it 個，再按「繼續搜」" }, l.indexOf(batch)) { Prefs.set("searchBatch", l[it]) } }
        for (g in listOf("") + AppState.groups + if (Aidoku.installed.isEmpty()) emptyList() else listOf("Aidoku")) Chip(if (g.isEmpty()) "全部書源" else g, picked.isEmpty() && group == g) { group = g; picked = emptySet() }
      }
    }
    if (m.asked > 0) Column(Modifier.padding(16.dp, 2.dp, 16.dp, 4.dp), Arrangement.spacedBy(6.dp)) {
      Row(verticalAlignment = Alignment.CenterVertically) {
        Row(Modifier.weight(1f).height(30.dp).tap { rowsSheet(m) }, Arrangement.spacedBy(4.dp), Alignment.CenterVertically) { T("${m.done}/${m.rows.size} 個書源 · ${m.found} 本書" + if (m.failed > 0) " · ${m.failed} 個失敗" else "", 13f, color = cs.soft); Icon("chevron_right", 16f, cs.soft) }
        m.from?.let { f -> Chip(m.rows.firstOrNull { it.id == f }?.name ?: "", true, "close") { m.from = null } }
      }
      Segmented(SearchModel.Filter.entries.map { it to it.label }, m.filter) { m.filter = it }
      if (m.words.isNotEmpty() && m.shown.isNotEmpty()) Row(Modifier.padding(start = 2.dp), verticalAlignment = Alignment.CenterVertically) {
        T("相關", 12f, color = cs.soft)
        ChipRow { for (w in m.words) Box(Modifier.combinedClickable(onLongClick = { Dialog.confirm("不要再顯示「$w」？", ok = "不要顯示") { m.hide(w) } }) { related(w) }.padding(vertical = 5.dp)) { T(w, 13f, 500, cs.accent, lines = 1) } }
      }
    }
    if (m.shown.isEmpty() && m.others.isEmpty() && !m.searching) {
      if (m.asked == 0) {
        val h = Prefs.strings("searchHistory")
        if (h.isEmpty()) Box(Modifier.fillMaxSize(), Alignment.Center) { EmptyHint("travel_explore", "輸入書名或作者開始搜尋") } else Column(Modifier.verticalScroll(rememberScrollState()).padding(20.dp, 8.dp, 20.dp, 24.dp)) {
          Row(verticalAlignment = Alignment.CenterVertically) { Box(Modifier.weight(1f)) { SectionLabel("搜尋紀錄") }; YDButton("清除", ButtonKind.TEXT, height = 36) { Prefs.set("searchHistory", emptyList<String>()); SearchWords.forget() } }
          FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) { for (x in h) Chip(x) { run(x) } }
        }
      } else Box(Modifier.fillMaxSize(), Alignment.Center) { EmptyHint("search_off", "沒有找到", if (m.filter != SearchModel.Filter.ALL || m.from != null) "目前有篩選，切回「全部」看看" else "試試別的關鍵字，或到書源頁啟用更多書源") {
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) { for (w in m.words) YDButton("搜「$w」", ButtonKind.NEUTRAL, height = 38) { related(w) }; next() }
      } }
    } else {
      val st = rememberLazyListState()
      val gone by remember { derivedStateOf { st.firstVisibleItemIndex > 0 || st.firstVisibleItemScrollOffset > 120 } }
      LaunchedEffect(gone) { m.away = gone }
      LaunchedEffect(st.isScrollInProgress) { if (st.isScrollInProgress) board?.hide() }
      val scope = rememberCoroutineScope()
      Box {
        LazyColumn(Modifier.fillMaxSize(), st, WindowInsets.navigationBars.asPaddingValues()) {
          fun LazyListScope.put(l: List<SearchModel.Group>) = items(l, key = { it.id }) { Result(it); Line(108.dp) }
          put(m.shown)
          if (m.others.isNotEmpty()) {
            val open = more || m.shown.isEmpty() && !m.searching
            item { Row(Modifier.fillMaxWidth().press { more = !more }.height(50.dp).padding(horizontal = 20.dp), verticalAlignment = Alignment.CenterVertically) { T("可能不相關（${m.others.size} 本）", 14f, 600, cs.soft, Modifier.weight(1f)); Icon(if (open) "expand_less" else "expand_more", color = cs.soft) } }
            if (open) put(m.others)
          }
          item { Box(Modifier.fillMaxWidth().padding(16.dp), Alignment.Center) { next() } }
        }
        if (m.fresh > 0) Box(Modifier.align(Alignment.TopCenter).padding(top = 8.dp)) { YDButton("有 ${m.fresh} 本新結果", height = 36) { m.refresh(true); scope.launch { st.scrollToItem(0) } } }
      }
    }
  }
}

@Composable
private fun Result(g: SearchModel.Group) {
  val b = g.best
  Row(Modifier.fillMaxWidth().press { Nav.push { DetailView(b) } }.padding(20.dp, 12.dp), Arrangement.spacedBy(16.dp)) {
    BookCover(b, 72.dp)
    Column(Modifier.weight(1f)) {
      T(b.name, 16f, 700, lines = 1)
      Row(Modifier.padding(top = 4.dp), Arrangement.spacedBy(4.dp), Alignment.CenterVertically) { T(b.author.ifEmpty { "佚名" }, 13f, color = cs.accent, lines = 1, modifier = Modifier.weight(1f, false).padding(end = 4.dp)); Tag("${g.sources} 個來源"); if (b.type != 0) BookKind.names[b.type]?.let { Tag(it) } }
      Kinds(b.kind, 3)
      if (b.intro.isNotEmpty()) T(HtmlText.clean(b.intro), 12.5f, color = cs.soft, modifier = Modifier.padding(top = 6.dp), lines = 2, lineHeight = 1.5f)
      if (b.lastChapter.isNotEmpty()) T("最新：" + b.lastChapter, 12f, color = cs.soft.copy(alpha = 0.7f), modifier = Modifier.padding(top = 4.dp), lines = 1)
    }
  }
}

/** 每個書源搜到幾本；點一下只看那個書源 */
private fun rowsSheet(m: SearchModel) = Sheet.show(0.7f) {
  val l = m.rows.sortedWith(compareBy({ -it.related }, { -it.count }))
  T("各書源結果", 16f, 700, modifier = Modifier.padding(horizontal = 20.dp))
  T("${l.count { it.count > 0 }} 個有結果 · ${m.failed} 個失敗 · 共 ${l.size} 個", 13f, color = cs.soft, modifier = Modifier.padding(20.dp, 4.dp))
  LazyColumn(Modifier.fillMaxSize()) {
    items(l, key = { it.id }) { r ->
      ListRow(r.name, when (r.state) { SearchModel.State.WAITING -> "還沒搜"; SearchModel.State.RUNNING -> "搜尋中"; SearchModel.State.OK -> if (r.count == 0) "沒有結果" else "相關 ${r.related} 本・${"%.1f".format(r.seconds)} 秒"; else -> r.note }, lines = 3, trailing = {
        if (r.check != null) YDButton("去驗證", height = 32) { Nav.close { m.verify(r.id) } }
        else if (r.state == SearchModel.State.FAILED) { if (!m.searching) YDButton("重試", ButtonKind.NEUTRAL, height = 32) { m.retry(r.id) } }
        else if (r.count > 0) T("${r.count} 本", 14f, 600, if (m.from == r.id) cs.accent else cs.ink)
        IconButton("more_vert", "更多", 20f, cs.soft, width = 32.dp) { Sheet.pick(listOf(null to "以後不搜「${r.name}」")) { Prefs.set("searchExclude", (Prefs.strings("searchExclude") + r.id).distinct().sorted()); m.refresh(true) } }
      }, tap = if (r.count > 0) ({ Nav.close { m.from = if (m.from == r.id) null else r.id } }) else null)
    }
  }
}
private fun pickMany(title: String, none: String, all: List<Triple<String, String, String>>, old: Set<String>, f: (Set<String>) -> Unit) {
  val sel = mutableStateOf(old)
  val q = mutableStateOf("")
  Sheet.show(0.75f) {
    Row(Modifier.padding(start = 20.dp, end = 12.dp), verticalAlignment = Alignment.CenterVertically) {
      T(title, 16f, 700, modifier = Modifier.weight(1f))
      YDButton("清除", ButtonKind.TEXT, height = 38) { sel.value = emptySet() }
      YDButton(if (sel.value.isEmpty()) none else "確定 (${sel.value.size})", height = 38) { Nav.close { f(sel.value) } }
    }
    Box(Modifier.padding(16.dp, 8.dp)) { InputBox(q.value, "搜尋書源名稱", icon = "search") { q.value = it } }
    LazyColumn(Modifier.fillMaxSize()) {
      items(all.filter { q.value.isBlank() || it.second.contains(q.value.trim(), true) }, key = { it.first }) { (u, n, note) ->
        val on = u in sel.value
        ListRow(n, note, if (Aidoku.isAidoku(u)) "extension_outlined" else null, lines = 1, trailing = { Icon(if (on) "check_box_rounded" else "check_box_outline_blank_rounded", color = if (on) cs.accent else cs.soft) }) { sel.value = if (on) sel.value - u else sel.value + u }
      }
    }
  }
}
