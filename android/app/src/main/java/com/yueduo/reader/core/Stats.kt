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
  private val names = mutableMapOf<String, List<String>>()
  private val last = mutableMapOf<String, Long>()
  private var book: String? = null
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
    if (Prefs.bool("incognito")) return
    book = b.bookUrl
    val now = System.currentTimeMillis()
    tickAt = now
    touched = now
    names[b.bookUrl] = listOf(b.name, b.author, b.coverUrl, b.origin, "${b.type}")
    last[b.bookUrl] = now
    today().books.getOrPut(b.bookUrl) { 0 }
  }
  fun stop() { tick(); book = null; save() }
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
  val streak: Int
    get() {
      val c = Calendar.getInstance()
      if (days[key(c)]?.active != true) c.add(Calendar.DAY_OF_MONTH, -1)
      var n = 0
      while (days[key(c)]?.active == true) { n++; c.add(Calendar.DAY_OF_MONTH, -1) }
      return n
    }
}
