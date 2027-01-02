package com.yueduo.reader.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.unit.dp
import com.yueduo.reader.AppState
import com.yueduo.reader.browser.Web
import com.yueduo.reader.browser.WebRequest
import com.yueduo.reader.core.*
import com.yueduo.reader.core.SourceCheck.State
import kotlinx.coroutines.*

/** 離開頁面也繼續測 */
object SourceCheckModel {
  var results by mutableStateOf<Map<String, SourceCheck.Result>>(emptyMap()); private set
  var list by mutableStateOf<List<String>>(emptyList()); private set
  var total by mutableIntStateOf(0); private set
  var done by mutableIntStateOf(0); private set
  var busy by mutableStateOf<Set<String>>(emptySet()); private set
  var running by mutableStateOf(false); private set
  private var job: Job? = null
  /** 一條線一次只測一個書源，卡住的不會拖累別人 */
  private val lanes by lazy { Array(6) { ScriptWorker("check$it", true) } }

  fun open(l: List<BookSource>) { results = SourceCheck.all; if (!running) list = l.map { it.url } }
  fun start(urls: List<String>) {
    if (running || urls.isEmpty()) return
    val line = ArrayDeque(urls.mapNotNull(AppState::source))
    total = line.size
    done = 0
    running = true
    job = AppState.scope.launch {
      var offline = false
      try {
        coroutineScope {
          for (i in lanes.indices) launch {
            while (!offline) {
              val s = line.removeFirstOrNull() ?: break
              busy = busy + s.url
              try {
                // 腳本可能卡在同步連線裡停不下來，不等它
                val t = AppState.scope.async(Dispatchers.Default) { runCatching { SourceCheck.run(s, lanes[i]) } }
                val r = try { t.await() } catch (e: CancellationException) { t.cancel(); throw e }
                r.getOrNull()?.let { done++; results = results + (s.url to it); SourceCheck.set(s.url, it); if (it.state == State.OK) DiscoverCache.shared.revive(setOf(s.url)) }
                if (r.exceptionOrNull() is SourceCheck.Offline) offline = true
              } finally { busy = busy - s.url }
              // 腳本還卡著就換一條
              val w = lanes[i]
              val p = AppState.scope.async(Dispatchers.Default) { w.run { true } }
              if (line.isNotEmpty() && withTimeoutOrNull(500) { p.await() } == null) lanes[i] = ScriptWorker("check$i", true)
            }
          }
        }
      } finally {
        busy = emptySet()
        running = false
        SourceCheck.save(AppState.sources.map { it.url }.toSet())
        if (offline) Toast.show("沒有網路，已停止檢測")
      }
    }
  }
  fun stop() { job?.cancel() }
}
private fun name(s: State) = when (s) { State.FAIL -> "失效"; State.VERIFY -> "要驗證"; State.LOGIN -> "要登入"; State.EMPTY -> "沒結果"; State.OK -> "正常" }

