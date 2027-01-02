package com.yueduo.reader

import com.yueduo.reader.core.*
import com.yueduo.reader.core.Discover.Section.*
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import java.io.File

/** 綜合發現；和 iOS 版同樣的資料、同樣的答案 */
class DiscoverTest {
  @Before fun setUp() {
    Paths.root = File.createTempFile("yueduo", "").also { it.delete(); it.mkdirs() }
    Res.open = { File("../../swift/Core/Resources/$it").inputStream() }
    Prefs.load()
  }
  private fun source(u: String) = BookSource(mapOf("bookSourceUrl" to u))
  private fun kind(t: String, u: String = "/x?page={{page}}") = ExploreKind(t, u)

  @Test fun feeds() {
    assertEquals(setOf(RANK), Discover.sections("🔥熱門榜"))
    assertEquals(setOf(DONE), Discover.sections("完結小說"))
    assertEquals(setOf(DONE, RANK), Discover.sections("完本榜"))
    assertEquals(setOf(FRESH), Discover.sections("最新入库"))
    assertEquals(setOf(FRESH, RANK), Discover.sections("黑馬榜"))
    assertEquals(setOf(PICK), Discover.sections("編輯推薦"))
    assertEquals(setOf(CATEGORY), Discover.sections("玄幻"))
    assertEquals("男頻", Discover.label("── 🔥男頻 ──"))
    val x = Discover.feeds(source("a"), listOf(kind("男頻", ""), kind("玄幻", "/1"), kind("女頻", ""), kind("玄幻", "/2"), kind("言情"), kind("歷史閱讀"), kind("番茄書架")))
    val y = Discover.feeds(source("b"), listOf(kind("玄幻小说"), kind("都市")))
    assertEquals(listOf("玄幻・男頻", "玄幻・女頻", "言情"), x.map { it.title })
    val g = Discover.grouped(x + y)
    assertEquals(listOf("玄幻", "言情", "都市"), g.map { it.name })
    assertEquals(3, g[0].feeds.size)
    fun b(n: String) = Book(name = n, author = "某")
    val m = Discover.merge(listOf(listOf(b("甲"), b("共同的書"), b("丙")), listOf(b("共同的书"), b("丁")), emptyList()))
    assertEquals(listOf("甲", "共同的书", "丁", "丙"), m.map { it.name })
    assertEquals(listOf("戊"), Discover.merge(listOf(listOf(b("甲"), b("戊"))), m.map { Discover.key(it) }.toSet()).map { it.name })
  }

  /** 實際踩到的：輕小說簡介寫到「大明星」，就一直推明朝歷史書 */
  @Test fun precise() {
    fun cut(vararg l: String) = l.runningFold(0) { a, x -> a + x.length }.toSet()
    fun fits(t: String, w: String, vararg l: String) = t.indexOf(w).let { Words.fits(t, cut(*l), it, it + w.length) }
    assertFalse(fits("当红大明星", "大明", "当", "红", "大", "明星"))
    assertFalse(fits("当红大明星", "大明", "当红", "大明星"))
    assertFalse(fits("中原神话", "原神", "中原", "神话"))
    assertTrue(fits("穿越大明当皇帝", "大明", "穿越", "大", "明", "当", "皇帝"))
    assertTrue(fits("成为修仙者", "修仙", "成为", "修仙者"))

    val now = System.currentTimeMillis()
    fun b(n: String, kind: String, intro: String, at: Int = 0) = Book(name = n, author = "作者$n", kind = kind, intro = "$intro。這是一段夠長的簡介，用來避免被當成資料不齊的書扣分。", coverUrl = "c", bookUrl = n, origin = n, lastReadTime = if (at > 0) now else 0, durChapterIndex = at)
    assertEquals(mapOf("历史" to 1.0, "大明" to 0.8), Discover.clues(b("大明馬弓手", "歷史,連載", "建文四年")))
    assertEquals(0.35, Discover.clues(b("甲", "", "她在豪門當保姆"))["豪门"]!!, 0.001)
    assertEquals(0.6, Discover.clues(b("甲", "", "豪門千金，嫁入豪門"))["豪门"]!!, 0.001)
    val shelf = listOf(b("甲", "校園,後宮", "大明永樂年間", 200), b("乙", "後宮,百合", "日常", 150), b("丙", "後宮", "日常", 100), b("丁", "靈異", "日常", 90))
    val taste = Discover.Taste(shelf, now = now)
    assertEquals("后宫", taste.top.first())
    val r = Discover.recommend(listOf(b("大明馬弓手", "", "建文四年，大明邊軍"), b("百合後宮", "後宮,百合", "日常"), b("只有豪門", "豪門", "日常"), b("後宮書", "後宮", "日常")), taste = taste)
    assertEquals("百合後宮", r[0].book.name)
    assertEquals("同類：後宮、百合", r[0].reason)
    assertTrue(r[0].sure)
    assertTrue("三本書都有的題材，一個就夠", r.first { it.book.name == "後宮書" }.sure)
    assertFalse("只有一本簡介提過的題材不能上今日精選", r.first { it.book.name == "大明馬弓手" }.sure)
  }

