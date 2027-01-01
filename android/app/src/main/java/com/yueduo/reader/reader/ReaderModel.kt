package com.yueduo.reader.reader

import android.graphics.Bitmap
import android.graphics.Typeface
import android.os.Build
import android.text.TextPaint
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.yueduo.reader.App
import com.yueduo.reader.AppState
import com.yueduo.reader.browser.Web
import com.yueduo.reader.core.*
import com.yueduo.reader.play.ReadAloud
import com.yueduo.reader.ui.Covers
import com.yueduo.reader.ui.CustomFonts
import com.yueduo.reader.ui.ReaderTheme
import com.yueduo.reader.ui.Toast
import com.yueduo.reader.ui.argb
import kotlinx.coroutines.*
import java.util.Locale

/** page == LAST 代表那一章的最後一頁（往回翻、還不知道有幾頁時） */
data class PageRef(val chapter: Int, val page: Int) { companion object { const val LAST = Int.MAX_VALUE } }

/** 畫字和量字用同一組筆，量到多寬畫出來就是多寬 */
class Pens(val style: PageStyle) : Meter {

  private fun pen(size: Float, face: Typeface, fake: Boolean) = TextPaint(TextPaint.ANTI_ALIAS_FLAG or TextPaint.SUBPIXEL_TEXT_FLAG).apply {
    textSize = size
    typeface = face
    isFakeBoldText = fake
    textLocale = Locale.TAIWAN
    hinting = TextPaint.HINTING_OFF
    // 新版系統會自動壓縮連在一起的標點；我們逐字擺位置，要關掉量出來才準
    fontFeatureSettings = "'chws' 0"
  }
  private val custom = CustomFonts.face(style.font)
  val body = pen(style.fontSize, custom ?: Typeface.DEFAULT, false)
  val title = pen(style.big, custom ?: Typeface.DEFAULT_BOLD, custom != null)
  private fun of(b: Boolean) = if (b) title else body
  override fun widths(s: String, bold: Boolean) = FloatArray(s.length).also { if (s.isNotEmpty()) of(bold).getTextWidths(s, it) }
  override fun ascent(bold: Boolean) = -of(bold).fontMetrics.ascent
  override fun descent(bold: Boolean) = of(bold).fontMetrics.descent
}

/** 閱讀頁的資料：載入、排版、位置、書籤；畫面由 ReaderView 負責 */
class ReaderModel(start: Book, private var appDark: Boolean, private val density: Float) {
  enum class Mode(val key: String) { SLIDE("slide"), COVER("cover"), CURL("curl"), SCROLL("scroll"), NONE("none") }
  /** 畫面要做的事 */
  interface Screen {
    fun ready(chapter: Int)
    /** 外觀變了；[rebuild] 表示翻頁方式也變了 */
    fun restyled(rebuild: Boolean)
    fun jump(r: PageRef)
    fun turn(forward: Boolean)
    fun autoScroll(px: Float): Boolean
    fun marked()
    /** 正在唸的句子換了 */
    fun spoken()
    /** 捲動模式：把正在唸的字捲進畫面 */
    fun follow(pos: Int)
  }
  var screen: Screen? = null