@Composable
fun SourceCheckView(sources: List<BookSource>) {
  val m = SourceCheckModel
  remember { m.open(sources) }
  var only by remember { mutableStateOf<State?>(null) }
  val all = AppState.sources.associateBy { it.url }.let { a -> m.list.mapNotNull { a[it] } }
  val bad = all.filter { it.enabled && m.results[it.url]?.state == State.FAIL }
  val shown = all.filter { only == null || m.results[it.url]?.state == only }
  val n = all.mapNotNull { m.results[it.url]?.state }.groupingBy { it }.eachCount()
  val view = LocalView.current
  DisposableEffect(m.running) { view.keepScreenOn = m.running; onDispose { view.keepScreenOn = false } }
  Page("檢測書源", actions = { YDButton(if (m.running) "停止" else "開始", height = 36) { if (m.running) m.stop() else m.start(m.list) }; Spacer(Modifier.width(10.dp)) }) {
    if (m.running) { ThinProgress(m.done.toDouble() / maxOf(m.total, 1), Modifier.padding(horizontal = 16.dp)); Box(Modifier.fillMaxWidth().padding(vertical = 8.dp), Alignment.Center) { T("${m.done}/${m.total}", 12.5f, color = cs.soft) } }
    ChipRow(Modifier.padding(bottom = 8.dp)) { Chip("全部 ${all.size}", only == null) { only = null }; for (s in State.entries) n[s]?.let { k -> Chip("${name(s)} $k", only == s) { only = if (only == s) null else s } } }
    Box(Modifier.fillMaxSize()) {
      LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp, 0.dp, 16.dp, 110.dp)) {
        itemsIndexed(shown, { _, s -> s.url }) { i, s ->
          val r = m.results[s.url]
          val a = if (i == 0) 20.dp else 0.dp
          val b = if (i == shown.size - 1) 20.dp else 0.dp
          Column(Modifier.clip(RoundedCornerShape(a, a, b, b)).background(cs.card)) {
            Row(Modifier.fillMaxWidth().press { menu(s, r) }.padding(18.dp, 11.dp, 16.dp, 11.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
              Column(Modifier.weight(1f), Arrangement.spacedBy(3.dp)) {
                T(s.name.ifEmpty { s.url }, 15.5f, 600, if (s.enabled) cs.ink else cs.soft, lines = 1)
                if (r != null && r.state != State.OK) T(tr(r.stage) + "：" + tr(r.message), 12f, color = cs.soft, lines = 2)
              }
              if (!s.enabled) Tag("已停用")
              if (s.url in m.busy) Spinner(18.dp, 2.dp) else if (r != null) {
                if (r.state == State.OK) T("%.1fs".format(r.ms / 1000.0), 12.5f, color = cs.soft)
                T(name(r.state), 13f, 600, if (r.state == State.FAIL) cs.error else if (r.state == State.OK) cs.accent else cs.ink)
              }
            }
            if (i < shown.size - 1) Line(18.dp)
          }
        }
      }
      if (!m.running && bad.isNotEmpty()) YDButton("停用 ${bad.size} 個失效的書源", modifier = Modifier.align(Alignment.BottomCenter).navigationBarsPadding().padding(20.dp, 16.dp).fillMaxWidth(), height = 50) { AppState.editSources(bad.map { it.url }.toSet()) { it.with("enabled", false) }; Toast.show("已停用 ${bad.size} 個書源") }
    }
  }
}
private fun menu(s: BookSource, r: SourceCheck.Result?) = Sheet.show {
  Column(Modifier.padding(bottom = 8.dp)) {
    ListRow(s.name, if (r == null) s.url else if (r.state == State.OK) "正常" else tr(r.stage) + "：" + tr(r.message), lines = 6)
    Line()
    if (!SourceCheckModel.running) ListRow("重新檢測", icon = "refresh") { Nav.close { SourceCheckModel.start(listOf(s.url)) } }
    if (s.canLogin) ListRow("登入", icon = "login") { Nav.close { openLogin(s) } }
    if (r?.state == State.VERIFY && s.url.startsWith("http")) ListRow("開網頁驗證", icon = "verified_user_outlined") { Nav.close { AppState.scope.launch { if (Web.challenge(s.url.substringBefore("#"), Http.userAgent)) SourceCheckModel.start(listOf(s.url)) } } }
    ListRow("編輯與除錯", icon = "edit_outlined") { Nav.close { Nav.push { SourceEditor(AppState.source(s.url) ?: s) } } }
    ListRow(if (s.enabled) "停用" else "啟用", icon = if (s.enabled) "visibility_off_outlined" else "visibility_outlined") { Nav.close { AppState.editSources(setOf(s.url)) { it.with("enabled", !s.enabled) } } }
    ListRow("刪除", icon = "delete_outline", iconColor = cs.error, titleColor = cs.error) { Nav.close { AppState.deleteSources(setOf(s.url)) } }
  }
}
