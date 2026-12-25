package com.yueduo.reader

import com.yueduo.reader.core.*
import com.yueduo.reader.reader.Curl
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import java.io.File
import java.util.Base64
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

/** 和 iOS 版的核心測試用同樣的資料、同樣的答案 */
class CoreTest {
  private lateinit var tmp: File
  @Before fun setUp() {
    tmp = File.createTempFile("yueduo", "").also { it.delete(); it.mkdirs() }
    Paths.root = tmp
    Res.open = { File("../../swift/Core/Resources/$it").inputStream() }
    Prefs.load()
  }
  private fun put(name: String, b: ByteArray) = File(tmp, "in-" + name.hashCode()).also { it.writeBytes(b) }

  /** 全形 20、半形 10；代理對算在第一個 */
  private class Fake(val s: PageStyle) : Meter {
    override fun widths(s: String, bold: Boolean) = FloatArray(s.length) { val c = s[it]; if (c.isLowSurrogate()) 0f else (if (c.code < 0x2E80 && c !in "—…") 0.5f else 1f) * (if (bold) this.s.big else this.s.fontSize) }
    override fun ascent(bold: Boolean) = (if (bold) s.big else s.fontSize) * 0.88f
    override fun descent(bold: Boolean) = (if (bold) s.big else s.fontSize) * 0.12f
  }
  private fun lay(t: String, b: List<Block>, s: PageStyle, base: Int = 0, raw: Boolean = false, img: Pair<Int, Int>? = null) = Typesetter.layout(t, b, s, Fake(s), base, raw) { img }

  @Test fun localTxt() {
    val t = "前面的簡介有一點長，長到超過三十個字，所以要自成一章，不能直接丟掉不管它。\r\n第一章 起點\r\n　　第一段。\r\n\r\n無縮排的第二段。\r\n第二章 旅程\r\n　　內容。\r\n第三章 終局\r\n　　結束。\r\n"
    val b = LocalBook.import(put("a", t.toByteArray()), "《測試》作者：某人.txt")
    assertEquals("測試", b.name)
    assertEquals("某人", b.author)
    // 同一個檔案在 iOS 版算出來的編號
    assertEquals("local://" + "《測試》作者：某人.txt|${t.toByteArray().size}|測試".md5 + "/《測試》作者：某人.txt", b.bookUrl)
    val toc = ChapterStore.loadToc(b)!!
    assertEquals(listOf("前言", "第一章 起點", "第二章 旅程", "第三章 終局"), toc.map { it.title })
    val c = ChapterStore.content(b, toc[1])
    assertEquals(listOf(Block.Text("第一段。"), Block.Text(""), Block.Text("無縮排的第二段。")), c)
    val l = lay("", c, PageStyle(width = 300f, height = 400f), raw = true)
    assertEquals(l.text.indexOf("無縮排"), l.pos(6))
    assertFalse(ChapterStore.missing(b))
    val g = LocalBook.import(put("g", "第一章 甲\n内容一\n第二章 乙\n内容二".toByteArray(Charsets2.gb18030)), "國標.txt")
    assertEquals(2, g.totalChapters)
    val n = LocalBook.resplit(b, TocRule("只認第二章", "^第二章.*$"))
    assertEquals(listOf("前言", "第二章 旅程"), ChapterStore.loadToc(n)!!.map { it.title })
    ChapterStore.remove(b)
    assertTrue(ChapterStore.missing(b))
  }

  @Test fun txtWithoutTitles() {
    val b = LocalBook.import(put("n", (1..900).joinToString("\n") { "這是沒有章節標題的第 $it 行文字內容，請照長度拆開。" }.toByteArray()), "無題.txt")
    val l = ChapterStore.loadToc(b)!!
    assertEquals("第 1 段", l[0].title)
    assertTrue(l.size in 3..5)
  }

  private val png = Base64.getDecoder().decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")

