package com.yueduo.reader.ui

import android.content.ClipboardManager
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.yueduo.reader.App
import com.yueduo.reader.AppState
import com.yueduo.reader.core.*
import kotlinx.coroutines.*

/** 規則檔的匯入來源：檔案、網址、剪貼簿 */
object RuleImport {
  private fun load(f: (String) -> Unit, read: suspend () -> ByteArray) { AppState.scope.launch { try { f(withContext(Dispatchers.IO) { Charsets2.decode(read()) }.trim('\uFEFF')) } catch (e: CancellationException) { throw e } catch (e: Exception) { Toast.show("匯入失敗：${e.say}") } } }
  fun file(f: (String) -> Unit) = Files.pick(listOf("*/*")) { l -> l.firstOrNull()?.let { u -> load(f) { AppState.bytes(u) } } }
  fun url(f: (String) -> Unit) = Dialog.prompt("從網址匯入", hint = "https://…", ok = "匯入") { u -> load(f) { Http.data(UrlText.full(u), headers = mapOf("User-Agent" to Http.userAgent), seconds = 60).also { if (it.code >= 400) throw AppError("HTTP ${it.code}") }.body } }
  fun clip(f: (String) -> Unit) {
    val t = App.me.getSystemService(ClipboardManager::class.java).primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.coerceToText(App.me)?.toString() ?: ""
    if (t.isBlank()) Toast.show("剪貼簿是空的") else f(t)
  }
}

// MARK: 淨化規則

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun ReplaceRulesView() {
  AppState.tick
  var rules by remember { mutableStateOf(ReplaceRules.all) }
  var group by remember { mutableStateOf("") }
  var sel by remember { mutableStateOf<Set<Long>?>(null) }
  LaunchedEffect(Nav.layers.size) { rules = ReplaceRules.all }
  val groups = rules.flatMap { it.groups }.distinct()
  val list = rules.filter { group.isEmpty() || group in it.groups }
  fun save(f: (List<ReplaceRule>) -> List<ReplaceRule>) { ReplaceRules.save(f(ReplaceRules.all)); rules = ReplaceRules.all }
  fun add(t: String) { val n = ReplaceRules.add(t); rules = ReplaceRules.all; Toast.show(if (n > 0) "匯入 $n 條淨化規則" else "匯入失敗：不是淨化規則的 JSON") }
  fun export(l: List<ReplaceRule>) = Files.save("淨化規則.json") { it.write(ReplaceRules.export(l).toByteArray()) }
  val s = sel
  if (s != null) androidx.activity.compose.BackHandler { sel = null }
  Page(if (s == null) "淨化規則" else "已選 ${s.size} 條", actions = {
    if (s != null) {
      IconButton("select_all", "全選") { sel = if (s.size == list.size) emptySet() else list.map { it.id }.toSet() }
      IconButton("delete_outline", "刪除", color = cs.error, enabled = s.isNotEmpty()) { save { l -> l.filter { it.id !in s } }; sel = null }
      IconButton("more_vert", "更多") { Sheet.pick(listOf("啟用", "停用", "匯出成檔案").map { null to it }) { i -> if (i == 2) export(rules.filter { it.id in s }) else save { l -> l.map { if (it.id in s) it.copy(enabled = i == 0) else it } } } }
      IconButton("close", "取消選取") { sel = null }
    } else {
      IconButton("checklist", "多選", enabled = rules.isNotEmpty()) { sel = emptySet() }
      IconButton("more_vert", "更多") {
        Sheet.pick(listOf("file_open_outlined" to "從檔案匯入", "link" to "從網址匯入", "content_paste" to "從剪貼簿匯入", "ios_share" to "匯出成檔案", "copy" to "複製 JSON", "delete_outline" to "刪除所有停用的規則")) { i ->
          when (i) {
            0 -> RuleImport.file(::add)
            1 -> RuleImport.url(::add)
            2 -> RuleImport.clip(::add)
            3 -> export(list)
            4 -> { copyText(ReplaceRules.export(list)); Toast.show("已複製 ${list.size} 條規則的 JSON") }
            else -> save { l -> l.filter { it.enabled } }
          }
        }
      }
    }
  }) {
    Box(Modifier.fillMaxSize()) {
      if (rules.isEmpty()) EmptyHint("cleaning_services_outlined", "還沒有淨化規則", "把正文的廣告、亂碼換掉或刪掉。\n閱讀時長按選字選「淨化」就能新增。") else Column {
        if (groups.isNotEmpty()) ChipRow(Modifier.padding(vertical = 6.dp)) { for (g in listOf("") + groups) Chip(g.ifEmpty { "全部" }, g == group) { group = g } }
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 110.dp)) {
          items(list, key = { it.id }) { r ->
            val scope = when (r.kind) { ReplaceRule.Kind.GLOBAL -> "全局"; ReplaceRule.Kind.SOURCE -> "書源"; else -> r.scopes.joinToString("、") }
            val info = listOf(if (r.isRegex) "正則" else "文本", if (r.title && r.content) "標題與正文" else if (r.title) "標題" else "正文", scope, r.group).filter { it.isNotEmpty() }.joinToString(" · ")
            Row(Modifier.fillMaxWidth().combinedClickable(onLongClick = { if (sel == null) sel = setOf(r.id) }) { val k = sel; if (k == null) Nav.push { RuleEditor(r) } else sel = if (r.id in k) k - r.id else k + r.id }.padding(18.dp, 10.dp), Arrangement.spacedBy(14.dp), Alignment.CenterVertically) {
              if (s != null) Icon(if (r.id in s) "check_box_rounded" else "check_box_outline_blank_rounded", color = if (r.id in s) cs.accent else cs.soft)
              Column(Modifier.weight(1f), Arrangement.spacedBy(3.dp)) { T(r.name.ifEmpty { r.pattern }, 16f, 600, lines = 1); T(info, 12f, color = cs.soft, lines = 1) }
              if (s == null) YDSwitch(r.enabled) { v -> save { l -> l.map { if (it.id == r.id) it.copy(enabled = v) else it } } }
            }
          }
        }
      }
      if (s == null) Fab("add", "新增規則") { Nav.push { RuleEditor() } }
    }
  }
}

