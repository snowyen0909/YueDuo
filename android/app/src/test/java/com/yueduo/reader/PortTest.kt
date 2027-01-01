package com.yueduo.reader

import com.yueduo.reader.core.*
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import java.io.File
import kotlin.math.abs
import kotlin.math.sin

/** 2.4.0 從 iOS 搬過來的部分；和 iOS 版同樣的資料、同樣的答案 */
class PortTest {
  @Before fun setUp() {
    Paths.root = File.createTempFile("yueduo", "").also { it.delete(); it.mkdirs() }
    Res.open = { File("../../swift/Core/Resources/$it").inputStream() }
    Prefs.load()
    KvStore.load()
  }
  private val now = System.currentTimeMillis()
  private fun book(n: String, kind: String, read: Long = 0, at: Int = 0, total: Int = 0) = Book(name = n, author = "作者$n", kind = kind, bookUrl = n, origin = n, lastReadTime = read, durChapterIndex = at, totalChapters = total)

  @Test fun habits() {
    val old = now - 30 * 86_400_000L
    assertEquals(listOf("历史", "科幻"), Discover.Taste(listOf(book("A", "歷史", now, 50), book("B", "科幻", now, 60)), seconds = mapOf("A" to 36000)).top)
    assertTrue(Discover.dropped(book("C", "", old, 3, 500), 300))
    assertFalse("短篇", Discover.dropped(book("C", "", old, 3, 12), 300))
    assertFalse("看很久", Discover.dropped(book("C", "", old, 3, 500), 7200))
    assertFalse("剛開始看", Discover.dropped(book("C", "", now, 3, 500), 60))
    assertEquals(listOf("历史"), Discover.Taste(listOf(book("A", "歷史", now), book("C", "靈異", old, 2, 900))).top)
    assertEquals("移出書架但看很久的也算", listOf("军事"), Discover.Taste(emptyList(), past = listOf(book("D", "軍事", now), book("E", "體育", now)), seconds = mapOf("D" to 9000, "E" to 900)).top)
    val two = Discover.Taste(List(8) { book("歷$it", "歷史", now, 200) } + List(2) { book("靈$it", "靈異", now, 200) })
    assertEquals(0.2, two.groups["灵异"] ?: 0.0, 0.01)
    val l = List(30) { book("史$it", "歷史") } + List(30) { book("鬼$it", "靈異") }
    val n = Discover.recommend(l, taste = two).take(16).count { it.book.kind == "靈異" }
    assertTrue("少數口味要有幾本，但不能反客為主：$n", n in 2..7)
    val s = Discover.Seen()
    assertEquals(1.0, s.fade(100), 0.0)
    s.show(100); s.show(100)
    assertEquals(1.0, s.fade(100), 0.0)
    assertEquals(0.75, s.fade(101), 0.0)
    s.show(101); s.show(102)
    assertEquals(0.0, s.fade(103), 0.0)
    assertEquals(1.0, s.fade(140), 0.0)
    val k = Discover.key(l[0])
    assertFalse(Discover.recommend(l, fades = mapOf(k to 0.0), taste = two).any { Discover.key(it.book) == k })
    Discover.shown(listOf(l[0]))
    Discover.opened(l[0]); Discover.opened(l[1])
    assertEquals(setOf(k), Discover.fades.keys)
  }
  @Test fun picks() {
    val f = Discover.feeds(BookSource(mapOf("bookSourceUrl" to "a", "bookSourceName" to "甲")), listOf("編輯推薦", "個性推薦(番茄)", "猜你喜歡", "熱門榜", "歷史", "靈異").map { ExploreKind(it, "/$it") })
    assertEquals(listOf("個性推薦(番茄)", "猜你喜歡"), Discover.picks(f).map { it.title })
    assertEquals(listOf("個性推薦(番茄)", "猜你喜歡", "靈異", "熱門榜"), Discover.favorites(f, Discover.Taste(listOf(book("A", "靈異", now, 90)))).map { it.title })
    val l = listOf(book("我", "靈異"), book("無關", "體育"), book("一樣", "靈異,懸疑"), book("有點像", "靈異,都市"), book("在書架", "靈異"))
    assertEquals(listOf("一樣", "有點像"), Discover.similar(book("我", "靈異,懸疑"), l, have = setOf(Discover.key(l[4]))).map { it.name })
  }
  @Test fun info() {
    assertEquals(Discover.Info("連載中", "162 萬", "11/20", 9.2, listOf("玄幻", "熱血")), Discover.info(book("a", "連載中,9.2,玄幻 熱血,162.5 万字,2026-11-20 10:11:12"), 2026))
    val j = Discover.info(book("a", "已完結|0分|1.62 万字|都市|都市|2025年3月2日|3天前"), 2026)
    assertEquals(listOf("完結", "1.6 萬", "2025/3/2"), listOf(j.state, j.words, j.updated))
    assertNull(j.rating)
    assertEquals("都市", j.tags[0])
    assertEquals(Discover.Info(), Discover.info(book("a", "")))
  }
  @Test fun borrow() {
    val b = book("無名", "連載")
    assertTrue(Discover.vague(b))
    val r = Discover.borrow(b, listOf(book("別本", "體育").copy(author = b.author), book("無名", "靈異,懸疑").copy(author = b.author)))
    assertFalse(Discover.vague(r))
    assertFalse("體育" in r.kind)
    assertEquals(listOf("乙", "甲"), Discover.usual(listOf("甲", "乙").map { BookSource(mapOf("bookSourceUrl" to it)) }, listOf(Book(origin = "乙"))).map { it.url })
  }
  @Test fun tuning() {
    val t = Discover.Taste(listOf(book("A", "靈異", now, 90), book("B", "歷史", now, 90)))
    t.adjust(mapOf("灵异" to 0.0, "科幻" to 2.0))
    assertEquals(setOf("历史", "科幻"), t.top.toSet())
    assertEquals(listOf("B"), t.rows.first { it.tag == "历史" }.books)
    val l = List(12) { book("史$it", "歷史") }
    val p = Discover.recommend(l + book("鬼", "靈異") + book("科", "科幻"), taste = t)
    assertFalse(p.any { it.book.name == "鬼" })
    assertTrue(p.any { it.book.name == "科" })
    val only = Discover.Taste(listOf(book("B", "歷史", now, 90)))
    val m = Discover.mix(Discover.recommend(l + book("新", "體育").copy(coverUrl = "https://x/1.jpg"), taste = only), taste = only)
    assertEquals(7, m.indexOfFirst { it.new == "体育" })
    assertEquals(13, m.size)
    assertEquals("历史", Discover.wishes(only, 0).last().word)
    Discover.tune("历史", 2.0); Discover.tune("都市", 0.0); Discover.tune("都市", 1.0)
    assertEquals(mapOf("历史" to 2.0), Discover.tuning)
  }

