package com.yueduo.reader

import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.yueduo.reader.core.*
import com.yueduo.reader.browser.Web
import com.yueduo.reader.browser.WebRequest
import com.yueduo.reader.browser.askCaptcha
import com.yueduo.reader.ui.Files
import com.yueduo.reader.ui.Nav
import com.yueduo.reader.ui.SearchView
import com.yueduo.reader.ui.importPreview
import com.yueduo.reader.ui.refreshExplore
import com.yueduo.reader.ui.Toast
import com.yueduo.reader.ui.CustomFont
import com.yueduo.reader.ui.CustomFonts
import com.yueduo.reader.ui.Dialog
import kotlinx.coroutines.*
import java.io.File

/** 書架與畫面共用的狀態；只在主執行緒改 */
object AppState {
  val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
  var books by mutableStateOf<List<Book>>(emptyList())
    private set
  var tab by mutableIntStateOf(0)
  /** 設定、書籤有變動就加一；讀過它的畫面會重畫 */
  var tick by mutableIntStateOf(0)
    private set
  var importing by mutableStateOf(false)
    private set
  var sources by mutableStateOf<List<BookSource>>(emptyList())
    private set
  /** 檢查更新後多了幾章 */
  var newChapters by mutableStateOf<Map<String, Int>>(emptyMap())
    private set
  var checking by mutableStateOf(false)
    private set
  /** 書源多的時候要讀一下，在背景讀；用到書源之前先等它 */
  val ready = CompletableDeferred<Unit>()
  private val file = JsonFile("books.json")
  private val sourceFile = JsonFile("sources.json")
  private val main = Handler(Looper.getMainLooper())
  /** 閱讀頁等不是用 Compose 畫的，另外通知 */
  val listeners = LinkedHashSet<() -> Unit>()
  private var poked = false

