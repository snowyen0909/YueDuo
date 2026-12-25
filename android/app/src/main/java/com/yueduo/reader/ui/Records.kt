package com.yueduo.reader.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.unit.dp
import com.yueduo.reader.AppState
import com.yueduo.reader.core.*
import com.yueduo.reader.reader.openBook
import kotlinx.coroutines.*
import java.util.Calendar

// MARK: 閱讀紀錄

/** 紀錄裡的書；不在書架上的用當時記下的資料 */
private fun bookOf(u: String): Pair<Book, Boolean> {
  AppState.books.firstOrNull { it.bookUrl == u }?.let { return it to true }
  val n = ReadingStats.names[u] ?: emptyList()
  fun at(i: Int) = n.getOrElse(i) { "" }
  val b = Book(name = at(0).ifEmpty { u }, author = at(1), coverUrl = at(2), origin = at(3), bookUrl = u, originName = AppState.source(at(3))?.name ?: Aidoku.source(at(3))?.name ?: "")
  // 舊紀錄沒存類型，照書源判斷
  return b.copy(type = at(4).toIntOrNull() ?: Aidoku.source(b.origin)?.let { if (it.novel) 0 else 2 } ?: 0).let { it.copy(type = BookKind.of(it, AppState.source(it.origin))) } to false
}
private fun Calendar.day0() = apply { set(Calendar.HOUR_OF_DAY, 0); set(Calendar.MINUTE, 0); set(Calendar.SECOND, 0); set(Calendar.MILLISECOND, 0) }
private fun ago(ms: Long) = Math.round((Calendar.getInstance().day0().timeInMillis - Calendar.getInstance().apply { timeInMillis = ms }.day0().timeInMillis) / 86_400_000.0).toInt()
private fun group(ms: Long) = ago(ms).let { d -> if (ms == 0L) "更早" else if (d <= 0) "今天" else if (d == 1) "昨天" else if (d < 7) "這週" else if (d < 31) "這個月" else "更早" }
private fun time(ms: Long): String {
  if (ms == 0L) return ""
  val c = Calendar.getInstance().apply { timeInMillis = ms }
  val hm = "%02d:%02d".format(c[Calendar.HOUR_OF_DAY], c[Calendar.MINUTE])
  val md = "${c[Calendar.MONTH] + 1}/${c[Calendar.DAY_OF_MONTH]}"
  return if (ago(ms) <= 1) hm else if (c[Calendar.YEAR] == Calendar.getInstance()[Calendar.YEAR]) "$md $hm" else "${c[Calendar.YEAR]}/$md"
}
private fun minutes(m: Int) = if (m < 60) "$m 分鐘" else "${m / 60} 小時 ${m % 60} 分"

@Composable
fun HistoryView() {
  AppState.tick
  var q by remember { mutableStateOf<String?>(null) }
  val k = q?.trim() ?: ""
  val off = Prefs.bool("incognito")
  val all = ReadingStats.history().filter { e -> k.isEmpty() || ReadingStats.names[e.url]?.take(2)?.any { it.contains(k, true) } == true }
  Page("閱讀紀錄", actions = {
    IconButton(if (q != null) "close" else "search", "搜尋") { q = if (q == null) "" else null }
    IconButton(if (off) "visibility_off" else "visibility_outlined", if (off) "關閉無痕模式" else "開啟無痕模式", color = if (off) cs.accent else cs.ink) { Prefs.set("incognito", !off) }
    IconButton("delete_outline", "清空閱讀紀錄", enabled = all.isNotEmpty()) { Dialog.confirm("清空閱讀紀錄？", "書架和閱讀進度不受影響。", "清空", true) { ReadingStats.clearHistory() } }
  }) {
    q?.let { t -> Box(Modifier.padding(16.dp, 0.dp, 16.dp, 8.dp)) { InputBox(t, "搜尋書名或作者", icon = "search", focus = true) { q = it } } }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 60.dp)) {
      if (off) item { Row(Modifier.padding(16.dp, 8.dp, 16.dp, 4.dp).fillMaxWidth().background(cs.deep, RoundedCornerShape(20.dp)).padding(18.dp), Arrangement.spacedBy(16.dp), Alignment.CenterVertically) { Icon("visibility_off"); Column { T("無痕模式開啟中", 16f, 600); T("不留紀錄，也不算進統計", 12f) } } }
      if (all.isEmpty()) item { Box(Modifier.padding(top = 80.dp)) { EmptyHint("history", if (k.isEmpty()) "還沒有閱讀紀錄" else "找不到「$k」") } }
      for (g in listOf("今天", "昨天", "這週", "這個月", "更早")) {
        val l = all.filter { group(it.last) == g }
        if (l.isEmpty()) continue
        item(g) { SectionTitle(g) }
        items(l, key = { it.url }) { e ->
          val shape = RoundedCornerShape(if (e === l.first()) 16.dp else 0.dp, if (e === l.first()) 16.dp else 0.dp, if (e === l.last()) 16.dp else 0.dp, if (e === l.last()) 16.dp else 0.dp)
          Box(Modifier.padding(horizontal = 16.dp).clip(shape).background(cs.card)) { SwipeDelete({ ReadingStats.removeHistory(e.url) }) { Entry(e) } }
        }
      }
    }
  }
}