  @Test fun fanqie() {
    val shelf = Fanqie.shelf("""{"code":0,"data":{"book_shelf_info":[{"book_id":7143038691944959011,"book_type":0,"group_name":"玄幻"},{"book_id":"2","book_type":"1"},{"book_id":3,"book_type":2},{"book_id":0},{"book_id":5}]}}""")
    assertEquals(listOf("7143038691944959011", "2", "5"), shelf.map { it.id })
    assertEquals(1, shelf[1].type)
    assertTrue(runCatching { Fanqie.shelf("""{"code":-1,"message":"请先登录"}""") }.exceptionOrNull() is Fanqie.NeedLogin)
    assertTrue(runCatching { Fanqie.shelf("<html>") }.exceptionOrNull() is AppError)
    val (h, next) = Fanqie.history("""{"code":0,"data":{"has_more":true,"next_offset":500,"data_list":[{"book_id":9,"book_id_str":"9","read_timestamp_ms":3000},{"book_id":5,"read_timestamp_ms":"9000"},{"book_id":6,"is_delete":true}]}}""")
    assertEquals(listOf("9", "5"), h.map { it.id })
    assertEquals(500, next)
    val p = Fanqie.progress("""{"code":0,"data":[{"book_id":7143038691944959011,"index":0,"item_id":43,"read_timestamp":7},{"book_id":5,"item_id":"0"}]}""")
    assertEquals(Fanqie.Progress("43", 7000), p["7143038691944959011"])
    val ask = Fanqie.ask(shelf + (100 until 160).map { Fanqie.Item("$it") }, p)
    assertEquals(2, ask.size)
    assertTrue("\"7143038691944959011\"" in ask[0] && "\"43\"" in ask[0])
    val d = Fanqie.details("""{"code":0,"data":{"detail_list":[{"book_id":7143038691944959011,"book_name":"甲","item_show_title":"第43章 新章","real_chapter_order":"43","serial_count":"120"},{"book_id":5,"book_name":"乙","item_show_title":"第1章","real_chapter_order":1},{"book_id":2,"book_name":"丙"},{"book_id":9,"book_name":"短劇","genre":205}]}}""")
    val l = Fanqie.merge(shelf, h, p, d)
    assertEquals(listOf("乙", "甲", "丙"), l.map { it.name })
    assertEquals(listOf(43, 120), listOf(l[1].chapter, l[1].total))
    assertEquals(listOf("", "玄幻", ""), l.map { it.group })
    assertFalse(l[0].known)
    assertEquals(42, l[1].book.durChapterIndex)
    assertTrue(Fanqie.sure(l[1], "第43章　新章！", 500) && Fanqie.sure(l[1], "第43章 改名了", 500))
    assertFalse(Fanqie.sure(l[1], "第44章", 120))
    assertEquals(listOf("番茄小說", "乙", "甲"), Fanqie.order(listOf("甲", "乙", "番茄小說").map { BookSource(mapOf("bookSourceUrl" to it, "bookSourceName" to it)) }, mapOf("乙" to 3)).map { it.name })
  }

