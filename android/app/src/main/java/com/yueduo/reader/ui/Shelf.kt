package com.yueduo.reader.ui

import android.view.HapticFeedbackConstants
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectDragGesturesAfterLongPress
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.grid.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.boundsInWindow
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInWindow
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import com.yueduo.reader.AppState
import com.yueduo.reader.core.*
import com.yueduo.reader.play.capsuleSpace
import com.yueduo.reader.reader.openBook
import java.util.Calendar
import kotlin.math.roundToInt

/** 長按書本放開就進入多選；書架和資料夾共用 */
object ShelfSelect {
  var ids by mutableStateOf<Set<String>?>(null)
  val active get() = ids != null
  fun has(b: Book) = ids?.contains(b.id) == true
  fun hasAll(l: List<Book>) = l.isNotEmpty() && l.all(::has)
  val books get() = AppState.books.filter(::has)
  fun toggle(b: Book) { ids = ids?.let { if (b.id in it) it - b.id else it + b.id } }
  fun toggleAll(l: List<Book>) { val s = l.map { it.id }.toSet(); ids = if (hasAll(l)) ids?.minus(s) else ids?.plus(s) }
  fun end() { ids = null }
}
/** 長按拖曳：放到資料夾＝放進去、放到另一本書＝合成新資料夾、原地放開＝多選 */
private object Drag {
  var book by mutableStateOf<Book?>(null)
  /** 拖的是資料夾：碰到別的資料夾就換位置 */
  var folder by mutableStateOf<String?>(null)
  val busy get() = book != null || folder != null
  var at by mutableStateOf(Offset.Zero)
  var over by mutableStateOf<String?>(null)
  private var from = Offset.Zero
  val spots = HashMap<String, LayoutCoordinates>()
  private fun hit(p: Offset) = spots.entries.firstOrNull { it.value.isAttached && it.value.boundsInWindow().contains(p) }?.key
  fun start(p: Offset): Boolean {
    if (ShelfSelect.active) return false
    val id = hit(p) ?: return false
    if (id.startsWith("folder|")) { from = p; at = p; folder = id.drop(7); return true }
    val b = AppState.books.firstOrNull { it.id == id } ?: return false
    from = p; at = p; book = b
    return true
  }
  fun move(p: Offset) {
    folder?.let { f ->
      at = p
      hit(p)?.takeIf { it.startsWith("folder|") && it != "folder|$f" }?.let { AppState.placeFolder(f, it.drop(7)) }
      return
    }
    val b = book ?: return
    at = p
    val h = hit(p)?.takeIf { it != b.id }
    over = h?.takeIf { if (it.startsWith("folder|")) it != "folder|" + b.group else AppState.books.firstOrNull { k -> k.id == it }?.group?.isEmpty() == true }
  }
  fun end(slop: Float) {
    folder?.let { f -> folder = null; if ((at - from).getDistance() < slop) folderMenu(f); return }
    val b = book ?: return
    val t = over
    book = null
    over = null
    if (t != null) { if (t.startsWith("folder|")) AppState.move(setOf(b.id), t.drop(7)) else Dialog.prompt("資料夾名稱", tr("新資料夾")) { AppState.move(setOf(b.id, t), it) } }
    else if ((at - from).getDistance() < slop) ShelfSelect.ids = setOf(b.id)
  }
  /** 原地放開時，那一下會先被書本的點擊吃掉，在這裡收到的是取消 */
  fun cancel(slop: Float) { over = null; end(slop) }
}

private fun percent(p: Double) = if (p > 0 && p < 0.1) "%.1f%%".format(p * 100) else "${(p * 100).roundToInt()}%"

