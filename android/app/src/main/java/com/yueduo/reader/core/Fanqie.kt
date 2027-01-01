package com.yueduo.reader.core

/** 番茄小說書架上的一本書。[type] 0 小說、1 有聲、2 漫畫；[chapter] 從 1 算，0 是不知道；[readAt] 毫秒 */
data class FanqieBook(val id: String, val name: String, val author: String = "", val cover: String = "", val intro: String = "", val kind: String = "", val type: Int = 0, val total: Int = 0, val chapter: Int = 0, val chapterTitle: String = "", val readAt: Long = 0, val onShelf: Boolean = false, /** 番茄書架上的資料夾 */ val group: String = "") {
  val known get() = chapter > 0 || chapterTitle.isNotEmpty()
  /** 拿去各書源找同一本用的 */
  val book get() = Book(name = name, author = author, intro = intro, kind = kind, type = type, durChapterTitle = chapterTitle, durChapterIndex = maxOf(chapter - 1, 0), totalChapters = total, lastReadTime = readAt)
}

/** 讀番茄網頁版給登入者自己的書架、閱讀紀錄和進度。只讀不改，也不碰內文 */
object Fanqie {
  const val SITE = "https://fanqienovel.com"
  /** 作家專區的登入頁有 QR 碼，和讀者網頁是同一個帳號、同一個網域 */
  const val LOGIN = "/main/writer/login"
  /** 登入頁是給電腦看的：切到掃碼，只留登入框並放大 */
  const val LOGIN_JS = """(function(){if(window.__ydq||location.pathname.indexOf('/writer/login')<0)return;window.__ydq=1;var n=0,t=setInterval(function(){
if(++n>80)return clearInterval(t);
var f=document.querySelector('.slogin-pc-login-form');if(!f)return;
var k=[].filter.call(f.querySelectorAll('.slogin-pc-form-header__title__tab'),function(e){return /扫码|掃碼/.test(e.textContent);})[0];if(!k)return;
clearInterval(t);
var v=document.querySelector('meta[name=viewport]');if(!v){v=document.createElement('meta');v.name='viewport';document.head.appendChild(v);}v.content='width=460';
var s=document.createElement('style');s.textContent='html,body{background:#fff!important;min-width:0!important;overflow-x:hidden!important}.writer-login>*:not(.writer-login__content),.muye-header-nav{display:none!important}.writer-login__content__form{position:fixed!important;left:16px!important;top:12px!important;right:auto!important;margin:0!important;transform:none!important;z-index:9!important}';
document.head.appendChild(s);k.click();},250);})()"""
  /** 登入框裡的 QR 碼圖（data: 網址）；還沒出來是空的 */
  const val QR_JS = """(function(){var f=document.querySelector('.slogin-pc-login-form');if(!f)return '';var i=[].filter.call(f.querySelectorAll('img,canvas'),function(e){var w=e.naturalWidth||e.width,h=e.naturalHeight||e.height;return w>=100&&w===h;})[0];if(!i)return '';
if(i.src&&i.src.indexOf('data:image')===0)return i.src;
try{if(i.toDataURL)return i.toDataURL('image/png');var c=document.createElement('canvas');c.width=i.naturalWidth;c.height=i.naturalHeight;c.getContext('2d').drawImage(i,0,0);return c.toDataURL('image/png');}catch(e){return '';}})()"""
  private const val QUERY = "aid=1967&iid=0&version_code=57700&update_version_code=57700"
  const val SHELF = "/reading/bookapi/bookshelf/info/v:version/?$QUERY"
  const val PROGRESS = "/api/reader/book/progress"
  const val DETAIL = "/api/bookshelf/multidetail"
  fun historyPath(offset: Int) = "/reading/bookapi/read_history/list/v:version/?$QUERY" + if (offset > 0) "&offset=$offset" else ""

  class NeedLogin : Exception("還沒登入番茄小說")
  data class Item(val id: String, val type: Int = 0, val at: Long = 0, val group: String = "")
  data class Progress(val item: String = "", val at: Long = 0)

  private fun num(v: Any?): Double = (v as? Number)?.toDouble() ?: Json.text(v).toDoubleOrNull() ?: if (v == true) 1.0 else 0.0
  /** 數值的編號很長，先用字串那份 */
  private fun id(m: Map<String, Any?>) = listOf(m["book_id_str"], m["book_id"]).map { Json.text(it) }.firstOrNull { it.isNotEmpty() && it != "0" }
  private fun data(s: String): Any? {
    val j = Json.parse(s) as? Map<*, *> ?: throw AppError("番茄小說沒有回應，重新整理網頁後再試")
    val c = num(j["code"]).toInt()
    if (c != 0) {
      val m = Json.text(j["message"]) + Json.text(j["msg"])
      if (c == -1 || c == 101108 || "登录" in m) throw NeedLogin()
      throw AppError("番茄小說：${m.ifEmpty { "錯誤 $c" }}")
    }
    return j["data"]
  }
  /** 有聲書和小說會混在一起；其他（短劇）不要 */
  private fun type(v: Any?): Int? = Json.text(v).let { if (it.isEmpty() || it == "0") 0 else if (it == "1") 1 else null }

