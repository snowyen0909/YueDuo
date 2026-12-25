package com.yueduo.reader.core

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File


/** TXT 目錄規則（相容 Legado 的 txtTocRule）：用正則找出章節標題來拆章 */
data class TocRule(val name: String, val rule: String, val replacement: String = "", val example: String = "", val enabled: Boolean = true) {
  val regex: Regex? get() = if (rule.isBlank()) null else Rx.make(rule, RegexOption.MULTILINE)

  fun titles(text: String): List<Pair<IntRange, String>> = (regex?.findAll(text) ?: emptySequence()).mapNotNull { m ->
    val t = m.value.trim()
    if (t.isEmpty()) null else m.range to if (replacement.isEmpty()) t else replacement.replace(Regex("\\$(\\d)")) { d -> m.groupValues.getOrElse(d.groupValues[1].toInt()) { "" } }.trim()
  }.toList()
}

object TocRules {
  private val builtin = TocRule("內建（繁簡通用）",
    "^[ \\t　]*(?:第[0-9０-９零〇一二两兩三四五六七八九十百千万萬]+[章节節回卷集部篇話话幕][^\\n]{0,30}|(?:chapter|Chapter|CHAPTER)\\s*\\d+[^\\n]{0,30}|(?:序章|序言|序|楔子|引子|前言|尾声|尾聲|后记|後記|終章|终章|番外)[^\\n]{0,24})[ \\t　]*$",
    example = "第一章 起點\n第十二回　終局\nChapter 3 Home")
  val all: List<TocRule> by lazy {
    val t = runCatching { Res.open("txt_toc_rules.json").bufferedReader().readText() }.getOrDefault("[]")
    listOf(builtin) + Json.parse(t).asList().map { it.asMap() }.filter { it["rule"] != null }.map {
      TocRule(Json.text(it["name"]), Json.text(it["rule"]), Json.text(it["replacement"]), Json.text(it["example"]), it["enable"] as? Boolean ?: true)
    }
  }
  /** 在書的前段找到最多標題的那條（至少 2 個） */
  fun pick(text: String): TocRule? {
    val s = text.take(300_000)
    return all.filter { it.enabled }.map { it to (it.regex?.findAll(s)?.count() ?: 0) }.filter { it.second > 1 }.maxByOrNull { it.second }?.first
  }
}

/** 匯入本機書：拆好章節存進書的資料夾，存法與 iOS 版相同 */
object LocalBook {
  val extensions = listOf("txt", "epub")

  class Parsed(val name: String, val author: String, val chapters: MutableList<Pair<String, String>> = mutableListOf())

  /** 檔名裡的書名與作者 */
  fun names(file: String): Pair<String, String> {
    val base = file.substringAfterLast('/').let { f -> f.lastIndexOf('.').let { if (it > 0) f.substring(0, it) else f } }
    val author = Regex("作者\\s*[:：]?\\s*([^\\s\\]】)）]+)").find(base)?.groupValues?.get(1) ?: ""
    val n = Regex("《(.+?)》").find(base)?.groupValues?.get(1) ?: base.replace(Regex("[（(\\[【].*?[)）\\]】]"), "").split(Regex("\\s*作者"))[0].trim()
    return (n.ifEmpty { base }) to author
  }

  fun import(f: File, file: String): Book = if (file.lowercase().endsWith(".epub")) epub(f, file) else txt(f, file)

  private fun txt(f: File, file: String): Book {
    val d = f.readBytes()
    val t = Charsets2.decode(d).replace("\r\n", "\n").replace('\r', '\n')
    val (n, a) = names(file)
    val p = split(t, n, a)
    if (p.chapters.isEmpty()) throw AppError("讀不到內容")
    // 編號算法與 iOS 版相同：同一個檔案在兩邊是同一本書
    val b = Book(name = p.name, author = p.author, origin = "local", originName = "本機 TXT", bookUrl = "local://" + "$file|${d.size}|${p.name}".md5 + "/" + file)
    File(ChapterStore.dir(b), "source.txt").writeSafely(t)
    return write(b, p.chapters)
  }

