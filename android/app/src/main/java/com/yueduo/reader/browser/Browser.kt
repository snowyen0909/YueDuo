package com.yueduo.reader.browser

import android.annotation.SuppressLint
import android.graphics.Bitmap
import android.net.Uri
import android.webkit.*
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.webkit.ProfileStore
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import com.yueduo.reader.App
import com.yueduo.reader.AppState
import com.yueduo.reader.DeepLink
import com.yueduo.reader.MainActivity
import com.yueduo.reader.core.*
import com.yueduo.reader.reader.openBook
import com.yueduo.reader.ui.*
import kotlinx.coroutines.*
import java.io.File

internal const val DESKTOP = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36"
val browserIncognito get() = Prefs.bool("browserIncognito")
val browserDesktop get() = Prefs.bool("browserDesktop")

/** 用網域第一個字做的圖示，不另外連網抓 */
@Composable
fun Favicon(url: String, size: Dp = 32.dp) {
  val h = WebData.host(url).cut("^(www|m|wap)\\.")
  val k = h.fold(5381L) { a, c -> (a * 33 + c.code) and 0xFFFFFF }
  Box(Modifier.size(size).background(Color.hsl((k % 360).toFloat(), 0.45f, 0.55f), RoundedCornerShape(size * 0.28f)), Alignment.Center) { T(h.take(1).uppercase().ifEmpty { "?" }, size.value * 0.45f, 800, Color.White) }
}

// MARK: 首頁