  var book by mutableStateOf(start); private set
  var chapters by mutableStateOf<List<Chapter>>(emptyList()); private set
  var current by mutableStateOf(PageRef(start.durChapterIndex, 0)); private set
  var fatal by mutableStateOf<String?>(null); private set
  /** 目前這章載入失敗的原因 */
  var failure by mutableStateOf<String?>(null); private set
  /** 失敗是因為網站要真人驗證 */
  var check by mutableStateOf<SiteCheck?>(null); private set
  /** 換源中 */
  var busy by mutableStateOf(false); private set
  var menu by mutableStateOf(false)
  var panel by mutableStateOf(false)
  var auto by mutableStateOf(false); private set
  var dark by mutableStateOf(ReaderTheme.isDark(appDark)); private set
  var theme by mutableStateOf(nowTheme()); private set
  var mode by mutableStateOf(nowMode()); private set
  /** 段評氣泡的樣子 */
  var bubble = BubbleStyle.saved; private set
  /** 這本書要翻譯 */
  var translate by mutableStateOf(NovelTrans.on(start)); private set
  /** 這一章不是中文，可以翻 */
  var foreign by mutableStateOf(false); private set
  /** 正在翻這一章（第幾塊, 共幾塊） */
  var transStep by mutableStateOf<Pair<Int, Int>?>(null); private set
  private val transJobs = HashSet<Int>()
  /** 已經排好、還沒翻的章節 */
  private val todo = HashMap<Int, List<String>>()
  private val titles = HashMap<Int, String>()
  /** 換成譯文後要回到的位置（佔整章的幾成） */
  private var pendingShare: Double? = null
  /** 目前這頁的書籤 */
  var mark by mutableStateOf<Bookmark?>(null); private set

  private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
  /** 排版一次只做一章，正在看的優先 */
  private val worker = Dispatchers.Default.limitedParallelism(2)
  val layouts = HashMap<Int, ChapterLayout>()
  val errors = HashMap<Int, String>()
  private val loading = HashSet<Int>()
  private val images = HashMap<String, Bitmap>()
  private var generation = 0
  var style = PageStyle(); private set
  var pens = Pens(style); private set
  private var opened: Long? = System.nanoTime()
  private var waiting: Long? = null
  /** 等這章排好後要回到的位置（共用算法） */
  private var pendingPos: Int? = start.durChapterPos
  /** 改排版前的位置。沒翻頁就一直用它，字級來回調也不會越漂越遠 */
  private var anchor: Int? = start.durChapterPos
  /** 捲動模式目前最上面的字 */
  private var scrollAt: Int? = null
  private var convert = ChineseConvert.mode
  private var saveJob: Job? = null
  private var autoJob: Job? = null
  private var moved = false
  var closed = false; private set

  // 朗讀
  var speaking by mutableStateOf(false); private set
  /** 朗讀時自己翻走了 */
  var detached by mutableStateOf(false); private set
  /** 正在唸的字在這一章排版裡的範圍 */
  var spoken: IntRange? = null; private set
  private var spokenAt: IntRange? = null
  private var spokenChapter = -1
  private val ear: () -> Unit = { hear() }
  /** 本機 TXT 的原文自己帶縮排：照原樣，只有打開段首縮排才補 */
  private val raw get() = book.isLocal && !book.isEpub
  private val listener: () -> Unit = { sync() }

  init {
    style = look(style)
    AppState.listeners += listener
    if (!ReadAloud.isBook(start)) ReadingStats.start(start)
    ReadAloud.readers++
    ReadAloud.listeners += ear
    begin()
    scope.launch { while (true) { delay(15_000); ReadingStats.tick() } }
  }

  fun begin() {
    fatal = null
    check = null
    scope.launch {
      val l = try {
        withContext(Dispatchers.IO) { ChapterStore.loadToc(book) } ?: if (book.isLocal) throw AppError("沒有目錄，請重新匯入這本書") else {
          AppState.ready.await()
          val (n, c) = BookLoader.update(book, source, ScriptWorker.reader)
          withContext(Dispatchers.IO) { ChapterStore.saveToc(book, c) }
          book = book.copy(tocUrl = n.tocUrl)
          ChapterPatches.toc(book, c)
        }
      } catch (e: CancellationException) { throw e } catch (e: Exception) { fatal = e.say; check = e as? SiteCheck; return@launch }
      if (closed) return@launch
      chapters = l
      book = book.copy(totalChapters = l.size, lastChapter = l.last().title)
      current = current.copy(chapter = current.chapter.coerceIn(0, l.size - 1))
      load(current.chapter)
      hear()
      // 其他裝置讀得比較後面就跳過去；已經開始翻頁就不打擾
      if (!book.isLocal) { val at = current; AppState.pull(book)?.let { n -> if (!closed && current.chapter == at.chapter && current.page == at.page && !speaking && n.durChapterIndex in chapters.indices) { open(n.durChapterIndex, n.durChapterPos); Toast.show("已跳到其他裝置的進度") } } }
    }
  }
  private val source get() = AppState.source(book.origin)
  /** 使用者自己在網頁裡通過驗證後再試一次 */
  fun verify() { val c = check ?: return; scope.launch { if (Web.challenge(c.url, c.userAgent)) if (fatal != null) begin() else retry() } }

