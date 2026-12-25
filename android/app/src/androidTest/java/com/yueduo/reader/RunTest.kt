package com.yueduo.reader

import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.os.SystemClock
import android.view.InputDevice
import android.view.MotionEvent
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import com.yueduo.reader.core.*
import com.yueduo.reader.ui.CustomFonts
import com.yueduo.reader.ui.Nav
import kotlinx.coroutines.launch
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

/** 在模擬器上真的操作一遍，每一步留截圖 */
@RunWith(AndroidJUnit4::class)
class RunTest {
  private val ins = InstrumentationRegistry.getInstrumentation()
  private val ctx = ins.targetContext
  private val dev = UiDevice.getInstance(ins)
  private val out = ctx.getExternalFilesDir("shots")!!.also { it.deleteRecursively(); it.mkdirs() }
  private val w get() = dev.displayWidth
  private val h get() = dev.displayHeight

  private fun <T> main(f: () -> T): T { var r: Result<T>? = null; ins.runOnMainSync { r = runCatching(f) }; return r!!.getOrThrow() }
  private fun rest(ms: Long = 900) = SystemClock.sleep(ms)
  private fun shot(n: String) { dev.takeScreenshot(File(out, "$n.png"), 0.5f, 90) }
  private fun note(s: String) { android.util.Log.i("YDTEST", s); File(out, "log.txt").appendText(s + "\n") }
  private fun text(t: String) = dev.wait(Until.findObject(By.text(t)), 4000) ?: run { shot("missing"); fail("找不到「$t」"); throw Error() }
  /** 畫面剛好重畫時找到的元件會失效，再找一次 */
  private fun tap(t: String) { for (i in 0..4) { if (runCatching { text(t).click() }.isSuccess) return; rest(300) }; text(t).click() }
  private fun desc(t: String) = dev.wait(Until.findObject(By.desc(t)), 4000) ?: run { shot("missing"); fail("找不到按鈕「$t」"); throw Error() }
  private fun book() = main { AppState.books[0] }

  /** 手指按住拖到一半停著拍照，再放開 */
  private fun hold(x1: Float, y1: Float, x2: Float, y2: Float, name: String?) {
    val t = SystemClock.uptimeMillis()
    fun send(a: Int, x: Float, y: Float) { val e = MotionEvent.obtain(t, SystemClock.uptimeMillis(), a, x, y, 0).also { it.source = InputDevice.SOURCE_TOUCHSCREEN }; ins.uiAutomation.injectInputEvent(e, true); e.recycle() }
    send(MotionEvent.ACTION_DOWN, x1, y1)
    for (i in 1..16) { send(MotionEvent.ACTION_MOVE, x1 + (x2 - x1) * i / 16, y1 + (y2 - y1) * i / 16); SystemClock.sleep(16) }
    rest(250)
    if (name != null) shot(name)
    send(MotionEvent.ACTION_MOVE, x2 + if (x2 < x1) -40 else 40, y2)
    SystemClock.sleep(10)
    send(MotionEvent.ACTION_UP, x2 + if (x2 < x1) -80 else 80, y2)
    rest()
  }

  private fun sample(): String {
    val s = listOf("清晨的霧還沒有散，他推開窗，聽見遠處傳來「噹——噹——」的鐘聲，一共七下。", "「你真的要走？」她站在門口問，手裡還握著那把舊鑰匙。", "他沒有回答，只是把信折好，放進口袋；然後笑了笑，說：「很快就回來。」",
      "桌上攤著一本 1998 年的筆記，封面寫著 Project Aurora，邊角已經磨白……", "雨下了一整夜，河水漲到橋墩的第三道刻痕，鎮上的人都說，這是十年來最大的一次。")
    return (1..40).joinToString("\n") { c -> "第${c}章 " + listOf("霧中的鐘聲", "舊鑰匙", "未寄出的信", "漲水的夜晚")[c % 4] + "\n" + (0 until 30).joinToString("\n") { "　　" + s[(it + c) % s.size] + s[(it * 3 + c) % s.size] } }
  }
  private fun put(name: String, b: ByteArray) { val f = File(ctx.cacheDir, "t").also { it.writeBytes(b) }; val k = LocalBook.import(f, name); main { AppState.accept(k) } }

