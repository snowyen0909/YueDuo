package com.yueduo.reader

import com.yueduo.reader.core.*
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

/** 淨化、替換章節、目錄規則、匯出；和 iOS 版同樣的資料、同樣的答案 */
class ToolsTest {
  @Before fun setUp() {
    Paths.root = File.createTempFile("yueduo", "").also { it.delete(); it.mkdirs() }
    Res.open = { File("../../swift/Core/Resources/$it").inputStream() }
    Prefs.load()
    Backup.forget()
  }

  @Test fun replaceRules() {
    val b = Book(name = "甲", origin = "https://a.test")
    fun t(vararg s: String) = s.map { Block.Text(it) }
    assertEquals(3, ReplaceRules.add("""[{"id":1,"name":"a","pattern":"廣告(\\d)","replacement":"[$1]","isRegex":true,"order":2},{"id":2,"pattern":"停用","isEnabled":false},{"id":"x","name":"題","pattern":"求票","scope":"甲","scopeTitle":true,"scopeContent":false,"extra":7},{"name":"空"}]"""))
    assertEquals(listOf(Block.Text("看[1]停用"), Block.Image("i"), Block.Text("[2]")), ReplaceRules.content(b, t("看廣告1停用") + Block.Image("i") + t("廣告2")))
    assertEquals("第一章", ReplaceRules.title(b, "第一章求票"))
    assertEquals("別本書不套用", "第一章求票", ReplaceRules.title(b.copy(name = "乙"), "第一章求票"))
    assertTrue("沒用到的欄位留著", "\"extra\": 7" in ReplaceRules.export(ReplaceRules.all) || "\"extra\":7" in ReplaceRules.export(ReplaceRules.all))
    // 跨段、刪掉整段
    ReplaceRules.save(listOf(ReplaceRule(9, pattern = "^本章未完.*$", isRegex = true), ReplaceRule(10, pattern = "甲\n乙", replacement = "丙")))
    assertEquals(t("丙", "尾"), ReplaceRules.content(b, t("甲", "乙", "本章未完，請翻頁", "尾")))
    assertEquals("本機 TXT 保留空行", t("丙", "", "尾"), ReplaceRules.content(b, t("甲", "乙", "本章未完", "尾"), true))
    assertFalse(ReplaceRule(1, pattern = "(", isRegex = true).valid)
    // 書源範圍
    ReplaceRules.save(listOf(ReplaceRule(1, pattern = "x", scope = "https://a.test")))
    assertEquals(ReplaceRule.Kind.SOURCE, ReplaceRules.all[0].kind)
    assertEquals("", ReplaceRules.content(b, t("x"), true).joinToString("") { (it as Block.Text).s })
    assertEquals(0, ReplaceRules.add("不是規則"))
  }

  @Test fun chapterPatches() {
    val b = Book(name = "書", bookUrl = "https://p.test/1", origin = "s")
    val raw = listOf("第一章 甲", "第二章 乙", "第四章 丁").mapIndexed { i, t -> Chapter(t, "u$i", i) }
    val docs = listOf("第二章 未刪減.txt" to "第二章的完整正文，字數要多一點才像真的。", "第三章 補回.txt" to "第三章的正文。", "番外 小故事.txt" to "番外的正文。").flatMap { ChapterDoc.read(it.first, it.second.toByteArray()) }
    assertEquals(listOf(2, 3, null), docs.map { it.num })
    val plan = ChapterPatches.plan(docs, raw)
    assertEquals(listOf(true, false, false), plan.map { it.replaces })
    assertEquals(1 to 2, ChapterPatches.apply(b, plan, raw))
    val toc = ChapterPatches.toc(b, raw)
    assertEquals(listOf("第一章 甲", "第二章 乙", "第三章 補回", "第四章 丁", "番外 小故事"), toc.map { it.title })
    assertEquals("重複合併不會多插", toc, ChapterPatches.toc(b, toc))
    fun load(i: Int) = kotlinx.coroutines.runBlocking { ChapterStore.load(b, null, toc, i, ScriptWorker.reader) }
    assertEquals(listOf(Block.Text("第三章的正文。")), load(2))
    assertEquals(listOf(Block.Text("第二章的完整正文，字數要多一點才像真的。")), load(1))
    // 存目錄不會把插入的存進去，讀出來又合併
    ChapterStore.saveToc(b, toc)
    assertEquals(toc, ChapterStore.loadToc(b))
    // 換源後網址不同，仍用章號對上
    val n = b.copy(bookUrl = "https://q.test/9")
    ChapterPatches.move(b, n)
    assertNotNull(ChapterPatches.replacement(n, Chapter("第二章 另一站的標題", "zz", 1)))
    assertEquals(113, ChapterDoc.number("第一百十三章"))
    assertEquals(216, ChapterDoc.range("第214-216章")?.second)
    // 重開 App 後還在
    ChapterPatches.reload()
    assertEquals(3, ChapterPatches.of(b).size)
    ChapterPatches.clear(b)
    assertEquals(3, ChapterPatches.toc(b, toc).size)
  }