  fun load() {
    books = file.load().asList().map { Book.of(it.asMap()) }
    keepFolders()
    Bookmarks.load()
    ReadingStats.load()
    ReadingStats.onChange = ::poke
    Prefs.onChange = ::poke
    WebData.onChange = ::poke
    Aidoku.onChange = ::poke
    Bookmarks.onChange = ::poke
    Downloader.onChange = { poke(); main.post(DownloadService::update) }
    scope.launch {
      sources = withContext(Dispatchers.IO) { sourceFile.load().asList().map { BookSource(it.asMap()) } }
      ready.complete(Unit)
    }
    hosts()
  }
  /** 書源腳本要用到畫面的地方 */
  private fun hosts() {
    fun ui(f: () -> Unit) { main.post(f) }
    Host.toast = { ui { Toast.show(it) } }
    Host.openBrowser = { u, t, h -> ui { Web.open(WebRequest(u, t, h)) } }
    Host.browserAwait = { u, t, h -> Web.await(u, t, h) }
    Host.verificationCode = ::askCaptcha
    Host.webView = Web::hidden
    Host.refreshExplore = { ui(::refreshExplore) }
    Host.searchBook = { k -> ui { Nav.push { SearchView(k) } } }
    Host.inShelf = { u -> books.any { it.bookUrl == u } }
    Host.solveChallenge = Web::challenge
    Host.online = { val m = App.me.getSystemService(android.net.ConnectivityManager::class.java); m.getNetworkCapabilities(m.activeNetwork)?.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_INTERNET) == true }
    Host.pageWants = com.yueduo.reader.browser.PageFetch::wants
    Host.pageFetch = com.yueduo.reader.browser.PageFetch::data
    MangaTrans.png = com.yueduo.reader.manga.MangaTr::png
    if (android.os.Build.VERSION.SDK_INT >= 29) {
      val t by lazy { android.icu.text.Transliterator.getInstance("Han-Latin; Latin-ASCII; Lower") }
      Host.pinyin = { s -> synchronized(this) { t.transliterate(s) } }
    }
  }
  private fun poke() {
    if (Looper.myLooper() != Looper.getMainLooper()) { main.post(::poke); return }
    tick++
    if (poked) return
    poked = true
    main.post { poked = false; listeners.toList().forEach { it() } }
  }

  // MARK: 書架

  /** 資料變了，畫面要重讀 */
  fun changed() { poke(); AutoBackup.changed() }
  private fun change(l: List<Book>) { AutoBackup.changed(); books = l; file.save { books.map { it.json() } } }
  fun add(b: Book) = change(listOf(stamped(b)) + books.filter { it.id != b.id })
  private fun stamped(b: Book) = if (b.addTime > 0) b else b.copy(addTime = books.firstOrNull { it.id == b.id }?.addTime ?: System.currentTimeMillis())
  /** 換源：放回原本的位置 */
  fun replace(old: Book, n: Book) = change(books.filter { it.id != n.id || it.id == old.id }.map { if (it.id == old.id) n.copy(addTime = it.addTime, updateTime = it.updateTime) else it })
  /** 重新抓到詳情；進度與資料夾用書架上那份 */
  fun updated(old: Book, n: Book) { if (books.any { it.id == old.id }) change(books.map { if (it.id == old.id) n.copy(durChapterIndex = it.durChapterIndex, durChapterTitle = it.durChapterTitle, durChapterPos = it.durChapterPos, lastReadTime = it.lastReadTime, group = it.group, addTime = it.addTime, updateTime = it.updateTime) else it }) }
  /** 使用者編輯過的書籍資訊 */
  fun edited(n: Book) { if (books.any { it.id == n.id }) change(books.map { if (it.id == n.id) n.copy(durChapterIndex = it.durChapterIndex, durChapterTitle = it.durChapterTitle, durChapterPos = it.durChapterPos, lastReadTime = it.lastReadTime, addTime = it.addTime, updateTime = it.updateTime) else it }) }
  /** 新增或更新一個書源；[old] 是原本的網址 */
  fun saveSource(s: BookSource, old: String?) {
    val l = sources.filter { it.url != s.url || it.url == (old ?: s.url) }
    val k = old ?: s.url
    put(if (l.any { it.url == k }) l.map { if (it.url == k) s else it } else listOf(s) + l)
  }
  fun updateType(b: Book) { if (books.any { it.id == b.id && it.type != b.type }) change(books.map { if (it.id == b.id) it.copy(type = b.type) else it }) }
  fun clearCache(l: List<Book>) = scope.launch { withContext(Dispatchers.IO) { l.forEach { ChapterStore.clear(it) } }; Toast.show("已清除 ${l.size} 本書的離線快取") }

  fun checkUpdates() {
    if (checking) return
    checking = true
    scope.launch {
      ready.await()
      val list = books.filter { !it.isLocal && reachable(it) && !(it.origin == WebReader.ORIGIN && it.tocUrl.isEmpty()) }.map { it to source(it.origin) }
      val next = java.util.concurrent.atomic.AtomicInteger()
      var more = 0
      var bad = 0
      coroutineScope {
        repeat(4) { k ->
          launch {
            while (true) {
              val (b, s) = list.getOrNull(next.getAndIncrement()) ?: break
              val r = try { withContext(Dispatchers.Default + Quiet.on) { BookLoader.update(b, s, ScriptWorker.search[k]).also { (i, c) -> if (c.isNotEmpty()) ChapterStore.saveToc(i, c) } } } catch (e: CancellationException) { throw e } catch (e: Exception) { Log.add("《${b.name}》檢查更新失敗：${e.say}"); null }
              if (r == null || r.second.isEmpty()) { bad++; continue }
              val (i, c) = r
              val o = books.firstOrNull { it.id == b.id } ?: continue
              val n = if (o.totalChapters > 0) c.size - o.totalChapters else 0
              if (n > 0) { more++; newChapters = newChapters + (o.id to (newChapters[o.id] ?: 0) + n) }
              change(books.map { if (it.id == o.id) it.copy(totalChapters = c.size, lastChapter = c.last().title, tocUrl = if (i.id == it.id) i.tocUrl else it.tocUrl, updateTime = if (n > 0) System.currentTimeMillis() else it.updateTime) else it })
            }
          }
        }
      }
      checking = false
      if (list.isEmpty()) Toast.show("書架上沒有網路書") else Toast.show((if (more == 0) "沒有新章節" else "$more 本有更新") + if (bad > 0) "，$bad 本檢查失敗" else "")
    }
  }

  // MARK: 書源

  fun source(url: String) = sources.firstOrNull { it.url == url }
  /** 有辦法連網更新、下載的書 */
  fun reachable(b: Book) = source(b.origin) != null || Aidoku.source(b.origin) != null || b.origin == WebReader.ORIGIN
  val groups get() = sources.flatMap { it.groups }.distinct().sorted()
  /** 綜合發現：一般書源加上 Aidoku */
  val discoverSources get() = exploreSources + Aidoku.installed.filter { it.enabled }.map(Discover::wrap)
  val exploreSources get() = sources.filter { it.enabled && it.enabledExplore && it.exploreUrl.isNotBlank() }
  private fun put(l: List<BookSource>) { AutoBackup.changed(); sources = l; sourceFile.save { l.map { it.raw } } }
  fun editSources(u: Set<String>, f: (BookSource) -> BookSource) = put(sources.map { if (it.url in u) f(it) else it })
  fun deleteSources(u: Set<String>) = put(sources.filter { it.url !in u })
  fun pickSources() = Files.pick(listOf("*/*"), true) { l -> scope.launch { importFiles(l) } }
  private suspend fun importFiles(l: List<Uri>) {
    // Aidoku 書源檔是壓縮檔，其他的是 JSON
    val rest = l.filter { u ->
      val d = withContext(Dispatchers.IO) { runCatching { App.me.contentResolver.openInputStream(u)!!.use { it.readBytes() } }.getOrNull() }
      if (d == null || d.size < 4 || d[0].toInt() != 0x50 || d[1].toInt() != 0x4B) true else { installAix(d, nameOf(u)); false }
    }
    if (rest.isNotEmpty()) importJson(rest)
  }
  private suspend fun installAix(d: ByteArray, name: String) {
    if (!name.lowercase().endsWith(".aix") && !name.lowercase().endsWith(".zip")) return Toast.show("認不出這個檔案：$name")
    try { Toast.show("已安裝「${withContext(Dispatchers.IO) { Aidoku.install(d) }.name}」") } catch (e: Exception) { Toast.show(e.say) }
  }
  private suspend fun importJson(l: List<Uri>) {
    val all = withContext(Dispatchers.IO) { l.flatMap { u -> runCatching { BookSource.parse(clean(App.me.contentResolver.openInputStream(u)!!.use { it.readBytes() })) }.getOrElse { Log.add("讀不了書源檔：${it.say}"); emptyList() } } }
    if (l.isNotEmpty()) offer(all)
  }
  private fun clean(d: ByteArray) = Charsets2.decode(d).trim('\uFEFF', ' ', '\n')
  /** 貼上的文字：書源 JSON、網址或 legado:// 連結 */
  suspend fun importText(t: String) {
    val s = t.trim()
    Uri.parse(s).let { if (DeepLink.handles(it)) return DeepLink.open(it) }
    try {
      val text = if (!s.startsWith("http")) s else {
        Toast.show("下載中…")
        val r = Http.data(UrlText.full(s), headers = mapOf("User-Agent" to Http.userAgent), seconds = 60)
        if (r.code >= 400) throw AppError("HTTP ${r.code}")
        if (r.body.size > 3 && r.body[0].toInt() == 0x50 && r.body[1].toInt() == 0x4B) return installAix(r.body, s.substringBefore('?').substringAfterLast('/'))
        if (Aidoku.parseRepo(r.body, s) != null) { if (s !in Aidoku.repos) Aidoku.repos = Aidoku.repos + s; return Toast.show("已加入 Aidoku 清單") }
        clean(r.body)
      }
      offer(withContext(Dispatchers.Default) { BookSource.parse(text) })
    } catch (e: CancellationException) { throw e } catch (e: Exception) { Toast.show("匯入失敗：${e.say}") }
  }
  private suspend fun offer(l: List<BookSource>) {
    if (l.isEmpty()) return Toast.show("沒有找到書源（需要 Legado 書源 JSON）")
    ready.await()
    // 一個檔裡同一個書源出現兩次時用後面的
    val fresh = LinkedHashMap<String, BookSource>().apply { l.forEach { put(it.url, it) } }
    importPreview(fresh.values.toList()) {
      put(sources.map { fresh.remove(it.url) ?: it } + fresh.values)
      Toast.show("已匯入 ${l.size} 個書源")
    }
  }
  fun remove(l: List<Book>) {
    val ids = l.map { it.id }.toSet()
    change(books.filter { it.id !in ids })
    newChapters = newChapters - ids
    scope.launch(Dispatchers.IO) { l.forEach { ChapterStore.remove(it) } }
  }
  /** 記錄閱讀進度，並移到書架最前面（在背景播的不搶位置） */
  fun saveProgress(b: Book, front: Boolean = true) {
    val o = books.firstOrNull { it.id == b.id } ?: return
    newChapters = newChapters - b.id
    push(b)
    val n = o.copy(durChapterIndex = b.durChapterIndex, durChapterTitle = b.durChapterTitle, durChapterPos = b.durChapterPos, lastReadTime = b.lastReadTime, totalChapters = b.totalChapters, lastChapter = b.lastChapter)
    change(if (front) listOf(n) + books.filter { it.id != n.id } else books.map { if (it.id == n.id) n else it })
  }
  /** 匯入的書照閱讀時間插進書架；[among] 是同一批匯入的 */
  fun importBook(b: Book, among: Set<String>) { if (books.none { it.id == b.id }) change(books.toMutableList().also { l -> l.add(l.indexOfFirst { it.id !in among || it.lastReadTime < b.lastReadTime }.let { if (it < 0) l.size else it }, stamped(b)) }) }
  val folders: List<String> get() = ShelfOrder.folders(books, Prefs.strings("shelfFolders"))
  fun move(ids: Set<String>, to: String) { change(books.map { if (it.id in ids) it.copy(group = to) else it }); keepFolders() }
  fun renameFolder(f: String, to: String) {
    val l = folders
    if (to.isNotEmpty() && to !in l) Prefs.set("shelfFolders", l.map { if (it == f) to else it })
    move(books.filter { it.group == f }.map { it.id }.toSet(), to)
  }
  fun placeFolder(f: String, at: String) = Prefs.set("shelfFolders", ShelfOrder.place(folders, f, at))
  /** 記下現在的順序，之後看哪本書都不會讓資料夾換位置 */
  private fun keepFolders() { val l = folders; if (l != Prefs.strings("shelfFolders")) Prefs.set("shelfFolders", l) }
  fun toTop(l: List<Book>) { val s = l.map { it.id }.toSet(); change(books.filter { it.id in s } + books.filter { it.id !in s }) }

  // MARK: 匯入

  fun bytes(u: Uri): ByteArray = (App.me.contentResolver.openInputStream(u) ?: throw AppError("打不開檔案")).use { it.readBytes() }
  fun nameOf(u: Uri): String = runCatching {
    App.me.contentResolver.query(u, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { if (it.moveToFirst()) it.getString(0) else null }
  }.getOrNull() ?: u.lastPathSegment?.substringAfterLast('/') ?: "檔案"
  fun copy(u: Uri, to: File) { (App.me.contentResolver.openInputStream(u) ?: throw AppError("打不開檔案")).use { i -> to.outputStream().use { i.copyTo(it) } } }

  /** 從檔案管理「用閱多開啟」 */
  fun open(u: Uri) { scope.launch { if (withContext(Dispatchers.IO) { nameOf(u) }.lowercase().let { it.endsWith(".json") || it.endsWith(".aix") }) importFiles(listOf(u)) else importBooks(listOf(u)) } }
  fun pickBooks() = Files.pick(listOf("*/*"), true) { importBooks(it) }
  fun importBooks(l: List<Uri>) {
    if (l.isEmpty() || importing) return
    scope.launch {
      importing = true
      val ok = mutableListOf<String>()
      val bad = mutableListOf<String>()
      for (u in l) {
        val n = withContext(Dispatchers.IO) { nameOf(u) }
        try {
          val t0 = System.nanoTime()
          val b = withContext(Dispatchers.IO) {
            val type = App.me.contentResolver.getType(u) ?: ""
            val name = if (LocalBook.extensions.any { n.lowercase().endsWith(".$it") }) n else if ("epub" in type) "$n.epub" else if (type == "application/pdf") "$n.pdf" else if ("mobipocket" in type) "$n.mobi" else if (type == "text/plain") "$n.txt" else throw AppError("只支援 TXT、EPUB、PDF、MOBI、AZW3、UMD")
            val f = File(App.me.cacheDir, "import-${System.nanoTime()}")
            try { copy(u, f); LocalBook.import(f, name) } finally { f.delete() }
          }
          Perf.since("匯入本機書", t0)
          accept(b)
          ok += "${b.name}（${b.totalChapters} 章）"
        } catch (e: CancellationException) { throw e } catch (e: Throwable) {
          Log.add("匯入失敗 $n：${e.say}")
          bad += "$n：${e.say}"
        }
      }
      importing = false
      Toast.show(listOf(if (ok.isEmpty()) "" else "已匯入 " + ok.joinToString("、"), if (bad.isEmpty()) "" else "失敗 " + bad.joinToString("、")).filter { it.isNotEmpty() }.joinToString("\n"))
    }
  }
  /** 瀏覽器下載的書 */
  suspend fun importFile(f: File, name: String) { val b = withContext(Dispatchers.IO) { LocalBook.import(f, name) }; accept(b); Toast.show("已匯入 ${b.name}（${b.totalChapters} 章）") }

  // MARK: 備份

  suspend fun snapshot(): Backup.Content { ready.await(); val s = sources; val b = books; val st = ReadingStats.json(); return withContext(Dispatchers.IO) { Backup.content(s, b, st) } }
  /** 完整備份寫成暫存檔，依設定帶上匯入的檔案 */
  suspend fun backupFile(tell: (Double) -> Unit = {}): File {
    val c = snapshot()
    val b = books
    val f = File(App.me.cacheDir, "backup.zip")
    withContext(Dispatchers.IO) { Backup.write(c, if (Prefs.bool("backupFiles")) UserFiles.imported(b) else emptyList(), f, tell) }
    return f
  }
  /** 先放回使用者檔案，再套用資料，與目前的合併 */
  suspend fun restore(f: File, tell: (Double) -> Unit = {}): String {
    ready.await()
    val (c, files, n) = withContext(Dispatchers.IO) { val c = Backup.read(f); val k = if (Backup.isZip(f)) UserFiles.install(f, tell) else 0; Triple(c, k, Backup.apply(c)) }
    Backup.applyMarks(c)
    withContext(Dispatchers.IO) { CustomFonts.loadAll() }
    put(Backup.mergeSources(sources, c.sources))
    change(Backup.mergeBooks(books, c.books))
    keepFolders()
    val gone = withContext(Dispatchers.IO) { c.books.count(ChapterStore::missing) }
    poke()
    return "已還原 ${c.sources.size} 個書源、${c.books.size} 本書" + (if (n > 0) "、$n 個 Aidoku 書源" else "") + (if (files > 0) "、$files 個檔案" else "") + if (gone > 0) "\n其中 $gone 本是本機書，要重新匯入檔案" else ""
  }

  // MARK: 進度同步

  private var sync: Job? = null
  /** 停下來幾秒才上傳，不會每翻一頁都傳 */
  private fun push(b: Book) {
    if (!Prefs.bool("syncProgress") || Prefs.bool("incognito")) return
    val d = WebDav.saved ?: return
    sync?.cancel()
    sync = scope.launch { delay(4000); withContext(NonCancellable + Dispatchers.IO) { runCatching { d.push(b) }.onFailure { Log.add("同步進度失敗：${it.say}") } } }
  }
  /** 其他裝置讀得比較後面就回傳新的位置 */
  suspend fun pull(b: Book): Book? {
    if (!Prefs.bool("syncProgress") || books.none { it.id == b.id }) return null
    val d = WebDav.saved ?: return null
    return try { withTimeoutOrNull(8000) { d.pull(b) }?.takeIf { it.durChapterIndex != b.durChapterIndex || it.durChapterPos != b.durChapterPos } } catch (e: CancellationException) { throw e } catch (_: Exception) { null }
  }

  /** 同一本書重新匯入時保留進度 */
  fun accept(b: Book) {
    val o = books.firstOrNull { it.bookUrl == b.bookUrl }
    ChapterStore.drop(b)
    add((if (o == null) b else b.copy(durChapterIndex = minOf(o.durChapterIndex, maxOf(b.totalChapters - 1, 0)), durChapterTitle = o.durChapterTitle, durChapterPos = o.durChapterPos, group = o.group, addTime = o.addTime)).copy(lastReadTime = System.currentTimeMillis()))
  }

  fun pickFont(key: String) = Files.pick(listOf("font/ttf", "font/otf", "font/collection", "application/x-font-ttf", "application/x-font-otf", "application/vnd.ms-opentype", "application/octet-stream")) { l ->
    val u = l.firstOrNull() ?: return@pick
    scope.launch {
      try {
        val f = withContext(Dispatchers.IO) { CustomFonts.add(nameOf(u)) { copy(u, it) } }
        Prefs.set(key, f.family)
        Toast.show("已匯入字體「${f.name}」")
      } catch (e: Exception) { Toast.show("匯入失敗：${e.say}") }
    }
  }
  fun useFont(f: CustomFont, key: String) {
    if (CustomFonts.has(f.family)) Prefs.set(key, f.family) else Dialog.confirm("要重新匯入「${f.name}」", "這支手機上沒有字體檔。", "選擇檔案") { CustomFonts.remove(f); pickFont(key) }
  }
}
