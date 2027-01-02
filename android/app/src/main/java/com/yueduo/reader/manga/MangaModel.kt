package com.yueduo.reader.manga

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BitmapRegionDecoder
import android.graphics.Rect
import android.os.Build
import android.util.LruCache
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.yueduo.reader.App
import com.yueduo.reader.AppState
import com.yueduo.reader.browser.Web
import com.yueduo.reader.core.*
import com.yueduo.reader.reader.PageRef
import com.yueduo.reader.ui.Toast
import kotlinx.coroutines.*

/** 解碼好、可以直接貼上去的圖；太長的條漫切成幾段（顯示晶片的貼圖有長度上限） */
class Picture(val slices: List<Bitmap>) {
  val width = slices[0].width
  val height = slices.sumOf { it.height }
  val aspect get() = height.toFloat() / width
  val cost get() = slices.sumOf { it.width * it.height * 4 }

  companion object {
    private const val PART = 2048
    /** [soft]：仿真翻頁要先把頁畫成圖，只能用一般點陣圖；其餘直接放進顯示記憶體，捲動時不用再上傳 */
    fun decode(d: ByteArray, screen: Int, soft: Boolean): Picture? {
      val o = BitmapFactory.Options().apply { inJustDecodeBounds = true }
      BitmapFactory.decodeByteArray(d, 0, d.size, o)
      if (o.outWidth <= 0 || o.outHeight <= 0) return null
      var k = 1
      while (o.outWidth / (k * 2) >= screen) k *= 2
      val hard = !soft && Build.VERSION.SDK_INT >= 28
      val p = BitmapFactory.Options().apply { inSampleSize = k; inPreferredConfig = if (hard) Bitmap.Config.HARDWARE else Bitmap.Config.ARGB_8888 }
      if (o.outHeight / k <= 4096) return (BitmapFactory.decodeByteArray(d, 0, d.size, p) ?: BitmapFactory.decodeByteArray(d, 0, d.size, p.apply { inPreferredConfig = Bitmap.Config.ARGB_8888 }))?.let { Picture(listOf(it)) }
      val r = runCatching { if (Build.VERSION.SDK_INT >= 31) BitmapRegionDecoder.newInstance(d, 0, d.size) else @Suppress("DEPRECATION") BitmapRegionDecoder.newInstance(d, 0, d.size, false) }.getOrNull()
      if (r != null) {
        val l = ArrayList<Bitmap>()
        var y = 0
        while (y < o.outHeight) { val e = minOf(y + PART * k, o.outHeight); l += r.decodeRegion(Rect(0, y, o.outWidth, e), p) ?: break; y = e }
        r.recycle()
        if (y >= o.outHeight) return Picture(l)
      }
      val whole = BitmapFactory.decodeByteArray(d, 0, d.size, p.apply { inPreferredConfig = Bitmap.Config.ARGB_8888 }) ?: return null
      return Picture((0 until whole.height step PART).map { Bitmap.createBitmap(whole, 0, it, whole.width, minOf(PART, whole.height - it)) }).also { whole.recycle() }
    }
  }
}

/** 記憶體快取，同一張同時只解一次 */
object PictureCache {
  private val cache = object : LruCache<String, Picture>(160 shl 20) { override fun sizeOf(k: String, v: Picture) = v.cost }
  private val single = Single<Picture>()
  /** 解過一次就記得比例，捲動時不用再等 */
  val aspects = HashMap<String, Float>()
  var soft = false; set(v) { if (v != field) { field = v; cache.evictAll() } }
  fun key(r: ImageRef, b: Book) = if (r.url.startsWith("http")) r.url + (r.process ?: "") else b.id + r.url
  fun cached(r: ImageRef, b: Book): Picture? = cache[key(r, b)]
  fun clear() = cache.evictAll()
  suspend fun load(r: ImageRef, b: Book): Picture {
    val k = key(r, b)
    cache[k]?.let { return it }
    val s = soft
    val p = single.run("$k|$s") {
      val d = ChapterStore.page(r, b)
      withContext(Dispatchers.Default) {
        val t0 = System.nanoTime()
        (Picture.decode(d, App.me.resources.displayMetrics.let { minOf(it.widthPixels, it.heightPixels) }, s) ?: throw AppError("這張圖的格式打不開")).also { Perf.since("漫畫圖片解碼", t0) }
      }
    }
    withContext(Dispatchers.Main.immediate) { aspects[k] = p.aspect; if (s == soft) cache.put(k, p) }
    return p
  }
}

