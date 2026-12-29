package com.yueduo.reader

import com.yueduo.reader.core.*
import kotlinx.coroutines.*
import okhttp3.Interceptor
import okhttp3.MediaType.Companion.toMediaTypeOrNull
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import java.io.File
import java.util.Collections

/** 書源引擎：和 iOS 版的核心測試用同樣的假網站、同樣的答案 */
class SourceTest {
  private val w = ScriptWorker("test")
  private class Reply(val code: Int, val headers: Map<String, String>, val body: ByteArray)
  private var stub: (Request) -> Reply = { ok("") }
  private fun ok(s: String) = Reply(200, emptyMap(), s.toByteArray())
  private fun gbk(s: String) = Reply(200, emptyMap(), s.toByteArray(Charsets2.gb18030))
  private val Request.path get() = url.encodedPath
  private val Request.text get() = body?.let { okio.Buffer().also { b -> it.writeTo(b) }.readUtf8() } ?: ""

  @Before fun setUp() {
    Paths.root = File.createTempFile("yueduo", "").also { it.delete(); it.mkdirs() }
    val swift = File(System.getProperty("prelude")!!).readText()
    val q = "#" + "\"".repeat(3)
    Res.open = { n -> if (n == "prelude.js") swift.substring(swift.indexOf(q) + 4, swift.lastIndexOf("\"".repeat(3) + "#")).byteInputStream() else File("../../swift/Core/Resources/$n").inputStream() }
    Prefs.load(); KvStore.load(); CookieStore.load()
    Host.pinyin = { mapOf("星" to "xing", "见" to "jian", "雅" to "ya", "亚" to "ya")[it] }
    Http.base = Http.base.newBuilder().apply { interceptors().clear() }.addInterceptor(Interceptor { c ->
      val r = stub(c.request())
      Response.Builder().request(c.request()).protocol(Protocol.HTTP_1_1).code(r.code).message("").body(r.body.toResponseBody(null as okhttp3.MediaType?)).apply { r.headers.forEach { (k, v) -> addHeader(k, v) } }.build()
    }).build()
  }
  private fun src(vararg p: Pair<String, Any?>) = BookSource(mapOf(*p))
  private fun rule(c: String, f: (AnalyzeRule) -> Unit) = runBlocking { w.run { f(AnalyzeRule(c, "https://a.com/x/", null, it)) } }
  private fun logs() = Log.all.takeLast(6).joinToString("\n")

  @Test fun json() {
    val t = """{"a":[1,2.5,-3e2,true,null,"x\n\u4e2d\"\\/"],"b":{},"c":12345678901234567890}"""
    val v = Json.parse(t).asMap()
    assertEquals(listOf(1L, 2.5, -300.0, true, null, "x\n中\"\\/"), v["a"])
    assertEquals("12345678901234567890", Json.text(v["c"]))
    assertEquals(v, Json.parse(Json.string(v)).let { if (it is Map<*, *>) it else null }?.let { m -> v.toMutableMap().also { x -> x["a"] = (m["a"] as List<*>).mapIndexed { i, y -> if (i == 2) -300.0 else y } } })
    for (bad in listOf("abc", "{a:1}", "[1,]", "[1] x", "", "01", "\"a", "{\"a\"}")) assertNull(bad, Json.parse(bad))
    assertEquals(mapOf("method" to "POST", "n" to 1L), Json.lenient("{method:'POST',n:1,}"))
    assertEquals("a\u2028b", Json.parse(Json.string("a\u2028b")))
    assertEquals(v["b"], Json.parse(Json.pretty(v)).asMap()["b"])
  }