  // MARK: 設定

  private fun nowTheme() = ReaderTheme.isDark(appDark).let { ReaderTheme.of(if (it) ReaderTheme.nightId else ReaderTheme.dayId) }
  private fun nowMode() = Prefs.string("pageMode").let { k -> Mode.entries.firstOrNull { it.key == k } ?: Mode.SLIDE }
  private fun look(s: PageStyle) = s.copy(
    fontSize = Prefs.num("fontSize").toFloat() * density, lineHeight = Prefs.num("lineHeight").toFloat(), paraSpacing = Prefs.num("paraSpacing").toFloat(), kern = 0.4f * density,
    indent = !raw || indented(book), font = CustomFonts.usable(Prefs.string("readerFont")) ?: CustomFonts.usable(Prefs.string("appFont")), scroll = mode == Mode.SCROLL, dp = density, bubble = bubble.metrics)
  val pad get() = Prefs.num("padding").toFloat() * density

  private fun sync() {
    if (closed) return
    dark = ReaderTheme.isDark(appDark)
    val t = nowTheme()
    val recolor = t != theme
    theme = t
    val m = nowMode()
    val old = mode
    if (m != old) { stopAuto(); mode = m }
    val art = BubbleStyle.saved
    val repaint = art != bubble
    bubble = art
    val n = look(style)
    val c = ChineseConvert.mode
    if (n != style || c != convert || m != old) {
      convert = c
      restyle(n)
      if (m != old) screen?.restyled(true)
    } else if (recolor || repaint) screen?.restyled(false)
    if (speaking) screen?.spoken()
    onSize()
    remark()
  }
  /** 邊距改了要重算文字區 */
  var onSize: () -> Unit = {}
  fun appearance(d: Boolean) { if (d != appDark) { appDark = d; sync() } }
  fun setSize(w: Float, h: Float) { if (w > 0 && h > 0 && (style.width != w || style.height != h)) restyle(style.copy(width = w, height = h)) }

  private fun restyle(n: PageStyle) {
    anchor = anchor ?: pos
    pendingPos = pendingPos ?: anchor
    style = n
    pens = Pens(n)
    drop()
    load(current.chapter)
  }
  private fun drop() { generation++; layouts.clear(); loading.clear(); errors.clear() }

  /** 夜間按鈕：跟隨 App 時切換整個 App */
  fun toggleNight() = if (Prefs.bool("readerFollowApp")) Prefs.set("themeMode", if (dark) "light" else "dark") else Prefs.set("readerNightMode", !dark)

  // MARK: 載入與排版

  fun title(i: Int) = titles[i] ?: chapters.getOrNull(i)?.let { ChineseConvert.convert(name(it), convert) } ?: ""
  private fun name(c: Chapter) = ReplaceRules.title(book, plain(c))
  private fun plain(c: Chapter) = if (book.origin == WebReader.ORIGIN) WebReader.displayTitle(c.title) else c.title

