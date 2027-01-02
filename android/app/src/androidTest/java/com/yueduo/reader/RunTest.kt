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
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

/** 在模擬器上真的操作一遍，每一步留截圖 */
@RunWith(AndroidJUnit4::class)
@org.junit.FixMethodOrder(org.junit.runners.MethodSorters.NAME_ASCENDING)
class RunTest {
  private val ins = InstrumentationRegistry.getInstrumentation()
  private val ctx = ins.targetContext
  private val dev = UiDevice.getInstance(ins)
  private val out = ctx.getExternalFilesDir("shots")!!.also { it.mkdirs() }
  private val w get() = dev.displayWidth
  private val h get() = dev.displayHeight

  private fun <T> main(f: () -> T): T { var r: Result<T>? = null; ins.runOnMainSync { r = runCatching(f) }; return r!!.getOrThrow() }
  private fun rest(ms: Long = 900) = SystemClock.sleep(ms)
  private fun shot(n: String) { dev.takeScreenshot(File(out, "$n.png"), 0.5f, 90) }
  private fun note(s: String) { android.util.Log.i("YDTEST", s); File(out, "log.txt").appendText(s + "\n") }
  /** 模擬器的桌面有時會沒反應，跳出來的對話框會蓋住我們 */
  private fun unblock() { if (android.os.Build.VERSION.SDK_INT >= 30) dev.findObject(By.res("android:id/aerr_wait"))?.let { note("模擬器的系統對話框，按等待"); it.click(); rest(800) } }
  private fun text(t: String): androidx.test.uiautomator.UiObject2 { if (!dev.hasObject(By.text(t))) unblock(); return find(t) }
  /** 新系統會記住舊的畫面內容不更新，每次找之前先清掉 */
  private fun look(q: androidx.test.uiautomator.BySelector, ms: Long = 12_000): androidx.test.uiautomator.UiObject2? {
    val t = SystemClock.uptimeMillis()
    while (true) {
      if (android.os.Build.VERSION.SDK_INT >= 34) ins.uiAutomation.clearCache()
      dev.findObject(q)?.let { return it }
      if (SystemClock.uptimeMillis() - t > ms) return null
      SystemClock.sleep(150)
    }
  }
  private fun find(t: String) = look(By.text(t)) ?: run { shot("missing"); fail("找不到「$t」"); throw Error() }
  /** 畫面剛好重畫時找到的元件會失效，再找一次 */
  /** 頁面比較長時往下捲著找 */
  private fun reveal(t: String) { for (i in 0..5) { val o = look(By.text(t), if (i == 0) 4000 else 1200); /* 壓在導覽列下面的也要再捲 */ if (o != null && runCatching { o.visibleCenter.y < h * 0.82 }.getOrDefault(false)) return; dev.swipe(w / 2, h * 6 / 10, w / 2, h * 3 / 10, 24); rest(700) } }
  private fun tap(t: String) { for (i in 0..4) { if (runCatching { text(t).click() }.isSuccess) return; rest(300) }; text(t).click() }
  /** 同樣的字有好幾個時，點最下面那個 */
  private fun low(t: String) { for (i in 0..5) { text(t); if (runCatching { dev.findObjects(By.text(t)).maxBy { it.visibleCenter.y }.click() }.isSuccess) return; rest(300) }; fail("點不到「$t」") }
  private fun desc(t: String) = look(By.desc(t)) ?: run { shot("missing"); fail("找不到按鈕「$t」"); throw Error() }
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

