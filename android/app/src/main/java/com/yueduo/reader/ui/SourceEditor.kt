package com.yueduo.reader.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.unit.dp
import com.yueduo.reader.AppState
import com.yueduo.reader.core.*
import kotlinx.coroutines.*

private class F(val k: String, val name: String, val hint: String)
private val tabs = listOf(
  "基本" to listOf(
    F("bookSourceUrl", "書源網址", "必填，用來辨識書源"),
    F("bookSourceName", "書源名稱", "必填"),
    F("bookSourceGroup", "分組", "多個分組用逗號分隔"),
    F("bookSourceComment", "註解", ""),
    F("header", "請求標頭", "JSON，例如 {\"User-Agent\":\"…\"}"),
    F("loginUrl", "登入網址／JS", ""),
    F("loginUi", "登入介面", "JSON 陣列（表單登入）"),
    F("loginCheckJs", "登入檢查 JS", ""),
    F("jsLib", "jsLib", "共用 JS 函式"),
    F("bookUrlPattern", "書籍網址正則", ""),
    F("concurrentRate", "並發率", "例如 1000 或 3/1000"),
    F("coverDecodeJs", "封面解密 JS", "")),
  "搜尋" to listOf(
    F("searchUrl", "搜尋網址", "{{key}} 關鍵字、{{page}} 頁數"),
    F("ruleSearch.checkKeyWord", "校驗關鍵字", ""),
    F("ruleSearch.bookList", "書籍列表", ""),
    F("ruleSearch.name", "書名", ""),
    F("ruleSearch.author", "作者", ""),
    F("ruleSearch.kind", "分類", ""),
    F("ruleSearch.wordCount", "字數", ""),
    F("ruleSearch.lastChapter", "最新章節", ""),
    F("ruleSearch.intro", "簡介", ""),
    F("ruleSearch.coverUrl", "封面", ""),
    F("ruleSearch.bookUrl", "詳情頁網址", "")),
  "發現" to listOf(
    F("exploreUrl", "發現網址", "「名稱::網址」一行一個，或 JSON／@js"),
    F("ruleExplore.bookList", "書籍列表", "留空就沿用搜尋規則"),
    F("ruleExplore.name", "書名", ""),
    F("ruleExplore.author", "作者", ""),
    F("ruleExplore.kind", "分類", ""),
    F("ruleExplore.wordCount", "字數", ""),
    F("ruleExplore.lastChapter", "最新章節", ""),
    F("ruleExplore.intro", "簡介", ""),
    F("ruleExplore.coverUrl", "封面", ""),
    F("ruleExplore.bookUrl", "詳情頁網址", "")),
  "詳情" to listOf(
    F("ruleBookInfo.init", "預處理", ""),
    F("ruleBookInfo.name", "書名", ""),
    F("ruleBookInfo.author", "作者", ""),
    F("ruleBookInfo.kind", "分類", ""),
    F("ruleBookInfo.wordCount", "字數", ""),
    F("ruleBookInfo.lastChapter", "最新章節", ""),
    F("ruleBookInfo.intro", "簡介", ""),
    F("ruleBookInfo.coverUrl", "封面", ""),
    F("ruleBookInfo.tocUrl", "目錄網址", ""),
    F("ruleBookInfo.canReName", "允許修改書名作者", ""),
    F("ruleBookInfo.downloadUrls", "下載網址", "")),
  "目錄" to listOf(
    F("ruleToc.preUpdateJs", "更新前 JS", ""),
    F("ruleToc.chapterList", "章節列表", "前面加 - 代表反轉順序"),
    F("ruleToc.chapterName", "章節名稱", ""),
    F("ruleToc.chapterUrl", "章節網址", ""),
    F("ruleToc.formatJs", "格式化 JS", ""),
    F("ruleToc.isVolume", "是否為卷名", ""),
    F("ruleToc.isVip", "是否 VIP", ""),
    F("ruleToc.isPay", "是否已購買", ""),
    F("ruleToc.updateTime", "更新時間", ""),
    F("ruleToc.nextTocUrl", "目錄下一頁", "")),
  "正文" to listOf(
    F("ruleContent.content", "正文", ""),
    F("ruleContent.title", "章節標題", ""),
    F("ruleContent.nextContentUrl", "正文下一頁", ""),
    F("ruleContent.webJs", "WebView JS", ""),
    F("ruleContent.sourceRegex", "資源正則", ""),
    F("ruleContent.replaceRegex", "替換規則", ""),
    F("ruleContent.imageStyle", "圖片樣式", "FULL／TEXT"),
    F("ruleContent.imageDecode", "圖片解密", ""),
    F("ruleContent.payAction", "購買動作", "")))
