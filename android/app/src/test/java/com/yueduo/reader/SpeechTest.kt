package com.yueduo.reader

import com.yueduo.reader.core.*
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test

/** 朗讀、播放網址、漫畫圖片清單：答案和 iOS 版的核心測試相同 */
class SpeechTest {
  @Before fun setUp() { Paths.root = java.io.File.createTempFile("yueduo", "").also { it.delete(); it.mkdirs() } }
  private fun fails(f: () -> Unit) = assertTrue(runCatching(f).isFailure)

  @Test fun edge() {
    assertEquals("2CD23A2CA0B2595A-F3C846C370E05F9CC83ACC5F995C5F5D87A4D0F14CE8936A0F902E64099E38A2", EdgeDrm.token(1_700_000_000.0))
    assertEquals("0919602B5750900A-EC9DD394F23CB5635CF62A0E8E24136DCD32B26D10C543B10082E482D7516397", EdgeDrm.token(1_700_000_399.0))
    assertEquals("B9B5447115B4FD1A-6BB36279F5B3D1B53F84F786AF05C81A86909ABE30E695496BBE88FFAE2E3E83", EdgeDrm.token(1_765_800_000.0))
    assertEquals("Microsoft Server Speech Text to Speech Voice (zh-CN-liaoning, XiaobeiNeural)", EdgeTts.fullName("zh-CN-liaoning-XiaobeiNeural"))
    fails { EdgeTts.fullName("bad_voice") }
    assertEquals(listOf("中", "文", "字"), EdgeTts.chunks("中文字", 4))
    assertEquals(listOf("ab", "&amp;", "cd"), EdgeTts.chunks("ab&cd", 5))
    assertEquals(listOf("hello", "world"), EdgeTts.chunks("hello world", 7))
    assertEquals(false, EdgeTts.builtin.first { it.id == "zh-TW-YunJheNeural" }.female)
    assertEquals("zh-CN-liaoning", EdgeTts.builtin.first { "Xiaobei" in it.id }.locale)
  }
  @Test fun sentences() {
    assertEquals(listOf("天色漸暗，", "街燈亮起來，", "他翻開書。"), Sentences.ranges("天色漸暗，街燈亮起來，他翻開書。").map { it.text })
    assertEquals(listOf("嗯，好吧，我們走。", "喔，"), Sentences.ranges("嗯，好吧，我們走。\n喔，").map { it.text })
    val c = "　　第一段第一句。第二句！\n\n　　他說：「好。」然後" + "很長很長很長，".repeat(30) + "結束。"
    val l = Sentences.ranges(c, 60)
    assertEquals(Sentence(2, "第一段第一句。"), l[0])
    for (s in l) { assertEquals(s.text, c.substring(s.start, s.end)); assertTrue(s.text.length <= 60) }
    assertEquals(listOf("他說：「你好。」然後走了！"), Sentences.parts("他說：「你好。」然後走了！"))
    assertEquals(emptyList<String>(), Sentences.parts("……"))
    assertEquals("掌老去蟲慶", Pronunciation.apply("長老去重慶", listOf("長老" to "掌老", "重慶" to "蟲慶")))
  }
  /** 朗讀文字的位置要和排版一致，高亮才對得上 */
  @Test fun spokenPositions() {
    val m = object : Meter { override fun widths(s: String, bold: Boolean) = FloatArray(s.length) { 20f }; override fun ascent(bold: Boolean) = 16f; override fun descent(bold: Boolean) = 4f }
    val card = "⟦CMT_CARD|aHR0cHM6Ly9hLmNvbQ|評論|很多|⟧"
    val blocks = listOf(Block.Text("第一段。"), Block.Image("a.jpg"), Block.Text(card), Block.Text("第二段「你好。」結束。⟦CMT|3|aHR0cHM6Ly9hLmNvbQ|段評⟧"), Block.Text("第三段，也要對得上。"))
    for (raw in listOf(false, true)) {
      val l = Typesetter.layout("章名", blocks, PageStyle(width = 300f, height = 400f), m, 5, raw) { null }
      val t = ChapterText.spoken(blocks, 5, raw)
      val s = Sentences.ranges(t, comma = false)
      assertTrue(s.none { "CMT" in it.text })
      if (!raw) for (x in s) assertEquals(x.text, l.string(l.pos(x.start), l.pos(x.end)))
    }
  }
  @Test fun media() {
    val a = MediaUrl.resolve("""https://a.com/x.mp3,{"headers":{"Referer":"https://b.com"}}""", "")
    assertEquals("https://a.com/x.mp3", a.url)
    assertEquals("https://b.com", a.headers["Referer"])
    assertEquals("https://a.com/v/1.m3u8", MediaUrl.resolve("/v/1.m3u8", "https://a.com/p").url)
    assertEquals("https://a.com/x?a=1&b=2", MediaUrl.resolve("<source src=\"https://a.com/x?a=1&amp;b=2\">", "").url)
    fails { MediaUrl.resolve("沒有", "https://a.com") }
    fails { MediaUrl.resolve("<html><link href='https://c.test/a.css'></html>", "") }
    assertEquals("https://cdn.test/1.mp3?k=1&t=2", MediaUrl.resolve("<html><head></head><script>var u='//cdn.test/1.mp3?k=1&amp;t=2';</script></html>", "").url)
    assertEquals("https://a.com/1.m4a", MediaUrl.resolve("""{"url":"https:\/\/a.com\/1.m4a"}""", "").url)
    assertEquals("https://a.com/v?id=1", MediaUrl.resolve("【提示】\n播放直链：\nhttps://a.com/v?id=1", "").url)
  }
  @Test fun mangaImages() {
    val h = mapOf("Referer" to "https://a.com/c")
    val l = WebBook.images("<p><img data-src='/1.jpg' src='x.gif'><img src='https://b.com/2.jpg?a=1&amp;b=2'></p>", "https://a.com/c/1", h)
    assertEquals(listOf("https://a.com/1.jpg", "https://b.com/2.jpg?a=1&b=2"), l.map { it.url })
    val m = WebBook.images("https://b.com/1.jpg,{\"headers\":{\"Referer\":\"https://z.com\"}}\nhttps://b.com/2.jpg,https://b.com/3.jpg", "", h)
    assertEquals(3, m.size)
    assertEquals("https://z.com", m[0].headers["Referer"])
    assertEquals(m[0], ImageRef.of(m[0].line))
    assertEquals("mp3", AudioKind.ext("ID3".toByteArray()))
    assertEquals("m4a", AudioKind.ext(ByteArray(4) + "ftypM4A ".toByteArray()))
  }
}