@Composable
fun ShelfView() {
  AppState.tick
  val books = AppState.books
  val kinds = listOf(0, 2, 1, 4, LocalBook.PDF).filter { k -> books.any { it.type == k } }
  // 上次看的那一類；那類沒有書了就看全部
  val kind = Prefs.string("shelfKind").let { s -> kinds.firstOrNull { BookKind.names[it] == s } }?.takeIf { kinds.size > 1 }
  val shown = ShelfOrder.sort(if (kind == null) books else books.filter { it.type == kind }, Prefs.string("shelfSort"))
  Column(Modifier.fillMaxSize().statusBarsPadding().displayCutoutPadding()) {
    if (ShelfSelect.active) SelectHeader(shown, BookKind.names[kind] ?: "全部書籍")
    if (books.isEmpty()) {
      Hello()
      Box(Modifier.fillMaxWidth().weight(1f).padding(bottom = 90.dp), Alignment.Center) { EmptyHint("menu_book_outlined", "書架還是空的", "匯入書源後就能搜尋找書，\n也可以匯入 TXT、EPUB、PDF、MOBI。") { Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) { YDButton("搜尋書籍", icon = "search") { Nav.push { SearchView() } }; ImportButton() } } }
    } else BookGrid(shown.map { it.group }.toSet().let { s -> AppState.folders.filter { it in s } }, shown.filter { it.group.isEmpty() }, kind) {
      if (!ShelfSelect.active) {
        item(span = { GridItemSpan(maxLineSpan) }) {
          Column(if (Prefs.string("shelfLayout") == "grid") Modifier.wide(13.dp) else Modifier) {
            Hello()
            if (Prefs.bool("showContinueCard")) ContinueCard(books[0])
            Row(Modifier.padding(20.dp, 14.dp, 8.dp, 0.dp), verticalAlignment = Alignment.CenterVertically) {
              Row(Modifier.weight(1f).horizontalScroll(rememberScrollState()), Arrangement.spacedBy(8.dp)) {
                for (k in listOf<Int?>(null) + if (kinds.size > 1) kinds else emptyList()) {
                  val on = k == kind
                  Box(Modifier.height(36.dp).background(if (on) cs.ink else cs.card, CircleShape).border(1.dp, if (on) cs.ink else cs.line, CircleShape).tap { Prefs.set("shelfKind", k?.let { BookKind.names[it] } ?: "") }.padding(horizontal = 16.dp), Alignment.Center) { T(if (k == null) "全部 ${books.size}" else BookKind.names[k]!!, 13f, if (on) 700 else 500, if (on) cs.bg else cs.ink) }
                }
              }
              val grid = Prefs.string("shelfLayout") == "grid"
              IconButton("tune", "排序與大小", 20f, cs.soft) { shelfMenu() }
              IconButton(if (grid) "view_agenda_outlined" else "grid_view_outlined", if (grid) "改成清單" else "改成書封", 20f, cs.soft) { Prefs.set("shelfLayout", if (grid) "list" else "grid") }
              if (AppState.checking) Box(Modifier.size(44.dp), Alignment.Center) { Spinner(18.dp, 2.dp) } else IconButton("sync", "檢查更新", 20f, cs.soft) { AppState.checkUpdates() }
            }
          }
        }
      }
    }
  }
}
/** 格子左右有留白，最上面的卡片要撐回整個寬度 */
private fun Modifier.wide(d: Dp) = layout { m, c ->
  val x = d.roundToPx()
  val p = m.measure(c.copy(minWidth = c.maxWidth + 2 * x, maxWidth = c.maxWidth + 2 * x))
  layout(c.maxWidth, p.height) { p.place(-x, 0) }
}
@Composable private fun ImportButton() = if (AppState.importing) Spinner() else Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) { YDButton("匯入本機書籍", ButtonKind.OUTLINE, icon = "note_add_outlined") { AppState.pickBooks() }; YDButton("匯入番茄書架", ButtonKind.OUTLINE, icon = "library_add_outlined") { Nav.push { FanqieView() } } }
@Composable
private fun Hello() {
  val c = Calendar.getInstance()
  val hi = when (c[Calendar.HOUR_OF_DAY]) { in 5..10 -> "早安，今天讀點什麼？"; in 11..13 -> "午安，休息一下"; in 14..17 -> "午後，適合讀書"; in 18..21 -> "晚上好，翻開一本書"; else -> "夜深了，再讀一章就睡" }
  Row(Modifier.padding(22.dp, 18.dp, 14.dp, 6.dp)) {
    Column(Modifier.weight(1f), Arrangement.spacedBy(6.dp)) {
      SectionLabel("${c[Calendar.MONTH] + 1} 月 ${c[Calendar.DAY_OF_MONTH]} 日　星期${"日一二三四五六"[c[Calendar.DAY_OF_WEEK] - 1]}")
      T(hi, 24f, 800, spacing = 0.5f)
    }
    if (AppState.importing) Box(Modifier.size(44.dp), Alignment.Center) { Spinner(22.dp, 2.5.dp) } else RoundButton("note_add_outlined", "匯入書籍") { Sheet.pick(listOf("note_add_outlined" to "匯入本機書籍", "library_add_outlined" to "匯入番茄書架")) { if (it == 0) AppState.pickBooks() else Nav.push { FanqieView() } } }
    Spacer(Modifier.width(10.dp))
    RoundButton("search", "搜尋") { Nav.push { SearchView() } }
  }
}
@Composable
private fun ContinueCard(b: Book) {
  // 主色放在深色卡片上太暗時調亮
  val accent = cs.accent.let { a -> val x = a.luminance(); val y = cs.heroBg.luminance(); if ((maxOf(x, y) + 0.05f) / (minOf(x, y) + 0.05f) >= 3) a else mix(a, Color.White, 0.5f) }
  Row(Modifier.padding(16.dp, 14.dp, 16.dp, 0.dp).clip(RoundedCornerShape(26.dp)).background(cs.heroBg).tap { openBook(b) }.padding(18.dp), Arrangement.spacedBy(16.dp), Alignment.Bottom) {
    BookCover(b, 84.dp, anchor = false)
    Column(Modifier.weight(1f)) {
      T("繼續閱讀", 12f, 700, accent, spacing = 2.4f)
      T(b.name, 21f, 800, cs.heroFg, Modifier.padding(top = 8.dp), lines = 2)
      T(b.durChapterTitle.ifEmpty { b.author.ifEmpty { "尚未開始" } }, 13f, color = cs.heroFg.copy(alpha = 0.65f), modifier = Modifier.padding(top = 4.dp), lines = 1)
      Row(Modifier.padding(top = 16.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
        if (!b.isPdf) ThinProgress(b.percent, Modifier.weight(1f), cs.heroFg.copy(alpha = 0.15f))
        if (!b.isPdf) T(percent(b.percent), 12f, 700, cs.heroFg.copy(alpha = 0.8f))
      }
    }
    Box(Modifier.size(46.dp).background(cs.accent, CircleShape), Alignment.Center) { Icon("play_arrow_rounded", 26f, Color.White) }
  }
}

/** 書架上的書本大小；手機直拿大約一排 2、3、4、5 本。設定鍵同 iOS 版 */
private class ShelfSize(val cell: Dp, val gap: Dp, val name: Float, val note: Float, val row: Dp) {
  companion object {
    val names = listOf("大", "標準", "小", "最小")
    val now get() = Prefs.int("shelfSize").coerceIn(0, 3)
    val it get() = when (now) { 0 -> ShelfSize(150.dp, 8.dp, 15f, 12f, 80.dp); 2 -> ShelfSize(80.dp, 6.dp, 12f, 10f, 46.dp); 3 -> ShelfSize(62.dp, 5.dp, 11f, 9f, 38.dp); else -> ShelfSize(100.dp, 7.dp, 13.5f, 11f, 56.dp) }
  }
}

private fun shelfMenu() = Sheet.show {
  Column(Modifier.verticalScroll(rememberScrollState()).padding(bottom = 8.dp)) {
    @Composable fun Rows(title: String, l: List<String>, on: Int, f: (Int) -> Unit) {
      Box(Modifier.padding(18.dp, 8.dp, 18.dp, 2.dp)) { SectionLabel(title) }
      l.forEachIndexed { i, t -> Row(Modifier.fillMaxWidth().press { Nav.close { f(i) } }.height(46.dp).padding(horizontal = 18.dp), verticalAlignment = Alignment.CenterVertically) { T(t, 15f, if (i == on) 700 else 500, modifier = Modifier.weight(1f)); if (i == on) Icon("check", 20f, cs.accent) } }
    }
    Rows("排序", ShelfOrder.names, ShelfOrder.keys.indexOf(Prefs.string("shelfSort"))) { Prefs.set("shelfSort", ShelfOrder.keys[it]) }
    Rows("書本大小", ShelfSize.names, ShelfSize.now) { Prefs.set("shelfSize", it) }
  }
}
private fun rename(f: String, then: () -> Unit = {}) = Dialog.prompt("資料夾名稱", f) { n -> if (n.isNotBlank() && n != f) { AppState.renameFolder(f, n); then() } }
/** 在資料夾上長按原地放開 */
private fun folderMenu(f: String) = Sheet.show {
  Column(Modifier.padding(bottom = 8.dp)) {
    T(f, 17f, 700, lines = 1, modifier = Modifier.padding(20.dp, 0.dp, 20.dp, 8.dp))
    AppState.folders.firstOrNull()?.takeIf { it != f }?.let { t -> ListRow("置頂", icon = "vertical_align_top") { Nav.close { AppState.placeFolder(f, t) } } }
    ListRow("重新命名", icon = "edit_outlined") { Nav.close { rename(f) } }
    ListRow("解散資料夾（書回到書架）", icon = "outbox_outlined") { Nav.close { AppState.renameFolder(f, "") } }
  }
}
/** [kind]：只看某一類時，資料夾裡也只算那一類 */
private fun inside(f: String, kind: Int?) = ShelfOrder.sort(AppState.books.filter { it.group == f && (kind == null || it.type == kind) }, Prefs.string("shelfSort"))

/** 書架與資料夾共用的書籍排列 */
@Composable
private fun BookGrid(folders: List<String>, books: List<Book>, kind: Int? = null, header: LazyGridScope.() -> Unit = {}) {
  val grid = Prefs.string("shelfLayout") == "grid"
  val view = LocalView.current
  var me by remember { mutableStateOf<LayoutCoordinates?>(null) }
  val slop = with(LocalDensity.current) { 24.dp.toPx() }
  Box(Modifier.fillMaxSize().onGloballyPositioned { me = it }) {
    LazyVerticalGrid(if (grid) GridCells.Adaptive(ShelfSize.it.cell) else GridCells.Adaptive(320.dp), Modifier.fillMaxSize().pointerInput(Unit) {
      fun p(o: Offset) = o + (me?.positionInWindow() ?: Offset.Zero)
      var on = false
      detectDragGesturesAfterLongPress({ o -> on = Drag.start(p(o)); if (on) view.performHapticFeedback(HapticFeedbackConstants.LONG_PRESS) }, { if (on) Drag.end(slop) }, { Drag.cancel(slop) }) { c, _ -> if (on) { c.consume(); Drag.move(p(c.position)) } }
    }, contentPadding = WindowInsets.navigationBars.asPaddingValues().let { PaddingValues(if (grid) 13.dp else 0.dp, 0.dp, if (grid) 13.dp else 0.dp, it.calculateBottomPadding() + 96.dp + capsuleSpace) }) {
      header()
      items(folders, { "folder|$it" }) { f -> FolderCell(f, grid, kind) }
      items(books, { it.id }) { b -> BookCell(b, grid) }
    }
    Drag.book?.let { b ->
      val o = me?.positionInWindow() ?: Offset.Zero
      Box(Modifier.offset { IntOffset((Drag.at.x - o.x - 40.dp.toPx()).toInt(), (Drag.at.y - o.y - 75.dp.toPx()).toInt()) }.graphicsLayer { alpha = 0.9f }) { BookCover(b, 80.dp, anchor = false) }
    }
    Drag.folder?.let { f ->
      val o = me?.positionInWindow() ?: Offset.Zero
      Row(Modifier.offset { IntOffset((Drag.at.x - o.x - 50.dp.toPx()).toInt(), (Drag.at.y - o.y - 60.dp.toPx()).toInt()) }.height(40.dp).widthIn(max = 220.dp).background(cs.ink, CircleShape).padding(horizontal = 14.dp), Arrangement.spacedBy(6.dp), Alignment.CenterVertically) { Icon("folder_outlined", 18f, cs.bg); T(f, 14f, 700, cs.bg, lines = 1) }
    }
  }
}
@Composable
private fun Cell(id: String, on: Boolean, dim: Float, tap: () -> Unit, content: @Composable () -> Unit) {
  val s by animateFloatAsState(if (Drag.over == id) 1.06f else 1f, label = "")
  Box(Modifier.onGloballyPositioned { Drag.spots[id] = it }.graphicsLayer { scaleX = s; scaleY = s; alpha = dim }.tap { if (!Drag.busy) tap() }) {
    content()
    if (ShelfSelect.active) Box(Modifier.align(Alignment.TopEnd).padding(14.dp).size(24.dp).background(if (on) cs.accent else Color.Black.copy(alpha = 0.28f), CircleShape).border(1.6.dp, Color.White, CircleShape), Alignment.Center) { if (on) Icon("check", 15f, Color.White) }
  }
}
private fun unit(b: Book) = when (b.type) { 2 -> "話"; 4 -> "集"; else -> "章" }
private fun status(b: Book) = AppState.newChapters[b.id]?.let { "$it ${unit(b)}更新" } ?: if (b.durChapterTitle.isEmpty()) "未開始" else if (b.isPdf) b.durChapterTitle else "讀到 ${b.durChapterIndex + 1} / ${b.totalChapters} ${unit(b)}"

private val UPDATE = Color(0xFFB4532A)
@Composable private fun Badge(n: Int, modifier: Modifier = Modifier) = Box(modifier.heightIn(min = 22.dp).widthIn(min = 22.dp).background(UPDATE, CircleShape).border(1.5.dp, cs.bg, CircleShape).padding(horizontal = 6.dp), Alignment.Center) { T("$n", 11f, 800, Color.White) }

@Composable
private fun BookCell(b: Book, grid: Boolean) {
  val on = ShelfSelect.has(b)
  val n = AppState.newChapters[b.id] ?: 0
  val z = ShelfSize.it
  Cell(b.id, on, if (ShelfSelect.active && !on) 0.75f else if (Drag.book?.id == b.id) 0.25f else 1f, { if (ShelfSelect.active) ShelfSelect.toggle(b) else openBook(b) }) {
    if (grid) Column(Modifier.padding(z.gap, 9.dp)) {
      BoxWithConstraints(Modifier.fillMaxWidth()) {
        BookCover(b, maxWidth)
        if (b.type != 0) Box(Modifier.align(Alignment.BottomEnd).padding(6.dp).background(Color.Black.copy(alpha = 0.5f), CircleShape).padding(4.dp)) { Icon(if (b.type == 1) "headphones" else "photo_library_outlined", 13f, Color.White) }
        if (n > 0 && !ShelfSelect.active) Badge(n, Modifier.align(Alignment.TopEnd).offset(6.dp, (-6).dp))
      }
      T(b.name, z.name, 600, modifier = Modifier.padding(top = 8.dp), lines = 1)
      T(status(b), z.note, if (n > 0) 700 else 400, if (n > 0) UPDATE else cs.soft, modifier = Modifier.padding(top = 3.dp), lines = 1)
    } else Row(Modifier.padding(16.dp, 5.dp).fillMaxWidth().background(cs.card, RoundedCornerShape(20.dp)).padding(14.dp), Arrangement.spacedBy(16.dp)) {
      BookCover(b, z.row)
      Column(Modifier.weight(1f)) {
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) { T(b.name, 16f, 700, lines = 1, modifier = Modifier.weight(1f)); if (n > 0 && !ShelfSelect.active) Badge(n) }
        T(b.author, 12.5f, color = cs.soft, modifier = Modifier.padding(top = 3.dp), lines = 1)
        T(b.durChapterTitle.ifEmpty { "尚未開始" }, 12.5f, modifier = Modifier.padding(top = 10.dp), lines = 1)
        if (!b.isPdf) ThinProgress(b.percent, Modifier.padding(top = 6.dp))
      }
    }
  }
}
@Composable
private fun FolderCell(f: String, grid: Boolean, kind: Int?) {
  val l = inside(f, kind)
  val over = Drag.over == "folder|$f"
  val z = ShelfSize.it
  Cell("folder|$f", ShelfSelect.hasAll(l), if (Drag.folder == f) 0.35f else 1f, { if (ShelfSelect.active) ShelfSelect.toggleAll(l) else Nav.push { FolderView(f, kind) } }) {
    if (grid) Column(Modifier.padding(z.gap, 9.dp)) {
      BoxWithConstraints(Modifier.fillMaxWidth()) {
        val w = (maxWidth - 22.dp) / 2
        Column(Modifier.size(maxWidth, maxWidth * 1.38f).background(if (over) cs.tint else cs.deep, RoundedCornerShape(12.dp)).border(2.dp, if (over) cs.accent else Color.Transparent, RoundedCornerShape(12.dp)).padding(8.dp), Arrangement.spacedBy(6.dp)) {
          for (r in 0..1) Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) { for (c in 0..1) l.getOrNull(r * 2 + c)?.let { BookCover(it, w, radius = 4.dp, anchor = false) } }
        }
      }
      Row(Modifier.padding(top = 8.dp), Arrangement.spacedBy(4.dp), Alignment.CenterVertically) { Icon("folder_outlined", 15f, cs.soft); T(f, z.name, 700, lines = 1) }
      T("${l.size} 本", z.note, color = cs.soft, modifier = Modifier.padding(top = 3.dp))
    } else Row(Modifier.padding(16.dp, 5.dp).fillMaxWidth().background(if (over) cs.tint else cs.card, RoundedCornerShape(20.dp)).padding(14.dp), Arrangement.spacedBy(16.dp), Alignment.CenterVertically) {
      Box(Modifier.size(88.dp, 78.dp)) { l.take(3).withIndex().reversed().forEach { (i, b) -> BookCover(b, 52.dp, Modifier.offset((i * 16).dp, (i * 2).dp), 4.dp, false) } }
      Column(Modifier.weight(1f), Arrangement.spacedBy(4.dp)) { T(f, 16f, 700, lines = 1); T("${l.size} 本書", 12.5f, color = cs.soft) }
      Icon("chevron_right", color = cs.soft)
    }
  }
}