  fun shelf(s: String): List<Item> {
    val d = data(s)
    return (d as? List<*> ?: d.asMap()["book_shelf_info"].asList()).mapNotNull { x -> val m = x.asMap(); Item(id(m) ?: return@mapNotNull null, type(m["book_type"]) ?: return@mapNotNull null, group = Json.text(m["group_name"]).trim()) }
  }
  /** 這一頁的紀錄，和下一頁從哪裡開始 */
  fun history(s: String, from: Int = 0): Pair<List<Item>, Int?> {
    val d = data(s).asMap()
    val l = d["data_list"].asList()
    if (l.isEmpty()) return emptyList<Item>() to null
    val out = l.mapNotNull { x -> val m = x.asMap(); if (num(m["is_delete"]) != 0.0) null else Item(id(m) ?: return@mapNotNull null, type(m["book_type"]) ?: return@mapNotNull null, num(m["read_timestamp_ms"]).toLong()) }
    val next = num(d["next_offset"]).toInt()
    return out to if (num(d["has_more"]) != 0.0 && next > from) next else null
  }
  fun progress(s: String): Map<String, Progress> = data(s).asList().mapNotNull { x -> val m = x.asMap(); (id(m) ?: return@mapNotNull null) to Progress(Json.text(m["item_id"]).let { if (it == "0") "" else it }, num(m["read_timestamp"]).toLong() * 1000) }.toMap()
  /** 一次最多問 50 本；帶著讀到的那一章，才會回那一章的名稱 */
  fun ask(l: List<Item>, p: Map<String, Progress>) = l.chunked(50).map { g -> Json.string(mapOf("books" to g.map { mapOf("book_id" to it.id, "item_id" to (p[it.id]?.item ?: "").ifEmpty { "0" }) })) }
  fun details(s: String): Map<String, Map<String, Any?>> = data(s).asMap()["detail_list"].asList().map { it.asMap() }.mapNotNull { m -> id(m)?.let { it to m } }.toMap()

  /** 書架和閱讀紀錄合在一起，最近看的在前面 */
  fun merge(shelf: List<Item>, history: List<Item>, progress: Map<String, Progress>, details: Map<String, Map<String, Any?>>): List<FanqieBook> {
    val on = shelf.map { it.id }.toSet()
    val at = HashMap<String, Long>()
    for (h in history) at.merge(h.id, h.at, ::maxOf)
    return (shelf + history).distinctBy { it.id }.mapNotNull { x ->
      val m = details[x.id] ?: return@mapNotNull null
      fun s(vararg k: String) = k.firstNotNullOfOrNull { filled(m[it]) } ?: ""
      // 205 是短劇
      if (s("book_name").isEmpty() || s("genre") == "205") return@mapNotNull null
      val p = progress[x.id]
      // 沒有進度時網站會拿第一章來填，不能當成讀過；進度裡的 index 也不是章數
      val read = p != null && p.item.isNotEmpty()
      FanqieBook(x.id, s("book_name"), s("author", "author_name"), s("thumb_url"), s("abstract", "book_abstract_v2"), s("category"), if (x.type == 1) 1 else if (s("genre") == "1" || s("comic_book_type") in setOf("1", "2")) 2 else 0,
        num(m["serial_count"]).toInt(), if (read) num(m["real_chapter_order"]).toInt() else 0, if (read) s("item_show_title") else "", maxOf(p?.at ?: 0, at[x.id] ?: 0), x.id in on, x.group)
    }.sortedByDescending { it.readAt }
  }
  /** 目錄裡找到的那一章是不是真的同一章：名稱一樣、章號一樣，或兩邊章數差不多 */
  fun sure(f: FanqieBook, title: String, total: Int): Boolean {
    fun n(s: String) = ChineseConvert.convert(s, "t2s").cut("[\\s\\p{P}\\p{S}]").lowercase()
    fun k(s: String) = s.rx("第\\s*([\\d零〇一二三四五六七八九十百千萬万两]+)\\s*[章節节回話话]")?.get(1) ?: ""
    if (f.chapterTitle.isNotEmpty()) {
      if (n(f.chapterTitle) == n(title)) return true
      val a = k(f.chapterTitle)
      if (a.isNotEmpty()) return a == k(title)
    }
    return f.chapter > 0 && kotlin.math.abs(f.total - total) <= 2
  }
  /** 名字裡有番茄的書源排最前面，再來是書架上最常用的 */
  fun order(l: List<BookSource>, used: Map<String, Int>) = l.sortedByDescending { s -> (if ((s.name + s.url + s.group).lowercase().let { "番茄" in it || "fanqie" in it }) 1_000_000 else 0) + (used[s.url] ?: 0) }
}
