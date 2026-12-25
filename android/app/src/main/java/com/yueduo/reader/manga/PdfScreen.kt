package com.yueduo.reader.manga

import android.graphics.Bitmap
import android.util.LruCache
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.dp
import com.yueduo.reader.AppState
import com.yueduo.reader.MainActivity
import com.yueduo.reader.core.*
import com.yueduo.reader.ui.*
import kotlinx.coroutines.*
import kotlin.math.roundToInt

/** 這本 PDF 要用漫畫閱讀器還是文件模式 */
object PdfMode {
  fun manga(b: Book) = Prefs.map("pdfMangaMode")[b.bookUrl] as? Boolean ?: false
  fun set(b: Book, on: Boolean) = Prefs.set("pdfMangaMode", Prefs.map("pdfMangaMode") + (b.bookUrl to on))
}

/** PDF 文件模式：連續捲動、雙指縮放、點兩下放大，記住讀到哪；右上角可改用漫畫閱讀器 */
@Composable
fun PdfScreen(book: Book, manga: (Book) -> Unit) {
  val act = LocalContext.current as MainActivity
  val f = remember { ChapterStore.pdfFile(book) }
  var sizes by remember { mutableStateOf<List<Float>?>(null) }
  var error by remember { mutableStateOf<String?>(null) }
  val list = rememberLazyListState(maxOf(book.durChapterPos, 0))
  /** 還沒打開或打不開時，不要把進度蓋掉 */
  fun now(): Book { val n = sizes?.size ?: return book; val p = list.firstVisibleItemIndex.coerceIn(0, n - 1); return book.copy(durChapterIndex = 0, durChapterPos = p, durChapterTitle = "第 ${p + 1} 頁", totalChapters = 1, lastReadTime = System.currentTimeMillis()) }
  fun save() { if (sizes != null) AppState.saveProgress(now()) }
  fun leave() { save(); Nav.close { askAddToShelf(book) } }
  /** 換成漫畫模式時，統計已經由那邊接手 */
  val switched = remember { booleanArrayOf(false) }
  LocalLayer.current?.back = ::leave
  LaunchedEffect(Unit) { try { sizes = withContext(Dispatchers.IO) { PdfPages.aspects(f) } } catch (e: CancellationException) { throw e } catch (e: Exception) { error = e.say } }
  DisposableEffect(Unit) {
    ReadingStats.start(book)
    act.onStopHook = { save() }
    onDispose { if (!switched[0]) { act.onStopHook = null; ReadingStats.stop() }; AppState.scope.launch(Dispatchers.IO) { PdfPages.close() } }
  }
  LaunchedEffect(Unit) { while (true) { delay(15_000); ReadingStats.tick() } }
  LaunchedEffect(Unit) { var last = list.firstVisibleItemIndex; snapshotFlow { list.firstVisibleItemIndex }.collect { if (it != last) { last = it; ReadingStats.page() } } }
  Column(Modifier.fillMaxSize().background(cs.bg).statusBarsPadding().displayCutoutPadding()) {
    Row(Modifier.height(56.dp).padding(horizontal = 6.dp), verticalAlignment = Alignment.CenterVertically) {
      IconButton("arrow_back_ios_new", "返回", 20f) { leave() }
      T(book.name, 18f, 800, modifier = Modifier.weight(1f).padding(start = 4.dp), lines = 1)
      IconButton("auto_stories_outlined", "切換為漫畫模式") { save(); ReadingStats.stop(); switched[0] = true; manga(now()); PdfMode.set(book, true) }
    }
    val s = sizes
    if (error != null) EmptyHint("cloud_off_outlined", "打不開這本書", error) else if (s == null) Box(Modifier.fillMaxSize(), Alignment.Center) { Spinner() } else Pages(f, s, list)
  }
}

