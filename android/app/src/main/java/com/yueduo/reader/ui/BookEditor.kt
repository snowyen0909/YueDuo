package com.yueduo.reader.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.yueduo.reader.AppState
import com.yueduo.reader.core.*
import kotlinx.coroutines.*

/** 編輯書籍；改過的欄位會鎖定，不被書源蓋掉。[done] 第二個參數：要還原成書源的資料 */
@OptIn(ExperimentalLayoutApi::class)
fun editBook(book: Book, done: (Book, Boolean) -> Unit) {
  var b by mutableStateOf(book)
  var url by mutableStateOf(if (book.coverUrl.startsWith("http")) book.coverUrl else "")
  fun cover() = Files.pick(listOf("image/*")) { l ->
    val u = l.firstOrNull() ?: return@pick
    AppState.scope.launch { try { val c = withContext(Dispatchers.IO) { Backup.saveCover(book, AppState.bytes(u), AppState.nameOf(u).substringAfterLast('.', "jpg")) }; url = ""; b = b.copy(coverUrl = c) } catch (e: Exception) { Toast.show("選取圖片失敗：${e.say}") } }
  }
  fun save() {
    val n = b.copy(name = b.name.trim(), group = b.group.trim())
    if (n.name.isEmpty()) return Toast.show("書名不能是空的")
    val lock = listOf<Pair<String, (Book) -> Any>>("name" to { it.name }, "author" to { it.author }, "kind" to { it.kind }, "intro" to { it.intro }, "coverUrl" to { it.coverUrl }, "type" to { it.type }).filter { (_, f) -> f(n) != f(book) }.map { it.first }
    Nav.close { done(n.copy(customFields = (book.customFields + lock).distinct()), false) }
  }
  Sheet.show(0.88f) {
    val local = b.coverUrl.startsWith("localfile:")
    Row(Modifier.padding(12.dp, 0.dp, 12.dp, 6.dp), verticalAlignment = Alignment.CenterVertically) {
      YDButton("取消", ButtonKind.TEXT, height = 38) { Nav.close() }
      Box(Modifier.weight(1f), Alignment.Center) { T("編輯書籍", 17f, 700) }
      YDButton("儲存", height = 38, tap = ::save)
    }
    Line()
    Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(20.dp, 16.dp, 20.dp, 32.dp), Arrangement.spacedBy(14.dp)) {
      Row(Modifier.fillMaxWidth().background(cs.bg, RoundedCornerShape(16.dp)).padding(14.dp), Arrangement.spacedBy(14.dp)) {
        BookCover(b, 76.dp, Modifier.tap(::cover), 8.dp, false)
        Column(Modifier.weight(1f), Arrangement.spacedBy(4.dp)) {
          T("書籍封面", 15f, 700)
          T(if (local) "已套用本機圖片" else if (b.coverUrl.isEmpty()) "使用預設線裝封面" else "使用網路圖片封面", 12.5f, color = cs.soft)
          FlowRow(Modifier.padding(top = 6.dp), Arrangement.spacedBy(8.dp), Arrangement.spacedBy(8.dp)) {
            YDButton("選擇圖片", ButtonKind.NEUTRAL, icon = "photo_library_outlined", height = 36, tap = ::cover)
            YDButton("找封面", ButtonKind.NEUTRAL, icon = "travel_explore", height = 36) { CoverFinder.show(b) { d -> try { b = b.copy(coverUrl = Backup.saveCover(book, d, "jpg")); url = "" } catch (e: Exception) { Toast.show(e.say) } } }
            if (b.coverUrl.isNotEmpty()) YDButton("清除", ButtonKind.OUTLINE, height = 36) { url = ""; b = b.copy(coverUrl = "") }
          }
        }
      }
      LabeledArea("封面圖片網址", url, if (local) "已選本機圖片，輸入網址可覆蓋" else "https://...") { url = it; if (it.isNotBlank()) b = b.copy(coverUrl = it.trim()) else if (!local) b = b.copy(coverUrl = "") }
      LabeledArea("書名", b.name) { b = b.copy(name = it) }
      LabeledArea("作者", b.author) { b = b.copy(author = it) }
      LabeledArea("標籤／分類", b.kind, "以逗號分隔，例如：奇幻,連載中") { b = b.copy(kind = it) }
      LabeledArea("書架資料夾", b.group, "留空代表放在書架主頁") { b = b.copy(group = it) }
      val folders = AppState.folders
      if (folders.isNotEmpty()) FlowRow(Modifier, Arrangement.spacedBy(8.dp), Arrangement.spacedBy(6.dp)) {
        Chip("無資料夾", b.group.isBlank()) { b = b.copy(group = "") }
        for (f in folders) Chip(f, b.group.trim() == f) { b = b.copy(group = f) }
      }
      if (!book.isPdf) T("書籍類型", 13f, 600, cs.soft)
      if (!book.isPdf) FlowRow(Modifier, Arrangement.spacedBy(8.dp), Arrangement.spacedBy(8.dp)) { for ((v, t) in BookKind.names) if (v != LocalBook.PDF) Chip(t, b.type == v) { b = b.copy(type = v) } }
      LabeledArea("簡介", b.intro, max = 8, min = 3) { b = b.copy(intro = it) }
      if (!book.isLocal && book.customFields.isNotEmpty()) YDButton("還原書源預設資訊", ButtonKind.OUTLINE, Modifier.fillMaxWidth(), "restore") {
        Dialog.confirm("還原書源預設資訊？", "會解除自訂欄位的鎖定，並重新從書源載入。", "還原") { Nav.close { done(book.copy(customFields = emptyList(), coverUrl = if (book.coverUrl.startsWith("localfile:custom_cover_")) "" else book.coverUrl), true) } }
      }
    }
  }
}

/** 匯出已下載的章節 */
fun exportBook(b: Book, l: List<Chapter>, ext: String) = AppState.scope.launch {
  val (items, miss) = withContext(Dispatchers.IO) { BookExport.collect(b, l) }
  if (items.isEmpty()) return@launch Toast.show("還沒有快取的章節，先快取再匯出")
  fun go() = Files.save(BookExport.fileName(b, ext)) { if (ext == "epub") BookExport.epub(b, items, it) else BookExport.txt(b, items, it) }
  if (miss > 0) Dialog.confirm("匯出", "有 $miss 章還沒快取，只匯出已快取的 ${items.size} 章？", "匯出") { go() } else go()
}
