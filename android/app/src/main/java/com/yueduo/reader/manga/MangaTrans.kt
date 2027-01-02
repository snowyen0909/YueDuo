package com.yueduo.reader.manga

import android.graphics.*
import android.text.TextPaint
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.yueduo.reader.AppState
import com.yueduo.reader.core.*
import com.yueduo.reader.ui.*
import kotlinx.coroutines.*
import java.io.ByteArrayOutputStream
import java.util.Locale

/** 現在這本漫畫的翻譯開關；畫圖的地方直接看這裡 */
object MangaTr {
  var on by mutableStateOf(false)
  var shown by mutableStateOf(true)
  /** 正在下載的辨識模型：0～1 */
  val loading = mutableStateMapOf<String, Float>()
  private val jobs = HashMap<String, Job>()

  fun png(d: IntArray, w: Int, h: Int): ByteArray = Bitmap.createBitmap(d, w, h, Bitmap.Config.ARGB_8888).let { b -> ByteArrayOutputStream().also { b.compress(Bitmap.CompressFormat.PNG, 100, it); b.recycle() }.toByteArray() }
  /** 畫面上的圖可能縮過、也可能放在顯示記憶體裡，辨識要重新解一份 */
  suspend fun pixels(r: ImageRef, b: Book): MangaPixels {
    val d = ChapterStore.page(r, b)
    return withContext(Dispatchers.Default) {
      val o = BitmapFactory.Options().apply { inJustDecodeBounds = true }
      BitmapFactory.decodeByteArray(d, 0, d.size, o)
      var k = 1
      while (o.outWidth / k > 1800 || o.outWidth.toLong() / k * (o.outHeight / k) > 20_000_000) k *= 2
      val i = BitmapFactory.decodeByteArray(d, 0, d.size, BitmapFactory.Options().apply { inSampleSize = k }) ?: throw AppError("這張圖的格式打不開")
      MangaPixels(IntArray(i.width * i.height).also { i.getPixels(it, 0, i.width, 0, 0, i.width, i.height) }, i.width, i.height).also { i.recycle() }
    }
  }
  fun go(r: ImageRef, b: Book, force: Boolean = false) { MangaTranslator.go(b.bookUrl, r.url, force) { pixels(r, b) } }

  fun download(p: MangaPack, then: () -> Unit = {}) {
    if (jobs[p.id]?.isActive == true) return
    loading[p.id] = 0f
    jobs[p.id] = AppState.scope.launch {
      try { p.download { a, z -> AppState.scope.launch { if (p.id in loading) loading[p.id] = a.toFloat() / z } }; loading -= p.id; then() }
      catch (e: CancellationException) { throw e } catch (e: Exception) { Toast.show("下載失敗：${e.say}") } finally { withContext(NonCancellable) { loading -= p.id } }
    }
  }
  fun cancel(p: MangaPack) { jobs.remove(p.id)?.cancel(); loading -= p.id }
  /** 第一次用要先下載 */
  fun ready(then: () -> Unit) {
    if (!MangaTrans.supported) return Toast.show("這支手機是 32 位元系統，用不了漫畫翻譯")
    val p = MangaPack.base
    if (p.ready) return then()
    if (p.id in loading) return Toast.show("辨識模型下載中")
    Dialog.confirm("下載漫畫翻譯的辨識模型？", "約 ${p.mb} MB，只要下載一次，之後認字不用連網。", "下載") { download(p) { Toast.show("辨識模型下載好了"); then() } }
  }
}

// MARK: 蓋在圖上的譯文

/** 一個對話框：只塗氣泡裡面，譯文照氣泡的形狀排；氣泡外的字擦掉後加描邊。排一次，之後直接畫 */
private class BubbleArt(val r: MangaRegion, private val w: Float, private val h: Float, private val d: Float) {
  private val zone = RectF((r.zone.x * w).toFloat(), (r.zone.y * h).toFloat(), (r.zone.right * w).toFloat(), (r.zone.bottom * h).toFloat())
  private val line = FloatArray(r.shape.size) { (r.shape[it] * if (it % 2 == 0) w else h).toFloat() }
  private val path = Path()
  private val patch = r.patch?.let { BitmapFactory.decodeByteArray(it, 0, it.size) }
  private val at = r.patchBox?.let { RectF((it.x * w).toFloat(), (it.y * h).toFloat(), (it.right * w).toFloat(), (it.bottom * h).toFloat()) }
  private class Glyph(val s: String, val x: Float, val y: Float)
  private val glyphs = ArrayList<Glyph>()
  private var size = 7 * d