@Composable
private fun Entry(e: ReadingStats.Entry) {
  val (b, on) = bookOf(e.url)
  val m = e.seconds / 60
  Row(Modifier.fillMaxWidth().press { if (on) openBook(b) else Nav.push { DetailView(b) } }.padding(18.dp, 9.dp), Arrangement.spacedBy(16.dp), Alignment.CenterVertically) {
    BookCover(b, 40.dp, radius = 4.dp, anchor = false)
    Column(Modifier.weight(1f), Arrangement.spacedBy(3.dp)) {
      T(b.name, 16f, 600, lines = 1)
      T(listOf(mapOf(1 to "聽書", 2 to "漫畫", 4 to "影片")[b.type] ?: "", if (on && b.durChapterTitle.isNotEmpty()) "讀到 ${b.durChapterTitle}" else b.author, time(e.last), if (e.seconds == 0) "" else "讀了 " + if (m < 1) "不到 1 分鐘" else minutes(m)).filter { it.isNotEmpty() }.joinToString("・"), 12f, color = cs.soft, lines = 2)
    }
    if (on) T(if (b.type == 1) "繼續聽" else if (b.type == 4) "繼續看" else "繼續讀", 14f, 600, cs.accent) else T("不在書架", 11.5f, color = cs.soft)
  }
}

// MARK: 下載管理

