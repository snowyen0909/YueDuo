package com.yueduo.reader.core

import kotlinx.coroutines.*
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.security.MessageDigest
import java.util.Base64
import java.util.Locale
import java.util.zip.ZipEntry
import java.util.zip.ZipInputStream
import java.util.zip.ZipOutputStream

/** 已安裝的 Aidoku 書源；欄位與 iOS 版相同 */
data class AidokuSource(val id: String, val name: String, val version: Int = 0, val languages: List<String> = emptyList(), val urls: List<String> = emptyList(),
  /** 0 一般 1 含暗示 2 成人 */ val contentRating: Int = 0, val enabled: Boolean = true, /** 章節是文字 */ val novel: Boolean = false) {
  val origin get() = Aidoku.PREFIX + id
  val dir get() = Paths.dir("aidoku/$id")
  val icon get() = File(Paths.root, "aidoku/$id/icon.png")
  fun json() = mapOf("id" to id, "name" to name, "version" to version, "languages" to languages, "urls" to urls, "contentRating" to contentRating, "enabled" to enabled, "novel" to novel)
  companion object {
    fun of(j: Map<String, Any?>): AidokuSource {
      fun l(k: String) = j[k].asList().map { Json.text(it) }
      fun n(k: String) = (j[k] as? Number)?.toInt() ?: 0
      val id = Json.text(j["id"])
      val name = Json.text(j["name"]).ifEmpty { id }
      val s = "$id $name".lowercase()
      return AidokuSource(id, name, n("version"), l("languages").ifEmpty { listOfNotNull(j["lang"]?.let { Json.text(it) }) }, listOfNotNull(j["url"]?.let { Json.text(it) }) + l("urls"), n("contentRating"), j["enabled"] as? Boolean ?: true,
        j["novel"] as? Boolean ?: listOf("novel", "ranobe", "wenku", "suduguu", "小说", "小說").any { it in s })
    }
  }
}

/** 書源清單裡的一個書源 */
data class AidokuRepoItem(val id: String, val name: String, val version: Int, val languages: List<String>, val contentRating: Int, val icon: String, val download: String)
class AidokuRepo(val url: String, val name: String, val items: List<AidokuRepoItem>)

/** 搜尋的篩選項目（filters.json） */
class AidokuFilter(val id: String, val type: String, val title: String, val options: List<String>, val ids: List<String>, val index: Int = 0, val ascending: Boolean = false) { fun value(i: Int) = ids.getOrNull(i) ?: options[i] }

/** Aidoku 書源的安裝、設定，以及轉成 App 的書與章節 */
object Aidoku {
  const val PREFIX = "aidoku:"
  fun isAidoku(origin: String) = origin.startsWith(PREFIX)
  private val parts = listOf("main.wasm", "source.json", "filters.json", "settings.json", "icon.png")
  private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
  private val runtimes = HashMap<String, Deferred<AidokuRuntime>>()
  private var list: List<AidokuSource>? = null
  /** 清單有變就通知畫面 */
  var onChange: () -> Unit = {}

  // MARK: 清單

  val installed: List<AidokuSource> @Synchronized get() = list ?: KvStore.get("aidoku.installed")?.let(Json::parse).asList().map { AidokuSource.of(it.asMap()) }.also { list = it }
  @Synchronized private fun put(l: List<AidokuSource>) { list = l; KvStore.put("aidoku.installed", Json.string(l.map { it.json() })) }
  fun source(origin: String) = if (isAidoku(origin)) installed.firstOrNull { it.origin == origin } else null
  fun set(id: String, f: (AidokuSource) -> AidokuSource) { put(installed.map { if (it.id == id) f(it) else it }); onChange() }

  /** 沒有預設清單，由使用者自己加 */
  var repos: List<String>
    get() = KvStore.get("aidoku.repos")?.let(Json::parse).asList().map { Json.text(it) }
    set(v) { KvStore.put("aidoku.repos", Json.string(v)); onChange() }