  @Test fun loudness() {
    val live = Loudness.Live()
    val n = 24000
    val x = ShortArray(n) { (sin(it * 0.1) * 32767 * if (it < n / 2) 0.1 else 0.8).toInt().toShort() }
    val old = x.copyOf()
    // 分段送進來也一樣
    for (i in 0 until n step 960) { val s = x.copyOfRange(i, i + 960); live.run(s, 960, 1, n, 3f); s.copyInto(x, i) }
    assertTrue(x.maxOf { abs(it.toInt()) } <= 32440)
    assertEquals(old[9000] * 3.0, x[9000].toDouble(), 60.0)
    assertTrue(x.drop(n * 3 / 4).maxOf { abs(it.toInt()) } > 29000)
    assertEquals("1.5×", Loudness.label(1.5))
    assertEquals("3×", Loudness.label(3.0))
  }

  @Test fun companion() {
    assertEquals(listOf(5..9, 10..14, 15..17), Companion.blocks(8, 18))
    assertEquals(emptyList<IntRange>(), Companion.blocks(0, 0))
    assertEquals(listOf("一二三", "四五", "六七八九", "十"), Companion.pieces("一二三\n四五\n六七八九十", 4))
    val l = listOf(Companion.Passage(0, "第1章", "林動走進青陽鎮。"), Companion.Passage(1, "第2章", "蕭炎拿出玄重尺。"), Companion.Passage(2, "第3章", "今天天氣很好。"), Companion.Passage(3, "第4章", "林動和林青檀回家。"))
    assertEquals(listOf(0, 3), Companion.search("林动是谁？", l).map { it.chapter })
    assertEquals(emptyList<Any>(), Companion.search("什麼？", l))
    val a = Companion.cite("他是林家的人〔4〕，到過鎮上[1, 4]。亂編〔9〕", l)
    assertEquals("他是林家的人〔1〕，到過鎮上〔2〕〔1〕。亂編", a.text)
    assertEquals(listOf(3, 0), a.sources.map { it.chapter })
    assertEquals("好", AIChat.clean("<think>想\n想</think>\n好"))
    assertEquals("https://a/v1/chat/completions", AIChat.url("https://a/v1/"))
    assertTrue("不要說出" in Companion.askPrompt(book("甲", "")))
  }
  @Test fun aiPick() {
    val r = AIPick.parse("好的\n```json\n{\"reply\":\"來了\",\"books\":[{\"name\":\"《末日樂園》\",\"author\":\"甲\",\"type\":\"小說\",\"why\":\"w\"},{\"name\":\"末日乐园\"},{\"name\":\"某漫\",\"type\":\"漫畫\"}],\"words\":[\"末世\",\"\"]}\n```")
    assertEquals("來了", r.text)
    assertEquals(listOf("末日樂園", "某漫"), r.ideas.map { it.name })
    assertEquals(listOf(0, 2), r.ideas.map { it.kind })
    assertEquals(listOf("末世"), r.words)
    assertEquals("抱歉", AIPick.parse("抱歉").text)
    fun b(n: String, a: String) = Book(name = n, author = a, bookUrl = n + a)
    val l = listOf(b("末日乐园同人", "甲"), b("末日乐园", "乙"), b("末日乐园", "甲"))
    assertEquals("甲", AIPick.match(r.ideas[0], l)?.author)
    assertNull("同名不同作者", AIPick.match(r.ideas[0], listOf(l[1])))
    val t = Discover.Taste(listOf(book("A", "靈異", now, 90)))
    assertTrue("《A》" in AIPick.ask("q", t))
    assertFalse("《A》" in AIPick.ask("q", null))
  }

