package com.yueduo.reader

import com.yueduo.reader.browser.AdEngine
import com.yueduo.reader.browser.AdList
import com.yueduo.reader.core.*
import kotlinx.coroutines.*
import okhttp3.*
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import java.io.File

/** Aidoku、備份、WebDAV、瀏覽器：假網站與答案和 iOS 版的測試相同 */
class InteropTest {
  private class Reply(val code: Int, val body: ByteArray, val headers: Map<String, String> = emptyMap())
  private var stub: (Request) -> Reply = { Reply(404, ByteArray(0)) }
  private val seen = java.util.Collections.synchronizedList(ArrayList<Request>())
  private fun html(s: String) = Reply(200, s.toByteArray(), mapOf("Content-Type" to "text/html; charset=utf-8"))
  private fun aix(n: String) = File("../../test/fixtures/aidoku/$n").readBytes()

  private fun fresh() {
    Paths.root = File.createTempFile("yueduo", "").also { it.delete(); it.mkdirs() }
    Backup.forget()
    Prefs.load(); KvStore.load(); CookieStore.load()
  }
  @Before fun setUp() {
    Res.open = { n -> File("../../swift/Core/Resources/$n").inputStream() }
    fresh()
    for (s in Aidoku.installed) Aidoku.uninstall(s)
    Aidoku.repos = emptyList()
    Http.base = Http.base.newBuilder().apply { interceptors().clear() }.addInterceptor(Interceptor { c ->
      seen += c.request()
      val r = stub(c.request())
      Response.Builder().request(c.request()).protocol(Protocol.HTTP_1_1).code(r.code).message("").body(r.body.toResponseBody(null as MediaType?)).apply { r.headers.forEach { (k, v) -> addHeader(k, v) } }.build()
    }).build()
  }

  @Test fun postcard() {
    val w = PostcardWriter().apply { i32(-5); i64(1L shl 40); f32(1.5); string("中文"); option<String>(null) { string(it) }; strings(listOf("a", "b")); int(300); map(mapOf("k" to "v")) }
    PostcardReader(w.data).run { assertEquals(-5, i32()); assertEquals(1L shl 40, i64()); assertEquals(1.5, f32(), 0.0); assertEquals("中文", string()); assertNull(option { string() }); assertEquals(listOf("a", "b"), strings()); assertEquals(300, int()); assertEquals(mapOf("k" to "v"), map()) }
    val c = AChapter("k", "標題", 12.0, 3.5, 99, null, "u", null, null, true)
    val m = AManga("a", "b", tags = listOf("x"), status = 2, chapters = listOf(c))
    assertEquals(m, AManga.read(PostcardReader(PostcardWriter().also(m::write).data)))
    assertEquals("第3.5卷 第12話 標題", c.displayTitle)
    assertEquals(c, AChapter.of(Json.parse(Json.string(c.json())).asMap()))
  }