  @Test fun epub() {
    val f = File(tmp, "t.epub")
    ZipOutputStream(f.outputStream()).use { z ->
      fun add(p: String, d: ByteArray) { z.putNextEntry(ZipEntry(p)); z.write(d); z.closeEntry() }
      add("META-INF/container.xml", """<container><rootfiles><rootfile full-path="OEBPS/c.opf"/></rootfiles></container>""".toByteArray())
      add("OEBPS/c.opf", """<package xmlns:opf="x"><metadata><dc:title>測試書</dc:title><dc:creator>某人</dc:creator><meta name="cover" content="封"/></metadata>
        <manifest><item id="封" href="Images/封面.png" media-type="image/png"/><item id="a" href="Text/%E7%94%B2.xhtml" media-type="application/xhtml+xml"/>
        <item id="b" href="Text/乙.xhtml" media-type="application/xhtml+xml"/><item id="n" href="toc.ncx" media-type="application/x-dtbncx+xml"/></manifest>
        <spine><itemref idref="a"/><itemref idref="b"/></spine></package>""".toByteArray())
      add("OEBPS/toc.ncx", """<ncx><navMap><navPoint><navLabel><text>第一章</text></navLabel><content src="Text/甲.xhtml"/></navPoint></navMap></ncx>""".toByteArray())
      add("OEBPS/Images/封面.png", png)
      add("OEBPS/Text/甲.xhtml", """<html><head><title>x</title></head><body><p>看<ruby>漢字<rt>かんじ</rt></ruby>。</p><p><img src="../Images/封面.png"/></p></body></html>""".toByteArray())
      add("OEBPS/Text/乙.xhtml", "<html><body><h2>第二章 續</h2><p>內容<br/>下一行</p></body></html>".toByteArray())
    }
    val b = LocalBook.import(f, "t.epub")
    assertEquals("測試書", b.name)
    assertEquals("cover:local", b.coverUrl)
    val toc = ChapterStore.loadToc(b)!!
    assertEquals(listOf("第一章", "第二章 續"), toc.map { it.title })
    assertEquals(listOf(Block.Text("看漢字。"), Block.Image("OEBPS/Images/封面.png")), ChapterStore.content(b, toc[0]))
    assertEquals(3, ChapterStore.content(b, toc[1]).size)
    assertThrows(AppError::class.java) { LocalBook.import(put("bad", "不是壓縮檔".toByteArray()), "bad.epub") }
  }

  @Test fun chinese() {
    assertEquals("頭髮和發現，滑鼠裡面", ChineseConvert.convert("头发和发现，鼠标里面", "s2tw"))
    assertEquals("头发与资料夹", ChineseConvert.convert("頭髮與資料夾", "t2s"))
    assertEquals("不變😀", ChineseConvert.convert("不變😀", ""))
  }

  @Test fun pagesCoverAllText() {
    val s = PageStyle(width = 300f, height = 400f, kern = 0.4f)
    val b = List(60) { Block.Text("這是第 $it 段，「裡面有標點」、英文 hello world 與數字 12345，還有表情😀和更長一點的句子好讓它換行。") } + Block.Image("x")
    val l = lay("標題", b, s, img = 800 to 600)
    assertTrue(l.pages.size > 10)
    assertEquals(0, l.pages[0].start)
    var at = 0
    for ((k, p) in l.pages.withIndex()) {
      assertEquals(k, l.page(p.start))
      for (n in p.lines) {
        assertEquals("每個字都要排到", at, n.start)
        at = n.end + if (l.text[n.end] == '\n') 1 else 0
        assertTrue("超出右邊：${n.xs.last()}", n.xs.last() <= s.width + 1f)
        assertTrue("超出下面", n.bottom <= s.height + 1f)
        assertFalse("行首標點", n.end > n.start && n.start > 0 && l.text[n.start - 1] != '\n' && l.text[n.start] in "，。、」！？")
        assertFalse("行尾開引號", l.text[n.end - 1] in "「『（")
        assertFalse("拆開表情", l.text[n.start].isLowSurrogate())
        if (n.start > 0 && l.text[n.start - 1] != '\n') assertFalse("拆開英文字", Breaks.word(l.text[n.start - 1]) && Breaks.word(l.text[n.start]))
        // 不是段落最後一行就要對齊右邊
        if (l.text[n.end] != '\n') assertEquals(s.width, n.xs.last(), 1f)
      }
      for (i in p.pics) at = i.start + 2
    }
    assertEquals(l.length, at)
    assertEquals(1, l.pages.last().pics.size)
    // 位置往返
    for (p in l.pages) assertEquals(p.start, if (l.text[p.start] == '\uFFFC') p.start else l.pos(l.ext(p.start)).also { if (p.start == 0) return@also })
  }

