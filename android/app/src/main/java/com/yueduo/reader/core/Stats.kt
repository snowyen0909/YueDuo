package com.yueduo.reader.core

import java.util.Calendar

/** 每天讀了多久、幾章、幾頁、哪些書；格式與 iOS 版相同。全部在主執行緒呼叫 */
object ReadingStats {
  class Day(var seconds: Int = 0, var chapters: Int = 0, var pages: Int = 0, val books: MutableMap<String, Int> = mutableMapOf()) {
    val active get() = seconds >= 60 || chapters > 0 || pages >= 3
    fun json() = mapOf("s" to seconds, "c" to chapters, "p" to pages, "b" to books.toMap())
  }
  private val file = JsonFile("stats.json")
  val days = mutableMapOf<String, Day>()
  /** 書的網址 → 書名、作者、封面、書源 */
  val names = mutableMapOf<String, List<String>>()
  private val last = mutableMapOf<String, Long>()
  private var book: String? = null
  /** 有聲書離開播放頁還在播：別的書看完後換它繼續算 */
  private var behind: Book? = null
  private var tickAt = 0L
  private var touched = 0L
  /** App 是否在前景 */
  var foreground = true
  /** 正在朗讀或播放：關螢幕、沒翻頁也算 */
  var playing = false

  private fun int(v: Any?) = (v as? Number)?.toInt() ?: 0
  fun load() {
    val j = file.load().asMap()
    for ((k, v) in j["days"].asMap()) days[k] = day(v)
    for ((k, v) in j["names"].asMap()) names[k] = v.asList().map { Json.text(it) }
    for ((k, v) in j["last"].asMap()) last[k] = (v as? Number)?.toLong() ?: 0
  }
  fun json(): Map<String, Any?> = mapOf("days" to days.mapValues { it.value.json() }, "names" to names.toMap(), "last" to last.toMap())
  private fun save() { val s = json(); file.save { s } }
  /** 還原備份：同一天取讀得比較久的 */
  fun merge(j: Map<String, Any?>) {
    for ((k, v) in j["days"].asMap()) { val d = day(v); if (d.seconds > (days[k]?.seconds ?: -1)) days[k] = d }
    for ((k, v) in j["names"].asMap()) names.getOrPut(k) { v.asList().map { Json.text(it) } }
    for ((k, v) in j["last"].asMap()) last[k] = maxOf(last[k] ?: 0, (v as? Number)?.toLong() ?: 0)
    save()
  }
  private fun day(v: Any?) = v.asMap().let { d -> Day(int(d["s"]), int(d["c"]), int(d["p"]), d["b"].asMap().mapValues { int(it.value) }.toMutableMap()) }
  fun key(c: Calendar) = "%d-%02d-%02d".format(c[Calendar.YEAR], c[Calendar.MONTH] + 1, c[Calendar.DAY_OF_MONTH])
  private fun today() = days.getOrPut(key(Calendar.getInstance())) { Day() }

  fun start(b: Book) {
    tick()
    book = null
    behind?.let { playing = it.bookUrl == b.bookUrl }
    if (Prefs.bool("incognito")) return
    book = b.bookUrl
    val now = System.currentTimeMillis()
    tickAt = now
    touched = now
    names[b.bookUrl] = listOf(b.name, b.author, b.coverUrl, b.origin, "${b.type}")
    last[b.bookUrl] = now
    today().books.getOrPut(b.bookUrl) { 0 }
  }
  fun stop() { tick(); book = null; save(); behind?.let(::start) }
  /** 在背景播的有聲書；正在看別的書時只算看的那本 */
  fun background(b: Book?) {
    behind = b
    if (b == null) return
    if (book == null) start(b) else if (book == b.bookUrl) { tick(); playing = true }
  }
  fun isOn(b: Book) = book == b.bookUrl
  fun page() = count { it.pages++ }
  fun chapter() = count { it.chapters++ }
  private fun count(f: (Day) -> Unit) {
    tick()
    touched = System.currentTimeMillis()
    if (book != null) f(today())
    save()
  }
  /** 五分鐘沒翻頁就不算（朗讀、播放除外）；一次最多算 1 分鐘 */
  fun tick() {
    val now = System.currentTimeMillis()
    val from = tickAt
    tickAt = now
    val b = book ?: return
    if (!playing && (!foreground || now - touched > 300_000)) return
    val s = ((now - from) / 1000).toInt().coerceIn(0, 60)
    if (s == 0) { tickAt = from; return }
    today().let { it.seconds += s; it.books[b] = (it.books[b] ?: 0) + s }
    save()
  }
  class Entry(val url: String, val seconds: Int, val last: Long)
  var onChange: () -> Unit = {}
  /** 每本書讀了幾秒；沒有閱讀紀錄的 last 是 0 */
  fun totals(): List<Entry> {
    val t = HashMap<String, Int>()
    for (d in days.values.toList()) for ((k, v) in d.books.toMap()) t[k] = (t[k] ?: 0) + v
    return t.map { Entry(it.key, it.value, last[it.key] ?: 0) }
  }
  /** 最近讀的在前 */
  fun history(): List<Entry> {
    val t = HashMap<String, Int>()
    for (d in days.values) for ((k, v) in d.books) t[k] = (t[k] ?: 0) + v
    return last.map { Entry(it.key, t[it.key] ?: 0, it.value) }.sortedByDescending { it.last }
  }
  fun removeHistory(u: String) { last.remove(u); save(); onChange() }
  fun clearHistory() { last.clear(); save(); onChange() }
  fun clearStats() { days.clear(); save(); onChange() }
  val longest: Int
    get() {
      val f = java.text.SimpleDateFormat("yyyy-MM-dd", java.util.Locale.US).apply { timeZone = java.util.TimeZone.getTimeZone("UTC") }
      var best = 0
      var n = 0
      var prev = 0L
      for (d in days.filter { it.value.active }.keys.mapNotNull { runCatching { f.parse(it)!!.time / 86_400_000 }.getOrNull() }.sorted()) { n = if (n > 0 && d == prev + 1) n + 1 else 1; best = maxOf(best, n); prev = d }
      return best
    }
  val streak: Int
    get() {
      val c = Calendar.getInstance()
      if (days[key(c)]?.active != true) c.add(Calendar.DAY_OF_MONTH, -1)
      var n = 0
      while (days[key(c)]?.active == true) { n++; c.add(Calendar.DAY_OF_MONTH, -1) }
      return n
    }
}
