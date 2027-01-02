package com.yueduo.reader.ui

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import com.yueduo.reader.AppState
import com.yueduo.reader.core.*
import com.yueduo.reader.core.Discover.Section
import kotlinx.coroutines.*

/** 綜合發現的資料：各書源的欄目，以及抓過的第一頁。只在主執行緒上用 */
internal object DiscoverStore {
  /** 畫面只看這個：書源一個一個載入好，集中起來半秒更新一次 */
  var version by mutableIntStateOf(0); private set
  var feeds: Map<String, List<Discover.Feed>> = emptyMap(); private set(v) { field = v; touch() }
  var failed: Map<String, String> = emptyMap(); private set(v) { field = v; touch() }
  var busy: Set<String> = emptySet(); private set(v) { field = v; touch() }
  private var waiting = false
  private var last = 0L
  private fun touch() {
    if (waiting) return
    waiting = true
    val gap = maxOf(50, 500 - (System.currentTimeMillis() - last))
    AppState.scope.launch { delay(gap); waiting = false; last = System.currentTimeMillis(); version++ }
  }
  private val pages = HashMap<String, Pair<Long, List<Book>>>()
  private val flying = HashMap<String, Deferred<List<Book>>>()
  private val gate = kotlinx.coroutines.sync.Semaphore(6)

  /** 書源再多，一次也只連幾個 */
  fun load(l: List<BookSource>, refresh: Boolean = false) {
    if (refresh) pages.clear()
    for (s in l) {
      if (s.url in busy || !refresh && feeds[s.url] != null) continue
      busy = busy + s.url
      if (s.url in failed) failed = failed - s.url
      AppState.scope.launch {
        gate.acquire()
        try {
          // 先等結果再合併；寫在同一行會拿等待前的舊資料，把別的書源蓋掉
          val l = Discover.kinds(s, refresh)
          feeds = feeds + (s.url to l)
        } catch (e: CancellationException) { throw e } catch (e: Exception) { failed = failed + (s.url to e.say) } finally { gate.release(); busy = busy - s.url }
      }
    }
  }
  /** 載入並等到好 */
  suspend fun wait(l: List<BookSource>) { load(l); while (l.any { it.url in busy }) delay(120) }
  /** 用口味去搜的結果，一天一次 */
  private val wishes = HashMap<String, List<Book>>()
  suspend fun widen(t: Discover.Taste, src: List<BookSource>, type: Int, shelf: List<Book>): List<Book> {
    val k = "$type|${Discover.day()}|${Discover.wishes(t).map { it.word }}"
    return wishes[k] ?: Discover.widen(t, Discover.usual(src, shelf)).also { if (it.isNotEmpty()) wishes[k] = it }
  }
  /** 同類推薦這次開 App 找過的，再進來不用重找 */
  val similar = HashMap<String, Pair<String, List<Book>>>()
  /** 第一頁半小時內不重抓；同一頁正在抓就等它，不重複連線 */
  suspend fun books(f: Discover.Feed, page: Int): List<Book> {
    if (page == 1) pages[f.id]?.let { if (System.currentTimeMillis() - it.first < 1_800_000) return it.second }
    val k = "${f.id}|$page"
    val t = flying.getOrPut(k) { AppState.scope.async(SupervisorJob()) { Discover.books(f, page) } }
    try {
      val l = t.await()
      if (page == 1) pages[f.id] = System.currentTimeMillis() to l
      return l
    } catch (e: CancellationException) { throw e } catch (e: Exception) { failed = failed + (f.source.url to e.say); throw e } finally { if (t.isCompleted) flying.remove(k, t) }
  }
}

/** 好幾個欄目合成一份可以一直往下捲的書單 */
private class DiscoverList {
  var books by mutableStateOf<List<Book>>(emptyList())
  var busy by mutableStateOf(false)
  var ended by mutableStateOf(false)
  var error by mutableStateOf<String?>(null)
  /** 這本書是從哪些分類抓到的，書源沒標題材時用得上 */
  val tags = HashMap<String, Set<String>>()
  /** 上榜名次與出現在幾個欄目，越高越熱門 */
  val hot = HashMap<String, Double>()
  /** [late]：上次等太久，先讓別的書源過去 */
  private class Want(val feed: Discover.Feed, val page: Int = 1, val late: Boolean = false)
  private var queue: List<Want> = emptyList()
  private var seen: Set<String> = emptySet()
  private var started: List<String> = emptyList()
  private var job: Job? = null