/** 導覽列的「瀏覽」分頁 */
@Composable fun BrowserTab() = Box(Modifier.fillMaxSize().background(cs.bg).statusBarsPadding().displayCutoutPadding()) { BrowserHome(true) { u -> Nav.push { WebBrowserView(u) } } }

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun BrowserHome(search: Boolean, open: (String) -> Unit) {
  AppState.tick
  val hide = browserIncognito
  var q by remember { mutableStateOf("") }
  val links = WebData.list(WebData.SHORTCUTS)
  ListPage(120.dp) {
    Row(Modifier.padding(22.dp, if (search) 16.dp else 12.dp, 16.dp, 14.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
      Box(Modifier.weight(1f)) { if (search) Row(verticalAlignment = Alignment.CenterVertically) { TabBack(); T("瀏覽", 30f, 700, serif = true, spacing = 1f) } }
      Square(if (hide) "visibility_off" else "visibility_off_outlined", if (hide) "關閉無痕模式" else "無痕模式", hide) { Prefs.set("browserIncognito", !hide); Toast.show(if (hide) "已關閉無痕模式" else "無痕模式：不留紀錄") }
      Square("history", "歷史紀錄") { Nav.push { WebLinksView(WebData.HISTORY, open) } }
      Square("bookmark_border", "收藏") { Nav.push { WebLinksView(WebData.BOOKMARKS, open) } }
    }
    Row(Modifier.padding(horizontal = 16.dp).fillMaxWidth().height(56.dp).background(cs.deep, RoundedCornerShape(18.dp)).padding(start = 16.dp, end = 8.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
      Icon(if (hide) "visibility_off_outlined" else "search", color = cs.soft)
      Box(Modifier.weight(1f)) { Address(q, if (hide) "無痕搜尋或輸入網址" else "搜尋或輸入網址", 16f, change = { q = it }) { val u = WebData.resolve(q); q = ""; if (u.isNotEmpty()) open(u) } }
      Row(Modifier.height(32.dp).clip(RoundedCornerShape(12.dp)).background(cs.card).press { Sheet.pick(WebData.engines.map { null to it.name }, WebData.engines.indexOf(WebData.engine)) { Prefs.set("searchEngine", WebData.engines[it].key) } }.padding(horizontal = 10.dp), Arrangement.spacedBy(2.dp), Alignment.CenterVertically) { T(WebData.engine.name, 12.5f, 600); Icon("expand_more", 16f) }
    }
    SectionTitle("導航")
    BoxWithConstraints(Modifier.padding(horizontal = 12.dp)) {
      val n = maxOf((maxWidth / 78.dp).toInt(), 1)
      Column {
        for (r in (links.indices.toList() + -1).chunked(n)) Row {
          for (i in r) {
            val l = links.getOrNull(i)
            Column(Modifier.weight(1f).clip(RoundedCornerShape(14.dp)).combinedClickable(onLongClick = { if (l != null) menu(links, i) }) { if (l != null) open(l.url) else add() }.padding(vertical = 10.dp), Arrangement.spacedBy(6.dp), Alignment.CenterHorizontally) {
              if (l != null) Favicon(l.url, 46.dp) else Box(Modifier.size(46.dp).border(1.4.dp, cs.line, RoundedCornerShape(13.dp)), Alignment.Center) { Icon("add", color = cs.soft) }
              T(l?.title ?: "新增", 12f, lines = 1)
            }
          }
          repeat(n - r.size) { Spacer(Modifier.weight(1f)) }
        }
      }
    }
  }
}
@Composable
private fun Square(i: String, t: String, on: Boolean = false, f: () -> Unit) {
  val s = RoundedCornerShape(14.dp)
  Box(Modifier.size(46.dp).clip(s).background(if (on) cs.accent else cs.card).border(1.dp, if (on) cs.accent else cs.line, s).press(f = f).semantics { contentDescription = tr(t) }, Alignment.Center) { Icon(i, 23f, if (on) Color.White else cs.ink) }
}
/** 網址列的輸入框 */
@Composable
private fun Address(value: String, hint: String, size: Float, center: Boolean = false, all: Boolean = false, onFocus: (Boolean) -> Unit = {}, change: (String) -> Unit, go: () -> Unit) {
  var v by remember { mutableStateOf(TextFieldValue(value)) }
  var on by remember { mutableStateOf(false) }
  if (v.text != value) v = TextFieldValue(value, if (all && on) TextRange(0, value.length) else TextRange(value.length))
  val focus = LocalFocusManager.current
  BasicTextField(v, { val t = it.text != v.text; v = it; if (t) change(it.text) }, Modifier.fillMaxWidth().onFocusChanged { if (it.isFocused != on) { on = it.isFocused; onFocus(on) } }, singleLine = true, textStyle = textStyle(size).copy(textAlign = if (center) TextAlign.Center else TextAlign.Start), cursorBrush = SolidColor(cs.accent),
    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, imeAction = ImeAction.Go, autoCorrectEnabled = false), keyboardActions = KeyboardActions { go(); focus.clearFocus() },
    decorationBox = { f -> Box(contentAlignment = if (center) Alignment.Center else Alignment.CenterStart) { if (v.text.isEmpty()) T(hint, size, color = cs.soft.copy(alpha = 0.7f), lines = 1); f() } })
}
private fun menu(l: List<WebData.Link>, i: Int) {
  fun set(f: (MutableList<WebData.Link>) -> Unit) = Nav.close { WebData.set(WebData.SHORTCUTS, l.toMutableList().also(f)) }
  fun move(to: Int) = set { it.add(to, it.removeAt(i)) }
  Sheet.show {
    Column(Modifier.padding(bottom = 8.dp)) {
      Row(Modifier.padding(18.dp, 0.dp, 18.dp, 10.dp), Arrangement.spacedBy(14.dp), Alignment.CenterVertically) { Favicon(l[i].url); Column { T(l[i].title, 16f, 600, lines = 1); T(l[i].url, 12f, color = cs.soft, lines = 1) } }
      Line()
      if (i > 0) { ListRow("移到最前面", icon = "first_page") { move(0) }; ListRow("往前移", icon = "chevron_left") { move(i - 1) } }
      if (i < l.size - 1) { ListRow("往後移", icon = "chevron_right") { move(i + 1) }; ListRow("移到最後面", icon = "last_page") { move(l.size - 1) } }
      ListRow("改名稱", icon = "edit_outlined") { Nav.close { Dialog.prompt("改名稱", l[i].title) { t -> WebData.set(WebData.SHORTCUTS, l.toMutableList().also { it[i] = it[i].copy(title = t) }) } } }
      ListRow("刪除", icon = "delete_outline", iconColor = cs.error, titleColor = cs.error) { set { it.removeAt(i) } }
    }
  }
}
private fun add() {
  var n by mutableStateOf("")
  var u by mutableStateOf("")
  Dialog.show("新增導航", listOf(Dialog.Action("取消"), Dialog.Action("新增", true, enabled = { u.isNotBlank() }) { val x = WebData.resolve(u); WebData.addShortcut(n.trim().ifEmpty { WebData.host(x) }, x) })) {
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) { Labeled("名稱", n) { n = it }; Labeled("網址", u) { u = it } }
  }
}