  @Test fun many() {
    val all = List(40) { source("s$it") }
    fun b(o: String) = Book(name = o, origin = o)
    val shelf = listOf(b("s9"), b("s3"), b("s3"))
    // 書架用過的在前面，其他每天換一批，跳過的不在裡面
    val x = Discover.order(all, shelf, 1) { it == "s7" }.map { it.url }
    val y = Discover.order(all, shelf, 2) { false }.map { it.url }
    assertEquals(listOf("s3", "s9", "s6"), x.take(3))
    assertEquals(39, x.size)
    assertEquals(40, y.toSet().size)
    assertTrue(x[2] != y[2])

    val c = DiscoverCache("discover-test-${System.nanoTime()}.json")
    val t = System.currentTimeMillis()
    fun at(m: Double) = t + (m * 60_000).toLong()
    // 沒有別的書源連得上（沒網路）不算
    for (i in 0..4) c.fail("a", at(i * 20.0))
    assertEquals(null, c.until("a", at(100.0)))
    for (i in 0..2) {
      c.ok("z", at(i * 20.0)); c.fail("a", at(i * 20.0)); c.fail("a", at(i * 20.0 + 0.1))
      assertEquals(i == 2, c.until("a", at(i * 20.0)) != null)
    }
    assertEquals(null, c.until("a", at(3 * 1440.0 + 60)))
    c.revive(setOf("a"))
    assertEquals(null, c.until("a", at(41.0)))

    val f = Discover.feeds(all[1], listOf(kind("推薦", "/1"), kind("熱門榜", "/2"), kind("玄幻", "/3")))
    assertEquals(null, c.feeds(all[1], "h"))
    c.put(all[1], "h", f, t)
    assertEquals(f.map { it.id to it.sections }, c.feeds(all[1], "h", at(1.0))?.map { it.id to it.sections })
    assertEquals(null, c.feeds(all[1], "改過", at(1.0)))
    assertEquals(null, c.feeds(all[1], "h", at(8 * 1440.0)))
    val d = DiscoverBoard(0, 1, listOf(f, Discover.feeds(all[2], listOf(kind("玄幻小說", "/1"), kind("人氣榜", "/2")))))
    assertEquals(listOf("推薦", "人氣榜"), d.lead.map { it.title })
    assertEquals(listOf("s1", "s2"), d.ranks.map { it.origin })
    assertEquals(listOf(2), d.cats.map { it.feeds.size })
    assertEquals(listOf("玄幻", "玄幻小說", "推薦", "人氣榜", "熱門榜"), d.pool.map { it.title })
  }

  @Test fun fresh() {
    fun b(last: String, kind: String = "", words: String = "", name: String = "書") = Book(name = name, lastChapter = last, kind = kind, wordCount = words)
    assertEquals(true, Discover.fresh(b("第35章 開始")))
    assertEquals(false, Discover.fresh(b("番茄 第14276章 大道境")))
    assertEquals(103, Discover.chapter(b("第一百零三章 夜")))
    assertEquals(12, Discover.chapter(b("第十二回")))
    assertEquals(false, Discover.fresh(b("第20章", "已完結")))
    assertEquals(true, Discover.fresh(b("序", "", "12.5万字")))
    assertEquals(false, Discover.fresh(b("序", "", "3200000")))
    assertNull(Discover.fresh(b("2026-12-20", "", "3.2M")))
    assertEquals(true, Discover.finished(b("", name = "伏天氏(全本)")))
    assertEquals(false, Discover.finished(b("", "玄幻,連載中")))
    assertNull(Discover.finished(b("", "玄幻")))
    assertEquals(9.4, Discover.rating(b("", "連載中,9.4,玄幻"))!!, 0.0)
    assertNull(Discover.rating(b("", "連載中,2026,玄幻")))
  }

