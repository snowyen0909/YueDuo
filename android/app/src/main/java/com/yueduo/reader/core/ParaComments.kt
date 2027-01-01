package com.yueduo.reader.core

/** 段落末尾的段評氣泡 */
data class ParaComment(val count: String, val url: String, val title: String) {
  val shown: String get() { val c = count.trim(); val n = c.toIntOrNull() ?: return c.ifEmpty { "評" }; return if (n > 999) "999+" else "$n" }
}
/** 獨立成行的評論卡片（神評論／本章說） */
data class CommentCard(val url: String, val title: String, val subtitle: String = "", val image: String = "") {
  val label get() = if (title == "段评" || title == "段評") "查看神評論" else title
}

/** 書源送來的段評／神評論，先轉成純文字標記留在正文裡（格式與 iOS 版相同，離線章節互通）。
 *  網址用 Base64URL 存，免得被簡繁轉換改壞 */
object ParaComments {
  private const val INLINE = "⟦CMT\\|([^|⟧]*)\\|([^|⟧]+)\\|([^⟧]*)⟧"
  private const val ANY = "⟦CMT(?:_CARD)?\\|[^⟧]*⟧"
  private const val CARD = "^[\\s\\u3000\\u00A0]*⟦CMT_CARD\\|([^|⟧]+)\\|([^|⟧]*)\\|([^|⟧]*)\\|([^⟧]*)⟧[\\s\\u3000\\u00A0]*$"
  private fun enc(s: String) = Bytes.base64(s.toByteArray()).replace('+', '-').replace('/', '_')
  private fun dec(s: String?) = if (s.isNullOrEmpty()) "" else String(Bytes.base64(s)).replace("¶", "&para")
  private fun clean(s: String) = s.replace("|", " ").replace("⟧", "").replace("\n", " ").trim()
  fun encode(c: ParaComment) = "⟦CMT|${clean(c.count)}|${enc(c.url)}|${clean(c.title)}⟧"
  fun encode(c: CommentCard) = "⟦CMT_CARD|${enc(c.url)}|${clean(c.title)}|${clean(c.subtitle)}|${enc(c.image)}⟧"

  /** 整個 HTML5 解碼會把網址裡的 `&para_index` 變成 `¶`，所以只還原標準的幾個 */
  private fun unescape(s: String) = if ('&' !in s) s else listOf("&quot;" to "\"", "&#34;" to "\"", "&#39;" to "'", "&apos;" to "'", "&lt;" to "<", "&gt;" to ">", "&amp;" to "&").fold(s) { a, r -> a.replace(r.first, r.second) }
  private fun attr(a: String, n: String) = (a.rx("$n\\s*=\\s*\"([^\"]*)\"", true)?.get(1) ?: a.rx("$n\\s*=\\s*'([^']*)'", true)?.get(1))?.let(::unescape)
  private fun web(u: String) = u.startsWith("http://") || u.startsWith("https://")
  /** `java.showReadingBrowser('url','title')`、`showCmt('url','src','title')` 之類 */
  private fun action(t: String): Pair<String, String>? {
    val s = unescape(t)
    val l = Regex("['\"]([^'\"]*)['\"]").findAll(s.rx("(?:showReadingBrowser|startBrowserDp|startBrowser|showBrowser|showCmt)\\s*\\(([^)]*)\\)", true)?.get(1) ?: s).map { it.groupValues[1].trim() }.toList()
    val u = l.firstOrNull()?.takeIf(::web) ?: return null
    return u to if (l.size >= 3) (l[1] + l[2]).trim() else l.getOrElse(1) { "" }
  }
  /** SVG 小圖裡寫的字（數量或副標） */
  private fun svg(src: String): String {
    if (!src.startsWith("data:image/svg+xml") || "base64," !in src) return ""
    return Regex("<text\\b[^>]*>([\\s\\S]*?)</text>", RegexOption.IGNORE_CASE).findAll(String(Bytes.base64(src.substringAfter("base64,").substringBefore(',')))).map { unescape(it.groupValues[1].cut("<[^>]+>")).replace(Regex("\\s+"), " ").trim() }.filter { it.isNotEmpty() }.joinToString(" · ")
  }
  private fun raster(s: String) = s.trim().let { t -> val l = t.lowercase(); if (!web(l) || l.substringBefore('?').endsWith(".svg") || "review_svg" in l) "" else t }

  /** 要在去掉 HTML 標籤之前呼叫 */
  fun preprocess(html: String): String {
    var h = html
    if (h.contains("<comment", true)) h = h.sub("<comment\\b([^>]*?)/?>(?:</comment>)?", true) { g ->
      val a = g[1] ?: ""
      val n = (attr(a, "count") ?: "").trim().ifEmpty { "評" }
      val p = attr(a, "onPress")?.let(::action)
      val u = p?.first ?: attr(a, "ident")?.takeIf(::web)
      if (u == null) "" else encode(ParaComment(n, u, p?.second?.ifEmpty { null } ?: "段評"))
    }
    if (!h.has("onPress|showCmt\\(|showReadingBrowser\\(|startBrowser\\(", true)) return h
    for ((tag, _) in HtmlText.images(h, true)) {
      val src = (attr(tag, "src") ?: "").trim()
      val p = attr(tag, "onPress")?.let(::action)
      if (p != null) {
        h = h.replace(tag, "\n" + encode(CommentCard(p.first, p.second.ifEmpty { if ("get_review" in p.first) "本章說" else "神評論" }, svg(src), raster(src))) + "\n")
      } else if (tag.has("showCmt\\(|showReadingBrowser\\(|startBrowser\\(")) action(tag)?.let { (u, t) ->
        val title = t.ifEmpty { "段評" }
        val text = svg(src)
        h = h.replace(tag, if (unescape(tag).has("['\"]style['\"]\\s*:\\s*['\"]text['\"]", true)) encode(ParaComment(text.ifEmpty { "評" }, u, title)) else "\n" + encode(CommentCard(u, title, text, raster(src.substringBefore(",{")))) + "\n")
      }
    }
    return h
  }
  fun card(line: String): CommentCard? {
    if ("⟦CMT_CARD|" !in line) return null
    val g = line.rx(CARD) ?: return null
    val u = dec(g[1])
    return if (u.isEmpty()) null else CommentCard(u, g[2]!!.trim().ifEmpty { "評論" }, g[3]!!.trim(), dec(g[4]))
  }
  /** 標記換成等長的空白：朗讀不唸，位置不變 */
  fun mask(s: String) = if ("⟦CMT" !in s) s else s.sub(ANY) { " ".repeat(it[0]!!.length) }
  fun strip(s: String) = if ("⟦CMT" !in s) s else s.cut(ANY)
  /** 乾淨正文是原字串的前綴，位置不會跑掉 */
  fun split(line: String): Pair<String, ParaComment?> {
    if ("⟦CMT|" !in line) return line to null
    val g = line.rx(INLINE) ?: return line to null
    val u = dec(g[2])
    return line.cut(INLINE).trimEnd() to if (u.isEmpty()) null else ParaComment(g[1]!!.trim().ifEmpty { "評" }, u, g[3]!!.trim().ifEmpty { "段評" })
  }
}