  private fun epub(): ByteArray {
    val o = ByteArrayOutputStream()
    fun png(w: Int, h: Int, c: Int): ByteArray { val b = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888); Canvas(b).apply { drawColor(c); drawCircle(w / 2f, h / 2f, w / 4f, Paint().apply { color = Color.WHITE }) }; return ByteArrayOutputStream().also { b.compress(Bitmap.CompressFormat.PNG, 90, it) }.toByteArray() }
    ZipOutputStream(o).use { z ->
      fun add(p: String, d: ByteArray) { z.putNextEntry(ZipEntry(p)); z.write(d); z.closeEntry() }
      add("META-INF/container.xml", """<container><rootfiles><rootfile full-path="c.opf"/></rootfiles></container>""".toByteArray())
      add("c.opf", """<package><metadata><dc:title>插圖測試</dc:title><dc:creator>閱多</dc:creator><meta name="cover" content="v"/></metadata><manifest><item id="v" href="v.png" media-type="image/png"/><item id="a" href="a.xhtml" media-type="application/xhtml+xml"/><item id="b" href="b.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="a"/><itemref idref="b"/></spine></package>""".toByteArray())
      add("v.png", png(300, 420, 0xFF2F6E5B.toInt()))
      add("p.png", png(600, 300, 0xFFB4532A.toInt()))
      add("a.xhtml", "<html><body><h2>第一章 圖</h2><p>這一章有一張橫的圖。</p><p><img src='p.png'/></p><p>圖後面的文字。</p><p><img src='v.png'/></p><p>大圖自己一頁。</p></body></html>".toByteArray())
      add("b.xhtml", "<html><body><h2>第二章 字</h2><p>${"第二章的內容。".repeat(80)}</p></body></html>".toByteArray())
    }
    return o.toByteArray()
  }

  @Test fun everything() {
    main { Prefs.merge(mapOf("disclaimerAcceptedVersion" to "v1.0", "themeMode" to "light")) }
    ctx.startActivity(Intent(ctx, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    text("書架還是空的")
    shot("01-empty")
    put("《霧中鐘聲》作者：測試.txt", sample().toByteArray())
    put("插圖測試.epub", epub())
    for (i in 1..4) put("《測試書$i 號》作者：甲.txt", sample().take(9000 + i).toByteArray())
    main { AppState.toTop(AppState.books.filter { it.name == "霧中鐘聲" }) }
    rest()
    shot("02-shelf")

    // 開書、點擊翻頁、滑動
    tap("繼續閱讀")
    rest(2500)
    shot("04-page")
    val p0 = Perf.all.joinToString { "${it.name} ${it.last.toInt()}ms" }
    note("PERF $p0")
    dev.click((w * 0.85f).toInt(), h / 2); rest()
    shot("05-tap-next")
    hold(w * 0.8f, h * 0.5f, w * 0.35f, h * 0.5f, "06-slide-half")
    rest(1000)
    val a = book()
    assertTrue("點一次、滑一次要到第三頁：${a.durChapterPos}", a.durChapterPos > 300)

    // 選單、設定面板、面板
    dev.click(w / 2, h / 2); rest(600)
    shot("07-menu")
    tap("設定"); rest(500)
    shot("08-panel")
    tap("翻頁設定"); rest(700)
    shot("09-pagesheet")
    tap("覆蓋"); rest(500)
    dev.pressBack(); rest(600)
    dev.pressBack(); rest(600)
    hold(w * 0.8f, h * 0.5f, w * 0.4f, h * 0.5f, "10-cover-half")

    main { Prefs.set("pageMode", "curl") }; rest()
    hold(w * 0.9f, h * 0.85f, w * 0.55f, h * 0.7f, "11-curl-start")
    hold(w * 0.9f, h * 0.85f, w * 0.2f, h * 0.7f, "12-curl-late")
    hold(w * 0.9f, h * 0.2f, w * 0.45f, h * 0.3f, "13-curl-top")
    hold(w * 0.2f, h * 0.6f, w * 0.7f, h * 0.6f, "14-curl-back")
    main { Prefs.merge(mapOf("themeMode" to "dark")) }; rest()
    hold(w * 0.9f, h * 0.85f, w * 0.4f, h * 0.7f, "15-curl-dark")
    rest(1000)
    val b = book()
    assertTrue("仿真翻頁要前進：${a.durChapterPos} → ${b.durChapterIndex}/${b.durChapterPos}", b.durChapterIndex > a.durChapterIndex || b.durChapterPos > a.durChapterPos)

    main { Prefs.merge(mapOf("pageMode" to "scroll", "themeMode" to "light")) }; rest()
    for (i in 1..14) { dev.swipe(w / 2, (h * 0.8f).toInt(), w / 2, (h * 0.2f).toInt(), 6); SystemClock.sleep(350) }
    rest(1800)
    shot("16-scroll")
    val c = book()
    assertTrue("捲動要接到下一章：${c.durChapterIndex}", c.durChapterIndex > b.durChapterIndex)

    // 選字
    main { Prefs.merge(mapOf("pageMode" to "slide")) }; rest()
    dev.swipe(w / 2, h / 2, w / 2, h / 2, 140); rest(700)
    shot("17-select")
    dev.click(w / 2, (h * 0.85f).toInt()); rest(500)
    // 下拉書籤
    hold(w * 0.5f, h * 0.3f, w * 0.5f, h * 0.62f, "18-pull")
    rest(600)
    assertEquals("下拉要加上書籤", 1, main { Bookmarks.all.size })
    shot("19-ribbon")

    // 目錄跳章、字級變大後位置不跑掉
    dev.click(w / 2, h / 2); rest(600)
    tap("目錄"); rest(700)
    shot("20-toc")
    dev.pressBack(); rest(500); dev.pressBack(); rest(500)
    val d = book()
    main { Prefs.merge(mapOf("fontSize" to 26.0, "lineHeight" to 2.2)) }; rest()
    main { Prefs.merge(mapOf("fontSize" to 19.0, "lineHeight" to 1.8)) }; rest()
    dev.click((w * 0.85f).toInt(), h / 2); rest(1200)
    dev.click((w * 0.1f).toInt(), h / 3); rest(1500)
    val e = book()
    assertEquals(d.durChapterIndex, e.durChapterIndex)
    assertTrue("改字級再改回來要在同一頁：${d.durChapterPos} → ${e.durChapterPos}", kotlin.math.abs(d.durChapterPos - e.durChapterPos) < 500)

    // 離開：闔上動畫、回到書架
    dev.pressBack()
    SystemClock.sleep(150)
    shot("21-closing")
    rest(1200)
    shot("22-shelf-after")
    assertEquals(0, main { Nav.layers.size })

    // 開書動畫停在中間拍照
    main { com.yueduo.reader.reader.openBook(AppState.books[0]) }
    rest(2500)
    for ((p, n) in listOf(0.3f to "03-opening-a", 0.65f to "03-opening-b")) {
      main { AppState.scope.launch { Nav.layers.last().shown.snapTo(p) } }
      rest(500)
      shot(n)
    }
    main { AppState.scope.launch { Nav.layers.last().shown.snapTo(1f) } }
    rest(400)
    dev.pressBack(); rest(1200)

    // EPUB 插圖
    main { com.yueduo.reader.reader.openBook(AppState.books.first { it.isEpub }) }
    rest(1800)
    shot("23-epub")
    dev.click((w * 0.85f).toInt(), h / 2); rest()
    shot("24-epub-image")
    dev.pressBack(); rest(1200)

    // 長按多選、資料夾、清單、夜間、設定頁
    main { AppState.move(AppState.books.takeLast(3).map { it.id }.toSet(), "收藏") }; rest(700)
    shot("25-folder")
    text("插圖測試")
    val t = dev.findObjects(By.text("插圖測試")).maxBy { it.visibleCenter.y }.visibleCenter
    dev.swipe(t.x, t.y - 150, t.x, t.y - 150, 140); rest(700)
    shot("26-multiselect")
    assertTrue("長按要進入多選", main { com.yueduo.reader.ui.ShelfSelect.active })
    assertEquals("長按不能同時開書", 0, main { Nav.layers.size })
    dev.pressBack(); rest(500)
    main { Prefs.merge(mapOf("shelfLayout" to "list", "themeMode" to "dark")) }; rest(700)
    shot("27-list-dark")
    tap("我的"); rest(700)
    shot("28-me")
    tap("外觀與配色"); rest(700)
    shot("29-look")
    dev.pressBack(); rest(500)
    tap("字體設定"); rest(600)
    shot("30-font")
    dev.pressBack(); rest(500)
    tap("關於・日誌"); rest(600)
    shot("31-about")
    dev.pressBack(); rest(400)

    // 切到背景再回來，進度都在
    main { JsonFile.flushAll() }
    val saved = Json.parse(File(Paths.root, "books.json").readText()).asList().map { Book.of(it.asMap()) }
    assertEquals(main { AppState.books }, saved)
    note("PERF " + Perf.all.joinToString { "${it.name} 平均${it.average.toInt()}ms 最慢${it.worst.toInt()}ms ${it.count}次" })
    for (l in Log.all) note("LOG $l")
    note("DONE")
  }
}