@Composable
private fun SelectHeader(l: List<Book>, title: String) {
  androidx.activity.compose.BackHandler { ShelfSelect.end() }
  Row(Modifier.height(56.dp).padding(horizontal = 6.dp), verticalAlignment = Alignment.CenterVertically) {
    YDButton(if (ShelfSelect.hasAll(l)) "取消全選" else "全選", ButtonKind.TEXT) { ShelfSelect.toggleAll(l) }
    Column(Modifier.weight(1f), horizontalAlignment = Alignment.CenterHorizontally) { T(title, 16f, 700, lines = 1); T("已選擇 ${ShelfSelect.ids?.size ?: 0} 本書", 12f, color = cs.soft) }
    YDButton("完成", ButtonKind.TEXT) { ShelfSelect.end() }
  }
}
/** 多選時取代底部導覽列 */
@Composable
fun ShelfActionBar(modifier: Modifier) {
  val l = ShelfSelect.books
  @Composable fun RowScope.Item(icon: String, t: String, color: Color = cs.ink, can: Boolean = true, f: () -> Unit) {
    val on = can && l.isNotEmpty()
    val c = if (!on) cs.ink.copy(alpha = 0.38f) else color
    Column(Modifier.weight(1f).press(on, f = f).padding(vertical = 9.dp), Arrangement.spacedBy(4.dp), Alignment.CenterHorizontally) { Icon(icon, color = c); T(t, 12f, color = c) }
  }
  Column(modifier.fillMaxWidth().background(cs.card).block()) {
    Line()
    Row(Modifier.navigationBarsPadding()) {
      if (l.size == 1) Item("info_outline", "詳情") { val b = l[0]; ShelfSelect.end(); Nav.push { DetailView(b) } }
      Item("drive_file_move_outline", "移到資料夾") {
        val fs = AppState.folders
        val out = l.any { it.group.isNotEmpty() }
        fun go(f: String) { AppState.move(l.map { it.id }.toSet(), f); ShelfSelect.end() }
        Sheet.pick(fs.map { "folder_outlined" to it } + ("create_new_folder_outlined" to "新資料夾") + if (out) listOf("outbox_outlined" to "移出資料夾") else emptyList()) { i ->
          if (i < fs.size) go(fs[i]) else if (i == fs.size) Dialog.prompt("資料夾名稱", tr("新資料夾"), f = ::go) else go("")
        }
      }
      Item("vertical_align_top", "置頂", can = Prefs.string("shelfSort") == "recent") { AppState.toTop(l); ShelfSelect.end() }
      Item("cleaning_services_outlined", "清快取") {
        val n = l.filter { !it.isLocal }
        if (n.isEmpty()) Toast.show("本機書沒有快取") else Dialog.confirm("清除 ${n.size} 本書的離線快取？", "下載過的章節會刪掉，書和進度都留著。", "清除") { AppState.clearCache(n); ShelfSelect.end() }
      }
      Item("delete_outline", "移出書架", cs.error) {
        Dialog.confirm(if (l.size == 1) "把《${l[0].name}》移出書架？" else "把 ${l.size} 本書移出書架？", "閱讀進度會一起刪除，手機裡的原檔不受影響。", "移出", true) { AppState.remove(l); ShelfSelect.end() }
      }
    }
  }
}
@Composable
private fun FolderView(name: String, kind: Int?) {
  AppState.tick
  val l = inside(name, kind)
  DisposableEffect(Unit) { onDispose { ShelfSelect.end() } }
  Box(Modifier.fillMaxSize()) {
    Column(Modifier.fillMaxSize().statusBarsPadding().displayCutoutPadding()) {
      if (ShelfSelect.active) SelectHeader(l, name) else Row(Modifier.height(56.dp).padding(horizontal = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        IconButton("arrow_back_ios_new", "返回", 20f) { Nav.pop() }
        T(name, 20f, 800, modifier = Modifier.weight(1f).padding(start = 4.dp), lines = 1)
        IconButton("tune", "排序與大小") { shelfMenu() }
        IconButton("more_vert", "更多") {
          Sheet.pick(listOf(null to "重新命名", null to "解散資料夾（書回到書架）")) {
            fun go() { AppState.renameFolder(name, ""); Nav.pop() }
            // 從某一類點進來的，別類的書也會一起出來，先講一聲
            val other = AppState.books.count { b -> b.group == name } - l.size
            if (it == 0) rename(name) { Nav.pop() } else if (other > 0) Dialog.confirm("解散「$name」？", "裡面別的分類還有 $other 本書，也會一起回到書架。", "解散") { go() } else go()
          }
        }
      }
      if (l.isEmpty()) EmptyHint("folder_open_outlined", "資料夾是空的") else BookGrid(emptyList(), l)
    }
    if (ShelfSelect.active) ShelfActionBar(Modifier.align(Alignment.BottomCenter))
  }
}
