package com.yueduo.reader.ui

import android.annotation.SuppressLint
import android.graphics.Bitmap
import android.view.HapticFeedbackConstants
import android.webkit.JavascriptInterface
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import com.yueduo.reader.AppState
import com.yueduo.reader.browser.Web
import com.yueduo.reader.core.*
import kotlinx.coroutines.*
import java.io.ByteArrayOutputStream

/** 找封面：先看各書源的同名書，再不行就網頁搜圖，長按圖片 */
object CoverFinder {
  /** 測試時換成假網站 */
  var engines = listOf("Google" to "https://www.google.com/search?udm=2&q=", "Bing" to "https://www.bing.com/images/search?q=")
  /** 測試用：模擬長按第一張圖 */
  var press: (() -> Unit)? = null
  fun show(b: Book, web: Boolean = false, pick: (ByteArray) -> Unit) = Sheet.show(0.9f) { CoverBody(b, web, pick) }
  internal fun jpeg(i: Bitmap) = ByteArrayOutputStream().also { i.compress(Bitmap.CompressFormat.JPEG, 92, it) }.toByteArray()

  /** Bing 把原圖網址放在外層連結的 m 屬性 */
  internal fun script(name: String) = """(function(){if(window.__ydc)return;window.__ydc=1;var t,x=0,y=0,hit=false;
function find(px,py){var l=document.elementsFromPoint(px,py),i;for(i=0;i<l.length;i++)if(l[i].tagName==='IMG'&&l[i].clientWidth>40)return l[i];
for(i=0;i<Math.min(l.length,3);i++){var g=l[i].querySelector&&l[i].querySelector('img');if(g&&g.clientWidth>40&&l[i].clientHeight<innerHeight*0.7)return g;}}
function pick(){var g=find(x,y);if(!g)return;hit=true;var big='',a=g.closest('[m]');if(a)try{big=JSON.parse(a.getAttribute('m')).murl||'';}catch(e){}
$name.pick(JSON.stringify([big,g.currentSrc||g.src||'']));}
window.__ydcPress=function(){var r=document.images[0].getBoundingClientRect();x=r.left+20;y=r.top+20;pick();};
document.addEventListener('touchstart',function(e){hit=false;clearTimeout(t);if(e.touches.length!==1)return;x=e.touches[0].clientX;y=e.touches[0].clientY;t=setTimeout(pick,480);},{capture:true,passive:true});
document.addEventListener('touchmove',function(e){var p=e.touches[0];if(Math.abs(p.clientX-x)>10||Math.abs(p.clientY-y)>10)clearTimeout(t);},{capture:true,passive:true});
['touchend','touchcancel'].forEach(function(k){document.addEventListener(k,function(){clearTimeout(t);},true);});
document.addEventListener('contextmenu',function(e){e.preventDefault();},true);
document.addEventListener('click',function(e){if(hit){hit=false;e.preventDefault();e.stopPropagation();}},true);})()"""
}
private class CoverBridge(private val f: (List<String>) -> Unit) { @JavascriptInterface fun pick(s: String) = f(Json.parse(s).asList().map { Json.text(it) }) }

