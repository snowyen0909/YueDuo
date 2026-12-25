package com.yueduo.reader.browser

import android.net.ConnectivityManager
import android.webkit.JavascriptInterface
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.yueduo.reader.App
import com.yueduo.reader.AppState
import com.yueduo.reader.BuildConfig
import com.yueduo.reader.core.*
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.io.ByteArrayInputStream
import java.io.File
import java.util.concurrent.locks.ReentrantReadWriteLock
import kotlin.concurrent.read
import kotlin.concurrent.write

/** 去廣告規則清單；清單與預設值和 iOS 版相同 */
data class AdList(val id: String, val name: String, val urls: List<String>, val on: Boolean, /** 能用的條數 */ val count: Int = 0, /** 上次更新（毫秒；0 是還在用內建的） */ val time: Long = 0) {
  val custom get() = id.startsWith("c-")
  val file get() = File(Paths.dir("adlists"), "$id.txt")
  /** 規則內容：更新過的優先，其次是內建的 */
  fun bytes(): ByteArray? = if (file.exists()) file.readBytes() else if (id == "auto") Res.open("adblock_lite.txt").use { it.readBytes() } else null
  /** 內容有沒有變；不必讀整個檔案 */
  val stamp get() = if (file.exists()) "$id:${file.lastModified()}:${file.length()}" else "$id:${BuildConfig.VERSION_CODE}"

  companion object {
    private val builtin = listOf(
      AdList("auto", "綜合規則", listOf("https://raw.githubusercontent.com/lingeringsound/adblock_auto/main/Rules/adblock_auto_lite.txt", "https://cdn.jsdelivr.net/gh/lingeringsound/adblock_auto@main/Rules/adblock_auto_lite.txt"), true),
      AdList("adgcn", "AdGuard 中文", listOf("https://filters.adtidy.org/extension/safari/filters/224.txt"), false),
      AdList("easycn", "EasyList China", listOf("https://easylist-downloads.adblockplus.org/easylistchina.txt"), false),
      AdList("easy", "EasyList", listOf("https://easylist.to/easylist/easylist.txt"), false))
    /** 設定只記使用者改過的部分，跟著備份走；規則檔不備份，還原後會重新準備 */
    val all: List<AdList> get() {
      val m = Prefs.list("adLists").asList().map { it.asMap() }
      fun fill(l: AdList, j: Map<String, Any?>) = l.copy(on = j["on"] as? Boolean ?: l.on, count = (j["count"] as? Number)?.toInt() ?: 0, time = (j["time"] as? Number)?.toLong() ?: 0)
      return builtin.map { b -> m.firstOrNull { Json.text(it["id"]) == b.id }?.let { fill(b, it) } ?: b } + m.filter { Json.text(it["id"]).startsWith("c-") }.map { fill(AdList(Json.text(it["id"]), Json.text(it["name"]), listOf(Json.text(it["url"])), true), it) }
    }
    private fun save(l: List<AdList>) = Prefs.set("adLists", l.map { x -> mapOf("id" to x.id, "on" to x.on, "count" to x.count, "time" to x.time) + if (x.custom) mapOf("name" to x.name, "url" to x.urls[0]) else emptyMap() })
    @Synchronized fun change(id: String, f: (AdList) -> AdList) = save(all.map { if (it.id == id) f(it) else it })
    @Synchronized fun add(url: String): AdList {
      val u = url.trim()
      if (!u.has("^https?://[^\\s/]+", true)) throw AppError("請輸入 http 或 https 開頭的網址")
      if (all.any { u in it.urls }) throw AppError("已經有這份清單了")
      return AdList("c-" + u.md5.take(12), WebData.host(u).ifEmpty { u }, listOf(u), true).also { save(all + it) }
    }
    @Synchronized fun remove(l: AdList) { save(all.filter { it.id != l.id }); l.file.delete() }
    fun title(t: String) = t.take(4000).split('\n').firstNotNullOfOrNull { it.rx("^!\\s*Title:\\s*(.+?)\\s*$", true)?.get(1) }
    /** 抓回來的真的是規則，不是錯誤網頁；綜合規則突然變很少時也不採用 */
    fun check(t: String, id: String) {
      val head = t.take(300).lowercase().trim()
      if (head.startsWith("<") || "<html" in head) throw AppError("網址回傳的是網頁，不是規則")
      val n = t.lineSequence().count { it.isNotBlank() && !it.startsWith("!") && !it.startsWith("[Adblock") }
      if (n == 0 || id == "auto" && n < 10000) throw AppError("規則內容不完整")
    }
  }
}

