package com.yueduo.reader.core

import java.io.ByteArrayOutputStream

/** postcard（Rust serde 的精簡二進位格式） */
class PostcardWriter {
  private val o = ByteArrayOutputStream()
  val data: ByteArray get() = o.toByteArray()
  fun u8(v: Int) = o.write(v)
  fun bool(v: Boolean) = u8(if (v) 1 else 0)
  fun varint(x: Long) { var v = x; while (v and 0x7FL.inv() != 0L) { u8((v and 0x7F).toInt() or 0x80); v = v ushr 7 }; u8(v.toInt()) }
  fun int(v: Int) = varint(v.toLong() and 0xFFFFFFFFL)
  fun i32(v: Int) = varint(((v shl 1) xor (v shr 31)).toLong() and 0xFFFFFFFFL)
  fun i64(v: Long) = varint((v shl 1) xor (v shr 63))
  fun f32(v: Double) { val b = java.lang.Float.floatToRawIntBits(v.toFloat()); for (i in 0..3) u8(b shr (8 * i) and 255) }
  fun string(s: String) { val b = s.toByteArray(); int(b.size); o.write(b, 0, b.size) }
  fun <T> option(v: T?, f: PostcardWriter.(T) -> Unit) { if (v == null) u8(0) else { u8(1); f(v) } }
  fun <T> list(l: List<T>, f: PostcardWriter.(T) -> Unit) { int(l.size); for (x in l) f(x) }
  fun strings(l: List<String>) = list(l) { string(it) }
  fun map(m: Map<String, String>) { int(m.size); for ((k, v) in m) { string(k); string(v) } }
}

class PostcardReader(private val b: ByteArray) {
  private var p = 0
  fun u8(): Int = if (p < b.size) b[p++].toInt() and 255 else throw AppError("書源資料不完整")
  fun bool() = u8() != 0
  fun varint(): Long { var r = 0L; var s = 0; while (true) { val x = u8(); if (s < 64) r = r or ((x and 0x7F).toLong() shl s); if (x < 0x80) return r; s += 7 } }
  fun int() = varint().toInt()
  fun i32(): Int { val v = varint().toInt(); return (v ushr 1) xor -(v and 1) }
  fun i64(): Long { val v = varint(); return (v ushr 1) xor -(v and 1) }
  fun f32(): Double { var v = 0; for (i in 0..3) v = v or (u8() shl (8 * i)); return java.lang.Float.intBitsToFloat(v).toDouble() }
  fun string(): String { val n = int(); if (n < 0 || n > b.size - p) throw AppError("書源資料的字串長度不對"); return String(b, p, n).also { p += n } }
  fun <T> option(f: PostcardReader.() -> T): T? = if (u8() == 0) null else f()
  fun <T> list(f: PostcardReader.() -> T): List<T> { val n = int(); if (n < 0 || n > b.size - p + 1) throw AppError("書源資料的清單長度不對"); return List(n) { f() } }
  fun strings() = list { string() }
  fun map(): Map<String, String> { val m = LinkedHashMap<String, String>(); repeat(int()) { val k = string(); m[k] = string() }; return m }
}

// 欄位順序必須與 aidoku-rs 的 struct 相同

private fun num(v: Any?) = (v as? Number)
private fun texts(v: Any?) = (v as? List<*>)?.map { Json.text(it) }