@Composable
private fun Card(content: @Composable ColumnScope.() -> Unit) = Column(Modifier.padding(horizontal = 16.dp).fillMaxWidth().background(cs.card, RoundedCornerShape(20.dp)), content = content)

/** 編輯一條淨化規則；從閱讀頁選字進來時帶著書和那一段當預覽 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun RuleEditor(old: ReplaceRule? = null, pattern: String = "", book: Book? = null, sample: String = "", done: (String) -> Unit = {}) {
  var r by remember {
    val p = pattern.replace('\n', ' ').let { if (it.length > 16) it.take(16) + "…" else it }
    mutableStateOf(old ?: ReplaceRule(ReplaceRule.newId(), pattern = pattern, scope = book?.name ?: "", name = if (pattern.isEmpty()) "" else if (book == null) p else "${book.name}－$p"))
  }
  var kind by remember { mutableStateOf(old?.kind ?: if (book == null) ReplaceRule.Kind.GLOBAL else ReplaceRule.Kind.BOOK) }
  var order by remember { mutableStateOf("${r.order}") }
  @Composable fun Name(t: String, must: Boolean, m: Modifier = Modifier) = Row(m) { T(t, 14f); if (must) T("*", 14f, color = cs.error) }
  @Composable fun Field(t: String, v: String, hint: String, must: Boolean = false, max: Int = 1, number: Boolean = false, set: (String) -> Unit) = Row(Modifier.padding(16.dp, 14.dp), verticalAlignment = if (max > 1) Alignment.Top else Alignment.CenterVertically) { Name(t, must, Modifier.width(92.dp)); TextArea(v, hint, Modifier.weight(1f), max, end = max == 1, number = number, change = set) }
  @Composable fun <V> Seg(t: String, l: List<Pair<V, String>>, v: V, must: Boolean = false, set: (V) -> Unit) = Row(Modifier.padding(16.dp, 8.dp, 12.dp, 8.dp), verticalAlignment = Alignment.CenterVertically) { Name(t, must, Modifier.weight(1f)); Segmented(l, v, Modifier.width((l.size * 64).dp), pick = set) }
  fun save() {
    val k = r.copy(scope = if (kind == ReplaceRule.Kind.GLOBAL) "" else r.scope.trim(), name = r.name.trim(), group = r.group.trim(), order = order.trim().toIntOrNull() ?: 0)
    if (k.pattern.isEmpty()) return Toast.show("替換規則不能是空的")
    if (!k.valid) return Toast.show("正則寫法有誤，請檢查")
    if (kind != ReplaceRule.Kind.GLOBAL && k.scope.isEmpty()) return Toast.show(if (kind == ReplaceRule.Kind.BOOK) "請填書籍名稱" else "請選擇書源")
    val n = k.copy(name = k.name.ifEmpty { if (k.pattern.length > 20) k.pattern.take(20) + "…" else k.pattern })
    ReplaceRules.put(n)
    Nav.close { done(n.name) }
  }
  Page(if (old == null) "新增淨化規則" else "編輯淨化規則", actions = { YDButton("儲存", height = 38, tap = ::save) }) {
    ListPage {
      Column(Modifier.imePadding().padding(top = 8.dp), Arrangement.spacedBy(12.dp)) {
        Card {
          Field("規則名稱", r.name, "不填就用替換規則當名稱") { r = r.copy(name = it) }
          Line(16.dp)
          Field("分組", r.group, "可選擇分組") { r = r.copy(group = it) }
          val g = remember { ReplaceRules.groups }
          if (g.isNotEmpty()) FlowRow(Modifier.padding(16.dp, 0.dp, 16.dp, 10.dp), Arrangement.spacedBy(6.dp), Arrangement.spacedBy(6.dp)) { for (x in g) Chip(x, r.group == x) { r = r.copy(group = x) } }
          Line(16.dp)
          Field("排序", order, "0") { order = it }
        }
        Card {
          Seg("規則類型", listOf(false to "文本", true to "正則"), r.isRegex, true) { r = r.copy(isRegex = it) }
          Line(16.dp)
          Field("替換規則", r.pattern, if (r.isRegex) "正規表示式" else "要替換的文字", true, 6) { r = r.copy(pattern = it) }
          if (r.pattern.isNotEmpty() && !r.valid) T("正則寫法有誤", 12.5f, color = cs.error, modifier = Modifier.padding(16.dp, 0.dp, 16.dp, 10.dp))
        }
        Card {
          Seg("替換對象", listOf("all" to "全部", "title" to "標題", "content" to "正文"), if (r.title && r.content) "all" else if (r.title) "title" else "content") { r = r.copy(title = it != "content", content = it != "title") }
          Line(16.dp)
          Field("替換內容", r.replacement, "留空就是刪除", max = 3) { r = r.copy(replacement = it) }
        }
        Card {
          Seg("作用範圍", listOf(ReplaceRule.Kind.BOOK to "書籍", ReplaceRule.Kind.SOURCE to "書源", ReplaceRule.Kind.GLOBAL to "全局"), kind, true) { k ->
            kind = k
            val url = "://" in r.scope
            if (k == ReplaceRule.Kind.BOOK && (url || r.scope.isEmpty())) r = r.copy(scope = book?.name ?: "")
            if (k == ReplaceRule.Kind.SOURCE && !url) r = r.copy(scope = book?.origin?.takeIf { "://" in it } ?: "")
          }
          if (kind == ReplaceRule.Kind.BOOK) { Line(16.dp); Field("書籍名稱", r.scope, "多本用逗號分隔") { r = r.copy(scope = it) } }
          if (kind == ReplaceRule.Kind.SOURCE) {
            Line(16.dp)
            ListRow("書源", side = 16.dp, trailing = { T(if (r.scope.isEmpty()) "選擇書源" else AppState.source(r.scope)?.name ?: r.scope, 14f, color = cs.soft, modifier = Modifier.widthIn(max = 200.dp), lines = 1) }) {
              Sheet.show(0.6f) { LazyColumn { items(AppState.sources) { x -> ListRow(x.name, x.url, lines = 1) { Nav.close { r = r.copy(scope = x.url) } } } } }
            }
          }
        }
        Card { SwitchRow("啟用", side = 16.dp, on = r.enabled) { r = r.copy(enabled = it) } }
        if (sample.isNotEmpty() && r.pattern.isNotEmpty()) Column(Modifier.padding(horizontal = 20.dp), Arrangement.spacedBy(6.dp)) { T("預覽", 14f, 700); T(r.apply(sample), 14f, color = cs.soft, lineHeight = 1.6f) }
      }
    }
  }
}

// MARK: TXT 目錄規則

@Composable
fun TocRulesView() {
  AppState.tick
  var rules by remember { mutableStateOf(TocRules.all) }
  fun put(l: List<TocRule>) { rules = l; TocRules.save(l) }
  fun add(t: String) { val n = TocRules.add(t) ?: return Toast.show("匯入失敗：不是 TXT 目錄規則"); rules = TocRules.all; Toast.show("新增 ${n.first} 條、更新 ${n.second} 條") }
  fun edit(r: TocRule?) = Nav.push { TocRuleEditor(r, { put(rules.filter { it.id != r?.id }) }) { n -> put(if (rules.any { it.id == n.id }) rules.map { if (it.id == n.id) n else it } else rules + n) } }
  Page("TXT 目錄規則", actions = {
    IconButton("add", "新增") { edit(null) }
    IconButton("more_vert", "更多") {
      Sheet.pick(listOf("file_open_outlined" to "從檔案匯入", "link" to "從網址匯入", "content_paste" to "從剪貼簿匯入", "ios_share" to "匯出", "restore" to "恢復預設規則")) { i ->
        when (i) {
          0 -> RuleImport.file(::add)
          1 -> RuleImport.url(::add)
          2 -> RuleImport.clip(::add)
          3 -> Files.save("txtTocRules.json") { it.write(TocRules.export().toByteArray()) }
          else -> Dialog.confirm("恢復預設規則？", "自己新增或修改的規則會被取代。", "恢復") { TocRules.save(null); rules = TocRules.all }
        }
      }
    }
  }) {
    ListPage {
      T("匯入 TXT 時自動用找到最多標題的規則", 12.5f, color = cs.soft, modifier = Modifier.padding(20.dp, 4.dp, 20.dp, 8.dp))
      Reorder(rules, { it.id }, 64.dp, ::put) { r, handle ->
        Row(Modifier.fillMaxSize().press { edit(r) }.padding(start = 6.dp, end = 16.dp), Arrangement.spacedBy(6.dp), Alignment.CenterVertically) {
          handle()
          Column(Modifier.weight(1f), Arrangement.spacedBy(3.dp)) {
            T(r.name.ifEmpty { "（未命名）" }, 16f, 600, lines = 1)
            T(if (r.bySize) "按長度分段" else if (r.valid) r.example.substringBefore('\n') else "正則語法錯誤", 12f, color = if (r.valid) cs.soft else cs.error, lines = 1)
          }
          YDSwitch(r.enabled) { v -> put(rules.map { if (it.id == r.id) it.copy(enabled = v) else it }) }
        }
      }
    }
  }
}

/** 編輯規則；下方用測試文字即時看找到的標題 */
@Composable
private fun TocRuleEditor(old: TocRule?, del: () -> Unit, done: (TocRule) -> Unit) {
  var r by remember { mutableStateOf(old ?: TocRule("", "")) }
  var found by remember { mutableStateOf<List<String>>(emptyList()) }
  LaunchedEffect(r) { delay(200); found = withContext(Dispatchers.Default) { runCatching { r.titles(r.example).map { it.second } }.getOrDefault(emptyList()) } }
  @Composable fun F(label: String, v: String, max: Int = 1, mono: Boolean = false, set: (String) -> Unit) = Column(Modifier.padding(16.dp, 12.dp), Arrangement.spacedBy(5.dp)) { T(label, 12f, color = cs.soft); TextArea(v, "", max = max, mono = mono, change = set) }
  Page("目錄規則", actions = {
    if (old != null) IconButton("delete_outline", "刪除", color = cs.error) { Dialog.confirm("刪除這條規則？", ok = "刪除", danger = true) { Nav.close(del) } }
    YDButton("儲存", height = 38) { if (r.name.isBlank()) Toast.show("請輸入名稱") else if (!r.valid) Toast.show("正則語法錯誤") else Nav.close { done(r) } }
  }) {
    ListPage {
      Column(Modifier.imePadding().padding(top = 8.dp)) {
        GroupCard(
          { F("名稱", r.name) { r = r.copy(name = it) } },
          { F("目錄正則", r.rule, 4, true) { r = r.copy(rule = it) } },
          { F("標題改寫（可選，例如 第$1章）", r.replacement) { r = r.copy(replacement = it) } },
          { F("標題處理 JavaScript（可選，result 是標題）", r.titleJs, 4, true) { r = r.copy(titleJs = it) } },
          { SwitchRow("啟用", on = r.enabled) { r = r.copy(enabled = it) } })
        SectionTitle("測試文字")
        GroupCard({ Box(Modifier.padding(16.dp)) { TextArea(r.example, "貼上幾行內容試試看", max = 8, min = 5) { r = r.copy(example = it) } } }, {
          Column(Modifier.fillMaxWidth().padding(16.dp, 10.dp), Arrangement.spacedBy(6.dp)) {
            if (!r.valid) T("正則語法錯誤", 14f, color = cs.error) else if (r.bySize) T("沒有正則：按長度分段", 14f, color = cs.soft) else if (found.isEmpty()) T("沒有找到標題", 14f, color = cs.soft) else { T("找到 ${found.size} 個標題", 12.5f, color = cs.soft); for (t in found.take(50)) T(t, 14f) }
          }
        })
      }
    }
  }
}