  @Test fun novelTrans() {
    assertTrue(NovelTrans.foreign(listOf("彼女は駅の前に立っていた。".repeat(5))))
    assertTrue(NovelTrans.foreign(listOf("She stood in front of the station. ".repeat(5))))
    assertFalse(NovelTrans.foreign(listOf("她站在車站前面，說了一聲 Hello。".repeat(9))))
    val l = listOf(Block.Text("一"), Block.Image("x"), Block.Text(""), Block.Text("二"), Block.Text("三"))
    assertEquals(listOf("一", "", "二", "三"), NovelTrans.source(l))
    val s = NovelTrans.Saved("", mutableListOf("A", "", "B", ""), true)
    assertEquals(listOf(Block.Text("A"), Block.Image("x"), Block.Text(""), Block.Text("B"), Block.Text("三")), NovelTrans.apply(l, s, false, false).first)
    val (b, old) = NovelTrans.apply(l, s, true, false)
    assertEquals(listOf(Block.Text("一"), Block.Text("A"), Block.Image("x"), Block.Text(""), Block.Text("二"), Block.Text("B"), Block.Text("三")), b)
    assertEquals(setOf(0, 4), old)
    assertEquals(listOf(listOf(0, 2), listOf(3)), NovelTrans.chunks(listOf("aaa", "", "bbb", "ccc"), 9, 6))
    assertEquals(listOf("甲", "乙"), Translate.parse("```json\n{\"lines\":[{\"id\":1,\"text\":\"乙\"},{\"id\":0,\"text\":\"甲\"}],\"names\":{\"Tom\":\"湯姆\"}}\n```", 2)?.texts)
    assertEquals(listOf("甲", "乙"), Translate.reply("""[["甲","ja"],["乙","ja"]]""", 2))
    assertNull(Translate.reply("""["甲"]""", 2))
  }