  fun load(i: Int) {
    val ch = chapters.getOrNull(i) ?: return
    if (closed || i in layouts || i in loading || style.width <= 0) return
    loading += i
    errors -= i
    if (i == current.chapter) { failure = null; check = null; if (waiting == null) waiting = System.nanoTime() }
    val g = generation
    val s = style
    val p = pens
    val b = book
    val cv = convert
    val r = raw
    val orig = original
    val list = chapters
    scope.launch {
      try {
        // 網路書先在外面抓好，排版的執行緒不等網路
        val net = if (b.isLocal) null else {
          AppState.ready.await()
          withContext(Dispatchers.IO) {
            val t = ChapterStore.load(b, source, list, i, if (i == current.chapter) ScriptWorker.reader else ScriptWorker.preload)
            // 圖抓不到就先略過，不讓整章打不開
            val p = coroutineScope { t.filterIsInstance<Block.Image>().map { it.name }.distinct().map { n -> async { n to withTimeoutOrNull(20_000) { runCatching { ChapterStore.picture(b, n) }.getOrNull() } } }.awaitAll() }
            t to p.toMap()
          }
        }
        val (text, l, pics) = withContext(worker) {
          val epub = if (b.isEpub) ChapterStore.epub(b) else null
          val data = HashMap<String, ByteArray?>(net?.second ?: emptyMap())
          val text = ChapterText.ready(b, ch, net?.first ?: ChapterStore.content(b, ch), r, cv, orig)
          val l = Typesetter.layout(text.title, text.blocks, s, p, text.skipped, r) { n -> data.getOrPut(n) { epub?.data(n) ?: ChapterStore.localImage(b, n) }?.let { Images.size(it) } }
          val names = l.pages.flatMap { it.pics }.map { it.name }.toSet()
          Triple(text, l, names.mapNotNull { n -> data[n]?.let { d -> runCatching { Covers.decode(d, 2200) }.getOrNull() }?.let { n to it } })
        }
        if (g != generation) return@launch
        images += pics
        layouts[i] = l
        if (i == current.chapter) foreign = text.foreign
        if (text.translated) titles[i] = text.title else titles.remove(i)
        if (text.todo.isEmpty()) todo.remove(i) else { todo[i] = text.todo; translate(i, text.todo) }
      } catch (e: CancellationException) { throw e } catch (e: Throwable) {
        if (g != generation) return@launch
        Log.add("載入第 ${i + 1} 章失敗：${e.say}")
        errors[i] = e.say
        if (i == current.chapter) { failure = e.say; check = e as? SiteCheck }
      }
      loading -= i
      ready(i)
    }
  }
  fun image(n: String) = images[n]

  private fun ready(i: Int) {
    val l = layouts[i]
    if (i == current.chapter && l != null) {
      val p = pendingPos
      if (p != null) {
        val at = l.pos(p)
        current = current.copy(page = l.page(at))
        scrollAt = at
        pendingPos = null
      } else if (pendingShare != null) {
        val at = (pendingShare!! * l.length).toInt().coerceIn(0, maxOf(l.length - 1, 0))
        current = current.copy(page = l.page(at))
        scrollAt = at
      } else if (current.page >= l.pages.size) current = current.copy(page = l.pages.size - 1)
      pendingShare = null
      failure = null
    }
    if (i == current.chapter) { locate(); if (speaking && spokenAt == null) hear() }
    screen?.ready(i)
    if (i == current.chapter && l != null) { around(); remark() }
  }
  /** 前後章先排好，翻到交界時就是真正的頁面 */
  private fun around() {
    val i = current.chapter
    val n = Prefs.int("preloadChapters").coerceIn(0, 50)
    if (book.isLocal || n > 0) { load(i + 1); load(i - 1) }
    ahead(i, n)
    if (i == chapters.size - 1 && book.origin == WebReader.ORIGIN && book.tocUrl.isEmpty()) extend()
    for (k in i..i + 1) { val t = todo[k]; if (t != null && k in layouts) translate(k, t) }
    layouts.keys.removeAll { kotlin.math.abs(it - i) > 2 }
    val keep = layouts.values.flatMap { l -> l.pages.flatMap { it.pics } }.map { it.name }.toSet()
    images.keys.retainAll(keep)
  }
  private var extending = false
  /** 沒有目錄的網頁書：沿著「下一章」接下去 */
  private fun extend() {
    if (extending) return
    extending = true
    val l = chapters
    val b = book
    scope.launch {
      val c = withContext(Dispatchers.Default) { WebReader.extend(l) }
      if (c != null && chapters === l) {
        chapters = l + c
        book = book.copy(totalChapters = chapters.size, lastChapter = c.title)
        val now = chapters
        withContext(Dispatchers.IO) { ChapterStore.saveToc(b, now) }
        load(c.index)
      }
      extending = false
    }
  }
  /** 再後面幾章只抓下來存著，不排版 */
  private fun ahead(i: Int, n: Int) {
    if (book.isLocal || i == aheadAt && aheadJob?.isActive == true) return
    aheadAt = i
    aheadJob?.cancel()
    val b = book
    val l = chapters
    if (n > 1) aheadJob = scope.launch(Dispatchers.IO) { for (k in i + 2..minOf(i + n, l.size - 1)) try { ChapterStore.load(b, source, l, k, ScriptWorker.preload) } catch (e: CancellationException) { throw e } catch (_: Exception) {} }
  }
  private var aheadJob: Job? = null
  private var aheadAt = -1

