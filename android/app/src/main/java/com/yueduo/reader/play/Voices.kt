package com.yueduo.reader.play

import android.content.ClipboardManager
import android.content.Intent
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.unit.dp
import com.yueduo.reader.App
import com.yueduo.reader.AppState
import com.yueduo.reader.core.*
import com.yueduo.reader.ui.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

/** 可以選的一個聲音：圓點、名稱、試聽 */
@Composable
private fun VoiceRow(id: String, title: String, subtitle: String? = null, tag: String? = null, avatar: String? = null, enabled: Boolean = true, before: () -> Unit = {}, trailing: @Composable () -> Unit = {}, pick: (String) -> Unit = VoicePreview::use) {
  AppState.tick
  val on = Voice.current == id
  Row(Modifier.fillMaxWidth().heightIn(min = 60.dp).alpha(if (enabled) 1f else 0.4f).press(enabled) { before(); pick(id) }.padding(start = 18.dp, end = 10.dp), Arrangement.spacedBy(14.dp), Alignment.CenterVertically) {
    if (avatar != null) Box(Modifier.size(38.dp).background(if (on) cs.tint else cs.deep, CircleShape), Alignment.Center) { T(avatar.take(1), 15f, 700, if (on) cs.accent else cs.soft) }
    else Box(Modifier.size(20.dp).border(2.dp, if (on) cs.accent else cs.soft, CircleShape), Alignment.Center) { if (on) Box(Modifier.size(10.dp).background(cs.accent, CircleShape)) }
    Column(Modifier.weight(1f).padding(vertical = 8.dp), Arrangement.spacedBy(3.dp)) {
      Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) { T(title, 15f, 600, lines = 1, modifier = Modifier.weight(1f, false)); if (tag != null) Tag(tag) }
      if (!subtitle.isNullOrEmpty()) T(subtitle, 12f, color = cs.soft, lines = 1)
    }
    if (enabled) IconButton("play_arrow_rounded", "試聽", 22f, cs.soft) { before(); VoicePreview.play(id) }
    if (on && avatar != null) Icon("check", color = cs.accent)
    trailing()
  }
}

/** 聲音選擇面板 */
fun voicePicker() = Sheet.show(0.86f) {
  AppState.tick
  Row(Modifier.padding(20.dp, 0.dp, 16.dp, 6.dp), verticalAlignment = Alignment.CenterVertically) { T("聲音", 20f, 700, modifier = Modifier.weight(1f)); IconButton("close", "關閉", 18f, cs.soft) { Nav.close() } }
  fun pick(id: String) { VoicePreview.use(id); Nav.close() }
  fun go(f: @Composable () -> Unit) = Nav.close { Nav.push(content = f) }
  Column(Modifier.fillMaxSize().background(cs.bg).verticalScroll(rememberScrollState()).padding(bottom = 32.dp)) {
    SectionTitle("雲端")
    GroupCard(*EdgeTts.builtin.map { v -> @Composable { VoiceRow("edge:${v.id}", EdgeTts.styleLabel(v), "雲端 · 免金鑰", "微軟 Edge", v.name, pick = ::pick) } }.toTypedArray())
    if (AzureTts.configured) { SectionTitle("微軟 Azure"); GroupCard(*AzureTts.known.take(6).map { v -> @Composable { VoiceRow("azure:${v.id}", "${v.name}（${v.localeLabel}）", avatar = v.name, pick = ::pick) } }.toTypedArray()) }
    SectionTitle("更多聲音來源")
    val c = Voice.current
    val arrow = @Composable { Icon("chevron_right", color = cs.soft) }
    GroupCard(
      { ListRow("這支手機・系統語音", if (c.isEmpty() || c.startsWith("sys:")) Voice.name(c) else "免下載，直接用系統語音", "phone_iphone_outlined", trailing = arrow) { go { SystemVoices() } } },
      { ListRow("OpenAI 相容", icon = "cloud_outlined", trailing = arrow) { go { CloudVoices(CloudTts.OPENAI) } } },
      { ListRow("小米 MiMo 語音", icon = "auto_awesome_outlined", trailing = arrow) { go { CloudVoices(CloudTts.MIMO) } } },
      { ListRow("Legado 朗讀引擎（httpTTS）", "已匯入 ${HttpTts.sources.size} 個", "settings_voice_outlined", trailing = arrow) { go { HttpVoices() } } })
  }
}

