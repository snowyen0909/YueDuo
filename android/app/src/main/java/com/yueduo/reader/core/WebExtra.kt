package com.yueduo.reader.core

import kotlinx.coroutines.CancellationException
import org.jsoup.nodes.Document
import org.jsoup.nodes.Element
import java.util.IdentityHashMap

/** 網頁漫畫：從漫畫網頁找出一話的圖，不需要書源。圖片被加密或打亂的網站看不出來。算法與 iOS 版相同 */
object WebManga {
  private val attrs = listOf("data-original", "data-src", "data-lazy-src", "data-lazyload", "data-lazy", "data-url", "data-echo", "data-cfsrc", "data-aload", "data-ks-lazyload", "zoomfile", "file", "src")
  private const val BLANK = "(loading|placeholder|blank|spacer|lazy|grey|gray|pixel|default)[\\w-]*\\.(gif|png|jpe?g|svg|webp)|^data:|^about:"
  private const val JUNK = "logo|icon|avatar|banner|qrcode|ewm|sprite|button|/ads?[/_.-]|advert|emoji|face|captcha|\\.svg(\\?|$)"

  private fun picture(e: Element, base: String): String? {
    for (k in attrs) {
      val v = e.attr(k).trim()
      if (v.isEmpty() || v.has(BLANK, true)) continue
      UrlText.absolute(base, v).let { if (it.startsWith("http")) return it }
    }
    val set = e.attr("srcset").split(',').last().trim().substringBefore(' ')
    return if (set.isEmpty()) null else UrlText.absolute(base, set).takeIf { it.startsWith("http") }
  }

  /** 同一個容器裡最多圖的那一組；每張都連到不同網頁的是縮圖列表，不算 */
  fun images(body: String, url: String): List<String> {
    val doc = HtmlText.parse(body)
    class Hit(val url: String, val up: List<Element>, val href: String) { var box: Element? = null }
    val count = IdentityHashMap<Element, Int>()
    val seen = HashSet<String>()
    val hits = ArrayList<Hit>()
    for (e in doc.select("img, amp-img")) {
      val u = picture(e, url) ?: continue
      if (u.has(JUNK, true) || !seen.add(u)) continue
      if ((e.attr("width").removeSuffix("px").toIntOrNull() ?: 0) in 1..199) continue
      val up = e.parents().toList()
      for (x in up) count.merge(x, 1, Int::plus)
      hits += Hit(u, up, up.firstOrNull { it.tagName() == "a" }?.attr("href")?.trim() ?: "")
    }
    for (h in hits) h.box = h.up.firstOrNull { count[it]!! >= 3 }
    val groups = IdentityHashMap<Element, ArrayList<Hit>>()
    for (h in hits) h.box?.let { groups.getOrPut(it) { ArrayList() } += h }
    var best = emptyList<Hit>()
    for (g in groups.values) {
      val to = g.map { it.href }.filter { it.isNotEmpty() && !it.startsWith("#") && !it.startsWith("javascript") && !it.has("\\.(jpe?g|png|webp|gif|avif)(\\?|$)", true) }.toSet()
      if (to.size * 2 <= g.size && g.size > best.size) best = g
    }
    if (best.size >= 3) return best.map { it.url }
    return scripted(doc).takeIf { it.size >= 4 } ?: emptyList()
  }
  /** 寫在 script 裡的圖片清單 */
  private fun scripted(doc: Document): List<String> {
    val t = doc.select("script").joinToString("\n") { it.data() }.replace("\\/", "/").replace("\\u002F", "/")
    val groups = LinkedHashMap<String, ArrayList<String>>()
    val seen = HashSet<String>()
    for (m in Rx.make("(?:https?:)?//[^\\s\"'\\\\<>,]+?\\.(?:jpe?g|png|webp|avif)(?:\\?[^\\s\"'\\\\<>]*)?(?=[\"'\\\\])", RegexOption.IGNORE_CASE)!!.findAll(t)) {
      val u = m.value.let { if (it.startsWith("//")) "https:$it" else it }
      if (!u.has(JUNK, true) && seen.add(u)) groups.getOrPut(u.substringBefore('?').substringBeforeLast('/')) { ArrayList() } += u
    }
    return groups.values.maxByOrNull { it.size } ?: emptyList()
  }
  private val places = listOf("#images img", "#image", "#mangaFile", "#comic img", "#content img", ".comic img", "[class*=manga] img", "[class*=comic] img", "[class*=chapter] img", "[class*=reader] img", "main img", "td img")
  /** 一頁一張、按下一頁看的網站：頁面裡最主要的那張 */
  private fun single(body: String, url: String): String? { val doc = HtmlText.parse(body); return places.firstNotNullOfOrNull { q -> doc.selectFirst(q)?.let { picture(it, url) }?.takeIf { !it.has(JUNK, true) } } }