  /** 丟掉存著的內容，重新抓這章 */
  fun reload() {
    val i = current.chapter
    val c = chapters.getOrNull(i) ?: return begin()
    pendingPos = pos ?: pendingPos
    scope.launch {
      withContext(Dispatchers.IO) { ChapterStore.forget(book, c) }
      drop()
      load(i)
      screen?.restyled(false)
    }
  }
  fun changeSource(p: Book) {
    menu = false
    busy = true
    scope.launch {
      try {
        val old = book
        val o = old.copy(durChapterIndex = current.chapter, durChapterTitle = chapters.getOrNull(current.chapter)?.title ?: old.durChapterTitle)
        val (n, toc) = ChangeSource.move(o, p, AppState.source(p.origin))
        saveJob?.cancel()
        AppState.replace(old, n)
        book = n
        chapters = toc
        fatal = null
        check = null
        drop()
        open(n.durChapterIndex, n.durChapterPos)
        Toast.show("已換到「${n.originName}」")
      } catch (e: CancellationException) { throw e } catch (e: Exception) { Toast.show("換源失敗：${e.say}") }
      busy = false
    }
  }
  fun retry() { errors -= current.chapter; failure = null; load(current.chapter); screen?.ready(current.chapter) }

  /** 第一次把字畫到螢幕上時呼叫 */
  fun drew() {
    val o = opened
    if (o != null) { Perf.since("開書到看到字", o); opened = null } else waiting?.let { Perf.since("換章等待", it) }
    waiting = null
  }

  // MARK: 翻頁

  fun after(r: PageRef): PageRef? {
    val l = layouts[r.chapter]
    if (l != null && r.page != PageRef.LAST && r.page + 1 < l.pages.size) return r.copy(page = r.page + 1)
    if (l == null && r.chapter !in errors) return null
    return if (r.chapter + 1 < chapters.size) PageRef(r.chapter + 1, 0) else null
  }
  fun before(r: PageRef): PageRef? {
    if (r.page > 0 && r.page != PageRef.LAST) return r.copy(page = r.page - 1)
    if (r.chapter !in layouts && r.chapter !in errors) return null
    if (r.chapter <= 0) return null
    return PageRef(r.chapter - 1, layouts[r.chapter - 1]?.let { it.pages.size - 1 } ?: PageRef.LAST)
  }
  /** 翻不動了：到書的頭或尾就說一聲 */
  fun edge(forward: Boolean) { if (current.chapter in layouts) Toast.show(if (forward) "已經是最後一章" else "已經是第一章") }

