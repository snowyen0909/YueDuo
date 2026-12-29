package com.yueduo.reader.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.unit.dp
import com.yueduo.reader.AppState
import com.yueduo.reader.core.*
import kotlinx.coroutines.*

/** 替換／插入未刪減章節：單檔、多檔或整包 ZIP，套用前先看配對。關掉面板後才通知 [done]，免得邊改邊跳章 */
@OptIn(ExperimentalLayoutApi::class)
fun patchSheet(b: Book, chapters: List<Chapter>, current: Int, done: () -> Unit) {
  val toc = chapters.filter { !ChapterPatches.inserted(it) }
  val now = chapters.getOrNull(current)?.takeIf { !ChapterPatches.inserted(it) }
  var changed = false
  var list by mutableStateOf(emptyList<ChapterPatch>())
  var busy by mutableStateOf(false)
  fun reload() { list = ChapterPatches.of(b).sortedWith(compareBy({ it.num ?: Int.MAX_VALUE }, { it.at })) }
  fun did(m: String?) { changed = true; reload(); if (m != null) Toast.show(m) }
  fun apply(c: Chapter, t: String, file: String) = try { ChapterPatches.replace(b, c, t, file); did("已替換「${c.title}」") } catch (e: Exception) { Toast.show(e.say) }
  fun pick(zip: Boolean, single: Boolean) = Files.pick(if (zip) listOf("application/zip", "application/x-zip-compressed", "application/octet-stream") else listOf("*/*"), !zip && !single) { l ->
    if (l.isEmpty()) return@pick
    busy = true
    AppState.scope.launch {
      val docs = withContext(Dispatchers.IO) { l.flatMap { u -> runCatching { ChapterDoc.read(AppState.nameOf(u), AppState.bytes(u)) }.getOrElse { Log.add("讀不了章節檔：${it.say}"); emptyList() } } }
      busy = false
      if (docs.isEmpty()) return@launch Toast.show("無法解析所選檔案（支援 doc / docx / txt / zip）")
      if (single && now != null && docs.size == 1) return@launch Dialog.confirm("替換本章？", "將「${now.title}」替換為「${docs[0].file}」（約 ${docs[0].text.length} 字）？", "替換") { apply(now, docs[0].text, docs[0].file) }
      preview(toc, withContext(Dispatchers.Default) { ChapterPatches.plan(docs, toc) }) { p ->
        try {
          val (r, n) = ChapterPatches.apply(b, p, toc)
          if (r + n > 0) did("已套用：" + listOf(if (r > 0) "替換 $r 章" else "", if (n > 0) "插入 $n 章" else "").filter { it.isNotEmpty() }.joinToString("、"))
        } catch (e: Exception) { Toast.show("匯入失敗：${e.say}") }
      }
    }
  }
  fun paste(c: Chapter) {
    var t by mutableStateOf("")
    Dialog.show("貼上未刪減正文", listOf(Dialog.Action("取消"), Dialog.Action("套用", true, enabled = { t.isNotBlank() }) { apply(c, t.trim(), "手動貼上") })) {
      Box(Modifier.background(cs.deep, RoundedCornerShape(14.dp)).padding(14.dp)) { TextArea(t, "貼上「${c.title}」的完整正文", max = 10, min = 6) { t = it } }
    }
  }
  reload()
  Sheet.show(0.8f, onGone = { if (changed) { AppState.changed(); done() } }) {
    Row(Modifier.padding(start = 20.dp, end = 8.dp), verticalAlignment = Alignment.CenterVertically) { T("替換章節", 22f, 800, modifier = Modifier.weight(1f)); if (busy) Spinner(18.dp, 2.dp); IconButton("close", "關閉") { Nav.close() } }
    FlowRow(Modifier.padding(16.dp, 0.dp, 16.dp, 10.dp), Arrangement.spacedBy(8.dp), Arrangement.spacedBy(8.dp)) {
      YDButton("選單檔／多檔", icon = "upload_file_outlined", height = 40, enabled = !busy) { pick(false, false) }
      YDButton("匯入 ZIP", ButtonKind.NEUTRAL, icon = "folder_zip_outlined", height = 40, enabled = !busy) { pick(true, false) }
      if (now != null) {
        YDButton("替換本章", ButtonKind.OUTLINE, icon = "find_replace", height = 40, enabled = !busy) { pick(false, true) }
        YDButton("貼上正文", ButtonKind.OUTLINE, icon = "content_paste_outlined", height = 40, enabled = !busy) { paste(now) }
      }
    }
    Line()
    if (list.isEmpty()) EmptyHint("auto_fix_high_outlined", "尚未替換任何章節", "支援 .doc、.docx、.txt、.zip，可散張、多選或整包匯入") else {
      Row(Modifier.padding(16.dp, 6.dp, 8.dp, 2.dp), verticalAlignment = Alignment.CenterVertically) {
        T("已套用 ${list.size} 章", 12.5f, color = cs.soft, modifier = Modifier.weight(1f))
        YDButton("全部還原", ButtonKind.TEXT, height = 40) { Dialog.confirm("還原全部章節？", "會移除本書所有已替換與已插入的章節，恢復書源原版。", "全部還原") { ChapterPatches.clear(b); did("已還原全部章節") } }
      }
      LazyColumn(Modifier.weight(1f)) {
        items(list, key = { it.id }) { p ->
          Row(Modifier.padding(16.dp, 0.dp, 4.dp, 0.dp).heightIn(min = 56.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
            Tag(if (p.replaces) "已替換" else "已插入", if (p.replaces) cs.tint else null)
            Column(Modifier.weight(1f), Arrangement.spacedBy(2.dp)) { T(p.title, 14f, 600, lines = 1); if (p.file.isNotEmpty()) T(p.file, 12f, color = cs.soft, lines = 1) }
            IconButton(if (p.replaces) "restore" else "delete_outline", if (p.replaces) "還原原版" else "刪除", 20f) { ChapterPatches.remove(b, p.id); did(null) }
          }
          Line(16.dp)
        }
      }
    }
  }
}

/** 匯入前的配對預覽 */
@OptIn(ExperimentalLayoutApi::class)
private fun preview(toc: List<Chapter>, start: List<ChapterPatches.Plan>, done: (List<ChapterPatches.Plan>) -> Unit) {
  var plan by mutableStateOf(start)
  fun set(i: Int, p: ChapterPatches.Plan) { plan = plan.mapIndexed { k, x -> if (k == i) p else x } }
  Sheet.show(0.85f) {
    val on = plan.filter { it.on }
    val bad = plan.count { it.conflict }
    Row(Modifier.padding(20.dp, 0.dp, 8.dp, 6.dp), verticalAlignment = Alignment.CenterVertically) {
      Column(Modifier.weight(1f), Arrangement.spacedBy(2.dp)) {
        T("匯入預覽確認", 22f, 800)
        T("共 ${plan.size} 章 · 替換 ${on.count { it.replaces }}、插入 ${on.count { !it.replaces }}" + if (bad > 0) "、同章衝突 $bad" else "", 12.5f, color = cs.soft)
      }
      IconButton("close", "關閉") { Nav.close() }
    }
    Line()
    LazyColumn(Modifier.weight(1f)) {
      itemsIndexed(plan) { i, p ->
        val name = p.at?.let(toc::getOrNull)?.title
        val to = if (p.replaces) name?.let { "替換：$it" } ?: "選擇替換章節" else name?.let { "插入於：$it 後" } ?: "插入於目錄尾端"
        Row(Modifier.padding(4.dp, 0.dp, 12.dp, 0.dp), Arrangement.spacedBy(4.dp)) {
          IconButton(if (p.on) "check_box_rounded" else "check_box_outline_blank_rounded", "選取", color = if (p.on) cs.accent else cs.soft) {
            // 同一章只能選一個檔
            plan = plan.mapIndexed { k, x -> if (k == i) x.copy(on = !p.on) else if (!p.on && p.replaces && x.replaces && x.at == p.at) x.copy(on = false) else x }
          }
          Column(Modifier.weight(1f).padding(vertical = 8.dp), Arrangement.spacedBy(6.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) { T(p.doc.title, 14f, 600, modifier = Modifier.weight(1f), lines = 1); T("${p.doc.text.length}字", 11.5f, color = cs.soft) }
            FlowRow(Modifier, Arrangement.spacedBy(6.dp), Arrangement.spacedBy(4.dp)) {
              Row(Modifier.clip(RoundedCornerShape(6.dp)).background(if (p.replaces) cs.tint else cs.deep).tap { target(toc, p) { r, at -> set(i, plan[i].copy(replaces = r, at = at, on = true)) } }.padding(8.dp, 4.dp), Arrangement.spacedBy(4.dp), Alignment.CenterVertically) {
                val c = if (p.replaces) cs.accent else cs.ink
                T(to, 11.5f, 600, c, Modifier.widthIn(max = 210.dp), lines = 1)
                Icon("edit_outlined", 12f, c)
              }
              if (p.conflict) Tag("同章衝突", cs.error.copy(alpha = 0.18f))
              p.doc.end?.let { Tag("合章 ${p.doc.num ?: 0}-$it") }
            }
          }
        }
        Line(52.dp)
      }
    }
    YDButton("確認套用（已選 ${on.size} 章）", modifier = Modifier.padding(16.dp, 8.dp, 16.dp, 12.dp).fillMaxWidth(), height = 46, enabled = on.isNotEmpty()) { Nav.close { done(plan) } }
  }
}
private fun target(toc: List<Chapter>, p: ChapterPatches.Plan, done: (Boolean, Int?) -> Unit) = Sheet.show(0.78f) {
  var rep by remember { mutableStateOf(p.replaces) }
  var q by remember { mutableStateOf("") }
  val k = q.trim()
  val l = remember(k) { toc.indices.filter { k.isEmpty() || toc[it].title.contains(k, true) || k in "${it + 1}" } }
  Column(Modifier.padding(horizontal = 16.dp), Arrangement.spacedBy(8.dp)) {
    Segmented(listOf(true to "替換指定章節", false to "插入到該章後面"), rep) { rep = it }
    InputBox(q, "搜尋章號或章名", icon = "search") { q = it }
  }
  if (!rep) ListRow("插入在目錄最尾端", icon = "vertical_align_bottom") { Nav.close { done(false, null) } }
  Line(0.dp)
  LazyColumn(Modifier.weight(1f), rememberLazyListState(maxOf((p.at ?: 0) - 4, 0))) {
    items(l, key = { it }) { i -> Box(Modifier.fillMaxWidth().height(46.dp).press { Nav.close { done(rep, i) } }.padding(horizontal = 16.dp), Alignment.CenterStart) { T("${i + 1}. ${toc[i].title}", 14f, if (i == p.at) 700 else 400, if (i == p.at) cs.accent else null, lines = 1) } }
  }
}