private val rules = listOf("ruleSearch", "ruleExplore", "ruleBookInfo", "ruleToc", "ruleContent")
private val types = listOf("文字", "有聲", "圖片／漫畫", "檔案", "影片")
/** 規則可能是 JSON 字串，統一成物件 */
private fun normal(m: Map<String, Any?>) = m.mapValues { (k, v) -> if (k in rules && v is String) (Json.parse(v) as? Map<*, *>) ?: v else v }

/** 書源編輯：欄位與 Legado 3.x 相同；也可以直接改整份 JSON，並實際跑一次搜尋 → 詳情 → 目錄 → 正文 */
@Composable
fun SourceEditor(old: BookSource? = null) {
  var raw by remember { mutableStateOf(normal(old?.raw ?: mapOf("bookSourceUrl" to "", "bookSourceName" to "", "bookSourceType" to 0, "enabled" to true, "enabledExplore" to true))) }
  var tab by remember { mutableIntStateOf(0) }
  var json by remember { mutableStateOf("") }
  var bad by remember { mutableStateOf(false) }
  var dirty by remember { mutableStateOf(false) }
  val last = tabs.size
  fun clean(): Map<String, Any?> = raw.filter { !(it.key in rules && (it.value as? Map<*, *>)?.isEmpty() == true) }
  fun get(k: String): String { val p = k.split('.'); return Json.text(if (p.size == 1) raw[k] else raw[p[0]].asMap()[p[1]]) }
  fun put(k: String, v: Any?) {
    dirty = true
    val p = k.split('.')
    fun set(m: Map<String, Any?>, k: String) = if (v == null || v == "") m - k else m + (k to v)
    raw = if (p.size == 1) set(raw, k) else raw + (p[0] to set(raw[p[0]].asMap(), p[1]))
  }
  /** 從 JSON 分頁套回欄位 */
  fun apply(): Boolean {
    if (tab != last) return true
    val m = Json.parse(json) as? Map<*, *>
    bad = m == null
    if (m != null) raw = normal(m.asMap())
    return m != null
  }
  fun go(i: Int) { if (i == tab || !apply()) return; if (i == last) json = Json.pretty(clean()); tab = i }
  fun leave() { if (dirty) Dialog.confirm("還沒儲存", "要放棄這次的修改嗎？", "放棄") { Nav.close() } else Nav.close() }
  fun save() {
    if (!apply()) return Toast.show("JSON 格式有誤，請先修正")
    val s = BookSource(clean())
    if (s.url.isBlank() || s.name.isBlank()) { Toast.show("書源網址和名稱是必填的"); return go(0) }
    fun write() { AppState.saveSource(s, old?.url); Toast.show("已儲存"); Nav.close() }
    val e = AppState.source(s.url)
    if (e != null && e.url != old?.url) Dialog.confirm("覆蓋現有書源？", "已經有網址相同的書源「${e.name}」。", "覆蓋") { write() } else write()
  }
  LocalLayer.current?.back = ::leave
  Column(Modifier.fillMaxSize().background(cs.bg).statusBarsPadding().displayCutoutPadding().navigationBarsPadding().imePadding()) {
    Row(Modifier.height(56.dp).padding(horizontal = 6.dp), verticalAlignment = Alignment.CenterVertically) {
      IconButton("arrow_back_ios_new", "返回", 20f) { leave() }
      T(if (old == null) "新建書源" else "編輯書源", 20f, 800, modifier = Modifier.weight(1f).padding(start = 4.dp), lines = 1)
      IconButton("bug_report_outlined", "除錯") { if (apply()) { val s = BookSource(clean()); if (s.url.isEmpty()) Toast.show("先填書源網址") else Sheet.show(0.85f) { SourceDebug(s) } } }
      IconButton("copy", "複製 JSON") { if (apply()) { copyText(Json.pretty(clean())); Toast.show("已複製") } }
      YDButton("儲存", height = 38, tap = ::save)
      Spacer(Modifier.width(8.dp))
    }
    Row(Modifier.horizontalScroll(rememberScrollState())) {
      for (i in 0..last) Column(Modifier.width(IntrinsicSize.Max).tap { go(i) }, horizontalAlignment = Alignment.CenterHorizontally) {
        Box(Modifier.height(41.dp).padding(horizontal = 14.dp), Alignment.Center) { T(if (i == last) "JSON" else tabs[i].first, 14f, 700, if (tab == i) cs.accent else cs.soft) }
        Box(Modifier.padding(horizontal = 10.dp).fillMaxWidth().height(3.dp).background(if (tab == i) cs.accent else androidx.compose.ui.graphics.Color.Transparent, CircleShape))
      }
    }
    Line()
    if (tab == last) Column(Modifier.fillMaxSize().padding(12.dp), Arrangement.spacedBy(8.dp)) {
      if (bad) T("格式有誤：最外層要是 { … } 物件", 12f, color = cs.error)
      Box(Modifier.weight(1f).background(cs.card, RoundedCornerShape(14.dp)).verticalScroll(rememberScrollState()).padding(12.dp)) { TextArea(json, "", max = Int.MAX_VALUE, min = 20, size = 12.5f, mono = true) { json = it; dirty = true } }
    } else key(tab) {
      Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(top = 12.dp, bottom = 40.dp), Arrangement.spacedBy(14.dp)) {
        if (tab == 0) {
          val t = ((raw["bookSourceType"] as? Number)?.toInt() ?: 0).coerceIn(0, 4)
          GroupCard({ ListRow("書源類型", trailing = { T(types[t], 14f); Icon("expand_more", 18f) }) { Sheet.pick(types.map { null to it }, t) { put("bookSourceType", it) } } },
            *listOf("enabled" to "啟用", "enabledExplore" to "顯示在發現頁", "enabledCookieJar" to "自動保存 Cookie").map { (k, n) -> @Composable { SwitchRow(n, on = raw[k] as? Boolean ?: (k != "enabledCookieJar")) { put(k, it) } } }.toTypedArray())
        }
        for (f in tabs[tab].second) Column(Modifier.padding(horizontal = 16.dp), Arrangement.spacedBy(6.dp)) {
          Row(Modifier.padding(start = 4.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) { T(f.name, 13.5f, 700); T(f.k.substringAfterLast('.'), 11f, color = cs.soft) }
          Box(Modifier.background(cs.deep, RoundedCornerShape(12.dp)).padding(14.dp, 12.dp)) { TextArea(get(f.k), f.hint, max = 8, size = 13.5f, mono = true) { put(f.k, it) } }
        }
      }
    }
  }
}

