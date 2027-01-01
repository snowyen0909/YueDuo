package com.yueduo.reader.ui

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import com.yueduo.reader.AppState
import com.yueduo.reader.DownloadService
import com.yueduo.reader.MainActivity
import com.yueduo.reader.core.*
import com.yueduo.reader.reader.openBook
import com.yueduo.reader.browser.Web
import com.yueduo.reader.browser.WebRequest
import kotlinx.coroutines.*
import kotlin.math.roundToInt

/** 書籍詳情 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun DetailView(start: Book) {
  AppState.tick
  var book by remember { mutableStateOf(start) }
  var chapters by remember { mutableStateOf<List<Chapter>?>(null) }
  var saved by remember { mutableStateOf<Set<String>>(emptySet()) }
  var error by remember { mutableStateOf<String?>(null) }
  /** 網站只給 TXT 時的下載頁 */
  var txt by remember { mutableStateOf<String?>(null) }
  var check by remember { mutableStateOf<SiteCheck?>(null) }
  var intro by remember { mutableStateOf(false) }
  var reversed by remember { mutableStateOf(false) }
  val scope = rememberCoroutineScope()
  val shelf = AppState.books.firstOrNull { it.id == book.id }
  /** 書架上那份才有最新進度 */
  val b = shelf ?: book
  suspend fun recount() { val k = book; saved = withContext(Dispatchers.IO) { ChapterStore.cached(k) } }

  /** 先上網更新，失敗才用存下來的目錄 */
  suspend fun load(cache: Boolean) {
    error = null
    txt = null
    check = null
    AppState.ready.await()
    val k = AppState.books.firstOrNull { it.id == book.id } ?: book
    if (cache && chapters == null && (AppState.books.any { it.id == k.id } || k.isLocal)) chapters = withContext(Dispatchers.IO) { ChapterStore.loadToc(k) }
    recount()
    if (k.isLocal) { if (chapters == null) error = "本機書籍的檔案不見了，請重新匯入"; return }
    if (!cache) chapters = null
    try {
      val t0 = System.nanoTime()
      val (n, c) = BookLoader.update(k, AppState.source(k.origin), ScriptWorker.detail)
      Perf.since("載入詳情與目錄", t0)
      if (c.isEmpty()) throw AppError("目錄是空的")
      val x = n.copy(totalChapters = c.size, lastChapter = c.last().title)
      withContext(Dispatchers.IO) { ChapterStore.saveToc(x, c) }
      AppState.updated(k, x)
      book = AppState.books.firstOrNull { it.id == x.id } ?: x
      chapters = ChapterPatches.toc(x, c)
    } catch (e: CancellationException) { throw e } catch (e: Exception) {
      if (chapters == null) chapters = withContext(Dispatchers.IO) { ChapterStore.loadToc(k) }
      error = e.say
      check = e as? SiteCheck
      txt = (e as? NoChapters)?.txt
    }
  }
  LaunchedEffect(Unit) { load(true) }
  LaunchedEffect(Nav.layers.size) { recount() }
  // 先把要讀的那章抓好，點開始閱讀就能直接看到字
  LaunchedEffect(chapters) { val l = chapters; if (l != null && l.isNotEmpty() && b.type == 0 && !b.isLocal) withContext(Dispatchers.IO) { runCatching { ChapterStore.load(b, AppState.source(b.origin), l, b.durChapterIndex.coerceIn(0, l.size - 1), ScriptWorker.reader) } } }

  fun change() = changeSource(b) { p ->
    chapters = null
    error = null
    scope.launch {
      try {
        val (n, c) = ChangeSource.move(b, p, AppState.source(p.origin))
        if (shelf != null) AppState.replace(b, n)
        book = if (shelf != null) n else n.copy(durChapterIndex = 0, durChapterTitle = "")
        chapters = c
        recount()
        Toast.show("已換到「${n.originName}」")
      } catch (e: CancellationException) { throw e } catch (e: Exception) { Toast.show("換源失敗：${e.say}"); load(true) }
    }
  }
  fun edit() = editBook(b) { n, reset ->
    book = n
    AppState.edited(n)
    Toast.show(if (reset) "已還原，重新整理中…" else "已儲存書籍資訊")
    if (reset) scope.launch { load(false) }
  }
  fun open(i: Int? = null) = openBook(if (i == null || i == b.durChapterIndex) b else b.copy(durChapterIndex = i, durChapterPos = 0))
  val total = chapters?.size ?: 0
  val done = chapters?.count { it.url.md5 in saved } ?: 0
  val p = Downloader.progress[b.id]

  Column(Modifier.fillMaxSize().background(cs.bg)) {
    Row(Modifier.fillMaxWidth().background(cs.deep).statusBarsPadding().height(56.dp).padding(horizontal = 6.dp), verticalAlignment = Alignment.CenterVertically) {
      IconButton("arrow_back_ios_new", "返回", 20f) { Nav.pop() }
      T(b.name, 16f, 700, modifier = Modifier.weight(1f).padding(start = 4.dp), lines = 1)
      if (b.bookUrl.startsWith("http")) IconButton("open_in_new", "開啟網頁", 22f) { Web.open(WebRequest(AnalyzedUrl.options(b.bookUrl)?.first ?: b.bookUrl, b.name)) }
      IconButton("edit_outlined", "編輯書籍") { edit() }
      IconButton("refresh", "重新整理") { scope.launch { load(false) } }
    }
    LazyColumn(Modifier.weight(1f)) {
      item {
        Row(Modifier.fillMaxWidth().background(cs.deep).padding(20.dp, 4.dp, 20.dp, 22.dp), Arrangement.spacedBy(18.dp), Alignment.Bottom) {
          BookCover(b, 112.dp, Modifier.tap { edit() }, 8.dp)
          Column(Modifier.weight(1f)) {
            T(b.name, 24f, 700, lines = 3, serif = true)
            T(b.author.ifEmpty { "佚名" }, 14f, 600, cs.accent, Modifier.padding(top = 6.dp).tap { if (b.author.isNotEmpty()) Nav.push { SearchView(b.author) } })
            val info = Discover.info(b)
            if (info.tags.isNotEmpty() || info.state.isNotEmpty()) FlowRow(Modifier.padding(top = 8.dp), Arrangement.spacedBy(6.dp), Arrangement.spacedBy(6.dp)) { if (info.state.isNotEmpty()) Tag(info.state, cs.tint); for (x in info.tags.take(5)) Tag(x, cs.card) }
            if (b.originName.isNotEmpty()) T("來源：" + b.originName, 12f, color = cs.soft, modifier = Modifier.padding(top = 8.dp), lines = 1)
          }
        }
        Row(Modifier.padding(20.dp, 18.dp, 20.dp, 0.dp).background(cs.card, RoundedCornerShape(16.dp)).padding(vertical = 14.dp), verticalAlignment = Alignment.CenterVertically) {
          // 書源有給的才列；太擠時不列已下載（下面的離線快取看得到）
          val info = Discover.info(b)
          val l = arrayListOf((if (chapters == null) "—" else "$total") to (if (b.type == 2) "話" else "章節"), (if (b.durChapterTitle.isEmpty() || total == 0) "未讀" else "${((b.durChapterIndex + 1.0) / total * 100).roundToInt()}%") to "已讀")
          if (info.updated.isNotEmpty()) l += info.updated to "更新"
          info.rating?.let { l += "%.1f".format(it) to "評分" }
          if (info.words.isNotEmpty()) l += info.words to "字數"
          if (l.size < 5) l += if (b.isLocal) "本機" to "來源" else "$done" to "已下載"
          l.forEachIndexed { i, (v, t) ->
            if (i > 0) Box(Modifier.size(0.6.dp, 30.dp).background(cs.line))
            Column(Modifier.weight(1f).padding(horizontal = 2.dp), Arrangement.spacedBy(2.dp), Alignment.CenterHorizontally) { T(v, if (l.size < 5 || v.length < 6) 18f else if (v.length < 8) 14f else 11.5f, 700, lines = 1); T(t, 11f, color = cs.soft) }
          }
        }
        if (!b.isLocal || b.type == 0) Column(Modifier.padding(20.dp, 12.dp, 20.dp, 0.dp).fillMaxWidth().background(cs.card, RoundedCornerShape(16.dp)).padding(16.dp, 12.dp, 8.dp, 12.dp), Arrangement.spacedBy(10.dp)) {
          if (!b.isLocal) Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon("download_for_offline_outlined", color = cs.accent)
            Column(Modifier.weight(1f), Arrangement.spacedBy(2.dp)) {
              T("離線快取", 14f, 700)
              T(if (p != null) "正在快取 ${p.done}/${p.total} 章" else if (total == 0) "目錄載入中…" else if (done == 0) "未快取" else if (done >= total) "已快取全部 $total 章" else "已快取 $done/$total 章", 12f, color = cs.soft, lines = 1)
              if (p != null) ThinProgress(p.done.toDouble() / maxOf(p.total, 1), Modifier.padding(top = 4.dp))
            }
            if (p != null) YDButton("取消", ButtonKind.TEXT, height = 40) { Downloader.cancel(b) } else {
              YDButton("快取全書", ButtonKind.TEXT, height = 40, enabled = total > 0 && done < total) { startDownload(b, chapters ?: emptyList()) { scope.launch { recount() } } }
              IconButton("more_horiz", "更多") { downloadSheet(b, chapters ?: emptyList(), b.durChapterIndex) { scope.launch { recount() } } }
            }
          }
          if (b.type == 0) Row(Modifier.padding(end = 8.dp), Arrangement.spacedBy(10.dp)) {
            YDButton("匯出 EPUB", ButtonKind.OUTLINE, Modifier.weight(1f), "menu_book_outlined", enabled = total > 0) { exportBook(b, chapters ?: emptyList(), "epub") }
            YDButton("匯出 TXT", ButtonKind.OUTLINE, Modifier.weight(1f), "description_outlined", enabled = total > 0) { exportBook(b, chapters ?: emptyList(), "txt") }
          }
        }
        if (b.intro.isNotBlank()) Column(Modifier.fillMaxWidth().tap { intro = !intro }.padding(20.dp, 18.dp, 20.dp, 0.dp), Arrangement.spacedBy(6.dp)) {
          T("簡介", 17f, 700, serif = true)
          T(b.intro.trim(), 14f, color = cs.ink.copy(alpha = 0.85f), lines = if (intro) Int.MAX_VALUE else 3, lineHeight = 1.7f)
          T(if (intro) "收起" else "展開全文", 13f, color = cs.accent)
        }
        // 看到一半、好幾天沒看的小說
        chapters?.let { c ->
          if (b.type == 0 && Prefs.bool("readerCompanion") && b.durChapterIndex in 1 until c.size && b.lastReadTime > 0 && System.currentTimeMillis() - b.lastReadTime > 3 * 86_400_000L) Row(Modifier.padding(20.dp, 14.dp, 20.dp, 0.dp).fillMaxWidth().clip(RoundedCornerShape(16.dp)).background(cs.card)
            .press { showCompanion(Companion.Span(b, AppState.source(b.origin), c, b.durChapterIndex)) }.padding(14.dp, 10.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) { Duoyue(40.dp); T("好幾天沒看了，要回顧一下前情嗎？", 14f, modifier = Modifier.weight(1f)); Icon("chevron_right", 20f, cs.soft) }
        }
        // 詳情載入後才知道題材
        if (chapters != null || error != null) key(b.id) { SimilarBooks(b) }
        error?.let { e ->
          Row(Modifier.padding(16.dp, 12.dp, 16.dp, 0.dp).fillMaxWidth().background(cs.tint, RoundedCornerShape(20.dp)).padding(16.dp, 10.dp, 8.dp, 10.dp), Arrangement.spacedBy(6.dp), Alignment.CenterVertically) {
            Icon("error_outline", color = cs.accent)
            T(e, 13f, modifier = Modifier.weight(1f).padding(start = 4.dp))
            val t = txt
            val c = check
            if (c != null) YDButton("去驗證", ButtonKind.TEXT, height = 36) { scope.launch { if (Web.challenge(c.url, c.userAgent)) load(false) } } else if (t != null) YDButton("下載頁", ButtonKind.TEXT, height = 36) { Web.open(WebRequest(t, b.name)) } else YDButton("重試", ButtonKind.TEXT, height = 36) { scope.launch { load(false) } }
            if (!b.isLocal) YDButton("換源", ButtonKind.TEXT, height = 36) { change() }
          }
        }
        Row(Modifier.padding(20.dp, 18.dp, 8.dp, 4.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
          T("目錄", 17f, 700, serif = true)
          T(chapters?.let { l -> l.lastOrNull()?.let { "最新：" + it.title } ?: "" } ?: if (error == null) "載入中" else "", 12.5f, color = cs.soft, modifier = Modifier.weight(1f), lines = 1)
          IconButton(if (reversed) "arrow_upward" else "arrow_downward", "反轉排序", 18f) { reversed = !reversed }
        }
      }
      val l = chapters
      if (l == null) { if (error == null) item { Box(Modifier.fillMaxWidth().padding(32.dp), Alignment.Center) { Spinner() } } } else items(l.size, key = { it }) { n ->
        val i = if (reversed) l.size - 1 - n else n
        val on = i == b.durChapterIndex && b.durChapterTitle.isNotEmpty()
        Row(Modifier.padding(horizontal = 16.dp).fillMaxWidth().press { open(i) }.padding(8.dp, 12.dp), Arrangement.spacedBy(6.dp), Alignment.CenterVertically) {
          T("${i + 1}", 12f, color = cs.soft.copy(alpha = 0.7f), modifier = Modifier.width(38.dp))
          T(if (b.origin == WebReader.ORIGIN) WebReader.displayTitle(l[i].title) else l[i].title, 14.5f, if (on) 800 else 500, if (on) cs.accent else null, Modifier.weight(1f), lines = 1)
          if (!b.isLocal && l[i].url.md5 in saved) Icon("offline_pin", 15f, cs.soft.copy(alpha = 0.6f))
        }
      }
      item { Spacer(Modifier.height(24.dp)) }
    }
    Line()
    Row(Modifier.navigationBarsPadding().padding(16.dp, 12.dp), Arrangement.spacedBy(8.dp)) {
      @Composable fun Square(i: String, t: String, c: Color = cs.ink, f: () -> Unit) = Column(Modifier.size(56.dp, 54.dp).clip(RoundedCornerShape(16.dp)).background(cs.card).press(f = f), Arrangement.spacedBy(2.dp, Alignment.CenterVertically), Alignment.CenterHorizontally) { Icon(i, 21f, c); T(t, 10f, color = c, lines = 1) }
      Square(if (shelf != null) "bookmark" else "bookmark_add_outlined", if (shelf != null) "已在書架" else "加入書架", if (shelf != null) cs.accent else cs.ink) { if (shelf != null) AppState.remove(listOf(b)) else AppState.add(b.copy(lastReadTime = System.currentTimeMillis())) }
      if (!b.isLocal) {
        Square("download_outlined", if (p != null) "${p.done}/${p.total}" else if (done > 0) "已存 $done" else "下載", if (p != null) cs.accent else cs.ink) { downloadSheet(b, chapters ?: emptyList(), b.durChapterIndex) { scope.launch { recount() } } }
        Square("swap_horiz", "換源") { change() }
      }
      val go = b.durChapterTitle.isNotEmpty()
      Column(Modifier.weight(1f).height(54.dp).alpha(if (total == 0) 0.4f else 1f).clip(RoundedCornerShape(16.dp)).background(cs.heroBg).press(total > 0) { open() }.padding(horizontal = 10.dp), Arrangement.spacedBy(1.dp, Alignment.CenterVertically), Alignment.CenterHorizontally) {
        T((if (go) "繼續" else "開始") + if (b.type == 1) "收聽" else if (b.type == 4) "觀看" else "閱讀", 15f, 700, cs.heroFg)
        if (go) T(b.durChapterTitle, 11f, color = cs.heroFg, lines = 1)
      }
    }
  }
}

