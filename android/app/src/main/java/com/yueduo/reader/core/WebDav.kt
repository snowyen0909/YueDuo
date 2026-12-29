package com.yueduo.reader.core

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import okhttp3.*
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody.Companion.asRequestBody
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.File
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/** 與 iOS 版共用伺服器上的 legado_flutter/ 資料夾、備份檔與進度檔 */
class WebDav private constructor(private val url: String, private val user: String, private val pass: String) {
  companion object {
    private const val DIR = "legado_flutter/"
    /** 和 iOS 版同一個檔案，兩邊可以互相還原 */
    private const val FILE = DIR + "backup_swift.zip"
    fun of(url: String, user: String, pass: String): WebDav? { val u = url.trim(); return if (!u.has("^https?://", true)) null else WebDav(if (u.endsWith("/")) u else "$u/", user, pass) }
    val saved get() = of(Prefs.string("webdavUrl"), Prefs.string("webdavUser"), Prefs.string("webdavPass"))
    private fun path(b: Book) = DIR + "progress/" + "${b.name}|${b.author}".md5 + ".json"
  }
  private val client by lazy { Http.base.newBuilder().readTimeout(300, TimeUnit.SECONDS).writeTimeout(300, TimeUnit.SECONDS).followRedirects(true).build() }

  private suspend fun <T> send(m: String, path: String, body: RequestBody? = null, depth: String? = null, f: (Response) -> T): T {
    val r = Request.Builder().url(UrlText.full(url + path).toHttpUrlOrNull() ?: throw AppError("伺服器網址不對")).method(m, body).header("Authorization", Credentials.basic(user, pass, Charsets.UTF_8)).header("User-Agent", "legado_flutter").apply { if (depth != null) header("Depth", depth) }.build()
    val x = suspendCancellableCoroutine { c ->
      val k = client.newCall(r)
      c.invokeOnCancellation { k.cancel() }
      k.enqueue(object : Callback {
        override fun onFailure(call: Call, e: IOException) { if (c.isActive) c.resumeWithException(e) }
        override fun onResponse(call: Call, response: Response) { if (c.isActive) c.resume(response) else response.close() }
      })
    }
    return withContext(Dispatchers.IO) { x.use { if (it.code == 401) throw AppError("帳號或密碼錯誤"); f(it) } }
  }

  suspend fun check() {
    val c = send("PROPFIND", "", depth = "0") { it.code }
    if (c >= 400) throw AppError("連線失敗：HTTP $c")
    mkdirs()
  }
  private suspend fun mkdirs() { for (d in listOf(DIR, DIR + "progress/")) { val c = send("MKCOL", d) { it.code }; if (c >= 400 && c != 405) throw AppError("建立資料夾失敗：HTTP $c") } }  // 405＝已經存在

  suspend fun backup(f: File) {
    mkdirs()
    val c = send("PUT", FILE, f.asRequestBody("application/zip".toMediaType())) { it.code }
    if (c == 413 || c == 507) throw AppError("伺服器放不下這麼大的備份，可以先關掉「匯入的檔案」再試（HTTP $c）")
    if (c >= 400) throw AppError("上傳失敗：HTTP $c")
  }
  private suspend fun get(p: String, to: File): Boolean = send("GET", p) { r ->
    if (r.code == 404) return@send false
    if (r.code >= 400) throw AppError("下載失敗：HTTP ${r.code}")
    to.outputStream().use { r.body!!.byteStream().copyTo(it) }
    true
  }
  suspend fun download(to: File) { if (!get(FILE, to)) throw AppError("雲端還沒有備份") }
  /** 舊版（Flutter）的備份 */
  suspend fun downloadOld(to: File) { if (!get(DIR + "backup.zip", to) && !get(DIR + "backup.json", to)) throw AppError("雲端還沒有備份") }

  suspend fun push(b: Book) {
    val j = Json.string(mapOf("name" to b.name, "author" to b.author, "durChapterIndex" to b.durChapterIndex, "durChapterTitle" to b.durChapterTitle, "durChapterPos" to b.durChapterPos, "time" to b.lastReadTime))
    val c = send("PUT", path(b), j.toRequestBody("application/json; charset=utf-8".toMediaType())) { it.code }
    if (c >= 400) throw AppError("上傳失敗：HTTP $c")
  }
  /** 雲端比較新才回傳更新後的書 */
  suspend fun pull(b: Book): Book? {
    val m = send("GET", path(b)) { if (it.code >= 400) null else Json.parse(it.body!!.string()).asMap() } ?: return null
    fun n(k: String) = (m[k] as? Number)?.toLong()
    val t = n("time") ?: 0
    return if (t <= b.lastReadTime) null else b.copy(durChapterIndex = n("durChapterIndex")?.toInt() ?: b.durChapterIndex, durChapterTitle = m["durChapterTitle"]?.let { Json.text(it) } ?: b.durChapterTitle, durChapterPos = n("durChapterPos")?.toInt() ?: 0, lastReadTime = t)
  }
}