@Composable
private fun WebLinksView(kind: String, open: (String) -> Unit) {
  AppState.tick
  val his = kind == WebData.HISTORY
  val l = WebData.list(kind)
  Page(if (his) "歷史紀錄" else "收藏", actions = { if (his && l.isNotEmpty()) YDButton("清除", ButtonKind.TEXT) { Dialog.confirm("清除所有瀏覽紀錄？", ok = "清除") { WebData.set(kind, emptyList()) } } }) {
    if (l.isEmpty()) EmptyHint(if (his) "history" else "bookmark_border", if (his) "沒有紀錄" else "還沒有收藏") else LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp, 8.dp, 16.dp, 60.dp)) {
      itemsIndexed(l, key = { _, x -> x.url }) { i, x ->
        val r = 20.dp
        Column(Modifier.clip(RoundedCornerShape(if (i == 0) r else 0.dp, if (i == 0) r else 0.dp, if (i == l.size - 1) r else 0.dp, if (i == l.size - 1) r else 0.dp)).background(cs.card)) {
          Row(Modifier.fillMaxWidth().press { Nav.close { open(x.url) } }.height(58.dp).padding(start = 18.dp), Arrangement.spacedBy(14.dp), Alignment.CenterVertically) {
            Favicon(x.url)
            Column(Modifier.weight(1f), Arrangement.spacedBy(2.dp)) { T(x.title.ifEmpty { x.url }, 14.5f, 500, lines = 1); T(WebData.host(x.url), 12f, color = cs.soft, lines = 1) }
            IconButton("close", "刪除", 18f, cs.soft) { WebData.set(kind, l.filter { it != x }) }
          }
          if (i < l.size - 1) Line(64.dp)
        }
      }
    }
  }
}

// MARK: 瀏覽器

private const val PICK = """(function(){if(window.__ydOn)return;window.__ydOn=true;var cur=null;
function sel(e){if(e.id&&!/^\d/.test(e.id))return '#'+CSS.escape(e.id);var s=e.tagName.toLowerCase();
var c=Array.prototype.filter.call(e.classList,function(x){return !/^\d/.test(x);}).slice(0,2);
if(c.length)s+='.'+c.map(function(x){return CSS.escape(x);}).join('.');var p=e.parentElement;
if(document.querySelectorAll(s).length>3&&p&&p!==document.body&&p!==document.documentElement)return sel(p)+' > '+s;return s;}
function off(){if(cur){cur.style.outline=cur.__o||'';cur.style.backgroundColor=cur.__b||'';}}
function mark(e){off();cur=e;e.__o=e.style.outline;e.__b=e.style.backgroundColor;e.style.outline='3px solid rgba(230,40,40,.9)';e.style.backgroundColor='rgba(230,40,40,.15)';
window.NAME.c(sel(e),(e.innerText||'').replace(/\s+/g,' ').slice(0,80));}
window.__ydClick=function(ev){ev.preventDefault();ev.stopPropagation();mark(ev.target);};
window.__ydParent=function(){if(cur&&cur.parentElement&&cur.parentElement!==document.body)mark(cur.parentElement);};
window.__ydClear=function(){off();cur=null;};
window.__ydStop=function(){document.removeEventListener('click',window.__ydClick,true);window.__ydClear();window.__ydOn=false;};
document.addEventListener('click',window.__ydClick,true);})()"""

/** 無痕模式另開一份網頁資料，關掉就清空 */
private object Private {
  private const val NAME = "incognito"
  val able get() = WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)
  @androidx.annotation.RequiresFeature(name = "MULTI_PROFILE", enforcement = "androidx.webkit.WebViewFeature#isFeatureSupported")
  fun use(w: WebView) { ProfileStore.getInstance().getOrCreateProfile(NAME); WebViewCompat.setProfile(w, NAME) }
  @androidx.annotation.RequiresFeature(name = "MULTI_PROFILE", enforcement = "androidx.webkit.WebViewFeature#isFeatureSupported")
  fun clear() { ProfileStore.getInstance().getProfile(NAME)?.let { it.cookieManager.removeAllCookies(null); it.webStorage.deleteAllData() } }
}

class WebTab(private val act: MainActivity) {
  var web by mutableStateOf<WebView?>(null); private set
  var url by mutableStateOf(""); private set
  var title by mutableStateOf(""); private set
  var progress by mutableIntStateOf(100); private set
  var back by mutableStateOf(false); private set
  var forward by mutableStateOf(false); private set
  var blocking by mutableStateOf(false); private set
  var busy by mutableStateOf(false)
  var onPick: (String, String) -> Unit = { _, _ -> }
  private var hidden = false
  /** 這一頁正在播的影片 */
  var video by mutableStateOf<WebVideo.Hit?>(null); private set
  private val ear = "v" + java.util.UUID.randomUUID().toString().take(8)
  /** 正在載入的網頁；背景執行緒會讀 */
  @Volatile private var page = ""

  init { AdBlocker.prepare() }