@Composable
private fun ColumnScope.SourceDebug(s: BookSource) {
  var key by remember { mutableStateOf("我的") }
  var log by remember { mutableStateOf<List<Pair<String, Boolean>>>(emptyList()) }
  var busy by remember { mutableStateOf(false) }
  val scope = rememberCoroutineScope()
  val board = LocalSoftwareKeyboardController.current
  fun add(t: String, bad: Boolean = false) { log = log + (t to bad) }
  fun brief(t: String, n: Int = 160) = t.sub("\\s+") { " " }.trim().let { if (it.length > n) it.take(n) + "…" else it }
  fun run() {
    if (busy) return
    busy = true
    log = emptyList()
    board?.hide()
    scope.launch {
      val mark = Log.all.size
      try { debugSource(s, key.trim(), ::brief) { withContext(Dispatchers.Main) { add(it) } } } catch (e: CancellationException) { throw e } catch (e: Exception) { add("✗ ${e.say}", true) }
      val l = Log.all
      if (l.size > mark) add("日誌：\n" + l.drop(mark).take(30).joinToString("\n"))
      busy = false
    }
  }
  Row(Modifier.padding(16.dp, 0.dp, 16.dp, 12.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
    Box(Modifier.weight(1f)) { InputBox(key, "關鍵字，或直接貼詳情頁網址", icon = "search", search = true, done = ::run) { key = it } }
    YDButton(if (busy) "測試中" else "開始", height = 46, enabled = !busy, tap = ::run)
  }
  if (log.isEmpty()) Box(Modifier.weight(1f).fillMaxWidth(), Alignment.Center) { if (busy) Spinner() else T("依序測試 搜尋 → 詳情 → 目錄 → 正文", 14f, color = cs.soft) }
  else SelectionContainer(Modifier.weight(1f)) { Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp, 0.dp, 16.dp, 24.dp), Arrangement.spacedBy(8.dp)) { for ((t, bad) in log) T(t, if (t.startsWith("▶")) 13f else 12.5f, if (t.startsWith("▶")) 700 else 400, if (bad) cs.error else null, lineHeight = 1.5f); if (busy) Spinner(18.dp, 2.dp) } }
}