  suspend fun repo(url: String): AidokuRepo {
    var u = url.trim()
    if (!u.endsWith(".json")) u += (if (u.endsWith("/")) "" else "/") + "index.min.json"
    val r = Http.data(UrlText.full(u), headers = mapOf("User-Agent" to Http.userAgent))
    if (r.code != 200) throw AppError("讀取書源清單失敗（HTTP ${r.code}）")
    return parseRepo(r.body, u) ?: throw AppError("這不是新版 Aidoku 的書源清單")
  }
  fun parseRepo(d: ByteArray, u: String): AidokuRepo? {
    val j = Json.parse(String(d)).asMap()
    val items = (j["sources"] as? List<*> ?: return null).map { it.asMap() }.mapNotNull { m ->
      val dl = Json.text(m["downloadURL"])
      if (dl.isEmpty()) return@mapNotNull null  // 舊版格式
      val icon = Json.text(m["iconURL"])
      val s = AidokuSource.of(m)
      AidokuRepoItem(s.id, s.name, s.version, s.languages, s.contentRating, if (icon.isEmpty()) "" else UrlText.absolute(u, icon), UrlText.absolute(u, dl))
    }
    return AidokuRepo(u, Json.text(j["name"]).ifEmpty { u }, items)
  }

  // MARK: 安裝

  suspend fun install(url: String): AidokuSource {
    val r = Http.data(UrlText.full(url), headers = mapOf("User-Agent" to Http.userAgent), seconds = 60)
    if (r.code != 200) throw AppError("下載失敗（HTTP ${r.code}）")
    return withContext(Dispatchers.IO) { install(r.body) }
  }
  /** .aix 是 zip，內含 Payload/main.wasm、source.json… */
  fun install(aix: ByteArray): AidokuSource {
    val files = HashMap<String, ByteArray>()
    runCatching { ZipInputStream(ByteArrayInputStream(aix)).use { z -> while (true) { val e = z.nextEntry ?: break; val n = parts.firstOrNull { e.name == "Payload/$it" || e.name.endsWith("/Payload/$it") } ?: continue; files[n] = z.readBytes() } } }
    val wasm = files["main.wasm"]
    val info = files["source.json"]?.let { Json.parse(String(it)) }.asMap()
    if (wasm == null || info.isEmpty()) throw AppError("這不是 Aidoku 書源檔")
    val m = AidokuRuntime.parse(wasm)
    if (m.imports.any { it.startsWith("aidoku.") } || "get_search_manga_list" !in m.exports) throw AppError("這是舊版（Aidoku 0.6 以前）的書源，只支援新版")
    val s = AidokuSource.of((info["info"] ?: info).asMap())
    if (s.id.isEmpty() || '/' in s.id || '\\' in s.id || ".." in s.id) throw AppError("書源 ID 不正確")
    s.dir.deleteRecursively()
    val dir = s.dir
    for ((n, d) in files) File(dir, n).writeSafely { it.writeBytes(d) }
    drop(s.id)
    val old = installed.firstOrNull { it.id == s.id }
    put(if (old == null) installed + s else installed.map { if (it.id == s.id) s.copy(enabled = old.enabled, novel = s.novel || old.novel) else it })
    onChange()
    return s
  }
  private fun drop(id: String) { val r = synchronized(runtimes) { runtimes.remove(id) } ?: return; scope.launch { runCatching { r.await().close() } } }
  fun uninstall(s: AidokuSource) { put(installed.filter { it.id != s.id }); drop(s.id); s.dir.deleteRecursively(); onChange() }

  // MARK: 備份