  init {
    if (line.size > 10) {
      // 輪廓是從小圖描出來的，走每段的中點才不會有稜角
      val n = line.size / 2
      fun x(i: Int) = line[i % n * 2]
      fun y(i: Int) = line[i % n * 2 + 1]
      path.moveTo((x(n - 1) + x(0)) / 2, (y(n - 1) + y(0)) / 2)
      for (i in 0 until n) path.quadTo(x(i), y(i), (x(i) + x(i + 1)) / 2, (y(i) + y(i + 1)) / 2)
      path.close()
    } else minOf(zone.width(), zone.height()).let { path.addRoundRect(zone, it * 0.24f, it * 0.24f, Path.Direction.CW) }
    if (minOf(zone.width(), zone.height()) >= 8 * d) write(r.box.vertical && zone.height() > zone.width() * 1.05f)
  }
  fun draw(c: Canvas, paint: Paint) {
    if (patch != null && at != null) c.drawBitmap(patch, null, at, smooth) else { paint.color = r.bg; c.drawPath(path, paint) }
    pen.textSize = size
    if (patch != null) { pen.style = Paint.Style.STROKE; pen.strokeWidth = size * 0.26f; pen.color = r.bg; for (g in glyphs) c.drawText(g.s, g.x, g.y, pen); pen.style = Paint.Style.FILL }
    pen.color = r.fg
    for (g in glyphs) c.drawText(g.s, g.x, g.y, pen)
  }

  /** 放得下的最大字級。[up] 是直排：行變成欄，由右到左 */
  private fun write(up: Boolean) {
    val t = if (up) r.text.filterNot { it.isWhitespace() } else r.text.trim()
    val words = MangaLayout.pieces(t)
    if (words.isEmpty()) return
    val lead = if (up) 1.16f else 1.2f
    val step = 1.06f
    val mid = if (up) zone.centerX() else zone.centerY()
    val side = if (up) zone.centerY() else zone.centerX()
    val long = if (up) zone.width() else zone.height()
    val wide = (if (up) zone.height() else zone.width()) / 2
    // 氣泡中心不在輪廓裡（形狀很怪）就當成方的
    val use = line.size > 10 && MangaLayout.half(line, mid, mid + 1, side, up) > wide * 0.35f
    fun rows(s: Float, p: List<String>): List<String>? {
      for (n in 1..(long * 0.96f / (s * lead)).toInt()) {
        val from = mid - n * s * lead / 2
        var room = (0 until n).map { i -> val a = from + i * s * lead; val half = if (use) MangaLayout.half(line, a, a + s * lead, side, up) else wide; maxOf(minOf(half, wide) * 2 - s * if (up) 0.3f else 0.45f, 0f) }
        // 直排每一欄從同一個高度開始
        if (up) room = room.min().let { m -> room.map { m } }
        MangaLayout.fill(p, n, { if (up) it.length * s * step else width(it) * s }, { room.getOrElse(it) { 0f } })?.let { return it }
      }
      return null
    }
    fun best(p: List<String>): Pair<Float, List<String>>? {
      var a = 7 * d
      var b = (if (up) 25 else 27) * d
      var got = a to (rows(a, p) ?: return null)
      repeat(7) { val m = (a + b) / 2; val l = rows(m, p); if (l != null) { got = m to l; a = m } else b = m }
      return got
    }
    // 不拆開詞；字會因此小很多才拆
    val whole = best(words)
    val cut = best(MangaLayout.letters(words))
    val (s, l) = if (whole != null && whole.first >= (cut?.first ?: 0f) * 0.82f) whole else cut ?: (7 * d to (MangaLayout.fill(MangaLayout.letters(words), Int.MAX_VALUE, { if (up) it.length * 7 * d else width(it) * 7 * d }, { maxOf(wide * 2, 14 * d) }) ?: listOf(t)))
    size = s
    pen.textSize = s
    val m = pen.fontMetrics
    val base = -(m.ascent + m.descent) / 2
    val thick = s * lead
    if (up) {
      val cell = s * step
      val top = zone.centerY() - l.maxOf { it.length } * cell / 2
      val right = mid + l.size * thick / 2
      l.forEachIndexed { i, x -> x.forEachIndexed { n, c ->
        val g = (turn[c] ?: c).toString()
        // 標點靠右上
        val off = if (c in "，。、") s * 0.5f else 0f
        glyphs += Glyph(g, right - (i + 1) * thick + (thick - pen.measureText(g)) / 2 + off, top + (n + 0.5f) * cell + base - off)
      } }
    } else l.forEachIndexed { i, x -> glyphs += Glyph(x, side - pen.measureText(x) / 2, mid - l.size * thick / 2 + (i + 0.5f) * thick + base) }
  }