  @Test fun htmlRules() = rule("""<div class="list"><p class="b"><a href="/1.html">甲</a><i>一</i></p><p class="b c"><a href="2.html">乙</a></p><p class="b">丙</p></div><meta property="og:title" content="標題">""") { r ->
    assertEquals(listOf("甲", "乙"), r.getStringList("class.b@tag.a@text"))
    assertEquals("https://a.com/x/2.html", r.getString("class.b.1@tag.a@href", true))
    assertEquals("https://a.com/1.html", r.getString("class.b.0@tag.a@href", true))
    assertEquals("丙", r.getString("class.b.-1@text"))
    assertEquals(2, r.getElements("class.b!0").size)
    assertEquals(2, r.getElements("class.b[0,2]").size)
    assertEquals(3, r.getElements("-class.b").size)
    assertEquals("乙", r.getString("@css:p.c a@text"))
    assertEquals("標題", r.getString("[property=og:title]@content"))
    assertEquals("乙", r.getString("class.zz@text||class.c@text"))
    assertEquals("X一", r.getString("class.b.0@text##[甲]##X"))
    assertEquals(logs(), "乙", r.getString("//p[@class='b c']/a/text()"))
    assertEquals("/1.html", r.getString("//p[1]/a/@href"))
    assertEquals(3, r.getElements("//p").size)
    assertTrue(r.getElements("//p[2]")[0].toString().startsWith("<p class=\"b c\">"))
    assertEquals(logs(), "甲!", r.getString("class.b.0@tag.a@text@js:result+'!'"))
    assertTrue(r.getString("名：{{@@class.b.0@tag.i@text}}{{1+1}}").endsWith("2"))
  }
  @Test fun jsonRules() = rule("""{"data":{"list":[{"n":"甲","id":1,"ok":true},{"n":"乙","id":2,"ok":false}]},"t":null}""") { r ->
    assertEquals(2, r.getElements("$.data.list").size)
    assertEquals(listOf("甲", "乙"), r.getStringList("$.data.list[*].n"))
    assertEquals(listOf("甲", "乙"), r.getStringList("$..n"))
    assertEquals("乙", r.getString("$.data.list[-1].n"))
    assertEquals("乙", r.getString("$.data.list[?(@.id == 2)].n"))
    assertEquals("true", r.getString("$.data.list[0].ok"))
    assertEquals("/b/1.html", r.getString("/b/{$.data.list[0].id}.html"))
    assertEquals("甲,2", r.getString("{{$.data.list[0].n}},{{$.data.list[1].id}}"))
    assertEquals("", r.getString("$.t"))
  }

  @Test fun dynamicHeaders() = runBlocking {
    val site = "https://headers.test"
    val s = src("bookSourceUrl" to site, "header" to "@js:\nvar state = JSON.parse(source.getVariable());\nJSON.stringify({\"Authorization\": \"Bearer \" + state.value, \"X-Page\": String(page), \"user-agent\": \"ReaderTest\"});")
    w.run { k ->
      val js = k.context(s)
      js.eval("source.setVariable('{\"value\":\"one\"}')")
      val a = AnalyzedUrl.of(site, page = 2, source = s, worker = k).headers
      assertEquals(logs(), "Bearer one", a["Authorization"])
      assertEquals("2", a["X-Page"])
      assertEquals("ReaderTest", a["user-agent"])
      assertNull(a["User-Agent"])
      js.eval("source.setVariable('{\"value\":\"two\"}')")
      assertEquals("Bearer two", AnalyzedUrl.of(site, source = s, worker = k).headers["Authorization"])
      val c = AnalyzedUrl.of("$site,{\"headers\":{\"authorization\":\"explicit\"}}", source = s, worker = k).headers
      assertEquals("explicit", c["authorization"])
      assertNull(c["Authorization"])
      assertNull(AnalyzedUrl.of("https://other.test/", source = s, worker = k).headers["Authorization"])
    }
    stub = { ok(it.header("X-Rule") ?: "") }
    assertEquals("override", w.run { Json.text(it.context(s).eval("java.ajax('https://headers.test/next', '{\"X-Rule\":\"override\"}')")) })
  }