  fun backup(): Map<String, Any?> {
    val files = LinkedHashMap<String, String>()
    for (s in installed) {
      val o = ByteArrayOutputStream()
      ZipOutputStream(o).use { z -> for (n in parts) { val f = File(s.dir, n); if (f.exists()) { z.putNextEntry(ZipEntry("Payload/$n")); z.write(f.readBytes()); z.closeEntry() } } }
      files[s.id] = Base64.getEncoder().encodeToString(o.toByteArray())
    }
    return mapOf("repos" to repos, "installed" to installed.map { it.json() }, "files" to files, "settings" to KvStore.all("aidoku.").filterKeys { it != "aidoku.installed" && it != "aidoku.repos" })
  }
  /** 補上沒有的清單和書源，版本較新的才覆蓋；設定只補這裡沒有的 */
  fun restore(j: Map<String, Any?>): Int {
    val have = repos
    val more = j["repos"].asList().map { Json.text(it) }.filter { it !in have }
    if (more.isNotEmpty()) repos = have + more
    val meta = j["installed"].asList().map { AidokuSource.of(it.asMap()) }.associateBy { it.id }
    var n = 0
    for ((id, v) in j["files"].asMap().toSortedMap()) {
      if ((installed.firstOrNull { it.id == id }?.version ?: -1) >= (meta[id]?.version ?: 0)) continue
      try { install(Bytes.base64(Json.text(v))); meta[id]?.let { m -> set(id) { it.copy(enabled = m.enabled, novel = m.novel) } }; n++ } catch (e: Exception) { Log.add("還原 Aidoku 書源 $id 失敗：${e.say}") }
    }
    for ((k, v) in j["settings"].asMap()) if (k.startsWith("aidoku.") && KvStore.get(k) == null) KvStore.put(k, Json.text(v))
    return n
  }

  // MARK: 執行

  suspend fun runtime(id: String): AidokuRuntime {
    val d = synchronized(runtimes) { runtimes[id]?.takeIf { !it.isCompleted || it.getCompletionExceptionOrNull() == null } ?: scope.async { open(id) }.also { runtimes[id] = it } }
    return d.await()
  }
  private fun file(s: AidokuSource, n: String): Any? = runCatching { Json.parse(File(s.dir, n).readText()) }.getOrNull()
  private fun config(s: AidokuSource) = file(s, "source.json").asMap()["config"].asMap()

  private suspend fun open(id: String): AidokuRuntime {
    val s = installed.firstOrNull { it.id == id } ?: throw AppError("沒有安裝 Aidoku 書源 $id")
    val wasm = runCatching { File(s.dir, "main.wasm").readBytes() }.getOrNull() ?: throw AppError("「${s.name}」的檔案不見了，請重新安裝")
    val t0 = System.nanoTime()
    val set = AidokuSettings(id)
    val c = config(s)
    if (s.languages.size > 1) {
      val mine = Locale.getDefault().language
      val hit = s.languages.filter { it.substringBefore('-') == mine }
      if (Json.text(c["languageSelectType"]) == "single") set.setDefault("language", (hit + s.languages).first()) else set.setDefault("languages", hit.ifEmpty { listOf(s.languages[0]) })
    }
    if (c["allowsBaseUrlSelect"] == true && s.urls.size > 1) set.setDefault("url", s.urls[0])
    set.register(file(s, "settings.json").asList())
    return try { AidokuRuntime.open(id, wasm, set) } catch (e: NativeError) { Log.add("[$id] 打不開：${e.say}"); throw AppError("「${s.name}」打不開，可能不支援這個版本") }.also { Perf.since("Aidoku 開啟書源", t0) }
  }

  /** 設定項目（攤平成一層，加上語言與網址） */
  fun settings(s: AidokuSource): List<Map<String, Any?>> {
    val out = ArrayList<Map<String, Any?>>()
    val c = config(s)
    if (s.languages.size > 1) { val one = Json.text(c["languageSelectType"]) == "single"; out += mapOf("type" to if (one) "select" else "multi-select", "key" to if (one) "language" else "languages", "title" to "語言", "values" to s.languages) }
    if (c["allowsBaseUrlSelect"] == true && s.urls.size > 1) out += mapOf("type" to "select", "key" to "url", "title" to "網站網址", "values" to s.urls)
    fun add(l: List<Any?>) {
      for (i in l.map { it.asMap() }) if (Json.text(i["type"]) in setOf("group", "page")) {
        filled(i["title"])?.let { out += mapOf("type" to "header", "title" to it) }
        add(i["items"].asList())
        filled(i["footer"])?.let { out += mapOf("type" to "footer", "title" to it) }
      } else out += i
    }
    add(file(s, "settings.json").asList())
    return out
  }

