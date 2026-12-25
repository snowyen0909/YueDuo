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
    Bookmarks.load()
    ReadingStats.load()
    Prefs.onChange = ::poke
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

  private fun change(l: List<Book>) { books = l; file.save { books.map { it.json() } } }
  fun add(b: Book) = change(listOf(b) + books.filter { it.id != b.id })
  /** 換源：放回原本的位置 */
  fun replace(old: Book, n: Book) = change(books.filter { it.id != n.id || it.id == old.id }.map { if (it.id == old.id) n else it })
  /** 重新抓到詳情；進度與資料夾用書架上那份 */
  fun updated(old: Book, n: Book) { if (books.any { it.id == old.id }) change(books.map { if (it.id == old.id) n.copy(durChapterIndex = it.durChapterIndex, durChapterTitle = it.durChapterTitle, durChapterPos = it.durChapterPos, lastReadTime = it.lastReadTime, group = it.group) else it }) }
  fun updateType(b: Book) { if (books.any { it.id == b.id && it.type != b.type }) change(books.map { if (it.id == b.id) it.copy(type = b.type) else it }) }
  fun clearCache(l: List<Book>) = scope.launch { withContext(Dispatchers.IO) { l.forEach { ChapterStore.clear(it) } }; Toast.show("已清除 ${l.size} 本書的離線快取") }

  fun checkUpdates() {
    if (checking) return
    checking = true
    scope.launch {
      ready.await()
      val list = books.filter { !it.isLocal }.mapNotNull { b -> source(b.origin)?.let { b to it } }
      val next = java.util.concurrent.atomic.AtomicInteger()
      var more = 0
      var bad = 0
      coroutineScope {
        repeat(4) { k ->
          launch {
            while (true) {
              val (b, s) = list.getOrNull(next.getAndIncrement()) ?: break
              val r = try { withContext(Dispatchers.Default) { BookLoader.update(b, s, ScriptWorker.search[k]).also { (i, c) -> if (c.isNotEmpty()) ChapterStore.saveToc(i, c) } } } catch (e: CancellationException) { throw e } catch (e: Exception) { Log.add("《${b.name}》檢查更新失敗：${e.say}"); null }
              if (r == null || r.second.isEmpty()) { bad++; continue }
              val (i, c) = r
              val o = books.firstOrNull { it.id == b.id } ?: continue
              val n = if (o.totalChapters > 0) c.size - o.totalChapters else 0
              if (n > 0) { more++; newChapters = newChapters + (o.id to (newChapters[o.id] ?: 0) + n) }
              change(books.map { if (it.id == o.id) it.copy(totalChapters = c.size, lastChapter = c.last().title, tocUrl = if (i.id == it.id) i.tocUrl else it.tocUrl) else it })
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
  val groups get() = sources.flatMap { it.groups }.distinct().sorted()
  val exploreSources get() = sources.filter { it.enabled && it.enabledExplore && it.exploreUrl.isNotBlank() }
  private fun put(l: List<BookSource>) { sources = l; sourceFile.save { l.map { it.raw } } }
  fun editSources(u: Set<String>, f: (BookSource) -> BookSource) = put(sources.map { if (it.url in u) f(it) else it })
  fun deleteSources(u: Set<String>) = put(sources.filter { it.url !in u })
  fun pickSources() = Files.pick(listOf("*/*"), true) { l -> scope.launch { importFiles(l) } }
  private suspend fun importFiles(l: List<Uri>) {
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
  /** 記錄閱讀進度，並移到書架最前面 */
  fun saveProgress(b: Book) {
    val o = books.firstOrNull { it.id == b.id } ?: return
    newChapters = newChapters - b.id
    add(o.copy(durChapterIndex = b.durChapterIndex, durChapterTitle = b.durChapterTitle, durChapterPos = b.durChapterPos, lastReadTime = b.lastReadTime, totalChapters = b.totalChapters, lastChapter = b.lastChapter))
  }
  /** 依書架順序 */
  val folders: List<String> get() = books.map { it.group }.filter { it.isNotEmpty() }.distinct()
  fun move(ids: Set<String>, to: String) = change(books.map { if (it.id in ids) it.copy(group = to) else it })
  fun renameFolder(f: String, to: String) = move(books.filter { it.group == f }.map { it.id }.toSet(), to)
  fun toTop(l: List<Book>) { val s = l.map { it.id }.toSet(); change(books.filter { it.id in s } + books.filter { it.id !in s }) }

  // MARK: 匯入

  private fun nameOf(u: Uri): String = runCatching {
    App.me.contentResolver.query(u, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { if (it.moveToFirst()) it.getString(0) else null }
  }.getOrNull() ?: u.lastPathSegment?.substringAfterLast('/') ?: "檔案"
  private fun copy(u: Uri, to: File) { (App.me.contentResolver.openInputStream(u) ?: throw AppError("打不開檔案")).use { i -> to.outputStream().use { i.copyTo(it) } } }

  /** 從檔案管理「用閱多開啟」 */
  fun open(u: Uri) { scope.launch { if (withContext(Dispatchers.IO) { nameOf(u) }.lowercase().endsWith(".json")) importFiles(listOf(u)) else importBooks(listOf(u)) } }
  fun pickBooks() = Files.pick(listOf("application/epub+zip", "text/plain", "application/octet-stream"), true) { importBooks(it) }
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
            val name = if (LocalBook.extensions.any { n.lowercase().endsWith(".$it") }) n else if ("epub" in type) "$n.epub" else if (type == "text/plain") "$n.txt" else throw AppError("這版只支援 TXT、EPUB")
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
  /** 同一本書重新匯入時保留進度 */
  fun accept(b: Book) {
    val o = books.firstOrNull { it.bookUrl == b.bookUrl }
    ChapterStore.drop(b)
    add((if (o == null) b else b.copy(durChapterIndex = minOf(o.durChapterIndex, maxOf(b.totalChapters - 1, 0)), durChapterTitle = o.durChapterTitle, durChapterPos = o.durChapterPos, group = o.group)).copy(lastReadTime = System.currentTimeMillis()))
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