  @Test fun manga() = runBlocking {
    val search = (1..3).joinToString("") { """<div class="comics-card"><a class="comics-card__poster" href="/comic/manga$it"><amp-img noloading src="https://static.baozimh.com/cover/m$it.jpg?w=285"></amp-img></a><a class="comics-card__info" href="/comic/manga$it"><div class="comics-card__title"><h3>漫畫 $it 號</h3></div></a></div>""" }
    val toc = (1..5).joinToString("") { """<div><a class="comics-chapters__item" href="/user/page_direct?comic_id=manga1&section_slot=0&chapter_slot=${it - 1}"><span>第${it}話 標題$it</span></a></div>""" }
    val manga = """<html><head><meta name="og:image" content="https://static.baozimh.com/cover/m1.jpg?x=1"><meta name="og:novel:book_name" content="測試漫畫"><meta name="og:novel:author" content="作者甲,作者甲, 作者乙"><meta name="og:description" content="《測試漫畫》全集，這是一部測試用的漫畫。"><meta name="og:novel:status" content="連載中"></head><body>
      <div class="tag-list"><span class="tag">連載中</span><span class="tag">日本</span><span class="tag">熱血</span></div><div class="section-title">最新章節</div><div><div class="section-title">章節目錄</div><div class="pure-g" id="chapter-items">$toc</div></div></body></html>"""
    val pages = (1..4).joinToString("") { """<amp-img class="comic-contain__item" data-src="https://s1.bzcdn.net/scomic/manga1/0/$it.jpg"></amp-img>""" }
    stub = { r -> when (r.url.encodedPath) { "/search" -> html(search); "/user/page_direct" -> html(pages); else -> if (r.url.encodedPath.startsWith("/comic/")) html(manga) else Reply(404, ByteArray(0)) } }
    val s = Aidoku.install(aix("zh.baozimanhua-v7.aix"))
    assertEquals("包子漫畫", s.name)
    val (l, _) = Aidoku.search(s, "海賊")
    assertTrue(seen.last().url.toString().startsWith("https://www.webmota.com/search?q="))
    assertEquals(listOf("漫畫 1 號", "漫畫 2 號", "漫畫 3 號"), l.map { it.name })
    assertEquals("https://static.baozimh.com/cover/m1.jpg", l[0].coverUrl)
    assertEquals(2, l[0].type)
    val (b, c) = BookLoader.update(l[0], null, ScriptWorker.reader)
    assertEquals("測試漫畫", b.name)
    assertEquals(l[0].id, b.id)
    assertEquals(5, c.size)
    assertEquals("第1話 標題1", c[0].title)
    val p = ChapterStore.manga(b, null, c, 0, ScriptWorker.reader)!!
    assertEquals(4, p.size)
    assertEquals("https://s1.baozimh.com/scomic/manga1/0/1.jpg", p[0].url)
    assertEquals("https://www.webmota.com", p[0].headers["Referer"])
    assertEquals("作者甲, 作者乙", b.author)
    assertEquals("連載中,日本,熱血", b.kind)
    assertEquals(p[0], ImageRef.of(p[0].line))

    // 設定值的型別、備份與還原
    val set = AidokuSettings(s.id)
    val v = mapOf("n" to 3, "d" to 1.0, "b" to true, "l" to listOf("甲"), "t" to "字")
    v.forEach { (k, x) -> set.set(k, x) }
    set.set("x", byteArrayOf(1, 2))
    Aidoku.repos = listOf("https://example.com/index.min.json")
    val bak = Json.parse(Json.string(Aidoku.backup())).asMap()
    Aidoku.uninstall(s)
    Aidoku.repos = emptyList()
    for (k in v.keys + "x") set.set(k, null)
    assertTrue(Aidoku.installed.isEmpty())
    assertEquals(1, Aidoku.restore(bak))
    assertEquals("zh.baozimanhua", Aidoku.installed[0].id)
    assertEquals(1, Aidoku.repos.size)
    v.forEach { (k, x) -> assertEquals(x, set.get(k)) }
    assertArrayEquals(byteArrayOf(1, 2), set.get("x") as ByteArray)
    assertEquals(3, Aidoku.search(Aidoku.installed[0], "海賊").first.size)
  }

