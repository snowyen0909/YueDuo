package com.yueduo.reader.core

/** 書源用得到的 JSONPath：.a、['a']、[0]、[-1]、[1:3]、[*]、.*、..a、[0,2]、[?(@.x == 'y')] */
object JsonPath {
  fun read(root: Any?, rule: String): List<Any> {
    var p = rule.trim()
    if (p.lowercase().startsWith("@json:")) p = p.drop(6).trim()
    if (!p.startsWith("$")) p = if (p.startsWith("[")) "$$p" else "$.$p"
    if (root == null) return emptyList()
    var cur: List<Any?> = listOf(root)
    var i = 1
    fun name(): String { val s = i; while (i < p.length && p[i] != '.' && p[i] != '[') i++; return p.substring(s, i) }
    fun get(l: List<Any?>, n: String) = l.mapNotNull { (it as? Map<*, *>)?.get(n) }
    while (i < p.length) {
      if (p[i] == '.') {
        i++
        if (i < p.length && p[i] == '.') {
          i++
          val all = cur.flatMap(::descend)
          if (i < p.length && p[i] == '[') { cur = all; continue }
          val n = name()
          cur = if (n == "*") all.flatMap(::children) else get(all, n)
          continue
        }
        val n = name()
        if (n.isEmpty()) continue
        cur = if (n == "*") cur.flatMap(::children) else if (n == "length()") cur.map { (it as? Collection<*>)?.size ?: (it as? Map<*, *>)?.size ?: Json.text(it).length } else get(cur, n)
      } else if (p[i] == '[') {
        val e = close(p, i) ?: return emptyList()
        val inner = p.substring(i + 1, e).trim()
        i = e + 1
        cur = cur.flatMap { bracket(it, inner) }
      } else cur = get(cur, name().ifEmpty { i++; "" })
    }
    val o = cur.filterNotNull()
    // 單一陣列結果直接展開（與 Jayway 相同）
    return (o.singleOrNull() as? List<*>)?.filterNotNull() ?: o
  }
  private fun close(p: String, from: Int): Int? {
    var depth = 0
    var q: Char? = null
    for (i in from until p.length) {
      val c = p[i]
      if (q != null) { if (c == q && p[i - 1] != '\\') q = null } else if (c == '\'' || c == '"') q = c else if (c == '[') depth++ else if (c == ']') { depth--; if (depth == 0) return i }
    }
    return null
  }
  private fun children(v: Any?): List<Any?> = (v as? List<*>) ?: (v as? Map<*, *>)?.values?.toList() ?: emptyList()
  private fun descend(v: Any?): List<Any?> = listOf(v) + children(v).flatMap(::descend)

  private fun bracket(v: Any?, s: String): List<Any?> {
    if (s == "*") return children(v)
    if (s.startsWith("?")) {
      var e = s.drop(1).trim()
      if (e.startsWith("(") && e.endsWith(")")) e = e.substring(1, e.length - 1)
      return children(v).filter { test(it, e) }
    }
    if (s.startsWith("'") || s.startsWith("\"")) return s.split(',').map { it.trim().trim('\'', '"') }.mapNotNull { (v as? Map<*, *>)?.get(it) }
    val l = v as? List<*> ?: return emptyList()
    if (':' in s) {
      val p = s.split(':').map { it.trim().toIntOrNull() }
      fun norm(x: Int?, d: Int) = (x?.let { if (it < 0) l.size + it else it } ?: d).coerceIn(0, l.size)
      val a = norm(p[0], 0)
      val b = norm(p[1], l.size)
      return if (a < b) (a until b step maxOf(p.getOrNull(2) ?: 1, 1)).map { l[it] } else emptyList()
    }
    return s.split(',').mapNotNull { it.trim().toIntOrNull() }.mapNotNull { l.getOrNull(if (it < 0) l.size + it else it) }
  }
  private fun test(v: Any?, e: String): Boolean {
    e.split("||").let { l -> if (l.size > 1) return l.any { test(v, it.trim()) } }
    e.split("&&").let { l -> if (l.size > 1) return l.all { test(v, it.trim()) } }
    fun value(t: String): Any? = if (t == "@") v else if (t.startsWith("@")) read(v, "$" + t.drop(1)).firstOrNull() else if (t.length > 1 && (t[0] == '\'' || t[0] == '"')) t.substring(1, t.length - 1) else Json.parse(t) ?: t
    val g = e.rx("^(.+?)\\s*(==|!=|<=|>=|=~|<|>)\\s*(.+)$") ?: return value(e.trim()) != null
    val a = value(g[1]!!.trim())
    val rt = g[3]!!.trim()
    if (g[2] == "=~") return Json.text(a).has(rt.trim('/'))
    val b = value(rt)
    if (a is Number && b is Number) return a.toDouble().compareTo(b.toDouble()).let { when (g[2]) { "==" -> it == 0; "!=" -> it != 0; "<" -> it < 0; ">" -> it > 0; "<=" -> it <= 0; else -> it >= 0 } }
    return (Json.text(a) == Json.text(b)) == (g[2] == "==")
  }
}
