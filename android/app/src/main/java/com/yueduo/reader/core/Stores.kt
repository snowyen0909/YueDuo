package com.yueduo.reader.core

/** 持久化鍵值表：書源變數、登入資訊、cache.put */
object KvStore {
  private val file = JsonFile("kv.json")
  private val data = HashMap<String, String>()
  /** 到期時間，秒 */
  private val expire = HashMap<String, Double>()

  @Synchronized fun load() {
    val j = file.load().asMap()
    data.clear(); expire.clear()
    j["data"].asMap().forEach { (k, v) -> data[k] = Json.text(v) }
    j["expire"].asMap().forEach { (k, v) -> (v as? Number)?.let { expire[k] = it.toDouble() } }
  }
  private fun save() = file.save { synchronized(this) { mapOf("data" to HashMap(data), "expire" to HashMap(expire)) } }
  @Synchronized fun get(k: String): String? {
    expire[k]?.let { if (it > 0 && System.currentTimeMillis() / 1000.0 > it) { data.remove(k); expire.remove(k) } }
    return data[k]
  }
  @Synchronized fun put(k: String, v: String?, seconds: Int = 0) {
    if (v == null) data.remove(k) else data[k] = v
    if (v != null && seconds > 0) expire[k] = System.currentTimeMillis() / 1000.0 + seconds else expire.remove(k)
    save()
  }
  @Synchronized fun all(prefix: String): Map<String, String> = data.filterKeys { it.startsWith(prefix) }
  @Synchronized fun export() = mapOf("data" to HashMap(data), "expire" to HashMap(expire))
  @Synchronized fun restore(j: Map<String, Any?>, skip: Set<String>) {
    j["data"].asMap().forEach { (k, v) -> if (k !in skip) data[k] = Json.text(v) }
    j["expire"].asMap().forEach { (k, v) -> if (k !in skip) (v as? Number)?.let { expire[k] = it.toDouble() } }
    save()
  }
}

/** 依主網域保存 Cookie（www.a.com 與 m.a.com 共用） */
object CookieStore {
  private val file = JsonFile("cookies.json")
  private val jar = HashMap<String, LinkedHashMap<String, String>>()
  private val twoLevel = setOf("com.cn", "net.cn", "org.cn", "gov.cn", "edu.cn", "com.tw", "org.tw", "net.tw", "idv.tw", "com.hk", "org.hk", "net.hk", "co.jp", "co.uk", "org.uk", "co.kr", "com.au", "com.sg", "com.my")

  @Synchronized fun load() { jar.clear(); file.load().asMap().forEach { (d, v) -> jar[d] = LinkedHashMap(v.asMap().mapValues { Json.text(it.value) }) } }
  private fun save() = file.save { synchronized(this) { jar.mapValues { HashMap(it.value) } } }

  fun domain(url: String): String {
    val h = (url.rx("^(?:[a-zA-Z][\\w+.-]*://)?([^/:?#]+)")?.get(1) ?: url).lowercase()
    if (h.has("^[\\d.]+$") || '.' !in h) return h
    val p = h.split('.').filter { it.isNotEmpty() }
    if (p.size <= 2) return h
    val last = p.takeLast(2).joinToString(".")
    return if (last in twoLevel) p.takeLast(3).joinToString(".") else last
  }
  fun parse(c: String): LinkedHashMap<String, String> {
    val o = LinkedHashMap<String, String>()
    for (p in c.split(';')) {
      val i = p.indexOf('=')
      if (i <= 0) continue
      val k = p.substring(0, i).trim()
      if (k.lowercase() in setOf("path", "domain", "expires", "max-age", "samesite")) continue
      o[k] = p.substring(i + 1).trim()
    }
    return o
  }
  fun format(m: Map<String, String>) = m.toSortedMap().entries.joinToString("; ") { "${it.key}=${it.value}" }
  fun merge(a: String, b: String) = format(parse(a) + parse(b))

  @Synchronized fun get(url: String) = format(jar[domain(url)] ?: emptyMap())
  @Synchronized fun key(url: String, k: String) = jar[domain(url)]?.get(k) ?: ""
  @Synchronized fun set(url: String, c: String) { jar.getOrPut(domain(url)) { LinkedHashMap() }.putAll(parse(c)); save() }
  @Synchronized fun replace(url: String, c: String) { jar[domain(url)] = parse(c); save() }
  @Synchronized fun remove(url: String) { jar.remove(domain(url)); save() }
  @Synchronized fun export(): Map<String, Any?> = jar.mapValues { HashMap(it.value) }
  @Synchronized fun restore(j: Map<String, Any?>) { j.forEach { (d, v) -> jar.getOrPut(d) { LinkedHashMap() }.putAll(v.asMap().mapValues { Json.text(it.value) }) }; save() }
  @Synchronized fun saveResponse(url: String, l: List<String>) {
    if (l.isEmpty()) return
    val m = jar.getOrPut(domain(url)) { LinkedHashMap() }
    for (one in l) {
      val first = one.substringBefore(';')
      val i = first.indexOf('=')
      if (i <= 0) continue
      val k = first.substring(0, i).trim()
      val v = first.substring(i + 1).trim()
      if (v.isEmpty() || v.lowercase() == "deleted" || one.has("max-age\\s*=\\s*(0|-\\d+)\\b", true)) m.remove(k) else m[k] = v
    }
    save()
  }
}