/** 整理好的規則。網頁元件會從好幾條執行緒同時來問 */
class AdEngine(d: ByteArray) {
  private var p = Native.adOpen(d)
  private val lock = ReentrantReadWriteLock()
  fun close() = lock.write { Native.adClose(p); p = 0 }
  fun blocks(url: String, page: String, kinds: List<String>): Boolean = lock.read {
    if (p == 0L) return false
    val r = kinds.map { Native.adCheck(p, url, page, it) }
    1 in r && 2 !in r
  }
  /** 這個網址要藏的選擇器；第二個是不能套用的通用規則，null 表示整個不用通用規則 */
  fun page(url: String): Pair<List<String>, String?> = lock.read {
    if (p == 0L) return emptyList<String>() to null
    val l = String(Native.adPage(p, url)).split('\n')
    l.drop(2) to if (l[0] == "1") null else l.getOrElse(1) { "" }
  }
  fun hidden(classes: String, ids: String, except: String): List<String> = lock.read { if (p == 0L) emptyList() else String(Native.adHidden(p, classes, ids, except)).split('\n').filter { it.isNotEmpty() } }

  companion object {
    /** 規則 → 引擎的二進位和各份清單可用的條數 */
    fun build(lists: List<ByteArray>): Pair<ByteArray, List<Int>> {
      val d = Native.adBuild(lists.toTypedArray())
      val b = java.nio.ByteBuffer.wrap(d)
      val n = List(lists.size) { b.int }
      return d.copyOfRange(lists.size * 4, d.size) to n
    }
    private val fonts = setOf("woff", "woff2", "ttf", "otf", "eot")
    private val images = setOf("png", "jpg", "jpeg", "gif", "webp", "svg", "ico", "bmp", "avif")
    private val media = setOf("mp4", "webm", "m3u8", "mp3", "m4a", "ts", "ogg", "flv")
    /** 系統不說這個請求是什麼，從標頭和副檔名推；分不出來的兩種都問 */
    fun kinds(url: String, accept: String, ajax: Boolean): List<String> {
      val e = url.substringBefore('?').substringBefore('#').substringAfterLast('/').substringAfterLast('.', "").lowercase()
      return listOf(when {
        ajax -> "xhr"
        accept.startsWith("text/html") -> "subdocument"
        accept.startsWith("text/css") || e == "css" -> "stylesheet"
        e == "js" || e == "mjs" -> "script"
        e in fonts -> "font"
        accept.startsWith("image/") || e in images -> "image"
        e in media -> "media"
        else -> return listOf("script", "xhr")
      })
    }
  }
}

/** 瀏覽器去廣告。只用在閱讀瀏覽器，登入、真人驗證和書源用的網頁不套用 */
object AdBlocker {
  /** 規則有變就加一 */
  var version by mutableIntStateOf(0); private set
  var busy by mutableStateOf<Set<String>>(emptySet()); private set
  var errors by mutableStateOf<Map<String, String>>(emptyMap()); private set
  @Volatile var engine: AdEngine? = null; private set
  private var loaded = ""
  private val line = Mutex()
  private var checked = false
  val on get() = Prefs.bool("adBlock")