  private fun write(b: Book, l: List<Pair<String, String>>): Book {
    val dir = ChapterStore.dir(b)
    val toc = l.mapIndexed { i, c -> Chapter(c.first, "${b.bookUrl}#$i", i) }
    toc.forEachIndexed { i, c -> File(dir, c.url.md5 + ".txt").writeText(l[i].second) }
    ChapterStore.saveToc(b, toc)
    return b.copy(totalChapters = toc.size, lastChapter = toc.lastOrNull()?.title ?: "")
  }

  private fun epub(f: File, file: String): Book {
    val tmp = File(Paths.dir("epub"), "${System.nanoTime()}.tmp")
    try {
      f.copyTo(tmp, true)
      val i = Epub(tmp).use { it.index() }
      val name = i.title.ifEmpty { file.substringBeforeLast('.') }
      var b = Book(name = name, author = i.author, intro = i.intro, origin = "local", originName = "本機 EPUB", bookUrl = "local://" + "$file|${f.length()}|$name".md5 + "/" + file,
        totalChapters = i.chapters.size, lastChapter = i.chapters.last().title)
      val dst = ChapterStore.epubFile(b)
      dst.delete()
      if (!tmp.renameTo(dst)) throw AppError("寫不進檔案")
      ChapterStore.saveToc(b, i.chapters)
      i.cover?.let {
        File(ChapterStore.dir(b), "cover").writeBytes(it)
        b = b.copy(coverUrl = "cover:local")
      }
      return b
    } finally { tmp.delete() }
  }

  /** 依目錄規則拆章；沒指定就自動挑，找不到標題就每 6000 字一段 */
  fun split(t: String, name: String, author: String, rule: TocRule? = null): Parsed {
    val p = Parsed(name, author.ifEmpty { Regex("作\\s*者\\s*[:：]\\s*([^\\s\\n]{1,20})").find(t.take(3000))?.groupValues?.get(1) ?: "" })
    val l = ((rule ?: TocRules.pick(t))?.titles(t) ?: emptyList()).filter { t.substring(it.first).trim().length <= 60 }
    if (l.size >= if (rule == null) 2 else 1) {
      val pre = t.substring(0, l[0].first.first).trim()
      if (pre.length > 30) p.chapters += "前言" to pre
      l.forEachIndexed { i, (r, title) ->
        val body = t.substring(r.last + 1, maxOf(l.getOrNull(i + 1)?.first?.first ?: t.length, r.last + 1)).trim()
        if (body.isNotEmpty() || i == l.size - 1) p.chapters += title to body  // 卷名之類的空章略過
      }
    } else {
      var s = 0
      while (s < t.length) {
        var e = minOf(s + 6000, t.length)
        if (e < t.length) {
          val nl = t.indexOf('\n', e)
          e = if (nl >= 0 && nl - e < 1500) nl else if (t[e].isLowSurrogate()) e + 1 else e
        }
        val body = t.substring(s, e).trim()
        if (body.isNotEmpty()) p.chapters += "第 ${p.chapters.size + 1} 段" to body
        s = e
      }
    }
    return p
  }

  /** 換一條目錄規則重新拆章（null 自動挑） */
  fun resplit(b: Book, rule: TocRule?): Book {
    val src = File(ChapterStore.dir(b), "source.txt")
    if (!src.exists()) throw AppError("找不到原始檔，請重新匯入")
    val p = split(src.readText(), b.name, b.author, rule)
    if (p.chapters.isEmpty()) throw AppError("讀不到內容")
    ChapterStore.loadToc(b)?.forEach { File(ChapterStore.dir(b), it.url.md5 + ".txt").delete() }
    return write(b, p.chapters)
  }
}

/** 章節內容：記憶體 → 磁碟。可在任何執行緒呼叫 */
object ChapterStore {
  private val memory = object : LinkedHashMap<String, List<Block>>(64, 0.75f, true) {
    override fun removeEldestEntry(e: MutableMap.MutableEntry<String, List<Block>>) = size > 40
  }
  private var open: Pair<String, Epub>? = null

  fun dir(b: Book) = Paths.dir("books/${b.id.md5}")
  fun epubFile(b: Book) = File(Paths.dir("epub"), b.bookUrl.md5 + ".epub")
  /** 本機書的檔案不在了，要重新匯入 */
  fun missing(b: Book): Boolean = b.isLocal && if (b.isEpub) !epubFile(b).exists() else loadToc(b)?.firstOrNull()?.let { File(dir(b), it.url.md5 + ".txt").exists() } != true