  fun filters(s: AidokuSource): List<AidokuFilter> = file(s, "filters.json").asList().map { it.asMap() }.mapNotNull { m ->
    val t = Json.text(m["type"])
    val title = Json.text(m["title"] ?: m["name"])
    val id = Json.text(m["id"])
    if (t !in setOf("select", "sort", "check", "multi-select", "genre", "text") || (id + title).isEmpty()) return@mapNotNull null
    val o = m["options"].asList().map { Json.text(it) }
    val ids = m["ids"].asList().map { Json.text(it) }
    if (t in setOf("select", "sort", "multi-select", "genre") && o.isEmpty()) return@mapNotNull null
    val d = m["default"]
    val at = if (t == "sort") (d.asMap()["index"] as? Number)?.toInt() ?: 0 else if (t == "select" && d != null) Json.text(d).let { v -> ids.indexOf(v).takeIf { it >= 0 } ?: maxOf(o.indexOf(v), 0) } else 0
    AidokuFilter(id.ifEmpty { title }, if (t == "genre") "multi-select" else t, title.ifEmpty { id }, o, ids, at, d.asMap()["ascending"] as? Boolean ?: false)
  }
  suspend fun listings(s: AidokuSource): List<AListing> {
    val own = file(s, "source.json").asMap()["listings"].asList().map { it.asMap() }.map { AListing(Json.text(it["id"]), Json.text(it["name"] ?: it["id"]), (it["kind"] as? Number)?.toInt() ?: 0) }
    val rt = runtime(s.id)
    val more = if (rt.has("get_listings")) try { rt.listings() } catch (e: CancellationException) { throw e } catch (_: Exception) { emptyList() } else emptyList()
    return (own + more).distinctBy { it.id }
  }

  // MARK: 轉成 App 的書

  private const val SAFE = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()"
  private fun encode(s: String) = buildString { for (b in s.toByteArray()) { val c = (b.toInt() and 255).toChar(); if (c in SAFE) append(c) else append("%%%02X".format(b.toInt() and 255)) } }
  /** 編碼方式與 iOS 版相同，兩邊才會是同一本書 */
  fun bookUrl(id: String, key: String) = "aidoku://$id/" + encode(key)
  fun key(b: Book) = UrlText.decode(b.bookUrl.drop(9).substringAfter('/'))

  fun book(s: AidokuSource, m: AManga, old: Book? = null): Book {
    val o = old ?: Book(bookUrl = bookUrl(s.id, m.key), origin = s.origin, originName = s.name, type = if (s.novel) 0 else 2)
    fun keep(k: String, a: String, v: String) = if (v.isEmpty() || k in o.customFields) a else v
    val st = mapOf(1 to "連載中", 2 to "已完結", 3 to "已停止", 4 to "休刊中")[m.status]
    return o.copy(name = keep("name", o.name, m.title), author = keep("author", o.author, ((m.authors ?: emptyList()) + (m.artists ?: emptyList())).filter { it.isNotBlank() }.distinct().joinToString("、")), coverUrl = keep("coverUrl", o.coverUrl, m.cover ?: ""),
      intro = keep("intro", o.intro, (m.description ?: "").trim()), kind = keep("kind", o.kind, (listOfNotNull(st) + (m.tags ?: emptyList())).joinToString(",")), tocUrl = Json.string(m.json()))
  }
  /** 首頁一個區塊裡的書 */
  fun books(s: AidokuSource, h: AHomeSection): List<Book> = h.mangas.map { book(s, it) } + h.latest.map { (m, c) -> book(s, m).let { if (c.title.isNullOrEmpty()) it else it.copy(lastChapter = c.title) } } +
    h.links.mapNotNull { l -> l.manga?.let { m -> book(s, m).let { b -> b.copy(name = b.name.ifEmpty { l.title }, coverUrl = b.coverUrl.ifEmpty { l.image ?: "" }) } } }
  fun manga(b: Book): AManga = (Json.parse(b.tocUrl) as? Map<*, *>)?.let { AManga.of(it.asMap()) } ?: AManga(key(b), b.name, b.coverUrl.ifEmpty { null })
  fun chapter(c: Chapter): AChapter = (if (c.url.startsWith("aidoku-ch:")) Json.parse(c.url.drop(10)) as? Map<*, *> else null)?.let { AChapter.of(it.asMap()) } ?: AChapter(c.url, c.title)
  private fun need(b: Book) = source(b.origin) ?: throw AppError("沒有安裝這個 Aidoku 書源：${b.originName}")

