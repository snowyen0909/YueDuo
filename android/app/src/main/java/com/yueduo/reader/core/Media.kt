package com.yueduo.reader.core

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File

/** 有聲書、影片：從書源正文規則的結果找出播放網址 */
object MediaUrl {
  class Found(val url: String, val headers: Map<String, String>)

  /** 支援「網址,{選項}」、相對網址、夾在文字或 HTML 裡的網址 */
  fun resolve(raw: String, base: String): Found {
    val t = raw.trim().replace("\\/", "/")
    var h = emptyMap<String, String>()
    var u: String
    // 拿到整頁網頁時只認影音檔，不要抓到樣式表
    if (t.has("<(html|head|body|script|meta)[\\s>]", true)) {
      u = (Rx.make("(?:https?:)?//[^\\s\"'<>\\\\]+?\\.(?:mp3|m4a|m4s|aac|flac|ogg|wav|mp4|m3u8|mkv)(?:\\?[^\\s\"'<>]*)?(?![\\w])", RegexOption.IGNORE_CASE)!!.find(t)?.value ?: throw AppError("網頁裡沒有找到播放網址")).replace("&amp;", "&")
      if (u.startsWith("//")) u = "https:$u"
    } else {
      val m = Rx.make("https?://[^\\s\"'<>]+")!!.find(t)
      if (m != null) {
        u = m.value
        var at = -1
        val k = u.indexOf(",{")
        if (k >= 0) { at = m.range.first + k; u = u.substring(0, k) } else if (t.startsWith(",{", m.range.last + 1)) at = m.range.last + 1
        val end = t.lastIndexOf('}')
        if (at >= 0 && end > at) (Json.lenient(t.substring(at + 1, end + 1)) as? Map<*, *>)?.let { j -> h = j["headers"].let { it as? Map<*, *> ?: (it as? String)?.let(Json::lenient) }.asMap().mapValues { Json.text(it.value) } }
        u = u.cut("[，。,;；)）\\]]+$").replace("&amp;", "&")
      } else {
        u = t.split('\n').map { it.trim() }.firstOrNull { it.isNotEmpty() } ?: ""
        val k = u.indexOf(",{")
        if (k > 0) u = u.substring(0, k)
        if (u.startsWith("//")) u = "https:$u"
        if (u.startsWith("/") && base.startsWith("http")) u = UrlText.absolute(base, u)
      }
    }
    if (!u.startsWith("http")) throw AppError("書源回傳的不是播放網址：${t.take(80)}")
    return Found(UrlText.full(u), h)
  }

  private const val AUDIO = "^https?://[^\\s]+\\.(mp3|m4a|m4s|aac|flac|ogg|mp4|m3u8)(\\?[^\\s]*)?$"
  private const val TAP = "(function(){var l=document.querySelectorAll('audio,video');for(var i=0;i<l.length;i++)l[i].play();var b=document.querySelector('[class*=play-btn],[class*=playbtn],[class*=btn-play],#play,.play');if(b)b.click();})()"

  /** 每次都重新向書源要（簽名常常有時效），失敗才用上次存的 */
  suspend fun load(b: Book, s: BookSource?, l: List<Chapter>, i: Int, log: (String) -> Unit): Found {
    val ch = l[i]
    if (b.origin == WebVideo.ORIGIN) return resolve(ch.url, b.bookUrl)
    val file = File(ChapterStore.dir(b), ch.url.md5 + ".txt")
    var raw = ""
    var err: Exception? = null
    if (s != null) try { raw = WebBook(s, ScriptWorker.reader).raw(ch, b) } catch (e: CancellationException) { throw e } catch (e: Exception) { err = e; log("向書源取得內容失敗：${e.say}") }
    if (raw.isBlank()) {
      Log.all.takeLast(8).forEach(log)
      // 書源沒算出來：開那一章的網頁，聽它自己要播什麼
      val page = AnalyzedUrl.options(ch.url)?.first ?: ch.url
      if (s != null && page.startsWith("http")) {
        log("書源沒給網址，改開網頁找")
        Host.webView(null, page, mapOf("User-Agent" to Http.userAgent) + s.headers, TAP, AUDIO)?.takeIf { it.has(AUDIO, true) }?.let { raw = it }
      }
    }
    if (raw.isBlank()) raw = withContext(Dispatchers.IO) { runCatching { file.readText() }.getOrDefault("") }
    if (raw.isBlank()) throw err ?: AppError(if (s == null) "找不到書源" else "書源沒有回傳播放網址")
    log("書源回傳：${raw.take(300)}")
    val f = resolve(raw, if (ch.url.startsWith("http")) ch.url else s?.url ?: "")
    log("播放網址：${f.url}")
    withContext(Dispatchers.IO) { runCatching { file.writeSafely(f.url) } }
    val h = (s?.headers ?: emptyMap()) + f.headers
    val c = CookieStore.get(f.url)
    return Found(f.url, if (c.isNotEmpty() && h.keys.none { it.equals("cookie", true) }) h + ("Cookie" to c) else h)
  }
}