  @Test fun chapterFiles() {
    fun zip(vararg f: Pair<String, ByteArray>, cs: java.nio.charset.Charset = Charsets.UTF_8) = ByteArrayOutputStream().also { o -> ZipOutputStream(o, cs).use { z -> f.forEach { (n, d) -> z.putNextEntry(ZipEntry(n)); z.write(d); z.closeEntry() } } }.toByteArray()
    val docx = zip("word/document.xml" to """<w:document xmlns:w="w"><w:body><w:p><w:r><w:t>第一段</w:t></w:r><w:r><w:t xml:space="preserve"> 續</w:t></w:r></w:p><w:p><w:r><w:t>第二段</w:t><w:br/><w:t>換行</w:t></w:r></w:p></w:body></w:document>""".toByteArray())
    assertEquals("第一段 續\n第二段\n換行", ChapterDoc.read("第5章.docx", docx)[0].text)
    // Windows 打包、檔名是 GBK 的壓縮包
    val l = ChapterDoc.read("包.zip", zip("第一章 开头.txt" to "內容一".toByteArray(), "第二章 继续.docx" to docx, cs = Charsets2.gb18030))
    assertEquals(listOf("第一章 开头" to 1, "第二章 继续" to 2), l.map { it.title to it.num })
    assertEquals(listOf("第三章 測試"), ChapterDoc.read("包.zip", zip("第三章 測試.txt" to "內容".toByteArray())).map { it.title })
    assertEquals("甲乙\n{丙}", ChapterDoc.read("a.rtf", "{\\rtf1{\\fonttbl{\\f0 Arial;}}\\u30002?\\u20057?\\par \\{\\u19993?\\}}".toByteArray())[0].text)
    val body = "這是一段夠長的正文，拿來測試自動拆章功能。"
    assertEquals(listOf(1, 2), ChapterDoc.read("合集.txt", "第一章 甲\n$body\n第二章 乙\n$body".toByteArray()).map { it.num })
  }

  @Test fun tocRules() {
    val n = TocRules.all.size
    assertTrue(n > 5)
    assertEquals(1 to 1, TocRules.add("""[{"name":"我的","rule":"^= (.*) =$","replacement":"$1","enable":true},{"name":"${TocRules.all[1].name}","rule":"^x$"}]"""))
    assertEquals(n + 1, TocRules.all.size)
    val r = TocRules.all.last()
    assertEquals(listOf("起", "承"), r.titles("= 起 =\n內文\n= 承 =\n內文").map { it.second })
    assertEquals("我的", TocRules.pick("= 起 =\n內文\n= 承 =\n內文\n= 轉 =")?.name)
    TocRules.save(TocRules.all.reversed())
    assertEquals("我的", TocRules.all.first().name)
    TocRules.save(null)
    assertEquals(n, TocRules.all.size)
  }

  @Test fun export() {
    val b = Book(name = "測<試>&書", author = "某人", bookUrl = "https://e.test/1", origin = "s")
    val toc = (1..3).map { Chapter("第${it}章", "c$it", it - 1) }
    ChapterStore.saveToc(b, toc)
    for (c in toc.take(2)) File(ChapterStore.dir(b), c.url.md5 + ".txt").writeSafely("第一段 <&> 文字\n第二段")
    val (l, miss) = BookExport.collect(b, toc)
    assertEquals(2 to 1, l.size to miss)
    val o = ByteArrayOutputStream()
    BookExport.txt(b, l, o)
    assertEquals("測<試>&書\n作者：某人\n\n第1章\n\n　　第一段 <&> 文字\n　　第二段\n\n第2章\n\n　　第一段 <&> 文字\n　　第二段\n\n", o.toString())
    val f = File(Paths.root, "x.epub")
    f.outputStream().use { BookExport.epub(b, l, it) }
    // 自己匯出的自己要讀得回來
    val n = LocalBook.import(f, "x.epub")
    assertEquals("測<試>&書" to "某人", n.name to n.author)
    val t = ChapterStore.loadToc(n)!!
    assertEquals(listOf("第1章", "第2章"), t.map { it.title })
    assertTrue(ChapterStore.content(n, t[0]).contains(Block.Text("第一段 <&> 文字")))
    assertEquals("測試&書.txt", BookExport.fileName(b, "txt"))
  }

  @Test fun history() {
    val now = System.currentTimeMillis()
    ReadingStats.merge(mapOf("days" to mapOf("2026-01-30" to mapOf("s" to 100, "b" to mapOf("u" to 100)), "2026-01-31" to mapOf("s" to 100), "2026-02-01" to mapOf("s" to 90, "b" to mapOf("u" to 20)), "2026-02-03" to mapOf("s" to 90)), "last" to mapOf("u" to now, "v" to 5)))
    assertEquals(listOf("u" to 120, "v" to 0), ReadingStats.history().map { it.url to it.seconds })
    assertEquals(3, ReadingStats.longest)
    ReadingStats.clearHistory()
    assertTrue(ReadingStats.history().isEmpty())
    assertEquals(3, ReadingStats.longest)
    ReadingStats.clearStats()
  }
}