  @Test fun chapterNotice() = runBlocking {
    val site = "https://notice.test"
    val s = src("bookSourceUrl" to site, "ruleContent" to mapOf("content" to "@js:result"))
    val b = Book(bookUrl = "$site/b", origin = site)
    val ch = listOf(Chapter("第一章", "$site/1", 0))
    val f = File(ChapterStore.dir(b), ch[0].url.md5 + ".txt")
    val n = "❌ 正文获取失败：請稍後再試"
    assertNull(ChapterStore.notice(n + "\n第二段是正文"))
    stub = { ok(n) }
    try { ChapterStore.load(b, s, ch, 0, w); fail("不應把錯誤存為正文") } catch (e: AppError) { assertEquals(n, e.message) }
    assertFalse(f.exists())
    f.writeText(n)
    stub = { ok("已恢復閱讀") }
    assertEquals(listOf(Block.Text("已恢復閱讀")), ChapterStore.load(b, s, ch, 0, w))
    assertEquals("已恢復閱讀", f.readText())
  }

  @Test fun urlOptions() = runBlocking {
    w.run { k ->
      val a = AnalyzedUrl.of("https://a.com/s?q={{key}}&p={{page}},{'method':'POST',body:'k={{key}}',charset:'gbk'}", key = "書", page = 2, worker = k)
      assertEquals("https://a.com/s?q=%95%F8&p=2", a.url)
      assertEquals("POST", a.method)
      assertEquals("k=%95%F8", a.body)
      assertEquals("https://a.com/b/x", AnalyzedUrl.of("https://a.com/<1,b>/x", page = 2, worker = k).url)
      assertEquals("https://a.com/40", AnalyzedUrl.of("https://a.com/{{(page-1)*20}}", page = 3, worker = k).url)
      assertEquals("data:;base64,eyJhIjoxfQ==", AnalyzedUrl.of("data:;base64,eyJhIjoxfQ==,{\"type\":\"x\"}", worker = k).url)
    }
    assertEquals("https://a.com/%E4%B8%AD/%E4", UrlText.full("https://a.com/中/%E4"))
    assertEquals("https://a.com/b?x=1", UrlText.absolute("https://a.com/c/d", "/b?x=1"))
    assertEquals("https://b.com/x", UrlText.absolute("https://a.com/c/d", "//b.com/x"))
  }

  /** 聚合書源的寫法：jsLib 裡的函式同步呼叫 java.ajax，資料用 data: 網址傳遞 */
  @Test fun aggregator() = runBlocking {
    var hits = 0
    stub = { r -> hits++; val u = r.url.toString(); ok(if ("/search" in u) """{"data":[{"name":"書名","id":7,"author":"作者：某人"}]}""" else if ("/toc" in u) """[{"t":"第一章","i":1},{"t":"第二章","i":2}]""" else """{"c":"<p>一段</p><p>二段&amp;</p>"}""") }
    val s = src("bookSourceUrl" to "聚合", "bookSourceName" to "測試",
      "jsLib" to "const HOST='https://api.test'; let n=0; function request(p){ n++; return java.ajax(HOST+p); }",
      "searchUrl" to "<js>`data:;base64,\${java.base64Encode(JSON.stringify({key:key}))},{\"type\":\"s\"}`</js>",
      "ruleSearch" to mapOf("bookList" to "<js>const q=JSON.parse(java.hexDecodeToString(result)); request('/search?k='+q.key)</js>\n$.data", "name" to "$.name", "author" to "$.author",
        "bookUrl" to "<js>`data:;base64,\${java.base64Encode(JSON.stringify({id:result.id}))},{\"type\":\"d\"}`</js>"),
      "ruleBookInfo" to mapOf("name" to "", "tocUrl" to ""),
      "ruleToc" to mapOf("chapterList" to "<js>const r=JSON.parse(java.hexDecodeToString(result)); request('/toc?id='+r.id)</js>$[*]", "chapterName" to "$.t", "chapterUrl" to "https://api.test/c?i={{$.i}}"),
      "ruleContent" to mapOf("content" to "<js>JSON.parse(result).c</js>"))
    val web = WebBook(s, w)
    val l = web.search("書名")
    assertEquals(logs(), listOf("書名"), l.map { it.name })
    assertEquals("某人", l[0].author)
    val (b, res) = web.info(l[0])
    val toc = web.toc(b, res).second
    assertEquals(logs(), listOf("第一章", "第二章"), toc.map { it.title })
    assertEquals("一段\n二段&", web.content(toc[0], b, toc[1].url))
    assertEquals("每個網址只抓一次，不重跑腳本", 3, hits)
  }

