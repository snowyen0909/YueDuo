package com.yueduo.reader.ui

import android.content.ClipboardManager
import android.graphics.Bitmap
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.yueduo.reader.App
import com.yueduo.reader.AppState
import com.yueduo.reader.browser.Web
import com.yueduo.reader.browser.WebRequest
import com.yueduo.reader.core.*
import kotlinx.coroutines.*

/** 網路上的小圖；抓不到就顯示 [none] */
@Composable
private fun NetImage(url: String, from: String, modifier: Modifier, none: @Composable () -> Unit = {}) {
  var img by remember(url) { mutableStateOf<Bitmap?>(Covers.net(url)) }
  LaunchedEffect(url) { if (img == null && url.startsWith("http")) img = Covers.net(url, from) }
  Box(modifier) { img?.let { Image(it.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop) } ?: none() }
}
@Composable
private fun RssIcon(s: RssSource, size: Dp) = NetImage(s.icon, s.url, Modifier.size(size).clip(RoundedCornerShape(size * 0.28f))) { Box(Modifier.fillMaxSize().background(cs.tint), Alignment.Center) { T(s.name.take(1), size.value * 0.42f, 700, cs.accent) } }

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun RssView() {
  AppState.tick
  val all = RssSource.all
  val l = all.filter { it.enabled }
  fun open(s: RssSource) { if (s.single) Web.open(WebRequest(s.url, s.name)) else Nav.push { RssArticles(s) } }
  Page("訂閱", back = false, big = true, actions = { IconButton("add", "匯入訂閱源") { importRss() }; IconButton("tune", "管理訂閱源", enabled = all.isNotEmpty()) { Nav.push { RssManage() } } }) {
    if (l.isEmpty()) EmptyHint("rss_feed", if (all.isEmpty()) "還沒有訂閱源" else "訂閱源都停用了") { YDButton("匯入訂閱源", icon = "add") { importRss() } }
    else LazyVerticalGrid(GridCells.Adaptive(84.dp), Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp, 8.dp, 16.dp, 140.dp), verticalArrangement = Arrangement.spacedBy(12.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
      items(l, { it.url }) { s ->
        Column(Modifier.combinedClickable(onLongClick = { Sheet.pick(listOf(null to "停用", null to "刪除")) { i -> save(if (i == 0) RssSource.all.map { if (it.url == s.url) it.enable(false) else it } else RssSource.all.filter { it.url != s.url }) } }) { open(s) }.padding(top = 6.dp), Arrangement.spacedBy(6.dp), Alignment.CenterHorizontally) {
          RssIcon(s, 52.dp)
          T(s.name, 12f, lines = 2, align = TextAlign.Center)
        }
      }
    }
  }
}
private fun save(l: List<RssSource>) { RssSource.save(l); AppState.changed() }

fun importRss() {
  val c = App.me.getSystemService(ClipboardManager::class.java).primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.coerceToText(App.me)?.toString()?.trim() ?: ""
  Dialog.prompt("匯入訂閱源", if (c.startsWith("http") || c.startsWith("[") || c.startsWith("{")) c else "", hint = "訂閱源網址、RSS 網址或 JSON", ok = "匯入") { t ->
    AppState.scope.launch {
      try {
        val s = if (!t.startsWith("http")) t else withContext(Dispatchers.IO) { Http.data(UrlText.full(t), headers = mapOf("User-Agent" to Http.userAgent), seconds = 30).let { if (it.code >= 400) throw AppError("HTTP ${it.code}"); Charsets2.decode(it.body) } }
        val l = withContext(Dispatchers.Default) {
          RssSource.parse(s).ifEmpty {
            // 直接貼一般網站的 RSS 網址也可以
            if (t.startsWith("http") && RssEngine.feed(s, t).isNotEmpty()) listOf(RssSource(mapOf("sourceUrl" to t, "sourceName" to (s.rx("<title[^>]*>\\s*(?:<!\\[CDATA\\[)?\\s*([^<\\]]+)")?.get(1)?.let(RssEngine::plain)?.ifEmpty { null } ?: t), "enabled" to true))) else emptyList()
          }
        }
        if (l.isEmpty()) throw AppError("沒有找到訂閱源")
        val (a, u) = RssSource.add(l)
        AppState.changed()
        Toast.show("已匯入 ${l.size} 個訂閱源（新增 $a、更新 $u）")
      } catch (e: CancellationException) { throw e } catch (e: Exception) { Toast.show("匯入失敗：${e.say}") }
    }
  }
}

@Composable
private fun RssManage() {
  AppState.tick
  val l = RssSource.all
  Page("管理訂閱源", actions = { IconButton("add", "匯入訂閱源") { importRss() } }) {
    if (l.isEmpty()) EmptyHint("rss_feed", "還沒有訂閱源") else ListPage {
      GroupCard(*l.map { s -> @Composable { key(s.url) { SwipeDelete({ save(l.filter { it.url != s.url }) }) {
        Row(Modifier.padding(horizontal = 18.dp).height(62.dp), Arrangement.spacedBy(14.dp), Alignment.CenterVertically) {
          RssIcon(s, 36.dp)
          Column(Modifier.weight(1f), Arrangement.spacedBy(3.dp)) { T(s.name, 16f, 600, lines = 1); T(listOf(s.group, s.url).filter { it.isNotEmpty() }.joinToString("・"), 12f, color = cs.soft, lines = 1) }
          YDSwitch(s.enabled) { v -> save(l.map { if (it.url == s.url) it.enable(v) else it }) }
        }
      } } } }.toTypedArray(), modifier = Modifier.padding(top = 8.dp))
    }
  }
}