  @Synchronized fun epub(b: Book): Epub {
    open?.let { if (it.first == b.id) return it.second }
    runCatching { open?.second?.close() }
    return Epub(epubFile(b)).also { open = b.id to it }
  }
  @Synchronized fun drop(b: Book) {
    synchronized(memory) { memory.keys.removeAll { it.startsWith(b.id + "|") } }
    if (open?.first == b.id) { runCatching { open?.second?.close() }; open = null }
  }

  /** 本機書的一章 */
  fun content(b: Book, c: Chapter): List<Block> {
    val k = "${b.id}|${c.url}"
    synchronized(memory) { memory[k] }?.let { return it }
    val v = if (b.isEpub) epub(b).content(c.url).first else {
      val f = File(dir(b), c.url.md5 + ".txt")
      if (!f.exists()) throw AppError("本機書籍的這一章不見了，請重新匯入")
      // 本機檔保留空行與縮排，位置才對得上 iOS 版
      f.readText().split('\n').map { Block.Text(it) }
    }
    synchronized(memory) { memory[k] = v }
    return v
  }

  // MARK: 網路書

  private val single = Single<List<Block>>()
  /** 部分 JS 規則將 API 錯誤當成一小段正文傳回。只辨認明確的單行提示 */
  fun notice(t: String): String? {
    val l = t.trim()
    if (l.length > 700 || '\n' in l) return null
    return l.takeIf { listOf("❌ 正文获取失败", "❌ 正文獲取失敗", "❌ 本章内容为空", "❌ 被站点反爬校验拦截", "🔒 本章需要登录", "🔒 本章为付费", "⚠ 登录续期时网络异常", "✅ 登录已续期").any(l::startsWith) }
  }
  private fun file(b: Book, c: Chapter) = File(dir(b), c.url.md5 + ".txt")
  /** 記憶體 → 磁碟 → 網路；同一章同時只抓一次 */
  suspend fun load(b: Book, s: BookSource?, chapters: List<Chapter>, i: Int, w: ScriptWorker): List<Block> {
    val c = chapters[i]
    if (b.isLocal) return content(b, c)
    val k = "${b.id}|${c.url}"
    synchronized(memory) { memory[k] }?.let { return it }
    return single.run(k) {
      val f = file(b, c)
      val old = if (f.exists()) f.readText() else ""
      val t = if (old.isNotEmpty() && notice(old) == null) old else {
        val t0 = System.nanoTime()
        val n = if (Aidoku.isAidoku(b.origin)) Aidoku.content(b, c) else if (b.origin == WebReader.ORIGIN) WebReader.chapterText(c) else WebBook(s ?: throw AppError("找不到這本書的書源"), w).content(c, b, chapters.getOrNull(i + 1)?.url)
        Perf.since("下載一章", t0)
        notice(n)?.let { throw AppError(it) }
        if (n.isBlank()) throw AppError("這一章沒有內容")
        if ('\n' !in n && !Aidoku.isAidoku(b.origin) && n.has("^(https?|data):\\S+$")) throw AppError("這一章是有聲或影片，不是文字")
        f.writeSafely(n)
        n
      }
      blocks(t).also { synchronized(memory) { memory[k] = it } }
    }
  }
  private val pictures = Single<List<ImageRef>>()
  /** 漫畫的一話；書源給的其實是文字時回傳 null */
  suspend fun manga(b: Book, s: BookSource?, chapters: List<Chapter>, i: Int, w: ScriptWorker): List<ImageRef>? {
    val c = chapters[i]
    if (b.isEpub) return withContext(Dispatchers.IO) { epub(b).content(c.url).first.filterIsInstance<Block.Image>().map { ImageRef("epubfile:" + it.name) } }.ifEmpty { null }
    return pictures.run("${b.id}|${c.url}") {
      val f = file(b, c)
      val old = if (f.exists()) f.readText() else ""
      parse(old.ifEmpty {
        val t0 = System.nanoTime()
        val t = if (Aidoku.isAidoku(b.origin)) Aidoku.content(b, c) else WebBook(s ?: throw AppError("找不到這本書的書源"), w).images(c, b, chapters.getOrNull(i + 1)?.url).joinToString("\n") { it.line }
        if (t.isEmpty()) throw AppError("這一話沒有圖片")
        Perf.since("漫畫一話的圖片清單", t0)
        f.writeSafely(t)
        t
      })
    }.ifEmpty { null }
  }
  private fun parse(t: String): List<ImageRef> { val l = t.split('\n').filter { it.isNotBlank() }; val r = l.mapNotNull(ImageRef::of); return if (r.size * 2 < l.size) emptyList() else r }
  private fun kept(r: ImageRef, b: Book) = File(dir(b), "img-" + (r.url + (r.process ?: "")).md5)
  suspend fun keep(r: ImageRef, b: Book) { val f = kept(r, b); if (!f.exists() && r.url.startsWith("http")) { val d = Pictures.data(r, b); withContext(Dispatchers.IO) { f.writeSafely { it.writeBytes(d) } } } }
  suspend fun page(r: ImageRef, b: Book): ByteArray = kept(r, b).let { f -> if (f.exists()) withContext(Dispatchers.IO) { f.readBytes() } else Pictures.data(r, b) }