/** 朗讀設定頁 */
@Composable
fun VoicesView() {
  AppState.tick
  DisposableEffect(Unit) { onDispose { VoicePreview.stop() } }
  val cur = Voice.current
  Page("朗讀") {
    ListPage(40.dp) {
      @Composable fun Pic(i: String, accent: Boolean = false) = Box(Modifier.size(36.dp).background(cs.deep, RoundedCornerShape(10.dp)), Alignment.Center) { Icon(i, 20f, if (accent) cs.accent else cs.ink) }
      GroupCard({
        Row(Modifier.fillMaxWidth().press { voicePicker() }.padding(16.dp, 12.dp, 12.dp, 12.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
          Pic("graphic_eq", true)
          Column(Modifier.weight(1f), Arrangement.spacedBy(2.dp)) { T(Voice.name(cur), 15.5f, 700, lines = 1); T(Voice.origin(cur), 12.5f, color = cs.soft, lines = 1) }
          IconButton("play_arrow_rounded", "試聽") { VoicePreview.play(cur) }
          T("換聲音", 13f, color = cs.soft)
          Icon("chevron_right", 18f, cs.soft)
        }
      }, modifier = Modifier.padding(top = 8.dp))
      SectionTitle("聲音來源")
      @Composable fun Source(i: String, t: String, s: String, tag: String? = null, f: () -> Unit) = Row(Modifier.fillMaxWidth().heightIn(min = 62.dp).press(f = f).padding(16.dp, 8.dp), Arrangement.spacedBy(14.dp), Alignment.CenterVertically) {
        Pic(i)
        Column(Modifier.weight(1f), Arrangement.spacedBy(3.dp)) { Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) { T(t, 16f, 600, lines = 1, modifier = Modifier.weight(1f, false)); if (tag != null) Tag(tag) }; T(s, 12f, color = cs.soft, lines = 1) }
        Icon("chevron_right", color = cs.soft)
      }
      GroupCard(
        { Source("public_rounded", "微軟 Edge 語音", "選擇 Edge 聲音", "免金鑰") { cloudList("edge:", EdgeTts.builtin, EdgeTts::voices) } },
        { Source("phone_iphone_outlined", "這支手機・系統語音", "免下載，直接用系統語音", "本機") { Nav.push { SystemVoices() } } },
        { Source("add", "新增聲音來源", "Azure、OpenAI、小米 MiMo、Legado") { Nav.push { MoreVoices() } } })
      SectionTitle("語速")
      GroupCard({
        var x by remember { mutableStateOf<Double?>(null) }
        val v = x ?: (Prefs.num("ttsRate") / 0.5).coerceIn(0.8, 3.0)
        Row(Modifier.height(56.dp).padding(horizontal = 16.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) { T("慢", 13f, color = cs.soft); YDSlider(v, 0.8..3.0, Modifier.weight(1f), 0.1, { x?.let { setRate(it); ReadAloud.applyRate() }; x = null }) { x = it }; T("快", 13f, color = cs.soft); T("%.1f×".format(v), 14.5f, 700, modifier = Modifier.width(42.dp)) }
      })
      SectionTitle("播放與高亮")
      GroupCard(
        { SwitchRow("與背景音樂同時播放", "開啟後聽歌切歌不會打斷朗讀", on = Prefs.bool("ttsMixWithOthers")) { Prefs.set("ttsMixWithOthers", it); ReadAloud.applyMix() } },
        { ListRow("朗讀高亮", icon = "edit_outlined", trailing = { HighlightSummary() }) { highlightSheet() } },
        { ListRow("讀音替換", "唸錯的詞換成正確讀音", "spellcheck", trailing = { Icon("chevron_right", color = cs.soft) }) { Nav.push { Pronunciations() } } })
    }
  }
}

/** 依地區分組的聲音清單；先放內建的，抓到線上清單再換上 */
private fun cloudList(prefix: String, first: List<CloudVoice>, load: suspend () -> List<CloudVoice>) {
  var list by mutableStateOf(first)
  Sheet.show(0.8f) {
    LaunchedEffect(Unit) { try { load().let { if (it.isNotEmpty()) list = it } } catch (e: CancellationException) { throw e } catch (e: Exception) { Log.add("聲音清單：${e.say}") } }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 30.dp)) {
      for ((g, l) in list.groupBy { it.localeLabel }) { item { SectionTitle(g) }; items(l.size) { val v = l[it]; VoiceRow(prefix + v.id, v.name + when (v.female) { true -> "　女聲"; false -> "　男聲"; null -> "" }, v.id) } }
    }
  }
}