  @SuppressLint("SetJavaScriptEnabled", "JavascriptInterface")
  private fun build(): WebView {
    drop()
    video = null
    hidden = browserIncognito
    val w = WebView(act)
    if (hidden && Private.able) @SuppressLint("RequiresFeature") Private.use(w)
    Web.setup(w, if (browserDesktop) DESKTOP else Http.userAgent)
    if (hidden) w.settings.cacheMode = WebSettings.LOAD_NO_CACHE
    w.settings.setSupportMultipleWindows(false)
    w.addJavascriptInterface(AdBridge({ page }) { s, t -> act.runOnUiThread { if (blocking) onPick(s, t) } }, AdBridge.name)
    w.addJavascriptInterface(VideoBridge { h -> act.runOnUiThread { if (url.isNotEmpty()) video = h } }, ear)
    val early = WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)
    if (early) @SuppressLint("RequiresFeature") for (s in listOf(AdBridge.script, WebVideo.script(ear))) WebViewCompat.addDocumentStartJavaScript(w, s, setOf("*"))
    w.webChromeClient = object : WebChromeClient() {
      override fun onProgressChanged(v: WebView, p: Int) { progress = p }
      override fun onReceivedTitle(v: WebView, t: String?) { title = t ?: "" }
    }
    w.webViewClient = object : WebViewClient() {
      override fun shouldInterceptRequest(v: WebView, r: WebResourceRequest): WebResourceResponse? { if (r.isForMainFrame) page = r.url.toString(); return AdBlocker.check(r, page) }
      override fun shouldOverrideUrlLoading(v: WebView, r: WebResourceRequest): Boolean {
        if (DeepLink.handles(r.url)) { DeepLink.open(r.url); return true }
        return r.url.scheme?.lowercase() !in setOf("http", "https", "about", "data", "blob")
      }
      override fun onPageStarted(v: WebView, u: String?, i: Bitmap?) { u?.let { page = it; if (it.startsWith("http")) url = it }; video = null; if (!early) { v.evaluateJavascript(AdBridge.script, null); v.evaluateJavascript(WebVideo.script(ear), null) } }
      override fun doUpdateVisitedHistory(v: WebView, u: String?, reload: Boolean) { back = v.canGoBack(); forward = v.canGoForward(); if (u?.startsWith("http") == true && url.isNotEmpty()) url = u }
      // 舊的網頁元件太早放腳本會落在上一頁，這時再放一次（放過就不會重複）
      override fun onPageCommitVisible(v: WebView, u: String?) { applyZoom(); if (!early) { v.evaluateJavascript(AdBridge.script, null); v.evaluateJavascript(WebVideo.script(ear), null) } }
      override fun onPageFinished(v: WebView, u: String?) {
        if (url.isEmpty()) return
        applyZoom()
        if (blocking) js(PICK.replace("NAME", AdBridge.name))
        if (hidden) return
        WebData.visit(v.title ?: "", u ?: url)
        Web.save(u)
      }
      override fun onRenderProcessGone(v: WebView, d: RenderProcessGoneDetail): Boolean { Log.add("網頁的程序被系統收掉了，重新載入"); val u = url; if (v === web) { web = null; v.destroy(); if (u.isNotEmpty()) open(u) }; return true }
    }
    w.setDownloadListener { u, ua, d, mime, _ -> download(u, ua ?: Http.userAgent, d ?: "", mime ?: "") }
    web = w
    return w
  }
  fun open(s: String) {
    val u = WebData.resolve(s)
    if (u.isEmpty()) return
    val w = web?.takeIf { hidden == browserIncognito } ?: build()
    url = UrlText.full(u)
    page = url
    if (!hidden) Web.load(url)
    w.loadUrl(url)
  }
  /** 用網頁樣式縮放，文字會重新排 */
  fun applyZoom() { val z = WebData.zoom(web?.url ?: url); js("(function(){var e=document.documentElement;if(!e)return;if($z===100){if(e.__ydZoom){e.style.zoom='';e.__ydZoom=0;}}else{e.style.zoom='${z / 100.0}';e.__ydZoom=1;}})()") }
  /** 用 App 的播放器開：網頁的先停下，瀏覽器身分和 Cookie 要一樣 */
  fun play(v: WebVideo.Hit) {
    js("window.__ydvStop&&window.__ydvStop()")
    val c = if (hidden) "" else CookieManager.getInstance().getCookie(v.url) ?: ""
    val (b, l) = WebVideo.book(v, url, title.trim(), mapOf("User-Agent" to (web?.settings?.userAgentString ?: Http.userAgent)) + if (c.isEmpty()) emptyMap() else mapOf("Cookie" to c))
    com.yueduo.reader.play.MediaModel.local = b.bookUrl to l
    openBook(b)
  }
  fun home() { if (blocking) block(false); web?.stopLoading(); url = ""; title = "" }
  fun toggleDesktop() { Prefs.set("browserDesktop", !browserDesktop); web?.run { settings.userAgentString = if (browserDesktop) DESKTOP else Http.userAgent; reload() } }
  fun js(s: String) { web?.evaluateJavascript(s, null) }
  suspend fun html(): String = web?.let { with(Web) { it.js("document.documentElement.outerHTML") } } ?: ""
  private fun drop() { web?.let { it.stopLoading(); it.destroy() }; web = null; if (hidden && Private.able) @SuppressLint("RequiresFeature") Private.clear() }
  fun close() = drop()

  // MARK: 遮蔽

  fun applyBlocks() = WebData.blocks(url).let { l -> if (l.isNotEmpty()) js("(function(){var s=document.getElementById('__ydHide');if(!s){s=document.createElement('style');s.id='__ydHide';(document.head||document.documentElement).appendChild(s);}s.textContent=${Json.literal(l.joinToString(",\n") + "{display:none!important}")};})()") }
  fun block(on: Boolean) { blocking = on; js(if (on) PICK.replace("NAME", AdBridge.name) else "window.__ydStop&&window.__ydStop()") }

  // MARK: 下載：書直接匯入書架，其他檔案讓使用者選地方存

  private fun download(u: String, ua: String, disposition: String, mime: String) {
    if (!u.startsWith("http")) return Toast.show("這個檔案不能下載")
    val star = disposition.rx("filename\\*\\s*=\\s*([\\w-]+)?'[^']*'([^;]+)", true)?.let { UrlText.decode(it[2]!!.trim('"', ' '), it[1]) }
    val name = (star ?: UrlText.decode(URLUtil.guessFileName(u, disposition, mime))).replace(Regex("[/\\\\:*?\"<>|\\n]"), "_").takeLast(120)
    val h = mapOf("User-Agent" to ua, "Referer" to url, "Cookie" to (if (hidden) "" else CookieManager.getInstance().getCookie(u) ?: "")).filterValues { it.isNotEmpty() }
    Toast.show("開始下載「$name」")
    AppState.scope.launch {
      val f = File(App.me.cacheDir, "download-${System.nanoTime()}")
      try {
        val c = Http.download(u, h, f) {}
        if (c >= 400) throw AppError("HTTP $c")
        if (LocalBook.extensions.any { name.lowercase().endsWith(".$it") }) { AppState.importFile(f, name); f.delete() } else Files.save(name) { o -> f.inputStream().use { it.copyTo(o) }; f.delete() }
      } catch (e: CancellationException) { throw e } catch (e: Exception) { f.delete(); Toast.show("下載失敗：${e.say}") }
    }
  }
}

