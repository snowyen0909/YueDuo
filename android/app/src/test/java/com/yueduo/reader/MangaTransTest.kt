package com.yueduo.reader

import com.yueduo.reader.core.*
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test
import java.io.File

class MangaTransTest {
  private val root = File("../..")
  @Before fun setup() {
    Res.open = { n -> listOf("swift/Core/Resources", "swift/App/Resources").map { File(root, "$it/$n") }.first { it.exists() }.inputStream() }
    Paths.root = File(System.getProperty("java.io.tmpdir"), "yd-manga").also { it.mkdirs() }
    MangaTrans.png = { d, _, _ -> ByteArray(d.size) { (d[it] ushr 24).toByte() } }
  }
  private fun box(t: String, x: Double, y: Double, w: Double, h: Double, v: Boolean = false) = MangaBox(t, x, y, w, h, v)

  @Test fun groups() {
    // 直排右到左接起來，兩個氣泡分開
    val a = MangaGroup.join(listOf(box("早くから", 0.70, 0.1, 0.03, 0.2, true), box("明日の朝", 0.74, 0.1, 0.03, 0.2, true)), "auto")!!
    assertEquals("明日の朝早くから", a.text); assertTrue(a.vertical)
    val b = MangaGroup.join(listOf(box("the Contest!", 0.1, 0.14, 0.2, 0.02), box("Bring me to", 0.1, 0.11, 0.2, 0.02)), "auto")!!
    assertEquals("Bring me to the Contest!", b.text); assertFalse(b.vertical)
    val l = listOf(MangaGroup.Item(a), MangaGroup.Item(box("みんなで海へ行こう", 0.58, 0.12, 0.1, 0.2, true)), MangaGroup.Item(box("静かだ。", 0.1, 0.8, 0.1, 0.1, true)))
    assertEquals(listOf(listOf(0, 1), listOf(2)), MangaGroup.pairs(l))
    assertEquals("明天一大早，" to "大家一起去海邊吧", MangaGroup.split("明天一大早，大家一起去海邊吧", 8, 9))
    val f = listOf(MangaFind(MangaFind.Kind.TEXT, box("", 0.1, 0.1, 0.2, 0.2), 0.9), MangaFind(MangaFind.Kind.FREE, box("", 0.1, 0.1, 0.2, 0.19), 0.4), MangaFind(MangaFind.Kind.BUBBLE, box("", 0.05, 0.05, 0.3, 0.3), 0.8))
    assertEquals(2, MangaGroup.clean(f).size)
    assertEquals(listOf("你好，", "「嗨」"), MangaLayout.letters(listOf("你好，", "「嗨」")).let { x -> listOf(x.take(2).joinToString(""), x.drop(2).joinToString("")) })
    assertNull(MangaLayout.fill(listOf("一二三", "四五六"), 1, { it.length.toFloat() }, { 4f }))
    assertEquals(listOf("一二三", "四五六"), MangaLayout.fill(listOf("一二三", "四五六"), 2, { it.length.toFloat() }, { 4f }))
    val square = floatArrayOf(10f, 10f, 110f, 10f, 110f, 90f, 10f, 90f)
    assertEquals(50f, MangaLayout.half(square, 40f, 50f, 60f), 0.5f)
    assertEquals(0f, MangaLayout.half(square, 40f, 50f, 200f), 0.01f)
  }