  @Test fun positionsMatchIos() {
    // 每段：兩個全形空白＋文字＋換行
    val l = lay("章名", listOf(Block.Text("甲乙丙"), Block.Text("丁戊")), PageStyle(width = 300f, height = 400f))
    val a = l.text.indexOf("甲")
    assertEquals(0, l.ext(a))
    assertEquals(3, l.ext(a + 1))
    assertEquals(6, l.ext(l.text.indexOf("丁")))
    assertEquals(l.text.indexOf("戊"), l.pos(9))
  }

  @Test fun hitTest() {
    val l = lay("", listOf(Block.Text("一二三四五六七八九十".repeat(6))), PageStyle(width = 200f, height = 400f))
    val p = l.pages[0]
    assertEquals(0, p.index(45f, 5f))
    assertEquals(1, p.index(65f, 5f))
    assertEquals(l.length - 2, p.index(9999f, 9999f))
    assertEquals(2, p.rects(0, 12).size)
  }

  @Test fun longUrlDoesNotHang() {
    val l = lay("", listOf(Block.Text("https://" + "a".repeat(500)), Block.Text("……".repeat(200)), Block.Text("")), PageStyle(width = 100f, height = 200f))
    assertTrue(l.pages.size > 5)
    assertTrue(lay("", emptyList(), PageStyle(width = 100f, height = 200f)).pages.size == 1)
    assertTrue(lay("很長的章名".repeat(30), emptyList(), PageStyle(width = 5f, height = 5f)).pages.isNotEmpty())
  }

  @Test fun dashesStayTogether() {
    val s = PageStyle(width = 200f, height = 900f, kern = 1f)
    val l = lay("", listOf(Block.Text("一二三四五六七——八九十甲乙丙丁戊己庚辛壬——癸……子丑寅卯辰巳午未申酉戌亥")), s)
    for (n in l.pages[0].lines) for (k in 1 until n.end - n.start) if (l.text[n.start + k] == '—' && l.text[n.start + k - 1] == '—') assertEquals(20f, n.xs[k] - n.xs[k - 1], 0.01f)
    assertTrue(l.pages[0].lines.none { it.start > 0 && l.text[it.start] in "—…" })
  }

  @Test fun curlGeometry() {
    val c = Curl(1000f, 2000f)
    c.set(1000f, 0.5f)
    for (m in listOf(c.front, c.back)) assertTrue((0 until m.n).all { kotlin.math.abs(m.xy[it * 2] - m.uv[it * 2]) < 2 })
    // 右緣跟著手指
    for (x in listOf(800f, 400f, 0f, -300f)) {
      c.set(x, 0f)
      val d = 1000f - c.a
      assertEquals(x, c.a + c.map(d), 3f)
    }
    // 翻完整張離開畫面
    for (t in listOf(-1f, 0f, 1f)) {
      c.set(c.end, t)
      assertTrue((0 until c.front.n).all { c.front.xy[it * 2] <= 1f } && (0 until c.back.n).all { c.back.xy[it * 2] <= 1f })
    }
    c.set(300f, 1f)
    assertTrue(c.front.n < 1190 && c.back.n < 1190)
  }

  @Test fun saveAndLoad() {
    Prefs.merge(mapOf("fontSize" to 21.0, "chineseConvert" to "t2s"))
    JsonFile.flushAll()
    Prefs.load()
    assertEquals(21.0, Prefs.num("fontSize"), 0.0)
    assertEquals("t2s", ChineseConvert.mode)
    val b = Book(name = "甲", origin = "local", bookUrl = "local://x/甲.txt", durChapterPos = 12, lastReadTime = 1766640000000)
    assertEquals(b, Book.of(Json.parse(toJson(b.json()).toString()).asMap()))
  }
}