  /** 書源陸續載入時會再叫一次：多出來的欄目接著抓；有欄目被拿掉才整份重來 */
  fun start(f: List<Discover.Feed>) {
    val ids = f.map { it.id }
    if (ids == started) return
    val old = started.toSet()
    started = ids
    if (old.isNotEmpty() && ids.containsAll(old)) {
      queue = f.filter { it.id !in old }.map { Want(it) } + queue
      ended = queue.isEmpty()
      if (books.size < WANT) more()
      return
    }
    job?.cancel()
    busy = false
    queue = f.map { Want(it) }
    seen = emptySet()
    tags.clear()
    hot.clear()
    books = emptyList()
    ended = f.isEmpty()
    error = null
    more()
  }
  fun more() {
    if (busy || queue.isEmpty()) return
    busy = true
    job = AppState.scope.launch {
      var enough = false
      while (!enough && queue.isNotEmpty()) {
        val now = queue.take(BATCH)
        val base = books
        val skip = seen
        queue = queue.drop(now.size)
        val got = arrayOfNulls<List<Book>>(now.size)
        val late = ArrayList<Want>()
        coroutineScope {
          now.forEachIndexed { i, x -> launch {
            val f = x.feed
            val page = x.page
            try {
              val l = if (x.late) DiscoverStore.books(f, page) else withTimeoutOrNull(5000) { DiscoverStore.books(f, page) } ?: run { late += Want(f, page, true); return@launch }
              got[i] = l
              if (f.has(Section.CATEGORY)) for (b in l) Discover.key(b).let { tags[it] = (tags[it] ?: emptySet()) + f.key }
              l.forEachIndexed { n, b -> hot.merge(Discover.key(b), if (f.has(Section.RANK) && page == 1) maxOf(0.2, 1 - n / 25.0) else if (Discover.personal(f)) 0.6 else if (f.has(Section.PICK)) 0.2 else 0.05, Double::plus) }
              // 先到的先顯示，這一批到齊前順序還會調整
              books = base + Discover.merge(got.map { it ?: emptyList() }, skip)
            } catch (e: CancellationException) { throw e } catch (e: Exception) { error = e.say }
          } }
        }
        seen = books.map { Discover.key(it) }.toHashSet()
        // 沒有新書的欄目就是到底了
        queue = queue + now.filterIndexed { i, x -> "page" in x.feed.url && got[i]?.any { Discover.key(it) !in skip } == true }.map { Want(it.feed, it.page + 1) } + late
        enough = books.size > base.size && books.size >= WANT
      }
      ended = queue.isEmpty()
      busy = false
    }
  }
  /** 抓完這一輪 */
  suspend fun wait() { while (busy) delay(80) }
  private companion object {
    /** 一次最多同時抓幾個欄目，其他的往下捲再抓 */
    const val BATCH = 8
    const val WANT = 24
  }
}

private enum class DTab(val title: String) { HOME("推薦"), DONE("完本"), FRESH("新書"), RANK("榜單"), CATEGORY("分類") }
private val typeNames = mapOf(0 to "小說", 1 to "聽書", 2 to "漫畫", 4 to "影片")
private fun types(l: List<BookSource>) = typeNames.keys.filter { t -> l.any { Discover.type(it) == t } }

/** 發現頁的「綜合發現」分頁 */
@Composable
fun DiscoverView() {
  AppState.tick
  val st = DiscoverStore
  var tab by remember { mutableStateOf(DTab.HOME) }
  var pick by remember { mutableIntStateOf(KvStore.get("discoverType")?.toIntOrNull() ?: 0) }
  var round by remember { mutableIntStateOf(0) }
  var name by remember { mutableStateOf("") }
  val all = AppState.discoverSources
  val types = types(all)
  val type = if (pick in types) pick else types.firstOrNull() ?: 0
  val src = Discover.chosen(all, type)
  val ids = src.map { it.url }
  val on = Tabs.shown(Tabs.EXPLORE)
  /** 今天載入書源的順序 */
  var order by remember { mutableStateOf(DiscoverOrder(-1, emptyList(), emptyList())) }
  /** 推薦頁先載入幾個，往下滑再補；其他分頁全部載入 */
  var goal by remember { mutableIntStateOf(DISCOVER_FIRST) }
  var ready by remember { mutableStateOf(false) }
  var made by remember { mutableStateOf(DiscoverBoard()) }
  val want = if (tab == DTab.HOME) goal else Int.MAX_VALUE
  LaunchedEffect(type, ids, want, round, on) {
    if (!on) return@LaunchedEffect
    // 順序排好就固定，不然看到一半會整個重來
    if (order.type != type || order.from != ids || order.list.isEmpty()) {
      val shelf = AppState.books
      val l = withContext(Dispatchers.Default) { Discover.order(src, shelf) }
      if (order.type != type) ready = false
      order = DiscoverOrder(type, ids, l)
    }
    val now = order.list.take(want)
    st.wait(now)
    // 前面幾個都壞掉就再往後找
    if (want < order.list.size && now.all { st.feeds[it.url].isNullOrEmpty() }) goal += DISCOVER_FIRST else ready = true
  }
  LaunchedEffect(st.version, order) {
    val o = order
    val f = st.feeds
    val v = st.version
    // 被下一次更新取消也照樣算完，不然一直有新的就一直不顯示
    made = withContext(NonCancellable + Dispatchers.Default) { DiscoverBoard(o.type, v, o.list.mapNotNull { f[it.url] }) }
  }
  val board = if (made.type == type) made else remember { DiscoverBoard() }
  fun reload() {
    // 全部都被跳過時，按重試就是要再試一次
    if (order.list.isEmpty()) DiscoverCache.shared.revive(ids.toSet())
    st.load(order.list.take(want), true)
    round++
  }
  Column(Modifier.fillMaxSize()) {
    Row(Modifier.height(44.dp).padding(start = 16.dp, end = 6.dp), verticalAlignment = Alignment.CenterVertically) {
      if (types.size > 1) Row(Modifier.padding(end = 8.dp).height(34.dp).clip(CircleShape).background(cs.deep).press { Sheet.pick(types.map { null to typeNames[it]!! }, types.indexOf(type)) { pick = types[it]; KvStore.put("discoverType", "${types[it]}") } }.padding(start = 12.dp, end = 6.dp), Arrangement.spacedBy(2.dp), Alignment.CenterVertically) { T(typeNames[type]!!, 14f, 700); Icon("expand_more", 18f) }
      Box(Modifier.height(34.dp).clip(CircleShape).background(cs.tint).press { Nav.push { DiscoverSettings(type) } }.padding(horizontal = 12.dp), Alignment.Center) { T("${src.size} 個書源", 13f, 600, cs.accent, lines = 1) }
      if (st.busy.isNotEmpty()) Box(Modifier.padding(start = 10.dp)) { Spinner(16.dp, 2.dp) }
      Spacer(Modifier.weight(1f))
      if (Prefs.bool("readerCompanion")) Box(Modifier.size(40.dp, 44.dp).press(label = "AI 推書") { Nav.push { AIPickView() } }, Alignment.Center) { Duoyue(30.dp) }
      IconButton("search", "搜尋", 22f) { Nav.push { SearchView() } }
      IconButton("history", "閱讀紀錄", 22f) { Nav.push { HistoryView() } }
      IconButton("refresh", "重新整理", 22f) { reload() }
    }
    Row(Modifier.padding(10.dp, 0.dp, 10.dp, 8.dp)) {
      for (t in DTab.entries) Column(Modifier.weight(1f).height(40.dp).tap { tab = t }, Arrangement.Center, Alignment.CenterHorizontally) {
        T(t.title, 15.5f, if (tab == t) 700 else 400, if (tab == t) cs.ink else cs.soft, Modifier.padding(top = 5.dp), lines = 1)
        Box(Modifier.padding(top = 5.dp).size(24.dp, 2.5.dp).background(if (tab == t) cs.ink else Color.Transparent, CircleShape))
      }
    }
    if (src.isEmpty()) EmptyHint("explore_off_outlined", "書源都關掉了") { YDButton("選擇書源", ButtonKind.OUTLINE) { Nav.push { DiscoverSettings(type) } } }
    else if (board.feeds.isEmpty()) {
      if (!ready || st.busy.isNotEmpty() || st.version != board.version) Box(Modifier.fillMaxSize().padding(bottom = 120.dp), Alignment.Center) { Spinner() }
      else EmptyHint("cloud_off", "載入失敗", src.mapNotNull { s -> st.failed[s.url]?.let { "${s.name}：$it" } }.take(6).joinToString("\n")) { YDButton("重試", ButtonKind.OUTLINE) { reload() } }
    } else key(type, tab, round) {
      when (tab) {
        DTab.HOME -> DiscoverHome(board, order.list, type, { if (st.busy.isEmpty() && goal < order.list.size) goal += DISCOVER_STEP }) { t, k -> name = k; tab = t }
        DTab.DONE -> FeedPage(board.done, finished = true, pool = board.pool)
        DTab.FRESH -> FeedPage(board.fresh, pool = board.pool)
        DTab.RANK -> FeedPage(board.rank, ranked = true)
        DTab.CATEGORY -> CategoryPage(board.cats, order.list, name)
      }
    }
  }
}
private class DiscoverOrder(val type: Int, val from: List<String>, val list: List<BookSource>)