  @Test fun novelAndChallenge() = runBlocking {
    val site = Json.parse(java.util.zip.GZIPInputStream(aix("suduguu_site.json.gz").inputStream()).readBytes().decodeToString()).asMap()
    var blocked = false
    stub = { r ->
      if (blocked) Reply(403, "<title>Just a moment...</title>".toByteArray(), mapOf("cf-mitigated" to "challenge")) else {
        val u = r.url.toString()
        val h = (site[u] ?: site[UrlText.decode(u)]).asMap()
        if (h.isEmpty()) Reply(404, ByteArray(0)) else Reply((h["status"] as? Number)?.toInt() ?: 200, Json.text(h["body"]).toByteArray(), mapOf("Content-Type" to (h["type"] as? String ?: "text/html; charset=utf-8")))
      }
    }
    val s = Aidoku.install(aix("zh.suduguu-v1.aix"))
    assertTrue(s.novel)
    var parts = 0
    val home = Aidoku.runtime(s.id).home { parts++ }
    assertTrue(parts > 0)
    assertEquals(listOf("排行榜", "完结小说", "最新更新"), home.map { it.title })
    assertTrue(home.all { it.kind == 2 && it.links.size == 10 && it.listing != null })
    assertEquals(3, Aidoku.listings(s).size)
    val l = Aidoku.search(s, "斩神").first
    assertEquals(4, l.size)
    assertEquals(0, l[0].type)
    val (b, toc) = Aidoku.toc(l[0])
    assertTrue(toc.size > 2000)
    val c = ChapterStore.load(b, null, toc, 0, ScriptWorker.reader)
    assertEquals(Block.Text("測試段落 168564.html-1，這是示範文字。"), c[0])
    assertTrue("分頁的章節要接起來", c.any { it is Block.Text && it.s.startsWith("測試段落 168564-4.html") })
    assertNull("用漫畫閱讀器打開時認得出是小說", ChapterStore.manga(b, null, toc, 0, ScriptWorker.reader))

    // 真人驗證：使用者通過後自動重送；沒通過只問一次；背景工作不問
    blocked = true
    var asked = 0
    Host.solveChallenge = { _, _ -> asked++; blocked = false; true }
    assertEquals(4, Aidoku.search(s, "斩神").first.size)
    assertEquals(1, asked)
    assertNotNull(VerifiedHosts.ua("https://www.suduguu.com/x"))
    blocked = true
    Host.solveChallenge = { _, _ -> asked++; false }
    assertTrue(runCatching { Aidoku.search(s, "斩神") }.exceptionOrNull() is SiteCheck)
    assertEquals(2, asked)
    assertTrue(runCatching { Quiet.run { Aidoku.search(s, "斩神") } }.exceptionOrNull() is SiteCheck)
    assertEquals(2, asked)

    blocked = false
    val basic = mapOf("method" to "basic", "key" to "login")
    val web = mapOf("method" to "web", "key" to "web", "localStorageKeys" to listOf("auth"))
    assertTrue(Aidoku.basicLogin(s, basic, "reader", "pw"))
    assertEquals("reader", Aidoku.loginName(s, basic))
    Aidoku.logout(s, basic)
    assertNull(Aidoku.loginName(s, basic))
    assertTrue(Aidoku.webLogin(s, web, mapOf("sid" to "abc"), mapOf("auth" to "t")))
    assertEquals("", Aidoku.loginName(s, web))
    assertEquals(listOf("abc"), AidokuSettings(s.id).get("web.values"))
  }

  @Test fun aidokuFiles() {
    assertTrue(runCatching { Aidoku.install("PK垃圾".toByteArray()) }.exceptionOrNull() is AppError)
    val r = Aidoku.parseRepo(aix("index.min.json"), "https://x.com/r/index.min.json")!!
    assertTrue(r.items.isNotEmpty() && r.items.all { it.download.startsWith("https://x.com/r/") })
    assertNull(Aidoku.parseRepo("[]".toByteArray(), ""))
    assertTrue("沒有預設清單", Aidoku.repos.isEmpty())
    assertEquals(listOf("第一章", "他說：你好，再見。", "<img src=\"https://img.example/a.jpg\">", "連結與*星號*", "下一行", "<完>"),
      Aidoku.markdown("# 第一章\n\n他說：**你好**，*再見*。\n\n![插圖](https://img.example/a.jpg)\n\n[連結](https://x)與\\*星號\\*<br>下一行\n\n---\n\n&lt;完&gt;").split('\n'))
    assertEquals("aidoku://a/%E4%B8%AD%2Fb", Aidoku.bookUrl("a", "中/b"))
    assertEquals("中/b", Aidoku.key(Book(bookUrl = "aidoku://a/%E4%B8%AD%2Fb")))
    val i = ImageRef("https://a/1.jpg", mapOf("Referer" to "x"), "{\"w\":\"1\"}")
    assertEquals(i, ImageRef.of(i.line))
    assertEquals("null", ImageRef.of(ImageRef("https://a/1.jpg", process = "null").line)?.process)
  }

