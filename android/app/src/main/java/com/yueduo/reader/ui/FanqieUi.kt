package com.yueduo.reader.ui

import android.annotation.SuppressLint
import android.app.Activity
import android.content.ContentValues
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Rect
import android.os.Build
import android.provider.MediaStore
import android.webkit.*
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import com.yueduo.reader.AppState
import com.yueduo.reader.browser.DESKTOP
import com.yueduo.reader.browser.Web
import com.yueduo.reader.core.*
import kotlinx.coroutines.*

/** 匯入番茄小說書架：在官網登入 → 列出書 → 到自己的書源找同一本。
 *  資料由網頁自己去拿，App 不讀密碼，也不存 Cookie */
class FanqieModel(ctx: Context) {
  enum class Phase { WEB, LOADING, LIST, RUNNING, DONE }
  sealed interface Status {
    data object Waiting : Status
    data object Finding : Status
    data object Missing : Status
    class Added(val book: Book, val sure: Boolean, val note: String) : Status
  }
  enum class Folder(val label: String) { SAME("照番茄的資料夾"), ONE("都放「番茄小說」"), NONE("不放資料夾") }
  @SuppressLint("SetJavaScriptEnabled")
  // 手機版網頁只會叫人下載 App，沒有登入
  val web: WebView = Web.make(ctx, DESKTOP).apply {
    webViewClient = object : WebViewClient() {
      override fun shouldOverrideUrlLoading(v: WebView, r: WebResourceRequest) = r.url.scheme !in setOf("http", "https", "about", "data", "blob")
      override fun onPageStarted(v: WebView, u: String?, i: android.graphics.Bitmap?) { ready = false }
      override fun onPageFinished(v: WebView, u: String?) { ready = true; if (u != null && Fanqie.LOGIN in u) v.evaluateJavascript(Fanqie.LOGIN_JS, null) }
    }
  }
  private var ready = false
  var phase by mutableStateOf(Phase.WEB)
  var note by mutableStateOf("")
  var books by mutableStateOf<List<FanqieBook>>(emptyList())
  var picked by mutableStateOf<Set<String>>(emptySet())
  var status by mutableStateOf<Map<String, Status>>(emptyMap())
  var use by mutableStateOf<Set<String>>(emptySet())
  var folder by mutableStateOf(Folder.NONE)
  /** 番茄那邊的資料夾，照書架上出現的順序 */
  val groups get() = books.filter { it.onShelf && it.group.isNotEmpty() }.map { it.group }.distinct()
  /** 只要哪幾個資料夾；空的是全部。「」是沒放資料夾的 */
  var chosen by mutableStateOf<Set<String>>(emptySet()); private set
  /** 登入頁的 QR 碼出來了 */
  var qr by mutableStateOf(false)
  /** 登入成功後回過書架頁的那次登入 */
  private var sent = ""
  private var tried = ""
  private var job: Job? = null
  private val added = HashSet<String>()
  private val watch: Job