@Composable
private fun MoreVoices() {
  AppState.tick
  val arrow = @Composable { Icon("chevron_right", color = cs.soft) }
  Page("新增聲音來源") {
    ListPage(40.dp) {
      val az = AzureTts.configured
      GroupCard(
        { ListRow(if (az) "微軟 Azure（${AzureTts.region}）" else "微軟 Azure 神經語音", if (az) "已設定金鑰・點此更改或清除" else "需自備 Azure 金鑰（免費層每月 50 萬字）", "key_outlined", trailing = arrow) { azureSheet() } },
        if (az) ({ ListRow("選擇 Azure 聲音", icon = "record_voice_over_outlined", trailing = arrow) { cloudList("azure:", AzureTts.known) { AzureTts.voices() } } }) else null,
        { ListRow("OpenAI 相容", "OpenAI、CosyVoice、GPT-SoVITS、SiliconFlow", "cloud_outlined", trailing = arrow) { Nav.push { CloudVoices(CloudTts.OPENAI) } } },
        { ListRow("小米 MiMo 語音", icon = "auto_awesome_outlined", trailing = arrow) { Nav.push { CloudVoices(CloudTts.MIMO) } } },
        { ListRow("Legado 朗讀引擎（httpTTS）", "已匯入 ${HttpTts.sources.size} 個", "settings_voice_outlined", trailing = arrow) { Nav.push { HttpVoices() } } }, modifier = Modifier.padding(top = 8.dp))
    }
  }
}
private fun azureSheet() {
  var key by mutableStateOf(AzureTts.key)
  var region by mutableStateOf(AzureTts.region.ifEmpty { "eastasia" })
  var error by mutableStateOf<String?>(null)
  var busy by mutableStateOf(false)
  Sheet.show {
    val scope = rememberCoroutineScope()
    Column(Modifier.verticalScroll(rememberScrollState()).padding(20.dp, 0.dp, 20.dp, 16.dp), Arrangement.spacedBy(12.dp)) {
      T("Azure 語音服務", 18f, 700)
      T("1. 到 portal.azure.com 註冊（可用免費帳戶）\n2. 建立資源，搜尋「語音服務」（Speech），定價層選「Free F0」\n3. 建好後到「金鑰與端點」，複製「金鑰 1」和「位置／區域」", 13f, color = cs.soft, lineHeight = 1.6f)
      Labeled("金鑰", key, true) { key = it }
      Labeled("區域（例如 eastasia、japaneast）", region) { region = it }
      error?.let { T(it, 13f, color = cs.error) }
      Row {
        if (AzureTts.configured) YDButton("清除", ButtonKind.TEXT) { Prefs.set("azureKey", ""); if (Voice.current.startsWith("azure:")) VoicePreview.use(""); Nav.close() }
        Spacer(Modifier.weight(1f))
        YDButton(if (busy) "測試中…" else "儲存", enabled = !busy && key.isNotBlank() && region.isNotBlank()) {
          busy = true
          error = null
          scope.launch {
            val r = region.trim().lowercase()
            try { AzureTts.voices(key.trim(), r); Prefs.merge(mapOf("azureKey" to key.trim(), "azureRegion" to r)); Nav.close() } catch (e: CancellationException) { throw e } catch (e: Exception) { error = e.say; busy = false }
          }
        }
      }
    }
  }
}