private class VideoBridge(private val f: (WebVideo.Hit) -> Unit) {
  @JavascriptInterface fun video(s: String) { val m = Json.parse(s).asMap(); WebVideo.pick(Json.text(m["u"]), m["h"].asList().map { Json.text(it) })?.let { f(WebVideo.Hit(it, Json.text(m["f"]))) } }
}

/** 閱讀瀏覽器：任何小說、漫畫網站都能用閱讀模式讀、加入書架、下載整本；影片用播放器開 */
@Composable
fun WebBrowserView(start: String) {
  AppState.tick
  val act = MainActivity.now ?: return
  val tab = remember { WebTab(act) }
  DisposableEffect(Unit) { onDispose { tab.close() } }
  val scope = rememberCoroutineScope()
  val focus = LocalFocusManager.current
  val layer = LocalLayer.current
  var typing by remember { mutableStateOf(false) }
  var addr by remember { mutableStateOf("") }
  val home = tab.url.isEmpty()
  val shown = WebData.host(tab.url).cut("^www\\.")
  LaunchedEffect(Unit) { if (start.isNotEmpty()) tab.open(start); tab.onPick = { s, t -> picked(tab, s, t) } }
  LaunchedEffect(tab.url) { if (!typing) addr = shown }
  layer?.back = { if (typing) focus.clearFocus() else if (tab.blocking) tab.block(false) else if (!home && tab.back) tab.web?.goBack() else Nav.close() }

  Column(Modifier.fillMaxSize().background(cs.bg).statusBarsPadding().displayCutoutPadding().navigationBarsPadding().imePadding()) {
    Row(Modifier.height(54.dp).padding(4.dp, 6.dp), verticalAlignment = Alignment.CenterVertically) {
      IconButton("close", "關閉") { Nav.close() }
      Row(Modifier.weight(1f).height(42.dp).background(cs.deep, CircleShape).padding(horizontal = 14.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
        Icon(if (browserIncognito) "visibility_off_outlined" else if (tab.url.startsWith("https")) "lock_outline" else "search", 18f, cs.soft)
        Box(Modifier.weight(1f)) { Address(addr, "搜尋或輸入網址", 14.5f, center = !typing && !home, all = true, onFocus = { typing = it; addr = if (it) tab.url else shown }, change = { addr = it }) { tab.open(addr) } }
      }
      if (!home) IconButton(if (tab.progress < 100) "close" else "refresh", if (tab.progress < 100) "停止" else "重新整理") { if (tab.progress < 100) tab.web?.stopLoading() else tab.web?.reload() } else Spacer(Modifier.width(8.dp))
    }
    if (tab.progress < 100 && !home) ThinProgress(tab.progress / 100.0)
    if (tab.blocking) Row(Modifier.fillMaxWidth().height(44.dp).background(cs.error.copy(alpha = 0.12f)).padding(horizontal = 16.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
      Icon("block", 20f, cs.error)
      T("遮蔽模式：點網頁上的廣告區塊", 13.5f, color = cs.error, modifier = Modifier.weight(1f))
      YDButton("完成", ButtonKind.TEXT, height = 36) { tab.block(false) }
    }
    Box(Modifier.weight(1f).fillMaxWidth()) {
      tab.web?.let { w -> key(w) { AndroidView({ w }, Modifier.fillMaxSize()) } }
      if (home) Box(Modifier.fillMaxSize().background(cs.bg).block()) { BrowserHome(false) { tab.open(it) } }
      tab.video?.let { v -> if (!home) Box(Modifier.align(Alignment.BottomEnd).padding(14.dp)) { Row(Modifier.height(44.dp).clip(CircleShape).background(cs.ink).press { tab.play(v) }.padding(horizontal = 16.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) { Icon("play_circle_outline", 18f, cs.bg); T("用播放器開", 14f, 700, cs.bg) } } }
      if (tab.busy) Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.26f)).block(), Alignment.Center) { Spinner() }
    }
    Line()
    val on = !home && !tab.busy
    Row(Modifier.height(54.dp), verticalAlignment = Alignment.CenterVertically) {
      @Composable fun Cell(f: @Composable () -> Unit) = Box(Modifier.weight(1f), Alignment.Center) { f() }
      Cell { IconButton("arrow_back_ios_new", "上一頁", 20f, enabled = !home && tab.back) { tab.web?.goBack() } }
      Cell { IconButton("arrow_forward_ios", "下一頁", 20f, enabled = !home && tab.forward) { tab.web?.goForward() } }
      Row(Modifier.height(38.dp).clip(CircleShape).background(if (on) cs.accent else cs.deep).press(on) { scope.launch { read(tab) } }.padding(horizontal = 16.dp), Arrangement.spacedBy(6.dp), Alignment.CenterVertically) {
        val c = if (on) cs.accent.on else cs.soft
        Icon("chrome_reader_mode_outlined", 18f, c)
        T("閱讀模式", 14f, 600, c, lines = 1)
      }
      Cell { IconButton("library_add_outlined", "加入書架", enabled = on) { scope.launch { shelf(tab) } } }
      Cell { IconButton("more_horiz", "更多") { menu(tab, home) } }
    }
  }
}

