package com.yueduo.reader.core

import kotlin.random.Random

/** 淨化規則，格式同 Legado */
data class ReplaceRule(val id: Long, val name: String = "", val group: String = "", val pattern: String = "", val replacement: String = "", val scope: String = "", val title: Boolean = false, val content: Boolean = true, val enabled: Boolean = true, val isRegex: Boolean = false, val order: Int = 0,
  /** 沒用到的欄位原樣留著 */ private val raw: Map<String, Any?> = emptyMap()) {
  enum class Kind { BOOK, SOURCE, GLOBAL }
  fun json(): Map<String, Any?> = raw + mapOf("id" to id, "name" to name, "group" to group, "pattern" to pattern, "replacement" to replacement, "scope" to scope, "scopeTitle" to title, "scopeContent" to content, "isEnabled" to enabled, "isRegex" to isRegex, "order" to order)
  val scopes get() = scope.parts("[,;，；\\n]").map { it.trim() }.filter { it.isNotEmpty() }
  val kind get() = if (scopes.isEmpty()) Kind.GLOBAL else if (scopes.any { "://" in it }) Kind.SOURCE else Kind.BOOK
  val groups get() = group.parts("[,，]").map { it.trim() }.filter { it.isNotEmpty() }
  val regex get() = Rx.make(pattern, RegexOption.MULTILINE)
  val valid get() = !isRegex || regex != null
  fun applies(b: Book) = scopes.let { s -> s.isEmpty() || s.any { it == b.name || it == b.origin || "://" in it && b.origin.startsWith(it) } }
  fun apply(s: String): String {
    if (pattern.isEmpty()) return s
    if (!isRegex) return s.replace(pattern, replacement)
    val r = regex ?: return s
    return r.replace(s) { m -> replacement.sub("\\$(\\d+)") { d -> d[1]!!.toIntOrNull()?.takeIf { it < m.groups.size }?.let { m.groups[it]?.value ?: "" } ?: d[0]!! } }
  }
  companion object {
    fun newId() = System.currentTimeMillis() * 1000 + Random.nextInt(1000)
    fun of(m: Map<String, Any?>): ReplaceRule {
      fun flag(k: String, d: Boolean) = m[k]?.let { Json.text(it) in setOf("1", "true") } ?: d
      fun s(k: String) = Json.text(m[k])
      return ReplaceRule((m["id"] as? Number)?.toLong() ?: newId() + Random.nextInt(100_000), s("name"), s("group"), s("pattern"), s("replacement"), s("scope"), flag("scopeTitle", false), flag("scopeContent", true), flag("isEnabled", true), flag("isRegex", false), ((m["order"] ?: m["serialNumber"]) as? Number)?.toInt() ?: 0, m)
    }
  }
}

object ReplaceRules {
  @Volatile private var cache: List<ReplaceRule>? = null
  val all: List<ReplaceRule> get() = cache ?: Backup.part("replaceRules").asList().map { ReplaceRule.of(it.asMap()) }.filter { it.pattern.isNotEmpty() }.sortedBy { it.order }.also { cache = it }
  fun reload() { cache = null }
  fun save(l: List<ReplaceRule>) { Backup.setPart("replaceRules", l.map { it.json() }); reload() }
  fun put(r: ReplaceRule) = save(if (all.any { it.id == r.id }) all.map { if (it.id == r.id) r else it } else all + r)
  val groups get() = all.flatMap { it.groups }.distinct()
  /** 同編號或同名同規則的覆蓋；回傳匯入幾條，不是規則就是 0 */
  fun add(t: String): Int {
    val l = Json.parse(t.trim()).let { if (it is List<*>) it else listOf(it) }.map { it.asMap() }.filter { filled(it["pattern"]) != null }.map(ReplaceRule::of)
    if (l.isEmpty()) return 0
    val o = all.toMutableList()
    for (r in l) o.indexOfFirst { it.id == r.id || it.name == r.name && it.pattern == r.pattern }.let { if (it >= 0) o[it] = r else o += r }
    save(o)
    return l.size
  }
  fun export(l: List<ReplaceRule>) = Json.pretty(l.map { it.json() })

  private fun active(b: Book) = all.filter { it.enabled && it.applies(b) }
  fun title(b: Book, t: String) = active(b).filter { it.title }.fold(t) { s, r -> r.apply(s) }
  fun content(b: Book, l: List<Block>, raw: Boolean = false): List<Block> {
    val rs = active(b).filter { it.content }
    if (rs.isEmpty()) return l
    val out = ArrayList<Block>()
    val run = ArrayList<String>()
    fun flush() {
      if (run.isEmpty()) return
      val t = rs.fold(run.joinToString("\n")) { s, r -> r.apply(s) }
      if (raw) t.split('\n').mapTo(out) { Block.Text(it) } else out += ChapterStore.blocks(HtmlText.lines(t))
      run.clear()
    }
    for (x in l) if (x is Block.Text) run += x.s else { flush(); out += x }
    flush()
    return out
  }
}

