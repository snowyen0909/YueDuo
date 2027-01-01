package com.yueduo.reader.browser

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Bitmap
import android.net.Uri
import android.view.View
import android.view.ViewGroup
import android.webkit.*
import android.widget.FrameLayout
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import com.yueduo.reader.AppState
import com.yueduo.reader.DeepLink
import com.yueduo.reader.MainActivity
import com.yueduo.reader.core.*
import com.yueduo.reader.ui.*
import kotlinx.coroutines.*
import java.io.ByteArrayInputStream
import kotlin.coroutines.resume

/** 要使用者在網頁裡完成某件事：登入、驗證、書源開的網頁 */
class WebRequest(val url: String, val title: String, val html: String? = null, val userAgent: String = Http.userAgent, /** 真人驗證：過了就自動關 */ val challenge: Boolean = false, /** 按完成時要從網頁取回什麼 */ val script: String = "document.documentElement.outerHTML", /** 網頁導向這個開頭的網址就算完成，回傳那個網址 */ val scheme: String? = null, private var done: ((String?) -> Unit)? = null) {
  val waits get() = done != null
  /** 只會回覆一次；沒按完成就關掉算取消 */
  fun finish(s: String?) { val d = done; done = null; d?.invoke(s) }
}

object Web {
  fun open(r: WebRequest) = Nav.push(onGone = { r.finish(null) }) { WebPage(r) }
  /** 開網頁等使用者完成，回傳頁面內容；取消回傳 null */
  suspend fun await(url: String, title: String, html: String? = null, ua: String = Http.userAgent, challenge: Boolean = false, script: String = "document.documentElement.outerHTML", scheme: String? = null): String? = withContext(Dispatchers.Main) {
    suspendCancellableCoroutine { c -> open(WebRequest(url, title, html, ua, challenge, script, scheme) { if (c.isActive) c.resume(it) }) }
  }
  private val gates = HashMap<String, Deferred<Boolean>>()
  /** 同一個網站同時只開一個驗證頁，其他請求等它的結果 */
  suspend fun challenge(url: String, ua: String): Boolean = withContext(Dispatchers.Main) {
    val k = CookieStore.domain(url)
    (gates[k] ?: AppState.scope.async { (await(url, "請完成網站的驗證", challenge = true) != null).also { if (it) { VerifiedHosts.set(url, Http.userAgent); PageFetch.settle(url) } } }.also { g -> gates[k] = g; g.invokeOnCompletion { gates.remove(k) } }).await()
  }

  /** 網頁裡的 Cookie 收回來給書源用 */
  fun save(url: String?) { if (url?.startsWith("http") == true) CookieManager.getInstance().getCookie(url)?.takeIf { it.isNotBlank() }?.let { CookieStore.set(url, it) } }
  /** 網站防護自己發的 Cookie：只能用網頁元件自己拿到的，塞舊的進去會讓驗證一直重來 */
  private fun guard(k: String) = k.startsWith("cf_") || k.startsWith("__cf") || k == "_cfuvid" || k.startsWith("__ddg")
  /** 舊版塞進網頁的防護 Cookie（只綁單一主機的那份）清掉，網站自己給的不受影響 */
  fun unguard(url: String) { val m = CookieManager.getInstance(); CookieStore.parse(m.getCookie(url) ?: "").keys.filter(::guard).forEach { m.setCookie(url, "$it=; Max-Age=0; path=/") } }
  /** 書源登入過的 Cookie 帶進網頁 */
  fun load(url: String) { if (url.startsWith("http")) CookieStore.parse(CookieStore.get(url)).filterKeys { !guard(it) }.forEach { (k, v) -> CookieManager.getInstance().setCookie(url, "$k=$v; path=/") } }

  @SuppressLint("SetJavaScriptEnabled")
  fun make(c: Context, ua: String?): WebView = WebView(c).also { setup(it, ua) }
  @SuppressLint("SetJavaScriptEnabled")
  fun setup(w: WebView, ua: String?) = w.run {
    settings.run {
      javaScriptEnabled = true
      domStorageEnabled = true
      useWideViewPort = true
      loadWithOverviewMode = true
      builtInZoomControls = true
      displayZoomControls = false
      mixedContentMode = WebSettings.MIXED_CONTENT_COMPATIBILITY_MODE
      allowFileAccess = false
      allowContentAccess = false
      // 和原本的一樣就不要動：指定過識別的網頁，會少送瀏覽器版本資訊，驗證頁就一直轉
      if (ua != null && ua != userAgentString) userAgentString = ua
    }
    CookieManager.getInstance().setAcceptThirdPartyCookies(this, true)
    // 沒指定的話網頁會以為畫面高度是 0，用整個畫面排版的網站就一片白
    if (layoutParams == null) layoutParams = android.view.ViewGroup.LayoutParams(-1, -1)
    Unit
  }
  suspend fun WebView.js(code: String): String? = suspendCancellableCoroutine { c -> evaluateJavascript(code) { r -> if (c.isActive) c.resume(Json.parse(r ?: "null")?.let { Json.text(it) }) } }

