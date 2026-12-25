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
import com.yueduo.reader.ui.Files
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
  private val file = JsonFile("books.json")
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
  fun remove(l: List<Book>) {
    val ids = l.map { it.id }.toSet()
    change(books.filter { it.id !in ids })
    scope.launch(Dispatchers.IO) { l.forEach { ChapterStore.remove(it) } }
  }
  /** 記錄閱讀進度，並移到書架最前面 */
  fun saveProgress(b: Book) {
    val o = books.firstOrNull { it.id == b.id } ?: return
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