@Composable
private fun ColumnScope.CoverBody(b: Book, start: Boolean, pick: (ByteArray) -> Unit) {
  var web by remember { mutableStateOf(start) }
  var engine by remember { mutableIntStateOf(0) }
  var saving by remember { mutableStateOf(false) }
  var list by remember { mutableStateOf<List<Pair<Book, Bitmap>>>(emptyList()) }
  var done by remember { mutableIntStateOf(0) }
  val src = remember { AppState.sources.filter { it.enabled && it.searchUrl.isNotEmpty() && it.type == b.type } + if (b.type == 0 || b.type == 2) Aidoku.installed.filter { it.enabled && it.novel == (b.type == 0) }.map(Discover::wrap) else emptyList() }
  val scope = rememberCoroutineScope()
  fun use(i: Bitmap) { val d = CoverFinder.jpeg(i); Nav.close { pick(d) } }
  LaunchedEffect(Unit) {
    val next = java.util.concurrent.atomic.AtomicInteger()
    repeat(8) { launch {
      while (true) {
        val i = next.getAndIncrement()
        val s = src.getOrNull(i) ?: break
        val got = try { Discover.limited(25) { Discover.search(s, b.name.trim(), i).filter { it.coverUrl.isNotEmpty() && ChangeSource.score(b, it) > 0 }.take(3).mapNotNull { x -> Covers.load(x)?.takeIf { it.width > 60 }?.let { x to it } } } } catch (e: CancellationException) { throw e } catch (_: Exception) { emptyList() }
        done++
        // 很多書源用同一張圖
        for (g in got) if (list.none { it.first.id == g.first.id || it.first.coverUrl == g.first.coverUrl }) list = list + g
      }
    } }
  }
  /** 大圖抓不到就用畫面上那張 */
  suspend fun take(l: List<String>) {
    if (saving) return
    saving = true
    for (s in l) {
      val i = withContext(Dispatchers.IO) { runCatching { (if (s.startsWith("data:")) Bytes.base64(s.substringAfter(',')) else if (s.startsWith("http")) Http.data(UrlText.full(s), headers = mapOf("User-Agent" to Http.userAgent), seconds = 15).takeIf { it.code < 400 }?.body else null)?.let { Covers.decode(it, 900) } }.getOrNull() }
      if (i != null && i.width > 60) { saving = false; return use(i) }
    }
    saving = false
    Toast.show("這張圖存不下來，換一張試試")
  }
  Row(Modifier.padding(20.dp, 0.dp, 20.dp, 10.dp).heightIn(min = 34.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
    T("找封面", 20f, 800)
    if (!web && done < src.size) Spinner(18.dp, 2.dp)
    Spacer(Modifier.weight(1f))
    if (web) CoverFinder.engines.forEachIndexed { i, e -> Chip(e.first, engine == i) { engine = i } }
  }
  Segmented(listOf(false to "書源", true to "網頁"), web, Modifier.padding(20.dp, 0.dp, 20.dp, 10.dp)) { web = it }
  Line()
  if (web) {
    Box(Modifier.fillMaxWidth().padding(vertical = 8.dp), Alignment.Center) { T("長按圖片設為封面", 12.5f, color = cs.soft) }
    Box(Modifier.weight(1f).fillMaxWidth()) {
      key(engine) { CoverWeb(CoverFinder.engines[engine].second + UrlText.component("${b.name} ${b.author} 小說 封面")) { l -> scope.launch { take(l) } } }
      if (saving) Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.25f)), Alignment.Center) { Spinner() }
    }
  } else if (list.isEmpty() && done >= src.size) EmptyHint("image_not_supported_outlined", "書源裡沒有這本的封面") { YDButton("網頁搜圖", icon = "travel_explore") { web = true } }
  else LazyVerticalGrid(GridCells.Adaptive(96.dp), Modifier.weight(1f), contentPadding = PaddingValues(20.dp), horizontalArrangement = Arrangement.spacedBy(14.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
    items(list, { it.first.id }) { (x, i) -> Column(Modifier.tap { use(i) }, Arrangement.spacedBy(6.dp), Alignment.CenterHorizontally) { Image(i.asImageBitmap(), x.originName, Modifier.size(96.dp, 132.dp).clip(RoundedCornerShape(6.dp)), contentScale = ContentScale.Crop); T(x.originName, 11.5f, color = cs.soft, lines = 1) } }
  }
}
@SuppressLint("JavascriptInterface")
@Composable
private fun CoverWeb(url: String, pick: (List<String>) -> Unit) {
  val ctx = LocalContext.current
  val w = remember {
    val name = "c" + java.util.UUID.randomUUID().toString().take(8)
    Web.make(ctx, Http.userAgent).apply {
      addJavascriptInterface(CoverBridge { l -> post { performHapticFeedback(HapticFeedbackConstants.LONG_PRESS); pick(l) } }, name)
      webViewClient = object : WebViewClient() {
        override fun shouldOverrideUrlLoading(v: WebView, r: WebResourceRequest) = r.url.scheme !in setOf("http", "https", "about", "data", "blob")
        override fun onPageFinished(v: WebView, u: String?) { v.evaluateJavascript(CoverFinder.script(name), null) }
      }
      // 長按交給網頁，不要選字
      setOnLongClickListener { true }
      isHapticFeedbackEnabled = true
      CoverFinder.press = { evaluateJavascript("window.__ydcPress&&window.__ydcPress()", null) }
      loadUrl(url)
    }
  }
  DisposableEffect(Unit) { onDispose { CoverFinder.press = null; w.destroy() } }
  AndroidView({ w }, Modifier.fillMaxSize())
}