@Composable
fun DownloadsView() {
  AppState.tick
  val run = Downloader.progress
  var items by remember { mutableStateOf<List<Pair<Book, ChapterStore.Stat>>?>(null) }
  var round by remember { mutableIntStateOf(0) }
  LaunchedEffect(run.size, round) { val l = AppState.books.filter { !it.isLocal }; items = withContext(Dispatchers.IO) { l.mapNotNull { b -> ChapterStore.stat(b)?.let { b to it } }.sortedByDescending { it.second.bytes } } }
  Page("下載管理") {
    val l = items
    if (l == null) Box(Modifier.fillMaxSize(), Alignment.Center) { Spinner() } else ListPage {
      if (run.isNotEmpty()) {
        SectionTitle("正在下載")
        GroupCard(*run.keys.sorted().map { k -> @Composable {
          val p = run[k] ?: Downloader.Progress(0, 1)
          val b = AppState.books.firstOrNull { it.id == k }
          Row(Modifier.padding(18.dp, 10.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f), Arrangement.spacedBy(6.dp)) { T(b?.name ?: k, 16f, 600, lines = 1); ThinProgress(p.done.toDouble() / maxOf(p.total, 1)); T("${p.done} / ${p.total} 章", 12f, color = cs.soft) }
            if (b != null) IconButton("stop_circle_outlined", "停止") { Downloader.cancel(b) }
          }
        } }.toTypedArray())
      }
      SectionTitle("已下載　" + UserFiles.text(l.sumOf { it.second.bytes }))
      if (l.isEmpty()) Box(Modifier.padding(top = 40.dp)) { EmptyHint("download_outlined", "還沒有下載", "在書籍詳情頁按「下載」存章節") } else GroupCard(*l.map { (b, s) -> @Composable {
        Row(Modifier.fillMaxWidth().press { downloaded(b) { round++ } }.padding(18.dp, 10.dp), Arrangement.spacedBy(16.dp), Alignment.CenterVertically) {
          BookCover(b, 40.dp, radius = 4.dp, anchor = false)
          Column(Modifier.weight(1f), Arrangement.spacedBy(4.dp)) {
            T(b.name, 16f, 600, lines = 1)
            T("${b.originName}・${UserFiles.text(s.bytes)}", 12f, color = cs.soft, lines = 1)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) { ThinProgress(s.chapters.toDouble() / maxOf(s.total, 1), Modifier.weight(1f)); T("${s.chapters} / ${s.total} 章", 12f, color = cs.soft) }
          }
        }
      } }.toTypedArray())
    }
  }
}
private fun downloaded(b: Book, changed: () -> Unit) = AppState.scope.launch {
  val (toc, l) = withContext(Dispatchers.IO) { val t = ChapterStore.loadToc(b) ?: emptyList(); val h = ChapterStore.cached(b); t to t.filter { it.url.md5 in h } }
  fun go(i: Int) = openBook(if (i == b.durChapterIndex) b else b.copy(durChapterIndex = i, durChapterPos = 0))
  Sheet.show(0.7f) {
    ListRow(b.name, "已下載 ${l.size} / ${toc.size} 章")
    Row(Modifier.padding(12.dp, 0.dp, 12.dp, 8.dp), Arrangement.spacedBy(8.dp)) {
      YDButton("繼續閱讀", modifier = Modifier.weight(1f), icon = "menu_book_outlined", enabled = toc.isNotEmpty()) { Nav.close { go(b.durChapterIndex) } }
      YDButton("刪除下載", ButtonKind.OUTLINE, Modifier.weight(1f), "delete_outline") { Dialog.confirm("刪除「${b.name}」已下載的章節？", "書架和閱讀進度不受影響。", "刪除", true) { Nav.close { AppState.scope.launch { withContext(Dispatchers.IO) { ChapterStore.clear(b) }; changed() } } } }
    }
    Line()
    LazyColumn(Modifier.weight(1f)) { items(l, key = { it.index }) { c -> ListRow(c.title, trailing = { if (c.index == b.durChapterIndex) Icon("bookmark", 18f) }) { Nav.close { go(c.index) } } } }
  }
}

// MARK: Cookie

@Composable
fun CookieView() {
  var round by remember { mutableIntStateOf(0) }
  val all = remember(round) { CookieStore.export().mapNotNull { (k, v) -> CookieStore.format(v.asMap().mapValues { Json.text(it.value) }).takeIf { it.isNotEmpty() }?.let { k to it } }.sortedBy { it.first } }
  fun edit(u: String, c: String) = Dialog.prompt("編輯 Cookie", c, hint = "a=1; b=2", ok = "儲存", empty = true) { if (it.isEmpty()) CookieStore.remove(u) else CookieStore.replace(u, it); round++ }
  Page("Cookie 管理", actions = { IconButton("add", "新增") { Dialog.prompt("網址", hint = "https://…") { edit(it, "") } } }) {
    if (all.isEmpty()) EmptyHint("cookie_outlined", "沒有 Cookie", "登入書源或在瀏覽器登入網站後會出現在這裡") else ListPage {
      GroupCard(*all.map { (d, c) -> @Composable { key(d) { SwipeDelete({ CookieStore.remove("https://$d"); round++ }) { ListRow(d, c, trailing = { Icon("chevron_right", color = cs.soft) }) { edit("https://$d", c) } } } } }.toTypedArray(), modifier = Modifier.padding(top = 8.dp))
    }
  }
}

// MARK: 統計

private val units = listOf("章", "頁", "作品", "小時")
private fun hours(s: Int): String { val h = s / 3600.0; return if (h == 0.0) "0" else if (h < 10) "%.1f".format(h) else "${Math.round(h)}" }