@Composable
private fun SystemVoices() {
  var l by remember { mutableStateOf<List<SystemTts.Info>?>(null) }
  var error by remember { mutableStateOf<String?>(null) }
  LaunchedEffect(Unit) { try { l = SystemTts.voices() } catch (e: CancellationException) { throw e } catch (e: Exception) { error = e.say; l = emptyList() } }
  Page("系統語音") {
    ListPage(40.dp) {
      SectionTitle("這支手機的聲音")
      val v = l
      if (v == null) Box(Modifier.fillMaxWidth().padding(32.dp), Alignment.Center) { Spinner() } else GroupCard({ VoiceRow("", "預設中文聲音") }, *v.map { x -> @Composable { VoiceRow("sys:${x.id}", x.name, x.note, before = { Prefs.set("ttsSysVoiceName_${x.id}", x.name) }) } }.toTypedArray())
      error?.let { T(it, 13f, color = cs.error, modifier = Modifier.padding(22.dp, 12.dp)) }
      Box(Modifier.padding(16.dp)) { YDButton("系統語音設定", ButtonKind.OUTLINE, icon = "open_in_new") { runCatching { App.me.startActivity(Intent("com.android.settings.TTS_SETTINGS").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }.onFailure { Toast.show("請到系統設定搜尋「文字轉語音」") } } }
    }
  }
}

@Composable
private fun HttpVoices() {
  var list by remember { mutableStateOf(HttpTts.sources) }
  fun take(t: String) {
    val l = HttpTts.parse(t)
    if (l.isEmpty()) return Toast.show("沒有認出朗讀引擎（需要 Legado 的 httpTTS JSON）")
    HttpTts.add(l)
    list = HttpTts.sources
    Toast.show("已匯入 ${l.size} 個朗讀引擎")
  }
  fun add() = Sheet.pick(listOf(null to "從剪貼簿匯入", null to "從網址匯入", null to "從檔案匯入")) { i ->
    when (i) {
      0 -> take(App.me.getSystemService(ClipboardManager::class.java).primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.coerceToText(App.me)?.toString() ?: "")
      1 -> Dialog.prompt("從網址匯入", hint = "https://…", ok = "匯入") { u -> AppState.scope.launch { try { val r = Http.data(UrlText.full(u)); if (r.code >= 400) throw AppError("HTTP ${r.code}"); take(Charsets2.decode(r.body)) } catch (e: CancellationException) { throw e } catch (e: Exception) { Toast.show("匯入失敗：${e.say}") } } }
      else -> Files.pick(listOf("*/*")) { l -> l.firstOrNull()?.let { u -> runCatching { take(Charsets2.decode(App.me.contentResolver.openInputStream(u)!!.use { it.readBytes() })) }.onFailure { Toast.show("打不開檔案") } } }
    }
  }
  Page("朗讀引擎", actions = { IconButton("add", "新增") { add() } }) {
    if (list.isEmpty()) EmptyHint("settings_voice_outlined", "還沒有朗讀引擎", "匯入 Legado 格式的朗讀引擎（httpTTS JSON）") { YDButton("匯入", icon = "add") { add() } } else ListPage {
      GroupCard(*list.map { s -> @Composable {
        VoiceRow("http:${s.id}", s.name, s.url.take(60), trailing = {
          IconButton("more_vert", "更多", 20f, cs.soft, width = 36.dp) {
            Sheet.pick((if (s.source.canLogin) listOf(null to "登入／參數設定") else emptyList()) + (null to "刪除")) { i -> if (i == 0 && s.source.canLogin) openLogin(s.source) else { HttpTts.remove(s.id); if (Voice.current == "http:${s.id}") VoicePreview.use(""); list = HttpTts.sources } }
          }
        })
      } }.toTypedArray(), modifier = Modifier.padding(top = 8.dp))
    }
  }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun CloudVoices(s: CloudTts) {
  AppState.tick
  val mimo = s == CloudTts.MIMO
  fun edit(k: String, t: String, hint: String) = Dialog.prompt(t, Prefs.string(k), hint, "儲存", true) { Prefs.set(k, it) }
  Page(if (mimo) "小米 MiMo 語音" else "OpenAI 相容語音") {
    ListPage(40.dp) {
      if (!mimo) { SectionTitle("快速範本"); FlowRow(Modifier.padding(horizontal = 16.dp), Arrangement.spacedBy(8.dp), Arrangement.spacedBy(8.dp)) { for ((n, b, m) in CloudTts.presets) Chip(n) { Prefs.merge(mapOf("openaiTtsBase" to b, "openaiTtsModel" to m)); Toast.show("已套用「$n」範本") } } }
      SectionTitle("連線")
      GroupCard(
        { ListRow("端點", s.base) { edit(s.prefBase, "端點", s.defaultBase) } },
        { ListRow("金鑰", if (s.key.isNotEmpty()) "已設定" else if (mimo) "未設定" else "未設定（自架伺服器可不填）") { edit(s.prefKey, "金鑰", "") } },
        if (mimo) null else ({ ListRow("模型", CloudTts.model) { edit("openaiTtsModel", "模型", CloudTts.MODEL) } }),
        if (mimo) null else ({ ListRow("自訂聲音", CloudTts.own.joinToString("、").ifEmpty { "填伺服器上的聲音名稱，用逗號分隔" }) { edit("openaiTtsCustomVoices", "自訂聲音", "voice1, voice2") } }))
      SectionTitle("聲音")
      GroupCard(*s.voices.map { (id, n) -> @Composable { VoiceRow("${s.id}:$id", n, enabled = s.configured) } }.toTypedArray())
    }
  }
}

// MARK: 讀音替換

@Composable
private fun Pronunciations() {
  AppState.tick
  val l = Pronunciation.rules
  Page("讀音替換", actions = { IconButton("add", "新增") { pronunciation(null) } }) {
    if (l.isEmpty()) EmptyHint("spellcheck", "還沒有讀音替換", "把唸錯的詞換成正確讀音，只影響朗讀，不改正文") else ListPage { GroupCard(*l.mapIndexed { i, (a, b) -> @Composable { ListRow(a, "唸成：" + b.ifEmpty { "（不唸）" }) { pronunciation(i) } } }.toTypedArray(), modifier = Modifier.padding(top = 8.dp)) }
  }
}
private fun pronunciation(i: Int?) {
  val old = i?.let { Pronunciation.rules[it] }
  var a by mutableStateOf(old?.first ?: "")
  var b by mutableStateOf(old?.second ?: "")
  Sheet.show {
    Column(Modifier.padding(20.dp, 0.dp, 20.dp, 16.dp), Arrangement.spacedBy(12.dp)) {
      T(if (i == null) "新增讀音" else "編輯讀音", 18f, 700)
      Labeled("原文，例如：長老", a) { a = it }
      Labeled("唸成，例如：掌老", b) { b = it }
      Row {
        if (old != null) YDButton("刪除", ButtonKind.TEXT) { Pronunciation.save(Pronunciation.rules - old); Nav.close() }
        Spacer(Modifier.weight(1f))
        YDButton("儲存", enabled = a.isNotEmpty()) { Pronunciation.save((if (old == null) Pronunciation.rules else Pronunciation.rules - old) + (a to b)); Nav.close() }
      }
    }
  }
}