// MARK: 下載

fun startDownload(b: Book, c: List<Chapter>, from: Int = 0, count: Int? = null, done: () -> Unit = {}) {
  if (AppState.books.none { it.id == b.id }) AppState.add(b.copy(lastReadTime = System.currentTimeMillis()))
  MainActivity.now?.let(DownloadService::ask)
  Toast.show("開始下載，完成會通知你")
  AppState.scope.launch {
    val r = async(Dispatchers.Default) { Downloader.run(b, AppState.source(b.origin), c, from, count) }
    delay(50)
    if (Downloader.progress.isNotEmpty()) DownloadService.start()
    try { r.await()?.let { DownloadService.done(it.first, it.second) } } catch (e: CancellationException) { throw e } catch (e: Exception) { Log.add("下載失敗：${e.say}") }
    done()
  }
}
fun downloadSheet(b: Book, chapters: List<Chapter>, from: Int, changed: () -> Unit) {
  if (!AppState.reachable(b)) return Toast.show("這本書沒有可用的書源，無法下載")
  if (chapters.isEmpty()) return Toast.show("目錄還沒載入")
  val n = ChapterStore.cached(b).let { have -> chapters.count { it.url.md5 in have } }
  val cur = from.coerceIn(0, chapters.size - 1)
  fun go(f: Int, c: Int?) = Nav.close { startDownload(b, chapters, f, c, changed) }
  Sheet.show {
    Column(Modifier.padding(bottom = 8.dp)) {
      ListRow("離線快取（已快取 $n/${chapters.size} 章）")
      AppState.tick
      if (Downloader.progress[b.id] != null) ListRow("停止下載", icon = "stop_circle_outlined") { Nav.close { Downloader.cancel(b) } } else {
        ListRow("從目前章節往後 50 章", icon = "download_outlined") { go(cur, 50) }
        ListRow("自訂下載章數…", icon = "tune") { Nav.close { custom(chapters.size, cur) { f, c -> startDownload(b, chapters, f, c, changed) } } }
        ListRow("從目前章節到最後", icon = "download_for_offline_outlined") { go(cur, null) }
        ListRow("全部章節", icon = "library_books_outlined") { go(0, null) }
      }
      ListRow("清除本書快取", icon = "delete_sweep_outlined") { Nav.close { AppState.scope.launch { withContext(Dispatchers.IO) { ChapterStore.clear(b) }; Toast.show("已清除《${b.name}》的快取"); changed() } } }
    }
  }
}
@OptIn(ExperimentalLayoutApi::class)
private fun custom(total: Int, cur: Int, f: (Int, Int) -> Unit) {
  var a by mutableStateOf("${cur + 1}")
  var n by mutableStateOf("50")
  fun from() = a.toIntOrNull() ?: 0
  fun count() = n.toIntOrNull() ?: 0
  fun ok() = from() in 1..total && count() > 0
  Dialog.show("自訂下載章數", listOf(Dialog.Action("取消"), Dialog.Action("下載", true, enabled = ::ok) { f(from() - 1, count()) })) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
      Labeled("從第幾章開始（1～$total）", a, number = true) { a = it }
      Labeled("下載幾章", n, number = true) { n = it }
      FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) { for (k in listOf(10, 50, 100, 200)) Chip("$k 章") { n = "$k" }; Chip("到最後") { n = "${maxOf(total - from() + 1, 1)}" } }
      T(if (ok()) "第 ${from()} 章到第 ${minOf(from() + count() - 1, total)} 章" else "請輸入正確的章數", 13f, color = cs.soft)
    }
  }
}

