package com.yueduo.reader.core

import java.io.*
import java.util.zip.*

/** 與 iOS 版相同的完整備份（.zip 內含 backup.json；也讀舊版 .json）。
 *  這個版本還用不到的部分（替換章節、淨化規則…）原樣留著，匯出時一起寫回去。 */
object Backup {
  class Content(val json: Map<String, Any?>, val files: Map<String, ByteArray> = emptyMap()) {
    val sources get() = json["sources"].asList().map { BookSource(it.asMap()) }.filter { it.url.isNotEmpty() }
    val books get() = json["shelf"].asList().map { Book.of(it.asMap()) }.filter { it.bookUrl.isNotEmpty() }
  }

  // MARK: 讀寫檔案

  fun isZip(f: File) = f.length() > 2 && f.inputStream().use { it.read() == 0x50 && it.read() == 0x4B }
  /** 只讀資料部分；使用者檔案由 UserFiles.install 另外解開 */
  fun read(f: File): Content {
    val files = HashMap<String, ByteArray>()
    var main: ByteArray? = null
    if (isZip(f)) {
      ZipFile(f).use { z ->
        for (e in z.entries()) {
          if (e.isDirectory) continue
          val n = e.name.replace('\\', '/')
          val own = n == "backup.json" || main == null && '/' !in n && n.lowercase().endsWith(".json")
          if (!own && (".." in n || !(n.startsWith("chapter_patches/") || n.startsWith("custom_covers/")))) continue
          val d = z.getInputStream(e).use { it.readBytes() }
          if (own) main = d else files[n] = d
        }
      }
      if (main == null) throw AppError("備份壓縮檔裡找不到 backup.json")
    } else main = f.readBytes()
    val j = Json.parse(String(main!!)).asMap()
    if ("sources" !in j && "shelf" !in j) throw AppError("這不是「閱多」的備份檔")
    return Content(j, files)
  }
  /** 連同使用者檔案直接寫到檔案 */
  fun write(c: Content, items: List<UserFiles.Item>, to: File, tell: (Double) -> Unit = {}) {
    val total = UserFiles.size(items)
    UserFiles.needSpace(total)
    try {
      ZipOutputStream(BufferedOutputStream(to.outputStream())).use { z ->
        fun add(n: String, d: ByteArray) { z.putNextEntry(ZipEntry(n)); z.write(d); z.closeEntry() }
        add("backup.json", Json.string(c.json).toByteArray())
        for ((n, d) in c.files.toSortedMap()) add(n, d)
        var got = 0L
        UserFiles.add(items, z) { got += it; if (total > 0) tell(minOf(got.toDouble() / total, 1.0)) }
      }
    } catch (e: Throwable) { to.delete(); throw e }
  }

  // MARK: 原樣保留的部分

  private val file = JsonFile("backup-base.json")
  private var base: Map<String, Any?>? = null
  val filesDir get() = Paths.dir("backup-files")
  @Synchronized private fun base() = base ?: file.load().asMap().also { base = it }
  @Synchronized private fun put(b: Map<String, Any?>) { base = b; file.save { b } }
  /** 備份裡的其他部分（瀏覽器資料、淨化規則） */
  fun part(k: String): Any? = base()[k]
  @Synchronized fun setPart(k: String, v: Any?) = put(base() + (k to v))
  @Synchronized internal fun forget() { base = null; ReplaceRules.reload(); ChapterPatches.reload() }

  fun saveCover(b: Book, d: ByteArray, ext: String): String {
    if (Images.size(d) == null) throw AppError("不是圖片")
    val dir = File(filesDir, "custom_covers/${b.bookUrl.md5}")
    // 還沒按儲存前，原本那張要留著
    val keep = customCover(b)?.name
    dir.listFiles()?.forEach { if (it.name != keep) it.delete() }
    val n = "custom_cover_${System.currentTimeMillis()}.${ext.lowercase().cut("[^a-z0-9]").ifEmpty { "jpg" }}"
    File(dir, n).writeSafely { it.writeBytes(d) }
    return "localfile:$n"
  }
  /** 自訂封面存在備份檔案區，跟著備份走 */
  fun customCover(b: Book): File? = if (b.coverUrl.startsWith("localfile:custom_cover_")) File(filesDir, "custom_covers/${b.bookUrl.md5}/${b.coverUrl.drop(10)}") else null

  // MARK: 還原與匯出

  /** 已經有自己存放位置的部分 */
  private val own = setOf("sources", "aidoku", "settings", "readingStats", "bookmarks")

