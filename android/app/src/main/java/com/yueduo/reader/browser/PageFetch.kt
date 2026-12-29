package com.yueduo.reader.browser

import android.annotation.SuppressLint
import android.webkit.WebView
import android.webkit.WebViewClient
import com.yueduo.reader.App
import com.yueduo.reader.core.*
import kotlinx.coroutines.*
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

/** 有些網站只認「使用者親自通過驗證的那個網頁」，不認 App 另外發的連線。
 *  這種網站就由同一個網頁元件去抓；驗證過期一樣要使用者自己重新通過 */
object PageFetch {
  private const val KEY = "pageFetchHosts"
  private val hosts get() = KvStore.get(KEY)?.let(Json::parse).asList().map { Json.text(it) }.toSet()
  private fun origin(u: String) = u.toHttpUrlOrNull()?.let { "${it.scheme}://${it.host}" + if (it.port == okhttp3.HttpUrl.defaultPort(it.scheme)) "" else ":${it.port}" }
  fun wants(u: String) = CookieStore.domain(u) in hosts
  private fun mark(u: String, on: Boolean) = hosts.let { h -> val d = CookieStore.domain(u); if ((d in h) != on) KvStore.put(KEY, Json.string((if (on) h + d else h - d).sorted())) }

  /** 剛通過驗證：試一次 App 自己的連線，還是被擋就改由網頁抓 */
  suspend fun settle(u: String) {
    mark(u, false)
    val r = try { Http.data(UrlText.full(u), headers = mapOf("User-Agent" to Http.userAgent)) } catch (e: CancellationException) { throw e } catch (_: Exception) { return }
    val no = Http.isChallenge(r.code, r.headers, r.body)
    mark(u, no)
    Log.add(if (no) "${CookieStore.domain(u)}：驗證通過，但網站不認 App 的連線，改由網頁讀取" else "${CookieStore.domain(u)}：驗證通過")
  }

  private class Tab(val web: WebView, val ready: CompletableDeferred<Unit>)
  private val tabs = object : LinkedHashMap<String, Tab>(4, 0.75f, true) { override fun removeEldestEntry(e: MutableMap.MutableEntry<String, Tab>) = (size > 3).also { if (it) e.value.web.destroy() } }
  private var id = 0
  @SuppressLint("SetJavaScriptEnabled")
  private suspend fun tab(o: String): Tab {
    val t = tabs[o] ?: Tab(Web.make(App.me, null), CompletableDeferred()).also { t ->
      tabs[o] = t
      t.web.webViewClient = object : WebViewClient() {
        override fun onPageFinished(v: WebView, u: String?) { t.ready.complete(Unit) }
        override fun onRenderProcessGone(v: WebView, d: android.webkit.RenderProcessGoneDetail): Boolean { tabs.remove(o); v.destroy(); return true }
      }
      // 只是要一個同網站的頁面當起點，挑最小的
      t.web.loadUrl("$o/robots.txt")
    }
    withTimeoutOrNull(20_000) { t.ready.await() } ?: run { tabs.remove(o); t.web.destroy(); throw AppError("網站沒有回應") }
    return t
  }

  suspend fun data(url: String, method: String, headers: Map<String, String>, body: ByteArray?, seconds: Int): RawResponse = withContext(Dispatchers.Main) {
    val o = origin(url) ?: throw AppError("網址格式不對：${url.take(120)}")
    Web.load(url)
    val t = tab(o)
    val n = ++id
    val h = headers.filterKeys { it.lowercase() !in setOf("user-agent", "cookie", "host", "accept-encoding", "content-length", "referer", "origin", "connection") }
    val from = headers.entries.firstOrNull { it.key.equals("referer", true) }?.value?.takeIf { it.startsWith("$o/") }
    val opt = Json.string(mapOf("method" to method, "headers" to h, "credentials" to "include") + if (from == null) emptyMap() else mapOf("referrer" to from))
    t.web.evaluateJavascript("""(function(){var a=window.__yf=window.__yf||{},o=$opt,b=${if (body == null) "null" else Json.literal(android.util.Base64.encodeToString(body, android.util.Base64.NO_WRAP))};
if(b!==null)o.body=Uint8Array.from(atob(b),function(c){return c.charCodeAt(0)});
fetch(${Json.literal(url)},o).then(function(r){return r.arrayBuffer().then(function(x){var u=new Uint8Array(x),s='';for(var i=0;i<u.length;i+=32768)s+=String.fromCharCode.apply(null,u.subarray(i,i+32768));var h={};r.headers.forEach(function(v,k){h[k]=v});a[$n]={c:r.status,u:r.url,h:h,b:btoa(s)}})}).catch(function(e){a[$n]={e:String(e)}})})()""", null)
    val v = withTimeoutOrNull(seconds.coerceAtLeast(5) * 1000L) {
      while (true) {
        val s = with(Web) { t.web.js("(function(){var r=(window.__yf||{})[$n];if(!r)return '';delete window.__yf[$n];return JSON.stringify(r)})()") }
        if (!s.isNullOrEmpty()) return@withTimeoutOrNull withContext(Dispatchers.Default) { Json.parse(s).asMap() }
        delay(40)
      }
      @Suppress("UNREACHABLE_CODE") null
    } ?: throw AppError("連線逾時")
    v["e"]?.let { throw AppError("網頁讀取失敗：${Json.text(it)}") }
    Web.save(url)
    withContext(Dispatchers.Default) { RawResponse(Json.text(v["u"]), android.util.Base64.decode(Json.text(v["b"]), android.util.Base64.DEFAULT), (v["c"] as Number).toInt(), v["h"].asMap().mapValues { Json.text(it.value) }) }
  }
}