  @Test fun webManga() = runBlocking {
    val u = "https://m.test/c/12.html"
    fun page(x: String) = "<title>第3話_某站</title><img src='/logo.png'><div class='list'>$x</div><a href='/c/13.html'>下一話</a><a href='/b/'>目錄</a>"
    val lazy = page((1..6).joinToString("") { "<div><img src='/img/loading.gif' data-original='//cdn.test/a/$it.jpg'></div>" })
    assertEquals((1..6).map { "https://cdn.test/a/$it.jpg" }, WebManga.images(lazy, u))
    val p = WebReader.analyze(lazy, u)
    assertEquals(listOf("https://m.test/c/13.html", "https://m.test/b/"), listOf(p.next, p.toc))
    assertTrue(!p.nextIsPage && WebManga.looks(lazy, p))
    assertEquals("縮圖列表不是漫畫", emptyList<String>(), WebManga.images(page((1..9).joinToString("") { "<a href='/b/$it'><img src='/t/$it.jpg'></a>" }), u))
    val script = "<body><script>var imgs=[${(1..5).joinToString(",") { "\"https:\\/\\/cdn.test\\/x\\/$it.webp\"" }}]</script></body>"
    assertEquals(5, WebManga.images(script, u).size)
    val novel = "<div id='content'>" + "<p>窗外下著雨，遠處傳來一陣腳步聲，他停了下來。</p>".repeat(60) + "<img src='/i/1.jpg'><img src='/i/2.jpg'><img src='/i/3.jpg'></div>"
    assertFalse("有插圖的小說還是小說", WebManga.looks(novel, WebReader.analyze(novel, u)))
    assertTrue(WebManga.looks((1..5).map { Chapter("第${it}話", "", 0) }))
    assertFalse(WebManga.looks((1..5).map { Chapter("第${it}章 話說", "", 0) }))
    assertEquals(6, WebManga.chapter(Chapter("", u, 0), lazy).lines().size)
  }
  @Test fun webVideo() {
    assertEquals("https://c.test/index.m3u8?k=1", WebVideo.pick("blob:https://v.test/1", listOf("https://ads.test/ads/a.mp4", "https://c.test/index.m3u8?k=1", "https://c.test/720/index.m3u8")))
    assertEquals("https://c.test/a.mp4", WebVideo.pick("https://c.test/a.mp4", listOf("https://c.test/b.m3u8")))
    assertNull(WebVideo.pick("blob:x", listOf("https://c.test/a.js")))
    val (b, l) = WebVideo.book(WebVideo.Hit("https://c.test/index.m3u8?k=1", "https://p.test/play?id=2"), "https://v.test/9", "片名", mapOf("User-Agent" to "UA", "Cookie" to "a=1; b=2"))
    val f = MediaUrl.resolve(l[0].url, b.bookUrl)
    assertEquals("https://c.test/index.m3u8?k=1", f.url)
    assertEquals(mapOf("User-Agent" to "UA", "Cookie" to "a=1; b=2", "Referer" to "https://p.test/play?id=2", "Origin" to "https://p.test"), f.headers)
    WebVideo.save("https://v.test/9", 12000)
    assertEquals(12000, WebVideo.position("https://v.test/9"))
    assertTrue(WebVideo.script("ydPage").contains("ydPage.video(k)"))
  }
  @Test fun zoom() {
    val u = "https://zoom.example.com/a"
    assertEquals(100, WebData.zoom(u))
    WebData.setZoom(u, 150)
    assertEquals(150, WebData.zoom("https://zoom.example.com/b"))
    assertEquals(100, WebData.zoom("https://other.example.com"))
    WebData.setZoom(u, 100)
    assertEquals(100, WebData.zoom(u))
  }

  @Test fun sourceCheck() {
    val a = BookSource(mapOf("bookSourceUrl" to "a"))
    val b = BookSource(mapOf("bookSourceUrl" to "b", "loginUrl" to "https://x/login", "ruleSearch" to mapOf("checkKeyWord" to "劍來")))
    assertEquals(listOf("我的", "重生"), SourceCheck.words(a))
    assertEquals(listOf("劍來", "我的"), SourceCheck.words(b))
    val s = SourceCheck.State.entries.associateBy { it.name }
    assertEquals(s["VERIFY"], SourceCheck.sort(SiteCheck("u", ""), a, "搜尋").state)
    assertEquals(s["FAIL"], SourceCheck.sort(AppError("HTTP 403  https://x"), a, "內文").state)
    assertEquals(s["LOGIN"], SourceCheck.sort(AppError("HTTP 403  https://x"), b, "內文").state)
    assertEquals(s["FAIL"], SourceCheck.sort(AppError("連線逾時"), b, "目錄").state)
    SourceCheck.set("a", SourceCheck.Result(SourceCheck.State.OK, ms = 5))
    SourceCheck.set("b", SourceCheck.Result(SourceCheck.State.FAIL))
    SourceCheck.save(setOf("a"))
    assertEquals(setOf("a"), SourceCheck.all.keys)
    assertTrue("\"state\":\"ok\"" in KvStore.get("sourceCheck")!!)
  }
  @Test fun bubble() {
    val a = ParaComment("3", "u", "")
    val b = ParaComment("1200", "u", "")
    val d = BubbleStyle()
    assertEquals("預設跟原本一樣大", 40.8f, d.size(a, 20f).first, 0.01f)
    assertEquals(21f, d.size(a, 20f).second, 0.01f)
    assertTrue(d.size(a, 20f).first < d.size(b, 20f).first)
    var s = BubbleStyle.of(mapOf("shape" to "tail", "scale" to 9, "color" to 0xFF112233L, "icon" to false, "file" to "../x"))
    assertEquals(1.4, s.scale, 0.0)
    assertEquals("", s.file)
    assertEquals(s, BubbleStyle.of(Json.parse(Json.string(s.json())).asMap()))
    s = s.copy(count = false)
    assertTrue(s.showsIcon)
    assertEquals(s.metrics, s.copy(color = null).metrics)
    s = s.copy(shape = BubbleStyle.Shape.IMAGE, aspect = 2.0)
    assertEquals(s.size(a, 20f).first, s.size(b, 20f).second * 2, 0.01f)
  }

  /** 段評：氣泡接在段落後面，放不下換行；評論卡片佔一塊；位置算法不變 */
  @Test fun comments() {
    val m = object : Meter { override fun widths(s: String, bold: Boolean) = FloatArray(s.length) { 20f }; override fun ascent(bold: Boolean) = 16f; override fun descent(bold: Boolean) = 4f }
    val c = ParaComments.encode(ParaComment("12", "https://x/1", "段評"))
    val card = ParaComments.encode(CommentCard("https://x/2", "神評論", "三則"))
    val st = PageStyle(fontSize = 20f, lineHeight = 1.5f, paraSpacing = 0.5f, width = 200f, height = 400f)
    val l = Typesetter.layout("", listOf(Block.Text("短句$c"), Block.Text("一二三四五六七八$c"), Block.Text(card), Block.Text("尾")), st, m) { null }
    val p = l.pages.single()
    assertEquals(listOf("https://x/1", "https://x/1", "https://x/2"), p.marks.map { it.url })
    assertEquals("兩格縮排加兩個字再空 6", 86f, p.marks[0].box.l, 0.1f)
    assertEquals("放不下就自己一行", 0f, p.marks[1].box.l, 0.1f)
    assertTrue(p.marks[1].box.t > p.lines[1].bottom - 6)
    assertEquals(200f, p.marks[2].box.r - p.marks[2].box.l, 0.1f)
    assertTrue(p.lines.last().top >= p.marks[2].box.b)
    val base = Typesetter.layout("", listOf(Block.Text("短句")), st, m) { null }
    assertEquals(base.ext(1), l.ext(1))
    assertEquals("短句$c".length + 3 + 2, l.ext(l.text.indexOf("一")).let { if (it == "短句$c".length + 3) it + 2 else it })
    assertEquals(p.marks[0], p.mark(90f, p.marks[0].box.t + 3, 2f))
    assertNull(p.mark(30f, 5f, 2f))
  }
}