  /** 畫一個有框線的氣泡：只填裡面；氣泡外的字擦掉後接近旁邊的底色 */
  @Test fun paint() {
    val w = 600; val h = 800
    val d = IntArray(w * h) { 0xFFB2B2B2.toInt() }
    fun oval(cx: Int, cy: Int, rx: Double, ry: Double, c: Int) { for (y in 0 until h) for (x in 0 until w) { val u = (x - cx) / rx; val v = (y - cy) / ry; if (u * u + v * v <= 1) d[y * w + x] = c } }
    oval(300, 200, 180.0, 120.0, 0xFF000000.toInt()); oval(300, 200, 174.0, 114.0, -1)
    for (k in 0..3) for (y in 170..230) for (x in 230 + k * 40 until 240 + k * 40) d[y * w + x] = 0xFF101010.toInt()
    for (k in 0..3) for (y in 560 + k * 50 until 590 + k * 50) for (x in 300..312) d[y * w + x] = 0xFF000000.toInt()
    val p = MangaPixels(d, w, h)
    val s = MangaPaint.shape(p, box("", 225.0 / w, 165.0 / h, 145.0 / w, 70.0 / h), box("", 120.0 / w, 80.0 / h, 360.0 / w, 240.0 / h))!!
    assertEquals(-1, s.bg)
    assertTrue("輪廓 ${s.points.size}", s.points.size > 20)
    for (i in s.points.indices step 2) { val u = (s.points[i] * w - 300) / 174; val v = (s.points[i + 1] * h - 200) / 114; assertTrue("$u $v", u * u + v * v in 0.75..1.02) }
    val e = MangaPaint.erase(p, box("", 295.0 / w, 555.0 / h, 24.0 / w, 190.0 / h))!!
    assertTrue(e.dark)
    val solid = e.data.filter { (it ushr 24) > 250 }
    assertTrue(solid.isNotEmpty())
    assertTrue("補上去要接近旁邊的灰", solid.count { kotlin.math.abs((it shr 8 and 255) - 0xB2) < 12 } > solid.size * 0.95)
    val r = MangaTrans.region(p, MangaGroup.Item(box("静かな夜", 295.0 / w, 555.0 / h, 24.0 / w, 190.0 / h, true), null, true), "安靜的夜晚")
    val back = MangaRegion.of(Json.parse(Json.string(r.json())).asMap())
    assertEquals(r.text, back.text); assertEquals(r.bg, back.bg); assertArrayEquals(r.patch, back.patch); assertTrue(back.box.vertical)
  }

  /** 真的模型、真的圖；電腦上有放才跑（/tmp/models/manga、/tmp/mt） */
  @Test fun eyes() {
    val src = File("/tmp/models/manga")
    assumeTrue(src.exists())
    fun put(p: MangaPack, pre: Map<String, String>) = p.files.forEach { f -> File(src, pre[f.name] ?: f.name).let { if (it.exists()) it.copyTo(p.file(f.name), true) } }
    put(MangaPack.base, mapOf("det.onnx" to "manga_det.onnx", "rec.onnx" to "manga_rec.onnx", "dict.txt" to "ppocrv6_dict.txt")); put(MangaPack.korean, mapOf("rec.onnx" to "ko_rec.onnx", "dict.txt" to "ko_dict.txt"))
    assertTrue(MangaPack.base.ready && MangaPack.korean.ready)
    fun see(f: String, lang: String = "auto"): List<MangaGroup.Item> {
      val d = java.io.DataInputStream(File("/tmp/mt/$f.rgb").inputStream().buffered(1 shl 20))
      val w = d.readInt()
      val h = d.readInt()
      val raw = d.readBytes()
      fun at(i: Int) = raw[i].toInt() and 255
      val p = MangaPixels(IntArray(w * h) { 0xFF000000.toInt() or (at(it * 3) shl 16) or (at(it * 3 + 1) shl 8) or at(it * 3 + 2) }, w, h)
      val t = System.nanoTime()
      val b = MangaEyes.finds(p)
      val t1 = System.nanoTime()
      val l = MangaEyes.items(p, b, lang)
      println("$f 氣泡 ${(t1 - t) / 1_000_000} 認字 ${(System.nanoTime() - t1) / 1_000_000} ms")
      l.forEach { println("  ${it.box.text}${if (it.box.vertical) "（直）" else ""}${if (it.free) "（外）" else ""} ${MangaTrans.region(p, it, "x").let { r -> "輪廓 ${r.shape.size / 2} 擦 ${r.patch != null}" }}") }
      return l
    }
    val a = see("syn.png").map { it.box.text }
    assertEquals(setOf("明日の朝早くから", "みんなで海へ行こう", "静かな夜だった"), a.filter { "海に" !in it && "緒に" !in it }.toSet())
    assertTrue(a.any { it.startsWith("一緒に海へ") })
    see("ja_Pepper-and-Carrot_by-David-Revoy_E01P01.jpg")
    assertTrue(see("ja_Pepper-and-Carrot_by-David-Revoy_E06P02.jpg").any { "コンテストに運べばいい" in it.box.text })
    assertTrue(see("en.jpg").any { "potion, my clothes" in it.box.text })
    println(see("ko.jpg").size)
    println(see("ko.jpg", "ko").size)
    see("ja_Pepper-and-Carrot_by-David-Revoy_E10P01.jpg")
  }
}