  @Test fun webReader() = runBlocking {
    val para = "他推開門，看見院子裡落滿了雪。".repeat(20)
    val page = """<html><head><title>第2章 風雪_某書_某站</title><meta property="og:novel:author" content="某人"></head><body><nav>首頁</nav><h1>第2章 風雪</h1>
      <div><a href="/b/1.html">上一章</a><a href="/b/">目錄</a><a href="/b/3.html">下一章</a></div>
      <div id="content">第2章 風雪<br>$para<br>加入書籤<p>第二段$para</p><div class="ad">廣告文字</div></div></body></html>"""
    val p = WebReader.analyze(page, "https://w.com/b/2.html", listOf(".ad"))
    assertEquals("https://w.com/b/3.html", p.next)
    assertEquals("https://w.com/b/", p.toc)
    assertFalse(p.nextIsPage)
    assertEquals("某人", p.author)
    assertEquals(2, p.text.split('\n').size)
    assertFalse("廣告" in p.text || "書籤" in p.text)
    val list = "<h1>某書</h1><a href='/x'>登入</a><ul>" + (1..8).joinToString("") { "<li><a href='/b/$it.html'>第${it}章 標題</a></li>" } + "</ul>"
    stub = { if (it.url.encodedPath == "/b/") html(list) else Reply(404, ByteArray(0)) }
    val (b, l, i) = WebReader.book("https://w.com/b/2.html", page)
    assertEquals("某書", b.name)
    assertEquals(8, l.size)
    assertEquals(1, i)
    assertEquals("https://a.com/x", WebData.resolve("a.com/x"))
    assertTrue("search?q=" in WebData.resolve("斗破 蒼穹"))
    // 倒著排的目錄
    stub = { html("<h1>某書</h1><ul>" + (569 downTo 1).joinToString("") { "<li><a href='/c/$it'>第${it}章 $it：標題</a></li>" } + "</ul>") }
    val (b2, l2, i2) = WebReader.book("https://webtoc.test/c/1", "<h1>第1章 1：標題</h1><a href='/toc'>目錄</a>")
    assertEquals(569, l2.size)
    assertEquals(0, i2)
    assertEquals("第1章 1：標題", l2[0].title)
    assertEquals("第569章 569：標題", b2.lastChapter)
    fun toc(vararg t: String) = t.mapIndexed { k, x -> Chapter(x, "/$k", k) }
    assertEquals(listOf("序章", "第一章", "第二章", "番外", "第三章", "第四章", "尾聲"), WebReader.order(toc("尾聲", "第四章", "第三章", "番外", "第二章", "第一章", "序章")).map { it.title })
    val mixed = toc("第四章", "第三章", "第一章", "第二章", "第三章", "第四章")
    assertEquals(mixed, WebReader.order(mixed))
    assertEquals(listOf(12, 230, 10005, 7), listOf("第十二回", "第二百三十章", "第一萬零五章", "7、甲").map { WebReader.number(it) })
    assertEquals("第11章 標題", WebReader.displayTitle("第11章 11：標題"))
    assertEquals("第1章 12：00", WebReader.displayTitle("第1章 12：00"))
  }