  @Test fun recommend() {
    fun b(n: String, au: String, kind: String = "", origin: String = "a", intro: String = "", read: Long = 0, at: Int = 0) = Book(name = n, author = au, kind = kind, origin = origin, intro = intro, lastReadTime = read, durChapterIndex = at, bookUrl = n)
    val now = System.currentTimeMillis()
    val taste = Discover.Taste(listOf(b("常看的", "老作者", "玄幻,連載", read = now, at = 300), b("沒翻過", "別人", "都市")), now = now)
    assertEquals("玄幻", taste.top[0])
    val l = listOf(b("普通", "甲", "歷史"), b("都市書", "乙", "都市"), b("玄幻書", "丙", "玄幻小說,完結"), b("新書", "老作者"), b("常看的", "老作者"), b("沒標題材", "丁", intro = "一個玄幻世界的故事，玄幻迷別錯過"))
    val r = Discover.recommend(l, taste = taste)
    val names = r.map { it.book.name }
    assertEquals("同作者最優先", "新書", names[0])
    assertFalse("常看的" in names)
    assertTrue(names.indexOf("玄幻書") < names.indexOf("都市書"))
    assertTrue("簡介看得出題材也算", names.indexOf("沒標題材") < names.indexOf("都市書"))
    assertEquals("普通", names.last())
    assertEquals("常看的", r.first { it.book.name == "玄幻書" }.why)
    assertEquals("書架是空的就照原順序", l.map { it.name }, Discover.recommend(l, taste = Discover.Taste(emptyList())).map { it.book.name })
    val many = (0..5).map { b("一$it", "x$it", "玄幻") } + b("二", "y", "玄幻", "b")
    assertTrue(Discover.recommend(many, taste = taste).indexOfFirst { it.book.origin == "b" } < 3)
    val picks = (0 until 20).map { Discover.Pick(b("$it", "z")) }
    assertEquals(listOf("5", "6", "7", "8", "9"), Discover.today(picks, day = 1).map { it.book.name })
    assertEquals(listOf("0", "1", "2", "3", "4"), Discover.today(picks, day = 3).map { it.book.name })
  }

  /** 實際踩到的：只有「穿越」相同不算同類；評分高、有封面的要在前面 */
  @Test fun quality() {
    val now = System.currentTimeMillis()
    fun b(n: String, kind: String = "", intro: String = "", cover: Boolean = true, read: Long = 0) = Book(name = n, author = "作者$n", kind = kind, intro = intro + "這是一段夠長的簡介，用來避免被當成資料不齊的書扣分。", coverUrl = if (cover) "c" else "", bookUrl = n, origin = n, lastReadTime = read)
    val taste = Discover.Taste(listOf(b("黑塔女士，什麼叫我也待開發？", "", "穿越到星穹鐵道", read = now), b("人在木葉，開局簽到", "", "穿越火影", read = now)))
    val r = Discover.recommend(listOf(b("大明：寒門輔臣", "連載中,9.8,歷史", "穿越為大明書生"), b("流螢今天也想退役", "連載中,7.1"), b("知更鳥的經紀人", "連載中,9.5"), b("宇智波的日常", "連載中,9.5", cover = false)), taste = taste)
    assertEquals("大明：寒門輔臣", r.last().book.name)
    assertEquals("", r.last().why)
    assertEquals("知更鳥的經紀人", r[0].book.name)
    assertEquals("黑塔女士，什麼叫我也待開發？", r[0].why)
    Discover.dislike(b("知更鳥的經紀人"))
    assertTrue(Discover.recommend(listOf(b("知更鳥的經紀人")), taste = Discover.Taste(listOf(b("黑塔", read = now)), Discover.disliked)).isEmpty())
  }

  @Test fun aidoku() {
    val s = AidokuSource("zh.x", "漫畫站")
    fun f(t: String, n: String, o: List<String>, ids: List<String> = emptyList()) = AidokuFilter(n, t, n, o, ids)
    val l = Discover.feeds(s, listOf(AListing("hot", "排行榜", 0), AListing("day", "每日更新", 0), AListing("x", "站長的話", 0)),
      listOf(f("select", "狀態", listOf("全部", "連載中", "已完結"), listOf("all", "a", "b")), f("multi-select", "Genre", listOf("Action", "戀愛"), listOf("1", "2")), f("select", "字母", listOf("A", "B")), f("sort", "排序", listOf("人氣"))), emptyList())
    assertEquals(listOf("排行榜", "每日更新", "站長的話", "已完結", "Action", "戀愛"), l.map { it.title })
    assertEquals(listOf(setOf(RANK), setOf(FRESH), setOf(PICK), setOf(DONE), setOf(CATEGORY), setOf(CATEGORY)), l.map { it.sections })
    assertEquals("动作", l[4].key)
    assertEquals(listOf(AFilter.Select("狀態", "b")), Discover.filters(l[3].url))
    assertEquals(listOf(AFilter.Multi("Genre", listOf("2"), emptyList())), Discover.filters(l[5].url))
    assertTrue("要能往下捲載入下一頁", l.all { "page" in it.url })
    assertEquals(listOf("戀愛", "全部"), Discover.feeds(s, emptyList(), listOf(f("select", "類型", listOf("全部", "戀愛"))), emptyList()).map { it.title })
    val w = Discover.wrap(s)
    assertEquals(listOf("aidoku:zh.x", "漫畫站", 2), listOf(w.url, w.name, Discover.type(w)))
  }

  @Test fun blockAndLimit() {
    val l = listOf(source("a"), source("b"))
    Discover.block(setOf("b"), true)
    assertEquals(listOf("a"), Discover.chosen(l, 0).map { it.url })
    Discover.block(setOf("b"), false)
    assertEquals(2, Discover.chosen(l, 0).size)
    val t = System.currentTimeMillis()
    runBlocking { assertTrue(runCatching { Discover.limited(1) { delay(9000); 1 } }.isFailure) }
    assertTrue(System.currentTimeMillis() - t < 4000)
  }
}