/** 我的 → 綜合發現：關掉的書源不會出現在綜合發現，一般發現頁和搜尋不受影響 */
@Composable
fun DiscoverSettings(start: Int = 0) {
  AppState.tick
  DiscoverStore.version
  var type by remember { mutableIntStateOf(start) }
  var q by remember { mutableStateOf("") }
  val types = types(AppState.discoverSources)
  val now = if (type in types) type else types.firstOrNull() ?: 0
  val all = AppState.discoverSources.filter { Discover.type(it) == now }
  val off = Discover.blocked
  val k = q.trim()
  val shown = all.filter { k.isEmpty() || it.name.contains(k, true) || it.group.contains(k, true) }
  Page("綜合發現", actions = { IconButton("more_vert", "更多") { Sheet.pick(listOf(null to "全部開啟", null to "全部關閉")) { i -> Discover.block(shown.map { it.url }.toSet(), i == 1) } } }) {
    if (types.size > 1) Segmented(types.map { it to typeNames[it]!! }, now, Modifier.padding(16.dp, 0.dp, 16.dp, 10.dp)) { type = it }
    Box(Modifier.padding(horizontal = 16.dp)) { InputBox(q, "搜尋書源", icon = "search") { q = it } }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = WindowInsets.navigationBars.asPaddingValues()) {
      if (k.isEmpty()) item {
        GroupCard({ ListRow("我的口味", icon = "psychology_outlined", trailing = { Icon("chevron_right", color = cs.soft) }) { Nav.push { TasteView(now) } } },
          { PrefSwitch("試新題材", "每 10 本換 1 本沒看過的", "explore_outlined", "discoverTry") },
          { PrefSwitch("擴大找書", "用口味去書源搜，不只看分類和榜單", "search", "discoverWiden") }, modifier = Modifier.padding(top = 12.dp))
      }
      item { Head("參與的書源") { T("${all.count { it.url !in off }}／${all.size}", 13f, color = cs.soft) } }
      items(shown, key = { it.url }) { s ->
        val on = s.url !in off
        ListRow(s.name, if (on) DiscoverCache.shared.note(s.url) ?: DiscoverStore.failed[s.url] ?: s.group else s.group, lines = 1, trailing = { YDSwitch(on) { Discover.block(setOf(s.url), !it) } }) { Discover.block(setOf(s.url), on) }
      }
      if (shown.isEmpty()) item { EmptyHint("inbox_outlined", if (all.isEmpty()) "沒有可用的發現頁" else "找不到「$k」") }
    }
  }
}

// MARK: 共用