  /** 搜尋頁用：繁簡都試 */
  suspend fun find(s: AidokuSource, q: String, page: Int = 1) = SearchForms.run(q, "", s.origin, page) { search(s, it, page).first }
  suspend fun search(s: AidokuSource, q: String, page: Int = 1, filters: List<AFilter> = emptyList()): Pair<List<Book>, Boolean> = runtime(s.id).search(q, page, filters).let { (l, m) -> l.map { book(s, it) } to m }
  suspend fun list(s: AidokuSource, l: AListing, page: Int): Pair<List<Book>, Boolean> = runtime(s.id).list(l, page).let { (r, m) -> r.map { book(s, it) } to m }

  /** 更新詳情並取得目錄（Aidoku 新的在前，這裡反過來） */
  suspend fun toc(b: Book): Pair<Book, List<Chapter>> {
    val s = need(b)
    val m = runtime(s.id).update(manga(b))
    val l = (m.chapters ?: emptyList()).reversed().mapIndexed { i, c -> Chapter(c.displayTitle, "aidoku-ch:" + Json.string(c.json()), i) }
    return book(s, m, b).let { it.copy(totalChapters = l.size, lastChapter = l.lastOrNull()?.title ?: it.lastChapter) } to l
  }

  /** 章節內容：漫畫是一行一張圖（ImageRef），小說是正文 */
  suspend fun content(b: Book, c: Chapter): String {
    val s = need(b)
    val rt = runtime(s.id)
    val pages = rt.pages(manga(b), chapter(c))
    val text = pages.any { it is APage.Text }
    val process = rt.has("process_page_image")
    val zips = HashMap<String, Map<String, ByteArray>>()
    fun save(d: ByteArray): ImageRef { val n = "img-" + Bytes.hex(MessageDigest.getInstance("MD5").digest(d)) + ".jpg"; File(ChapterStore.dir(b), n).writeSafely { it.writeBytes(d) }; return ImageRef("bookfile:$n") }
    val out = ArrayList<String>()
    for (p in pages) {
      val r = when (p) {
        is APage.Text -> { out += markdown(p.text); continue }
        is APage.Url -> { val (u, h) = rt.imageRequest(p.url, p.context); ImageRef(u, h, if (process) p.context?.let { Json.string(it) } ?: "null" else null) }
        is APage.Data -> save(p.data)
        is APage.Zip -> save((zips[p.url] ?: unzip(Http.data(UrlText.full(p.url), headers = mapOf("User-Agent" to Http.userAgent), seconds = 60).body).also { zips[p.url] = it })[p.path] ?: continue)
        is APage.Raw -> continue
      }
      out += if (text) "<img src=\"${r.line}\">" else r.line
    }
    if (out.isEmpty()) throw AppError(if (pages.isEmpty()) "這一話是空的，可能要登入或付費" else "這一話沒有可顯示的內容")
    if (text && !s.novel) set(s.id) { it.copy(novel = true) }
    return out.joinToString("\n")
  }
  private fun unzip(d: ByteArray): Map<String, ByteArray> = ZipInputStream(ByteArrayInputStream(d)).use { z -> buildMap { while (true) { val e = z.nextEntry ?: break; if (!e.isDirectory) put(e.name, z.readBytes()) } } }