  init {
    last = this
    // 登入過就直接去書架
    sent = session()
    go(if (sent.isEmpty()) Fanqie.LOGIN else "/bookshelf")
    for (t in 0..2) use = use + sources.filter { it.type == t }.take(4).map { it.url }
    watch = AppState.scope.launch {
      while (true) {
        delay(1200)
        if (phase != Phase.WEB || !ready) continue
        qr = qrData().isNotEmpty()
        val c = session()
        if (c.isEmpty() || c == tried) continue
        // 登入好了，先回書架頁再讀
        if (c != sent) { sent = c; go("/bookshelf"); continue }
        tried = c
        read(true)
      }
    }
  }
  private fun go(path: String) { qr = false; ready = false; web.loadUrl(site + path) }
  /** 只看登入了沒 */
  private fun session() = CookieStore.parse(CookieManager.getInstance().getCookie(site) ?: "")["sessionid"] ?: ""
  private suspend fun qrData() = with(Web) { web.js(Fanqie.QR_JS) } ?: ""
  /** 放大並留白邊，從相簿掃才認得出來 */
  suspend fun qrImage(): Bitmap? {
    val d = qrData().substringAfter(',', "")
    if (d.isEmpty()) return null
    return withContext(Dispatchers.Default) {
      runCatching {
        val b = android.util.Base64.decode(d, 0)
        val i = BitmapFactory.decodeByteArray(b, 0, b.size)!!
        Bitmap.createBitmap(1216, 1216, Bitmap.Config.ARGB_8888).also { o -> Canvas(o).run { drawColor(-1); drawBitmap(i, null, Rect(96, 96, 1120, 1120), Paint().apply { isFilterBitmap = false }) } }
      }.getOrNull()
    }
  }
  suspend fun saveQR(a: Activity) {
    val b = qrImage() ?: return Toast.show("QR 碼還沒出現")
    if (Build.VERSION.SDK_INT < 29 && a.checkSelfPermission(WRITE) != PackageManager.PERMISSION_GRANTED) { a.requestPermissions(arrayOf(WRITE), 8); return Toast.show("允許後再按一次") }
    val ok = withContext(Dispatchers.IO) {
      runCatching {
        val r = a.contentResolver
        val v = ContentValues().apply { put(MediaStore.Images.Media.DISPLAY_NAME, "yueduo-qr-${System.currentTimeMillis()}.png"); put(MediaStore.Images.Media.MIME_TYPE, "image/png") }
        val u = r.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, v)!!
        r.openOutputStream(u)!!.use { b.compress(Bitmap.CompressFormat.PNG, 100, it) }
      }.onFailure { Log.add("存 QR 碼：${it.message}") }.getOrDefault(false)
    }
    Toast.show(if (ok) "已存到相簿，用番茄小說從相簿掃描" else "存不進相簿，請改用截圖")
  }
  /** 換資料夾時重新勾選：只勾選中的資料夾裡、自己書架上還沒有的 */
  fun choose(l: Set<String>) {
    chosen = l
    val shelf = books.filter { it.onShelf }
    picked = picked - shelf.map { it.id }.toSet() + shelf.filter { inside(it) && mine(it) == null }.map { it.id }
  }
  fun inside(b: FanqieBook) = chosen.isEmpty() || b.group in chosen
  /** 離開這頁也會把剩下的配對完 */
  fun close() { watch.cancel(); web.stopLoading(); web.destroy(); if (last === this) last = null }

  private suspend fun call(path: String, body: String? = null): String {
    val h = WebData.host(web.url ?: "")
    val s = WebData.host(site)
    if (h != s && !h.endsWith(".$s")) throw AppError("請先回到番茄小說的網頁")
    val k = "__yd" + System.nanoTime()
    web.evaluateJavascript("(function(){var o={credentials:'same-origin'};if(window.AbortSignal&&AbortSignal.timeout)o.signal=AbortSignal.timeout(25000);" +
      (if (body == null) "" else "o.method='POST';o.headers={'Content-Type':'application/json'};o.body=${Json.literal(body)};") +
      "window.$k='';fetch(${Json.literal(path)},o).then(function(r){return r.text();}).then(function(t){window.$k='1'+t;},function(e){window.$k='0'+e;});})()", null)
    repeat(140) {
      delay(200)
      val r = with(Web) { web.js("window.$k||''") } ?: ""
      if (r.isNotEmpty()) { web.evaluateJavascript("delete window.$k", null); if (r[0] == '0') throw AppError("番茄小說連線失敗：${r.drop(1).take(80)}"); return r.drop(1) }
    }
    throw AppError("番茄小說沒有回應")
  }
  suspend fun read(auto: Boolean = false) {
    if (phase == Phase.LOADING) return
    phase = Phase.LOADING
    note = "讀取書架"
    try {
      val shelf = Fanqie.shelf(call(Fanqie.SHELF))
      // 這兩項拿不到還是可以匯入書
      val progress = try { Fanqie.progress(call(Fanqie.PROGRESS)) } catch (e: CancellationException) { throw e } catch (e: Exception) { Log.add("番茄進度：${e.say}"); emptyMap() }
      val old = ArrayList<Fanqie.Item>()
      var from: Int? = 0
      var pages = 0
      while (from != null && pages++ < 4) {
        note = "讀取閱讀紀錄"
        from = try { Fanqie.history(call(Fanqie.historyPath(from)), from).let { old += it.first; it.second } } catch (e: CancellationException) { throw e } catch (e: Exception) { Log.add("番茄閱讀紀錄：${e.say}"); null }
      }
      val on = shelf.map { it.id }.toSet()
      val asks = Fanqie.ask(shelf + old.filter { it.id !in on }, progress)
      val details = HashMap<String, Map<String, Any?>>()
      var failed: Exception? = null
      asks.forEachIndexed { i, a -> note = "讀取書名與進度 ${i + 1}/${asks.size}"; try { details += Fanqie.details(call(Fanqie.DETAIL, a)) } catch (e: CancellationException) { throw e } catch (e: Exception) { failed = e } }
      if (details.isEmpty()) failed?.let { throw it }
      val l = Fanqie.merge(shelf, old, progress, details)
      if (l.isEmpty()) throw AppError("番茄書架和閱讀紀錄都是空的")
      Log.add("番茄：書架 ${shelf.size}、紀錄 ${old.size}、進度 ${progress.size}、詳情 ${details.size}")
      books = l
      folder = if (groups.isEmpty()) Folder.NONE else Folder.SAME
      choose(emptySet())
      phase = Phase.LIST
    } catch (e: CancellationException) { throw e } catch (e: Exception) { phase = Phase.WEB; if (e is Fanqie.NeedLogin && Fanqie.LOGIN !in (web.url ?: "")) go(Fanqie.LOGIN); if (!(auto && e is Fanqie.NeedLogin)) Toast.show(e.say) }
  }
  fun logout() {
    val m = CookieManager.getInstance()
    val h = WebData.host(site)
    for (k in CookieStore.parse(m.getCookie(site) ?: "").keys) { m.setCookie(site, "$k=; Max-Age=0; path=/"); m.setCookie(site, "$k=; Max-Age=0; path=/; domain=.$h") }
    WebStorage.getInstance().deleteOrigin(site)
    tried = ""
    sent = ""
    books = emptyList()
    picked = emptySet()
    status = emptyMap()
    phase = Phase.WEB
    go(Fanqie.LOGIN)
  }

  // MARK: 配對

  val sources: List<BookSource> get() = Fanqie.order(AppState.sources.filter { it.enabled && it.searchUrl.isNotEmpty() && it.type <= 2 } + Aidoku.installed.filter { it.enabled }.map(Discover::wrap), AppState.books.groupingBy { it.origin }.eachCount())
  /** 已經在自己書架上的那本 */
  fun mine(f: FanqieBook): Book? = f.book.let { q -> AppState.books.firstOrNull { it.id !in added && (if (it.type == 3) 0 else it.type) == q.type && ChangeSource.score(q, it) == 2 } }
  private fun set(id: String, s: Status) { status = status + (id to s) }
  fun start() {
    val l = books.filter { it.id in picked }
    if (l.isEmpty()) return
    if (use.isEmpty()) return Toast.show("先選要用哪些書源")
    phase = Phase.RUNNING
    status = l.associate { it.id to Status.Waiting }
    val src = sources.filter { it.url in use }
    val gate = kotlinx.coroutines.sync.Semaphore(3)
    job = AppState.scope.launch { coroutineScope { for (b in l) { gate.acquire(); launch { try { one(b, src) } finally { gate.release() } } } }; finish() }
  }
  fun stop() { if (phase == Phase.RUNNING) { job?.cancel(); finish() } }
  private fun finish() {
    if (phase != Phase.RUNNING) return
    status = status.filterValues { it != Status.Waiting && it != Status.Finding }
    phase = Phase.DONE
    Toast.show("番茄書架匯入完成")
  }
  private suspend fun one(f: FanqieBook, src: List<BookSource>) {
    set(f.id, Status.Finding)
    val q = f.book
    mine(f)?.let { return update(it, f) }
    var spare: Book? = null
    src.forEachIndexed { i, s ->
      if (s.type != f.type) return@forEachIndexed
      val l = try { Discover.limited(15) { Discover.search(s, q.name, i) } } catch (e: CancellationException) { throw e } catch (_: Exception) { emptyList() }
      // 番茄不一定給作者；有給的話比過作者的優先
      val c = l.firstOrNull { ChangeSource.score(q, it) == 2 } ?: return@forEachIndexed
      if (!f.known) return put(plain(c, f), f, true, if (f.readAt > 0) "番茄沒給進度" else "")
      if (attach(c, f)) return
      spare = spare ?: c
    }
    spare?.let { put(plain(it, f), f, false, "目錄抓不到，進度沒帶過來") } ?: set(f.id, Status.Missing)
  }
  private fun plain(c: Book, f: FanqieBook) = c.copy(lastReadTime = f.readAt, kind = c.kind.ifEmpty { f.kind }, intro = c.intro.ifEmpty { f.intro })
  private suspend fun attach(c: Book, f: FanqieBook): Boolean {
    val (n, toc) = try { Discover.limited(40) { ChangeSource.move(f.book, c, AppState.source(c.origin)) } } catch (e: CancellationException) { throw e } catch (_: Exception) { return false }
    val t = toc.getOrNull(n.durChapterIndex)?.title ?: return false
    put(n.copy(durChapterTitle = t), f, Fanqie.sure(f, t, toc.size), "")
    return true
  }
  private fun put(b: Book, f: FanqieBook, sure: Boolean, note: String) {
    val x = b.copy(group = when (folder) { Folder.SAME -> f.group; Folder.ONE -> "番茄小說"; Folder.NONE -> "" }, wordCount = "")
    AppState.importBook(x, added)
    added += x.id
    set(f.id, Status.Added(x, sure, note))
  }
  /** 已經有這本：番茄讀得比較前面才更新 */
  private suspend fun update(own: Book, f: FanqieBook) {
    val same = Status.Added(own, true, "本來就在書架上")
    if (own.isLocal || !f.known) return set(f.id, same)
    val (n, raw) = try { Discover.limited(40) { BookLoader.update(own, AppState.source(own.origin), ScriptWorker.reader) } } catch (e: CancellationException) { throw e } catch (_: Exception) { return set(f.id, Status.Added(own, false, "目錄抓不到，進度沒更新")) }
    val toc = ChapterPatches.toc(n, raw)
    if (toc.isEmpty()) return set(f.id, Status.Added(own, false, "目錄抓不到，進度沒更新"))
    val at = ChangeSource.match(f.chapterTitle, f.book.durChapterIndex, toc)
    val t = toc[at].title
    if (!Fanqie.sure(f, t, toc.size) || at <= own.durChapterIndex) return set(f.id, same)
    val b = own.copy(durChapterIndex = at, durChapterTitle = t, durChapterPos = 0, totalChapters = toc.size, lastReadTime = maxOf(own.lastReadTime, f.readAt))
    AppState.replace(own, b)
    set(f.id, Status.Added(b, true, "進度已更新"))
  }
  /** 自動找不到的，自己從換源清單挑 */
  fun manual(f: FanqieBook) = changeSource(f.book) { c ->
    set(f.id, Status.Finding)
    AppState.scope.launch { if (!f.known || !attach(c, f)) put(plain(c, f), f, !f.known, if (f.known) "目錄抓不到，進度沒帶過來" else "") }
  }

  companion object {
    /** 測試時換成假網站 */
    var site = Fanqie.SITE
    var last: FanqieModel? = null
    private const val WRITE = android.Manifest.permission.WRITE_EXTERNAL_STORAGE
  }
}