  /** 書源變數、登入資訊、Cookie 與原樣保留的部分。書源和書架由 App 合併。回傳裝了幾個 Aidoku 書源 */
  fun apply(c: Content): Int {
    val now = base()
    val web = mergeWeb(now["webData"].asMap(), c.json["webData"].asMap())
    put((now + c.json.filterKeys { it !in own }) - own + if (web.isEmpty()) emptyMap() else mapOf("webData" to web))
    // 備份裡沒有 WebDAV 帳號時，不要蓋掉這裡已經填好的
    val s = c.json["settings"].asMap().filterNot { it.key.startsWith("webdav") && Json.text(it.value).isEmpty() }.toMutableMap()
    // 這支手機上已經匯入的字體、聲音要留在清單裡
    fun union(k: String, id: String) { val new = s[k] as? List<*> ?: return; val have = new.map { Json.text(it.asMap()[id]) }.toSet(); s[k] = new + (Prefs.list(k) ?: emptyList<Any?>()).filter { Json.text(it.asMap()[id]) !in have } }
    union("customFonts", "family")
    union("openaiTtsClonedProfiles", "id")
    Prefs.merge(s)
    // 網頁元件的識別每支手機不同，不能用別人的
    KvStore.restore(c.json["kv"].asMap(), setOf("aidoku.installed", "aidoku.repos", "webUserAgent", "autoBackupDir", "pageFetchHosts"))
    CookieStore.restore(c.json["cookies"].asMap())
    for ((n, d) in c.files) {
      val f = File(filesDir, n)
      // 已匯入的替換章節合併，不蓋掉
      val x = if (n.startsWith("chapter_patches/") && n.endsWith("/index.json") && f.exists()) ChapterPatches.merge(f.readText(), String(d)).toByteArray() else d
      f.writeSafely { it.writeBytes(x) }
    }
    ChapterPatches.reload()
    ReplaceRules.reload()
    return Aidoku.restore(c.json["aidoku"].asMap())
  }
  /** 統計和書籤只能在主執行緒改 */
  fun applyMarks(c: Content) { ReadingStats.merge(c.json["readingStats"].asMap()); Bookmarks.merge(c.json["bookmarks"].asList()) }
  /** 收藏和導航兩邊都留著 */
  private fun mergeWeb(a: Map<String, Any?>, b: Map<String, Any?>): Map<String, Any?> {
    if (a.isEmpty() || b.isEmpty()) return b.ifEmpty { a }
    val o = (a + b).toMutableMap()
    for (k in listOf(WebData.SHORTCUTS, WebData.BOOKMARKS, WebData.HISTORY)) o[k] = (b[k].asList() + a[k].asList()).distinctBy { Json.text(it.asMap()["u"]) }.let { l -> if (k == WebData.HISTORY) l.sortedByDescending { (it.asMap()["at"] as? Number)?.toLong() ?: 0 }.take(300) else l }
    o["blocks"] = a["blocks"].asMap() + b["blocks"].asMap()
    o["noAds"] = (a["noAds"].asList() + b["noAds"].asList()).distinct()
    return o
  }

  fun mergeSources(mine: List<BookSource>, theirs: List<BookSource>): List<BookSource> { val m = LinkedHashMap<String, BookSource>(); (mine + theirs).forEach { m[it.url] = it }; return m.values.toList() }
  /** 同一本書取比較晚讀的那份 */
  fun mergeBooks(mine: List<Book>, theirs: List<Book>): List<Book> { val m = LinkedHashMap<String, Book>(); mine.forEach { m[it.bookUrl] = it }; theirs.forEach { t -> m[t.bookUrl].let { if (it == null || t.lastReadTime > it.lastReadTime) m[t.bookUrl] = t } }; return m.values.toList() }

  fun content(sources: List<BookSource>, books: List<Book>, stats: Map<String, Any?>): Content {
    val b = base()
    val kv = b["kv"].asMap()
    val mine = KvStore.export()
    val files = HashMap<String, ByteArray>()
    filesDir.walkTopDown().filter { it.isFile && !it.name.endsWith(".tmp") }.forEach { files[it.relativeTo(filesDir).invariantSeparatorsPath] = it.readBytes() }
    return Content(b + mapOf(
      "app" to "legado_flutter", "version" to 3, "time" to System.currentTimeMillis(),
      "sources" to sources.map { it.raw }, "shelf" to books.map { it.json() },
      "kv" to kv + mapOf("data" to (kv["data"].asMap() + mine["data"].asMap() - setOf("webUserAgent", "autoBackupDir")), "expire" to kv["expire"].asMap() + mine["expire"].asMap()),
      "cookies" to CookieStore.export(), "aidoku" to Aidoku.backup(), "settings" to Prefs.all, "readingStats" to stats, "bookmarks" to Bookmarks.all.map { it.json() }), files)
  }
  val fileName get() = "閱多備份_${java.text.SimpleDateFormat("yyyyMMdd_HHmm", java.util.Locale.US).format(java.util.Date())}.zip"
}