  @Test fun webData() {
    WebData.visit("甲", "https://www.a.com/1")
    WebData.visit("乙", "https://b.com")
    WebData.visit("甲", "https://www.a.com/1")
    assertEquals(listOf("甲", "乙"), WebData.list(WebData.HISTORY).map { it.title })
    WebData.setAds("https://www.a.com/x", true)
    assertEquals(listOf("a.com"), WebData.noAds)
    assertTrue(WebData.allowsAds("https://m.a.com/") && !WebData.allowsAds("https://ba.com/"))
    WebData.setAds("https://m.a.com/", false)
    assertTrue(WebData.noAds.isEmpty())
    WebData.setBlocks("https://a.com/1", listOf(".x"))
    assertEquals(listOf(".x"), WebData.blocks("https://a.com/2"))
    assertEquals(listOf("a.com" to 1), WebData.blockedHosts)
  }

  @Test fun adLists() {
    assertEquals(listOf("auto"), AdList.all.filter { it.on }.map { it.id })
    val x = AdList.add(" https://rules.test/a.txt ")
    assertTrue(runCatching { AdList.add("https://rules.test/a.txt") }.isFailure && runCatching { AdList.add("rules") }.isFailure)
    AdList.change(x.id) { it.copy(name = "自訂", count = 9) }
    AdList.change("auto") { it.copy(on = false) }
    assertEquals("自訂", AdList.all.last().name)
    assertEquals(listOf(x.id), AdList.all.filter { it.on }.map { it.id })
    AdList.remove(x)
    assertEquals(4, AdList.all.size)
    assertTrue(runCatching { AdList.check("<!DOCTYPE html><html>404</html>", "c-1") }.isFailure && runCatching { AdList.check("||a.test^\n", "auto") }.isFailure)
    AdList.check("! Title: 甲\n||a.test^\n", "c-1")
    assertEquals("甲", AdList.title("[Adblock Plus 2.0]\n! Title: 甲 \n||a.test^"))
  }

  @Test fun adEngine() {
    val mine = "||ads.test^\n@@||ads.test/ok.js\$script\n||only.test^\$image\nshop.test##.promo\nA.shop.test##.Big\n##.ad-banner\n###popup-ad\nno.test#@#.ad-banner\n##a[href*=\"casino\"]\nx.test##div:has(> .ad)\n壞掉的[規則##\n"
    val t0 = System.nanoTime()
    val (d, n) = AdEngine.build(listOf(File("../../swift/Core/Resources/adblock_lite.txt").readBytes(), mine.toByteArray()))
    val t1 = System.nanoTime()
    val e = AdEngine(d)
    val t2 = System.nanoTime()
    println("ADBLOCK $n 條 ${d.size} bytes 整理 ${(t1 - t0) / 1000000} ms 載入 ${(t2 - t1) / 1000000} ms")
    assertTrue("$n", n[0] > 40000)
    fun hit(u: String, vararg k: String) = e.blocks(u, "https://shop.test/", k.toList())
    assertTrue(hit("https://x.ads.test/a.js", "script"))
    assertFalse("例外要放行", hit("https://ads.test/ok.js", "script", "xhr"))
    assertTrue(hit("https://only.test/a.png", "image"))
    assertFalse(hit("https://only.test/a.js", "script", "xhr"))
    assertFalse(hit("https://shop.test/app.js", "script"))
    val (l, x) = e.page("https://shop.test/1")
    assertTrue(".promo" in l && l.any { "casino" in it })
    assertEquals(listOf(".ad-banner"), e.hidden("a\nad-banner", "z", x!!))
    assertEquals(listOf("#popup-ad"), e.hidden("", "popup-ad", x))
    assertTrue(e.page("https://no.test/").second!!.let { ex -> e.hidden("ad-banner", "", ex) }.isEmpty())
    assertTrue(e.page("https://x.test/").first.any { ":has(" in it })
    assertEquals(listOf("script"), AdEngine.kinds("https://a/b.js?x=1", "*/*", false))
    assertEquals(listOf("subdocument"), AdEngine.kinds("https://a/b", "text/html,application/xhtml+xml", false))
    assertEquals(listOf("script", "xhr"), AdEngine.kinds("https://a.com", "*/*", false))
    e.close()
    assertFalse(hit("https://x.ads.test/a.js", "script"))
  }