// MARK: 換源

fun changeSource(b: Book, f: (Book) -> Unit) {
  var list by mutableStateOf<List<Pair<Int, Book>>>(emptyList())
  var done by mutableIntStateOf(0)
  val src = AppState.sources.filter { it.enabled && it.searchUrl.isNotEmpty() && it.type == b.type }.sortedBy { SearchHealth.cost(it.url) }
  val aid = if (b.type == 0 || b.type == 2) Aidoku.installed.filter { it.enabled && it.novel == (b.type == 0) } else emptyList()
  val total = src.size + aid.size
  Sheet.show(0.75f) {
    LaunchedEffect(Unit) {
      if (done > 0) return@LaunchedEffect
      val next = java.util.concurrent.atomic.AtomicInteger()
      repeat(8) {
        launch {
          while (true) {
            val i = next.getAndIncrement()
            if (i >= total) break
            val d = AppState.scope.async(Dispatchers.Default) { runCatching { if (i < src.size) WebBook(src[i], ScriptWorker.search[i % ScriptWorker.search.size]).search(b.name.trim()) else Quiet.run { Aidoku.find(aid[i - src.size], b.name.trim()) } }.getOrDefault(emptyList()).map { ChangeSource.score(b, it) to it }.filter { it.first > 0 } }
            val l = withTimeoutOrNull(25_000) { d.await() } ?: emptyList<Pair<Int, Book>>().also { d.cancel() }
            done++
            val have = list.map { it.second.id }.toHashSet()
            if (l.isNotEmpty()) list = (list + l.filter { have.add(it.second.id) }).sortedByDescending { it.first }
          }
        }
      }
    }
    Row(Modifier.padding(20.dp, 0.dp, 20.dp, 8.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) { T("換源", 22f, 800); T("$done/$total", color = cs.soft, modifier = Modifier.weight(1f)); if (done < total) Spinner(18.dp, 2.dp) }
    Line()
    if (list.isEmpty() && done >= total) EmptyHint("swap_horiz", "沒有找到其他來源") else LazyColumn(Modifier.fillMaxSize()) {
      items(list, key = { it.second.id }) { (_, x) ->
        val now = x.origin == b.origin && x.bookUrl == b.bookUrl
        Row(Modifier.fillMaxWidth().press(!now) { Nav.close { f(x) } }.padding(16.dp, 10.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
          BookCover(x, 46.dp, radius = 5.dp, anchor = false)
          Column(Modifier.weight(1f), Arrangement.spacedBy(4.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) { T(x.name, 14f, 600, lines = 1, modifier = Modifier.weight(1f, false)); if (now) Tag("目前", cs.tint) }
            T(x.originName, 13f, 500, cs.accent, lines = 1)
            T(listOf(x.author, if (x.lastChapter.isBlank()) "" else "最新：" + x.lastChapter.trim()).filter { it.isNotBlank() }.joinToString(" · "), 12f, color = cs.soft, lines = 1)
          }
          if (now) Icon("check_circle", 20f, cs.accent)
        }
        Line(74.dp)
      }
    }
  }
}

/** 讀完不在書架上的書，退出時問要不要加入 */
fun askAddToShelf(b: Book) {
  if (b.isLocal || b.origin == WebVideo.ORIGIN || !Prefs.bool("askAddToShelf") || AppState.books.any { it.id == b.id }) return
  var never by mutableStateOf(false)
  fun save() { if (never) Prefs.set("askAddToShelf", false) }
  Dialog.show("加入書架？", listOf(Dialog.Action("不用") { save() }, Dialog.Action("加入書架", true) { save(); AppState.add(b.copy(lastReadTime = System.currentTimeMillis())); Toast.show("已加入書架《${b.name}》") })) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
      T("《${b.name}》還不在書架上。", 14f)
      Row(Modifier.tap { never = !never }, Arrangement.spacedBy(8.dp), Alignment.CenterVertically) { Icon(if (never) "check_box_rounded" else "check_box_outline_blank_rounded", 22f); T("以後不要再問", 14f) }
    }
  }
}