/** 標題，右邊可以放按鈕 */
@Composable
private fun Head(t: String, trailing: @Composable () -> Unit = {}) = Row(Modifier.fillMaxWidth().heightIn(min = 32.dp).padding(22.dp, 14.dp, 14.dp, 6.dp), Arrangement.SpaceBetween, Alignment.CenterVertically) { SectionLabel(t); trailing() }
/** 從推薦的地方點開：記下來，點過又沒加入的之後少推 */
internal fun enter(b: Book) { Discover.opened(b); Nav.push { DetailView(b) } }
/** 點開詳情，長按有快速操作 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun Modifier.book(b: Book) = combinedClickable(remember { MutableInteractionSource() }, null, onLongClick = {
  Sheet.pick(listOf("mood_outlined" to "不喜歡，少推這類", "visibility_off_outlined" to "綜合發現不顯示「${b.originName}」")) {
    if (it == 0) { Discover.dislike(b); Toast.show("會少推這類書") } else { Discover.block(setOf(b.origin), true); Toast.show("已關閉，可在「我的 → 綜合發現」打開") }
  }
}) { enter(b) }

/** 捲下去超過一頁後右下角出現回到頂端 */
@Composable
private fun TopList(content: LazyListScope.() -> Unit) = Box(Modifier.fillMaxSize()) {
  val s = rememberLazyListState()
  val scope = rememberCoroutineScope()
  val far by remember { derivedStateOf { s.firstVisibleItemIndex > 5 } }
  LazyColumn(Modifier.fillMaxSize(), s, contentPadding = WindowInsets.navigationBars.asPaddingValues().let { PaddingValues(bottom = it.calculateBottomPadding() + 100.dp) }, content = content)
  if (far) Box(Modifier.align(Alignment.BottomEnd).navigationBarsPadding().padding(16.dp, 0.dp, 16.dp, 90.dp)) { RoundButton("arrow_upward", "回到頂端") { scope.launch { if (s.firstVisibleItemIndex > 20) s.scrollToItem(20); s.animateScrollToItem(0) } } }
}
/** 四格封面；平板多放幾格 */
@Composable
private fun Tiles(l: List<Book>, /** 書的 id → 小標，例如「換口味・歷史」 */ notes: Map<String, String> = emptyMap()) = BoxWithConstraints(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
  val n = if (maxWidth > 560.dp) 8 else 4
  val w = (maxWidth - 12.dp * (n - 1)) / n
  Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
    for (r in l.chunked(n)) Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
      for (b in r) Column(Modifier.width(w).book(b)) {
        BookCover(b, w, anchor = false)
        T(b.name, 12.5f, 600, modifier = Modifier.padding(top = 6.dp), lines = 1)
        val n = notes[b.id]
        T(n ?: b.author.ifEmpty { b.originName }, 11f, if (n == null) 400 else 600, if (n == null) cs.soft else cs.accent, Modifier.padding(top = 2.dp), lines = 1)
      }
    }
  }
}
/** 一本書一列；右邊可以直接加入書架 */
@Composable
private fun DiscoverRow(b: Book, rank: Int? = null, finished: Boolean = false) {
  val on = AppState.books.any { it.id == b.id }
  val state = (Discover.finished(b) ?: if (finished) true else null)?.let { if (it) "完結" else "連載中" }
  Row(Modifier.fillMaxWidth().book(b).padding(16.dp, 8.dp, 8.dp, 8.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
    if (rank != null) Box(Modifier.width(26.dp), Alignment.Center) { T("$rank", 16f, 800, if (rank <= 3) cs.accent else cs.soft, lines = 1) }
    BookCover(b, if (rank == null) 60.dp else 46.dp, anchor = false)
    Column(Modifier.weight(1f), Arrangement.spacedBy(3.dp)) {
      T(b.name, 15.5f, 700, lines = 1)
      listOfNotNull(b.author.ifEmpty { null }, state).joinToString(" · ").let { if (it.isNotEmpty()) T(it, 12.5f, color = cs.soft, lines = 1) }
      if (rank == null) {
        if (b.lastChapter.isNotEmpty()) T("最新：${b.lastChapter}", 12.5f, color = cs.soft, lines = 1)
        if (b.intro.isNotEmpty()) T(b.intro.take(80).sub("\\s+") { " " }, 12.5f, color = cs.soft, lines = 1)
      }
      T(b.originName, 11.5f, 600, cs.accent, lines = 1)
    }
    IconButton(if (on) "bookmark" else "add", if (on) "已在書架" else "加入書架", 22f, if (on) cs.accent else cs.soft) { if (!on) { AppState.add(b.copy(wordCount = "")); Toast.show("已加入書架") } }
  }
}
@Composable private fun Loading() = Box(Modifier.fillMaxWidth().padding(24.dp), Alignment.Center) { Spinner(24.dp, 2.dp) }

// MARK: 推薦

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun DiscoverHome(board: DiscoverBoard, sources: List<BookSource>, type: Int, /** 快滑到底了，再多載入幾個書源 */ grow: () -> Unit, go: (DTab, String) -> Unit) {
  /** 各書源的代表欄目，也是最下面的「全部發現」 */
  val list = remember { DiscoverList() }
  /** 各書源裡符合書架口味的分類 */
  val mine = remember { DiscoverList() }
  var star by remember { mutableStateOf<List<Discover.Pick>>(emptyList()) }
  var rest by remember { mutableStateOf<List<Book>>(emptyList()) }
  var shift by remember { mutableIntStateOf(0) }
  var rank by remember { mutableIntStateOf(0) }
  var settled by remember { mutableStateOf(false) }
  var again by remember { mutableIntStateOf(0) }
  var hated by remember { mutableStateOf("") }
  var notes by remember { mutableStateOf<Map<String, String>>(emptyMap()) }
  /** 用口味搜來的 */
  var wide by remember { mutableStateOf<List<Book>>(emptyList()) }
  var used by remember { mutableIntStateOf(0) }
  val shelf = AppState.books
  /** 不喜歡的書、調過的口味有變就重算 */
  val dislikes = "${Prefs.list("discoverDislike")?.size ?: 0}|${Discover.tuning}|${Prefs.bool("discoverTry")}"
  val scope = rememberCoroutineScope()
  val ranks = board.ranks
  val cats = board.cats
  val picks = board.picks
  val version = DiscoverStore.version
  val idle = DiscoverStore.busy.isEmpty()
  /** 已經拿來推薦的分類；後來載入的只往後加 */
  var liked by remember { mutableStateOf<List<Discover.Feed>>(emptyList()) }
  var asked by remember { mutableStateOf(false) }
  var widening by remember { mutableStateOf(false) }
  LaunchedEffect(board) { list.start(board.lead) }
  LaunchedEffect(idle && board.version == version, again, board.feeds.isEmpty()) {
    // 排好之後才載入的書源，等按「換一批」用完再加進來
    if (settled || board.feeds.isEmpty()) return@LaunchedEffect
    if (!idle) delay(2500)
    val total = ReadingStats.totals()
    val f = board.feeds
    val (taste, l) = withContext(Dispatchers.Default) { Discover.taste(shelf, type, total).let { it to Discover.favorites(f, it) } }
    val have = liked.map { it.id }.toSet()
    liked = liked + l.filter { it.id !in have }
    mine.start(liked)
    asked = true
    if (Prefs.bool("discoverWiden") && wide.isEmpty() && !widening && sources.isNotEmpty()) { widening = true; scope.launch { wide = DiscoverStore.widen(taste, sources, type, shelf); widening = false } }
  }
  // 推薦什麼時候重排：第一批書到了排一次，都到齊再排一次。中間一直重排會卡，畫面也會一直跳
  val stage = if (!list.busy && !mine.busy && idle && asked) 2 else if (list.books.size + mine.books.size >= 24) 1 else 0
  LaunchedEffect(stage, again, dislikes, wide.size) {
    val changed = hated != dislikes
    if (settled && !changed && wide.size == used) return@LaunchedEffect
    delay(300)
    val w = wide.size
    val l = Discover.merge(listOf(mine.books, wide, list.books))
    if (l.isEmpty()) return@LaunchedEffect
    val done = stage == 2
    val tags = HashMap(mine.tags).also { m -> list.tags.forEach { (k, v) -> m[k] = (m[k] ?: emptySet()) + v } }
    val hot = HashMap(mine.hot).also { m -> list.hot.forEach { (k, v) -> m.merge(k, v, Double::plus) } }
    val total = ReadingStats.totals()
    val fresh = Prefs.bool("discoverTry")
    val (p, all) = withContext(Dispatchers.Default) {
      val taste = Discover.taste(shelf, type, total)
      val p = Discover.recommend(l, tags, hot, Discover.fades, taste)
      p to if (fresh) Discover.mix(p, tags, hot, taste) else p
    }
    used = w
    if (again == 0 || changed) {
      // 精選要有封面，也要真的跟書架同類；不夠才放寬
      val some = p.filter { it.book.coverUrl.isNotEmpty() }
      val good = some.filter { it.sure }
      val fair = some.filter { it.why.isNotEmpty() }
      star = Discover.today(if (good.size >= 5) good else if (fair.size >= 5) fair else if (some.size >= 5) some else p)
    }
    hated = dislikes
    val have = star.map { it.book.id }.toSet()
    rest = all.map { it.book }.filter { it.id !in have }
    notes = all.filter { it.new.isNotEmpty() }.associate { it.book.id to tr("換口味・") + Discover.tagName(it.new) }
    if (shift >= rest.size) shift = 0
    settled = done
    if (done) Discover.shown(star.map { it.book } + rest.drop(shift).take(8))
  }
  // 看完了就多抓一些再重新排
  fun swap() { shift += 8; if (shift < rest.size) Discover.shown(rest.drop(shift).take(8)) else { shift = 0; list.more(); mine.more(); settled = false; again++ } }

  val books = list.books
  TopList {
    if (books.isEmpty() && star.isEmpty()) item { if (list.busy || !list.ended) Loading() else EmptyHint("inbox_outlined", "沒有抓到書", list.error) }
    if (star.isNotEmpty()) item { Head("今日精選"); Featured(star) }
    if (rest.isNotEmpty()) item {
      Head("為你推薦") { Row { YDButton("我的口味", ButtonKind.TEXT, height = 32) { Nav.push { TasteView(type) } }; if (rest.size > 8) YDButton("換一批", ButtonKind.TEXT, icon = "refresh", height = 32, tap = ::swap) } }
      Tiles(rest.drop(shift).take(8), notes)
    }
    if (picks.isNotEmpty()) item { SourcePicks(picks) }
    if (ranks.isNotEmpty()) item {
      val r = minOf(rank, ranks.size - 1)
      Head("熱榜") { YDButton("完整榜單", ButtonKind.TEXT, height = 32) { go(DTab.RANK, "") } }
      if (ranks.size > 1) ChipRow(Modifier.padding(bottom = 4.dp)) { 
        val few = if (ranks.size > 13) 12 else ranks.size
        for (i in 0 until few) Chip(ranks[i].source.name, i == r) { rank = i }
        if (r >= few) Chip(ranks[r].source.name, true) {}
        if (few < ranks.size) Chip("更多", icon = "expand_more") { Sheet.pick(ranks.map { null to it.source.name }, r) { rank = it } }
      }
      key(ranks[r].id) { RankTop(ranks[r]) }
    }
    if (cats.isNotEmpty()) item {
      Head("分類") { YDButton("全部分類", ButtonKind.TEXT, height = 32) { go(DTab.CATEGORY, "") } }
      FlowRow(Modifier.padding(horizontal = 16.dp), Arrangement.spacedBy(8.dp), Arrangement.spacedBy(8.dp)) { for (c in cats.take(12)) Chip(c.name) { go(DTab.CATEGORY, c.name) } }
    }
    if (books.isNotEmpty()) {
      item { Head("全部發現") }
      itemsIndexed(books) { i, b -> if (i >= books.size - 6) LaunchedEffect(books.size, list.busy) { grow(); list.more() }; DiscoverRow(b) }
      if (!list.ended) item { Loading() }
    }
  }
}
/** 書源自己的推薦欄 */
@Composable
private fun SourcePicks(feeds: List<Discover.Feed>) {
  var at by remember { mutableIntStateOf(0) }
  val now = feeds[minOf(at, feeds.size - 1)]
  key(now.id) {
    val list = remember { DiscoverList() }
    var shift by remember { mutableIntStateOf(0) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(Unit) { list.start(listOf(now)) }
    fun swap() { if (shift + 8 < list.books.size) shift += 8 else scope.launch { val n = list.books.size; list.more(); list.wait(); shift = if (list.books.size > n) shift + 8 else 0 } }
    Column {
      Head("書源推薦") { if (list.books.size > 8) YDButton("換一批", ButtonKind.TEXT, icon = "refresh", height = 32, tap = ::swap) }
      if (feeds.size > 1) ChipRow(Modifier.padding(bottom = 10.dp)) { feeds.forEachIndexed { i, f -> Chip(if (feeds.count { it.origin == f.origin } > 1) f.title else f.source.name, f.id == now.id) { at = i } } }
      if (list.books.isEmpty()) { if (list.ended && !list.busy) Box(Modifier.fillMaxWidth().padding(24.dp), Alignment.Center) { T(list.error ?: "沒有抓到書", 12.5f, color = cs.soft) } else Loading() } else Tiles(list.books.drop(shift).take(8))
    }
  }
}

// MARK: 同類推薦

/** 書籍詳情裡的同類推薦：先看這個書源、同作者和已經載入過的書源；不夠再多問幾個常用的；真的沒有就列熱門書 */
@Composable
fun SimilarBooks(b: Book) {
  val type = if (b.type == 3) 0 else b.type
  val old = DiscoverStore.similar[b.id]
  var found by remember { mutableStateOf(old) }
  val all = remember { Discover.chosen(AppState.discoverSources, type) }
  if (b.isPdf || found?.second?.isEmpty() == true || found == null && all.isEmpty() && AppState.source(b.origin) == null) return
  LaunchedEffect(Unit) { if (found == null) found = findSimilar(b, all, type) }
  Column(Modifier.padding(top = 18.dp), Arrangement.spacedBy(10.dp)) {
    val l = found?.second
    Row(Modifier.fillMaxWidth().height(32.dp).padding(start = 20.dp, end = 8.dp), Arrangement.SpaceBetween, Alignment.CenterVertically) {
      T(found?.first ?: "同類推薦", 17f, 700, serif = true)
      if (l != null && l.size > 6) YDButton("查看更多", ButtonKind.TEXT, height = 32) { Nav.push { Page(found!!.first) { LazyColumn(Modifier.fillMaxSize(), contentPadding = WindowInsets.navigationBars.asPaddingValues()) { items(l, { it.id }) { DiscoverRow(it) } } } } }
    }
    Row(Modifier.height(158.dp).horizontalScroll(rememberScrollState()).padding(horizontal = 20.dp), Arrangement.spacedBy(14.dp)) {
      if (l == null) repeat(5) { Box(Modifier.size(84.dp, 116.dp).background(cs.card, RoundedCornerShape(6.dp))) } else for (x in l.take(12)) Column(Modifier.width(84.dp).book(x)) {
        BookCover(x, 84.dp, anchor = false)
        T(x.name, 12.5f, 600, modifier = Modifier.padding(top = 6.dp), lines = 1)
        T(x.author.ifEmpty { x.originName }, 11f, color = cs.soft, modifier = Modifier.padding(top = 2.dp), lines = 1)
      }
    }
  }
}
private suspend fun findSimilar(b: Book, all: List<BookSource>, type: Int): Pair<String, List<Book>> = coroutineScope {
  val st = DiscoverStore
  val shelf = AppState.books
  val usual = Discover.usual(all, shelf).filter { it.url != b.origin }
  val nobody = setOf("佚名", "未知", "匿名")
  suspend fun search(s: BookSource, k: String, sec: Int, i: Int = 0) = try { Discover.limited(sec) { Discover.search(s, k, i) } } catch (e: CancellationException) { throw e } catch (_: Exception) { emptyList() }
  val mine = async {
    val a = SearchRank.author(b.author)
    val s = AppState.source(b.origin) ?: usual.firstOrNull()
    if (s == null || a.length < 2 || b.author.trim() in nobody || s.searchUrl.isEmpty() && !Aidoku.isAidoku(s.url)) emptyList() else search(s, b.author.trim(), 12).filter { SearchRank.author(it.author) == a }
  }
  // 看不出題材時，問最多三個書源同一本書的標籤
  val me = if (!Discover.vague(b)) b else {
    val l = Discover.usual(AppState.sources.filter { it.enabled && it.searchUrl.isNotEmpty() && it.type == b.type && it.url != b.origin }, shelf).take(3)
    Discover.borrow(b, l.mapIndexed { i, s -> async { search(s, b.name.trim(), 10, i) } }.awaitAll().flatten())
  }
  val taste = Discover.Taste(listOf(Discover.only(me)))
  val have = (shelf.map(Discover::key) + Discover.disliked.map(Discover::key) + Discover.key(b)).toSet()
  var src = all.filter { it.url == b.origin }
  st.wait(src)
  src = src + usual.filter { st.feeds[it.url] != null }
  fun feeds(l: List<BookSource>) = l.flatMap { st.feeds[it.url] ?: emptyList() }
  val list = DiscoverList()
  var now = Discover.favorites(feeds(src), taste).take(8)
  list.start(now)
  list.wait()
  val own = mine.await()
  suspend fun match(): List<Book> { val l = own + list.books; val t = HashMap(list.tags); val h = HashMap(list.hot); return withContext(Dispatchers.Default) { Discover.similar(me, l, t, h, have) } }
  var r = match()
  val more = usual.filter { st.feeds[it.url] == null }.take(3)
  if (r.size < 6 && more.isNotEmpty()) {
    st.wait(more)
    src = src + more
    val old = now.map { it.id }.toSet()
    now = now + Discover.favorites(feeds(more), taste).filter { it.id !in old }.take(8)
    list.start(now)
    list.wait()
    r = match()
  }
  var title = "同類推薦"
  if (r.isEmpty()) {
    // 沒有同類就不假裝，改列這個書源的熱門書
    val hot = DiscoverList()
    if (list.books.size < 12) { hot.start(feeds(src).let { f -> f.filter { it.has(Section.RANK) } + Discover.picks(f) }.take(3)); hot.wait() }
    r = (hot.books + list.books).filter { Discover.key(it) !in have }.distinctBy(Discover::key)
    if (r.isNotEmpty()) title = "大家也在看"
  }
  (title to r.take(60)).also { if (r.isNotEmpty()) st.similar[b.id] = it }
}

@Composable
private fun Featured(l: List<Discover.Pick>) {
  val p = rememberPagerState { l.size }
  val on = Tabs.shown(Tabs.EXPLORE) && !Nav.covered(LocalLayer.current)
  LaunchedEffect(p.settledPage, l.size, on) { if (on && l.size > 1) { delay(6000); if (!p.isScrollInProgress) p.animateScrollToPage((p.settledPage + 1) % l.size) } }
  Column {
    HorizontalPager(p, contentPadding = PaddingValues(horizontal = 16.dp), pageSpacing = 12.dp) { i ->
      val x = l.getOrNull(i) ?: return@HorizontalPager
      val b = x.book
      Row(Modifier.fillMaxWidth().height(146.dp).clip(RoundedCornerShape(22.dp)).background(cs.card).book(b).padding(14.dp), Arrangement.spacedBy(14.dp)) {
        BookCover(b, 84.dp, anchor = false)
        Column(Modifier.weight(1f), Arrangement.spacedBy(5.dp)) {
          T(x.reason.ifEmpty { b.originName }, 11.5f, 600, cs.accent, lines = 1)
          T(b.name, 17f, 800, lines = 1)
          T(listOf(b.author, b.originName).filter { it.isNotEmpty() }.joinToString(" · "), 12.5f, color = cs.soft, lines = 1)
          T(b.intro.take(120).sub("\\s+") { " " }, 12.5f, color = cs.soft, lines = 2, lineHeight = 1.5f)
        }
      }
    }
    Row(Modifier.fillMaxWidth().padding(top = 10.dp), Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally)) { for (i in l.indices) Box(Modifier.size(if (i == p.currentPage) 18.dp else 6.dp, 6.dp).background(if (i == p.currentPage) cs.accent else cs.line, CircleShape)) }
  }
}
@Composable
private fun RankTop(f: Discover.Feed) {
  val list = remember { DiscoverList() }
  LaunchedEffect(f.id) { list.start(listOf(f)) }
  Column {
    if (list.books.isEmpty()) { if (list.error != null) Box(Modifier.fillMaxWidth().padding(24.dp), Alignment.Center) { T(list.error!!, 12.5f, color = cs.soft) } else if (!list.ended) Loading() }
    list.books.take(5).forEachIndexed { i, b -> DiscoverRow(b, i + 1) }
  }
}

// MARK: 書單

private class FeedState { val list = DiscoverList(); var state by mutableIntStateOf(0) }
/** 記住一份書單並開始抓；[test] 有給時會往後多抓一些 */
@Composable
private fun rememberFeed(feeds: List<Discover.Feed>, test: ((Book) -> Boolean?)? = null): FeedState {
  val s = remember { FeedState() }
  val l = s.list
  LaunchedEffect(feeds.map { it.id }) { l.start(feeds) }
  // 篩選後不夠一個畫面就再往後抓，抓到兩百本還沒有就停
  LaunchedEffect(s.state, l.busy, l.books.size) {
    if ((s.state != 0 || test != null) && !l.busy && !l.ended && l.books.size < (if (test == null) 200 else 300)) {
      val n = l.books.count { if (test != null) test(it) == true else Discover.finished(it) == (s.state == 2) }
      if (n < (if (test == null) 6 else 20)) l.more()
    }
  }
  return s
}
/** [covers]：前四本用封面排在最上面。[test]：只留符合的，看不出來的（null）另外排在後面 */
private fun LazyListScope.feed(s: FeedState, ranked: Boolean = false, finished: Boolean = false, filter: Boolean = false, covers: String = "", test: ((Book) -> Boolean?)? = null) {
  val l = s.list
  val shown = if (test != null) l.books.filter { test(it) == true } else if (s.state == 0) l.books else l.books.filter { Discover.finished(it) == (s.state == 2) }
  val head = if (covers.isNotEmpty() && s.state == 0 && shown.size > 8) 4 else 0
  if (filter && l.books.any { Discover.finished(it) != null }) item { ChipRow(Modifier.padding(vertical = 6.dp)) { listOf("全部", "連載", "完結").forEachIndexed { i, t -> Chip(t, s.state == i) { s.state = i } } } }
  if (head > 0) item { Head(covers); Tiles(shown.take(head)); Head("更多") { T("${shown.size} 本", 13f, color = cs.soft) } }
  itemsIndexed(shown.drop(head)) { i, b ->
    if (i + head >= shown.size - 6) LaunchedEffect(l.books.size, l.busy) { l.more() }
    DiscoverRow(b, if (ranked) i + 1 else null, finished)
  }
  val maybe = if (test != null && !finished) l.books.filter { test(it) == null } else emptyList()
  if (maybe.isNotEmpty() && !l.busy && (l.ended || l.books.size >= 300)) { item { Head("近期連載") }; items(maybe.take(60)) { DiscoverRow(it) } }
  if (l.busy || !l.ended && (test == null || l.books.size < 300) && (s.state == 0 || shown.isNotEmpty())) item { Loading() }
  else if (shown.isEmpty() && maybe.isEmpty()) item { if (l.error == null || l.books.isNotEmpty()) EmptyHint("inbox_outlined", "沒有符合的書") else EmptyHint("cloud_off", "載入失敗", l.error) }
}

/** 一排小按鈕，很多個時只畫看得到的 */
@Composable
private fun LazyChips(content: LazyListScope.() -> Unit) = LazyRow(Modifier.fillMaxWidth().padding(vertical = 4.dp), contentPadding = PaddingValues(16.dp, 1.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), content = content)

/** 完本、新書、榜單：上面選欄目，下面是書單。[pool]：沒有這種欄目時改從哪裡挑 */
@Composable
private fun FeedPage(feeds: List<Discover.Feed>, ranked: Boolean = false, finished: Boolean = false, pool: List<Discover.Feed> = emptyList()) {
  val covers = if (ranked) "" else if (finished) "精選完本" else "新書搶先"
  if (feeds.isEmpty() && pool.isNotEmpty()) {
    val test: (Book) -> Boolean? = if (finished) Discover::finished else Discover::fresh
    val s = rememberFeed(pool, test)
    return TopList { feed(s, finished = finished, covers = covers, test = test) }
  }
  if (feeds.isEmpty()) return EmptyHint("inbox_outlined", "這些書源沒有這類欄目")
  var name by remember { mutableStateOf("") }
  val g = remember(feeds) { Discover.grouped(feeds) }
  // 不同榜單混在一起名次沒有意義，榜單沒有「全部」，從第一個開始
  val now = g.firstOrNull { it.name == name } ?: if (ranked) g[0] else null
  // 「全部」每個書源只取一個欄目，免得一次連太多次
  val one = now?.feeds ?: feeds.distinctBy { it.origin }
  key(now?.name) {
    val many = ranked && one.size > 1
    val s = rememberFeed(if (many) emptyList() else one)
    TopList {
      item { LazyChips { if (!ranked) item { Chip("全部", now == null) { name = "" } }; items(g) { c -> Chip(c.name, c.name == now?.name) { name = c.name } } } }
      if (many) items(one) { Head(it.source.name); RankTop(it) } else feed(s, ranked, finished, covers = covers)
    }
  }
}

@Composable
private fun CategoryPage(groups: List<Discover.Group>, sources: List<BookSource>, start: String) {
  var only by remember { mutableStateOf("") }
  var name by remember { mutableStateOf(start) }
  var open by remember { mutableStateOf(false) }
  val g = remember(groups, only) { if (only.isEmpty()) groups else groups.mapNotNull { x -> x.feeds.filter { it.origin == only }.let { if (it.isEmpty()) null else Discover.Group(x.name, it) } } }
  val now = g.firstOrNull { it.name == name } ?: g.firstOrNull()
  key(only, now?.name) {
    val s = rememberFeed(now?.feeds ?: emptyList())
    TopList {
      item { LazyChips { item { Chip("全部書源", only.isEmpty()) { only = "" } }; items(sources) { x -> Chip(x.name, only == x.url) { only = x.url } } } }
      if (now == null) item { EmptyHint("inbox_outlined", "這些書源沒有這類欄目") } else {
        item {
          Column(Modifier.padding(16.dp, 4.dp, 16.dp, 6.dp).background(cs.card, RoundedCornerShape(20.dp)).padding(12.dp), Arrangement.spacedBy(8.dp), Alignment.CenterHorizontally) {
            for (r in (if (open) g else g.take(12)).chunked(3)) Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
              for (c in r) { val on = c.name == now.name; Box(Modifier.weight(1f).height(40.dp).clip(RoundedCornerShape(12.dp)).background(if (on) cs.accent else cs.deep).press { name = c.name }.padding(horizontal = 6.dp), Alignment.Center) { T(c.name, if (c.name.length > 6) 12f else 14f, if (on) 700 else 500, if (on) cs.accent.on else cs.ink, lines = 1) } }
              repeat(3 - r.size) { Spacer(Modifier.weight(1f)) }
            }
            if (g.size > 12) YDButton(if (open) "收起" else "展開全部 ${g.size} 個分類", ButtonKind.TEXT, icon = if (open) "expand_less" else "expand_more", height = 36) { open = !open }
          }
        }
        feed(s, filter = true, covers = now.name)
      }
    }
  }
}