  @Test fun a_local() {
    main { Prefs.merge(mapOf("disclaimerAcceptedVersion" to "v1.0", "splashOn" to false, "themeMode" to "light")) }
    ctx.startActivity(Intent(ctx, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    for (i in 0..5) if (look(By.text("書架還是空的"), 8000) == null) unblock()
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
    reveal("關於・日誌"); tap("關於・日誌"); rest(600)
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

  // MARK: 書源

  private fun wait(what: String, ms: Long = 15_000, f: () -> Boolean) { val t = SystemClock.uptimeMillis(); while (!main(f)) { if (SystemClock.uptimeMillis() - t > ms) { shot("missing"); for (l in Log.all) note("LOG $l"); fail("等不到：$what") }; SystemClock.sleep(150) } }
  private var chapters = 60
  private var strict = false
  private val hits = java.util.Collections.synchronizedList(ArrayList<String>())
  /** 假網站：三個網域其實是同一台，內容依網域不同 */
  private fun site() = MockWebServer().apply {
    val cover = ByteArrayOutputStream().also { o -> Bitmap.createBitmap(300, 420, Bitmap.Config.ARGB_8888).apply { Canvas(this).drawColor(0xFF2F6E5B.toInt()) }.compress(Bitmap.CompressFormat.PNG, 90, o) }.toByteArray()
    dispatcher = object : Dispatcher() {
      override fun dispatch(r: RecordedRequest): MockResponse {
        val u = r.requestUrl!!
        val p = u.encodedPath
        val host = r.getHeader("Host")!!.substringBefore(':')
        hits += "$host $p"
        fun html(s: String) = MockResponse().setHeader("Content-Type", "text/html; charset=utf-8").setBody("<html><head><title>測試站</title><meta name='viewport' content='width=device-width'></head><body>$s</body></html>")
        // 只認通過驗證的網頁，不認 App 自己的連線（App 不會送語言）
        if (strict && host == "127.0.0.2" && r.getHeader("Accept-Language") == null) return html("<title>Just a moment...</title>").setResponseCode(403).setHeader("cf-mitigated", "challenge")
        if (p == "/echo") return html(r.method + "|" + r.getHeader("X-Own") + "|" + r.body.readUtf8())
        // 第三個網站要先過驗證
        if (host == "127.0.0.2" && "pass=1" !in (r.getHeader("Cookie") ?: "")) return html("<button style='font-size:40px;padding:40px' onclick=\"document.cookie='pass=1; path=/';location.reload()\">VERIFYME</button><script>document.title='Just a moment...'</script>").setResponseCode(403).setHeader("cf-mitigated", "challenge")
        val key = u.queryParameter("q") ?: ""
        fun row(i: Int, n: String) = "<div class='b'><a class='n' href='/b/$i'>$n</a><i>作者${i % 4}</i><img src='/cover.png?$i'><p>這是《$n》的簡介，寫了一些故事開頭。</p><s>玄幻,連載</s><u>第${chapters}章 終點</u></div>"
        return when {
          p == "/s" -> html((if (key == "霧中") row(1, "霧中鐘聲外傳") + row(2, "霧中") else "") + (3..12).joinToString("") { row(it, "別的書$it") })
          p.startsWith("/k/") -> html((1..18).joinToString("") { row(it + 18 * ((u.queryParameter("p") ?: "1").toInt() - 1), "書單$it 號 ${p.last()}") })
          // 150 個書源用的：每個書源、每個分類的書都不一樣
          p.startsWith("/m/") -> html((1..18).joinToString("") { row(it, "源${p.split("/")[2]}類${p.split("/")[3]}書${u.queryParameter("p")}之$it") })
          p.startsWith("/b/") -> html("<h1>霧中</h1><i>作者2</i><p>完整的簡介。</p><ul>" + (1..chapters).joinToString("") { "<li><a href='/c/$it'>第${it}章 標題$it</a></li>" } + "</ul>")
          p.startsWith("/c/") -> { val n = p.substringAfterLast('/'); html("<div id='t'>" + (if (n == "1") "<img src='/cover.png?pic'>" else "") + (1..40).joinToString("") { "<p>$host 第${n}章的第${it}段，他推開窗，聽見遠處傳來鐘聲，一共七下。</p>" } + "</div>") }
          p == "/cover.png" -> MockResponse().setHeader("Content-Type", "image/png").setBody(okio.Buffer().write(cover))
          p == "/feed" -> MockResponse().setHeader("Content-Type", "application/rss+xml").setBody("<?xml version='1.0'?><rss><channel><title>測試訂閱站</title>" + (1..12).joinToString("") { "<item><title>第 $it 篇文章：鐘聲與霧</title><link>http://127.0.0.1:$port/c/$it</link><pubDate>12 月 $it 日</pubDate><description><![CDATA[<img src='http://127.0.0.1:$port/cover.png?r$it'><p>這是摘要，寫了一點內容，讓清單看起來像真的。</p>]]></description></item>" } + "</channel></rss>")
          p == "/login" -> html("<h1>登入頁</h1><script>document.cookie='token=abc; path=/'</script>")
          else -> html("ok")
        }
      }
    }
    start(java.net.InetAddress.getByName("0.0.0.0"), 0)
  }
  private fun source(host: String, name: String, port: Int): Map<String, Any?> {
    val list = mapOf("bookList" to "class.b", "name" to "class.n@text", "author" to "tag.i@text", "bookUrl" to "class.n@href", "coverUrl" to "tag.img@src", "intro" to "tag.p@text", "kind" to "tag.s@text", "lastChapter" to "tag.u@text")
    return mapOf("bookSourceUrl" to "http://$host:$port", "bookSourceName" to name, "bookSourceGroup" to "測試", "bookSourceType" to 0, "enabled" to true, "enabledExplore" to true, "searchUrl" to "/s?q={{key}}&p={{page}}",
      "exploreUrl" to "@js:JSON.stringify(['玄幻','都市','歷史','科幻','武俠','懸疑'].map((t,i)=>({title:t,url:'/k/'+i+'?p={{page}}'})).concat([{title:'排序',type:'select',chars:['最新','最熱'],action:'java.toast(1)'}]))",
      "loginUrl" to "http://$host:$port/login", "ruleSearch" to list, "ruleBookInfo" to mapOf("intro" to "tag.p.0@text"), "ruleToc" to mapOf("chapterList" to "tag.li", "chapterName" to "tag.a@text", "chapterUrl" to "tag.a@href"), "ruleContent" to mapOf("content" to "id.t@html"))
  }

  @Test fun b_sources() {
    val web = site()
    val port = web.port
    main { Prefs.merge(mapOf("disclaimerAcceptedVersion" to "v1.0", "splashOn" to false, "themeMode" to "light", "shelfLayout" to "grid", "pageMode" to "slide")); AppState.remove(AppState.books); while (Nav.layers.isNotEmpty()) Nav.layers.removeAt(0) }
    ctx.startActivity(Intent(ctx, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    rest(1500)
    val json = Json.string(listOf(source("127.0.0.1", "甲站", port), source("localhost", "乙站", port), source("127.0.0.2", "要驗證的站", port)))
    main { AppState.tab = 3 }; rest(700)
    shot("50-no-source")
    main { AppState.scope.launch { AppState.importText(json) } }
    text("導入"); rest(700)
    shot("51-import")
    tap("導入"); rest(900)
    assertEquals(3, main { AppState.sources.size })
    shot("52-sources")

    // 發現
    low("發現")
    text("書單1 號 0"); rest(1500)
    shot("53-explore")
    dev.swipe(w / 2, (h * 0.75f).toInt(), w / 2, (h * 0.25f).toInt(), 8); rest(800)
    shot("54-explore-down")

    // 搜尋：同名合成一筆、要驗證的站由使用者自己按過
    main { Nav.push { com.yueduo.reader.ui.SearchView() } }; rest(900)
    look(By.clazz("android.widget.EditText"), 12_000)!!.text = "霧中"
    rest(400)
    dev.pressEnter()
    text("2 個來源"); rest(1800)
    shot("55-search")
    look(By.textStartsWith("3/3 個書源"), 12_000)!!.click(); rest(800)
    shot("56-rows")
    tap("去驗證"); rest(3500)
    shot("57-verify")
    val v = look(By.text("VERIFYME"), 8000)
    if (v != null) v.click() else dev.click(w / 5, (h * 0.22f).toInt())
    text("3 個來源"); rest(800)
    shot("58-verified")

    // 詳情、下載
    low("霧中"); reveal("第3章 標題3"); text("第3章 標題3"); rest(1200)
    shot("59-detail")
    tap("下載"); rest(700)
    shot("60-download")
    tap("從目前章節往後 50 章")
    wait("下載完成", 40_000) { AppState.books.any { it.name == "霧中" && ChapterStore.cached(it).size >= 50 } && Downloader.progress.isEmpty() }
    rest(1200)
    shot("61-downloaded")
    tap("開始閱讀"); rest(2500)
    shot("62-reader")
    assertTrue("第一章的圖要抓下來", hits.any { it.endsWith("/cover.png") })
    dev.click(w / 2, h / 2); rest(700)
    shot("63-menu")

    // 換源：接回同一章
    main { val l = Nav.layers.size; assertEquals(3, l) }
    dev.click((w * 0.85f).toInt(), h / 2); rest(500)
    val from = main { AppState.books.first { it.name == "霧中" }.origin }
    if (dev.findObject(By.desc("換源")) == null) { dev.click(w / 2, h / 2); rest(700) }
    desc("換源").click(); rest(3500)
    shot("64-change")
    val to = main { AppState.sources.first { it.url != from }.name }
    low(to)
    wait("換源") { AppState.books.first { it.name == "霧中" }.origin != from }
    rest(1500)
    shot("65-changed")
    // 切到背景再回來，網路書也存著
    for (i in 1..8) if (main { Nav.layers.isNotEmpty() }) { dev.pressBack(); rest(1100) }
    assertEquals("返回鍵要能一路退回首頁", 0, main { Nav.layers.size })
    main { while (Nav.layers.isNotEmpty()) Nav.layers.removeAt(0); AppState.tab = 0 }; rest(700)
    chapters = 63
    desc("檢查更新").click()
    wait("更新") { AppState.newChapters.values.sum() == 3 }
    rest(700)
    shot("66-updated")

    // 用網頁登入：Cookie 要收回來
    main { com.yueduo.reader.ui.openLogin(AppState.sources[0]) }; rest(3000)
    shot("67-login")
    tap("完成"); rest(900)
    assertEquals("abc", CookieStore.key("http://127.0.0.1:$port", "token"))
    assertTrue("要用手機網頁元件自己的識別：${Http.userAgent}", "Chrome/" in Http.userAgent)
    // 背景網頁：跑完網頁 JS 再取內容
    val job = kotlinx.coroutines.runBlocking { com.yueduo.reader.browser.Web.hidden(null, "http://127.0.0.1:$port/login", emptyMap(), "document.cookie", null) }
    assertTrue("背景網頁：$job", job?.contains("token=abc") == true)
    // 連結匯入
    ctx.startActivity(Intent(Intent.ACTION_VIEW, android.net.Uri.parse("legado://import/bookSource?src=" + android.net.Uri.encode(Json.string(listOf(source("a.test", "連結來的", port)))))).setPackage(ctx.packageName).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    tap("導入"); rest(800)
    assertEquals(4, main { AppState.sources.size })
    main { Prefs.set("themeMode", "dark"); AppState.tab = 1 }; rest(1500)
    shot("68-explore-dark")
    main { AppState.tab = 0; Prefs.set("themeMode", "light") }; rest(600)
    // 清掉存著的分類：接著測壓縮版時要自己再跑一次書源腳本
    main { for (s in AppState.sources) KvStore.put("exploreKinds_${s.url}", null); JsonFile.flushAll() }
    assertEquals(4, Json.parse(File(Paths.root, "sources.json").readText()).asList().size)
    note("PERF2 " + Perf.all.joinToString { "${it.name} 平均${it.average.toInt()}ms 最慢${it.worst.toInt()}ms ${it.count}次" })
    for (l in Log.all) note("LOG $l")
    note("DONE2")
    web.shutdown()
  }

  // MARK: 漫畫、聽書、影片、朗讀

  private fun wav(seconds: Double, hz: Int): ByteArray {
    val n = (16000 * seconds).toInt()
    val b = java.nio.ByteBuffer.allocate(44 + n * 2).order(java.nio.ByteOrder.LITTLE_ENDIAN)
    b.put("RIFF".toByteArray()).putInt(36 + n * 2).put("WAVEfmt ".toByteArray()).putInt(16).putShort(1).putShort(1).putInt(16000).putInt(32000).putShort(2).putShort(16).put("data".toByteArray()).putInt(n * 2)
    for (i in 0 until n) b.putShort((Math.sin(i * 2 * Math.PI * hz / 16000) * 6000).toInt().toShort())
    return b.array()
  }
  private fun comic(w: Int, h: Int, t: String, c: Int): ByteArray {
    val b = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
    Canvas(b).apply { drawColor(c); val p = Paint().apply { color = Color.WHITE; textSize = 90f }; for (y in 0 until h step 400) drawText("$t @$y", 60f, y + 200f, p); p.style = Paint.Style.STROKE; p.strokeWidth = 12f; drawRect(6f, 6f, w - 6f, h - 6f, p) }
    return ByteArrayOutputStream().also { b.compress(Bitmap.CompressFormat.JPEG, 80, it); b.recycle() }.toByteArray()
  }
  private var voiced = 0
  private fun mediaSite() = MockWebServer().apply {
    val mp4 = ins.context.assets.open("v.mp4").use { it.readBytes() }
    val sound = wav(20.0, 330)
    dispatcher = object : Dispatcher() {
      override fun dispatch(r: RecordedRequest): MockResponse {
        val p = r.requestUrl!!.encodedPath
        fun html(s: String) = MockResponse().setHeader("Content-Type", "text/html; charset=utf-8").setBody("<html><body>$s</body></html>")
        fun bin(t: String, b: ByteArray): MockResponse {
          val g = Regex("bytes=(\\d+)-(\\d*)").find(r.getHeader("Range") ?: "") ?: return MockResponse().setHeader("Content-Type", t).setHeader("Accept-Ranges", "bytes").setBody(okio.Buffer().write(b))
          val a = g.groupValues[1].toInt(); val e = g.groupValues[2].toIntOrNull() ?: (b.size - 1)
          return MockResponse().setResponseCode(206).setHeader("Content-Type", t).setHeader("Content-Range", "bytes $a-$e/${b.size}").setBody(okio.Buffer().write(b, a, e - a + 1))
        }
        return when {
          p == "/b" -> html("<ul>" + (1..6).joinToString("") { "<li><a href='/c/$it'>第${it}話</a></li>" } + "</ul>")
          p.startsWith("/c/") -> { val n = p.drop(3); when (r.requestUrl!!.port) { else -> when (r.getHeader("X-Kind")) {
            "comic" -> html("<div id='t'>" + (if (n == "2") "<img src='/i/2-long.jpg'>" else (1..5).joinToString("") { "<img data-src='/i/$n-$it.jpg'>" }) + "</div>")
            "audio" -> html("<div id='t'>/a/$n.wav</div>")
            else -> html("<div id='t'>/v/$n.mp4</div>") } } }
          p.startsWith("/i/") -> if (r.getHeader("Referer")?.contains("/c/") != true) MockResponse().setResponseCode(403) else bin("image/jpeg", if ("long" in p) comic(800, 9000, "LONG", 0xFF6B3A30.toInt()) else comic(1000, 1420, p.drop(3), listOf(0xFF2F5552, 0xFF3E5468, 0xFF5C4867)[p.hashCode().mod(3)].toInt()))
          p.startsWith("/a/") -> bin("audio/wav", sound)
          p.startsWith("/v/") -> bin("video/mp4", mp4)
          p == "/tts" -> { voiced++; bin("audio/wav", wav(0.9, 500)) }
          else -> html("ok")
        }
      }
    }
    start(java.net.InetAddress.getByName("0.0.0.0"), 0)
  }
  private fun media(port: Int, type: Int, kind: String) = BookSource(mapOf("bookSourceUrl" to "http://127.0.0.1:$port#$kind", "bookSourceName" to kind, "bookSourceType" to type, "enabled" to true, "header" to "{\"X-Kind\":\"$kind\"}",
    "ruleToc" to mapOf("chapterList" to "tag.li", "chapterName" to "tag.a@text", "chapterUrl" to "tag.a@href"), "ruleContent" to mapOf("content" to if (type == 2) "id.t@html" else "id.t@text")))
  private fun shell(c: String) = dev.executeShellCommand(c)

  @Test fun c_media() {
    val web = mediaSite()
    val port = web.port
    main { Prefs.merge(mapOf("disclaimerAcceptedVersion" to "v1.0", "splashOn" to false, "themeMode" to "light", "shelfLayout" to "grid", "pageMode" to "slide", "mangaMode" to "scroll")); AppState.remove(AppState.books); while (Nav.layers.isNotEmpty()) Nav.layers.removeAt(0); AppState.tab = 0 }
    ctx.startActivity(Intent(ctx, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    rest(1500)
    val src = listOf(media(port, 2, "comic"), media(port, 1, "audio"), media(port, 4, "video"))
    main { AppState.scope.launch { AppState.importText(Json.string(src.map { it.raw })) } }
    tap("導入"); rest(800)
    val books = listOf("漫畫測試" to 2, "聽書測試" to 1, "影片測試" to 4).mapIndexed { i, (n, t) -> Book(name = n, author = "作者", bookUrl = "http://127.0.0.1:$port/b?$t", tocUrl = "http://127.0.0.1:$port/b", origin = src[i].url, originName = src[i].name, type = t) }
    main { books.reversed().forEach { AppState.add(it) } }
    rest()
    shot("70-shelf-kinds")

    // 漫畫：上下捲動、接下一話、放大、三種翻頁
    main { com.yueduo.reader.reader.openBook(AppState.books.first { it.type == 2 }) }
    rest(4000)
    shot("71-manga-scroll")
    for (i in 1..5) { dev.swipe(w / 2, (h * 0.8f).toInt(), w / 2, (h * 0.2f).toInt(), 8); SystemClock.sleep(500) }
    rest(1800)
    shot("72-manga-next")
    val a = main { AppState.books.first { it.type == 2 } }
    assertTrue("往下捲要記住位置：${a.durChapterIndex}/${a.durChapterPos}", a.durChapterIndex > 0 || a.durChapterPos > 1)
    val x = w / 2
    dev.click(x, h / 2); SystemClock.sleep(60); dev.click(x, h / 2); rest(900)
    shot("73-manga-zoom")
    dev.click(x, h / 2); SystemClock.sleep(60); dev.click(x, h / 2); rest(900)
    dev.click(x, h / 2); rest(1000)
    shot("74-manga-menu")
    tap("滑動"); rest(1500)
    shot("75-manga-slide-menu")
    dev.click(x, h / 3); rest(600)
    hold(w * 0.8f, h * 0.5f, w * 0.35f, h * 0.5f, "76-manga-slide")
    val b = main { AppState.books.first { it.type == 2 } }
    dev.click((w * 0.9f).toInt(), h / 2); rest(1500)
    val c = main { AppState.books.first { it.type == 2 } }
    assertTrue("點右側要往後：${b.durChapterIndex}/${b.durChapterPos} → ${c.durChapterIndex}/${c.durChapterPos}", c.durChapterIndex > b.durChapterIndex || c.durChapterPos > b.durChapterPos)
    dev.click(x, h / 2); rest(900)
    tap("右→左（日漫）"); rest(500); tap("仿真"); rest(1200)
    dev.click(x, h / 3); rest(800)
    hold(w * 0.1f, h * 0.8f, w * 0.6f, h * 0.7f, "77-manga-curl-rtl")
    rest(1200)
    shot("78-manga-curl-after")
    val e = main { AppState.books.first { it.type == 2 } }
    assertTrue("右到左往右拖是下一頁：${c.durChapterIndex}/${c.durChapterPos} → ${e.durChapterIndex}/${e.durChapterPos}", e.durChapterIndex > c.durChapterIndex || e.durChapterPos > c.durChapterPos)
    dev.pressBack(); rest(1500)
    assertEquals(0, main { Nav.layers.size })

    // 聽書：播放、背景繼續、通知
    main { com.yueduo.reader.reader.openBook(AppState.books.first { it.type == 1 }) }
    wait("聽書開始播") { AppState.books.first { it.type == 1 }.durChapterPos > 2000 }
    shot("80-audio")
    dev.pressHome(); rest(5000)
    val s = shell("dumpsys activity services ${ctx.packageName}")
    assertTrue("背景播放要有前景服務", "PlayService" in s && "isForeground=true" in s)
    val p1 = main { AppState.books.first { it.type == 1 }.let { it.durChapterIndex * 1_000_000 + it.durChapterPos } }
    rest(4500)
    val p2 = main { AppState.books.first { it.type == 1 }.let { it.durChapterIndex * 1_000_000 + it.durChapterPos } }
    assertTrue("切到背景要繼續播：$p1 → $p2", p2 > p1)
    shell("cmd statusbar expand-notifications"); rest(3000)
    shot("81-notification")
    shell("cmd statusbar collapse"); rest(1000)
    ctx.startActivity(Intent(ctx, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)); rest(1500)
    wait("播完自動下一章", 25_000) { AppState.books.first { it.type == 1 }.durChapterIndex >= 1 }
    // 離開播放頁：繼續播、左下角有膠囊、不搶書架第一個；點封面回到同一個
    val hub = com.yueduo.reader.play.AudioHub
    val m0 = main { hub.model }!!
    fun at() = main { m0.index * 1_000 + m0.position }
    dev.pressBack(); rest(1500)
    val a0 = at()
    main { AppState.add(Book(name = "正在看的小說", bookUrl = "bgread", origin = "x")) }; rest(3500)
    assertTrue("退出後要繼續播：$a0 → ${at()}", at() > a0 && main { hub.model === m0 && m0.playing })
    assertEquals("背景播放不能搶書架第一個", "bgread", main { AppState.books[0].bookUrl })
    shot("81-capsule")
    desc("暫停播放").click(); rest(900)
    assertTrue("膠囊暫停", main { hub.model === m0 && !m0.playing })
    dev.click((36 * ctx.resources.displayMetrics.density).toInt(), desc("繼續播放").visibleCenter.y); rest(1500)
    assertTrue("回播放頁要是同一個", main { Nav.layers.size == 1 && hub.model === m0 && m0.onPage })
    desc("播放").click(); rest(900)
    // 播完這集就停，再按接下一集
    main { m0.play(1) }; wait("換到第二集") { m0.index == 1 && m0.playing && m0.duration > 5 }
    tap("定時"); rest(700); shot("81-sleep"); tap("播完這一集"); rest(700)
    val i0 = main { m0.index }
    main { m0.to(m0.duration - 1.5) }
    wait("播完這集要停", 12_000) { !m0.playing && !m0.sleepAtEnd }
    assertEquals(i0, main { m0.index })
    assertEquals("進度記成下一集", i0 + 1, main { AppState.books.first { it.type == 1 }.durChapterIndex })
    desc("播放").click()
    wait("再按接下一集") { m0.index == i0 + 1 && m0.playing }
    tap("定時"); rest(700); tap("15 分鐘"); rest(1500); shot("81-sleep-left")
    dev.pressBack(); rest(1200)
    desc("停止播放").click(); rest(1200)
    assertTrue("關閉膠囊要停", main { hub.model == null && !m0.playing })
    assertFalse("關閉後不能還掛著服務", "PlayService" in shell("dumpsys activity services ${ctx.packageName}").let { if ("isForeground=true" in it) it else "" })
    main { AppState.remove(AppState.books.filter { it.bookUrl == "bgread" }) }

    // 影片：播放、全螢幕、回來
    main { com.yueduo.reader.reader.openBook(AppState.books.first { it.type == 4 }) }
    wait("影片開始播") { AppState.books.first { it.type == 4 }.durChapterPos > 1500 }
    shot("82-video")
    // 控制列四秒會自己收起來：收了就點一下畫面叫出來
    for (i in 0..7) {
      if (main { Nav.layers.size } == 2) break
      val k = look(By.desc("全螢幕"), 300)
      if (k != null) runCatching { k.click() } else dev.click(w / 2, (h * 0.2f).toInt())
      note("FULL $i ${if (k == null) "叫出控制列" else "點全螢幕"} → ${main { Nav.layers.size }} 層")
      rest(1200)
    }
    if (main { Nav.layers.size } != 2) { shot("missing"); fail("進不了全螢幕") }
    rest(1500)
    shot("83-video-full")
    dev.pressBack(); rest(2500)
    shot("84-video-back")
    dev.pressBack(); rest(1500)
    dev.setOrientationNatural(); rest(500)

    // 朗讀：高亮、跟著翻頁、離開繼續唸、朗讀頁
    HttpTts.add(HttpTts.parse(Json.string(mapOf("id" to 7, "name" to "假引擎", "url" to "http://127.0.0.1:$port/tts?t={{java.encodeURI(speakText)}}&s={{speakSpeed}}"))))
    put("《唸給我聽》作者：測試.txt", sample().toByteArray())
    main { Prefs.set("ttsVoice", "http:7"); com.yueduo.reader.reader.openBook(AppState.books[0]) }
    rest(2500)
    dev.click(w / 2, h / 2); rest(700)
    tap("朗讀")
    val aloud = com.yueduo.reader.play.ReadAloud
    wait("唸到第三句") { aloud.index >= 2 }
    shot("85-aloud")
    assertTrue("要有高亮", main { aloud.highlight != null })
    main { Prefs.set("ttsHighlightStyle", "box") }; rest(700)
    shot("86-aloud-box")
    wait("唸到下一頁要跟著翻", 40_000) { aloud.index >= 12 }
    val pos = main { AppState.books[0].durChapterPos }
    assertTrue("朗讀要記進度：$pos", pos > 100)
    dev.pressBack(); rest(1200)
    assertTrue("離開閱讀頁要繼續唸", main { aloud.active && !aloud.paused })
    shot("87-mini")
    val i1 = main { aloud.index }
    dev.pressHome(); rest(5000)
    assertTrue("背景要繼續唸：$i1 → ${main { aloud.index }}", main { aloud.index } > i1)
    ctx.startActivity(Intent(ctx, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)); rest(1500)
    main { com.yueduo.reader.play.ListenPage.open(false) }; rest(2500)
    shot("88-listen")
    desc("聽書設定").click(); rest(900)
    shot("89-listen-sheet")
    dev.pressBack(); rest(700)
    desc("暫停").click(); rest(700)
    assertTrue(main { aloud.paused })
    main { aloud.stop() }; rest(1200)
    assertEquals(0, main { Nav.layers.size })
    tap("我的"); rest(500); reveal("朗讀聲音"); tap("朗讀聲音"); rest(900)
    shot("90-voices")
    main { com.yueduo.reader.play.voicePicker() }; rest(900)
    shot("91-voice-picker")
    dev.pressBack(); rest(500); dev.pressBack(); rest(700)
    // 真的連微軟、真的用系統語音各試一次；外面的服務不穩，只記錄不算失敗
    note("EDGE " + kotlinx.coroutines.runBlocking { runCatching { "${EdgeTts.synthesize("你好，這是測試。", "zh-TW-HsiaoChenNeural").size} bytes" }.getOrElse { it.toString() } })
    note("SYSTTS " + kotlinx.coroutines.runBlocking { runCatching { kotlinx.coroutines.withTimeout(20_000) { kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.Main) { com.yueduo.reader.play.SystemTts.speak("你好", "", 1.0, 1.0, 1.0) ?: "OK" } } }.getOrElse { it.toString() } })
    main { AppState.tab = 0; Prefs.merge(mapOf("ttsVoice" to "", "mangaMode" to "scroll")); JsonFile.flushAll() }
    note("PERF3 " + Perf.all.joinToString { "${it.name} 平均${it.average.toInt()}ms 最慢${it.worst.toInt()}ms ${it.count}次" })
    for (l in Log.all) note("LOG $l")
    note("DONE3")
    web.shutdown()
  }

  // MARK: Aidoku、瀏覽器、備份

  private fun jpg(b: Bitmap, f: Bitmap.CompressFormat = Bitmap.CompressFormat.JPEG) = ByteArrayOutputStream().also { b.compress(f, 95, it) }.toByteArray()
  /** 假的包子漫畫：不連外網，直接在連線元件裡回答 */
  private fun fakeBaozi() = okhttp3.Interceptor { c ->
    val u = c.request().url
    if (!u.host.endsWith("webmota.com") && !u.host.endsWith("baozimh.com")) return@Interceptor c.proceed(c.request())
    val p = u.encodedPath
    val list = (1..12).joinToString("") { "<div class=\"comics-card\"><a class=\"comics-card__poster\" href=\"/comic/manga$it\"><amp-img noloading src=\"https://static.baozimh.com/cover/m$it.jpg?w=285\"></amp-img></a><a class=\"comics-card__info\" href=\"/comic/manga$it\"><div class=\"comics-card__title\"><h3>漫畫 $it 號</h3></div></a></div>" }
    val toc = (1..6).joinToString("") { "<div><a class=\"comics-chapters__item\" href=\"/user/page_direct?comic_id=manga1&section_slot=0&chapter_slot=${it - 1}\"><span>第${it}話 標題$it</span></a></div>" }
    fun text(s: String) = "text/html; charset=utf-8" to "<html><head><meta name=\"og:image\" content=\"https://static.baozimh.com/cover/m1.jpg\"><meta name=\"og:novel:book_name\" content=\"測試漫畫\"><meta name=\"og:novel:author\" content=\"作者甲\"></head><body>$s</body></html>".toByteArray()
    val (t, b) = when {
      p == "/search" -> text(list)
      p.startsWith("/api/bzmhq/amp_comic_list") -> "application/json" to Json.string(mapOf("items" to (1..12).map { mapOf("comic_id" to "manga$it", "topic_img" to "m$it.jpg", "name" to "熱門 $it") }, "next" to "")).toByteArray()
      p == "/user/page_direct" -> text((1..4).joinToString("") { "<amp-img class=\"comic-contain__item\" data-src=\"https://s1.bzcdn.net/scomic/manga1/0/$it.jpg\"></amp-img>" })
      p.startsWith("/comic/") -> text("<div class=\"section-title\">章節目錄</div><div class=\"pure-g\" id=\"chapter-items\">$toc</div>")
      p.endsWith(".jpg") -> "image/jpeg" to comic(600, 860, p.substringAfterLast('/').take(2), listOf(0xFF2F5552, 0xFF7A3440, 0xFF3E5468)[p.hashCode().and(0xFF) % 3].toInt())
      else -> return@Interceptor okhttp3.Response.Builder().request(c.request()).protocol(okhttp3.Protocol.HTTP_1_1).code(404).message("").body(okhttp3.ResponseBody.create(null, "")).build()
    }
    okhttp3.Response.Builder().request(c.request()).protocol(okhttp3.Protocol.HTTP_1_1).code(200).message("OK").header("Content-Type", t).body(okhttp3.ResponseBody.create(null, b)).build()
  }
  private val asked = java.util.Collections.synchronizedList(ArrayList<String>())
  private fun novelSite() = MockWebServer().apply {
    dispatcher = object : Dispatcher() {
      override fun dispatch(r: RecordedRequest): MockResponse {
        val p = r.requestUrl!!.encodedPath
        asked += p
        fun html(s: String) = MockResponse().setHeader("Content-Type", "text/html; charset=utf-8").apply { if (android.os.Build.VERSION.SDK_INT >= 30) setHeader("Content-Security-Policy", "style-src 'self'") }.setBody("<!doctype html><html><head><meta name='viewport' content='width=device-width,initial-scale=1'><title>$p 霧中的鐘聲</title></head><body>$s</body></html>")
        val n = p.rx("^/n/(\\d+)$")?.get(1)?.toInt()
        return when {
          p == "/rules.txt" -> MockResponse().setBody("! Title: 測試規則\n/adimg/*\$image\n##.ad-box\n##.late-ad\n127.0.0.1##.site-ad\n")
          p.startsWith("/adimg/") || p.startsWith("/pic/") -> MockResponse().setHeader("Content-Type", "image/jpeg").setBody(okio.Buffer().write(comic(300, 120, "AD", 0xFFAA3333.toInt())))
          p == "/n/" || p == "/n" -> html("<h1>某書</h1><ul>" + (1..8).joinToString("") { "<li><a href='/n/$it'>第${it}章 標題$it</a></li>" } + "</ul>")
          p == "/book.txt" -> MockResponse().setHeader("Content-Type", "text/plain").setHeader("Content-Disposition", "attachment; filename*=UTF-8''%E4%B8%8B%E8%BC%89%E7%9A%84%E6%9B%B8.txt").setBody(sample())
          n != null -> html("<h1>第${n}章 標題$n</h1><p><a href='/n/${n - 1}'>上一章</a> <a href='/n/'>目錄</a> <a href='/n/${n + 1}'>下一章</a></p><div class='site-ad'>站內廣告</div><div class='ad-box'>橫幅廣告</div><img src='/adimg/1.jpg' alt=''><img src='/pic/1.jpg' width='100'><div id='content'>" + sample().split('\n').drop(1).take(20).joinToString("") { "<p>$it</p>" } + "</div><div id='float'>漏掉的廣告</div><script>setTimeout(function(){var d=document.createElement('div');d.className='late-ad';d.textContent='後來才出現的廣告';document.body.prepend(d)},300)</script>")
          else -> MockResponse().setResponseCode(404)
        }
      }
    }
    start(java.net.InetAddress.getByName("0.0.0.0"), 0)
  }

  @Test fun c_formats() {
    main { Prefs.merge(mapOf("disclaimerAcceptedVersion" to "v1.0", "splashOn" to false, "themeMode" to "light", "shelfLayout" to "grid", "mangaMode" to "scroll")); AppState.remove(AppState.books); while (Nav.layers.isNotEmpty()) Nav.layers.removeAt(0); AppState.tab = 0 }
    ctx.startActivity(Intent(ctx, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    rest(1500)
    // PDF：六頁，每頁一個大數字
    val pdf = android.graphics.pdf.PdfDocument()
    for (n in 1..6) pdf.startPage(android.graphics.pdf.PdfDocument.PageInfo.Builder(420, 594, n).create()).let { p ->
      p.canvas.drawText("$n", 160f, 260f, Paint().apply { textSize = 180f; color = Color.rgb(47, 74, 158) })
      for (k in 0..11) p.canvas.drawText("第 $n 頁的第 ${k + 1} 行文字，測試清不清楚。", 40f, 330f + k * 20, Paint(Paint.ANTI_ALIAS_FLAG).apply { textSize = 13f })
      pdf.finishPage(p)
    }
    put("《PDF 測試》作者：閱多.pdf", ByteArrayOutputStream().also { pdf.writeTo(it) }.toByteArray())
    val b = main { AppState.books.first { it.isPdf } }
    assertEquals("PDF 測試" to "閱多", b.name to b.author)
    rest(900); shot("p1-shelf")
    main { com.yueduo.reader.reader.openBook(b) }; rest(2500)
    text("1 / 6"); shot("p2-pdf")
    for (i in 0..1) { dev.swipe(w / 2, h * 8 / 10, w / 2, h * 2 / 10, 20); rest(900) }
    rest(900); shot("p3-pdf-scrolled")
    val at = main { AppState.books.first { it.isPdf } }.durChapterPos
    dev.click(w / 3, h / 2); SystemClock.sleep(60); dev.click(w / 3, h / 2); rest(1800)
    shot("p4-pdf-zoomed")
    desc("切換為漫畫模式").click(); rest(2500)
    val page = main { AppState.books.first { it.isPdf } }.durChapterPos
    note("PDF $at → $page")
    assertTrue("換模式前要存進度", page >= 1)
    shot("p5-pdf-manga")
    dev.click(w / 2, h / 2); rest(900); text("下一頁"); shot("p6-pdf-manga-menu")
    tap("下一頁"); rest(1500)
    desc("切換為文件模式").click(); rest(2200)
    text("${page + 2} / 6"); shot("p7-pdf-back")
    desc("返回").click(); rest(1200)
    assertEquals(page + 1, main { AppState.books.first { it.isPdf } }.durChapterPos)
    note("PDF OK")

    // 訂閱
    val web = site()
    main { Nav.push { com.yueduo.reader.ui.RssView() }; com.yueduo.reader.ui.importRss() }; rest(1200)
    look(By.clazz("android.widget.EditText"))!!.text = "http://127.0.0.1:${web.port}/feed"; rest(400)
    tap("匯入"); text("測試訂閱站"); rest(1200); shot("p8-rss")
    tap("測試訂閱站"); text("第 1 篇文章：鐘聲與霧"); rest(1500); shot("p9-rss-list")
    tap("第 1 篇文章：鐘聲與霧"); rest(2500); shot("pa-rss-article")
    main { while (Nav.layers.isNotEmpty()) Nav.layers.removeAt(0); RssSource.save(emptyList()) }; rest(500)
    web.shutdown()
    note("RSS OK")

    // 自訂配色、閱讀頁顏色
    main { Nav.push { com.yueduo.reader.ui.PaletteEditor() } }; rest(1000)
    tap("櫻粉"); rest(600); shot("pb-palette")
    tap("主色"); rest(900); shot("pc-color")
    look(By.clazz("android.widget.EditText"))!!.text = "#2E7D5B"; rest(500)
    tap("確定"); rest(700); tap("套用"); rest(1200)
    assertEquals(0xFF2E7D5B.toInt(), main { (Prefs.map("customPalette")["accent"] as Number).toInt() })
    shot("pd-custom-shelf")
    main { Prefs.merge(mapOf("useCustomPalette" to false, "customPalette" to null)); com.yueduo.reader.ui.readerColors(false) }; rest(1000)
    shot("pe-reader-colors")
    main { while (Nav.layers.isNotEmpty()) Nav.layers.removeAt(0); Prefs.merge(mapOf("readerDayTheme" to 0, "readerCustomBg" to null, "readerCustomFg" to null)) }

    // 自動備份：選資料夾要走系統的畫面，各版本長得不同
    main { MainActivity.now!!.pickFolder { AutoBackup.use(it) } }; rest(3500)
    shot("pf-folder")
    fun hit(r: String) = dev.findObject(By.text(java.util.regex.Pattern.compile(r, java.util.regex.Pattern.CASE_INSENSITIVE)))?.also { it.click(); rest(1800) } != null
    if (dev.findObject(By.desc(java.util.regex.Pattern.compile("new folder|create new folder", java.util.regex.Pattern.CASE_INSENSITIVE)))?.also { it.click(); rest(1500) } != null || hit("new folder|create new folder")) {
      dev.findObject(By.clazz("android.widget.EditText"))?.text = "yd${SystemClock.uptimeMillis() % 100000}"; rest(500)
      hit("ok|create"); rest(1500)
    }
    hit("use this folder|select|allow access.*")
    hit("allow")
    rest(4000); shot("pg-folder-done")
    if (main { AutoBackup.on }) {
      wait("自動備份要寫好", 20_000) { Log.all.any { "自動備份完成" in it } }
      main { AutoBackup.changed(true) }; rest(3000)
      note("AUTOBACKUP OK ${Log.all.count { "自動備份完成" in it }} 次，${main { AutoBackup.place }}")
      main { AutoBackup.stop() }
    } else { note("AUTOBACKUP 系統畫面沒選到資料夾"); dev.pressBack(); rest(800) }
    ctx.startActivity(Intent(ctx, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)); rest(1200)
    main { while (Nav.layers.isNotEmpty()) Nav.layers.removeAt(0); AppState.remove(AppState.books) }; rest(500)
    for (l in Log.all.takeLast(20)) note("LOG $l")
    note("DONE FORMATS")
  }

  /** 等背景工作做完再拿結果 */
  private fun <T> later(f: suspend () -> T): T { var r: Result<T>? = null; main { AppState.scope.launch { r = runCatching { f() } } }; val t = SystemClock.uptimeMillis(); while (r == null && SystemClock.uptimeMillis() - t < 60_000) rest(100); return r!!.getOrThrow() }
  private fun clean() = main { while (Nav.layers.isNotEmpty()) Nav.layers.removeAt(0) }

  @Test fun c_tools() {
    val web = site()
    val src = BookSource(source("127.0.0.1", "工具站", web.port))
    main { Prefs.merge(mapOf("disclaimerAcceptedVersion" to "v1.0", "splashOn" to false, "themeMode" to "light", "shelfLayout" to "grid", "pageMode" to "slide")); AppState.remove(AppState.books); AppState.saveSource(src, null) }
    clean()
    ctx.startActivity(Intent(ctx, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    rest(1500)

    // 書源要驗證碼：送出要拿到字，取消才是取消
    val img = "data:image/png;base64," + android.util.Base64.encodeToString(jpg(Bitmap.createBitmap(120, 40, Bitmap.Config.ARGB_8888).apply { eraseColor(Color.GRAY) }, Bitmap.CompressFormat.PNG), android.util.Base64.NO_WRAP)
    for (go in listOf(true, false)) {
      var r: Result<String?>? = null
      main { AppState.scope.launch { r = runCatching { com.yueduo.reader.browser.askCaptcha(img) } } }
      text("送出"); rest(800)
      look(By.clazz("android.widget.EditText"))!!.text = "a7k9"
      rest(400)
      if (go) shot("t80-captcha")
      tap(if (go) "送出" else "取消")
      wait("驗證碼要有結果") { r != null }
      assertEquals(if (go) "a7k9" else null, r!!.getOrThrow())
    }
    note("CAPTCHA OK")

    // 通過驗證後網站仍不認 App 的連線：改由那個網頁抓
    strict = true
    val hard = "http://127.0.0.2:${web.port}"
    main { android.webkit.CookieManager.getInstance().removeAllCookies(null); CookieStore.remove(hard) }
    later { Http.data("$hard/b/2") }.let { assertTrue(Http.isChallenge(it.code, it.headers, it.body)) }
    var passed: Boolean? = null
    main { AppState.scope.launch { passed = com.yueduo.reader.browser.Web.challenge("$hard/b/2", Http.userAgent) } }
    rest(2500)
    val btn = look(By.text("VERIFYME"), 8000)
    if (btn != null) btn.click() else dev.click(w / 5, (h * 0.22f).toInt())
    wait("驗證要通過", 20_000) { passed != null }
    assertEquals(true, passed)
    assertTrue(com.yueduo.reader.browser.PageFetch.wants(hard))
    later { Http.data("$hard/b/2") }.let { assertEquals(200, it.code); assertTrue(String(it.body).contains("完整的簡介。")) }
    later { Http.data("$hard/echo", "POST", "k=中文", mapOf("X-Own" to "我".hashCode().toString(), "Content-Type" to "text/plain")) }.let { assertTrue(String(it.body), String(it.body).contains("POST|${"我".hashCode()}|k=中文")) }
    later { Http.data("$hard/cover.png") }.let { assertEquals("image/png", it.headers["content-type"]); assertNotNull(Images.size(it.body)) }
    KvStore.put("pageFetchHosts", null)
    strict = false
    note("PAGEFETCH OK")

    // 編輯書源、實際跑一次
    main { Nav.push { com.yueduo.reader.ui.SourceEditor(src) } }; rest(1000)
    shot("t81-source-editor")
    tap("搜尋"); rest(500)
    shot("t82-source-search-rules")
    tap("JSON"); rest(700)
    shot("t83-source-json")
    desc("除錯").click(); rest(900)
    look(By.clazz("android.widget.EditText"))
    dev.findObjects(By.clazz("android.widget.EditText")).minBy { it.visibleBounds.height() }.text = "霧中"
    rest(400)
    tap("開始"); rest(2500)
    text("✓ 完成，書源可以正常使用")
    shot("t84-source-debug")
    clean(); rest(400)

    // 詳情、編輯書籍
    val b = later { WebBook(src, ScriptWorker.detail).search("霧中") }.first { it.name == "霧中" }
    main { Nav.push { com.yueduo.reader.ui.DetailView(b) } }; rest(2500)
    text("匯出 EPUB")
    tap("加入書架"); rest(500)
    shot("t85-detail-export")
    desc("編輯書籍").click(); rest(1000)
    shot("t86-book-editor")
    look(By.clazz("android.widget.EditText"))
    dev.findObjects(By.clazz("android.widget.EditText"))[1].text = "霧中・自訂"
    rest(400)
    tap("儲存"); rest(900)
    assertEquals("霧中・自訂" to listOf("name"), main { AppState.books.first { it.bookUrl == b.bookUrl }.let { it.name to it.customFields } })
    desc("重新整理").click(); rest(2000)
    assertEquals("重新整理不能蓋掉自訂的書名", "霧中・自訂", main { AppState.books.first { it.bookUrl == b.bookUrl }.name })

    // 下載、匯出、淨化、替換章節
    tap("快取全書")
    wait("要下載完", 60_000) { AppState.books.first { it.bookUrl == b.bookUrl }.let { k -> ChapterStore.cached(k).size == chapters && Downloader.progress.isEmpty() } }
    val k = main { AppState.books.first { it.bookUrl == b.bookUrl } }
    val toc = ChapterStore.loadToc(k)!!
    val ep = File(ctx.cacheDir, "e.epub")
    val (items, miss) = BookExport.collect(k, toc)
    assertEquals(chapters to 0, items.size to miss)
    ep.outputStream().use { BookExport.epub(k, items, it) }
    LocalBook.import(ep, "e.epub").let { e -> assertEquals(chapters, e.totalChapters); ChapterStore.remove(e) }
    note("EXPORT OK")
    clean(); rest(400)
    main { ReplaceRules.save(listOf(ReplaceRule(1, "鐘換鼓", pattern = "鐘聲", replacement = "鼓聲", group = "測試"), ReplaceRule(2, "停用的", pattern = "x", enabled = false))) }
    ChapterPatches.apply(k, ChapterPatches.plan(ChapterDoc.read("第2章 新.txt", (1..30).joinToString("\n") { "這是替換進去的第 $it 段正文。" }.toByteArray()) + ChapterDoc.read("番外 小故事.txt", "番外的正文。".toByteArray()), toc), toc)
    main { com.yueduo.reader.reader.openBook(k.copy(durChapterIndex = 1, durChapterPos = 0)) }; rest(2500)
    shot("t87-patched-chapter")
    dev.click(w / 2, h / 2); rest(900)
    text("替換版")
    shot("t88-patched-menu")
    tap("替換版"); rest(1500)
    shot("t89-original")
    text("原版")
    tap("目錄"); rest(1000)
    text("已替換"); text("替換章節")
    shot("t90-toc-tags")
    tap("替換章節"); rest(1000)
    text("已套用 2 章")
    shot("t91-patch-sheet")
    dev.pressBack(); rest(800)
    main { Nav.push { com.yueduo.reader.ui.ReplaceRulesView() } }; rest(900)
    shot("t92-rules")
    tap("鐘換鼓"); rest(900)
    shot("t93-rule-editor")
    clean(); rest(600)
    main { ChapterPatches.clear(k); ReplaceRules.save(emptyList()) }

    // 紀錄、統計、下載管理、Cookie、目錄規則、導覽列、開屏圖片
    main { CookieStore.set("https://cookie.test", "a=1; b=2"); AppState.tab = 5 }; rest(700)
    shot("t94-me")
    tap("閱讀紀錄"); rest(900); text("霧中・自訂"); shot("t95-history"); dev.pressBack(); rest(700)
    tap("下載管理"); rest(1200); text("$chapters / $chapters 章"); shot("t96-downloads"); dev.pressBack(); rest(700)
    reveal("TXT 目錄規則"); tap("TXT 目錄規則"); rest(1000); shot("t97-toc-rules"); dev.pressBack(); rest(700)
    main { Nav.push { com.yueduo.reader.ui.CookieView() } }; rest(900); text("cookie.test"); shot("t98-cookies"); clean(); rest(400)
    main { Nav.push { com.yueduo.reader.ui.StatsView() } }; rest(1000); shot("t99a-stats"); clean(); rest(400)
    main { CookieStore.remove("https://cookie.test"); Prefs.merge(mapOf("navLabels" to "selected", "hiddenTabs" to listOf(1, 2))) }; rest(900)
    shot("t99b-nav-hidden")
    main { Prefs.merge(mapOf("navLabels" to null, "hiddenTabs" to null)); Nav.push { com.yueduo.reader.ui.SplashSettings() } }; rest(1800)
    shot("t99c-splash-settings")
    main { com.yueduo.reader.ui.Splash.showing = "splash1" }; rest(900)
    shot("t99d-splash"); rest(2200)
    assertNull(main { com.yueduo.reader.ui.Splash.showing })
    clean()
    main { AppState.deleteSources(setOf(src.url)); AppState.remove(AppState.books) }
    rest(500)
    for (l in Log.all.takeLast(30)) note("LOG $l")
    note("DONE TOOLS")
    web.shutdown()
  }

  @Test fun d_interop() {
    val old = Http.base
    Http.base = Http.base.newBuilder().addInterceptor(fakeBaozi()).build()
    main { Prefs.merge(mapOf("disclaimerAcceptedVersion" to "v1.0", "splashOn" to false, "themeMode" to "light", "mangaMode" to "scroll", "webdavUrl" to "")); AppState.remove(AppState.books); while (Nav.layers.isNotEmpty()) Nav.layers.removeAt(0); AppState.tab = 0 }
    ctx.startActivity(Intent(ctx, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    rest(1500)
    fun asset(n: String) = ins.context.assets.open(n).use { it.readBytes() }

    // 書源自己重組被打亂的圖（4×4 切片）
    val jump = Aidoku.install(asset("ja.shonenjumpplus-v2.aix"))
    val src = Bitmap.createBitmap(64, 64, Bitmap.Config.ARGB_8888)
    val cv = Canvas(src)
    for (e in 0 until 16) cv.drawRect((e % 4 * 16).toFloat(), (e / 4 * 16).toFloat(), (e % 4 * 16 + 16).toFloat(), (e / 4 * 16 + 16).toFloat(), Paint().apply { color = Color.rgb(e * 15, 0, 0) })
    val o = kotlinx.coroutines.runBlocking { Aidoku.runtime(jump.id).process(jpg(src, Bitmap.CompressFormat.PNG), 200, emptyMap(), "https://cdn-ak-img.shonenjumpplus.com/public/page/1.jpg", emptyMap(), mapOf("width" to "64", "height" to "64")) }
    assertEquals(64 to 64, o.width to o.height)
    for (e in 0 until 16) { val d = e % 4 * 4 + e / 4; assertEquals("第 $e 格", (e * 15).toDouble(), Color.red(o.getPixel(d % 4 * 16 + 8, d / 4 * 16 + 8)).toDouble(), 6.0) }
    main { Aidoku.uninstall(jump) }
    note("DESCRAMBLE OK")

    val s = Aidoku.install(asset("zh.baozimanhua-v7.aix"))
    main { AppState.tab = 3 }; rest(800)
    desc("Aidoku 漫畫源").click(); rest(1200)
    shot("100-aidoku-installed")
    tap("可安裝"); rest(1500)
    shot("101-aidoku-empty-repo")
    dev.pressBack(); rest(700)
    main { AppState.tab = 1 }; rest(600)
    if (main { AppState.exploreSources.isNotEmpty() }) tap("Aidoku")
    rest(4000)
    shot("102-aidoku-explore")
    desc("搜尋").click(); rest(1500)
    look(By.clazz("android.widget.EditText"))!!.text = "測試"
    rest(1500)
    low("搜尋"); rest(2500)
    shot("103-aidoku-search")
    tap("漫畫 1 號"); rest(2500)
    text("第1話 標題1")
    shot("104-aidoku-detail")
    tap("加入書架"); rest(500)
    tap("開始閱讀"); rest(4000)
    shot("105-aidoku-manga")
    assertEquals(2, book().type)
    assertTrue("要看得到圖", main { com.yueduo.reader.manga.PictureCache.aspects.isNotEmpty() })
    dev.pressBack(); rest(1200); dev.pressBack(); rest(900)
    main { Nav.push { com.yueduo.reader.ui.AidokuBrowse(s) } }; rest(2500)
    tap("全部"); rest(1500); tap("篩選"); rest(900)
    shot("106-aidoku-filter")
    tap("完成"); rest(500)
    tap("設定"); rest(900)
    shot("107-aidoku-settings")
    main { while (Nav.layers.isNotEmpty()) Nav.layers.removeAt(0) }; rest(500)

    // 瀏覽器：去廣告、閱讀模式、遮蔽、下載
    val web = novelSite()
    val at = "http://127.0.0.1:${web.port}"
    main { AppState.tab = 6 }; rest(900)
    shot("110-browser-home")
    main { Prefs.set("adUpdate", "off"); com.yueduo.reader.browser.AdBlocker.update(listOf(com.yueduo.reader.browser.AdList.add("$at/rules.txt").id)) }
    wait("規則載入", 60_000) { com.yueduo.reader.browser.AdBlocker.engine != null && com.yueduo.reader.browser.AdBlocker.busy.isEmpty() }
    main { Nav.push { com.yueduo.reader.browser.WebBrowserView("$at/n/3") } }
    rest(4000)
    shot("111-browser-page")
    assertTrue("一般的圖要載入：$asked", "/pic/1.jpg" in asked)
    assertFalse("廣告圖要擋：$asked", "/adimg/1.jpg" in asked)
    for (t in listOf("站內廣告", "橫幅廣告", "後來才出現的廣告")) assertFalse("「$t」要藏起來", dev.hasObject(By.text(t)))
    desc("更多").click(); rest(800)
    shot("112-browser-menu")
    tap("這個網站不擋廣告"); rest(3000)
    assertTrue("關掉後要載入廣告圖", "/adimg/1.jpg" in asked)
    shot("113-browser-allowed")
    desc("更多").click(); rest(800); tap("恢復去廣告"); rest(2500)
    desc("更多").click(); rest(800); tap("點選遮蔽廣告"); rest(900)
    dev.click(w / 2, h / 2); rest(1200)
    shot("114-browser-pick")
    text("遮蔽這個區塊？"); tap("遮蔽"); rest(900)
    assertEquals(1, main { WebData.blocks("$at/n/3").size })
    tap("完成"); rest(500)
    main { WebData.setBlocks("$at/n/3", emptyList()) }
    tap("閱讀模式"); rest(3500)
    shot("115-browser-reader")
    dev.pressBack(); rest(1500); tap("不用"); rest(700)
    desc("加入書架").click(); rest(2500)
    val b = main { AppState.books.first { it.origin == WebReader.ORIGIN } }
    assertEquals(listOf("某書", 8, 2), listOf(b.name, b.totalChapters, b.durChapterIndex))
    look(By.clazz("android.widget.EditText"))!!.click(); rest(1200)
    look(By.clazz("android.widget.EditText"))!!.text = "$at/book.txt"
    rest(400)
    shot("115b-browser-typing")
    dev.pressEnter()
    wait("下載的書要進書架") { AppState.books.any { it.name == "下載的書" } }
    main { Nav.push { com.yueduo.reader.browser.BrowserSettings() } }; rest(900)
    shot("116-browser-settings")
    tap("規則清單"); rest(900)
    shot("117-ad-lists")
    main { while (Nav.layers.isNotEmpty()) Nav.layers.removeAt(0) }; rest(500)
    assertTrue(main { WebData.list(WebData.HISTORY).any { it.url == "$at/n/3" } })

    // 備份 → 清空 → 還原
    main { AppState.tab = 5 }; rest(600)
    reveal("備份與同步"); tap("備份與同步"); rest(1200)
    shot("118-backup")
    val n = main { AppState.books.size }
    val names = main { AppState.books.map { it.name }.toSet() }
    val f = later { AppState.backupFile() }
    note("BACKUP ${f.length()} bytes")
    main { AppState.remove(AppState.books); Aidoku.uninstall(s) }; rest(1200)
    val msg = later { AppState.restore(f) }
    note("RESTORE $msg")
    assertEquals(n, main { AppState.books.size })
    assertEquals(names, main { AppState.books.map { it.name }.toSet() })
    assertEquals(listOf(s.id), Aidoku.installed.map { it.id })
    assertFalse("本機書的檔案也要回來", ChapterStore.missing(main { AppState.books.first { it.isLocal } }))
    dev.pressBack(); rest(600)
    main { AppState.tab = 0 }; rest(1500)
    shot("119-restored")
    main { for (l in com.yueduo.reader.browser.AdList.all) if (l.custom) com.yueduo.reader.browser.AdBlocker.remove(l); JsonFile.flushAll() }
    note("PERF4 " + Perf.all.joinToString { "${it.name} 平均${it.average.toInt()}ms 最慢${it.worst.toInt()}ms ${it.count}次" })
    for (l in Log.all.takeLast(60)) note("LOG $l")
    note("DONE4")
    Http.base = old
    web.shutdown()
  }

  // MARK: 書源很多時綜合發現不能卡

  @Test fun d_many() {
    val web = site()
    // 每 5 個有 1 個連得上但永遠不回
    val dead = java.net.ServerSocket(0, 200)
    val names = "編輯推薦 人氣榜 月票榜 完本精選 新書上架 玄幻 仙俠 都市 歷史 科幻 遊戲 懸疑 軍事 體育 武俠 奇幻 靈異 輕小說 穿越 重生 系統 末世 同人 言情 校園 職場 推理 競技 諜戰 田園 種田 宮鬥 宅鬥 快穿 無限流 諸天 洪荒 修真 民國 短篇".split(" ")
    val l = List(150) { i ->
      val port = if (i % 5 == 0) dead.localPort else web.port
      source("127.0.0.1", "源$i", web.port) + mapOf("bookSourceUrl" to "many$i", "exploreUrl" to names.mapIndexed { k, t -> "$t::http://127.0.0.1:$port/m/$i/$k?p={{page}}" }.joinToString("\n"))
    }
    main {
      while (Nav.layers.isNotEmpty()) Nav.layers.removeAt(0)
      AppState.remove(AppState.books); AppState.deleteSources(AppState.sources.map { it.url }.toSet())
      Prefs.merge(mapOf("disclaimerAcceptedVersion" to "v1.0", "splashOn" to false, "discoverBlocked" to null, "discoverWiden" to false))
      for (s in l) AppState.saveSource(BookSource(s), null)
      AppState.add(Book(name = "常看的書", author = "某人", kind = "玄幻", bookUrl = "liked", origin = "many7", lastReadTime = System.currentTimeMillis()))
    }
    ctx.startActivity(Intent(ctx, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    rest(2500)
    // 主執行緒多久沒動
    val gaps = java.util.Collections.synchronizedList(ArrayList<Long>())
    var last = 0L
    val tick = object : Runnable { override fun run() { val now = android.os.SystemClock.uptimeMillis(); if (last > 0 && now - last > 60) gaps += now - last; last = now; android.os.Handler(android.os.Looper.getMainLooper()).postDelayed(this, 10) } }
    main { tick.run() }
    fun stuck(n: String) { synchronized(gaps) { note("MANY $n：停住 ${gaps.size} 次，共 ${gaps.sum()} 毫秒，最久 ${gaps.maxOrNull() ?: 0}"); gaps.clear() } }
    main { KvStore.put("exploreMixed", "1"); AppState.tab = 1 }
    assertNotNull("推薦要出得來", look(By.text("今日精選"), 30_000)); stuck("出現推薦")
    rest(10_000); stuck("推薦之後"); shot("119-many-home")
    repeat(8) { dev.swipe(w / 2, h * 4 / 5, w / 2, h / 5, 12); rest(700) }; stuck("往下滑"); shot("119-many-scroll")
    for (t in listOf("分類", "榜單")) { tap(t); rest(9000); stuck(t); shot("119-many-$t") }
    assertNotNull("榜單要有書", look(By.textContains("之1")))
    assertEquals("每個書源的欄目都要在", 150, main { com.yueduo.reader.ui.DiscoverStore.feeds.keys.count { it.startsWith("many") } })
    assertNotNull("常用的書源排最前面", look(By.text("源7類1書1之1")))
    main { android.os.Handler(android.os.Looper.getMainLooper()).removeCallbacks(tick); KvStore.put("exploreMixed", null); AppState.tab = 0; AppState.remove(AppState.books); AppState.deleteSources(AppState.sources.map { it.url }.toSet()); Prefs.set("discoverWiden", null) }
    dead.close(); web.shutdown()
  }

  // MARK: 綜合發現、書本大小、圖片背景

  @Test fun e_discover() {
    val web = site()
    val old = Http.base
    Http.base = Http.base.newBuilder().addInterceptor(fakeBaozi()).build()
    main { while (Nav.layers.isNotEmpty()) Nav.layers.removeAt(0); AppState.remove(AppState.books); AppState.deleteSources(AppState.sources.map { it.url }.toSet()); for (a in Aidoku.installed) Aidoku.uninstall(a)
      Prefs.merge(mapOf("disclaimerAcceptedVersion" to "v1.0", "splashOn" to false, "themeMode" to "light", "shelfLayout" to "grid", "shelfSize" to 1, "pageMode" to "slide", "discoverBlocked" to null, "discoverDislike" to null, "readerFollowApp" to false, "readerNightMode" to false)); KvStore.put("exploreMixed", "0"); KvStore.put("discoverType", "0") }
    ctx.startActivity(Intent(ctx, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    rest(1500)
    Aidoku.install(ins.context.assets.open("zh.baozimanhua-v7.aix").use { it.readBytes() })
    main { AppState.scope.launch { AppState.importText(Json.string(listOf(source("127.0.0.1", "甲站", web.port), source("localhost", "乙站", web.port)))) } }
    text("導入"); tap("導入"); rest(900)
    main { AppState.add(Book(name = "常看的書", author = "某人", kind = "玄幻", bookUrl = "liked", origin = "x", lastReadTime = System.currentTimeMillis())); AppState.tab = 1 }
    text("綜合發現"); rest(1200)
    shot("120-explore-modes")
    tap("綜合發現")
    text("今日精選"); rest(2500)
    shot("121-discover-home")
    assertTrue("精選要寫為什麼推", look(By.text("同類：玄幻")) != null)
    // 手機自己的斷詞
    for ((s, w, yes) in listOf(Triple("她是当红大明星", "大明", false), Triple("中原神话传说", "原神", false), Triple("百合花开", "百合", false), Triple("穿越大明当皇帝", "大明", true), Triple("回到大明做王爷", "大明", true), Triple("穿越成修仙者", "修仙", true),
      Triple("末世文女主", "末世", true), Triple("我在原神当厨子", "原神", true), Triple("人在木叶", "木叶", true), Triple("综漫里的病娇妹妹", "病娇", true), Triple("成为大反派之后", "反派", true), Triple("无限流恐怖游戏", "无限流", true), Triple("她在豪门当保姆", "豪门", true)))
      assertEquals("$s 切成 ${Words.cuts(s)}", yes, Words.count(s, listOf(w)).isNotEmpty())
    assertFalse("按書源不做", dev.hasObject(By.text("按書源")))
    tap("新書")
    text("新書搶先"); rest(1500)
    shot("122-discover-fresh")
    val n = main { AppState.books.size }
    desc("加入書架").click()
    wait("＋ 要加進書架") { AppState.books.size == n + 1 }
    for (i in 0..5) { dev.swipe(w / 2, h * 3 / 4, w / 2, h / 4, 8); rest(500) }
    desc("回到頂端").click(); rest(1500)
    text("新書搶先")
    tap("分類"); text("更多"); rest(1500)
    shot("123-discover-category")
    tap("榜單"); text("這些書源沒有這類欄目")
    tap("2 個書源"); text("參與的書源"); rest(500)
    tap("乙站"); rest(500)
    shot("124-discover-settings")
    dev.pressBack(); text("1 個書源")
    main { Discover.block(setOf("http://localhost:${web.port}"), false) }

    // 漫畫：Aidoku
    tap("推薦"); tap("小說"); tap("漫畫")
    text("今日精選"); rest(2500)
    shot("125-discover-aidoku")
    tap("分類"); text("戀愛"); text("更多"); rest(1200)
    shot("126-discover-aidoku-category")
    main { KvStore.put("exploreMixed", "0"); AppState.tab = 0 }; rest(800)
    val f = Discover.wrap(Aidoku.installed[0])
    assertTrue(kotlinx.coroutines.runBlocking { Discover.kinds(f, true) }.size >= 20)
    note("DISCOVER OK")

    // 書本大小：越選越小
    var last = Int.MAX_VALUE
    for ((i, t) in listOf("大", "標準", "小", "最小").withIndex()) {
      desc("排序與大小").click(); rest(500); if (i == 0) shot("127-shelf-menu"); tap(t); rest(900)
      shot("127-shelf-$i")
      val now = main { com.yueduo.reader.ui.Covers.places["x|liked"]!!.size.width }
      assertTrue("「$t」要比上一段小：$last → $now", now < last)
      last = now
    }
    main { Prefs.set("shelfSize", 1) }

    // 分類裡也有資料夾、只算那一類；長按資料夾有選單；拖資料夾換位置；排序
    val keep = main { AppState.books }
    main {
      for ((n, t, g) in listOf(Triple("資料夾裡一", 0, "追更中"), Triple("資料夾裡二", 0, "追更中"), Triple("資料夾漫畫", 2, "追更中"), Triple("漫畫書", 2, ""), Triple("收著的書", 0, "看完的"))) AppState.add(Book(name = n, bookUrl = "fold-$n", origin = "x", type = t, group = g, totalChapters = 9))
      Prefs.set("shelfFolders", listOf("追更中", "看完的")); Prefs.set("showContinueCard", false)
    }; rest(900)
    tap("小說"); rest(900)
    text("2 本"); shot("127-folder-novel")
    tap("追更中"); rest(1200)
    text("資料夾裡一"); assertNull("小說分類的資料夾裡不能有漫畫", dev.findObject(By.text("資料夾漫畫")))
    dev.pressBack(); rest(1200)
    tap("漫畫"); rest(900)
    text("1 本"); text("漫畫書"); assertEquals("漫畫", Prefs.string("shelfKind"))
    look(By.textStartsWith("全部 "))!!.click(); rest(900)
    fun spot(t: String) = text(t).visibleBounds.let { it.left + 60f to it.top - 120f }
    val (fx, fy) = spot("追更中")
    val (gx, gy) = spot("看完的")
    fun press(x: Float, y: Float, a: Float, b: Float, name: String?) {
      val t = SystemClock.uptimeMillis()
      fun send(k: Int, x: Float, y: Float) { val e = MotionEvent.obtain(t, SystemClock.uptimeMillis(), k, x, y, 0).also { it.source = InputDevice.SOURCE_TOUCHSCREEN }; ins.uiAutomation.injectInputEvent(e, true); e.recycle() }
      send(MotionEvent.ACTION_DOWN, x, y); rest(900)
      if (a != x || b != y) for (i in 1..12) { send(MotionEvent.ACTION_MOVE, x + (a - x) * i / 12, y + (b - y) * i / 12); SystemClock.sleep(25) }
      rest(300); if (name != null) shot(name)
      send(MotionEvent.ACTION_UP, a, b); rest(900)
    }
    press(fx, fy, gx, gy, "127-folder-drag")
    assertEquals("拖過去要換位置", listOf("看完的", "追更中"), main { AppState.folders.take(2) })
    press(gx, gy, gx, gy, null)
    text("解散資料夾（書回到書架）"); shot("127-folder-menu")
    tap("置頂"); rest(900)
    assertEquals("置頂", "追更中", main { AppState.folders.first() })
    desc("排序與大小").click(); tap("書名"); rest(900); shot("127-sort-name")
    assertEquals("name", Prefs.string("shelfSort"))
    main { Prefs.merge(mapOf("shelfSort" to "recent", "shelfKind" to "", "showContinueCard" to true)); AppState.remove(AppState.books.filter { it.bookUrl.startsWith("fold-") }) }; rest(900)
    assertEquals(keep.size, main { AppState.books.size })

    // 圖片背景
    val pic = Bitmap.createBitmap(900, 1600, Bitmap.Config.ARGB_8888).also { b -> val c = Canvas(b); for (y in 0..15) for (x in 0..8) c.drawRect(x * 100f, y * 100f, x * 100f + 100, y * 100f + 100, Paint().apply { color = Color.HSVToColor(floatArrayOf(18f * y + 15, 0.5f, if ((x + y) % 2 == 0) 0.9f else 0.65f)) }) }
    val d = com.yueduo.reader.ui.Backdrop
    val file = d.store(jpg(pic))
    main { d.use(file, false); d.save(d.look(false)!!.copy(mask = 0.5), false); com.yueduo.reader.ui.ReaderTheme.pick(com.yueduo.reader.ui.ReaderTheme.IMAGE_DAY, false) }
    put("《霧中鐘聲》作者：測試.txt", sample().toByteArray())
    main { com.yueduo.reader.reader.openBook(AppState.books[0]) }; rest(2500)
    shot("128-photo-page")
    val at = Bitmap.createScaledBitmap(android.graphics.BitmapFactory.decodeFile(File(out, "128-photo-page.png").path), 9, 16, true)
    assertNotEquals("上下顏色要不同，表示圖有畫出來", at.getPixel(4, 2), at.getPixel(4, 13))
    main { Prefs.set("pageMode", "curl") }; rest()
    hold(w * 0.9f, h * 0.85f, w * 0.45f, h * 0.7f, "129-photo-curl")
    main { d.save(d.look(false)!!.copy(blur = 12.0, light = true), false); Prefs.set("pageMode", "scroll") }; rest(1200)
    shot("130-photo-scroll")
    main { com.yueduo.reader.ui.readerColors(false) }; rest(1200)
    text("遮罩")
    shot("131-photo-sheet")
    assertTrue("要跟著備份", UserFiles.imported(emptyList()).any { it.path.startsWith("files/reader_bg/") })
    tap("移除"); rest(800)
    assertNull(main { d.look(false) })
    assertTrue("沒在用的圖要刪掉", File(Paths.root, "reader_bg").list().isNullOrEmpty())
    main { while (Nav.layers.isNotEmpty()) Nav.layers.removeAt(0); Prefs.merge(mapOf("pageMode" to "slide", "readerFollowApp" to true)) }; rest(500)
    note("PHOTO OK")
    note("PERF5 " + Perf.all.joinToString { "${it.name} 平均${it.average.toInt()}ms 最慢${it.worst.toInt()}ms ${it.count}次" })
    for (l in Log.all.takeLast(30)) note("LOG $l")
    note("DONE5")
    Http.base = old
    web.shutdown()
  }

  // MARK: 2.4.0：推薦、多閱、AI 推書、書源檢測、訂閱管理、番茄、翻譯、短劇、網頁影視漫畫

  private val told = java.util.Collections.synchronizedList(ArrayList<String>())
  private fun batchSite() = MockWebServer().apply {
    val tall = ins.context.assets.open("v2.mp4").use { it.readBytes() }
    dispatcher = object : Dispatcher() {
      override fun dispatch(r: RecordedRequest): MockResponse {
        val u = r.requestUrl!!
        val p = u.encodedPath
        fun html(s: String) = MockResponse().setHeader("Content-Type", "text/html; charset=utf-8").setBody("<html><head><title>測試頁</title><meta name='viewport' content='width=device-width'></head><body>$s</body></html>")
        fun json(s: String) = MockResponse().setHeader("Content-Type", "application/json; charset=utf-8").setBody(s)
        fun row(i: Int, n: String, k: String) = "<div class='b'><a class='n' href='/b/$i'>$n</a><i>作者$i</i><img src='/i/$i.jpg'><p>這是《$n》的簡介，寫了一些故事開頭，主角在小鎮醒來。</p><s>$k</s><u>第60章 終點</u></div>"
        val kinds = listOf("歷史", "懸疑", "科幻", "體育")
        val square by lazy { ByteArrayOutputStream().also { o -> Bitmap.createBitmap(512, 512, Bitmap.Config.ARGB_8888).also { b -> Canvas(b).run { drawColor(Color.WHITE); for (x in 0..7) for (y in 0..7) if ((x * 3 + y * 5) % 4 < 2) drawRect(x * 64f, y * 64f, x * 64f + 64, y * 64f + 64, Paint().apply { color = Color.BLACK }) } }.compress(Bitmap.CompressFormat.PNG, 100, o) }.toByteArray().let { android.util.Base64.encodeToString(it, android.util.Base64.NO_WRAP) } }
        return when {
          p == "/ai/v1/models" -> json("""{"data":[{"id":"m1"},{"id":"m2"}]}""")
          p.startsWith("/ai/v1/") -> {
            val b = Json.parse(r.body.readUtf8()).asMap()
            val m = b["messages"].asList().map { Json.text(it.asMap()["content"]) }
            told += m.joinToString("\n")
            val t = when {
              "整理成筆記" in m[0] -> "林動來到小鎮，遇見守鐘人。"
              "寫一份前情提要" in m[0] -> "【一句話】\n林動正在找失蹤的鐘。\n【劇情回顧】\n・林動來到小鎮\n・鐘聲在半夜響起\n【人物現況】\n・林動：在鐘樓下\n【還沒解開的事】\n・誰敲了鐘"
              "只能根據提供的內容" in m[0] -> "鐘聲一共響了七下〔1〕。"
              "幫讀者找書" in m[0] -> """{"reply":"這幾本節奏都很快。","books":[{"name":"歷史書3","author":"作者3","type":"小說","why":"步調快，主角聰明"},{"name":"不存在的書","author":"無名","type":"小說","why":"x"}],"words":["懸疑"]}"""
              "小說譯者" in m[0] -> Json.string(mapOf("lines" to Json.parse(m[1]).asMap()["lines"].asList().map { mapOf("id" to it.asMap()["id"], "text" to "她站在車站前，看著雨一直下。") }, "names" to mapOf("Mary" to "瑪莉")))
              else -> "OK"
            }
            json(Json.string(mapOf("choices" to listOf(mapOf("message" to mapOf("content" to t))))))
          }
          // 番茄
          p == "/bookshelf" -> html("<h2>假的番茄書架頁</h2>")
          p == Fanqie.LOGIN -> html("""<style>body{margin:0;min-width:1280px}.writer-login{height:100vh;background:#333}.writer-login__content{height:100%;position:relative}.writer-login__content__form{position:absolute;left:732px;top:40%;width:428px;height:428px;background:#fff}</style>
            <div class='writer-login'><div class='writer-login__background'>背景</div><div class='writer-login__content'><div class='writer-login__content__form slogin-pc-login-form'>
            <span class='slogin-pc-form-header__title__tab'>验证码登录</span> <span class='slogin-pc-form-header__title__tab' onclick="document.getElementById('q').innerHTML='<img width=148 src=data:image/png;base64,$square>'">扫码登录</span><div id='q'></div></div></div></div>""")
          "bookshelf/info" in p -> json("""{"code":0,"data":{"book_shelf_info":[{"book_id":11,"group_name":"追更"},{"book_id":12}]}}""")
          p == Fanqie.PROGRESS -> json("""{"code":0,"data":[{"book_id":11,"item_id":"9","read_timestamp":1700000000}]}""")
          "read_history" in p -> json("""{"code":0,"data":{"has_more":false,"data_list":[{"book_id":13,"read_timestamp_ms":1600000000000}]}}""")
          p == Fanqie.DETAIL -> json("""{"code":0,"data":{"detail_list":[{"book_id":11,"book_name":"歷史書3","author":"作者3","item_show_title":"第12章 標題12","real_chapter_order":"12","serial_count":"60"},{"book_id":12,"book_name":"找不到的書","author":"誰"},{"book_id":13,"book_name":"看過的書","author":"甲"}]}}""")
          // 書源
          p == "/s" -> html((1..8).joinToString("") { row(it, kinds[(it + 1) % 4] + "書$it", kinds[(it + 1) % 4] + ",連載中,9.1,32.5萬字,2026-12-20") })
          p.startsWith("/k/") -> { val k = p.last() - '0'; html((1..12).joinToString("") { row(it + 20 * k, (if (k > 3) "榜上" else kinds[k]) + "書${it + 20 * k}", if (k > 3) kinds[it % 4] else kinds[k]) }) }
          p.startsWith("/b/") -> html("<h1>書</h1><p>完整的簡介。</p><ul>" + (1..60).joinToString("") { "<li><a href='/c/$it'>第${it}章 標題$it</a></li>" } + "</ul>")
          p.startsWith("/c/") -> html("<div id='t'>" + (1..12).joinToString("") { "<p>第${p.drop(3)}章的第${it}段，他推開窗，聽見遠處傳來鐘聲，一共七下。" + (if (it % 2 == 0) "<comment count=\"${it * 9}\" onPress=\"java.showReadingBrowser('http://127.0.0.1:$port/cmt','段評')\"></comment>" else "") + "</p>" } + "</div>")
          p == "/cmt" -> html("<h3>段評</h3><p>這段寫得真好</p>")
          // 短劇
          p == "/sb" -> html("<ul>" + (1..45).joinToString("") { "<li><a href='/sc/$it'>第${it}集</a></li>" } + "</ul>")
          p.startsWith("/sc/") -> html("<div id='t'>/v2/${p.drop(4)}.mp4</div>")
          p.startsWith("/v2/") -> { val g = Regex("bytes=(\\d+)-(\\d*)").find(r.getHeader("Range") ?: ""); val a = g?.groupValues?.get(1)?.toInt() ?: 0; val e = g?.groupValues?.get(2)?.toIntOrNull() ?: (tall.size - 1); MockResponse().setResponseCode(if (g == null) 200 else 206).setHeader("Content-Type", "video/mp4").setHeader("Accept-Ranges", "bytes").setHeader("Content-Range", "bytes $a-$e/${tall.size}").setBody(okio.Buffer().write(tall, a, e - a + 1)) }
          // 網頁影視、網頁漫畫
          p == "/vid" -> html("<h3>影片頁</h3><video src='/v2/web.mp4' style='width:100%;height:300px' autoplay muted playsinline loop></video>")
          p.startsWith("/wm/") -> { val n = p.drop(4).toInt(); html("<h1>第${n}話 鐘樓</h1><div class='pics'>" + (1..4).joinToString("") { "<div><img data-original='/i/w$n-$it.jpg' src='/loading.gif'></div>" } + "</div>" + (if (n < 3) "<a href='/wm/${n + 1}'>下一話</a>" else "")) }
          p == "/imgs" -> html("<a m='{&quot;murl&quot;:&quot;http://127.0.0.1:$port/i/big.jpg&quot;}'><img src='/i/small.jpg' width=300 height=400></a>")
          p.startsWith("/i/") -> MockResponse().setHeader("Content-Type", "image/jpeg").setBody(okio.Buffer().write(comic(600, 840, p.drop(3).removeSuffix(".jpg"), listOf(0xFF2F5552, 0xFF3E5468, 0xFF5C4867, 0xFF7D6440)[p.hashCode().mod(4)].toInt()))).apply { if ("w1-3" in p) throttleBody(20_000, 1, java.util.concurrent.TimeUnit.SECONDS) }
          else -> MockResponse().setResponseCode(404)
        }
      }
    }
    start(java.net.InetAddress.getByName("0.0.0.0"), 0)
  }

  @Test fun f_batch() {
    val web = batchSite()
    val port = web.port
    val at = "http://127.0.0.1:$port"
    val old = Http.base
    // Google 翻譯也換成假的
    Http.base = Http.base.newBuilder().addInterceptor { c ->
      if (c.request().url.host != "translate.googleapis.com") return@addInterceptor c.proceed(c.request())
      val n = okio.Buffer().also { c.request().body!!.writeTo(it) }.readUtf8().split("&").size
      okhttp3.Response.Builder().request(c.request()).protocol(okhttp3.Protocol.HTTP_1_1).code(200).message("OK").body(okhttp3.ResponseBody.Companion.run { Json.string(List(n) { "瑪莉站在車站前面，雨一直下個不停。" }).toResponseBody(null) }).build()
    }.build()
    val keep = main { AppState.books.map { it.id }.toSet() }
    val rows = mapOf("bookList" to "class.b", "name" to "class.n@text", "author" to "tag.i@text", "bookUrl" to "class.n@href", "coverUrl" to "tag.img@src", "intro" to "tag.p@text", "kind" to "tag.s@text", "lastChapter" to "tag.u@text")
    val src = BookSource(source("127.0.0.1", "批次站", port) + mapOf("ruleSearch" to rows, "exploreUrl" to "歷史::/k/0\n懸疑::/k/1\n科幻::/k/2\n體育::/k/3\n熱門榜::/k/4\n猜你喜歡::/k/5", "ruleContent" to mapOf("content" to "id.t@html")))
    val drama = BookSource(media(port, 4, "短劇站").raw + ("bookSourceName" to "短劇站"))
    main {
      while (Nav.layers.isNotEmpty()) Nav.layers.removeAt(0)
      Prefs.merge(mapOf("disclaimerAcceptedVersion" to "v1.0", "splashOn" to false, "themeMode" to "light", "pageMode" to "slide", "hiddenTabs" to listOf(2, 3), "companionOK" to false, "ttsAiBaseUrl" to null, "ttsAiModel" to null, "aiPickShelf" to null))
      AppState.saveSource(src, null); AppState.saveSource(drama, null)
      Discover.block(AppState.discoverSources.map { it.url }.toSet() - src.url, true)
      AppState.add(Book(name = "常看的歷史書", author = "某甲", kind = "歷史", bookUrl = "h1", origin = "x", originName = "x", lastReadTime = System.currentTimeMillis(), durChapterIndex = 80))
      KvStore.put("exploreMixed", "1")
      AppState.tab = 1
    }
    ctx.startActivity(Intent(ctx, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    rest(1500)

    val bad = ArrayList<String>()
    fun part(name: String, f: () -> Unit) { try { f() } catch (e: Throwable) { shot("fail-${bad.size}"); note("FAIL $name：${e.message}"); bad += name }; clean(); rest(400) }

    // 推薦、書源推薦、我的口味
    part("推薦、書源推薦、我的口味") {
      if (look(By.text("漫畫"), 2500) != null) { tap("漫畫"); rest(700); low("小說"); rest(900) }
      text("今日精選"); text("為你推薦"); rest(6000)
      shot("140-discover")
      reveal("書源推薦"); rest(1500)
      shot("141-source-picks")
      main { Nav.push { com.yueduo.reader.ui.TasteView(0) } }
      text("題材"); rest(1200)
      shot("142-taste")
      desc("加題材").click(); text("想多看的題材"); rest(600)
      shot("143-taste-add")
      clean(); rest(400)
      note("TASTE OK")
    }

    // 詳情：資訊列、同類推薦
    part("詳情") {
      val hit = later { Discover.search(src, "歷史書3") }.first { it.name == "歷史書3" }
      main { AppState.add(hit.copy(durChapterIndex = 11, durChapterTitle = "第12章 標題12", lastReadTime = System.currentTimeMillis() - 5 * 86_400_000L)); Nav.push { com.yueduo.reader.ui.DetailView(AppState.books[0]) } }
      text("同類推薦"); rest(5000)
      text("評分"); text("好幾天沒看了，要回顧一下前情嗎？")
      shot("144-detail-similar")
      clean()
    }

    // 多閱：沒設定 → 設定 → 前情提要 → 問答
    part("多閱") {
      main { Nav.push { com.yueduo.reader.ui.CompanionSettings() } }
      text("多閱 AI"); rest(900)
      shot("145-companion-settings")
      main { Prefs.merge(mapOf("ttsAiProviderId" to "_custom", "ttsAiBaseUrl" to "$at/ai/v1", "ttsAiModel" to "m1")) }
      rest(500); reveal("測試連線"); tap("測試連線"); wait("連線測試要送出") { told.isNotEmpty() }; rest(900)
      shot("146-ai-test")
      clean()
      main { com.yueduo.reader.reader.openBook(AppState.books.first { it.name == "歷史書3" }) }
      rest(3500)
      shot("147-bubbles")
      dev.click(w / 2, h / 2); rest(900)
      shot("148-reader-menu")
      desc("多閱").click(); text("開始使用"); rest(900)
      shot("149-companion-welcome")
      tap("開始使用"); tap("幫我回顧")
      text("林動正在找失蹤的鐘。"); rest(800)
      shot("150-recap")
      assertFalse("還沒看的不能送出去", told.any { "第13章的第" in it })
      tap("問多閱"); text("剛剛發生了什麼事？"); rest(500)
      tap("剛剛發生了什麼事？"); text("鐘聲一共響了七下〔1〕。"); rest(700)
      shot("151-ask")
      clean(); rest(600)
      note("COMPANION OK")
    }

    // 段評：點氣泡開網頁、換樣子
    part("段評") {
      main { Prefs.set(BubbleStyle.KEY, mapOf("shape" to "tail", "fill" to 0.7, "color" to 0xFF2E7D5BL)); com.yueduo.reader.reader.openBook(AppState.books.first { it.name == "歷史書3" }) }
      rest(3000)
      shot("152-bubble-tail")
      main { com.yueduo.reader.reader.bubbleSheet(com.yueduo.reader.ui.ReaderTheme.of(com.yueduo.reader.ui.ReaderTheme.dayId)) }
      text("跟隨文字"); rest(700)
      shot("153-bubble-sheet")
      clean()
      main { com.yueduo.reader.reader.showComments("$at/cmt", "段評") }; rest(2500)
      shot("154-comments")
      clean(); main { Prefs.set(BubbleStyle.KEY, null) }; rest(500)
    }

    // AI 推書
    part("AI 推書") {
      main { Nav.push { com.yueduo.reader.ui.AIPickView() } }
      tap("可以參考"); text("想看什麼樣的書？"); rest(600)
      shot("155-aipick")
      tap("節奏快、主角聰明的"); text("這幾本節奏都很快。")
      wait("找完要停") { !com.yueduo.reader.ui.AIPickModel.busy }; rest(900)
      shot("156-aipick-result")
      assertEquals(listOf("不存在的書"), main { com.yueduo.reader.ui.AIPickModel.rounds.last().missing })
      assertTrue(told.last { "幫讀者找書" in it }.contains("常看的歷史書"))
      clean()
      note("AIPICK OK")
    }

    // 收起來的頁面：在「我的」最上面，返回鍵和標題同一排；書源檢測
    part("收起來的頁面") {
      main { AppState.tab = 5 }; rest(1000)
      shot("157-mine")
      tap("書源"); rest(1000)
      shot("158-hidden-sources")
      desc("檢測書源").click(); text("檢測書源"); rest(500)
      val bad = BookSource(mapOf("bookSourceUrl" to "$at/none", "bookSourceName" to "壞掉的站", "searchUrl" to "/zzz?q={{key}}", "ruleSearch" to rows))
      clean()
      main { AppState.saveSource(bad, null); Nav.push { com.yueduo.reader.ui.SourceCheckView(listOf(src, bad)) } }; rest(1000)
      tap("開始"); wait("檢測要做完", 60_000) { com.yueduo.reader.ui.SourceCheckModel.total == 2 && !com.yueduo.reader.ui.SourceCheckModel.running }; rest(900)
      shot("159-check")
      val res = main { com.yueduo.reader.ui.SourceCheckModel.results }
      note("CHECK ${res[src.url]} ${res[bad.url]}")
      assertEquals(SourceCheck.State.OK, res[src.url]!!.state)
      assertEquals(SourceCheck.State.FAIL, res[bad.url]!!.state)
      clean(); main { AppState.deleteSources(setOf(bad.url)) }
    }

    // 訂閱源管理
    part("訂閱源管理") {
      val rss = main { RssSource.all }
      main { RssSource.save((1..6).map { RssSource(mapOf("sourceUrl" to "$at/rss$it", "sourceName" to "訂閱站$it", "sourceGroup" to if (it % 2 == 0) "漫畫" else "新聞", "enabled" to (it != 3))) }); AppState.changed(); AppState.tab = 5 }
      rest(600); tap("訂閱"); rest(900)
      shot("160-rss")
      desc("管理訂閱源").click(); text("管理訂閱源"); rest(700)
      shot("161-rss-manage")
      tap("漫畫"); rest(500); desc("多選整理").click(); rest(300); desc("全選／取消全選").click(); rest(500)
      shot("162-rss-select")
      text("已選 3")
      clean(); main { RssSource.save(rss); AppState.changed() }
      note("RSS OK")
    }

    // 番茄
    part("番茄") {
      main { AppState.remove(AppState.books.filter { it.name == "歷史書3" }); com.yueduo.reader.ui.FanqieModel.site = at; Nav.push { com.yueduo.reader.ui.FanqieView() } }
      text("存 QR 碼"); rest(1200)
      shot("162b-fanqie-login")
      val fm = main { com.yueduo.reader.ui.FanqieModel.last!! }
      val tall = later { with(com.yueduo.reader.browser.Web) { fm.web.js("document.querySelector('.writer-login').offsetHeight") } }
      note("FANQIE 網頁高度 $tall")
      assertTrue("網頁要知道畫面多高", (tall?.toDoubleOrNull() ?: 0.0) > 300)
      assertEquals(1216, later { fm.qrImage() }!!.width)
      tap("存 QR 碼"); text("已存到相簿，用番茄小說從相簿掃描")
      main { fm.web.evaluateJavascript("document.cookie='sessionid=x1; path=/'", null) }
      text("要匯入哪些資料夾"); rest(900)
      shot("162c-fanqie-folders")
      tap("追更"); rest(300)
      assertEquals(setOf("11"), main { fm.picked })
      assertTrue("要先回書架頁", main { fm.web.url!! }.endsWith("/bookshelf"))
      tap("選好了"); rest(900)
      shot("163-fanqie")
      assertFalse("只看選的資料夾", dev.hasObject(By.text("找不到的書")))
      assertEquals(listOf("歷史書3", "看過的書", "找不到的書"), main { fm.books.map { it.name } })
      main { fm.use = setOf(src.url); fm.picked = setOf("11", "12"); fm.start() }
      wait("番茄要配對完", 60_000) { fm.phase == com.yueduo.reader.ui.FanqieModel.Phase.DONE }; rest(900)
      shot("164-fanqie-done")
      main { AppState.books.first { it.name == "歷史書3" } }.let { assertEquals(11, it.durChapterIndex); assertEquals("追更", it.group) }
      clean(); main { com.yueduo.reader.ui.FanqieModel.site = Fanqie.SITE }
      note("FANQIE OK")
    }

    // 找封面：書源、網頁長按
    part("找封面") {
      var cover: ByteArray? = null
      main { com.yueduo.reader.ui.CoverFinder.engines = listOf("測試" to "$at/imgs?q="); com.yueduo.reader.ui.CoverFinder.show(AppState.books.first { it.name == "歷史書3" }) { cover = it } }
      rest(4000)
      shot("165-cover")
      low("網頁"); rest(3000)
      shot("166-cover-web")
      main { com.yueduo.reader.ui.CoverFinder.press!!() }
      wait("長按要拿到圖") { cover != null }
      clean()
      note("COVER OK")
    }

    // 小說翻譯
    part("小說翻譯") {
      put("《Rain》作者：Ann.txt", ("Chapter 1 The Station\n" + List(25) { "Mary stood in front of the station and watched the rain fall all afternoon, number $it." }.joinToString("\n") + "\nChapter 2 The Bell\n" + List(25) { "The bell rang seven times and nobody in the town looked up, number $it." }.joinToString("\n")).toByteArray())
      main { com.yueduo.reader.reader.openBook(AppState.books[0]) }; rest(2500)
      dev.click(w / 2, h / 2); rest(700)
      shot("167-foreign")
      tap("翻譯"); rest(500); dev.click(w / 2, h / 2); rest(3500)
      shot("168-translated")
      val rain = main { AppState.books.first { it.name == "Rain" } }
      wait("譯文要存起來") { ChapterStore.dir(rain).listFiles()!!.any { it.extension == "tr" } }
      main { Prefs.merge(mapOf("novelTransMode" to "both", "novelTransEngine" to "ai")) }
      clean(); main { com.yueduo.reader.reader.openBook(rain) }; rest(4500)
      shot("169-translated-both")
      main { Prefs.merge(mapOf("novelTransMode" to null, "novelTransEngine" to null)) }; clean()
      assertTrue("AI 翻譯有送出去", told.any { "小說譯者" in it })
      note("TRANS OK")
    }

    // 短劇：直式影片、上滑換集、選集
    part("短劇") {
      val d = Book(name = "短劇測試", author = "", bookUrl = "$at/sb", tocUrl = "$at/sb", origin = drama.url, originName = "短劇站", type = 4, intro = "落魄千金重生歸來。")
      main { AppState.add(d); com.yueduo.reader.reader.openBook(d) }
      rest(7000)
      shot("170-short")
      hold(w * 0.5f, h * 0.7f, w * 0.5f, h * 0.4f, "171-short-drag")
      rest(2500)
      shot("172-short-next")
      assertTrue("要接上先載好的那一集", Log.all.any { "接上準備好" in it })
      assertEquals("上滑要到第二集", 1, main { AppState.books.first { it.name == "短劇測試" }.durChapterIndex })
      tap("選集・共 45 集"); rest(900)
      shot("173-short-list")
      dev.pressBack(); rest(500); dev.pressBack(); rest(900)
      clean()
      note("SHORT OK")
    }

    // 瀏覽器：影片用播放器開、漫畫網頁、縮放
    part("瀏覽器") {
      main { Nav.push { com.yueduo.reader.browser.WebBrowserView("$at/vid") } }
      look(By.text("用播放器開"), 20_000) ?: run { shot("missing"); fail("沒偵測到網頁影片") }
      shot("174-web-video")
      tap("用播放器開"); wait("網頁影片要記住位置", 30_000) { WebVideo.position("$at/vid") > 300 }
      shot("175-web-video-player")
      dev.pressBack(); rest(1500)
      clean()
      main { Nav.push { com.yueduo.reader.browser.WebBrowserView("$at/wm/1") } }; rest(3000)
      desc("更多").click(); text("網頁縮放"); repeat(3) { desc("放大").click(); rest(300) }; rest(500)
      shot("176-zoom")
      dev.pressBack(); rest(900)
      shot("177-zoomed")
      tap("閱讀模式"); rest(4500)
      shot("178-web-manga")
      for (i in 1..6) { dev.swipe(w / 2, (h * 0.8f).toInt(), w / 2, (h * 0.2f).toInt(), 8); SystemClock.sleep(600) }
      rest(2500)
      shot("179-web-manga-next")
      clean()
      note("WEB OK")
    }

    // 放大音量
    part("放大音量") {
      main { Prefs.set("ttsBoost", 2.0); com.yueduo.reader.play.highlightSheet() }; rest(700); clean()
      val m = main { com.yueduo.reader.play.Booster.attach(0.coerceAtLeast(ctx.getSystemService(android.media.AudioManager::class.java).generateAudioSessionId()), 2.0) }
      note("BOOST ${m != null}")
      m?.release()
      main { Prefs.set("ttsBoost", 1.0) }
    }

    for (l in Log.all.takeLast(40)) note("LOG $l")
    main {
      AppState.remove(AppState.books.filter { it.id !in keep })
      AppState.deleteSources(setOf(src.url, drama.url))
      Prefs.merge(mapOf("discoverBlocked" to null, "hiddenTabs" to null, "ttsAiBaseUrl" to null, "ttsAiModel" to null, "ttsAiProviderId" to null, "aiPickShelf" to null, "companionOK" to false))
      KvStore.put("exploreMixed", "0"); AppState.tab = 0
    }
    rest(700)
    note("DONE6")
    Http.base = old
    web.shutdown()
    assertEquals(emptyList<String>(), bad)
  }

  // MARK: 漫畫翻譯

  /** 上格：網點底，兩個直排氣泡貼在一起，一句話拆成兩格；下格：斜線底，氣泡外的直排字，一個橫排氣泡 */
  private fun japanese(): ByteArray {
    val b = Bitmap.createBitmap(900, 1300, Bitmap.Config.ARGB_8888)
    val c = Canvas(b)
    c.drawColor(Color.WHITE)
    val fill = Paint(Paint.ANTI_ALIAS_FLAG)
    val line = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE; strokeWidth = 5f }
    val ink = Paint(Paint.ANTI_ALIAS_FLAG).apply { textLocale = java.util.Locale.JAPAN; typeface = android.graphics.Typeface.create(android.graphics.Typeface.DEFAULT, android.graphics.Typeface.BOLD) }
    fun frame(t: Float, h: Float, g: Int) { fill.color = Color.rgb(g, g, g); c.drawRect(20f, t, 880f, t + h, fill); c.drawRect(20f, t, 880f, t + h, line) }
    fun oval(l: Float, t: Float, r: Float, z: Float) { fill.color = Color.WHITE; c.drawOval(l, t, r, z, fill); c.drawOval(l, t, r, z, line) }
    fun down(s: String, x: Float, y: Float, size: Float) { ink.textSize = size; s.forEachIndexed { i, k -> c.drawText(k.toString(), x, y + size + i * size * 1.1f, ink) } }
    frame(20f, 620f, 190)
    fill.color = Color.rgb(150, 150, 150)
    for (y in 26..634 step 8) for (x in 26..874 step 8) c.drawCircle(x.toFloat(), y.toFloat(), 1.5f, fill)
    oval(600f, 50f, 850f, 440f); oval(365f, 90f, 605f, 440f)
    down("明日の朝", 740f, 110f, 54f); down("早くから", 660f, 110f, 54f)
    down("みんなで", 500f, 130f, 50f); down("海へ行こう", 420f, 130f, 50f)
    frame(670f, 610f, 225)
    line.strokeWidth = 2f; line.color = Color.rgb(120, 120, 120)
    c.save(); c.clipRect(23f, 673f, 877f, 1277f)
    for (i in 0..120) c.drawLine(i * 13f, 673f, i * 13f - 620, 1293f, line)
    c.restore()
    line.strokeWidth = 5f; line.color = Color.BLACK
    val halo = Paint(ink).apply { style = Paint.Style.STROKE; strokeWidth = 12f; color = Color.WHITE; textSize = 56f }
    "静かな夜だった".forEachIndexed { i, k -> c.drawText(k.toString(), 765f, 770f + i * 62, halo) }
    down("静かな夜だった", 765f, 714f, 56f)
    oval(70f, 860f, 560f, 1150f)
    ink.textSize = 54f; c.drawText("一緒に海へ", 180f, 990f, ink); c.drawText("行きませんか？", 130f, 1060f, ink)
    return jpg(b)
  }

  @Test fun c_translate() {
    val page = japanese()
    val plain = comic(900, 1300, "ART", 0xFF2F5552.toInt())
    val web = MockWebServer().apply {
      dispatcher = object : Dispatcher() {
        override fun dispatch(r: RecordedRequest): MockResponse {
          val p = r.requestUrl!!.encodedPath
          fun html(s: String) = MockResponse().setHeader("Content-Type", "text/html; charset=utf-8").setBody("<html><body>$s</body></html>")
          return when {
            p == "/b" -> html("<ul><li><a href='/c/1'>第1話</a></li><li><a href='/c/2'>第2話</a></li></ul>")
            p.startsWith("/c/") -> html("<div id='t'><img src='/i${p.drop(2)}-1.jpg'><img src='/i${p.drop(2)}-2.jpg'></div>")
            p.startsWith("/i/") -> MockResponse().setHeader("Content-Type", "image/jpeg").setBody(okio.Buffer().write(if (p.endsWith("-1.jpg")) page else plain))
            else -> html("ok")
          }
        }
      }
      start(java.net.InetAddress.getByName("0.0.0.0"), 0)
    }
    val at = "http://127.0.0.1:${web.port}"
    val tr = com.yueduo.reader.manga.MangaTr
    main {
      Prefs.merge(mapOf("disclaimerAcceptedVersion" to "v1.0", "splashOn" to false, "themeMode" to "light", "shelfLayout" to "grid", "mangaMode" to "scroll", "mangaTransEngine" to "free", "mangaTransSrc" to "auto", "mangaTransDst" to "zh_Hant"))
      AppState.remove(AppState.books); while (Nav.layers.isNotEmpty()) Nav.layers.removeAt(0); AppState.tab = 0
      AppState.saveSource(media(web.port, 2, "日漫"), null)
      AppState.add(Book(name = "日漫測試", bookUrl = "$at/b?jp", tocUrl = "$at/b", origin = media(web.port, 2, "日漫").url, type = 2))
    }
    ctx.startActivity(Intent(ctx, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)); rest(1500)
    // 模型真的去下載，順便驗證網址和檢查碼
    MangaPack.base.delete()
    main { com.yueduo.reader.reader.openBook(AppState.books[0]) }; rest(4000)
    dev.click(w / 2, h / 2); rest(1000)
    shot("190-mangatr-menu")
    tap("即時翻譯"); rest(700)
    shot("191-mangatr-ask")
    tap("下載")
    wait("下載辨識模型", 240_000) { tr.on }
    val u = "$at/i/1-1.jpg"
    val b = "$at/b?jp"
    wait("翻好第一頁", 120_000) { MangaTranslator.peek(b, u) != null || MangaTranslator.error(b, u) != null }
    val l = main { MangaTranslator.peek(b, u) }
    for (r in l ?: emptyList()) note("TRANS ${r.box.text} → ${r.text}（${r.shape.size / 2} 點${if (r.patch != null) "、擦字" else ""}${if (r.box.vertical) "、直" else ""}）")
    Perf.all.filter { "漫譯" in it.name }.forEach { note("PERF ${it.name} ${it.average.toInt()} ms × ${it.count}") }
    assertNotNull("${MangaTranslator.error(b, u)}", l)
    assertTrue("要讀到直排的字", l!!.any { "明日の朝" in it.box.text && it.box.vertical })
    assertTrue("要有氣泡的形狀", l.count { it.shape.isNotEmpty() } >= 3)
    assertTrue("氣泡外的字要擦掉", l.any { it.patch != null && "静か" in it.box.text })
    dev.click(w / 2, h / 4)
    rest(1500)
    shot("192-mangatr")
    val n = l.indexOfFirst { "明日" in it.box.text }
    // 圖寬等於螢幕寬，標題高 44
    val k = w.toFloat() / 900
    val head = 44 * ctx.resources.displayMetrics.density
    val px = (l[n].box.cx * w).toFloat()
    val py = (l[n].box.cy * 1300 * k).toFloat() + head
    val t = SystemClock.uptimeMillis()
    fun send(a: Int) { val e = MotionEvent.obtain(t, SystemClock.uptimeMillis(), a, px, py, 0).also { it.source = InputDevice.SOURCE_TOUCHSCREEN }; ins.uiAutomation.injectInputEvent(e, true); e.recycle() }
    send(MotionEvent.ACTION_DOWN); rest(900); send(MotionEvent.ACTION_UP); rest(1200)
    text("原文（認錯字可以改）")
    shot("193-mangatr-sheet")
    tap("隱藏"); rest(1200)
    assertTrue("藏起來", main { MangaTranslator.peek(b, u)!![n].hidden })
    shot("194-mangatr-hidden")
    main { MangaTranslator.edit(b, u, n) { it.copy(hidden = false, text = "明天一大早就出發吧") } }; rest(900)
    // 滑動與仿真也要看得到譯文
    val m = main { Nav.layers.size }
    assertEquals(1, m)
    for (s in listOf("rtl", "curl_rtl")) {
      dev.pressBack(); rest(1500)
      main { Prefs.set("mangaMode", s); com.yueduo.reader.reader.openBook(AppState.books[0]) }; rest(3000)
      dev.click(w / 2, h / 2); rest(1000)
      tap("即時翻譯"); rest(2500)
      dev.click(w / 2, h / 5); rest(1200)
      shot("195-mangatr-$s")
      if (s == "curl_rtl") hold(w * 0.1f, h * 0.8f, w * 0.6f, h * 0.7f, "196-mangatr-curl")
    }
    dev.pressBack(); rest(1200)
    main { Nav.push { com.yueduo.reader.manga.MangaTransSettings(AppState.books[0]) } }; rest(1200)
    shot("197-mangatr-settings")
    dev.pressBack(); rest(800)
    for (x in Log.all.filter { "漫譯" in it }.takeLast(8)) note("LOG $x")
    main { Prefs.merge(mapOf("mangaMode" to "scroll", "mangaTransDst" to "auto")); AppState.remove(AppState.books); AppState.deleteSources(setOf(media(web.port, 2, "日漫").url)) }
    web.shutdown()
  }
}