  /** 影音不會出現在網頁的資源清單裡，所以在它們拿到網址的地方記下來；也不讓網頁自己出聲 */
  private const val SNIFF = """(function(){if(window.__yd)return;window.__yd=[];function tell(u){try{if(u)window.__yd.push(new URL(String(u),location.href).href);}catch(e){}}
var M=HTMLMediaElement.prototype,d=Object.getOwnPropertyDescriptor(M,'src');if(d&&d.set)Object.defineProperty(M,'src',{configurable:true,enumerable:true,get:d.get,set:function(v){tell(v);d.set.call(this,v);}});
M.play=function(){tell(this.currentSrc||this.src);return Promise.resolve();};})();"""

  /** 背景載入需要跑網頁 JS 的頁面（網址選項 webView）；給了 [regex] 就等網頁要抓的那個網址出現 */
  @SuppressLint("SetJavaScriptEnabled")
  suspend fun hidden(html: String?, url: String, headers: Map<String, String>, js: String?, regex: String?): String? = withContext(Dispatchers.Main) {
    val act = MainActivity.now ?: return@withContext null
    val rx = regex?.let { Rx.make(it) }
    var hit: String? = null
    var loaded = false
    fun check(u: String) { if (hit == null && rx != null && u.startsWith("http") && rx.find(u)?.value?.isNotEmpty() == true) hit = u }
    val web = make(act, headers.entries.firstOrNull { it.key.equals("user-agent", true) }?.value ?: Http.userAgent)
    web.webViewClient = object : WebViewClient() {
      override fun shouldInterceptRequest(v: WebView, r: WebResourceRequest): WebResourceResponse? { check(r.url.toString()); return null }
      override fun shouldOverrideUrlLoading(v: WebView, r: WebResourceRequest) = r.url.scheme !in setOf("http", "https", "about", "data", "blob")
      override fun onPageStarted(v: WebView, u: String?, i: Bitmap?) { if (rx != null) v.evaluateJavascript(SNIFF, null) }
      override fun onPageFinished(v: WebView, u: String?) { loaded = true }
    }
    // 沒掛在畫面上的網頁，計時器會被系統放慢
    val box = act.window.decorView as ViewGroup
    web.alpha = 0f
    web.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
    box.addView(web, 0, FrameLayout.LayoutParams(1080, 1920))
    try {
      if (html != null) web.loadDataWithBaseURL(url, html, "text/html", "utf-8", null) else {
        load(url)
        web.loadUrl(UrlText.full(url), headers.filterKeys { !it.equals("user-agent", true) && !it.equals("cookie", true) })
      }
      val t0 = System.currentTimeMillis()
      var done = 0L
      var ran = false
      while (hit == null && System.currentTimeMillis() - t0 < 28_000) {
        delay(120)
        if (!loaded) continue
        if (done == 0L) done = System.currentTimeMillis()
        val w = System.currentTimeMillis() - done
        if (rx == null) { if (w > 800) break else continue }
        // 有些播放器要書源的腳本去按
        if (!ran && w > 800 && js != null) { ran = true; web.js(js) }
        (Json.parse(web.js("JSON.stringify(window.__yd||[])") ?: "[]") as? List<*>)?.forEach { check(Json.text(it)) }
        if (w > 14_000) break
      }
      if (html == null) save(url)
      hit?.let { return@withContext it }
      if (rx != null) Log.add("網頁裡沒有等到符合的資源：${url.take(160)}")
      web.js(js ?: "document.documentElement.outerHTML")
    } finally { web.stopLoading(); box.removeView(web); web.destroy() }
  }
}

/** 第一位：載入完成；第二位：還是驗證頁 */
private const val CHECK = """(function(){var t=document.title||'';
var c=location.protocol=='about:'||!!document.querySelector('#challenge-error-title,#challenge-error-text,#challenge-stage,#challenge-running,#cf-challenge-running,form#challenge-form,#turnstile-wrapper')
||/Just a moment|Attention Required|請稍候|请稍候|DDoS-Guard|Checking your browser/i.test(t);
return (document.readyState=='complete'?'1':'0')+(c?'1':'0');})()"""