  @Test fun backup() {
    val b = Book(name = "甲", author = "A", bookUrl = "https://a.com/1", origin = "https://a.com", durChapterIndex = 3, lastReadTime = 2_000_000_000_000)
    val old = mapOf("app" to "legado_flutter", "version" to 3, "sources" to listOf(mapOf("bookSourceUrl" to "https://a.com", "bookSourceName" to "源", "自訂" to 1)), "shelf" to listOf(b.json(), b.copy(bookUrl = "https://a.com/2", coverUrl = "localfile:custom_cover_1.png").json()),
      "kv" to mapOf("data" to mapOf("v" to "1", "webUserAgent" to "別人的"), "expire" to emptyMap<String, Any>()), "cookies" to mapOf("a.com" to mapOf("k" to "v")), "settings" to mapOf("fontSize" to 25.0, "webdavUrl" to "", "customFonts" to listOf(mapOf("family" to "f1", "name" to "甲", "file" to "1.ttf"))),
      "readingStats" to mapOf("days" to mapOf("2026-01-01" to mapOf("s" to 99, "c" to 1, "p" to 2, "b" to emptyMap<String, Any>()))), "bookmarks" to listOf(mapOf("id" to 7, "b" to "https://a.com/1", "n" to "甲", "c" to 1, "ct" to "x", "p" to 2, "t" to "y", "at" to 3)),
      "replaceRules" to listOf(mapOf("name" to "淨化")), "webData" to mapOf("shortcuts" to listOf(mapOf("t" to "站", "u" to "https://s.com", "at" to 0))))
    val cover = "custom_covers/${"https://a.com/2".md5}/custom_cover_1.png"
    val font = File(Paths.dir("fonts"), "1.ttf").also { it.writeText("字體") }
    val local = Book(name = "本", origin = "local", bookUrl = "local://x/本.txt", originName = "本機 TXT")
    File(ChapterStore.dir(local), "source.txt").writeText("內容".repeat(1000))
    val zip = File(Paths.root, "a.zip")
    var last = 0.0
    Backup.write(Backup.Content(old, mapOf(cover to byteArrayOf(9), "chapter_patches/k/index.json" to """[{"id":"p","updatedAt":5}]""".toByteArray())), UserFiles.imported(listOf(local)), zip) { last = it }
    assertEquals(1.0, last, 0.0)
    val keep = File.createTempFile("bak", ".zip").also { zip.copyTo(it, true) }

    // 換一支乾淨的手機
    fresh()
    Prefs.merge(mapOf("webdavUrl" to "https://dav.test", "customFonts" to listOf(mapOf("family" to "f2", "name" to "乙", "file" to "2.ttf"))))
    WebData.addShortcut("我的", "https://me.com")
    File(Backup.filesDir, "chapter_patches/k").mkdirs()
    File(Backup.filesDir, "chapter_patches/k/index.json").writeText("""[{"id":"p","updatedAt":9},{"id":"q","updatedAt":1}]""")
    val c = Backup.read(keep)
    assertEquals(2, UserFiles.install(keep))
    Backup.apply(c)
    Backup.applyMarks(c)
    assertEquals("字體", File(Paths.dir("fonts"), "1.ttf").readText())
    assertEquals(2000, File(ChapterStore.dir(local), "source.txt").readText().length)
    assertEquals(0, UserFiles.install(keep))
    assertEquals(25.0, Prefs.num("fontSize"), 0.0)
    assertEquals("https://dav.test", Prefs.string("webdavUrl"))
    assertEquals(listOf("f1", "f2"), Prefs.list("customFonts")!!.map { it.asMap()["family"] })
    assertEquals("1", KvStore.get("v"))
    assertNull(KvStore.get("webUserAgent"))
    assertEquals("k=v", CookieStore.get("https://a.com"))
    assertEquals(99, ReadingStats.days["2026-01-01"]?.seconds)
    assertEquals(7L, Bookmarks.all.single().id)
    assertEquals(listOf("站", "我的"), WebData.list(WebData.SHORTCUTS).map { it.title })
    assertEquals(listOf(9L, 1L), Json.parse(File(Backup.filesDir, "chapter_patches/k/index.json").readText()).asList().map { it.asMap()["updatedAt"] })
    assertArrayEquals(byteArrayOf(9), Backup.customCover(c.books[1])!!.readBytes())

    // 再匯出：還用不到的部分原樣留著
    Backup.write(Backup.content(c.sources, c.books, ReadingStats.json()), emptyList(), zip.also { it.parentFile!!.mkdirs() })
    val o = Backup.read(zip)
    assertEquals(old["replaceRules"], o.json["replaceRules"])
    assertEquals(1L, o.sources[0].raw["自訂"])
    assertEquals(c.books, o.books)
    assertTrue(cover in o.files)
    assertEquals(2, o.json["webData"].asMap()["shortcuts"].asList().size)

    // 合併：取比較晚讀的；路徑不能跑出去；壞檔案要擋
    val m = Backup.mergeBooks(listOf(b, b.copy(bookUrl = "2", lastReadTime = 1)), listOf(b.copy(durChapterIndex = 1, lastReadTime = 1), b.copy(bookUrl = "2", durChapterIndex = 9), b.copy(bookUrl = "3")))
    assertEquals(listOf(3, 9, 3), m.map { it.durChapterIndex })
    for (x in listOf("files/fonts/../a", "files/other/a", "fonts/a", "files/fonts", "files/fonts//a")) assertNull(x, UserFiles.place(x))
    val bad = File(Paths.root, "bad.json").also { it.writeText("{}") }
    assertTrue(runCatching { Backup.read(bad) }.exceptionOrNull() is AppError)
    bad.writeText(Json.string(old))
    assertEquals(2, Backup.read(bad).books.size)
  }