/** 漫畫圖片：硬碟 → 網路。同一張同時只抓一次 */
object Pictures {
  lateinit var folder: File
  /** 每張圖下載到幾成；畫面自己來看，不用一直通知。網站沒給大小時沒有 */
  val progress = java.util.concurrent.ConcurrentHashMap<String, Double>()
  private val single = Single<ByteArray>()
  suspend fun data(r: ImageRef, b: Book): ByteArray {
    if (r.url.startsWith("epubfile:")) return withContext(Dispatchers.IO) { ChapterStore.epub(b).data(r.url.drop(9)) } ?: throw AppError("書裡找不到這張圖")
    if (r.url.startsWith("pdfpage:")) return withContext(Dispatchers.IO) { PdfPages.jpeg(ChapterStore.pdfFile(b), r.url.drop(8).toIntOrNull() ?: 0, 1600) }
    if (r.url.startsWith("bookfile:")) return withContext(Dispatchers.IO) { File(ChapterStore.dir(b), r.url.drop(9)).takeIf { ".." !in r.url && it.exists() }?.readBytes() } ?: throw AppError("這張圖不見了，請重新載入這一話")
    val key = if (r.process == null) r.url else r.url + "|" + r.process
    val f = File(folder, key.md5)
    return single.run(key) {
      withContext(Dispatchers.IO) {
        if (f.exists()) { f.setLastModified(System.currentTimeMillis()); return@withContext f.readBytes() }
        val t0 = System.nanoTime()
        val h = LinkedHashMap(mapOf("User-Agent" to (VerifiedHosts.ua(r.url) ?: Http.userAgent)))
        for ((k, v) in r.headers) { h.keys.firstOrNull { it.equals(k, true) }?.let(h::remove); h[k] = v }
        val u = UrlText.full(r.url)
        val tell: (Double) -> Unit = { progress[r.url] = it }
        var got = try { Http.data(u, headers = h, seconds = 30, progress = tell) } catch (e: CancellationException) { throw e } catch (_: Exception) { null } finally { progress.remove(r.url) }
        if (got == null || got.code >= 500) got = try { Http.data(u, headers = h, seconds = 30, progress = tell) } finally { progress.remove(r.url) }
        if (got.code >= 400) throw AppError("圖片下載失敗（HTTP ${got.code}）")
        val s = r.process?.let { Aidoku.source(b.origin) }
        val body = if (s == null) got.body else AidokuRuntime.jpeg(Aidoku.runtime(s.id).process(got.body, got.code, got.headers, r.url, h, Json.parse(r.process!!).asMap().mapValues { Json.text(it.value) }.takeIf { r.process != "null" }))
        if (!looks(body)) throw AppError("網站回傳的不是圖片")
        Perf.since("漫畫圖片下載", t0)
        runCatching { f.writeSafely { it.writeBytes(body) } }
        body
      }
    }
  }
  /** 認得的圖片格式（AVIF、HEIC 只看檔頭） */
  private fun looks(d: ByteArray) = Images.size(d) != null || d.size > 12 && String(d, 4, 4, Charsets.ISO_8859_1) == "ftyp"
  /** 超過上限就從最久沒看的刪起 */
  fun trim(max: Long = 800L shl 20) { var sum = 0L; folder.listFiles()?.sortedByDescending { it.lastModified() }?.forEach { sum += it.length(); if (sum > max) it.delete() } }
}