// MARK: 閱讀、書架、下載

private suspend fun make(tab: WebTab): Triple<Book, List<Chapter>, Int>? {
  if (tab.busy || tab.url.isEmpty()) return null
  tab.busy = true
  try {
    val u = tab.url
    val h = tab.html()
    var (b, l, i) = withContext(Dispatchers.Default) { WebReader.book(u, h) }
    AppState.books.firstOrNull { it.id == b.id }?.let { old -> b = old.copy(totalChapters = l.size, lastChapter = l.last().title, type = b.type) }
    val n = b
    withContext(Dispatchers.IO) {
      ChapterStore.saveToc(n, l)
      // 這頁已經載好，直接存起來
      if (l[i].url == u) runCatching { if (n.type == 2) WebManga.chapter(l[i], h) else WebReader.chapterText(l[i], h) }.getOrNull()?.let { File(ChapterStore.dir(n), l[i].url.md5 + ".txt").writeSafely(it) }
    }
    return Triple(b, l, i)
  } catch (e: CancellationException) { throw e } catch (e: Exception) { Toast.show("這個網頁讀不出來：${e.say}"); return null } finally { tab.busy = false }
}
private suspend fun read(tab: WebTab) {
  val (b, l, i) = make(tab) ?: return
  if (b.tocUrl == tab.url) return Nav.push { DetailView(b) }
  openBook(b.copy(durChapterIndex = i, durChapterTitle = l[i].title, durChapterPos = 0))
}
private suspend fun shelf(tab: WebTab, quiet: Boolean = false): Pair<Book, List<Chapter>>? {
  val (b, l, i) = make(tab) ?: return null
  if (AppState.books.any { it.id == b.id }) { if (!quiet) Toast.show("《${b.name}》已經在書架上了"); return b to l }
  val n = b.copy(durChapterIndex = i, durChapterTitle = l[i].title, lastReadTime = System.currentTimeMillis())
  AppState.add(n)
  if (!quiet) Toast.show(if (b.tocUrl.isEmpty()) "已加入書架《${b.name}》（沒有目錄，會沿下一${if (b.type == 2) "話" else "章"}讀）" else "已加入書架《${b.name}》，共 ${l.size} 章")
  return n to l
}