class MangaModel(b: Book) {
  enum class Mode(val style: String, val reversed: Boolean, val label: String) {
    scroll("scroll", false, "上下捲動"), ltr("slide", false, "滑動（左→右）"), rtl("slide", true, "滑動（右→左）"), curl("curl", false, "仿真（左→右）"), curl_rtl("curl", true, "仿真（右→左）");
    companion object {
      fun of(s: String?) = entries.firstOrNull { it.name == s }
      fun make(style: String, r: Boolean) = if (style == "scroll") scroll else if (style == "curl") (if (r) curl_rtl else curl) else if (r) rtl else ltr
    }
  }
  interface Screen {
    fun ready(chapter: Int)
    fun show(r: PageRef)
    /** 換了翻頁方式 */
    fun rebuild()
    /** 譯文變了，重畫 */
    fun repaint()
    fun auto(on: Boolean)
  }
  var screen: Screen? = null

  var book by mutableStateOf(b); private set
  var chapters by mutableStateOf<List<Chapter>>(emptyList()); private set
  var current by mutableStateOf(PageRef(b.durChapterIndex, b.durChapterPos)); private set
  var fatal by mutableStateOf<String?>(null); private set
  var check by mutableStateOf<SiteCheck?>(null); private set
  /** 書源給的是文字：改用小說閱讀器 */
  var novel by mutableStateOf(false); private set
  var menu by mutableStateOf(false)
  private val own get() = Mode.of(Prefs.map("mangaBookModes")[book.bookUrl] as? String)
  var locked by mutableStateOf(own != null); private set
  var mode by mutableStateOf(own ?: Mode.of(Prefs.string("mangaMode")) ?: Mode.scroll); private set
  /** 橫放的大螢幕 */
  var wide by mutableStateOf(false)
  var auto by mutableStateOf(false); private set
  var busy by mutableStateOf(false); private set
  /** pages 變了，讀它的畫面會重畫 */
  var version by mutableIntStateOf(0); private set
  val pages = HashMap<Int, List<ImageRef>>()
  val errors = HashMap<Int, String>()
  private val loading = HashSet<Int>()
  private var saveJob: Job? = null
  private var moved = false
  private var opened: Long? = System.nanoTime()
  var closed = false; private set
  val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
  private val source get() = AppState.source(book.origin)
  /** 一個畫面幾張圖 */
  val step get() = if (mode != Mode.scroll && wide && Prefs.bool("mangaSpread")) 2 else 1

  // MARK: 翻譯

  fun toggleTranslate() {
    if (MangaTr.on) { MangaTr.on = false; MangaTranslator.cancel(); return refresh() }
    MangaTr.ready {
      if (closed) return@ready
      MangaTr.shown = true
      MangaTr.on = true
      Toast.show("已開啟漫畫翻譯（${MangaTrans.service}），長按譯文可以修改")
      refresh()
      preTranslate()
    }
  }
  fun toggleShown() { MangaTr.shown = !MangaTr.shown; refresh() }
  private fun refresh() { version++; screen?.repaint() }
  /** 翻好一頁、開始翻或失敗；不一定在主執行緒 */
  private val translated: () -> Unit = { scope.launch { if (MangaTr.on && !closed) refresh() } }
  private fun preTranslate() {
    if (!MangaTr.on || !MangaTrans.preload || current.page == PageRef.LAST) return
    val l = pages[current.chapter] ?: return
    for (k in 0..2) l.getOrNull(current.page + k)?.let { if (MangaTranslator.peek(book.bookUrl, it.url) == null && MangaTranslator.error(book.bookUrl, it.url) == null) MangaTr.go(it, book) }
  }
  fun translateChapter() {
    if (MangaTranslator.progress != null) { MangaTranslator.cancel(); Toast.show("已停止整話翻譯"); return refresh() }
    val l = pages[current.chapter] ?: return
    val b = book
    MangaTr.shown = true
    MangaTranslator.chapter(b.bookUrl, l.map { r -> r.url to suspend { MangaTr.pixels(r, b) } })
    refresh()
  }

