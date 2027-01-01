package com.yueduo.reader.ui

import android.graphics.BitmapFactory
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.yueduo.reader.App
import com.yueduo.reader.AppState
import com.yueduo.reader.core.*
import com.yueduo.reader.core.Companion as Reading
import kotlinx.coroutines.*

/** 吉祥物「多閱」。[full]：整隻，[size] 是高度；不然是圓形頭像 */
@Composable
fun Duoyue(size: Dp, full: Boolean = false, modifier: Modifier = Modifier) {
  val i = remember(full) { mascot(full) }
  if (full) Image(i, tr("多閱"), modifier.height(size)) else Box(modifier.size(size).clip(CircleShape).background(cs.tint), Alignment.BottomCenter) { Image(i, tr("多閱"), Modifier.fillMaxSize()) }
}
private val mascots = HashMap<Boolean, ImageBitmap>()
private fun mascot(full: Boolean) = mascots.getOrPut(full) { BitmapFactory.decodeStream(App.me.assets.open(if (full) "duoyue.png" else "duoyue_head.png"), null, BitmapFactory.Options().apply { inSampleSize = if (full) 1 else 2 })!!.asImageBitmap() }

class CompanionModel private constructor(s: Reading.Span) {
  class Turn(val user: Boolean, val text: String, val sources: List<Reading.Passage> = emptyList(), failed: Boolean = false) { var failed by mutableStateOf(failed) }
  var span by mutableStateOf(s); private set
  var recent by mutableIntStateOf(10)
  var recap by mutableStateOf(""); private set
  var step by mutableStateOf<Pair<Int, Int>?>(null); private set
  var error by mutableStateOf<String?>(null); private set
  var turns by mutableStateOf<List<Turn>>(emptyList()); private set
  var thinking by mutableStateOf(false); private set
  private var job: Job? = null
  private var talk: Job? = null

  val from get() = if (recent == 0) 0 else maxOf(span.chapter - recent, 0) / 5 * 5
  fun reload() { if (step == null) recap = Reading.saved(span, from) ?: "" }
  fun stop() { job?.cancel(); step = null }
  fun make() {
    if (step != null) return
    val s = span
    val f = from
    error = null
    step = 0 to 1
    job = AppState.scope.launch {
      try { recap = withContext(Dispatchers.Default) { Reading.recap(s, f) { a, b -> AppState.scope.launch { if (step != null) step = a to b } } } } catch (e: CancellationException) { throw e } catch (e: Exception) { error = e.say }
      step = null
    }
  }
  fun ask(x: String) {
    val q = x.trim()
    if (q.isEmpty() || thinking) return
    val old = turns.filter { !it.failed }.map { AIChat.Turn(it.user, it.text) }
    val s = span
    val n = Reading.saved(s, from) ?: recap
    val me = Turn(true, q)
    turns = turns + me
    thinking = true
    talk = AppState.scope.launch {
      try { val a = withContext(Dispatchers.Default) { Reading.ask(q, s, old, n) }; turns = turns + Turn(false, a.text, a.sources) } catch (e: CancellationException) { throw e } catch (e: Exception) {
        // 沒答成的那題不要留在對話裡影響下一題
        me.failed = true
        turns = turns + Turn(false, e.say, failed = true)
      }
      thinking = false
    }
  }
  fun reset() { talk?.cancel(); thinking = false; turns = emptyList() }

  companion object {
    private var last: CompanionModel? = null
    /** 同一本書關掉再開，對話還在 */
    fun of(s: Reading.Span): CompanionModel {
      last?.let { m -> if (m.span.book.id == s.book.id) { if (m.step == null) m.span = s; m.reload(); return m }; m.stop() }
      return CompanionModel(s).also { it.reload(); last = it }
    }
  }
}

fun showCompanion(s: Reading.Span, ask: Boolean = false) { val m = CompanionModel.of(s); Sheet.show(0.9f) { CompanionBody(m, if (ask) 1 else 0) } }