  @Test fun webDav() = runBlocking {
    val store = HashMap<String, ByteArray>()
    stub = { r ->
      assertEquals("Basic dTpw", r.header("Authorization"))
      val p = r.url.encodedPath
      when (r.method) { "MKCOL" -> Reply(405, ByteArray(0)); "PROPFIND" -> Reply(207, ByteArray(0)); "PUT" -> { store[p] = okio.Buffer().also { r.body!!.writeTo(it) }.readByteArray(); Reply(201, ByteArray(0)) }; else -> store[p]?.let { Reply(200, it) } ?: Reply(404, ByteArray(0)) }
    }
    val w = WebDav.of("https://dav.test/dav", "u", "p")!!
    w.check()
    val b = Book(name = "甲", author = "A", bookUrl = "x", durChapterIndex = 7, durChapterPos = 12, lastReadTime = 2_000_000_000_000)
    w.push(b)
    assertEquals(setOf("/dav/legado_flutter/progress/${"甲|A".md5}.json"), store.keys)
    assertNull(w.pull(b))
    assertEquals(7 to 12, w.pull(b.copy(durChapterIndex = 0, durChapterPos = 0, lastReadTime = 1))!!.let { it.durChapterIndex to it.durChapterPos })
    val f = File(Paths.root, "z").also { it.writeBytes(byteArrayOf(1, 2)) }
    assertTrue(runCatching { w.download(f) }.exceptionOrNull() is AppError)
    w.backup(f)
    assertTrue("和 iOS 版同一個檔案", "/dav/legado_flutter/backup_swift.zip" in store)
    val g = File(Paths.root, "g")
    w.download(g)
    assertArrayEquals(byteArrayOf(1, 2), g.readBytes())
    assertNull(WebDav.of("dav.test", "", ""))
  }
}
