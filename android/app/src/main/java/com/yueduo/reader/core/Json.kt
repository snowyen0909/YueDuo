package com.yueduo.reader.core

import java.math.BigDecimal
import java.math.BigInteger

/** 嚴格的 JSON 讀寫。系統內建的那個太寬鬆（隨便一段文字也當成字串），會讓規則誤判 */
object Json {
  private class Reader(val s: String) {
    var i = 0
    fun fail(): Nothing = throw IllegalArgumentException("JSON 第 $i 字")
    fun space() { while (i < s.length && (s[i] == ' ' || s[i] == '\n' || s[i] == '\r' || s[i] == '\t')) i++ }
    fun value(depth: Int): Any? {
      if (depth > 500) fail()
      space()
      if (i >= s.length) fail()
      return when (s[i]) {
        '{' -> {
          i++
          val m = LinkedHashMap<String, Any?>()
          space()
          if (s.getOrNull(i) == '}') { i++; return m }
          while (true) {
            space()
            if (s.getOrNull(i) != '"') fail()
            val k = text()
            space()
            if (s.getOrNull(i) != ':') fail()
            i++
            m[k] = value(depth + 1)
            space()
            when (s.getOrNull(i)) { ',' -> i++; '}' -> { i++; return m }; else -> fail() }
          }
          @Suppress("UNREACHABLE_CODE") m
        }
        '[' -> {
          i++
          val l = ArrayList<Any?>()
          space()
          if (s.getOrNull(i) == ']') { i++; return l }
          while (true) {
            l += value(depth + 1)
            space()
            when (s.getOrNull(i)) { ',' -> i++; ']' -> { i++; return l }; else -> fail() }
          }
          @Suppress("UNREACHABLE_CODE") l
        }
        '"' -> text()
        't' -> word("true", true)
        'f' -> word("false", false)
        'n' -> word("null", null)
        else -> number()
      }
    }
    fun word(w: String, v: Any?): Any? { if (!s.startsWith(w, i)) fail(); i += w.length; return v }
    fun number(): Any {
      val a = i
      if (s.getOrNull(i) == '-') i++
      if (s.getOrNull(i)?.let { it in '0'..'9' } != true || s[i] == '0' && s.getOrNull(i + 1)?.let { it in '0'..'9' } == true) fail()
      while (i < s.length && s[i] in '0'..'9') i++
      var real = false
      if (s.getOrNull(i) == '.') { real = true; i++; while (i < s.length && s[i] in '0'..'9') i++ }
      if (s.getOrNull(i) == 'e' || s.getOrNull(i) == 'E') { real = true; i++; if (s.getOrNull(i) == '+' || s.getOrNull(i) == '-') i++; while (i < s.length && s[i] in '0'..'9') i++ }
      val t = s.substring(a, i)
      return if (real) t.toDoubleOrNull() ?: fail() else t.toLongOrNull() ?: BigInteger(t)
    }
    fun text(): String {
      i++
      val a = i
      while (i < s.length && s[i] != '"' && s[i] != '\\') i++
      if (i < s.length && s[i] == '"') return s.substring(a, i++)
      val o = StringBuilder(s.substring(a, i))
      while (true) {
        if (i >= s.length) fail()
        val c = s[i++]
        if (c == '"') return o.toString()
        if (c != '\\') { o.append(c); continue }
        when (val e = s.getOrNull(i++) ?: fail()) {
          'n' -> o.append('\n'); 't' -> o.append('\t'); 'r' -> o.append('\r'); 'b' -> o.append('\b'); 'f' -> o.append('\u000C')
          '"', '\\', '/' -> o.append(e)
          'u' -> { if (i + 4 > s.length) fail(); o.append((s.substring(i, i + 4).toIntOrNull(16) ?: fail()).toChar()); i += 4 }
          else -> fail()
        }
      }
    }
  }
  /** 不是完整的 JSON 就回傳 null */
  fun parse(s: String): Any? = try { val r = Reader(s.trimStart('\uFEFF')); val v = r.value(0); r.space(); if (r.i == r.s.length) v else null } catch (_: IllegalArgumentException) { null }