  init {
    MangaTr.on = false
    MangaTranslator.listeners += translated
    PictureCache.soft = mode.style == "curl"
    ReadingStats.start(b)
    begin()
    scope.launch { while (true) { delay(15_000); ReadingStats.tick() } }
  }
  fun begin() {
    fatal = null
    check = null
    scope.launch {
      val l = try {
        withContext(Dispatchers.IO) { ChapterStore.loadToc(book) } ?: run {
          AppState.ready.await()
          val (n, c) = BookLoader.update(book, source, ScriptWorker.reader)
          withContext(Dispatchers.IO) { ChapterStore.saveToc(book, c) }
          book = book.copy(tocUrl = n.tocUrl)
          c
        }
      } catch (e: CancellationException) { throw e } catch (e: Exception) { fatal = e.say; check = e as? SiteCheck; return@launch }
      chapters = l
      book = book.copy(totalChapters = l.size)
      current = current.copy(chapter = current.chapter.coerceIn(0, l.size - 1))
      load(current.chapter)
      // 其他裝置讀得比較後面就跳過去；已經開始翻頁就不打擾
      AppState.pull(book)?.let { n -> if (!closed && !moved && n.durChapterIndex in l.indices) { jump(n.durChapterIndex, n.durChapterPos); Toast.show("已跳到其他裝置的進度") } }
    }
  }
  fun verify() { val c = check ?: return; scope.launch { if (Web.challenge(c.url, c.userAgent)) if (fatal != null) begin() else retry(current.chapter) } }

  fun load(i: Int) {
    if (i !in chapters.indices || i in pages || i in loading || closed) return
    loading += i
    errors -= i
    val b = book
    val l = chapters
    scope.launch {
      try {
        AppState.ready.await()
        val r = ChapterStore.manga(b, source, l, i, if (i == current.chapter) ScriptWorker.reader else ScriptWorker.preload)
        if (l !== chapters && l.getOrNull(i) != chapters.getOrNull(i)) return@launch
        if (r == null) { loading -= i; if (i == current.chapter) novel = true; return@launch }
        pages[i] = r
      } catch (e: CancellationException) { throw e } catch (e: Exception) {
        if (l !== chapters && l.getOrNull(i) != chapters.getOrNull(i)) return@launch
        errors[i] = e.say
        if (i == current.chapter) check = e as? SiteCheck
      }
      loading -= i
      val n = pages[i]
      if (i == current.chapter && n != null) { current = current.copy(page = current.page.coerceIn(0, n.size - 1)); prefetch() }
      version++
      screen?.ready(i)
    }
  }
  fun retry(i: Int) { errors -= i; check = null; load(i); screen?.ready(i) }
  fun image(r: PageRef) = pages[r.chapter]?.getOrNull(r.page)
  fun shown() { opened?.let { Perf.since("漫畫開書到看到圖", it) }; opened = null }

  // MARK: 翻頁

  /** 一話排成幾格；雙頁時補成偶數 */
  fun slots(c: Int) = pages[c]?.size?.let { if (step == 2) it + it % 2 else it }
  /** 手動換話或最後一話時，後面多一個結尾頁 */
  private fun hasEnd(c: Int) = !autoNext || c + 1 >= chapters.size
  fun near(r: PageRef, forward: Boolean): PageRef? {
    val by = step
    if (r.page == PageRef.LAST) return null
    if (forward) {
      val n = slots(r.chapter) ?: return null
      if (r.page + by < n + if (hasEnd(r.chapter)) by else 0) return r.copy(page = r.page + by)
      return if (hasEnd(r.chapter)) null else PageRef(r.chapter + 1, 0)
    }
    if (r.page >= by) return r.copy(page = r.page - by)
    if (r.chapter <= 0) return null
    return PageRef(r.chapter - 1, slots(r.chapter - 1)?.let { maxOf(it - by, 0) } ?: PageRef.LAST)
  }
  fun commit(r0: PageRef) {
    val n = pages[r0.chapter]?.size
    val r = if (n != null) r0.copy(page = if (r0.page == PageRef.LAST) n - 1 else minOf(r0.page, n - 1)) else r0
    if (r == current) return
    moved = true
    if (r.chapter != current.chapter) ReadingStats.chapter() else ReadingStats.page()
    current = r
    load(r.chapter)
    prefetch()
    preTranslate()
    save()
  }
  private var extending = false
  /** 沒有目錄的網頁漫畫：沿著「下一話」接下去 */
  private fun extend() {
    if (extending || book.origin != WebReader.ORIGIN || book.tocUrl.isNotEmpty() || current.chapter != chapters.size - 1) return
    extending = true
    val l = chapters
    val b = book
    scope.launch {
      val c = withContext(Dispatchers.Default) { WebManga.extend(l) }
      if (c != null && chapters === l) {
        chapters = l + c
        book = book.copy(totalChapters = chapters.size, lastChapter = c.title)
        val now = chapters
        withContext(Dispatchers.IO) { ChapterStore.saveToc(b, now) }
        version++
        screen?.ready(l.size - 1)
        load(c.index)
      }
      extending = false
    }
  }
  /** 後面幾頁先抓好；快到底就先載下一話 */
  private fun prefetch() {
    val l = pages[current.chapter] ?: return
    extend()
    val at = current.page
    if (at == PageRef.LAST) return
    if (at + 6 >= l.size) load(current.chapter + 1)
    if (at < 2) load(current.chapter - 1)
    val b = book
    val next = (1..5).mapNotNull { k -> l.getOrNull(at + k) ?: pages[current.chapter + 1]?.getOrNull(at + k - l.size) }
    next.forEachIndexed { k, r -> scope.launch { try { if (k < 2) PictureCache.load(r, b) else ChapterStore.page(r, b) } catch (e: CancellationException) { throw e } catch (_: Exception) {} } }
  }
  fun jump(chapter: Int, page: Int = 0) {
    if (chapter !in chapters.indices) return
    commit(PageRef(chapter, page))
    screen?.show(current)
  }