private fun menu(tab: WebTab, home: Boolean) {
  val u = tab.url
  val t = tab.title.ifBlank { WebData.host(u) }
  val marked = WebData.marked(u)
  val n = WebData.blocks(u).size
  val desk = browserDesktop
  Sheet.show {
    Column(Modifier.verticalScroll(rememberScrollState()).padding(bottom = 8.dp)) {
      if (!home) {
        if (AdBlocker.on) { val off = WebData.allowsAds(u); ListRow(if (off) "恢復去廣告" else "這個網站不擋廣告", icon = if (off) "visibility_off_outlined" else "verified_user_outlined") { Nav.close { WebData.setAds(u, !off); tab.web?.reload() } } }
        ListRow(if (marked) "取消收藏" else "收藏這個網頁", icon = if (marked) "star" else "star_border") { Nav.close { WebData.toggleMark(t, u); Toast.show(if (marked) "已取消收藏" else "已收藏") } }
        ListRow("加到導航", icon = "add_to_home_screen") { Nav.close { WebData.addShortcut(t, u); Toast.show("已加到瀏覽器首頁的導航") } }
        ListRow("下載整本書", "加入書架並下載所有章節", "download_outlined") { Nav.close { AppState.scope.launch {
          val (b, l) = shelf(tab, true) ?: return@launch
          if (b.tocUrl.isEmpty() || l.size < 2) Toast.show("這個網站找不到目錄頁，沒辦法下載整本") else startDownload(b, l)
        } } }
        ListRow(if (tab.blocking) "結束遮蔽模式" else "點選遮蔽廣告", if (n > 0) "這個網站已遮蔽 $n 個區塊" else null, "block") { Nav.close { tab.block(!tab.blocking) } }
        if (n > 0) ListRow("清除這個網站的遮蔽", icon = "restore") { Nav.close { WebData.setBlocks(u, emptyList()); tab.web?.reload() } }
        ListRow(if (desk) "切換成手機版網頁" else "切換成電腦版網頁", icon = if (desk) "phone_iphone" else "desktop_windows_outlined") { Nav.close { tab.toggleDesktop() } }
        var z by remember { mutableIntStateOf(WebData.zoom(u)) }
        fun zoom(v: Int) { z = v.coerceIn(50, 200); WebData.setZoom(u, z); tab.applyZoom() }
        ListRow("網頁縮放", icon = "text_fields", trailing = { Row(verticalAlignment = Alignment.CenterVertically) { IconButton("remove_circle_outline", "縮小", enabled = z > 50) { zoom(z - 10) }; Box(Modifier.size(56.dp, 40.dp).tap { zoom(Prefs.int("browserZoom")) }, Alignment.Center) { T("$z%", 15f, 600) }; IconButton("add_circle_outline", "放大", enabled = z < 200) { zoom(z + 10) } } })
        ListRow("複製網址", icon = "link") { Nav.close { copyText(u); Toast.show("已複製網址") } }
      }
      ListRow("瀏覽器首頁", icon = "home_outlined") { Nav.close { tab.home() } }
      ListRow("瀏覽器設定", icon = "tune") { Nav.close { Nav.push { BrowserSettings() } } }
    }
  }
}
private fun picked(tab: WebTab, s: String, t: String) = Dialog.show("遮蔽這個區塊？", listOf(
  Dialog.Action("選大一點") { tab.js("window.__ydParent&&window.__ydParent()") }, Dialog.Action("取消") { tab.js("window.__ydClear&&window.__ydClear()") },
  Dialog.Action("遮蔽", true) { WebData.setBlocks(tab.url, WebData.blocks(tab.url).filter { it != s } + s); tab.js("window.__ydClear&&window.__ydClear()"); tab.applyBlocks() }), dismissable = false) {
  Column(verticalArrangement = Arrangement.spacedBy(4.dp)) { T(t.ifEmpty { "（沒有文字的區塊，例如圖片廣告）" }, 14f, lines = 2); T(s, 11f, color = cs.soft, lines = 1) }
}

// MARK: 我的 → 瀏覽器

@Composable private fun Value(s: String) = T(s, 13f, color = cs.soft, lines = 1)