  /** 一行一段；`<img src="…">` 和圖片網址行是圖 */
  fun blocks(t: String): List<Block> = t.split('\n').filter { it.isNotEmpty() }.map { l ->
    if (l.startsWith("<img src=\"") && l.endsWith("\">")) Block.Image(l.substring(10, l.length - 2))
    else if (l.startsWith("http") && ("\t{" in l || l.has("^https?://\\S+\\.(jpe?g|png|webp|gif|avif)(\\?\\S*)?$", true))) Block.Image(l) else Block.Text(l)
  }
  /** 已存章節網址的 md5 */
  fun cached(b: Book): Set<String> = dir(b).list()?.filter { it.endsWith(".txt") }?.map { it.dropLast(4) }?.toSet() ?: emptySet()
  fun forget(b: Book, c: Chapter) { synchronized(memory) { memory.remove("${b.id}|${c.url}") }; if (!b.isLocal) file(b, c).delete() }
  /** 清掉下載的章節（目錄和封面留著） */
  fun clear(b: Book) { if (b.isLocal) return; drop(b); dir(b).listFiles()?.forEach { if (it.name.endsWith(".txt") || it.name.startsWith("img-")) it.delete() } }
  /** 插圖：抓過就存在書的資料夾 */
  suspend fun picture(b: Book, name: String): ByteArray? {
    val r = ImageRef.of(name) ?: return null
    if (r.url.startsWith("bookfile:")) return runCatching { Pictures.data(r, b) }.getOrNull()
    val f = File(dir(b), "img-" + r.url.md5)
    if (f.exists()) return f.readBytes()
    val h = r.headers.ifEmpty { (Aidoku.source(b.origin)?.urls?.firstOrNull() ?: b.origin.takeIf { it.startsWith("http") })?.let { mapOf("Referer" to it) } ?: emptyMap() }
    val d = Http.data(UrlText.full(r.url), headers = mapOf("User-Agent" to Http.userAgent) + h)
    if (d.code >= 400 || Images.size(d.body) == null) return null
    f.writeSafely { it.writeBytes(d.body) }
    return d.body
  }

  fun loadToc(b: Book): List<Chapter>? = runCatching {
    Json.parse(File(dir(b), "toc.json").readText()).asList().map { it.asMap() }.map { Chapter(Json.text(it["title"]), Json.text(it["url"]), (it["index"] as Number).toInt()) }
  }.getOrNull()?.ifEmpty { null }
  fun saveToc(b: Book, l: List<Chapter>) = File(dir(b), "toc.json").writeSafely(toJson(l.map { mapOf("title" to it.title, "url" to it.url, "index" to it.index) }))
  fun remove(b: Book) {
    drop(b)
    dir(b).deleteRecursively()
    if (b.isEpub) epubFile(b).delete()
  }

  /** 正文第一段就是章名時拿掉，回傳拿掉的長度 */
  fun withoutTitle(l: List<Block>, t: String, raw: Boolean): Pair<List<Block>, Int> {
    val f = (l.firstOrNull() as? Block.Text)?.s ?: return l to 0
    fun bare(s: String) = s.filterNot { it.isWhitespace() }
    return if (t.isNotEmpty() && bare(f) == bare(t)) l.drop(1) to f.length + (if (raw) 1 else 3) else l to 0
  }
}