/** Legado 書源；沒用到的欄位原樣留在 raw */
class BookSource(val raw: Map<String, Any?>) {
  fun str(k: String) = Json.text(raw[k])
  val url = str("bookSourceUrl")
  val name = str("bookSourceName")
  val group = str("bookSourceGroup")
  val type = (raw["bookSourceType"] as? Number)?.toInt() ?: 0
  val enabled = raw["enabled"] as? Boolean ?: true
  val enabledExplore = raw["enabledExplore"] as? Boolean ?: true
  val searchUrl get() = str("searchUrl")
  val exploreUrl get() = str("exploreUrl")
  val loginUrl get() = str("loginUrl")
  val loginUi get() = str("loginUi")
  val jsLib = str("jsLib")
  val groups get() = group.parts("[,;，；]").map { it.trim() }.filter { it.isNotEmpty() }
  val canLogin get() = loginUrl.isNotEmpty() || loginUi.isNotEmpty()
  fun with(k: String, v: Any?) = BookSource(raw + (k to v))

  val headers: Map<String, String> get() = (raw["header"].let { it as? Map<*, *> ?: (it as? String)?.let(Json::lenient) }).asMap().mapValues { Json.text(it.value) }
  fun rule(k: String): Map<String, String> = (raw[k].let { it as? Map<*, *> ?: (it as? String)?.let(Json::parse) }).asMap().mapValues { Json.text(it.value) }
  /** 發現規則沒寫的欄位沿用搜尋規則 */
  val ruleExplore: Map<String, String> get() { val e = rule("ruleExplore").filter { it.value.isNotEmpty() }; val s = rule("ruleSearch"); return if ("bookList" !in e) s else s + e }

  companion object {
    fun parse(t: String): List<BookSource> = Json.parse(t.trim()).let { if (it is List<*>) it else listOf(it) }.mapNotNull { m -> m.asMap().takeIf { it.isNotEmpty() }?.let(::BookSource) }.filter { it.url.isNotEmpty() }
  }
}

/** 發現頁的項目：分類連結、下拉選單、文字框、按鈕 */
class ExploreKind(val title: String, val url: String, val type: String = "url", val action: String = "", val chars: List<String> = emptyList(), val default: String = "", private val viewName: String = "", /** 佔一行的比例，0 沒指定 */ val basis: Double = 0.0) {
  val isScriptLink: Boolean get() = url.trim().let { it.startsWith("{{") && it.endsWith("}}") && "{{page}}" !in it && "{{key}}" !in it }
  val isLink get() = type == "url" || type.isEmpty()
  val isCategory get() = isLink && url.isNotBlank() && !isScriptLink
  val label get() = viewName.ifEmpty { title }
  companion object {
    fun of(m: Map<String, Any?>): ExploreKind? {
      val t = Json.text(m["title"] ?: m["name"])
      if (t.isEmpty()) return null
      val st = m["style"].let { it as? Map<*, *> ?: (it as? String)?.let(Json::lenient) }.asMap()
      return ExploreKind(t, Json.text(m["url"]).replace("{\\{", "{{"), if (m["type"] == null) "url" else Json.text(m["type"]), Json.text(m["action"]),
        m["chars"].let { c -> if (c is List<*>) c.map { Json.text(it) } else if (c is String) c.split(',') else emptyList() }, Json.text(m["default"]), Json.text(m["viewName"]).cut("^'|'$"), (st["layout_flexBasisPercent"] as? Number)?.toDouble() ?: 0.0)
    }
  }
}

object BookKind {
  private fun String.any(vararg l: String) = l.any { it in this }
  /** 聚合書源在資料裡寫的類別 → 書的類型 */
  fun of(tab: String): Int? = when {
    tab.any("听书", "聽書", "有声", "有聲", "音频", "音頻", "广播剧", "廣播劇") -> 1
    tab.any("漫画", "漫畫") -> 2
    tab.any("短剧", "短劇", "视频", "視頻", "影视", "影視", "影片") -> 4
    tab.any("小说", "小說") -> 0
    else -> null
  }
  /** `data:;base64,{"tab":"听书",…}` 這種網址裡寫著的類別 */
  fun guess(b: Book): Int? = b.bookUrl.takeIf { it.startsWith("data:") }?.rx("^data:[^,]*?;base64,([^,]+)")?.get(1)?.let { of(Json.text(Json.parse(String(Bytes.base64(it))).asMap()["tab"])) }
  /** 該用哪種閱讀器開：使用者指定 > 已經知道 > 聚合書源的分類 > 書源本身的類型 */
  fun of(b: Book, s: BookSource?): Int = if (b.type != 0 || "type" in b.customFields || b.isLocal) b.type else guess(b) ?: (s?.type?.takeIf { it in setOf(1, 2, 4) } ?: 0)
  /** 腳本寫進 book.type 的值：舊版 0 文字 1 有聲 2 圖片 3／4 影片；新版位元旗標 8 文字 32 有聲 64 圖片 */
  fun script(t: Int): Int = if (t and 32 != 0) 1 else if (t and 64 != 0) 2 else if (t == 1 || t == 2) t else if (t == 3 || t and 4 != 0) 4 else 0
  val names = mapOf(0 to "小說", 1 to "有聲", 2 to "漫畫", 4 to "影片", LocalBook.PDF to "PDF")
}