@Composable
private fun Pages(f: java.io.File, sizes: List<Float>, list: androidx.compose.foundation.lazy.LazyListState) {
  var zoom by remember { mutableFloatStateOf(1f) }
  /** 畫圖用的倍率：手指放開才重畫清楚的 */
  var sharp by remember { mutableFloatStateOf(1f) }
  var x by remember { mutableFloatStateOf(0f) }
  val scope = rememberCoroutineScope()
  val cache = remember { object : LruCache<String, Bitmap>(120 shl 20) { override fun sizeOf(k: String, v: Bitmap) = v.byteCount } }
  BoxWithConstraints(Modifier.fillMaxSize().clipToBounds()) {
    val w = constraints.maxWidth
    val gap = 8.dp
    val gapPx = with(LocalDensity.current) { gap.toPx() }
    fun limit(z: Float) = maxOf(w * z - w, 0f)
    /** 以 [at] 為中心放大，那個點留在原地 */
    fun scale(z: Float, at: Offset) {
      val k = z / zoom
      if (k == 1f) return
      val l = list.layoutInfo.visibleItemsInfo
      val i = l.lastOrNull { it.offset <= at.y } ?: l.firstOrNull()
      x = ((x + at.x) * k - at.x).coerceIn(0f, limit(z))
      if (i != null) {
        // 頁與頁的間隔不跟著放大
        val inside = minOf(at.y - i.offset, i.size - gapPx)
        list.requestScrollToItem(i.index, (inside * k - inside - i.offset).roundToInt().let { o -> if (o >= 0) o else 0 })
        if (inside * k - inside - i.offset < 0) scope.launch { list.scrollBy(inside * k - inside - i.offset) }
      }
      zoom = z
    }
    Box(Modifier.fillMaxSize()
      .pointerInput(Unit) { detectTapGestures(onDoubleTap = { val z = if (zoom > 1.05f) 1f else 2.2f; scale(z, it); sharp = z }) }
      .pointerInput(Unit) {
        awaitEachGesture {
          awaitFirstDown(false, PointerEventPass.Initial)
          var two = false
          do {
            val e = awaitPointerEvent(PointerEventPass.Initial)
            if (e.changes.count { it.pressed } >= 2) {
              two = true
              val z = e.calculateZoom()
              val c = e.calculateCentroid()
              val p = e.calculatePan()
              if (c != Offset.Unspecified) { scale((zoom * z).coerceIn(1f, 5f), c); x = (x - p.x).coerceIn(0f, limit(zoom)); list.dispatchRawDelta(-p.y) }
              e.changes.forEach { it.consume() }
            } else if (two) e.changes.forEach { it.consume() }
          } while (e.changes.any { it.pressed })
          if (two) { if (zoom < 1.05f) { zoom = 1f; x = 0f }; sharp = zoom }
        }
      }
      .draggable(rememberDraggableState { d -> x = (x - d).coerceIn(0f, limit(zoom)) }, Orientation.Horizontal, zoom > 1f)) {
      LazyColumn(Modifier.fillMaxSize().layout { m, c ->
        val p = m.measure(Constraints.fixed((w * zoom).roundToInt(), c.maxHeight))
        layout(c.maxWidth, c.maxHeight) { p.place(-x.roundToInt(), 0) }
      }, list, contentPadding = WindowInsets.navigationBars.asPaddingValues()) {
        items(sizes.size) { i ->
          val px = (w * minOf(sharp, 2.5f)).roundToInt()
          var img by remember { mutableStateOf<Bitmap?>(null) }
          LaunchedEffect(px) {
            img = cache["$i|$px"] ?: run {
              // 快速捲過去的頁不用畫
              delay(60)
              try { withContext(Dispatchers.IO) { ensureActive(); PdfPages.render(f, i, px) }.also { cache.put("$i|$px", it) } } catch (e: CancellationException) { throw e } catch (e: Throwable) { Log.add("PDF 第 ${i + 1} 頁畫不出來：${e.say}"); img }
            }
          }
          Box(Modifier.padding(bottom = gap).fillMaxWidth().aspectRatio(1 / sizes[i].coerceIn(0.05f, 20f)).background(Color.White)) { img?.let { Image(it.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.FillBounds, filterQuality = FilterQuality.Medium) } }
        }
      }
    }
    Box(Modifier.align(Alignment.BottomEnd).navigationBarsPadding().padding(14.dp).background(cs.ink.copy(alpha = 0.72f), CircleShape).tap {
      Dialog.prompt("跳到第幾頁（1～${sizes.size}）", "${list.firstVisibleItemIndex + 1}") { t -> t.toIntOrNull()?.let { n -> scope.launch { list.scrollToItem((n - 1).coerceIn(0, sizes.size - 1)) } } }
    }.padding(12.dp, 5.dp)) { T("${list.firstVisibleItemIndex + 1} / ${sizes.size}", 12f, 600, cs.bg) }
  }
}