@Composable
private fun RssArticles(s: RssSource) {
  var sorts by remember { mutableStateOf<List<Pair<String, String>>?>(null) }
  var error by remember { mutableStateOf<String?>(null) }
  var tab by remember { mutableIntStateOf(0) }
  LaunchedEffect(Unit) { try { sorts = RssEngine(s).sorts() } catch (e: CancellationException) { throw e } catch (e: Exception) { error = e.say } }
  Page(s.name) {
    val l = sorts
    if (l == null) { if (error != null) EmptyHint("cloud_off_outlined", "載入失敗", error) else Box(Modifier.fillMaxSize(), Alignment.Center) { Spinner() } } else {
      if (l.size > 1) {
        Row(Modifier.horizontalScroll(rememberScrollState())) {
          l.forEachIndexed { i, (n, _) -> Column(Modifier.width(IntrinsicSize.Max).tap { tab = i }, horizontalAlignment = Alignment.CenterHorizontally) {
            Box(Modifier.height(43.dp).padding(horizontal = 14.dp), Alignment.Center) { T(n, 14f, 700, if (tab == i) cs.accent else cs.soft, lines = 1) }
            Box(Modifier.padding(horizontal = 10.dp).fillMaxWidth().height(3.dp).background(if (tab == i) cs.accent else Color.Transparent, CircleShape))
          } }
        }
        Line()
      }
      key(tab) { RssList(s, l[tab].second) }
    }
  }
}

@Composable
private fun RssList(s: RssSource, url: String) {
  var items by remember { mutableStateOf<List<RssArticle>>(emptyList()) }
  var next by remember { mutableStateOf<String?>(null) }
  var page by remember { mutableIntStateOf(1) }
  var busy by remember { mutableStateOf(true) }
  var end by remember { mutableStateOf(false) }
  var error by remember { mutableStateOf<String?>(null) }
  var opening by remember { mutableStateOf(false) }
  var round by remember { mutableIntStateOf(0) }
  val scope = rememberCoroutineScope()
  suspend fun load() {
    busy = true
    error = null
    try {
      val (l, n) = RssEngine(s).articles(next ?: url, page)
      val have = items.map { it.link + "|" + it.title }.toHashSet()
      val new = l.filter { have.add(it.link + "|" + it.title) }
      items = items + new
      page++
      next = n
      end = n == null || new.isEmpty()
    } catch (e: CancellationException) { throw e } catch (e: Exception) { error = e.say }
    busy = false
  }
  LaunchedEffect(round) { load() }
  fun open(a: RssArticle) {
    if (s.str("ruleContent").isBlank()) { if (a.link.isNotEmpty()) Web.open(WebRequest(a.link, a.title)); return }
    if (opening) return
    opening = true
    scope.launch {
      try {
        val h = RssEngine(s).content(a)
        val t = a.title.replace("&", "&amp;").replace("<", "&lt;")
        Web.open(WebRequest(a.link, a.title, "<html><head><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><style>body{font:17px/1.7 sans-serif;padding:16px;margin:0;word-break:break-word}img,video{max-width:100%;height:auto}h1{font-size:22px;line-height:1.4}</style></head><body><h1>$t</h1>$h</body></html>"))
      } catch (e: CancellationException) { throw e } catch (e: Exception) { Toast.show("載入失敗：${e.say}") }
      opening = false
    }
  }
  Box(Modifier.fillMaxSize()) {
    if (items.isEmpty()) { if (busy) Box(Modifier.fillMaxSize(), Alignment.Center) { Spinner() } else EmptyHint(if (error == null) "inbox_outlined" else "cloud_off_outlined", if (error == null) "沒有文章" else "載入失敗", error) { YDButton("重試", ButtonKind.TEXT) { round++ } } }
    else LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 60.dp)) {
      itemsIndexed(items) { _, a ->
        Row(Modifier.fillMaxWidth().press { open(a) }.padding(16.dp, 12.dp), Arrangement.spacedBy(12.dp)) {
          Column(Modifier.weight(1f), Arrangement.spacedBy(4.dp)) { T(a.title, 16f, 600, lines = 2); if (a.text.isNotEmpty()) T(a.text, 13f, color = cs.soft, lines = 2, lineHeight = 1.5f); if (a.date.isNotEmpty()) T(a.date, 11f, color = cs.soft, lines = 1) }
          if (a.image.startsWith("http")) NetImage(a.image, a.link.ifEmpty { s.url }, Modifier.size(96.dp, 72.dp).clip(RoundedCornerShape(8.dp)).background(cs.deep))
        }
        Line(16.dp)
      }
      item {
        if (!end && error == null) LaunchedEffect(page) { if (page > 1 && !busy) round++ }
        Box(Modifier.fillMaxWidth().padding(16.dp).tap { if (error != null) round++ }, Alignment.Center) { if (busy) Spinner(24.dp, 2.5.dp) else T(error?.let { "$it（點一下重試）" } ?: if (end) "沒有更多了" else "", 12f, color = cs.soft) }
      }
    }
    if (opening) Box(Modifier.fillMaxSize(), Alignment.Center) { Spinner() }
  }
}