  companion object {
    private val smooth = Paint(Paint.FILTER_BITMAP_FLAG)
    private val pen = TextPaint(Paint.ANTI_ALIAS_FLAG).apply { strokeJoin = Paint.Join.ROUND; textLocale = Locale.TAIWAN; typeface = if (android.os.Build.VERSION.SDK_INT >= 28) Typeface.create(Typeface.DEFAULT, 600, false) else Typeface.DEFAULT_BOLD }
    private val widths = HashMap<Char, Float>()
    /** 字級 1 的寬度 */
    private fun width(s: String): Float { var n = 0f; for (c in s) n += widths.getOrPut(c) { pen.textSize = 20f; pen.measureText(c.toString()) / 20 }; return n }
    private val turn = mapOf('—' to '｜', '-' to '｜', '─' to '｜', 'ー' to '｜', '～' to '≀', '…' to '⋮', '（' to '︵', '(' to '︵', '）' to '︶', ')' to '︶', '「' to '﹁', '」' to '﹂', '『' to '﹃', '』' to '﹄')
  }
}
/** 排好的譯文；內容或大小變了才重排 */
internal class BubbleCache(private val d: Float) {
  private class Entry(val of: List<MangaRegion>, val w: Float, val art: List<BubbleArt>)
  private val all = HashMap<String, Entry>()
  private val fill = Paint(Paint.ANTI_ALIAS_FLAG)
  fun draw(c: Canvas, url: String, l: List<MangaRegion>, x: Float, y: Float, w: Float, h: Float) {
    val e = all[url]?.takeIf { it.of === l && it.w == w } ?: Entry(l, w, l.filter { !it.hidden && it.text.isNotBlank() }.map { BubbleArt(it, w, h, d) }).also { if (all.size > 12) all.clear(); all[url] = it }
    c.save()
    c.translate(x, y)
    e.art.forEach { it.draw(c, fill) }
    c.restore()
  }
}

// MARK: 長按一句

/** 看原文、改譯文、重翻、藏起來 */
fun bubbleSheet(book: String, url: String, n: Int) = Sheet.show {
  val r = remember { MangaTranslator.peek(book, url)?.getOrNull(n) }
  var source by remember { mutableStateOf(r?.box?.text ?: "") }
  var text by remember { mutableStateOf(r?.text ?: "") }
  var busy by remember { mutableStateOf(false) }
  val scope = rememberCoroutineScope()
  val hidden = r?.hidden == true
  Column(Modifier.verticalScroll(rememberScrollState()).imePadding().padding(20.dp, 0.dp, 20.dp, 20.dp), Arrangement.spacedBy(12.dp)) {
    Labeled("原文（認錯字可以改）", source) { source = it }
    Labeled("譯文", text) { text = it }
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
      if (busy) Box(Modifier.weight(1f).height(44.dp), Alignment.Center) { Spinner(20.dp, 2.dp) } else YDButton("重翻", ButtonKind.NEUTRAL, Modifier.weight(1f), "refresh") {
        busy = true
        scope.launch { try { text = MangaTranslator.again(book, url, n, source.trim()) } catch (e: CancellationException) { throw e } catch (e: Exception) { Toast.show(e.say) } finally { busy = false } }
      }
      YDButton("譯名", ButtonKind.NEUTRAL, Modifier.weight(1f), "menu_book_outlined") { addName(book) }
      YDButton(if (hidden) "顯示" else "隱藏", ButtonKind.NEUTRAL, Modifier.weight(1f), if (hidden) "visibility_outlined" else "visibility_off_outlined") { Nav.close { MangaTranslator.edit(book, url, n) { it.copy(hidden = !hidden) } } }
    }
    YDButton("完成", modifier = Modifier.fillMaxWidth(), enabled = !busy) { Nav.close { MangaTranslator.edit(book, url, n) { it.copy(text = text.trim().ifEmpty { it.text }, box = it.box.copy(text = source.trim())) } } }
  }
}
private fun addName(book: String) {
  var a by mutableStateOf("")
  var b by mutableStateOf("")
  Dialog.show("新增譯名", listOf(Dialog.Action("取消"), Dialog.Action("加入", true) { if (a.isNotBlank() && b.isNotBlank()) Translate.setGlossary(book, Translate.glossary(book) + (a.trim() to b.trim())) })) {
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) { Labeled("原文（角色名、專有名詞）", a) { a = it }; Labeled("固定譯名", b) { b = it } }
  }
}

// MARK: 設定

private val FROM = listOf("auto" to "自動", "ja" to "日文", "ko" to "韓文", "en" to "英文")
private val TO = listOf("auto" to "跟隨介面", "zh_Hant" to "繁體中文", "zh_Hans" to "简体中文")

