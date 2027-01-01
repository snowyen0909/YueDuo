package com.yueduo.reader.core

import kotlinx.coroutines.*

/** 書源檢測：實際搜一次、開目錄、抓一章 */
object SourceCheck {
  enum class State { FAIL, VERIFY, LOGIN, EMPTY, OK }
  data class Result(val state: State, val stage: String = "", val message: String = "", val ms: Int = 0, val at: Long = System.currentTimeMillis())
  /** 沒有網路，整批都不用測了 */
  class Offline : Exception("沒有網路")
  /** 書源要開網頁給使用者操作 */
  const val NEED_PAGE = "書源要開網頁操作"

  private var store: HashMap<String, Result>? = null
  /** 格式與 iOS 版相同（時間是秒） */
  private fun map() = store ?: HashMap<String, Result>().also { m ->
    KvStore.get("sourceCheck")?.let(Json::parse).asMap().forEach { (k, v) ->
      val r = v.asMap()
      State.entries.firstOrNull { it.name.equals(Json.text(r["state"]), true) }?.let { m[k] = Result(it, Json.text(r["stage"]), Json.text(r["message"]), (r["ms"] as? Number)?.toInt() ?: 0, ((r["at"] as? Number)?.toDouble()?.times(1000))?.toLong() ?: 0) }
    }
    store = m
  }
  val all: Map<String, Result> @Synchronized get() = map().toMap()
  @Synchronized fun set(id: String, r: Result?) { if (r == null) map().remove(id) else map()[id] = r }
  @Synchronized fun save(keep: Set<String>) {
    map().keys.retainAll(keep)
    KvStore.put("sourceCheck", Json.string(map().mapValues { (_, r) -> mapOf("state" to r.state.name.lowercase(), "stage" to r.stage, "message" to r.message, "ms" to r.ms, "at" to r.at / 1000.0) }))
  }

  fun words(s: BookSource): List<String> = (listOfNotNull(filled(s.rule("ruleSearch")["checkKeyWord"])) + if (s.type == 2) listOf("戀", "王") else listOf("我的", "重生")).take(2)
  fun sort(e: Throwable, s: BookSource, stage: String): Result {
    val m = e.say
    if (e is SiteCheck || NEED_PAGE in m || m.has("真人驗證|人机验证|驗證碼|验证码")) return Result(State.VERIFY, stage, m)
    if (s.canLogin && m.has("登[入錄录]|HTTP 40[13]|[Tt]oken|[Ll]ogin")) return Result(State.LOGIN, stage, m)
    return Result(State.FAIL, stage, m)
  }
  private suspend fun <T> limit(sec: Int, f: suspend () -> T): T { var out: Result2<T>? = null; withTimeoutOrNull(sec * 1000L) { out = Result2(f()) }; return (out ?: throw AppError("連線逾時")).v }
  private class Result2<T>(val v: T)
  /** 網站規定隔幾秒才能搜，就等一次 */
  private suspend fun search(w: WebBook, k: String): List<Book> = try { limit(30) { w.search(k) } } catch (e: SearchWait) { delay((e.seconds + 1) * 1000L); limit(30) { w.search(k) } }
  private fun offline(e: Throwable) = generateSequence(e) { it.cause }.take(4).any { it is java.net.UnknownHostException } && !Host.online()

  suspend fun run(s: BookSource, worker: ScriptWorker): Result {
    val w = WebBook(s, worker)
    val t0 = System.nanoTime()
    var stage = "搜尋"
    try {
      var found = emptyList<Book>()
      val can = s.searchUrl.isNotBlank()
      if (can) for (k in words(s)) if (found.isEmpty()) found = search(w, k)
      val searched = found.isNotEmpty()
      val ms = ((System.nanoTime() - t0) / 1_000_000).toInt()
      if (found.isEmpty() && s.exploreUrl.isNotBlank()) {
        stage = "發現"
        Discover.feeds(s, limit(30) { w.kinds(false) }).firstOrNull()?.let { x -> found = limit(30) { w.explore(x.url, 1) } }
      }
      if (found.isEmpty()) return Result(State.EMPTY, stage, "沒有找到任何書")
      var last: Exception? = null
      for (b in found.take(2)) try {
        currentCoroutineContext().ensureActive()
        stage = "目錄"
        val (i, l) = limit(40) { BookLoader.update(b, s, worker) }
        val c = l.firstOrNull() ?: throw AppError("目錄是空的")
        stage = "內文"
        val next = l.getOrNull(1)?.url
        val some = limit(30) { when (BookKind.of(i, s)) { 1, 4 -> w.raw(c, i).isNotBlank(); 2 -> w.images(c, i, next).isNotEmpty(); else -> w.content(c, i, next).isNotBlank() } }
        if (!some) throw AppError("內文是空的")
        if (!searched && can) return Result(State.EMPTY, "搜尋", "搜尋沒有結果，發現頁可以用", ms)
        return Result(State.OK, ms = ms)
      } catch (e: CancellationException) { throw e } catch (e: Exception) { if (e is SiteCheck || offline(e)) throw e; last = e }
      throw last!!
    } catch (e: CancellationException) { throw e } catch (e: Exception) {
      if (offline(e)) throw Offline()
      return sort(e, s, stage)
    }
  }
}