  /** 這一頁是不是漫畫：圖多、字少 */
  fun looks(body: String, page: WebPageText): Boolean {
    val n = images(body, page.url).size
    if (n >= 3) return page.text.length < n * 60 + 200
    return page.nextIsPage && page.text.length < 120 && single(body, page.url) != null
  }
  /** 目錄上多半是「話、卷」的是漫畫 */
  fun looks(l: List<Chapter>) = l.count { it.title.has("[\\d零〇一二三四五六七八九十百]\\s*[话話卷]|[单單][行话話]本|chapter\\s*\\d", true) } * 2 > l.size

  private suspend fun read(u: String): String {
    val h = WebReader.fetch(u)
    if (images(h, u).isNotEmpty() || single(h, u) != null) return h
    // 圖片是網頁腳本放進去的：開起來再看一次
    return Host.webView(null, u, mapOf("User-Agent" to Http.userAgent), "document.documentElement.outerHTML", null) ?: h
  }
  /** 一話的圖，一行一張 */
  suspend fun chapter(c: Chapter, html: String? = null): String {
    var at = c.url
    var h = html ?: read(at)
    val out = ArrayList<ImageRef>()
    val seen = hashSetOf(at)
    val have = HashSet<String>()
    for (n in 0 until 120) {
      val some = images(h, at).ifEmpty { listOfNotNull(single(h, at)) }
      for (u in some) if (have.add(u)) out += ImageRef(u, mapOf("Referer" to at))
      val p = WebReader.analyze(h, at)
      val next = p.next
      if (some.isEmpty() || !p.nextIsPage || next == null || !seen.add(next)) break
      h = try { read(next) } catch (e: CancellationException) { throw e } catch (_: Exception) { break }
      at = next
    }
    if (out.isEmpty()) throw AppError("這一頁找不到漫畫圖片")
    return out.joinToString("\n") { it.line }
  }
  /** 沒有目錄時接下一話 */
  suspend fun extend(l: List<Chapter>): Chapter? = try {
    var at = l.last().url
    val seen = hashSetOf(at)
    var found: Chapter? = null
    for (k in 0 until 120) {
      val p = WebReader.analyze(WebReader.fetch(at), at)
      val n = p.next?.takeIf { seen.add(it) } ?: break
      if (p.nextIsPage) { at = n; continue }
      if (l.any { it.url == n }) break
      val q = read(n)
      val np = WebReader.analyze(q, n)
      if (looks(q, np)) found = Chapter(np.title.ifEmpty { "第 ${l.size + 1} 話" }, n, l.size)
      break
    }
    found
  } catch (e: CancellationException) { throw e } catch (_: Exception) { null }
}

/** 瀏覽器裡的影片用 App 的播放器開：只拿網頁自己正在播的網址，不碰加密和付費解析 */
object WebVideo {
  const val ORIGIN = "webvideo"
  /** [frame] 是影片所在的那一層網頁，Referer 要用它 */
  data class Hit(val url: String, val frame: String)