  fun commit(r: PageRef, scroll: Int? = null) {
    val changed = r.chapter != current.chapter
    if (speaking && r != current && mode != Mode.SCROLL) detached = true
    moved = true
    anchor = null
    if (changed) { if (r.chapter == current.chapter + 1) ReadingStats.chapter() } else if (r != current) ReadingStats.page()
    current = r
    scrollAt = scroll
    if (changed || r.chapter !in layouts) {
      pendingPos = null
      failure = errors[r.chapter]
      load(r.chapter)
      if (r.chapter in layouts) around()
    }
    save()
    remark()
  }
  /** 換到某章；[ext] 是共用算法的位置 */
  fun open(chapter: Int, ext: Int = 0, last: Boolean = false) {
    if (chapter !in chapters.indices) return
    moved = true
    anchor = if (last) null else ext
    if (chapter == current.chapter + 1) ReadingStats.chapter()
    failure = null
    val l = layouts[chapter]
    if (l != null) {
      val at = if (last) maxOf(l.length - 1, 0) else l.pos(ext)
      current = PageRef(chapter, l.page(at))
      scrollAt = at
      pendingPos = null
      around()
    } else {
      current = PageRef(chapter, if (last) PageRef.LAST else 0)
      scrollAt = null
      pendingPos = if (last) null else ext
      load(chapter)
    }
    screen?.jump(current)
    save()
    remark()
  }

  /** 目前位置在排版字串裡的起點 */
  val at: Int?
    get() {
      val l = layouts[current.chapter] ?: return null
      if (mode == Mode.SCROLL) scrollAt?.let { return minOf(it, l.length) }
      return l.pages[minOf(current.page, l.pages.size - 1)].start
    }
  private val pos: Int? get() = at?.let { layouts[current.chapter]?.ext(it) }

  private fun save() {
    val c = chapters.getOrNull(current.chapter) ?: return
    val p = pos ?: pendingPos ?: return
    book = book.copy(durChapterIndex = current.chapter, durChapterPos = p, durChapterTitle = c.title, lastReadTime = System.currentTimeMillis())
    saveJob?.cancel()
    saveJob = scope.launch { delay(800); AppState.saveProgress(book) }
  }
  /** 切到背景前馬上存 */
  fun flush() { if (!closed && moved) { saveJob?.cancel(); AppState.saveProgress(book) }; JsonFile.flushAll() }
  fun close() {
    if (closed) return
    closed = true
    ChapterStore.original = ""
    generation++
    stopAuto()
    ReadAloud.listeners -= ear
    ReadAloud.readers--
    AppState.listeners -= listener
    val a = ReadAloud
    // 離開後繼續唸：進度與統計由朗讀接手
    if (a.active) { a.book?.let { ReadingStats.start(it) }; if (a.isBook(book)) moved = false } else ReadingStats.stop()
    if (moved) AppState.saveProgress(book)
    scope.cancel()
  }

  // MARK: 翻譯

  /** 先看原文，翻好再換上；下一章也先翻 */
  private fun translate(i: Int, src: List<String>) {
    val c = chapters.getOrNull(i) ?: return
    if (!translate || closed || !(i == current.chapter || i == current.chapter + 1 && Prefs.bool("novelTransPreload")) || !transJobs.add(i)) return
    val b = book
    val g = generation
    if (i == current.chapter) transStep = 0 to 1
    scope.launch {
      val failed = try { NovelTrans.run(b, c, src) { n, all -> scope.launch { if (current.chapter == i && i in transJobs) transStep = n to all } }; null } catch (e: CancellationException) { throw e } catch (e: Exception) { e }
      transJobs -= i
      if (i == current.chapter || transJobs.isEmpty()) transStep = null
      if (closed || !translate || g != generation) return@launch
      if (failed != null) { if (i == current.chapter) Toast.show("翻譯失敗：${failed.say}"); return@launch }
      val old = layouts[i] ?: return@launch
      if (i == current.chapter) pendingShare = (at ?: 0).toDouble() / maxOf(old.length, 1)
      layouts -= i
      load(i)
    }
  }
  fun setTranslation(on: Boolean) { translate = on; NovelTrans.set(book, on); retranslate() }
  /** 換引擎、換顯示方式 */
  fun retranslate() {
    layouts[current.chapter]?.let { pendingShare = (at ?: 0).toDouble() / maxOf(it.length, 1) }
    transJobs.clear()
    transStep = null
    titles.clear()
    todo.clear()
    drop()
    load(current.chapter)
    screen?.restyled(false)
  }
  /** 目前這章看到這一頁為止的字，後面的不算 */
  val readSoFar: String get() {
    val l = layouts[current.chapter] ?: return ""
    val a = at ?: return ""
    return l.string(0, if (mode == Mode.SCROLL) a + 300 else l.pages.getOrNull(current.page + 1)?.start ?: l.length)
  }