  /** 書源常把選項寫成 JS 物件：鍵不加引號、單引號、中文引號 */
  fun lenient(text: String): Any? {
    parse(text)?.let { return it }
    var t = text.replace(Regex("[“”„‟″]"), "\"").replace(Regex("[‘’‚‛′]"), "'")
    t = t.sub("'((?:[^'\\\\]|\\\\.)*)'") { "\"" + (it[1] ?: "").replace("\"", "\\\"") + "\"" }
    t = t.sub("([{,]\\s*)([A-Za-z_$][\\w$-]*)\\s*:") { "${it[1]}\"${it[2]}\":" }
    t = t.sub(",\\s*([}\\]])") { it[1] ?: "" }
    return parse(t)
  }

  fun string(v: Any?): String = StringBuilder().also { write(it, v) }.toString()
  /** JS 字串常值也能直接用 */
  fun literal(s: String) = string(s)
  private fun write(o: StringBuilder, v: Any?) {
    when (v) {
      null -> o.append("null")
      is Boolean -> o.append(v)
      is Number -> o.append(text(v).let { if (v is Double && (v.isNaN() || v.isInfinite())) "null" else it })
      is Map<*, *> -> { o.append('{'); var first = true; for ((k, x) in v) { if (!first) o.append(','); first = false; write(o, k.toString()); o.append(':'); write(o, x) }; o.append('}') }
      is Iterable<*> -> { o.append('['); var first = true; for (x in v) { if (!first) o.append(','); first = false; write(o, x) }; o.append(']') }
      else -> {
        o.append('"')
        for (c in v.toString()) when {
          c == '"' -> o.append("\\\""); c == '\\' -> o.append("\\\\"); c == '\n' -> o.append("\\n"); c == '\r' -> o.append("\\r"); c == '\t' -> o.append("\\t")
          c < ' ' || c == '\u2028' || c == '\u2029' || c.isSurrogate() && false -> o.append("\\u%04x".format(c.code))
          else -> o.append(c)
        }
        o.append('"')
      }
    }
  }
  /** 好看的排版，匯出用 */
  fun pretty(v: Any?, pad: String = ""): String = when {
    v is Map<*, *> && v.isNotEmpty() -> v.entries.joinToString(",\n", "{\n", "\n$pad}") { "$pad  ${string(it.key.toString())}: ${pretty(it.value, "$pad  ")}" }
    v is List<*> && v.isNotEmpty() -> v.joinToString(",\n", "[\n", "\n$pad]") { "$pad  ${pretty(it, "$pad  ")}" }
    else -> string(v)
  }

  /** 值的文字：null 是空字串，整數不帶 .0 */
  fun text(v: Any?): String = when (v) {
    null -> ""
    is String -> v
    is Double -> if (v == Math.rint(v) && Math.abs(v) < 1e15) v.toLong().toString() else BigDecimal(v.toString()).let { if (Math.abs(v) in 1e-6..1e21) it.toPlainString() else v.toString() }
    is Float -> text(v.toDouble())
    is Map<*, *>, is Iterable<*> -> string(v)
    else -> v.toString()
  }
}
fun toJson(v: Any?): String = Json.string(v)

/** 有內容才回傳 */
fun filled(v: Any?): String? = Json.text(v).trim().ifEmpty { null }

// MARK: 正則的簡寫（群組沒對到是 null）

private val IC = RegexOption.IGNORE_CASE
fun MatchResult.list(): List<String?> = List(groups.size) { groups[it]?.value }
fun String.rx(p: String, i: Boolean = false): List<String?>? = (if (i) Rx.make(p, IC) else Rx.make(p))?.find(this)?.list()
fun String.has(p: String, i: Boolean = false): Boolean = (if (i) Rx.make(p, IC) else Rx.make(p))?.containsMatchIn(this) == true
fun String.sub(p: String, i: Boolean = false, f: (List<String?>) -> String): String = (if (i) Rx.make(p, IC) else Rx.make(p))?.replace(this) { f(it.list()) } ?: this
fun String.cut(p: String, i: Boolean = false): String = sub(p, i) { "" }
fun String.parts(p: String): List<String> = Rx.make(p)?.split(this) ?: listOf(this)