@Composable
fun BrowserSettings() {
  AppState.tick
  LaunchedEffect(Unit) { AdBlocker.prepare() }
  val on = AdBlocker.on
  fun choose(l: List<Pair<String, String>>, k: String, now: String = Prefs.string(k)) = Sheet.pick(l.map { null to it.second }, l.indexOfFirst { it.first == now }) { Prefs.set(k, l[it].first) }
  Page("瀏覽器") {
    ListPage {
      SectionTitle("去廣告")
      GroupCard(
        { SwitchRow("去廣告", on = on) { Prefs.set("adBlock", it); AdBlocker.prepare() } },
        if (on) ({ ListRow("規則清單", trailing = { Value(if (AdBlocker.busy.isEmpty()) "${AdList.all.filter { it.on }.sumOf { it.count }} 條" else "處理中…") }) { Nav.push { AdListsView() } } }) else null,
        if (on) ({ ListRow("自動更新", trailing = { Value(mapOf("off" to "關閉", "wifi" to "僅 Wi-Fi")[Prefs.string("adUpdate")] ?: "都可以") }) { choose(listOf("wifi" to "僅 Wi-Fi", "all" to "Wi-Fi 與行動網路", "off" to "關閉"), "adUpdate") } }) else null,
        if (on) ({ ListRow("不擋的網站", trailing = { Value("${WebData.noAds.size}") }) { Nav.push { AdSitesView(false) } } }) else null,
        { ListRow("手動遮蔽", trailing = { Value("${WebData.blockedHosts.size} 個網站") }) { Nav.push { AdSitesView(true) } } })
      SectionTitle("瀏覽")
      GroupCard(
        { ListRow("搜尋引擎", trailing = { Value(WebData.engine.name) }) { choose(WebData.engines.map { it.key to it.name }, "searchEngine", WebData.engine.key) } },
        { ListRow("網頁版本", trailing = { Value(if (browserDesktop) "電腦版" else "手機版") }) { Sheet.pick(listOf(null to "手機版", null to "電腦版"), if (browserDesktop) 1 else 0) { Prefs.set("browserDesktop", it == 1) } } },
        { ListRow("預設縮放", trailing = { Value("${Prefs.int("browserZoom")}%") }) { val l = listOf(75, 90, 100, 110, 125, 150, 175, 200); Sheet.pick(l.map { null to "$it%" }, l.indexOf(Prefs.int("browserZoom"))) { Prefs.set("browserZoom", l[it]) } } })
      SectionTitle("隱私")
      GroupCard({ ListRow("清除瀏覽紀錄") { Dialog.confirm("清除所有瀏覽紀錄？", ok = "清除") { WebData.set(WebData.HISTORY, emptyList()); Toast.show("已清除瀏覽紀錄") } } })
    }
  }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun AdListsView() {
  AppState.tick
  fun note(l: AdList): String? {
    if (l.id in AdBlocker.busy) return "處理中…"
    AdBlocker.errors[l.id]?.let { return it }
    return listOfNotNull(if (l.count > 0) "${l.count} 條" else null, if (l.time > 0) java.text.SimpleDateFormat("M/d HH:mm", java.util.Locale.US).format(java.util.Date(l.time)) + " 更新" else if (l.id == "auto") "內建" else null).joinToString("・").ifEmpty { null }
  }
  Page("規則清單", actions = { IconButton("refresh", "全部更新", enabled = AdBlocker.busy.isEmpty()) { AdBlocker.update(AdList.all.filter { it.on }.map { it.id }) } }) {
    ListPage {
      GroupCard(*AdList.all.map { l -> @Composable {
        fun set(v: Boolean) { AdList.change(l.id) { it.copy(on = v) }; AdBlocker.prepare() }
        Box(Modifier.combinedClickable(onLongClick = { Sheet.pick(listOf("refresh" to "更新") + if (l.custom) listOf("delete_outline" to "刪除") else emptyList()) { if (it == 0) AdBlocker.update(listOf(l.id)) else AdBlocker.remove(l) } }) { set(!l.on) }) { ListRow(l.name, note(l), trailing = { YDSwitch(l.on, ::set) }) }
      } }.toTypedArray(), { ListRow("加入規則網址", icon = "add") { Dialog.prompt("加入規則網址", hint = "https://", ok = "加入") { u -> try { AdBlocker.update(listOf(AdList.add(u).id)) } catch (e: AppError) { Toast.show(e.say) } } } }, modifier = Modifier.padding(top = 8.dp))
    }
  }
}
/** 不擋的網站、手動遮蔽過的網站 */
@Composable
private fun AdSitesView(manual: Boolean) {
  AppState.tick
  val l = if (manual) WebData.blockedHosts else WebData.noAds.map { it to 0 }
  Page(if (manual) "手動遮蔽" else "不擋的網站") {
    if (l.isEmpty()) EmptyHint("block", "目前沒有") else ListPage {
      GroupCard(*l.map { (h, n) -> @Composable { ListRow(h, if (n > 0) "$n 個區塊" else null, trailing = { IconButton("close", "移除", 18f, cs.soft) { if (manual) WebData.setBlocks("https://$h", emptyList()) else WebData.removeNoAds(h) } }) } }.toTypedArray(), modifier = Modifier.padding(top = 8.dp))
    }
  }
}