  /** 清單檔（m3u8）比片段好；廣告和小片段不要 */
  fun rank(u: String): Int {
    if (!u.startsWith("http")) return 0
    val p = u.lowercase().substringBefore('?')
    if (u.has("doubleclick|googlesyndication|/ads?/|adserver|preroll|vast", true)) return 0
    if (p.endsWith(".m3u8")) return 3
    if (p.has("\\.(mp4|m4v|mov)$")) return 2
    // 網址沒有副檔名，但是影片元素自己在播的
    return if (p.has("\\.(ts|m4s|webm|flv|mkv|mpd|jpg|png|js|css|html?)$")) 0 else 1
  }
  /** 從聽到的網址裡挑一個：影片元素自己的最準，blob 才看清單檔。播放器先要總清單，再要各種畫質；第一個通常是總清單 */
  fun pick(playing: String, heard: List<String>): String? = playing.takeIf { rank(it) > 0 } ?: heard.firstOrNull { rank(it) == 3 } ?: heard.firstOrNull { rank(it) == 2 }

  /** 做成只有一集的影片 */
  fun book(h: Hit, page: String, title: String, headers: Map<String, String>): Pair<Book, List<Chapter>> {
    val m = headers + ("Referer" to h.frame) + (h.frame.rx("^https?://[^/?#]+")?.let { mapOf("Origin" to it[0]!!) } ?: emptyMap())
    val host = WebData.host(page)
    val b = Book(name = title.ifEmpty { host.ifEmpty { "影片" } }, origin = ORIGIN, originName = host, bookUrl = page, type = 4, totalChapters = 1, durChapterPos = position(page))
    return b to listOf(Chapter(b.name, h.url + "," + Json.string(mapOf("headers" to m)), 0))
  }

  // MARK: 看到哪裡

  private fun all() = KvStore.get("webVideoAt")?.let(Json::parse).asMap().mapValues { it.value.asList().map { n -> (n as? Number)?.toLong() ?: 0 } }
  fun position(page: String): Int = all()[page.md5]?.firstOrNull()?.toInt() ?: 0
  fun save(page: String, ms: Int) {
    val m = all() + (page.md5 to listOf(ms.toLong(), System.currentTimeMillis() / 1000))
    KvStore.put("webVideoAt", Json.string(if (m.size > 200) m.entries.sortedByDescending { it.value.lastOrNull() ?: 0 }.take(150).associate { it.key to it.value } else m))
  }

  /** 聽網頁要了哪些影片網址；不改它怎麼播。[bridge] 是回報用的物件名稱 */
  fun script(bridge: String) = """(function(){if(window.__ydv)return;window.__ydv=1;var heard=[],last='';
function abs(u){try{return new URL(String(u),location.href).href;}catch(e){return '';}}
function hear(u){u=abs(u);if(/\.(m3u8|mp4|m4v)(\?|#|$)/i.test(u)&&heard.indexOf(u)<0){heard.push(u);if(heard.length>40)heard.splice(1,1);}}
var F=window.fetch;if(F)window.fetch=function(u){hear(u&&u.url||u);return F.apply(this,arguments);};
var O=XMLHttpRequest.prototype.open;XMLHttpRequest.prototype.open=function(m,u){hear(u);return O.apply(this,arguments);};
function tell(v){if(v.muted&&v.offsetHeight<120)return;var k=JSON.stringify({u:v.currentSrc||v.src||'',h:heard.slice(),f:location.href});if(k===last)return;last=k;try{$bridge.video(k);}catch(e){}}
document.addEventListener('playing',function(e){if(e.target&&e.target.tagName==='VIDEO')tell(e.target);},true);
document.addEventListener('loadedmetadata',function(e){if(e.target&&e.target.tagName==='VIDEO'&&e.target.duration>20)tell(e.target);},true);
window.__ydvStop=function(){document.querySelectorAll('video').forEach(function(v){v.pause();});};})();"""
}
