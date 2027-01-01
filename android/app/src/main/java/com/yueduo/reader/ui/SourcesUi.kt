package com.yueduo.reader.ui

import android.content.ClipData
import android.content.ClipboardManager
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.yueduo.reader.App
import com.yueduo.reader.AppState
import com.yueduo.reader.core.*
import com.yueduo.reader.browser.Web
import com.yueduo.reader.browser.WebRequest
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

fun copyText(t: String) = App.me.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("", t))

/** 一排可以左右滑的小按鈕 */
@Composable
fun ChipRow(modifier: Modifier = Modifier, content: @Composable RowScope.() -> Unit) = Row(modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 1.dp), Arrangement.spacedBy(8.dp), content = content)

/** 書源管理 */
@OptIn(ExperimentalFoundationApi::class, ExperimentalLayoutApi::class)
@Composable
fun SourcesView() {
  var q by remember { mutableStateOf("") }
  var group by remember { mutableStateOf("") }
  /** null 不在多選 */
  var sel by remember { mutableStateOf<Set<String>?>(null) }
  val all = AppState.sources
  val list = remember(all, q, group) { val k = q.trim(); all.filter { s -> if (group == "__off") !s.enabled else (group.isEmpty() || group in s.group) && (k.isEmpty() || listOf(s.name, s.url, s.group).any { it.contains(k, true) }) } }
  val s = sel
  if (s != null) androidx.activity.compose.BackHandler { sel = null }
  Box(Modifier.fillMaxSize().background(cs.bg).statusBarsPadding().displayCutoutPadding()) {
    Column {
      Row(Modifier.height(64.dp).padding(horizontal = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        if (s == null) {
          TabBack()
          T("書源", 24f, 800, modifier = Modifier.weight(1f).padding(start = if (LocalTabBack.current) 4.dp else 16.dp))
          IconButton("speed", "檢測書源", enabled = list.isNotEmpty()) { Nav.push { SourceCheckView(list) } }
          IconButton("extension_outlined", "Aidoku 漫畫源") { Nav.push { AidokuSourcesView() } }
          IconButton("checklist", "多選整理", enabled = all.isNotEmpty()) { sel = emptySet() }
          IconButton("more_vert", "更多") {
            val urls = list.map { it.url }.toSet()
            Sheet.pick(listOf("啟用目前清單", "停用目前清單", "匯出目前清單成檔案", "刪除所有停用的書源", "清空所有書源").map { null to it }) { i ->
              when (i) {
                0 -> AppState.editSources(urls) { it.with("enabled", true) }
                1 -> AppState.editSources(urls) { it.with("enabled", false) }
                2 -> export(list)
                3 -> all.filter { !it.enabled }.let { d -> Dialog.confirm("刪除 ${d.size} 個書源？", ok = "刪除", danger = true) { AppState.deleteSources(d.map { it.url }.toSet()) } }
                else -> Dialog.confirm("刪除 ${all.size} 個書源？", ok = "刪除", danger = true) { AppState.deleteSources(all.map { it.url }.toSet()) }
              }
            }
          }
        } else {
          val chosen = all.filter { it.url in s }
          fun act(f: () -> Unit) = if (chosen.isEmpty()) Toast.show("還沒有選書源") else f()
          IconButton("close", "取消") { sel = null }
          T("已選 ${s.size}", 20f, 800, modifier = Modifier.weight(1f))
          IconButton("select_all", "全選／取消全選") { val u = list.map { it.url }.toSet(); sel = if (s.containsAll(u)) s - u else s + u }
          IconButton("delete_outline", "刪除", color = cs.error) { act { Dialog.confirm("刪除 ${chosen.size} 個書源？", "刪除後無法復原（可以重新匯入）。", "刪除", true) { AppState.deleteSources(s); sel = emptySet() } } }
          IconButton("more_vert", "更多") { act { Sheet.pick(listOf("啟用", "停用", "設定分組", "匯出成檔案", "複製 JSON", "檢測").map { null to it }) { i ->
            when (i) {
              0, 1 -> { AppState.editSources(s) { it.with("enabled", i == 0) }; Toast.show("已處理 ${chosen.size} 個書源") }
              2 -> Dialog.prompt("設定 ${chosen.size} 個書源的分組", chosen[0].group, hint = "多個分組用逗號分隔，留空＝不分組", empty = true) { g -> AppState.editSources(s) { it.with("bookSourceGroup", g) } }
              3 -> export(chosen)
              5 -> Nav.push { SourceCheckView(chosen) }
              else -> { copyText(Json.pretty(chosen.map { it.raw })); Toast.show("已複製 ${chosen.size} 個書源的 JSON") }
            }
          } } }
        }
      }
      if (all.isEmpty()) Box(Modifier.fillMaxSize().padding(bottom = 90.dp), Alignment.Center) { EmptyHint("hub_outlined", "還沒有書源", "書源決定能從哪些網站找書。") { YDButton("匯入書源", icon = "add") { importMenu() } } }
      else {
        Box(Modifier.padding(16.dp, 0.dp, 16.dp, 8.dp)) { InputBox(q, "搜尋 ${all.size} 個書源（啟用 ${all.count { it.enabled }}）", icon = "search") { q = it } }
        ChipRow { for (g in listOf("") + AppState.groups + "__off") Chip(if (g.isEmpty()) "全部" else if (g == "__off") "已停用" else g, group == g) { group = g } }
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp, 8.dp, 16.dp, 180.dp)) {
          itemsIndexed(list, key = { _, x -> x.url }) { i, x ->
            val on = s != null && x.url in s
            fun toggle() { sel = sel?.let { if (x.url in it) it - x.url else it + x.url } }
            val r = 20.dp
            Column(Modifier.clip(RoundedCornerShape(if (i == 0) r else 0.dp, if (i == 0) r else 0.dp, if (i == list.size - 1) r else 0.dp, if (i == list.size - 1) r else 0.dp)).background(cs.card)) {
              Row(Modifier.fillMaxWidth().combinedClickable(onLongClick = { if (sel == null) sel = setOf(x.url) }) { if (sel != null) toggle() else menu(x) }.padding(18.dp, 10.dp, 12.dp, 10.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
                if (s != null) Icon(if (on) "check_box_rounded" else "check_box_outline_blank_rounded", color = if (on) cs.accent else cs.soft)
                Column(Modifier.weight(1f), Arrangement.spacedBy(6.dp)) {
                  T(x.name.ifEmpty { x.url }, 16f, 600, lines = 1)
                  FlowRow(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    val g = x.groups
                    if (g.isNotEmpty()) Tag(g.take(2).joinToString("、") + if (g.size > 2) " +${g.size - 2}" else "")
                    if (x.type in setOf(1, 2, 4)) Tag(BookKind.names[x.type]!!)
                    if (x.type == 3) Tag("檔案（不支援）")
                    if (x.exploreUrl.isNotEmpty()) Tag("發現")
                    if (x.canLogin) Tag("可登入", cs.tint)
                  }
                }
                if (s == null) YDSwitch(x.enabled) { v -> AppState.editSources(setOf(x.url)) { it.with("enabled", v) } }
              }
              if (i < list.size - 1) Line(18.dp)
            }
          }
        }
      }
    }
    if (s == null && all.isNotEmpty()) Row(Modifier.align(Alignment.BottomEnd).navigationBarsPadding().padding(end = 16.dp, bottom = if (LocalTabBack.current) 20.dp else 90.dp).shadow(6.dp, RoundedCornerShape(16.dp)).background(cs.ink, RoundedCornerShape(16.dp)).tap { importMenu() }.height(56.dp).padding(horizontal = 18.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) { Icon("add", 18f, cs.bg); T("匯入書源", 14f, 700, cs.bg) }
  }
}
private fun export(l: List<BookSource>) { if (l.isNotEmpty()) Files.save("書源_${l.size}個.json") { o -> o.write(Json.pretty(l.map { it.raw }).toByteArray()) } }

private fun menu(s: BookSource) = Sheet.show {
  Column(Modifier.verticalScroll(rememberScrollState()).padding(bottom = 8.dp)) {
    val now = AppState.source(s.url) ?: s
    ListRow(s.name, listOf(s.url, s.str("bookSourceComment")).filter { it.isNotEmpty() }.joinToString("\n"), lines = 3)
    Line()
    if (s.canLogin) ListRow("登入", icon = "login") { Nav.close { openLogin(s) } }
    if (s.searchUrl.isNotEmpty()) ListRow("只在這個書源搜尋", icon = "search") { Nav.close { Nav.push { SearchView("", s.url) } } }
    ListRow("編輯書源", icon = "edit_outlined") { Nav.close { Nav.push { SourceEditor(now) } } }
    ListRow("編輯 Cookie", icon = "cookie_outlined") { Nav.close { Dialog.prompt("Cookie", CookieStore.get(s.url), hint = "a=1; b=2", empty = true) { CookieStore.replace(s.url, it); Toast.show("已儲存") } } }
    if (s.exploreUrl.isNotEmpty()) SwitchRow("顯示在發現頁", null, "explore_outlined", on = now.enabledExplore) { v -> AppState.editSources(setOf(s.url)) { it.with("enabledExplore", v) } }
    ListRow("複製書源 JSON", icon = "copy") { Nav.close { copyText(Json.pretty(now.raw)); Toast.show("已複製") } }
    ListRow("刪除", icon = "delete_outline", iconColor = cs.error, titleColor = cs.error) { Nav.close { AppState.deleteSources(setOf(s.url)) } }
  }
}

fun importMenu() = Sheet.show {
  Column(Modifier.padding(bottom = 8.dp)) {
    ListRow("本機檔案", "選擇 .json／.txt 書源檔（可多選）", "folder_open_outlined") { Nav.close { AppState.pickSources() } }
    ListRow("網址", "書源訂閱網址或 legado:// 匯入連結", "link") { Nav.close { Dialog.prompt("從網址匯入", hint = "https://… 或 legado://import/…", ok = "下一步") { t -> AppState.scope.launch { AppState.importText(t) } } } }
    ListRow("新建書源", "自己寫規則", "edit_outlined") { Nav.close { Nav.push { SourceEditor() } } }
    ListRow("Aidoku 漫畫源", "安裝 Aidoku 社群書源（.aix）", "extension_outlined") { Nav.close { Nav.push { AidokuSourcesView() } } }
    ListRow("剪貼簿", "已複製的書源 JSON 或網址", "content_paste") {
      Nav.close {
        val t = App.me.getSystemService(ClipboardManager::class.java).primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.coerceToText(App.me)?.toString() ?: ""
        if (t.isBlank()) Toast.show("剪貼簿是空的") else AppState.scope.launch { AppState.importText(t) }
      }
    }
  }
}
/** 匯入前先看清單 */
fun importPreview(l: List<BookSource>, f: () -> Unit) {
  val have = AppState.sources.map { it.url }.toSet()
  val n = l.count { it.url in have }
  Sheet.show(if (l.size > 4) 0.7f else 0.45f) {
    ListRow("${l.size} 個書源", if (n == 0) "全部都是新的" else "其中 $n 個已經有了，會更新成這個版本")
    Line()
    LazyColumn(Modifier.weight(1f)) { itemsIndexed(l) { _, s -> ListRow(s.name, s.group.ifEmpty { s.url }, "hub_outlined", lines = 1, trailing = { Tag(if (s.url in have) "更新" else "新增") }) } }
    Row(Modifier.padding(16.dp), Arrangement.spacedBy(12.dp)) { YDButton("取消", ButtonKind.OUTLINE, Modifier.weight(1f)) { Nav.close() }; YDButton("導入", modifier = Modifier.weight(1f)) { Nav.close(f) } }
  }
}

/** 分類排版：指定欄數的平分整行，其餘（0）依文字寬度接著排。放不下時自動減少欄數 */
@Composable
fun FlowColumns(columns: List<Int>, gap: Dp = 10.dp, modifier: Modifier = Modifier, content: @Composable () -> Unit) = Layout(content, modifier) { ms, c ->
  val full = c.maxWidth
  val g = gap.roundToPx()
  val at = ArrayList<Triple<androidx.compose.ui.layout.Placeable, Int, Int>>()
  var x = 0
  var y = 0
  var h = 0
  ms.forEachIndexed { i, m ->
    val ideal = minOf(m.maxIntrinsicWidth(androidx.compose.ui.unit.Constraints.Infinity), full)
    var n = columns.getOrElse(i) { 0 }
    while (n > 1 && ideal * n + g * (n - 1) > full) n--
    val w = if (n == 0) ideal else (full - g * (n - 1)) / n
    val p = m.measure(androidx.compose.ui.unit.Constraints(w, w))
    if (x > 0 && x + w > full) { x = 0; y += h + g; h = 0 }
    at += Triple(p, x, y)
    x += w + g
    h = maxOf(h, p.height)
  }
  layout(full, y + h) { at.forEach { (p, a, b) -> p.place(a, b) } }
}

// MARK: 登入

fun openLogin(s: BookSource) {
  if (s.loginUi.isBlank() && "function login" !in s.loginUrl && RulePiece.split(s.loginUrl) == null) {
    val u = UrlText.absolute(s.url, AnalyzedUrl.options(s.loginUrl)?.first ?: s.loginUrl)
    AppState.scope.launch { if (Web.await(u, "登入：${s.name}") != null) Toast.show("已保存 Cookie") }
  } else Nav.push { LoginView(s) }
}

private class Field(val name: String, val type: String, val action: String, val basis: Double) {
  val button = type == "button"
  val line = button && action.isEmpty()
  val primary = button && name.has("登[录錄入]|login", true) && "退" !in name
}
/** 依書源的 loginUi 產生表單 */
@Composable
private fun LoginView(s: BookSource) {
  val scope = rememberCoroutineScope()
  fun saved() = KvStore.get("loginInfo_${s.url}")?.let(Json::parse).asMap().mapValues { Json.text(it.value) }
  var form by remember { mutableStateOf(saved()) }
  var busy by remember { mutableStateOf(false) }
  var note by remember { mutableStateOf(false) }
  val fields = remember {
    (Json.lenient(s.loginUi) as? List<*>)?.map { it.asMap() }?.filter { it.isNotEmpty() }?.map { Field(Json.text(it["name"]).trim(), Json.text(it["type"]), Json.text(it["action"]).trim(), (it["style"].asMap()["layout_flexBasisPercent"] as? Number)?.toDouble() ?: 0.0) }?.filter { it.name.isNotEmpty() }
      ?: listOf(Field("帳號", "text", "", 1.0), Field("密碼", "password", "", 1.0))
  }
  val script = remember { RulePiece.split(s.loginUrl)?.filter { it.js }?.joinToString("\n") { it.text } ?: s.loginUrl }
  fun run(a: String) {
    if (busy) return
    KvStore.put("loginInfo_${s.url}", Json.string(form))
    busy = true
    val f = form
    scope.launch {
      try { WebBook(s, ScriptWorker.explore).action(a, prefix = script, result = f) } catch (e: CancellationException) { throw e } catch (e: Exception) { Toast.show(e.say) }
      form = form + saved()
      busy = false
    }
  }
  Page(s.name) {
    ListPage {
      Column(Modifier.padding(16.dp, 8.dp).imePadding(), Arrangement.spacedBy(12.dp)) {
        if (busy) Box(Modifier.fillMaxWidth(), Alignment.Center) { Spinner(24.dp, 2.5.dp) }
        s.str("bookSourceComment").trim().let { c ->
          if (c.isNotEmpty()) Column(Modifier.fillMaxWidth().background(cs.card, RoundedCornerShape(20.dp)).tap { note = !note }.padding(14.dp), Arrangement.spacedBy(10.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) { Icon("info_outline", 18f, cs.accent); T("書源說明", 14f, 700, modifier = Modifier.weight(1f)); Icon(if (note) "expand_less" else "expand_more", 20f) }
            if (note) T(c, 12f, color = cs.soft, lineHeight = 1.6f)
          }
        }
        FlowColumns(fields.map { if (it.line || !it.button) 1 else (1 / (if (it.basis <= 0) 0.5 else it.basis)).toInt().coerceIn(1, 4) }) {
          for (f in fields) {
            if (f.line) Row(Modifier.padding(top = 14.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) { Box(Modifier.weight(1f)) { Line() }; T(f.name.cut("^[=\\-\\s]+|[=\\-\\s]+$"), 12f, color = cs.soft); Box(Modifier.weight(1f)) { Line() } }
            else if (f.button) YDButton(f.name, if (f.primary) ButtonKind.PRIMARY else ButtonKind.NEUTRAL, enabled = !busy) { if (f.action.startsWith("http")) scope.launch { Web.await(f.action, f.name) } else run(f.action) }
            else Labeled(f.name, form[f.name] ?: "", f.type == "password") { form = form + (f.name to it) }
          }
        }
        if (fields.none { it.primary } && "login" in script) YDButton("登入", modifier = Modifier.fillMaxWidth(), height = 50, enabled = !busy) { run("if (typeof login === 'function') { login.apply(this); } else { throw new Error('書源沒有定義 login()'); }") }
        T("帳號只存在這台裝置。", 12f, color = cs.soft.copy(alpha = 0.6f))
      }
    }
  }
}
