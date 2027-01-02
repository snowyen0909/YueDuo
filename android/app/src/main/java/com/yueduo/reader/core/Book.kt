package com.yueduo.reader.core

/** 欄位名稱與 iOS 版相同，備份可以互通 */
data class Book(
  val name: String = "", val author: String = "", val bookUrl: String = "", val tocUrl: String = "", val coverUrl: String = "", val intro: String = "", val kind: String = "",
  val lastChapter: String = "", val origin: String = "", val originName: String = "",
  val durChapterIndex: Int = 0, val durChapterTitle: String = "",
  /** 共用的位置算法：正文每段前有兩個全形空白、段落間一個換行（換算見 ChapterLayout） */
  val durChapterPos: Int = 0,
  val type: Int = 0, val totalChapters: Int = 0,
  /** 毫秒 */
  val lastReadTime: Long = 0,
  /** 書架資料夾，空字串＝不在資料夾裡 */
  val group: String = "",
  val customFields: List<String> = emptyList(),
  /** 書源給的字數，只在發現頁判斷用，不存檔 */
  val wordCount: String = "",
  /** 加入書架、上次查到新章節的時間（毫秒）；0＝不知道 */
  val addTime: Long = 0, val updateTime: Long = 0,
) {
  val id get() = "$origin|$bookUrl"
  val isLocal get() = origin == "local"
  val isEpub get() = isLocal && bookUrl.lowercase().endsWith(".epub")
  val isPdf get() = isLocal && (type == LocalBook.PDF || bookUrl.lowercase().endsWith(".pdf"))
  val isTxt get() = isLocal && originName.uppercase().endsWith("TXT")
  /** PDF 只有一章，用章數算不出來，不顯示 */
  val percent get() = if (isPdf) 0.0 else if (totalChapters > 0) minOf((durChapterIndex + 1).toDouble() / totalChapters, 1.0) else 0.0

  fun json(): Map<String, Any?> = buildMap {
    put("name", name); put("author", author); put("bookUrl", bookUrl); put("tocUrl", tocUrl); put("coverUrl", coverUrl); put("intro", intro); put("kind", kind)
    put("lastChapter", lastChapter); put("origin", origin); put("originName", originName); put("durChapterIndex", durChapterIndex); put("durChapterTitle", durChapterTitle)
    put("durChapterPos", durChapterPos); put("type", type); put("totalChapters", totalChapters); put("lastReadTime", lastReadTime); put("group", group)
    if (customFields.isNotEmpty()) put("customFields", customFields)
    if (addTime > 0) put("addTime", addTime)
    if (updateTime > 0) put("updateTime", updateTime)
  }

  companion object {
    fun of(d: Map<String, Any?>): Book {
      fun s(k: String) = Json.text(d[k])
      fun n(k: String) = (d[k] as? Number)?.toLong() ?: 0
      return Book(
        s("name"), s("author"), s("bookUrl"), s("tocUrl"), s("coverUrl"), s("intro"), s("kind"), s("lastChapter"), s("origin"), s("originName"),
        n("durChapterIndex").toInt(), s("durChapterTitle"), n("durChapterPos").toInt(), n("type").toInt(), n("totalChapters").toInt(), n("lastReadTime"), s("group"),
        d["customFields"].asList().map { Json.text(it) }, addTime = n("addTime"), updateTime = n("updateTime"))
    }
  }
}

data class Chapter(val title: String, val url: String, val index: Int)

/** 一段字或一張圖 */
sealed interface Block {
  data class Text(val s: String) : Block
  data class Image(val name: String) : Block
}

data class Bookmark(val id: Long, val bookUrl: String, val bookName: String, val chapter: Int, val chapterTitle: String, val pos: Int, val text: String, val time: Long) {
  fun json() = mapOf("id" to id, "b" to bookUrl, "n" to bookName, "c" to chapter, "ct" to chapterTitle, "p" to pos, "t" to text, "at" to time)
}

object Bookmarks {
  private val file = JsonFile("bookmarks.json")
  var all: List<Bookmark> = emptyList()
    private set
  var onChange: () -> Unit = {}

  fun load() {
    all = file.load().asMap()["list"].asList().map { of(it.asMap()) }
  }
  private fun of(j: Map<String, Any?>): Bookmark {
    fun n(k: String) = (j[k] as? Number)?.toLong() ?: 0
    return Bookmark(n("id"), Json.text(j["b"]), Json.text(j["n"]), n("c").toInt(), Json.text(j["ct"]), n("p").toInt(), Json.text(j["t"]), n("at"))
  }
  private fun change(l: List<Bookmark>) {
    all = l
    file.save { mapOf("list" to all.map { it.json() }) }
    onChange()
  }
  fun of(url: String) = all.filter { it.bookUrl == url }.sortedWith(compareBy({ it.chapter }, { it.pos }))
  fun inRange(url: String, chapter: Int, r: IntRange) = all.firstOrNull { it.bookUrl == url && it.chapter == chapter && it.pos in r }
  fun add(b: Book, chapter: Int, title: String, pos: Int, text: String) {
    val t = text.replace(Regex("\\s+"), " ").trim()
    val now = System.currentTimeMillis()
    change(all + Bookmark(now * 1000 + (System.nanoTime() / 1000 % 1000), b.bookUrl, b.name, chapter, title, pos, if (t.length > 80) t.take(80) + "…" else t, now))
  }
  fun merge(l: List<Any?>) { val have = all.map { it.id }.toHashSet(); val n = l.map { of(it.asMap()) }.filter { it.bookUrl.isNotEmpty() && have.add(it.id) }; if (n.isNotEmpty()) change(all + n) }
  fun remove(id: Long) = change(all.filter { it.id != id })
}