data class AManga(val key: String = "", val title: String = "", val cover: String? = null, val artists: List<String>? = null, val authors: List<String>? = null, val description: String? = null, val url: String? = null, val tags: List<String>? = null,
  /** 0 未知 1 連載 2 完結 3 取消 4 休刊 */ val status: Int = 0, val contentRating: Int = 0, /** 0 未知 1 左到右 2 右到左 3 直式 4 條漫 */ val viewer: Int = 0, val updateStrategy: Int = 0, val nextUpdate: Long? = null, val chapters: List<AChapter>? = null) {
  fun write(w: PostcardWriter) = w.run {
    string(key); string(title); option(cover) { string(it) }; option(artists) { strings(it) }; option(authors) { strings(it) }; option(description) { string(it) }; option(url) { string(it) }; option(tags) { strings(it) }
    int(status); int(contentRating); int(viewer); int(updateStrategy); option(nextUpdate) { i64(it) }; option(chapters) { l -> list(l) { it.write(this) } }
  }
  /** 與 iOS 版相同，存在書的 tocUrl 裡 */
  fun json(): Map<String, Any?> = mapOf("key" to key, "title" to title, "status" to status, "contentRating" to contentRating, "viewer" to viewer, "cover" to cover, "artists" to artists, "authors" to authors, "description" to description, "url" to url, "tags" to tags).filterValues { it != null }
  companion object {
    fun read(r: PostcardReader): AManga = r.run { AManga(string(), string(), option { string() }, option { strings() }, option { strings() }, option { string() }, option { string() }, option { strings() }, int(), int(), int(), int(), option { i64() }, option { list { AChapter.read(this) } }) }
    fun of(j: Map<String, Any?>) = AManga(Json.text(j["key"]), Json.text(j["title"]), j["cover"] as? String, texts(j["artists"]), texts(j["authors"]), j["description"] as? String, j["url"] as? String, texts(j["tags"]), num(j["status"])?.toInt() ?: 0, num(j["contentRating"])?.toInt() ?: 0, num(j["viewer"])?.toInt() ?: 0)
  }
}

data class AChapter(val key: String, val title: String? = null, val number: Double? = null, val volume: Double? = null, val date: Long? = null, val scanlators: List<String>? = null, val url: String? = null, val language: String? = null, val thumbnail: String? = null, val locked: Boolean = false) {
  fun write(w: PostcardWriter) = w.run {
    string(key); option(title) { string(it) }; option(number) { f32(it) }; option(volume) { f32(it) }; option(date) { i64(it) }; option(scanlators) { strings(it) }; option(url) { string(it) }; option(language) { string(it) }; option(thumbnail) { string(it) }; bool(locked)
  }
  fun json(): Map<String, Any?> = mapOf("key" to key, "locked" to locked, "title" to title, "chapterNumber" to number, "volumeNumber" to volume, "dateUploaded" to date, "scanlators" to scanlators, "url" to url, "language" to language, "thumbnail" to thumbnail).filterValues { it != null }
  /** 「第3卷 第12話 標題」；章名裡已經有數字就不重複 */
  val displayTitle: String get() {
    fun n(v: Double) = if (v == Math.rint(v)) "${v.toLong()}" else "${v.toFloat()}"
    val t = (title ?: "").trim()
    return listOfNotNull(volume?.let(::n)?.takeIf { it !in t }?.let { "第${it}卷" }, number?.let(::n)?.takeIf { it !in t }?.let { "第${it}話" }, t.ifEmpty { null }).joinToString(" ").ifEmpty { key }
  }
  companion object {
    fun read(r: PostcardReader): AChapter = r.run { AChapter(string(), option { string() }, option { f32() }, option { f32() }, option { i64() }, option { strings() }, option { string() }, option { string() }, option { string() }, bool()) }
    fun of(j: Map<String, Any?>) = AChapter(Json.text(j["key"]), j["title"] as? String, num(j["chapterNumber"])?.toDouble(), num(j["volumeNumber"])?.toDouble(), num(j["dateUploaded"])?.toLong(), texts(j["scanlators"]), j["url"] as? String, j["language"] as? String, j["thumbnail"] as? String, j["locked"] as? Boolean ?: false)
  }
}

/** 一頁的內容；Raw 是書源交出來、還沒取出的圖 */
sealed interface APage {
  data class Url(val url: String, val context: Map<String, String>?) : APage
  data class Text(val text: String) : APage
  data class Raw(val id: Int) : APage
  class Data(val data: ByteArray) : APage
  data class Zip(val url: String, val path: String) : APage
  companion object {
    fun read(r: PostcardReader): APage = r.run {
      val c = when (val k = int()) { 0 -> Url(string(), option { map() }); 1 -> Text(string()); 2 -> Raw(i32()); 3 -> Zip(string(), string()); else -> throw AppError("不認得的頁面類型 $k") }
      option { string() }; bool(); option { string() }  // 縮圖、有沒有說明、說明
      c
    }
  }
}

data class AListing(val id: String, val name: String, val kind: Int = 0) {
  fun write(w: PostcardWriter) = w.run { string(id); string(name); int(kind) }
  companion object { fun read(r: PostcardReader) = r.run { AListing(string(), string(), int()) } }
}