  /** 書源送來的 Markdown → 一段一行，圖片獨立一行 */
  fun markdown(md: String): String {
    val s = md.replace("\r\n", "\n").sub("<br\\s*/?>", true) { "\n" }
      .sub("!\\[[^\\]]*\\]\\(\\s*<?([^)\\s>]+)>?(?:\\s+\"[^\"]*\")?\\s*\\)") { "\n<img src=\"${it[1]}\">\n" }
      .sub("<img[^>]*\\ssrc=\"([^\"]+)\"[^>]*>", true) { "\n<img src=\"${it[1]}\">\n" }
    val out = ArrayList<String>()
    for (raw in s.split('\n')) {
      var l = raw.trim()
      if (l.isEmpty() || l.has("^([-*_]\\s*){3,}$")) continue
      if (l.startsWith("<img src=\"")) { out += l; continue }
      // 跳脫字元先換成暫存符號，免得被當成粗體
      val esc = ArrayList<String>()
      l = l.sub("\\\\([\\\\`*_{}\\[\\]()#+\\-.!>])") { esc += it[1]!!; "\uE000${esc.size - 1}\uE001" }
      l = l.cut("^#{1,6}\\s+").cut("^>\\s?").sub("\\[([^\\]]*)\\]\\([^)]*\\)") { it[1]!! }.sub("(\\*\\*|__)(.+?)\\1") { it[2]!! }.sub("(?<![\\w*])\\*(?!\\s)(.+?)(?<!\\s)\\*(?![\\w*])") { it[1]!! }
        .cut("</?[a-zA-Z][^>]*>").sub("\uE000(\\d+)\uE001") { esc[it[1]!!.toInt()] }
      for ((a, b) in listOf("&nbsp;" to " ", "&lt;" to "<", "&gt;" to ">", "&quot;" to "\"", "&amp;" to "&")) l = l.replace(a, b)
      l.trim().let { if (it.isNotEmpty()) out += it }
    }
    return out.joinToString("\n")
  }

  /** 封面：先直接抓，不行再問書源要帶什麼標頭 */
  suspend fun cover(b: Book): ByteArray? {
    val s = source(b.origin) ?: return null
    suspend fun get(u: String, h: Map<String, String>): ByteArray? = try { Http.data(UrlText.full(u), headers = mapOf("User-Agent" to (VerifiedHosts.ua(u) ?: Http.userAgent)) + h).takeIf { it.code < 400 && Images.size(it.body) != null }?.body } catch (e: CancellationException) { throw e } catch (_: Exception) { null }
    get(b.coverUrl, s.urls.firstOrNull()?.let { mapOf("Referer" to it) } ?: emptyMap())?.let { return it }
    return try { val rt = runtime(s.id); if (!rt.has("get_image_request")) null else rt.imageRequest(b.coverUrl, null).let { (u, h) -> get(u, h) } } catch (e: CancellationException) { throw e } catch (_: Exception) { null }
  }

  // MARK: 登入