@Composable
private fun WebPage(r: WebRequest) {
  val ctx = LocalContext.current
  var progress by remember { mutableIntStateOf(0) }
  var title by remember { mutableStateOf("") }
  var host by remember { mutableStateOf("") }
  val scope = rememberCoroutineScope()
  val layer = LocalLayer.current
  val web = remember {
    // 驗證頁完全照手機網頁元件原本的識別，並記下來給之後的連線用
    (if (r.challenge) Web.make(ctx, null).also { Http.userAgent = it.settings.userAgentString } else Web.make(ctx, r.userAgent)).apply {
      webChromeClient = object : WebChromeClient() {
        override fun onProgressChanged(v: WebView, p: Int) { progress = p }
        override fun onReceivedTitle(v: WebView, t: String?) { title = t ?: ""; if (r.challenge) Log.add("驗證頁：標題 ${title.take(40)}") }
        override fun onConsoleMessage(m: ConsoleMessage): Boolean { if (r.challenge && m.messageLevel() == ConsoleMessage.MessageLevel.ERROR) Log.add("驗證頁：${m.message().take(160)}"); return true }
      }
      webViewClient = object : WebViewClient() {
        override fun shouldOverrideUrlLoading(v: WebView, q: WebResourceRequest): Boolean {
          val u = q.url
          if (r.scheme != null && u.scheme.equals(r.scheme, true)) { r.finish(u.toString()); Nav.close(); return true }
          if (DeepLink.handles(u)) { Nav.close { DeepLink.open(u) }; return true }
          return u.scheme !in setOf("http", "https", "about", "data", "blob")
        }
        override fun onPageStarted(v: WebView, u: String?, i: Bitmap?) { host = u?.let { Uri.parse(it).host } ?: ""; if (r.challenge) Log.add("驗證頁：開始載入 $host，畫面 ${v.width}×${v.height}") }
        override fun onReceivedHttpError(v: WebView, q: WebResourceRequest, e: WebResourceResponse) { if (r.challenge) Log.add("驗證頁：HTTP ${e.statusCode} ${q.url.host}${q.url.path?.take(60)}") }
        override fun onReceivedError(v: WebView, q: WebResourceRequest, e: WebResourceError) { if (r.challenge) Log.add("驗證頁：連不上 ${q.url.host}（${e.description}）") }
        override fun onPageFinished(v: WebView, u: String?) { Web.save(u); Web.save(r.url) }
      }
      if (r.html != null) loadDataWithBaseURL(r.url.takeIf { it.startsWith("http") }, r.html, "text/html", "utf-8", null) else { if (r.challenge) Web.unguard(r.url); Web.load(r.url); if (!r.challenge) loadUrl(UrlText.full(r.url)) }
    }
  }
  DisposableEffect(Unit) { onDispose { web.stopLoading(); web.destroy() } }
  suspend fun done() {
    Web.save(r.url); Web.save(web.url)
    val h = with(Web) { web.js(r.script) }
    r.finish(h ?: "")
    Nav.close()
  }
  if (r.challenge && r.html == null) LaunchedEffect(Unit) {
    // 等頁面滑進來、有了大小才載入；不然驗證程式會看到一個 0×0、看不見的瀏覽器
    while (web.width == 0 || (layer?.shown?.value ?: 1f) < 1f) delay(16)
    web.requestFocus()
    web.loadUrl(UrlText.full(r.url))
  }
  if (r.challenge) LaunchedEffect(Unit) { while (true) { delay(1000); if (with(Web) { web.js(CHECK) } == "10") { done(); break } } }
  layer?.back = { if (web.canGoBack()) web.goBack() else Nav.close() }
  Column(Modifier.fillMaxSize().background(cs.bg).statusBarsPadding().navigationBarsPadding().imePadding()) {
    Row(Modifier.height(54.dp).padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
      IconButton("close", "關閉") { Nav.close() }
      Column(Modifier.weight(1f)) { T(r.title.ifEmpty { title.ifEmpty { "瀏覽器" } }, 16f, 700, lines = 1); if (host.isNotEmpty()) T(host, 11f, color = cs.soft, lines = 1) }
      IconButton("refresh", "重新整理") { web.reload() }
      if (r.waits && !r.challenge && r.scheme == null) { YDButton("完成", icon = "check", height = 38) { scope.launch { done() } }; Spacer(Modifier.width(6.dp)) }
    }
    if (progress < 100) ThinProgress(progress / 100.0) else Line()
    if (r.challenge) Row(Modifier.fillMaxWidth().background(cs.tint).padding(16.dp, 10.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) { Icon("verified_user_outlined", 18f); T("完成網站的真人驗證後會自動關閉", 13f) }
    AndroidView({ web }, Modifier.fillMaxSize())
  }
}

/** 書源要使用者輸入圖片驗證碼 */
suspend fun askCaptcha(image: String): String? = withContext(Dispatchers.Main) {
  suspendCancellableCoroutine { c ->
    val v = mutableStateOf("")
    var sent = false
    Dialog.show("驗證碼", listOf(Dialog.Action("取消"), Dialog.Action("送出", true, enabled = { v.value.isNotBlank() }) { sent = true; if (c.isActive) c.resume(v.value.trim()) }), onGone = { if (!sent && c.isActive) c.resume(null) }) {
      var img by remember { mutableStateOf<Bitmap?>(null) }
      LaunchedEffect(Unit) { img = withContext(Dispatchers.IO) { runCatching { Covers.decode(if (image.startsWith("data:")) Bytes.base64(image.substringAfter(',')) else Http.data(image, headers = mapOf("User-Agent" to Http.userAgent)).body, 900) }.getOrNull() } }
      Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(16.dp)) {
        Box(Modifier.fillMaxWidth().height(100.dp), Alignment.Center) { img?.let { Image(it.asImageBitmap(), null, Modifier.fillMaxHeight()) } ?: Spinner() }
        InputBox(v.value, "驗證碼", focus = true) { v.value = it }
      }
    }
  }
}