  // MARK: 替換章節

  /** 正在看書源原版 */
  var original by mutableStateOf(false); private set
  fun patched(i: Int) = chapters.getOrNull(i)?.let { ChapterPatches.replacement(book, it) } != null
  fun toggleOriginal() {
    original = !original
    ChapterStore.original = if (original) book.id else ""
    drop()
    anchor = 0
    pendingPos = 0
    load(current.chapter)
    screen?.restyled(false)
    Toast.show(if (original) "已切回書源原版" else "已切回替換版")
  }
  /** 目錄變了（插入章節）：盡量回到同一章 */
  fun retoc() {
    val l = ChapterPatches.toc(book, chapters)
    val c = chapters.getOrNull(current.chapter)
    chapters = l
    book = book.copy(totalChapters = l.size)
    original = false
    ChapterStore.original = ""
    drop()
    open(l.indexOfFirst { it.url == c?.url }.takeIf { it >= 0 } ?: l.indexOfFirst { it.title == c?.title }.takeIf { it >= 0 } ?: minOf(current.chapter, l.size - 1))
  }
  /** 淨化規則改了：重排目前這章，不重抓 */
  fun refilter() { pendingPos = pos ?: pendingPos; drop(); load(current.chapter); screen?.restyled(false) }

  fun resplit(rule: TocRule?) = scope.launch {
    try {
      val (n, l) = withContext(Dispatchers.IO) { LocalBook.resplit(book, rule).let { it to ChapterStore.loadToc(it)!! } }
      ChapterStore.drop(n)
      val old = chapters.getOrNull(current.chapter)?.title
      book = n
      chapters = l
      drop()
      open(l.indexOfFirst { it.title == old }.let { if (it >= 0) it else minOf(current.chapter, l.size - 1) })
      Toast.show("已重新拆成 ${l.size} 章")
    } catch (e: CancellationException) { throw e } catch (e: Exception) { Toast.show("重新拆章失敗：${e.say}") }
  }

  // MARK: 書籤

  private fun range(): IntRange? {
    val l = layouts[current.chapter] ?: return null
    val from = l.ext(at ?: return null)
    if (mode == Mode.SCROLL) return from until from + 300
    return from until maxOf(l.pages.getOrNull(current.page + 1)?.let { l.ext(it.start) } ?: Int.MAX_VALUE, from + 1)
  }
  private fun remark() {
    mark = range()?.let { Bookmarks.inRange(book.bookUrl, current.chapter, it) }
    screen?.marked()
  }
  fun toggleMark() {
    val m = mark
    if (m != null) { Bookmarks.remove(m.id); Toast.show("已移除書籤") } else {
      val l = layouts[current.chapter] ?: return
      val a = at ?: return
      addMark(a, l.string(a, if (mode == Mode.SCROLL) a + 300 else l.pages.getOrNull(current.page + 1)?.start ?: l.length))
    }
    remark()
  }
  fun addMark(at: Int, text: String) {
    val l = layouts[current.chapter] ?: return
    Bookmarks.add(book, current.chapter, title(current.chapter), l.ext(at), text)
    Toast.show("已加書籤")
    remark()
  }

  // MARK: 朗讀