private val hints = listOf("目前出場的人物有誰？", "主角現在想做什麼？", "有哪些伏筆還沒解開？", "剛剛發生了什麼事？")
@Composable
private fun ColumnScope.CompanionBody(m: CompanionModel, start: Int) {
  AppState.tick
  var tab by remember { mutableIntStateOf(start) }
  val ready = AIChat.config != null && Prefs.bool("companionOK")
  Row(Modifier.padding(18.dp, 0.dp, 10.dp, 10.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
    Duoyue(46.dp)
    Column(Modifier.weight(1f)) { T("多閱", 18f, 800); T("只看你讀過的，不劇透", 12f, color = cs.soft) }
    if (ready && tab == 1 && m.turns.isNotEmpty()) IconButton("delete_outline", "清除對話", 20f) { m.reset() }
    if (ready) IconButton("tune", "AI 服務", 20f) { showAIService() }
  }
  if (!ready) return Welcome()
  Segmented(listOf(0 to "前情提要", 1 to "問多閱"), tab, Modifier.padding(18.dp, 0.dp, 18.dp, 10.dp)) { tab = it }
  Line()
  if (tab == 0) Recap(m) else Chat(m)
}
/** 第一次用：說清楚會送什麼出去，按了才開始 */
@Composable
private fun Welcome() = Column(Modifier.verticalScroll(rememberScrollState()).padding(24.dp, 0.dp, 24.dp, 24.dp), Arrangement.spacedBy(16.dp), Alignment.CenterHorizontally) {
  Duoyue(210.dp, true)
  T("好久沒看也不怕忘記", 20f, 700, serif = true)
  T("我會幫你回顧前面的劇情，也能回答你看到這裡的疑問。\n\n讀過的章節文字會送到你自己設定的 AI 服務，費用由那家服務計算。還沒讀到的不會送出。", 14f, color = cs.soft, lineHeight = 1.6f)
  Box(Modifier.clip(RoundedCornerShape(16.dp)).background(cs.deep)) { ListRow("AI 服務", AIChat.config?.label ?: "未設定", "hub_outlined", trailing = { Icon("chevron_right", color = cs.soft) }) { showAIService() } }
  YDButton("開始使用", modifier = Modifier.fillMaxWidth(), enabled = AIChat.config != null) { Prefs.set("companionOK", true) }
}
@Composable
private fun Recap(m: CompanionModel) {
  val s = m.span
  val end = s.chapter + if (s.partial.length > 200) 1 else 0
  fun start() {
    val n = Reading.cost(m.span, m.from)
    if (n > 25) Dialog.confirm("要回顧這麼多章嗎？", "大約要問 AI $n 次，會花比較久，也可能產生費用。整理過的章節下次不用重來。", "開始") { m.make() } else m.make()
  }
  Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(20.dp, 14.dp, 20.dp, 30.dp), Arrangement.spacedBy(14.dp)) {
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) { for ((k, t) in listOf(10 to "最近 10 章", 30 to "最近 30 章", 0 to "從頭")) Chip(t, m.recent == k) { if (m.step == null) { m.recent = k; m.reload() } } }
    val p = m.step
    val mid = Modifier.fillMaxWidth().padding(top = 16.dp)
    if (p != null) Column(mid, Arrangement.spacedBy(12.dp), Alignment.CenterHorizontally) {
      Duoyue(170.dp, true)
      T(tr(if (p.first + 1 >= p.second) "正在寫前情提要" else "正在翻前面的章節") + " ${p.first + 1}/${p.second}", 14f, color = cs.soft)
      ThinProgress(p.first.toDouble() / maxOf(p.second, 1), Modifier.padding(horizontal = 40.dp))
      YDButton("停止", ButtonKind.TEXT, height = 36) { m.stop() }
    } else if (m.recap.isEmpty()) Column(mid, Arrangement.spacedBy(14.dp), Alignment.CenterHorizontally) {
      Duoyue(190.dp, true)
      m.error?.let { T(it, 13.5f, color = cs.error, align = TextAlign.Center) }
      if (end == 0) T("才剛開始看，還沒有前情可以回顧", 14f, color = cs.soft) else {
        T("回顧第 ${m.from + 1}–$end 章，約問 AI ${Reading.cost(s, m.from)} 次", 13f, color = cs.soft)
        YDButton(if (m.error == null) "幫我回顧" else "再試一次", modifier = Modifier.fillMaxWidth()) { start() }
      }
    } else {
      T("第 ${m.from + 1}–$end 章", 12.5f, color = cs.soft)
      SelectionContainer { Column(verticalArrangement = Arrangement.spacedBy(12.dp)) { for (l in m.recap.split('\n').map { it.trim() }.filter { it.isNotEmpty() }) if (l.startsWith("【")) T(l.cut("[【】]"), 16f, 700, cs.accent, Modifier.padding(top = 6.dp)) else T(l, 15.5f, lineHeight = 1.6f) } }
      Row { YDButton("重寫", ButtonKind.TEXT, icon = "refresh", height = 36) { start() }; YDButton("複製", ButtonKind.TEXT, icon = "copy", height = 36) { copyText(m.recap); Toast.show("已複製") } }
    }
  }
}
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Chat(m: CompanionModel) {
  var q by remember { mutableStateOf("") }
  val st = rememberScrollState()
  LaunchedEffect(m.turns.size, m.thinking) { delay(60); st.animateScrollTo(st.maxValue) }
  Column(Modifier.fillMaxSize()) {
    Column(Modifier.weight(1f).verticalScroll(st).padding(18.dp), Arrangement.spacedBy(14.dp)) {
      if (m.turns.isEmpty()) Column(Modifier.fillMaxWidth(), Arrangement.spacedBy(14.dp), Alignment.CenterHorizontally) {
        Duoyue(170.dp, true)
        FlowRow(Modifier, Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally), Arrangement.spacedBy(8.dp)) { for (h in hints) Chip(h) { m.ask(tr(h)) } }
      }
      for (t in m.turns) if (t.user) Box(Modifier.fillMaxWidth().padding(start = 50.dp), Alignment.CenterEnd) { T(t.text, 15.5f, color = cs.bg, modifier = Modifier.background(cs.ink.copy(alpha = if (t.failed) 0.45f else 1f), RoundedCornerShape(18.dp)).padding(14.dp, 10.dp)) }
      else Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Duoyue(34.dp)
        Column(Modifier.weight(1f, false).background(cs.deep, RoundedCornerShape(18.dp)).padding(14.dp, 10.dp), Arrangement.spacedBy(8.dp)) {
          SelectionContainer { T(t.text, 15.5f, color = if (t.failed) cs.error else cs.ink, lineHeight = 1.5f) }
          if (t.sources.isNotEmpty()) FlowRow(Modifier, Arrangement.spacedBy(6.dp), Arrangement.spacedBy(6.dp)) {
            t.sources.forEachIndexed { i, s -> Box(Modifier.height(26.dp).clip(CircleShape).background(cs.card).tap { Dialog.show(s.title, listOf(Dialog.Action("關閉"))) { T(s.text, 15f, lineHeight = 1.6f) } }.padding(horizontal = 9.dp), Alignment.Center) { T("${i + 1} ${s.title}", 12f, color = cs.soft, lines = 1) } }
          }
        }
      }
      if (m.thinking) Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) { Duoyue(34.dp); Spinner(18.dp, 2.dp) }
    }
    Line()
    AskBar(q, "問看到這裡的疑問", m.thinking, null, { q = it }) { m.ask(q); q = "" }
  }
}
/** 底部的輸入列 */
@Composable
internal fun AskBar(q: String, hint: String, busy: Boolean, stop: (() -> Unit)?, change: (String) -> Unit, send: () -> Unit) = Row(Modifier.padding(14.dp, 10.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
  Box(Modifier.weight(1f).background(cs.deep, RoundedCornerShape(20.dp)).padding(14.dp, 10.dp)) { TextArea(q, hint, max = 4, size = 15.5f, change = change) }
  if (busy && stop != null) IconButton("close", "停止", tap = stop) else {
    val on = q.isNotBlank() && !busy
    Box(Modifier.size(40.dp).clip(CircleShape).background(cs.ink.copy(alpha = if (on) 1f else 0.35f)).press(on, f = send).semantics { contentDescription = tr("送出") }, Alignment.Center) { Icon("arrow_upward", 20f, cs.bg) }
  }
}

/** 我的 → 多閱 AI */
@Composable
fun CompanionSettings() {
  AppState.tick
  val on = Prefs.bool("readerCompanion")
  Page("多閱 AI") {
    ListPage {
      Box(Modifier.fillMaxWidth().padding(vertical = 8.dp), Alignment.Center) { Duoyue(150.dp, true, Modifier.alpha(if (on) 1f else 0.4f)) }
      GroupCard({ PrefSwitch("多閱", null, "auto_awesome_outlined", "readerCompanion") },
        if (!on) null else ({ ListRow("AI 推書", icon = "menu_book_outlined", trailing = { Icon("chevron_right", color = cs.soft) }) { Nav.push { AIPickView() } } }),
        if (!on) null else ({ SwitchRow("AI 推書參考我的書架", icon = "auto_stories_outlined", on = Prefs.string("aiPickShelf") == "yes") { Prefs.set("aiPickShelf", if (it) "yes" else "no") } }),
        if (!on) null else ({ val n = Reading.count; ListRow("清除前情提要", icon = "delete_outline", trailing = { T(if (n == 0) "" else "$n", 14f, color = cs.soft) }) { Dialog.confirm("清除所有書的前情提要？", "下次回顧要重新整理，會再用到 AI。", "清除") { Reading.clearAll(); AppState.changed(); Toast.show("已清除") } } }))
      SectionTitle("AI 服務")
      Box(Modifier.padding(horizontal = 16.dp).background(cs.card, RoundedCornerShape(16.dp)).padding(16.dp)) { AIServiceForm() }
    }
  }
}
fun showAIService() = Sheet.show(0.8f) { Column(Modifier.verticalScroll(rememberScrollState()).padding(20.dp, 0.dp, 20.dp, 20.dp), Arrangement.spacedBy(12.dp)) { T("AI 服務", 17f, 700); AIServiceForm() } }

/** 改了就存 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun AIServiceForm() {
  AppState.tick
  val scope = rememberCoroutineScope()
  val l = (Prefs.list("mangaProviders") ?: emptyList<Any?>()).map { it.asMap() }.filter { filled(it["baseUrl"]) != null && filled(it["model"]) != null }
  val sel = Prefs.string("ttsAiProviderId")
  var base by remember { mutableStateOf(Prefs.string("ttsAiBaseUrl")) }
  var secret by remember { mutableStateOf(Prefs.string("ttsAiApiKey")) }
  var model by remember { mutableStateOf(Prefs.string("ttsAiModel")) }
  var hide by remember { mutableStateOf(true) }
  var testing by remember { mutableStateOf(false) }
  var fetching by remember { mutableStateOf(false) }
  fun save() = Prefs.merge(mapOf("ttsAiProviderId" to "_custom", "ttsAiBaseUrl" to base.trim(), "ttsAiApiKey" to secret.trim(), "ttsAiModel" to model.trim()))
  Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
    if (l.isNotEmpty()) FlowRow(Modifier, Arrangement.spacedBy(8.dp), Arrangement.spacedBy(8.dp)) {
      for (x in l) { val id = Json.text(x["id"]); Chip(filled(x["name"]) ?: Json.text(x["model"]), sel == id || sel.isEmpty() && x === l[0] && base.isEmpty()) { Prefs.set("ttsAiProviderId", id) } }
      Chip("自己填", sel == "_custom") { Prefs.set("ttsAiProviderId", "_custom") }
    }
    if (l.isEmpty() || sel == "_custom") {
      FlowRow(Modifier, Arrangement.spacedBy(8.dp), Arrangement.spacedBy(8.dp)) { for (p in AIChat.presets) Chip(p.label, base.startsWith(p.base)) { base = p.base; model = p.model; save() } }
      Labeled("API 網址（Base URL）", base) { base = it; save() }
      Row(verticalAlignment = Alignment.CenterVertically) { Box(Modifier.weight(1f)) { Labeled("API Key（本機 Ollama 可留空）", secret, secure = hide) { secret = it; save() } }; IconButton(if (hide) "visibility_outlined" else "visibility_off_outlined", "顯示", 20f) { hide = !hide } }
      Row(verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.weight(1f)) { Labeled("模型名稱", model) { model = it; save() } }
        if (fetching) Box(Modifier.size(44.dp), Alignment.Center) { Spinner(16.dp, 2.dp) } else IconButton("list_alt_outlined", "取得模型清單", 20f) {
          fetching = true
          scope.launch {
            try { val a = AIChat.models(base, secret.trim()); if (a.isEmpty()) Toast.show("伺服器未回傳模型清單") else Sheet.pick(a.map { null to it }, a.indexOf(model)) { model = a[it]; save() } } catch (e: CancellationException) { throw e } catch (e: Exception) { Toast.show(e.say) }
            fetching = false
          }
        }
      }
    }
    YDButton(if (testing) "測試中…" else "測試連線", ButtonKind.NEUTRAL, Modifier.fillMaxWidth(), "bolt_outlined", enabled = !testing && AIChat.config != null) {
      testing = true
      scope.launch {
        try { Toast.show("連線成功：" + AIChat.send("這是連線測試。", listOf(AIChat.Turn(true, "請只回覆：OK"))).take(30)) } catch (e: CancellationException) { throw e } catch (e: Exception) { Toast.show("連線失敗：${e.say}") }
        testing = false
      }
    }
  }
}

// MARK: AI 推書

object AIPickModel {
  class Round(val ask: String) {
    var text by mutableStateOf("")
    var books by mutableStateOf<List<AIPick.Found>>(emptyList())
    var missing by mutableStateOf<List<String>>(emptyList())
    var busy by mutableStateOf(true)
    var failed by mutableStateOf(false)
  }
  /** 離開再回來，結果還在 */
  var rounds by mutableStateOf<List<Round>>(emptyList()); private set
  private var turns = emptyList<AIChat.Turn>()
  private var job: Job? = null
  val busy get() = rounds.lastOrNull()?.busy == true

  fun ask(x: String) {
    val q = x.trim()
    if (q.isEmpty() || busy) return
    val r = Round(q)
    rounds = rounds + r
    val shelf = AppState.books
    val total = ReadingStats.totals()
    val use = Prefs.string("aiPickShelf") == "yes"
    val all = Discover.usual(AppState.sources.filter { it.enabled && it.searchUrl.isNotBlank() && it.type in setOf(0, 2) }, shelf)
    job = AppState.scope.launch {
      try {
        val taste = withContext(Dispatchers.Default) { Discover.taste(shelf, 0, total) }
        val msg = AIChat.Turn(true, AIPick.ask(q, taste.takeIf { use }))
        val raw = AIChat.send(AIPick.prompt(), turns + msg, 0.8)
        val a = AIPick.parse(raw)
        turns = (turns + msg + AIChat.Turn(false, raw)).takeLast(6)
        r.text = a.text
        val names = shelf.map { SearchRank.title(it.name) }.toSet()
        val have = shelf.map { Discover.key(it) }.toSet()
        val ideas = a.ideas.filter { SearchRank.title(it.name) !in names }
        // AI 給的順序就是推薦順序；先找到的先顯示
        val got = arrayOfNulls<AIPick.Found>(ideas.size)
        val lost = HashSet<Int>()
        val gate = kotlinx.coroutines.sync.Semaphore(5)
        coroutineScope {
          ideas.forEachIndexed { k, i -> launch {
            gate.acquire()
            try {
              val b = withContext(Dispatchers.Default) { AIPick.find(i, all.filter { it.type == i.kind }, k) }
              if (b == null) lost += k else got[k] = AIPick.Found(b, i.why)
              r.books = got.filterNotNull()
              r.missing = lost.sorted().map { ideas[it].name }
            } finally { gate.release() }
          } }
        }
        // 指名的找不到幾本，就照方向搜，再用口味排
        val n = r.books.size
        if (n < 4 && a.words.isNotEmpty()) {
          val src = all.filter { it.type == (ideas.firstOrNull()?.kind ?: 0) }.take(2)
          val old = r.books.map { Discover.key(it.book) }.toSet()
          val best = withContext(Dispatchers.Default) {
            val more = coroutineScope { a.words.take(3).flatMapIndexed { i, w -> src.map { s -> async { try { Discover.limited(12) { Discover.search(s, w, i) } } catch (e: CancellationException) { throw e } catch (_: Exception) { emptyList() } } } }.awaitAll().flatten() }
            Discover.recommend(more.filter { Discover.key(it).let { k -> k !in old && k !in have } }, taste = taste)
          }
          r.books = r.books + best.take(8 - n).map { AIPick.Found(it.book, if (it.why.isEmpty()) "" else "和《${it.why}》同類", true) }
        }
        if (r.books.isEmpty() && r.text.isEmpty()) r.text = "這次沒有想到合適的書，換個說法再問我。"
      } catch (e: CancellationException) { throw e } catch (e: Exception) { r.text = e.say; r.failed = true } finally { r.busy = false }
    }
  }
  fun stop() { job?.cancel(); rounds.lastOrNull()?.busy = false }
  fun clear() { job?.cancel(); rounds = emptyList(); turns = emptyList() }
}
private val wants = listOf("照我的口味推幾本", "想看輕鬆好笑的", "節奏快、主角聰明的", "已完結的長篇", "有沒有類似我最近在看的", "沒看過的冷門好書")