/** TXT 目錄規則（相容 Legado 的 txtTocRule）：用正則找出章節標題來拆章 */
data class TocRule(val name: String, val rule: String, val replacement: String = "", val example: String = "", val enabled: Boolean = true, val id: Long = ReplaceRule.newId(), val titleJs: String = "") {
  /** 沒有正則：按長度分段 */
  val bySize get() = rule.isBlank()
  val regex: Regex? get() = if (bySize) null else Rx.make(rule, RegexOption.MULTILINE)
  val valid get() = bySize || regex != null
  fun json(n: Int) = mapOf("id" to id, "name" to name, "rule" to rule, "replacement" to replacement, "example" to example, "enable" to enabled, "serialNumber" to n) + if (titleJs.isEmpty()) emptyMap() else mapOf("titleJs" to titleJs)

  /** 找到的標題與位置；標題依 replacement、titleJs 改寫 */
  fun titles(text: String): List<Pair<IntRange, String>> {
    val l = (regex?.findAll(text) ?: emptySequence()).mapNotNull { m ->
      val t = m.value.trim()
      if (t.isEmpty()) null else m.range to if (replacement.isEmpty()) t else replacement.replace(Regex("\\$(\\d)")) { d -> m.groupValues.getOrElse(d.groupValues[1].toInt()) { "" } }.trim()
    }.toList()
    if (titleJs.isBlank() || l.isEmpty()) return l
    val js = QuickJs { "null" }
    try { return l.map { (r, t) -> r to runCatching { js.set("result", t); js.eval(titleJs).trim() }.getOrDefault("").let { if (it.isEmpty() || it == "undefined" || it == "null") t else it } } } finally { js.close() }
  }
}

object TocRules {
  val builtin = TocRule("內建（繁簡通用）",
    "^[ \\t　]*(?:第[0-9０-９零〇一二两兩三四五六七八九十百千万萬]+[章节節回卷集部篇話话幕][^\\n]{0,30}|(?:chapter|Chapter|CHAPTER)\\s*\\d+[^\\n]{0,30}|(?:序章|序言|序|楔子|引子|前言|尾声|尾聲|后记|後記|終章|终章|番外)[^\\n]{0,24})[ \\t　]*$",
    example = "第一章 起點\n第十二回　終局\nChapter 3 Home", id = 0)
  val defaults: List<TocRule> by lazy { listOf(builtin) + parse(runCatching { Res.open("txt_toc_rules.json").bufferedReader().readText() }.getOrDefault("[]")) }
  val all: List<TocRule> get() = (Backup.part("txtTocRules") as? List<*>)?.let(::sorted) ?: defaults
  fun save(l: List<TocRule>?) = Backup.setPart("txtTocRules", l?.mapIndexed { i, r -> r.json(i) })

  private fun sorted(l: List<Any?>) = l.map { it.asMap() }.filter { it["rule"] != null || it["name"] != null }.sortedBy { (it["serialNumber"] as? Number)?.toInt() ?: 0 }.map {
    TocRule(Json.text(it["name"]), Json.text(it["rule"]), Json.text(it["replacement"]), Json.text(it["example"]), it["enable"] as? Boolean ?: true, (it["id"] as? Number)?.toLong() ?: (ReplaceRule.newId() + Random.nextInt(100_000)), Json.text(it["titleJs"]))
  }
  fun parse(t: String): List<TocRule> = sorted(Json.parse(t.trim()).let { if (it is List<*>) it else listOf(it) })
  /** 同名的覆蓋；回傳新增與更新數 */
  fun add(t: String): Pair<Int, Int>? {
    val l = parse(t).ifEmpty { return null }
    val o = all.toMutableList()
    var a = 0
    for (r in l) o.indexOfFirst { it.name == r.name }.let { if (it >= 0) o[it] = r.copy(id = o[it].id) else { o += r; a++ } }
    save(o)
    return a to l.size - a
  }
  fun export() = Json.pretty(all.mapIndexed { i, r -> r.json(i) })
  /** 在書的前段找到最多標題的那條（至少 2 個） */
  fun pick(text: String): TocRule? {
    val s = text.take(300_000)
    return all.ifEmpty { listOf(builtin) }.filter { it.enabled }.map { it to (it.regex?.findAll(s)?.count() ?: 0) }.filter { it.second > 1 }.maxByOrNull { it.second }?.first
  }
}