/** 使用者自己放進來的檔案：本機書、字體、複刻聲音、開屏圖片。備份時放在 zip 的 files/ 底下，路徑和 iOS 版相同。
 *  可能很大，一律邊讀邊寫。離線模型可以重新下載，不備份 */
object UserFiles {
  class Item(val path: String, val file: File)
  private const val PREFIX = "files/"
  private val areas = setOf("books", "epub", "fonts", "cloned_refs", "cloned_voices", "splash", "reader_bg", "bubble")
  /** 只認得這幾個資料夾，其他路徑不寫入 */
  fun place(path: String): File? {
    if (!path.startsWith(PREFIX)) return null
    val p = path.drop(PREFIX.length).split('/')
    return if (p.size < 2 || p[0] !in areas || p.any { it.isEmpty() || it == "." || it == ".." || '\\' in it }) null else File(Paths.root, p.joinToString("/"))
  }
  private fun scan(area: String): List<Item> { val r = File(Paths.root, area); return r.walkTopDown().filter { it.isFile && !it.name.endsWith(".part") && !it.name.endsWith(".tmp") }.map { Item("$PREFIX$area/" + it.relativeTo(r).invariantSeparatorsPath, it) }.toList() }
  fun imported(books: List<Book>): List<Item> = scan("fonts") + scan("cloned_refs") + scan("cloned_voices") + scan("splash") + scan("reader_bg") + scan("bubble") + books.filter { it.isLocal }.flatMap { b ->
    scan("books/" + ChapterStore.dir(b).name) + if (b.isEpub) ChapterStore.epubFile(b).let { if (it.exists()) listOf(Item(PREFIX + "epub/" + it.name, it)) else emptyList() } else emptyList()
  }
  fun size(l: List<Item>) = l.sumOf { it.file.length() }
  fun text(n: Long) = if (n >= 1L shl 30) "%.1f GB".format(n / 1073741824.0) else if (n >= 1 shl 20) "%.1f MB".format(n / 1048576.0) else "${maxOf(n / 1024, 1)} KB"
  fun needSpace(n: Long) { val v = Paths.root.usableSpace; if (v > 0 && n + 50_000_000 > v) throw AppError("空間不足：需要 ${text(n)}，剩下 ${text(v)}") }

  /** 已經壓縮過的不再壓，快很多 */
  private val packed = setOf("epub", "pdf", "zip", "jpg", "jpeg", "png", "webp", "gif", "mp3", "m4a")
  fun add(l: List<Item>, z: ZipOutputStream, tell: (Int) -> Unit) {
    val b = ByteArray(1 shl 18)
    for (i in l) {
      z.setLevel(if (i.file.extension.lowercase() in packed) Deflater.NO_COMPRESSION else Deflater.DEFAULT_COMPRESSION)
      z.putNextEntry(ZipEntry(i.path))
      i.file.inputStream().use { s -> while (true) { val n = s.read(b); if (n < 0) break; z.write(b, 0, n); tell(n) } }
      z.closeEntry()
    }
  }
  /** 已經有的檔案不動；寫完才改成正式檔名，中斷不會留下半個檔案。回傳補回幾個檔案 */
  fun install(f: File, tell: (Double) -> Unit = {}): Int = ZipFile(f).use { z ->
    val todo = z.entries().asSequence().filter { !it.isDirectory }.mapNotNull { e -> place(e.name)?.takeIf { !it.exists() }?.let { e to it } }.toList()
    val total = todo.sumOf { maxOf(it.first.size, 0) }
    needSpace(total)
    var got = 0L
    val b = ByteArray(1 shl 18)
    for ((e, to) in todo) to.writeSafely { t ->
      z.getInputStream(e).use { s -> t.outputStream().use { o -> while (true) { val n = s.read(b); if (n < 0) break; o.write(b, 0, n); got += n; if (total > 0) tell(got.toDouble() / total) } } }
    }
    todo.size
  }
}