/** 問多閱要看什麼書 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun AIPickView() {
  AppState.tick
  val m = AIPickModel
  var q by remember { mutableStateOf("") }
  Page("AI 推書", actions = { if (m.rounds.isNotEmpty()) IconButton("delete_outline", "清除") { m.clear() }; IconButton("tune", "多閱 AI") { Nav.push { CompanionSettings() } } }) {
    if (AIChat.config == null) Column(Modifier.fillMaxWidth().padding(32.dp, 40.dp), Arrangement.spacedBy(16.dp), Alignment.CenterHorizontally) { Duoyue(220.dp, true); T("先設定 AI 服務，才能幫你找書。", 15f); YDButton("設定 AI 服務") { showAIService() } }
    else if (Prefs.string("aiPickShelf").isEmpty()) Column(Modifier.fillMaxWidth().padding(32.dp, 30.dp), Arrangement.spacedBy(14.dp), Alignment.CenterHorizontally) {
      Duoyue(200.dp, true)
      T("可以參考你的書架嗎？", 18f, 700)
      T("同意的話，會把常看的題材和最多 15 本書名送給你設定的 AI 服務。不同意也能用，只送你打的字。", 13.5f, color = cs.soft, align = TextAlign.Center, lineHeight = 1.6f)
      YDButton("可以參考", modifier = Modifier.fillMaxWidth()) { Prefs.set("aiPickShelf", "yes") }
      YDButton("不要，只送我打的字", ButtonKind.TEXT) { Prefs.set("aiPickShelf", "no") }
    } else {
      val st = rememberScrollState()
      LaunchedEffect(m.rounds.size) { delay(80); if (m.rounds.size > 1) st.animateScrollTo(st.maxValue) }
      Column(Modifier.fillMaxSize().navigationBarsPadding().imePadding()) {
        Column(Modifier.weight(1f).verticalScroll(st).padding(16.dp, 12.dp), Arrangement.spacedBy(16.dp)) {
          if (m.rounds.isEmpty()) Column(Modifier.fillMaxWidth().padding(top = 10.dp), Arrangement.spacedBy(14.dp), Alignment.CenterHorizontally) {
            Duoyue(190.dp, true)
            T("想看什麼樣的書？", 18f, 700)
            FlowRow(Modifier, Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally), Arrangement.spacedBy(8.dp)) { for (h in wants) Chip(h) { m.ask(tr(h)) } }
          }
          for (x in m.rounds) PickRound(x)
        }
        AskBar(q, "想看什麼樣的書", m.busy, m::stop, { q = it }) { m.ask(q); q = "" }
      }
    }
  }
}
@Composable
private fun PickRound(x: AIPickModel.Round) = Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
  Box(Modifier.fillMaxWidth().padding(start = 50.dp), Alignment.CenterEnd) { T(x.ask, 15f, modifier = Modifier.background(cs.tint, RoundedCornerShape(18.dp)).padding(14.dp, 10.dp)) }
  Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
    Duoyue(34.dp)
    Column(Modifier.padding(top = 7.dp), Arrangement.spacedBy(10.dp)) {
      if (x.text.isNotEmpty()) T(x.text, 15f, color = if (x.failed) cs.error else cs.ink, lineHeight = 1.5f)
      if (x.busy) Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) { Spinner(16.dp, 2.dp); T(if (x.text.isEmpty()) "想一想…" else "到書源找書…", 13f, color = cs.soft) }
    }
  }
  if (x.books.isNotEmpty()) Column(Modifier.clip(RoundedCornerShape(20.dp)).background(cs.card)) {
    x.books.forEachIndexed { i, f ->
      if (i > 0) Line(84.dp)
      val b = f.book
      Row(Modifier.fillMaxWidth().press { enter(b) }.padding(16.dp, 12.dp), Arrangement.spacedBy(12.dp)) {
        BookCover(b, 54.dp, anchor = false)
        Column(Modifier.weight(1f), Arrangement.spacedBy(4.dp)) {
          T(b.name, 15.5f, 700, lines = 1)
          T(listOf(b.author, b.originName).filter { it.isNotEmpty() }.joinToString(" · "), 12f, color = cs.soft, lines = 1)
          if (f.loose) Tag("方向相近")
          val t = f.why.ifEmpty { b.intro.take(120).sub("\\s+") { " " } }
          if (t.isNotEmpty()) T(t, 13f, lines = 2)
        }
      }
    }
  }
  if (!x.busy && x.missing.isNotEmpty()) T(tr("你的書源找不到：") + x.missing.joinToString("") { "《$it》" }, 12.5f, color = cs.soft, lineHeight = 1.5f)
}

// MARK: 小說翻譯

@Composable
fun NovelTransForm(changed: () -> Unit = {}) {
  AppState.tick
  fun pick(k: String, v: String) { if (v != Prefs.string(k)) { Prefs.set(k, v); changed() } }
  Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
    Segmented(listOf("only" to "只看譯文", "both" to "原文對照"), Prefs.string("novelTransMode")) { pick("novelTransMode", it) }
    Segmented(listOf("google" to "Google 翻譯", "ai" to "AI 翻譯"), Prefs.string("novelTransEngine")) { pick("novelTransEngine", it) }
    if (Prefs.string("novelTransEngine") == "ai") Row(Modifier.fillMaxWidth().tap { showAIService() }, Arrangement.spacedBy(8.dp)) { val c = AIChat.config; T(c?.label ?: "還沒設定 AI 服務，先用 Google 翻譯", 13.5f, color = if (c == null) cs.error else cs.soft, modifier = Modifier.weight(1f), lines = 1); T("設定", 13.5f, 600, cs.accent) }
    Row(verticalAlignment = Alignment.CenterVertically) { T("先翻好下一章", 15f, modifier = Modifier.weight(1f)); YDSwitch(Prefs.bool("novelTransPreload")) { Prefs.set("novelTransPreload", it) } }
  }
}
/** 我的 → 小說翻譯 */
@Composable
fun NovelTransSettings() = Page("小說翻譯") {
  ListPage { Column(Modifier.padding(16.dp, 8.dp).background(cs.card, RoundedCornerShape(16.dp)).padding(16.dp), Arrangement.spacedBy(12.dp)) { NovelTransForm(); T("看外文小說時，點選單上方的「翻譯」開啟。", 12.5f, color = cs.soft) } }
}