@Composable
fun StatsView() {
  AppState.tick
  val now = Calendar.getInstance()
  var year by remember { mutableIntStateOf(now[Calendar.YEAR]) }
  var metric by remember { mutableIntStateOf(0) }
  val days = ReadingStats.days
  val y = days.filter { it.key.startsWith("$year-") }
  val vals = listOf("${y.values.sumOf { it.chapters }}", "${y.values.sumOf { it.pages }}", "${y.values.flatMap { it.books.keys }.toSet().size}", hours(y.values.sumOf { it.seconds }))
  val years = (days.keys.mapNotNull { it.take(4).toIntOrNull() } + now[Calendar.YEAR]).distinct().sortedDescending()
  @Composable fun Card(content: @Composable ColumnScope.() -> Unit) = Column(Modifier.padding(horizontal = 16.dp).fillMaxWidth().background(cs.card, RoundedCornerShape(20.dp)).padding(18.dp), content = content)
  Page("閱讀統計", actions = { IconButton("history", "閱讀紀錄") { Nav.push { HistoryView() } }; IconButton("delete_outline", "清除統計資料") { Dialog.confirm("清除統計資料？", "閱讀時間和每日紀錄都會清除，無法復原。", "清除", true) { ReadingStats.clearStats() } } }) {
    ListPage {
      SectionTitle("連續閱讀天數")
      Card {
        val n = ReadingStats.streak
        val best = ReadingStats.longest
        val d = days[ReadingStats.key(now)]
        if (n == 0) Column(Modifier.fillMaxWidth().height(80.dp), Arrangement.spacedBy(4.dp, Alignment.CenterVertically), Alignment.CenterHorizontally) { T("未連續閱讀", 20f, 700); T(if (best > 0) "最長紀錄 $best 天" else "每天閱讀來開啟新紀錄。", 14f, color = cs.soft) }
        else Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
          Icon("local_fire_department", 44f, Color(0xFFFB8C00))
          Column { T("$n 天", 30f, 800); T("最長紀錄 $best 天・" + if (d?.active == true) "今天讀了 ${minutes(d.seconds / 60)}" else "今天還沒讀", 13f, color = cs.soft) }
        }
      }
      Spacer(Modifier.height(12.dp))
      Card { Heatmap(days) }
      Row(Modifier.fillMaxWidth().padding(end = 16.dp), Arrangement.SpaceBetween, Alignment.Bottom) { SectionTitle("統計資料"); YDButton("$year 年", ButtonKind.TEXT, height = 36, enabled = years.size > 1) { Sheet.pick(years.map { null to "$it 年" }, years.indexOf(year)) { year = years[it] } } }
      Card {
        Row(Modifier.height(132.dp), Arrangement.spacedBy(12.dp), Alignment.Bottom) {
          Column(Modifier.width(104.dp), Arrangement.spacedBy(4.dp)) { T(vals[metric], if (vals[metric].length > 4) 32f else 48f, 800, lines = 1); T(units[metric], 18f, 700) }
          Bars(monthly(y, metric), year == now[Calendar.YEAR])
        }
      }
      Row(Modifier.padding(16.dp, 12.dp, 16.dp, 0.dp), Arrangement.spacedBy(10.dp)) {
        for (i in 0..3) { val on = i == metric; Column(Modifier.weight(1f).background(if (on) cs.tint else cs.card, RoundedCornerShape(16.dp)).tap { metric = i }.padding(4.dp, 18.dp), Arrangement.spacedBy(2.dp), Alignment.CenterHorizontally) { T(vals[i], if (vals[i].length > 4) 18f else 26f, 800, lines = 1); T(units[i], 14f, color = cs.soft) } }
      }
    }
  }
}
private fun monthly(y: Map<String, ReadingStats.Day>, metric: Int): List<Double> {
  val out = DoubleArray(12)
  val b = List(12) { HashSet<String>() }
  for ((k, d) in y) { val m = (k.drop(5).take(2).toIntOrNull() ?: continue) - 1; if (m !in 0..11) continue; b[m] += d.books.keys; out[m] += when (metric) { 0 -> d.chapters.toDouble(); 1 -> d.pages.toDouble(); else -> d.seconds / 3600.0 } }
  return if (metric == 2) b.map { it.size.toDouble() } else out.toList()
}
@Composable
private fun RowScope.Bars(v: List<Double>, current: Boolean) {
  val mx = v.max()
  val p = if (mx > 0) Math.pow(10.0, Math.floor(Math.log10(mx))) else 1.0
  val top = if (mx <= 0) 10.0 else (listOf(1, 2, 5, 10).firstOrNull { mx <= it * p } ?: 10) * p
  val now = Calendar.getInstance()[Calendar.MONTH]
  val line = cs.line
  val accent = cs.accent
  Column(Modifier.weight(1f).fillMaxHeight(), Arrangement.spacedBy(4.dp)) {
    Row(Modifier.weight(1f)) {
      Canvas(Modifier.weight(1f).fillMaxHeight().padding(vertical = 6.dp)) {
        for (f in 0..2) drawLine(line.copy(alpha = 0.6f), Offset(0f, size.height * f / 2), Offset(size.width, size.height * f / 2), 1.dp.toPx())
        val w = size.width / 12
        v.forEachIndexed { i, x -> val h = size.height * (if (x <= 0) 0.03f else maxOf(x / top, 0.04).toFloat()); drawRoundRect(if (x <= 0) line else if (current && i == now) accent else accent.copy(alpha = 0.55f), Offset(w * i + (w - 9.dp.toPx()) / 2, size.height - h), Size(9.dp.toPx(), h), CornerRadius(3.dp.toPx())) }
      }
      Column(Modifier.width(32.dp).fillMaxHeight(), Arrangement.SpaceBetween, Alignment.End) { for (f in listOf(1.0, 0.5, 0.0)) T((top * f).let { if (it == Math.rint(it)) "${it.toInt()}" else "%.1f".format(it) }, 10f, color = cs.soft) }
    }
    Row(Modifier.padding(end = 32.dp)) { for (i in 0 until 12 step 2) T("${i + 1}月", 10f, color = cs.soft, modifier = Modifier.weight(1f), lines = 1) }
  }
}
/** 一欄一週，最右邊是這週 */
@Composable
private fun Heatmap(days: Map<String, ReadingStats.Day>) {
  val accent = cs.accent
  val empty = cs.highest
  BoxWithConstraints(Modifier.fillMaxWidth()) {
    val gap = 4.dp
    val n = ((maxWidth + gap) / 22.dp).toInt()
    val size = (maxWidth - gap * (n - 1)) / n
    val today = Calendar.getInstance().day0()
    val first = (today.clone() as Calendar).apply { add(Calendar.DAY_OF_MONTH, -(get(Calendar.DAY_OF_WEEK) - 1) - 7 * (n - 1)) }
    fun at(d: Int) = (first.clone() as Calendar).apply { add(Calendar.DAY_OF_MONTH, d) }
    fun month(w: Int) = at(7 * w + 6)[Calendar.MONTH] + 1
    var last = -9
    Box(Modifier.height(24.dp + (size + gap) * 7)) {
      for (w in 0 until n) if ((w == 0 || month(w) != month(w - 1)) && w - last >= 3) { last = w; T("${month(w)}月", 12f, 600, modifier = Modifier.offset((size + gap) * w)) }
      Canvas(Modifier.padding(top = 24.dp).fillMaxSize()) {
        val s = size.toPx()
        val r = CornerRadius(4.dp.toPx())
        for (i in 0 until n * 7) {
          val d = at(i)
          if (d.after(today)) break
          val x = days[ReadingStats.key(d)]
          val m = (x?.seconds ?: 0) / 60
          val o = Offset((i / 7) * (s + gap.toPx()), (i % 7) * (s + gap.toPx()))
          drawRoundRect(if (x?.active == true) accent.copy(alpha = if (m < 10) 0.3f else if (m < 30) 0.5f else if (m < 60) 0.75f else 1f) else empty, o, Size(s, s), r)
          if (d.timeInMillis == today.timeInMillis) drawRoundRect(accent, o, Size(s, s), r, Stroke(1.5.dp.toPx()))
        }
      }
    }
  }
  Row(Modifier.fillMaxWidth().padding(top = 6.dp), Arrangement.spacedBy(3.dp, Alignment.End), Alignment.CenterVertically) {
    T("少", 11f, color = cs.soft)
    for (a in listOf(0f, 0.3f, 0.5f, 0.75f, 1f)) Box(Modifier.size(11.dp).background(if (a == 0f) empty else accent.copy(alpha = a), RoundedCornerShape(3.dp)))
    T("多", 11f, color = cs.soft)
  }
}
