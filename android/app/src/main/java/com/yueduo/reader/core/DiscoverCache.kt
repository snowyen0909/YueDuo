package com.yueduo.reader.core

import java.util.Calendar

/** 綜合發現記住的東西：各書源的欄目（下次打開不用重新載入），還有最近一直連不上的書源 */
class DiscoverCache(name: String) {
  /** 連續失敗幾次、最後一次是什麼時候 */
  private class Bad(val count: Int, val at: Long)
  private val file = JsonFile(name)
  private val kinds = HashMap<String, Map<String, Any?>>()
  private val bad = HashMap<String, Bad>()
  /** 上次有書源連得上 */
  private var good = 0L

  init {
    val j = file.load().asMap()
    j["kinds"].asMap().forEach { (k, v) -> kinds[k] = v.asMap() }
    j["bad"].asMap().forEach { (k, v) -> v.asList().mapNotNull { it as? Number }.let { if (it.size == 2) bad[k] = Bad(it[0].toInt(), it[1].toLong()) } }
  }
  private fun save() = file.save { synchronized(this) { mapOf("kinds" to HashMap(kinds), "bad" to bad.mapValues { listOf(it.value.count, it.value.at) }) } }

  /** [hash] 變了就是書源改過，要重新載入 */
  @Synchronized fun feeds(s: BookSource, hash: String, now: Long = System.currentTimeMillis()): List<Discover.Feed>? {
    val k = kinds[s.url] ?: return null
    if (k["h"] != hash || now - ((k["t"] as? Number)?.toLong() ?: 0) > WEEK) return null
    return k["v"].asList().mapNotNull { x ->
      val l = x.asList().map { Json.text(it) }
      if (l.size != 4) null else Discover.Feed(s, l[0], l[1], l[2].split(',').mapNotNull { n -> Discover.Section.entries.firstOrNull { it.name == n } }.toSet(), l[3])
    }
  }
  @Synchronized fun put(s: BookSource, hash: String, l: List<Discover.Feed>, now: Long = System.currentTimeMillis()) {
    kinds[s.url] = mapOf("h" to hash, "t" to now, "v" to l.map { f -> listOf(f.title, f.url, f.sections.joinToString(",") { it.name }, f.key) })
    save()
  }

  @Synchronized fun ok(u: String, now: Long = System.currentTimeMillis()) { good = now; if (bad.remove(u) != null) save() }
  /** 別的書源都還連得上才算它的錯（不是手機沒網路）；十分鐘內只算一次 */
  @Synchronized fun fail(u: String, now: Long = System.currentTimeMillis()) {
    val b = bad[u]
    if (now - good > 60_000 || b != null && now - b.at < 600_000) return
    bad[u] = Bad((b?.count ?: 0) + 1, now)
    save()
  }
  /** 連續失敗三次就先跳過三天，到期再試；null 是沒有跳過 */
  @Synchronized fun until(u: String, now: Long = System.currentTimeMillis()): Long? = bad[u]?.takeIf { it.count >= 3 && now < it.at + REST }?.let { it.at + REST }
  fun note(u: String) = until(u)?.let { t -> Calendar.getInstance().apply { timeInMillis = t }.let { "一直連不上，先跳過到 ${it.get(Calendar.MONTH) + 1}/${it.get(Calendar.DAY_OF_MONTH)}" } }
  /** 使用者重新打開、或檢測通過的 */
  @Synchronized fun revive(u: Set<String>) { if (bad.keys.removeAll(u)) save() }

  companion object {
    val shared by lazy { DiscoverCache("discover.json") }
    private const val WEEK = 7 * 86_400_000L
    private const val REST = 3 * 86_400_000L
  }
}

/** 先載入幾個書源；往下滑再補 */
const val DISCOVER_FIRST = 15
const val DISCOVER_STEP = 10

/** 今天載入書源的順序：書架上用過的優先，其他的每天換一批上來；一直連不上的先跳過 */
fun Discover.order(l: List<BookSource>, shelf: List<Book>, day: Int = day(), skip: (String) -> Boolean = { DiscoverCache.shared.until(it) != null }): List<BookSource> {
  val n = shelf.groupingBy { it.origin }.eachCount()
  val live = l.filter { !skip(it.url) }
  val used = live.filter { it.url in n }.sortedByDescending { n[it.url] }.take(10)
  val have = used.map { it.url }.toSet()
  val rest = live.filter { it.url !in have }
  if (rest.size + used.size <= DISCOVER_FIRST) return used + rest
  val k = day * 5 % rest.size
  return used + rest.drop(k) + rest.take(k)
}

/** 畫面要用的都先分好。書源一多，一邊畫一邊翻會卡住，所以在背景算。[by]：照順序，一個書源一組 */
class DiscoverBoard(val type: Int = -1, val version: Int = -1, by: List<List<Discover.Feed>> = emptyList()) {
  val feeds = by.flatten()
  /** 每個書源各出一個最能代表的欄目：先推薦、再榜單，都沒有就第一個 */
  val lead = by.mapNotNull { l -> l.firstOrNull { it.has(Discover.Section.PICK) } ?: l.firstOrNull { it.has(Discover.Section.RANK) } ?: l.firstOrNull() }
  val ranks = by.mapNotNull { l -> l.firstOrNull { it.has(Discover.Section.RANK) } }
  val picks = Discover.picks(feeds)
  val done = feeds.filter { it.has(Discover.Section.DONE) }
  val fresh = feeds.filter { it.has(Discover.Section.FRESH) }
  val rank = feeds.filter { it.has(Discover.Section.RANK) }
  val cats = Discover.grouped(feeds.filter { it.has(Discover.Section.CATEGORY) })
  /** 沒有新書、完本欄目時，從分類和榜單裡挑；各書源輪流，免得都抓同一家 */
  val pool = by.map { l -> l.filter { !it.has(Discover.Section.DONE) }.sortedBy { !it.has(Discover.Section.CATEGORY) } }.let { p -> (0 until (p.maxOfOrNull { it.size } ?: 0)).flatMap { i -> p.mapNotNull { it.getOrNull(i) } } }
}