@Composable
fun MangaTransSettings(book: Book? = null) = Page("漫畫翻譯") {
  AppState.tick
  var size by remember { mutableStateOf<Long?>(null) }
  LaunchedEffect(Unit) { size = withContext(Dispatchers.IO) { MangaTranslator.size() } }
  @Composable fun Value(v: String) = Row(verticalAlignment = Alignment.CenterVertically) { T(v, 13.5f, color = cs.soft, lines = 1, modifier = Modifier.widthIn(max = 170.dp)); Icon("chevron_right", 18f, cs.soft) }
  @Composable fun Pick(icon: String, t: String, l: List<Pair<String, String>>, key: String) { val i = l.indexOfFirst { it.first == Prefs.string(key) }.coerceAtLeast(0); ListRow(t, icon = icon, trailing = { Value(l[i].second) }) { Sheet.pick(l.map { null to it.second }, i) { Prefs.set(key, l[it].first) } } }
  ListPage {
    SectionTitle("翻譯")
    Column(Modifier.padding(horizontal = 16.dp).fillMaxWidth(), Arrangement.spacedBy(10.dp)) {
      val ai = Prefs.string("mangaTransEngine") == "llm"
      Segmented(listOf(false to "Google 翻譯", true to "AI 翻譯"), ai) { Prefs.set("mangaTransEngine", if (it) "llm" else "free") }
      if (ai) Row(Modifier.fillMaxWidth().tap { showAIService() }.padding(4.dp, 2.dp), Arrangement.spacedBy(8.dp)) { val c = AIChat.config; T(c?.label ?: "還沒設定 AI 服務，先用 Google 翻譯", 13.5f, color = if (c == null) cs.error else cs.soft, modifier = Modifier.weight(1f), lines = 1); T("設定", 13.5f, 600, cs.accent) }
    }
    Spacer(Modifier.height(10.dp))
    GroupCard(
      { Pick("record_voice_over_outlined", "來源語言", FROM, "mangaTransSrc") },
      { Pick("language_outlined", "目標語言", TO, "mangaTransDst") },
      book?.let { b -> { val n = Translate.glossary(b.bookUrl).size; ListRow("本書譯名", icon = "menu_book_outlined", trailing = { Value(if (n == 0) "未設定" else "$n 條") }) { Nav.push { Names(b.bookUrl) } } } },
    )
    SectionTitle("辨識模型")
    GroupCard({ Pack(MangaPack.base) }, { Pack(MangaPack.korean) })
    SectionTitle("閱讀與快取")
    GroupCard(
      { SwitchRow("自動預翻後面兩頁", icon = "bolt_outlined", on = MangaTrans.preload) { Prefs.set("mangaTransPreload", it) } },
      { SwitchRow("自動收錄新譯名", "AI 翻譯時，新出現的人名會記下來", "auto_awesome_outlined", on = MangaTrans.autoGlossary) { Prefs.set("mangaAutoGlossary", it) } },
      { ListRow("清除翻譯快取", icon = "cleaning_services_outlined", trailing = { Value(size?.let { "%.1f MB".format(it / 1048576.0) } ?: "") }) { MangaTranslator.clear(); size = 0; Toast.show("已清除") } },
    )
  }
}
@Composable
private fun Pack(p: MangaPack) {
  val go = MangaTr.loading[p.id]
  var has by remember { mutableStateOf(p.ready) }
  LaunchedEffect(go) { has = p.ready }
  ListRow(p.name, if (go != null) "下載中 ${(go * 100).toInt()}%" else "${p.mb} MB" + if (has) " · 已下載" else "", if (has) "check_circle" else "document_scanner_outlined", if (has) cs.accent else null, trailing = {
    if (go != null) IconButton("close", "取消", 20f) { MangaTr.cancel(p) } else if (has) IconButton("delete_outline", "刪除模型", 20f) { AppState.scope.launch(Dispatchers.IO) { p.delete(); withContext(Dispatchers.Main) { has = p.ready } } } else T("下載", 14f, 600, cs.accent)
  }) { if (!has && go == null) { if (MangaTrans.supported) MangaTr.download(p) else Toast.show("這支手機是 32 位元系統，用不了漫畫翻譯") } }
}
@Composable
private fun Names(book: String) = Page("本書譯名", actions = { IconButton("add", "新增") { addName(book) } }) {
  AppState.tick
  val m = Translate.glossary(book)
  if (m.isEmpty()) EmptyHint("menu_book_outlined", "還沒有固定的譯名") { YDButton("新增譯名", icon = "add") { addName(book) } } else ListPage { Spacer(Modifier.height(8.dp)); GroupCard(*m.keys.sorted().map { k -> (@Composable { ListRow("$k  →  ${m[k]}", trailing = { IconButton("close", "刪除", 18f, cs.soft) { Translate.setGlossary(book, m - k) } }) }) }.toTypedArray()) }
}