  /** 固定只套用在這本書，其他書跟著共用設定 */
  fun set(m: Mode, lock: Boolean = locked) {
    val map = Prefs.map("mangaBookModes")
    if (lock) Prefs.set("mangaBookModes", map + (book.bookUrl to m.name)) else { if (locked) Prefs.set("mangaBookModes", map - book.bookUrl); Prefs.set("mangaMode", m.name) }
    locked = lock
    if (m != mode) { stopAuto(); mode = m; PictureCache.soft = m.style == "curl"; screen?.rebuild() }
  }
  fun toggleLock() {
    if (!locked) { set(mode, true); return Toast.show("已為本書固定「${mode.label}」") }
    Prefs.set("mangaBookModes", Prefs.map("mangaBookModes") - book.bookUrl)
    set(Mode.of(Prefs.string("mangaMode")) ?: Mode.scroll, false)
    Toast.show("已取消固定，改為跟隨全域翻頁模式")
  }
  fun toggleAuto() { if (auto) stopAuto() else { auto = true; menu = false; screen?.auto(true) } }
  fun stopAuto() { if (auto) { auto = false; screen?.auto(false) } }

  fun changeSource(p: Book) {
    menu = false
    busy = true
    scope.launch {
      try {
        val old = book
        val (n, toc) = ChangeSource.move(old.copy(durChapterIndex = current.chapter, durChapterTitle = chapters.getOrNull(current.chapter)?.title ?: old.durChapterTitle), p, AppState.source(p.origin))
        saveJob?.cancel()
        AppState.replace(old, n)
        Prefs.map("mangaBookModes").let { m -> m[old.bookUrl]?.let { Prefs.set("mangaBookModes", m + (n.bookUrl to it)) } }
        fatal = null
        check = null
        book = n
        chapters = toc
        pages.clear(); errors.clear(); loading.clear()
        current = PageRef(n.durChapterIndex.coerceIn(0, toc.size - 1), n.durChapterPos)
        load(current.chapter)
        screen?.show(current)
        Toast.show("已換到「${n.originName}」")
      } catch (e: CancellationException) { throw e } catch (e: Exception) { Toast.show("換源失敗：${e.say}") }
      busy = false
    }
  }

  private fun save() {
    val c = chapters.getOrNull(current.chapter) ?: return
    if (current.page == PageRef.LAST) return
    book = book.copy(durChapterIndex = current.chapter, durChapterPos = current.page, durChapterTitle = if (book.isPdf) "第 ${current.page + 1} 頁" else c.title, lastReadTime = System.currentTimeMillis())
    saveJob?.cancel()
    saveJob = scope.launch { delay(800); AppState.saveProgress(book) }
  }
  fun flush() { if (!closed && moved) { saveJob?.cancel(); AppState.saveProgress(book) }; JsonFile.flushAll() }
  fun close() {
    if (closed) return
    closed = true
    stopAuto()
    MangaTr.on = false
    MangaTranslator.listeners -= translated
    MangaTranslator.stop()
    ReadingStats.stop()
    if (moved) AppState.saveProgress(book)
    scope.cancel()
    PictureCache.clear()
  }
  companion object {
    val autoNext get() = Prefs.string("mangaChapterMode") != "manual"
    val speed get() = Prefs.num("mangaAutoSpeed").coerceIn(20.0, 400.0)
  }
}