  /** 從目前這頁、或指定的字開始唸 */
  fun speak(from: Int? = null) {
    val l = layouts[current.chapter] ?: return
    stopAuto()
    menu = false
    detached = false
    val e = l.ext(from ?: at ?: 0)
    val a = ReadAloud
    if (speaking && a.chapter == current.chapter && !a.loading) a.restart(e) else a.start(book, source, chapters, current.chapter, e)
  }
  fun detach() { if (speaking) detached = true }
  /** 回到朗讀處 */
  fun reattach() { detached = false; spokenAt = null; hear() }
  /** 朗讀狀態變了：跟著換章、翻頁、重畫高亮 */
  private fun hear() {
    if (closed || chapters.isEmpty()) return
    val a = ReadAloud
    val on = a.isBook(book)
    if (on != speaking) { speaking = on; detached = false }
    if (!on) { if (spoken != null || spokenAt != null) { spoken = null; spokenAt = null; screen?.spoken() }; return }
    if (a.loading) return
    val h = a.highlight
    if (h == spokenAt && a.chapter == spokenChapter) return
    spokenAt = h
    spokenChapter = a.chapter
    if (a.chapter != current.chapter && !detached && a.chapter in chapters.indices) open(a.chapter, h?.first ?: 0)
    locate()
    screen?.spoken()
    val s = spoken
    if (!detached && a.chapter == current.chapter && s != null) follow(s.first)
  }
  private fun locate() {
    val h = spokenAt
    val l = layouts[current.chapter]
    spoken = if (!speaking || spokenChapter != current.chapter || h == null || l == null) null else (l.pos(h.first) until l.pos(h.last + 1)).takeIf { !it.isEmpty() }
  }
  private fun follow(p: Int) {
    val l = layouts[current.chapter] ?: return
    if (mode == Mode.SCROLL) { screen?.follow(p); return }
    val k = l.page(p)
    if (k == current.page) return
    current = current.copy(page = k)
    anchor = null
    screen?.jump(current)
    save()
    remark()
  }

  // MARK: 自動閱讀

  /** 上面蓋著面板或別頁時先停 */
  var covered: () -> Boolean = { false }
  fun toggleAuto() = if (auto) stopAuto() else startAuto()
  fun startAuto() {
    if (speaking) return Toast.show("朗讀中不能自動閱讀")
    autoJob?.cancel()
    auto = true
    menu = false
    autoJob = scope.launch {
      if (mode == Mode.SCROLL) {
        val clock = AutoClock()
        while (isActive) {
          val dt = clock.frame()
          if (menu || current.chapter !in layouts || covered()) continue
          if (screen?.autoScroll(Prefs.num("autoScrollSpeed").toFloat() * density * dt) == false) { stopAuto(); Toast.show("已經是最後一章") }
        }
      } else while (isActive) {
        delay((Prefs.num("autoReadSec").coerceIn(3.0, 60.0) * 1000).toLong())
        if (menu || current.chapter !in layouts || covered()) continue
        if (after(current) == null) stopAuto() else screen?.turn(true)
      }
    }
  }
  fun stopAuto() { autoJob?.cancel(); autoJob = null; auto = false }

  /** 跟著螢幕更新的節拍 */
  private class AutoClock {
    private var last = 0L
    suspend fun frame(): Float = suspendCancellableCoroutine { c ->
      android.view.Choreographer.getInstance().postFrameCallback { t ->
        val dt = if (last == 0L) 0f else minOf((t - last) / 1e9f, 0.1f)
        last = t
        c.resumeWith(Result.success(dt))
      }
    }
  }

  companion object {
    /** 段首縮排：單本設定優先，沒設過跟著全域 */
    fun indented(b: Book): Boolean = Prefs.map("bookParaIndentMap")[b.bookUrl] as? Boolean ?: (b.bookUrl in Prefs.strings("bookParaIndent") || Prefs.bool("globalParaIndent"))
  }
}