  /** 打開瀏覽器時準備；整理過的直接載入 */
  fun prepare() = work { if (on) { load(); autoUpdate() } else unload() }
  fun update(ids: List<String>) = work { for (l in AdList.all) if (l.id in ids) fetch(l); load() }
  fun remove(l: AdList) { AdList.remove(l); errors = errors - l.id; prepare() }
  /** 一件一件做，免得同時整理吃太多記憶體 */
  private fun work(f: suspend () -> Unit) { AppState.scope.launch { line.withLock { f() } } }
  private fun unload() { val o = engine; engine = null; loaded = ""; o?.close(); version++ }

  private suspend fun load() {
    for (l in AdList.all) if (l.on && l.id != "auto" && !l.file.exists() && l.id !in errors) fetch(l)
    val lists = AdList.all.filter { it.on && (it.id == "auto" || it.file.exists()) }
    val key = "0.14|" + withContext(Dispatchers.IO) { lists.joinToString("|") { it.stamp } }
    if (key == loaded) return
    val ids = lists.map { it.id }
    busy = busy + ids
    try {
      val t0 = System.nanoTime()
      val f = File(Paths.dir("adlists"), "engine-${key.md5}.bin")
      val e = withContext(Dispatchers.Default) {
        if (f.exists()) runCatching { AdEngine(f.readBytes()) }.getOrElse { f.delete(); null } else null
      } ?: withContext(Dispatchers.Default) {
        val (d, n) = AdEngine.build(lists.map { it.bytes()!! })
        f.parentFile?.listFiles()?.forEach { if (it.name.startsWith("engine-")) it.delete() }
        f.writeSafely { it.writeBytes(d) }
        lists.forEachIndexed { i, l -> AdList.change(l.id) { it.copy(count = n[i]) } }
        AdEngine(d)
      }
      val o = engine
      engine = e
      loaded = key
      o?.close()
      version++
      Perf.since("去廣告規則載入", t0)
    } catch (e: CancellationException) { throw e } catch (e: Exception) { ids.forEach { errors = errors + (it to "無法載入") }; Log.add("去廣告規則載入失敗：${e.say}") } finally { busy = busy - ids.toSet() }
  }

  /** 抓新的；失敗就繼續用原本的 */
  private suspend fun fetch(l: AdList) {
    busy = busy + l.id
    var last = "更新失敗"
    try {
      for (u in l.urls) try {
        val t = withContext(Dispatchers.IO) {
          val r = Http.data(UrlText.full(u), headers = mapOf("User-Agent" to Http.userAgent), seconds = 40)
          if (r.code >= 400) throw AppError("HTTP ${r.code}")
          val t = String(r.body)
          AdList.check(t, l.id)
          l.file.writeSafely(t)
          AdList.title(t)
        }
        AdList.change(l.id) { it.copy(time = System.currentTimeMillis(), name = if (it.custom && !t.isNullOrEmpty()) t else it.name) }
        errors = errors - l.id
        return
      } catch (e: CancellationException) { throw e } catch (e: Exception) { last = e.say }
      errors = errors + (l.id to last)
      Log.add("去廣告「${l.name}」更新失敗：$last")
    } finally { busy = busy - l.id }
  }
  /** 三天更新一次；每次開 App 只檢查一次 */
  private suspend fun autoUpdate() {
    val mode = Prefs.string("adUpdate")
    if (checked || mode == "off") return
    checked = true
    if (mode == "wifi" && App.me.getSystemService(ConnectivityManager::class.java).isActiveNetworkMetered) return
    val old = AdList.all.filter { it.on && it.time < System.currentTimeMillis() - 3 * 86_400_000L }
    old.forEach { fetch(it) }
    if (old.isNotEmpty()) load()
  }