sealed interface AFilter {
  val id: String
  data class Text(override val id: String, val value: String) : AFilter
  data class Sort(override val id: String, val index: Int, val ascending: Boolean) : AFilter
  data class Check(override val id: String, val value: Int) : AFilter
  data class Select(override val id: String, val value: String) : AFilter
  data class Multi(override val id: String, val on: List<String>, val off: List<String>) : AFilter
  data class Range(override val id: String, val from: Double?, val to: Double?) : AFilter
  fun write(w: PostcardWriter) = w.run {
    val f = this@AFilter
    int(when (f) { is Text -> 0; is Sort -> 1; is Check -> 2; is Select -> 3; is Multi -> 4; is Range -> 5 })
    string(id)
    when (f) {
      is Text -> string(f.value)
      is Sort -> { i32(f.index); bool(f.ascending) }
      is Check -> i32(f.value)
      is Select -> string(f.value)
      is Multi -> { strings(f.on); strings(f.off) }
      is Range -> { option(f.from) { f32(it) }; option(f.to) { f32(it) } }
    }
  }
  companion object {
    fun read(r: PostcardReader): AFilter = r.run {
      val k = int()
      val i = string()
      when (k) { 0 -> Text(i, string()); 1 -> Sort(i, i32(), bool()); 2 -> Check(i, i32()); 3 -> Select(i, string()); 4 -> Multi(i, strings(), strings()); 5 -> Range(i, option { f32() }, option { f32() }); else -> throw AppError("不認得的篩選種類") }
    }
  }
}

data class ALink(val title: String, val subtitle: String?, val image: String?, val url: String? = null, val listing: AListing? = null, val manga: AManga? = null) {
  companion object {
    fun read(r: PostcardReader): ALink = r.run {
      val l = ALink(string(), option { string() }, option { string() })
      option { when (int()) { 0 -> l.copy(url = string()); 1 -> l.copy(listing = AListing.read(this)); 2 -> l.copy(manga = AManga.read(this)); else -> throw AppError("不認得的連結種類") } } ?: l
    }
  }
}

/** 首頁的一個區塊。[kind]：0 輪播圖 1 大卡片 2 橫向捲動 3 清單 4 最新章節 5 篩選標籤 6 連結 */
data class AHomeSection(val title: String?, val subtitle: String?, val kind: Int, val links: List<ALink> = emptyList(), val mangas: List<AManga> = emptyList(), val latest: List<Pair<AManga, AChapter>> = emptyList(), val filters: List<Pair<String, List<AFilter>?>> = emptyList(), val listing: AListing? = null, val ranking: Boolean = false) {
  val isEmpty get() = links.isEmpty() && mangas.isEmpty() && latest.isEmpty() && filters.isEmpty()
  companion object {
    fun read(r: PostcardReader): AHomeSection = r.run {
      val s = AHomeSection(option { string() }, option { string() }, int())
      fun links() = list { ALink.read(this) }
      fun listing() = option { AListing.read(this) }
      when (s.kind) {
        0 -> s.copy(links = links()).also { option { f32() }; option { i32() }; option { i32() } }
        1 -> s.copy(mangas = list { AManga.read(this) }).also { option { f32() } }
        2 -> s.copy(links = links(), listing = listing())
        3 -> { val rank = bool(); option { i32() }; s.copy(ranking = rank, links = links(), listing = listing()) }
        4 -> { option { i32() }; s.copy(latest = list { AManga.read(this) to AChapter.read(this) }, listing = listing()) }
        5 -> s.copy(filters = list { string() to option { list { AFilter.read(this) } } })
        6 -> s.copy(links = links())
        else -> throw AppError("不認得的首頁區塊")
      }
    }
    fun all(d: ByteArray) = PostcardReader(d).list { read(this) }
    /** 書源先送版面、再一塊一塊補內容 */
    fun merge(old: List<AHomeSection>, d: ByteArray): List<AHomeSection> = PostcardReader(d).run {
      when (int()) {
        0 -> list { read(this) }
        1 -> { val s = read(this); val i = old.indexOfFirst { it.title == s.title && (it.isEmpty || it.kind == s.kind) }; if (i >= 0) old.toMutableList().also { it[i] = s } else old + s }
        else -> old
      }
    }
  }
}