  @Test fun helpers() = runBlocking {
    val s = src("bookSourceUrl" to "https://t", "bookSourceName" to "t")
    w.run { k ->
      val c = k.context(s)
      for ((code, want) in listOf(
        "java.md5Encode('a')" to "0cc175b9c0f1b6a831c399e269772661", "java.base64Decode(java.base64Encode('中文😀'))" to "中文😀",
        "java.aesBase64DecodeToString(java.aesEncodeToBase64String('你好','1234567890123456','AES/CBC/PKCS5Padding','1234567890123456'),'1234567890123456','AES/CBC/PKCS5Padding','1234567890123456')" to "你好",
        "java.HMacHex('data','HmacSHA256','key')" to "5031fe3d989c6d1537a013fa6e739da23463fdaec3b70137d828e36ace221bd0",
        "java.put('k','v'); java.get('k')" to "v", "org.jsoup.Jsoup.parse('<p>a</p><p class=x>b</p>').select('p.x').text()" to "b", "[[1,2]].map([a,b]=>a+b)[0]" to "3",
        "source.setVariable('z'); source.getVariable()" to "z", "var m=new java.util.HashMap(); m.put('a',1); m.get('a')" to "1", "'a1b2'.replaceAll('[0-9]','')" to "ab", "java.encodeURI('書','gbk')" to "%95%F8",
        "java.t2s('體驗')+java.toNumChapter('第一百二十三章 x')+java.toNumChapter('第十章')" to "体验第123章 x第10章", "'😀中'.length" to "3", "java.createSymmetricCrypto('AES/CTR/NoPadding','1234567890123456','1234567890123456').encryptHex('abc').length" to "6",
        "java.timeFormatUTC(0,'yyyy-MM-dd HH:mm',8)" to "1970-01-01 08:00", "(function f(n){return n?f(n-1)+1:0})(3000)" to "3000"
      )) assertEquals(code, want, Json.text(c.eval(code)))
      assertNull(c.eval("throw new Error('x')"))
      assertEquals("x", c.lastError)
      // 無限遞迴要變成錯誤，不能閃退
      c.eval("function g(){return g()+1} g()")
      assertTrue(c.lastError, c.lastError!!.contains("stack", true))
      assertEquals("2", Json.text(c.eval("1+1")))
    }
  }
  @Test fun workersDoNotBlockEachOther() = runBlocking {
    stub = { Thread.sleep(1500); ok("slow") }
    val slow = async(Dispatchers.Default) { w.run { Json.text(it.context(null).eval("java.ajax('https://slow.test/')")) } }
    delay(100)
    val t = System.nanoTime()
    assertEquals("2", ScriptWorker("other").run { Json.text(it.context(null).eval("1+1")) })
    assertTrue((System.nanoTime() - t) / 1e9 < 1.2)
    assertEquals("slow", slow.await())
  }
  @Test fun redirectKeepsCookies() = runBlocking {
    stub = { if (it.path == "/a") Reply(302, mapOf("Location" to "/b", "Set-Cookie" to "sid=9; Path=/"), ByteArray(0)) else ok(it.header("Cookie") ?: "") }
    val r = Http.data("https://ck.test/a")
    assertEquals("https://ck.test/b", r.url)
    assertEquals("sid=9", String(r.body))
    // 換了網域就不帶登入資訊
    stub = { if (it.url.host == "x.test") Reply(302, mapOf("Location" to "https://y.test/"), ByteArray(0)) else ok(it.header("Authorization") ?: "無") }
    assertEquals("無", String(Http.data("https://x.test/", headers = mapOf("Authorization" to "secret")).body))
  }
  @Test fun paraComments() {
    val svg = Bytes.base64("<svg><text x='1'>神評</text><text>12 則</text></svg>".toByteArray())
    val h = "<p>第一段文字。<comment count=\"1200\" onPress=\"java.showReadingBrowser('https://c.test/a?book=1&para_index=2','番茄段评')\"></p>\n<p>第二段。<comment ident=\"https://c.test/b\" count=\"3\" /></p>\n" +
      "<img onPress=\"java.showReadingBrowser('https://c.test/get_review?x=1','')\" src=\"data:image/svg+xml;base64,$svg\">\n<p>第三段。</p><img src=\"https://c.test/pic.jpg\">"
    val l = HtmlText.format(h, "https://c.test/").split('\n')
    assertEquals(5, l.size)
    val (t, c) = ParaComments.split(l[0])
    assertEquals("第一段文字。", t)
    assertEquals("https://c.test/a?book=1&para_index=2", c?.url)
    assertEquals("999+", c?.shown)
    assertEquals("https://c.test/b", ParaComments.split(l[1]).second?.url)
    assertEquals("本章說" to "神評 · 12 則", ParaComments.card(l[2])!!.let { it.title to it.subtitle })
    assertEquals("<img src=\"https://c.test/pic.jpg\">", l[4])
    val m = object : Meter { override fun widths(s: String, bold: Boolean) = FloatArray(s.length) { 20f }; override fun ascent(bold: Boolean) = 18f; override fun descent(bold: Boolean) = 2f }
    val y = Typesetter.layout("標題", ChapterStore.blocks(l.joinToString("\n")), PageStyle(width = 300f, height = 600f), m) { null }
    assertFalse("⟦" in y.text)
    assertEquals("位置要和 iOS 版一樣", y.text.indexOf("第三段"), y.pos(l.take(3).sumOf { it.length + 3 }))
  }
  @Test fun aggregatorTypes() = runBlocking {
    val s = src("bookSourceUrl" to "聚合類型", "bookSourceName" to "聚合", "searchUrl" to "https://t.test/s",
      "ruleSearch" to mapOf("bookList" to "$.data", "name" to "$.n", "bookUrl" to "<js>`data:;base64,\${java.base64Encode(JSON.stringify({tab:result.tab}))},{\"type\":\"d\"}`</js>"),
      "ruleBookInfo" to mapOf("tocUrl" to "<js>'https://t.test/toc'</js>"), "ruleToc" to mapOf("chapterList" to "<js>book.type=java.getAppVariant?(2*2):8;result</js>$", "chapterName" to "$.t", "chapterUrl" to "$.u"))
    stub = { ok(if (it.path == "/s") """{"data":[{"n":"甲","tab":"听书"},{"n":"乙","tab":"漫画"},{"n":"丙","tab":"小说"},{"n":"丁","tab":"短剧"}]}""" else """[{"t":"一","u":"https://t.test/1"}]""") }
    val web = WebBook(s, w)
    val l = web.search("x")
    assertEquals(listOf(1, 2, 0, 4), l.map { it.type })
    assertEquals(listOf(1, 2, 0, 4), l.map { BookKind.guess(it) })
    val (b, c) = web.toc(web.info(l[2]).first)
    assertEquals(1, c.size)
    assertEquals(logs(), 4, b.type)
    assertEquals(0, web.toc(l[2].copy(customFields = listOf("type"))).first.type)
    assertEquals(listOf(0, 1, 2, 4, 4, 0, 1, 2, 0, 1), listOf(0, 1, 2, 3, 4, 8, 32, 64, 264, 288).map(BookKind::script))
  }
  @Test fun loginCheck() = runBlocking {
    val s = src("bookSourceUrl" to "https://c.test", "bookSourceName" to "檢查", "searchUrl" to "/s?w={{key}}",
      "loginCheckJs" to "if (result.body().includes('跳轉')) {\n\ta = \torg.jsoup.Jsoup.parse(result.body())\n\turl = source.key+a.select('.go a').attr('href')\n\tresult = java.connect(url)\n}\nif (result.body().includes('空')) { java.getStrResponse() } else result",
      "ruleSearch" to mapOf("bookList" to "$.data[*]", "name" to "$.n", "bookUrl" to "$.u"))
    stub = { ok(if (it.path == "/s") "<div class='go'><a href='/real'>跳轉</a></div>" else """{"data":[{"n":"書","u":"/b"}]}""") }
    assertEquals(logs(), listOf("書"), WebBook(s, w).search("x").map { it.name })
  }
  @Test fun postOptions() = runBlocking {
    var got: Request? = null
    stub = { got = it; ok("""{"url":"https://c.test/1.mp3"}""") }
    val s = src("bookSourceUrl" to "https://p.test", "bookSourceName" to "p", "header" to """{"Referer":"https://p.test"}""")
    assertEquals("https://c.test/1.mp3", w.run { Json.text(it.context(s).eval("var u='https://p.test/play,'+JSON.stringify({body:'nid=a&cid=b&sort=read',headers:{sc:'1_2',sp:'x-_'},method:'POST'},null,2);JSON.parse(java.ajax(u)).url")) })
    val r = got!!
    assertEquals(listOf("POST", "1_2", "https://p.test", "application/x-www-form-urlencoded", "nid=a&cid=b&sort=read"), listOf(r.method, r.header("sc"), r.header("Referer"), r.header("Content-Type"), r.text))
  }