@Composable
fun FanqieView() {
  val ctx = LocalContext.current
  val m = remember { FanqieModel(ctx) }
  val scope = rememberCoroutineScope()
  val view = LocalView.current
  DisposableEffect(Unit) { onDispose { m.close() } }
  DisposableEffect(m.phase) { view.keepScreenOn = m.phase == FanqieModel.Phase.RUNNING; onDispose { view.keepScreenOn = false } }
  val p = m.phase
  LaunchedEffect(p) { if (p == FanqieModel.Phase.LIST && m.groups.isNotEmpty()) fanqieFolders(m) }
  Page("匯入番茄書架", actions = {
    if (p == FanqieModel.Phase.WEB) { YDButton("讀取書架", height = 38) { scope.launch { m.read() } }; Spacer(Modifier.width(6.dp)) }
    if (p == FanqieModel.Phase.LIST || p == FanqieModel.Phase.DONE) YDButton("登出番茄", ButtonKind.TEXT, height = 38) { m.logout() }
  }) {
    Box(Modifier.fillMaxSize()) {
      Column(Modifier.fillMaxSize().navigationBarsPadding().imePadding().alpha(if (p == FanqieModel.Phase.WEB) 1f else 0f)) {
        Row(Modifier.padding(20.dp, 8.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
          T("用番茄小說掃描登入，之後會自動讀取。登入資訊只留在這個網頁裡。", 12.5f, color = cs.soft, modifier = Modifier.weight(1f))
          if (m.qr) YDButton("存 QR 碼", ButtonKind.NEUTRAL, height = 36) { (ctx as? Activity)?.let { a -> scope.launch { m.saveQR(a) } } }
        }
        AndroidView({ m.web }, Modifier.fillMaxSize())
      }
      if (p == FanqieModel.Phase.LOADING) Column(Modifier.fillMaxSize().background(cs.bg).block(), Arrangement.spacedBy(14.dp, Alignment.CenterVertically), Alignment.CenterHorizontally) { Spinner(); T(m.note, 14f, color = cs.soft) }
      else if (p != FanqieModel.Phase.WEB) FanqieList(m)
    }
  }
}
@Composable
private fun FanqieList(m: FanqieModel) {
  AppState.tick
  var history by remember { mutableStateOf(false) }
  val picking = m.phase == FanqieModel.Phase.LIST
  val l = if (!picking) m.books.filter { it.id in m.status } else m.books.filter { it.onShelf != history && (history || m.inside(it)) }
  Column(Modifier.fillMaxSize().background(cs.bg).block()) {
    if (picking) Column(Modifier.padding(20.dp, 8.dp, 12.dp, 10.dp), Arrangement.spacedBy(10.dp)) {
      Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
        Chip("書架 ${m.books.count { it.onShelf }}", !history) { history = false }
        Chip("只看過 ${m.books.count { !it.onShelf }}", history) { history = true }
        Spacer(Modifier.weight(1f))
        val ids = l.map { it.id }.toSet()
        val all = ids.isNotEmpty() && m.picked.containsAll(ids)
        YDButton(if (all) "取消全選" else "全選", ButtonKind.TEXT, height = 34) { m.picked = if (all) m.picked - ids else m.picked + ids }
      }
      Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        if (!history && m.groups.isNotEmpty()) YDButton(if (m.chosen.isEmpty()) "全部資料夾" else if (m.chosen.size == 1) m.chosen.first().ifEmpty { "未分類" } else "${m.chosen.size} 個資料夾", ButtonKind.NEUTRAL, icon = "checklist", height = 36) { fanqieFolders(m) }
        YDButton("${m.use.size} 個書源", ButtonKind.NEUTRAL, icon = "source_outlined", height = 36) { fanqieSources(m) }
        YDButton(m.folder.label, ButtonKind.NEUTRAL, icon = "folder_outlined", height = 36) { val f = FanqieModel.Folder.entries.filter { it != FanqieModel.Folder.SAME || m.groups.isNotEmpty() }; Sheet.pick(f.map { null to it.label }, f.indexOf(m.folder)) { m.folder = f[it] } }
      }
    } else {
      val bad = l.count { m.status[it.id] == FanqieModel.Status.Missing }
      val done = bad + l.count { m.status[it.id] is FanqieModel.Status.Added }
      Column(Modifier.padding(20.dp, 8.dp, 20.dp, 12.dp), Arrangement.spacedBy(8.dp)) { T(if (m.phase == FanqieModel.Phase.RUNNING) "配對中 $done/${l.size}" else "匯入 ${done - bad} 本" + if (bad > 0) "，找不到 $bad 本" else "", 15f, 700); ThinProgress(done.toDouble() / maxOf(l.size, 1)) }
    }
    Line()
    LazyColumn(Modifier.weight(1f).fillMaxWidth(), contentPadding = PaddingValues(bottom = 20.dp)) { items(l, { it.id }) { b -> FanqieRow(m, b, picking); Line(74.dp) } }
    if (m.phase != FanqieModel.Phase.DONE) Box(Modifier.navigationBarsPadding().padding(20.dp, 10.dp)) {
      if (picking) YDButton("匯入 ${m.picked.size} 本", modifier = Modifier.fillMaxWidth(), enabled = m.picked.isNotEmpty()) { m.start() } else YDButton("停止", ButtonKind.OUTLINE, Modifier.fillMaxWidth()) { m.stop() }
    }
  }
}
@Composable
private fun FanqieRow(m: FanqieModel, b: FanqieBook, picking: Boolean) {
  val s = m.status[b.id]
  val a = s as? FanqieModel.Status.Added
  val on = b.id in m.picked
  Row(Modifier.fillMaxWidth().press { if (picking) m.picked = if (on) m.picked - b.id else m.picked + b.id else if (a != null) Nav.push { DetailView(a.book) } else if (s == FanqieModel.Status.Missing) m.manual(b) }.padding(20.dp, 9.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
    BookCover(b.book.copy(origin = "fanqie", bookUrl = b.id, coverUrl = b.cover), 42.dp, radius = 4.dp, anchor = false)
    Column(Modifier.weight(1f), Arrangement.spacedBy(3.dp)) {
      T(b.name, 15f, 600, lines = 1)
      val t = if (picking) { if (b.known) b.chapterTitle.ifEmpty { "第 ${b.chapter} 章" } + (if (b.total > 0 && b.chapter > 0) " · ${b.chapter}/${b.total}" else "") else if (b.readAt > 0) "番茄沒給進度" else "還沒開始讀" } else when (s) {
        is FanqieModel.Status.Added -> listOf(s.book.originName, s.note.ifEmpty { s.book.durChapterTitle.let { if (s.sure || it.isEmpty()) it else "進度請確認：$it" } }).filter { it.isNotEmpty() }.joinToString(" · ")
        FanqieModel.Status.Missing -> "選的書源裡沒有這本"
        FanqieModel.Status.Finding -> "尋找中"
        else -> "等待中"
      }
      T(t, 12f, color = if (a != null && !a.sure || s == FanqieModel.Status.Missing) cs.accent else cs.soft, lines = 1)
    }
    if (picking) { if (m.mine(b) != null) Tag("已在書架"); Icon(if (on) "check_circle" else "radio_button_unchecked", 22f, if (on) cs.accent else cs.soft) }
    else when (s) { FanqieModel.Status.Finding -> Spinner(18.dp, 2.dp); FanqieModel.Status.Missing -> T("手動找", 13f, 700, cs.accent); is FanqieModel.Status.Added -> Icon("chevron_right", 20f, cs.soft); else -> {} }
  }
}
/** 選番茄的哪幾個資料夾要匯入 */
private fun fanqieFolders(m: FanqieModel) = Sheet.show(0.7f) {
  val shelf = m.books.filter { it.onShelf }
  val rest = shelf.count { it.group.isEmpty() }
  fun flip(g: String) = m.choose(if (g in m.chosen) m.chosen - g else m.chosen + g)
  T("要匯入哪些資料夾", 18f, 800, modifier = Modifier.padding(20.dp, 0.dp, 20.dp, 10.dp))
  Line()
  LazyColumn(Modifier.weight(1f).fillMaxWidth()) {
    item { FolderRow("全部", shelf.size, m.chosen.isEmpty()) { m.choose(emptySet()) } }
    items(m.groups) { g -> FolderRow(g, shelf.count { it.group == g }, g in m.chosen) { flip(g) } }
    if (rest > 0) item { FolderRow("未分類", rest, "" in m.chosen) { flip("") } }
  }
  Box(Modifier.padding(20.dp, 10.dp)) { YDButton("選好了", modifier = Modifier.fillMaxWidth()) { Nav.close() } }
}
@Composable
private fun FolderRow(t: String, n: Int, on: Boolean, f: () -> Unit) = ListRow(t, icon = if (on) "check_box_rounded" else "check_box_outline_blank_rounded", iconColor = if (on) cs.accent else null, trailing = { T("$n", 13f, color = cs.soft) }, tap = f)
/** 選要拿哪些書源來配對，由上往下找 */
private fun fanqieSources(m: FanqieModel) = Sheet.show(0.7f) {
  Column(Modifier.padding(20.dp, 0.dp, 20.dp, 10.dp), Arrangement.spacedBy(4.dp)) { T("配對書源", 18f, 800); T("由上往下找，找到就停。選越多越慢。", 12.5f, color = cs.soft) }
  Line()
  val l = remember { m.sources }
  LazyColumn(Modifier.fillMaxSize()) { items(l, { it.url }) { s -> val on = s.url in m.use; ListRow(s.name, BookKind.names[s.type], if (on) "check_box_rounded" else "check_box_outline_blank_rounded", if (on) cs.accent else null) { m.use = if (on) m.use - s.url else m.use + s.url } } }
}