  /** null 還沒登入；沒有帳號名稱時是空字串 */
  fun loginName(s: AidokuSource, i: Map<String, Any?>): String? {
    val set = AidokuSettings(s.id)
    val k = Json.text(i["key"])
    if (Json.text(i["method"]) == "basic") return (set.get("$k.username") as? String)?.ifEmpty { null }
    if ((set.get("$k.keys") as? List<*>)?.isNotEmpty() == true) return ""
    val v = set.get(k)
    if (v == true || (v as? String)?.isNotEmpty() == true) return ""
    return if (i["localStorageKeys"].asList().any { set.get("$k.ls.${Json.text(it)}") != null }) "" else null
  }
  suspend fun basicLogin(s: AidokuSource, i: Map<String, Any?>, user: String, pass: String): Boolean {
    val rt = runtime(s.id)
    val k = Json.text(i["key"])
    if (rt.has("handle_basic_login") && !rt.basicLogin(k, user, pass)) return false
    rt.settings.set("$k.username", user)
    rt.settings.set("$k.password", pass)
    rt.notify(Json.text(i["notification"]))
    return true
  }
  suspend fun webLogin(s: AidokuSource, i: Map<String, Any?>, cookies: Map<String, String>, local: Map<String, String>): Boolean {
    val rt = runtime(s.id)
    val k = Json.text(i["key"])
    if (!(if (rt.has("handle_web_login")) rt.webLogin(k, cookies) else cookies.isNotEmpty() || local.isNotEmpty())) return false
    val c = cookies.toSortedMap()
    rt.settings.set("$k.keys", c.keys.toList())
    rt.settings.set("$k.values", c.values.toList())
    for ((n, v) in local) rt.settings.set("$k.ls.$n", v)
    rt.settings.set(k, true)
    rt.notify(Json.text(i["notification"]))
    return true
  }
  /** 開登入網頁，等它導回 callbackScheme；有 PKCE 時用授權碼換 token */
  suspend fun oauth(s: AidokuSource, i: Map<String, Any?>, open: suspend (url: String, scheme: String) -> String?): Boolean {
    val rt = runtime(s.id)
    val k = Json.text(i["key"])
    val u = Json.text(i["url"]).ifEmpty { Json.text(rt.settings.get(Json.text(i["urlKey"]))) }
    if (!u.startsWith("http")) throw AppError("書源沒有提供登入網址")
    fun query(x: String) = x.substringBefore('#').substringAfter('?', "").split('&').filter { it.isNotEmpty() }.associate { it.substringBefore('=') to UrlText.decode(it.substringAfter('=', "")) }
    val q = LinkedHashMap(query(u))
    val pkce = i["pkce"] == true
    val b64 = Base64.getUrlEncoder().withoutPadding()
    val verifier = b64.encodeToString(ByteArray(32).also { java.security.SecureRandom().nextBytes(it) })
    if (pkce) {
      rt.settings.set("$k.codeVerifier", verifier)
      q["code_challenge"] = b64.encodeToString(MessageDigest.getInstance("SHA-256").digest(verifier.toByteArray()))
      q["code_challenge_method"] = "S256"
      q["response_type"] = "code"
    }
    fun form(m: Map<String, String>) = m.entries.joinToString("&") { "${it.key}=${encode(it.value)}" }
    val back = open(if (pkce) u.substringBefore('?') + "?" + form(q) else u, Json.text(i["callbackScheme"]).ifEmpty { "aidoku" }) ?: return false
    val token = Json.text(i["tokenUrl"])
    if (pkce && token.isNotEmpty()) {
      val f = linkedMapOf("grant_type" to "authorization_code", "code" to (query(back)["code"] ?: throw AppError("登入網頁沒有回傳授權碼")), "code_verifier" to verifier)
      q["redirect_uri"]?.let { f["redirect_uri"] = it }
      q["client_id"]?.let { f["client_id"] = it }
      val r = Http.data(token, "POST", form(f), mapOf("Content-Type" to "application/x-www-form-urlencoded"))
      if (r.code >= 400) throw AppError("取得登入憑證失敗（HTTP ${r.code}）")
      rt.settings.set(k, String(r.body))
    } else rt.settings.set(k, back)
    rt.notify(Json.text(i["notification"]))
    return true
  }
  suspend fun logout(s: AidokuSource, i: Map<String, Any?>) {
    val set = AidokuSettings(s.id)
    val k = Json.text(i["key"])
    for (x in listOf(".username", ".password", ".keys", ".values", ".codeVerifier", "")) set.set(k + x, null)
    for (l in i["localStorageKeys"].asList()) set.set("$k.ls.${Json.text(l)}", null)
    if (i["clearCookiesOnLogOut"] == true) s.urls.firstOrNull()?.let(CookieStore::remove)
    runtime(s.id).notify(Json.text(i["notification"]))
  }
}