  @Test fun rank() {
    fun level(k: String, n: String, author: String = "", kind: String = "", intro: String = "") = SearchRank(k).hit(Book(name = n, author = author, kind = kind, intro = intro)).level
    assertEquals(0, level("鬥羅", "斗罗"))
    assertEquals(0, level("斗罗大陆", "鬥羅大陸(全本)"))
    assertEquals(1, level("原神", "原神：旅人的故事"))
    assertEquals(1, level("唐家三少", "神印王座", author = "唐家三少"))
    assertEquals(2, level("原神", "穿越原神當店長"))
    assertEquals(2, level("原神 貓娘", "貓娘在原神"))
    assertEquals(3, level("貓娘", "日常", kind = "猫娘,校園"))
    assertEquals(3, level("星見亞", "絕區零：星見雅"))
    assertEquals(4, level("崩壞", "旅途", intro = "從崩坏世界開始"))
    assertEquals(SearchRank.UNRELATED, level("原神", "元神出竅", intro = "修仙"))
    assertEquals(SearchRank.UNRELATED, level("鳴潮", "無敵贅婿", intro = "熱門"))
    assertTrue("星穹鐵道" in SearchRank.related("崩坏"))
  }
  @Test fun gbkAndCooldown() = runBlocking {
    val id = "https://gb-1.test"
    val s = src("bookSourceUrl" to id, "bookSourceName" to "g", "searchUrl" to "/e/search/index.php,{\"charset\":\"gb2312\",\"method\":\"POST\",\"body\":\"keyboard={{key}}&show=title&classid=0\"}",
      "ruleSearch" to mapOf("bookList" to ".bk", "name" to "h3@text##\\((全本|完结|\\d+[-~]\\d+)\\)$", "author" to ".booknews@textNodes##作者[:：]\\s*|\\s+$", "intro" to "p@text", "bookUrl" to "h3 a@href##([^,]+)$##$1,{\"charset\":\"gbk\"}"))
    val asked = Collections.synchronizedList(ArrayList<String>())
    var slow = false
    stub = { r ->
      asked += "${r.method} ${r.path} ${r.text}"
      if (r.method == "POST") Reply(302, mapOf("Location" to "result/?searchid=7"), ByteArray(0)) else if (slow) gbk("<p>系统限制的搜索时间间隔为&nbsp;60&nbsp;秒</p>")
      else gbk("<div class=bk><h3><a href='/tongren/1.html'>斗罗之旅(全本)</a></h3><div class=booknews>作者：某人 <label class=date>1</label></div><p>简介</p></div>")
    }
    val l = WebBook(s, w).search("鬥羅")
    assertEquals("POST /e/search/index.php keyboard=%B6%B7%C2%DE&show=title&classid=0", asked[0])
    assertEquals(2, asked.size)
    assertEquals(listOf("斗罗之旅", "某人", "$id/tongren/1.html,{\"charset\":\"gbk\"}"), l[0].let { listOf(it.name, it.author, it.bookUrl) })
    slow = true
    suspend fun wait() = try { WebBook(s, w).search("原神"); null } catch (e: SearchWait) { e.seconds }
    assertEquals(60, wait())
    val n = asked.size
    assertNotNull(wait())
    assertEquals("冷卻中不再打擾網站", n, asked.size)
  }
  @Test fun forms() = runBlocking {
    val asked = ArrayList<String>()
    suspend fun go(k: String) = SearchForms.run(k, "", "forms") { q -> asked += q; listOf(Book(name = if (q == "斗罗") "斗罗大陆" else "熱門書", bookUrl = q)) }
    assertEquals("斗罗大陆", go("鬥羅")[0].name)
    go("鬥羅")
    assertEquals(listOf("鬥羅", "斗罗", "斗罗"), asked)
    stub = { Reply(403, mapOf("cf-mitigated" to "challenge"), ByteArray(0)) }
    val s = src("bookSourceUrl" to "https://cf.test", "bookSourceName" to "c", "searchUrl" to "/s?k={{key}}", "header" to """{"User-Agent":"UA1"}""", "ruleSearch" to mapOf("bookList" to ".bk"))
    try { WebBook(s, w).search("x"); fail("要回報需要驗證") } catch (e: SiteCheck) { assertEquals("https://cf.test/" to "UA1", e.url to e.userAgent) }
  }
  /** 搜尋結果第一個連結是分類、不是書頁時，要自己找到真正的書 */
  @Test fun linkFallback() = runBlocking {
    val h = "https://link.test"
    stub = { r -> ok(when (r.path) {
      "/s" -> "<div class=bk><a href='/tongren/'>分類</a><h3><a href='/tongren/7.html'>崩坏指北(全本)</a></h3></div><div class=bk><a>沒連結</a><h3>乙<a href='/tongren/8.html'>乙</a></h3></div>"
      "/tongren/" -> "<h1>同人小說</h1><a href='/tongren/9.html'>別本</a>"
      "/tongren/7.html", "/tongren/8.html" -> "<h1>書</h1><div class=book_list><a href='/tongren/7/1.html'>第1节</a></div>"
      "/list" -> "<title>搜尋</title><a href='/tongren/7.html'>崩坏指北</a>"
      else -> "<title>空頁</title>"
    }) }
    val s = src("bookSourceUrl" to h, "bookSourceName" to "l", "searchUrl" to "/s?k={{key}}", "ruleSearch" to mapOf("bookList" to ".bk", "name" to "h3@text", "bookUrl" to "tag.a.0@href"), "ruleBookInfo" to mapOf("kind" to "h2@text"),
      "ruleToc" to mapOf("chapterList" to ".book_list a", "chapterName" to "text", "chapterUrl" to "href"))
    val l = WebBook(s, w).search("崩坏")
    assertEquals("$h/tongren/", l.first().bookUrl)
    assertEquals("$h/tongren/8.html", l.last().bookUrl)
    val (b, c) = BookLoader.update(l[0], s, w)
    assertEquals("$h/tongren/7.html", b.bookUrl)
    assertEquals(listOf("$h/tongren/7/1.html"), c.map { it.url })
    assertEquals("$h/tongren/7.html", BookLoader.update(Book(name = "崩坏指北", bookUrl = "$h/list", origin = h), s, w).first.bookUrl)
    assertEquals(listOf("$h/tongren/7.html"), BookLinks.others(Book(name = "x", bookUrl = "http://m.link.test/tongren/7.html", origin = h), null, h))
    try { BookLoader.update(Book(name = "丙", bookUrl = "$h/none", origin = h), s, w); fail() } catch (e: AppError) { assertTrue(e.message!!, "空頁" in e.message!!) }
  }
  @Test fun words() {
    fun d(n: String, k: String = "", i: String = "") = SearchWords.Doc(Book(name = n, kind = k, intro = i))
    val good = listOf(d("崩壞：星穹鐵道的旅人", "同人,星際", "三月七登上列車，前往仙舟羅浮，尋找景元將軍"), d("從崩壞開始的開拓者", "同人", "穿越星穹鐵道，遇見三月七與丹恆"), d("崩坏星穹铁道：无名客", "同人", "景元站在仙舟罗浮，等候三月七归队"),
      d("崩壞之律者降臨", "", "琪亞娜醒來，天命總部陷落"), d("崩壞學園日記", "", "琪亞娜跟芽衣吃飯"), d("我在崩壞當艦長", "", "艦長帶領琪亞娜作戰，偶爾玩星穹鐵道"))
    val l = SearchWords.mine("崩壞", good, listOf(d("無敵贅婿", "都市", "戰神歸來"))).map(SearchRank::norm)
    for (x in listOf("星穹铁道", "三月七", "琪亚娜")) assertTrue("$x：$l", x in l)
    for (x in listOf("星穹", "穹铁道", "月七", "同人", "崩坏")) assertFalse("$x：$l", x in l)
    assertEquals(emptyList<String>(), SearchWords.mine("崩壞", good.take(2), emptyList()))
    SearchWords.forget()
    val t = 1_000_000L
    SearchWords.searched("測詞甲", t); SearchWords.searched("測詞乙", t + 20_000)
    assertEquals(emptyList<String>(), SearchWords.all("測詞甲", emptyList()))
    SearchWords.searched("測詞甲", t + 1_000_000); SearchWords.searched("測詞乙", t + 1_030_000)
    assertEquals(listOf("測詞乙", "丙丙"), SearchWords.all("测词甲", listOf("丙丙", "測詞乙")))
    SearchWords.hide("丙丙")
    assertEquals(listOf("測詞乙"), SearchWords.all("測詞甲", listOf("丙丙")))
    SearchWords.forget()
  }
  @Test fun noChapters() = runBlocking {
    val nav = "<a href='/'>首页</a><a href='/tongren/'>同人小说</a><h1>書(1-1377)</h1><a href='/txt/2-7.html'>txt下载</a>"
    assertEquals("https://n.test/txt/2-7.html", NoChapters.find(StrResponse("https://n.test/tongren/7.html", nav))?.txt)
    assertNull(NoChapters.find(StrResponse("https://n.test/tongren/7.html", "$nav<a href='/7/1.html'>第1节</a>")))
    stub = { ok(nav) }
    val s = src("bookSourceUrl" to "https://n.test", "bookSourceName" to "n", "ruleToc" to mapOf("chapterList" to ".book_list a", "chapterName" to "text", "chapterUrl" to "href"))
    try { BookLoader.update(Book(name = "書", bookUrl = "https://n.test/tongren/7.html", origin = "https://n.test"), s, w); fail() } catch (e: Exception) { assertTrue("$e", e is NoChapters) }
  }
  @Test fun changeSource() {
    assertEquals(1, ChangeSource.score(Book(name = "甲/乙", type = 2), Book(name = "甲/乙（全彩）")))
    assertEquals(2, ChangeSource.score(Book(name = "斩神", author = "三九"), Book(name = "斬神", author = "三九音域")))
    val toc = listOf("序", "第1章 起", "第二章 承", "第3章 轉").mapIndexed { i, t -> Chapter(t, "$i", i) }
    assertEquals(listOf(2, 3, 3), listOf(ChangeSource.match("第二章　承！", 9, toc), ChangeSource.match("第3章 別名", 0, toc), ChangeSource.match("", 9, toc)))
  }
  @Test fun download() = runBlocking {
    val h = "https://dl.test"
    val s = src("bookSourceUrl" to h, "ruleContent" to mapOf("content" to "p@textNodes", "nextContentUrl" to "a.next@href"))
    stub = { r -> if (r.path == "/3") Reply(500, emptyMap(), ByteArray(0)) else ok(if (r.path == "/1") "<p>一上</p><a class=next href=/1b>下一頁</a>" else if (r.path == "/1b") "<p>一下</p>" else "<p>第${r.path}章</p>") }
    val b = Book(name = "下", bookUrl = "$h/b", origin = h)
    val toc = (1..6).map { Chapter("$it", "$h/$it", it - 1) }
    assertEquals("《下》下載完成" to "成功 5 章，失敗 1 章（可以再下載一次補上）", Downloader.run(b, s, toc))
    assertEquals(5, ChapterStore.cached(b).size)
    assertEquals(listOf(Block.Text("一上"), Block.Text("一下")), ChapterStore.load(b, null, toc, 0, w))
    ChapterStore.clear(b)
    assertEquals(0, ChapterStore.cached(b).size)
  }
}