  private val empty get() = WebResourceResponse("text/plain", "utf-8", 403, "Blocked", mapOf("Access-Control-Allow-Origin" to "*"), ByteArrayInputStream(ByteArray(0)))
  /** 要擋就回傳空的內容。[page] 是目前網頁的網址 */
  fun check(r: WebResourceRequest, page: String): WebResourceResponse? {
    val e = engine ?: return null
    val u = r.url.toString()
    if (r.isForMainFrame || !u.startsWith("http") || !on || WebData.allowsAds(page)) return null
    val h = r.requestHeaders
    fun head(n: String) = h.entries.firstOrNull { it.key.equals(n, true) }?.value ?: ""
    return if (e.blocks(u, head("Referer").ifEmpty { page }.let { if (it.startsWith("http")) it else page }, AdEngine.kinds(u, head("Accept"), head("X-Requested-With") == "XMLHttpRequest"))) empty else null
  }
}

/** 給網頁裡的腳本問：這一頁要藏哪些東西 */
class AdBridge(private val page: () -> String, private val picked: (String, String) -> Unit) {
  private fun css(l: List<String>) = buildString { for (s in l) append(s).append("{display:none!important}\n") }
  /** 第一行是通用規則的例外（! 表示不用通用規則），其餘是樣式 */
  @JavascriptInterface fun a(url: String): String {
    val own = WebData.blocks(url)
    val e = AdBlocker.engine
    if (e == null || !AdBlocker.on || WebData.allowsAds(page())) return "!\n" + css(own)
    val (l, x) = e.page(url)
    return (x ?: "!") + "\n" + css(own + l)
  }
  @JavascriptInterface fun b(classes: String, ids: String, except: String) = css(AdBlocker.engine?.hidden(classes, ids, except) ?: emptyList())
  @JavascriptInterface fun c(selector: String, text: String) = picked(selector, text)

  companion object {
    /** 每次開 App 換一個名字，網站不容易認出來 */
    val name = "_" + java.util.UUID.randomUUID().toString().take(8).replace("-", "")
    /** 網頁一開始就跑：先放樣式，之後出現新的 class、id 再補。用 adoptedStyleSheets 才不會被網站的安全政策擋掉 */
    val script = """(function(){var B=window.$name;if(!B||!/^https?:$/.test(location.protocol)||document.${name}s)return;document.${name}s=1;
var sheet;function add(t){if(!t)return;try{if(!sheet){sheet=new CSSStyleSheet();document.adoptedStyleSheets=[].concat(Array.from(document.adoptedStyleSheets||[]),[sheet]);}
t.split('\n').forEach(function(r){if(r)try{sheet.insertRule(r,sheet.cssRules.length);}catch(e){}});}catch(e){var s=document.createElement('style');s.textContent=t;(document.head||document.documentElement).appendChild(s);}}
var r=B.a(location.href),i=r.indexOf('\n'),x=r.slice(0,i);add(r.slice(i+1));if(x==='!')return;
var seen=new Set(),C=[],I=[],wait=0;
function take(e){if(e.id&&!seen.has('#'+e.id)){seen.add('#'+e.id);I.push(e.id);}var l=e.classList;if(l)for(var k=0;k<l.length;k++)if(!seen.has(l[k])){seen.add(l[k]);C.push(l[k]);}}
function scan(n){if(n.nodeType!==1)return;take(n);var l=n.querySelectorAll('[id],[class]');for(var k=0;k<l.length;k++)take(l[k]);}
function ask(){wait=0;if(!C.length&&!I.length)return;var c=C.join('\n'),d=I.join('\n');C=[];I=[];add(B.b(c,d,x));}
function soon(){if(!wait)wait=setTimeout(ask,60);}
new MutationObserver(function(l){for(var k=0;k<l.length;k++){var m=l[k];if(m.type==='attributes')take(m.target);else for(var j=0;j<m.addedNodes.length;j++)scan(m.addedNodes[j]);}soon();}).observe(document,{childList:true,subtree:true,attributes:true,attributeFilter:['class','id']});
if(document.documentElement){scan(document.documentElement);ask();}})();"""
  }
}
