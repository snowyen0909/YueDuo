package com.yueduo.reader.core

import kotlinx.coroutines.*
import java.util.concurrent.ConcurrentHashMap
import kotlin.math.exp
import kotlin.math.ln
import kotlin.math.pow
import kotlin.math.sqrt

/** 綜合發現：把好幾個書源的發現欄目分成完本、新書、榜單、分類，再合併成一份書單。規則與 iOS 版相同 */
object Discover {
  enum class Section { PICK, DONE, FRESH, RANK, CATEGORY }

  /** [key]：不同書源的同一個分類（玄幻、玄幻小說、簡繁）算同一個 */
  class Feed(val source: BookSource, val title: String, val url: String, val sections: Set<Section>, val key: String) {
    /** 先存起來：書源的網址每次都要查字典，欄目有好幾千個 */
    val origin = source.url
    val id = "$origin|$title|$url"
    fun has(s: Section) = s in sections
  }
  class Group(val name: String, val feeds: List<Feed>)

  /** 欄目名稱去掉表情與框線 */
  fun label(t: String): String = t.trim().cut("^[\\p{S}\\p{P}\\p{M}\\s\\x{200D}]+").cut("[\\p{So}\\p{M}\\s\\x{200D}·•|｜~～\\-—_=*:：]+$").trim().ifEmpty { t.trim() }
  fun sections(title: String): Set<Section> {
    val t = SearchRank.norm(title)
    val s = LinkedHashSet<Section>()
    if (t.has("完本|完结|全本|^complete|^finished")) s += Section.DONE
    if (t.has("新书|新作|新品|新人|新锐|新晋|最新|更新|入库|上新|上架|黑马|潜力|^new|latest|recent|update")) s += Section.FRESH
    if (t.has("榜|排行|热门|人气|畅销|月票|点击|热搜|热读|热播|飙升|收藏|推荐票|^热|top|popular|trending|^hot|rating|mostviewed|follow")) s += Section.RANK
    if (s.isEmpty() && t.has("推荐|精选|首页|猜你|为你|个性|专属|^全部$|recommend|featured|foryou")) s += Section.PICK
    return s.ifEmpty { setOf(Section.CATEGORY) }
  }

  fun feeds(s: BookSource, kinds: List<ExploreKind>): List<Feed> {
    var head = ""
    val raw = ArrayList<Triple<String, String, String>>()
    for (k in kinds) {
      val n = label(k.title)
      if (n.isEmpty() || !k.isLink) continue
      if (k.url.isBlank()) { head = n; continue }
      // 書源裡自己帳號的書架、紀錄不是用來找新書的
      if (k.isScriptLink || SearchRank.norm(n).has("书架|历史阅读|阅读历史|阅读记录|最近阅读|^我的")) continue
      raw += Triple(n, head, k.url)
    }
    val seen = raw.groupingBy { it.first }.eachCount()
    // 男頻、女頻底下常有同名分類，帶上所屬的標題才分得出來
    return raw.map { (n, h, u) -> Feed(s, if (seen[n]!! > 1 && h.isNotEmpty()) "$n・$h" else n, u, sections(n), feedKey(n)) }
  }
  /** 英文分類對到中文，才能跟其他書源合併、也才比得出口味 */
  private val english = mapOf("action" to "动作", "adventure" to "冒险", "comedy" to "搞笑", "drama" to "剧情", "fantasy" to "奇幻", "horror" to "恐怖", "mystery" to "悬疑", "romance" to "恋爱", "scifi" to "科幻", "sciencefiction" to "科幻",
    "sliceoflife" to "日常", "sports" to "体育", "supernatural" to "灵异", "historical" to "历史", "martialarts" to "武侠", "isekai" to "异世界", "schoollife" to "校园", "school" to "校园", "psychological" to "心理",
    "thriller" to "惊悚", "harem" to "后宫", "mecha" to "机甲", "military" to "军事", "medical" to "医生", "game" to "游戏", "games" to "游戏", "magic" to "魔法", "reincarnation" to "重生", "timetravel" to "穿越", "tragedy" to "悲剧", "girlslove" to "百合", "yuri" to "百合")
  fun feedKey(t: String): String = SearchRank.norm(t).cut("(小说|漫画|类|频道)$").let { english[it] ?: it }

  // MARK: Aidoku 書源

  /** 包成一般書源的樣子，跟其他書源一起排、一起開關 */
  fun wrap(s: AidokuSource) = BookSource(mapOf("bookSourceUrl" to s.origin, "bookSourceName" to s.name, "bookSourceType" to if (s.novel) 0 else 2, "bookSourceGroup" to "Aidoku"))
  private const val LIST = "aidoku-page-list:"
  private const val FILTER = "aidoku-page-filter:"
  private const val HOME = "aidoku-home:"

  /** 清單、首頁區塊、篩選裡的分類與狀態，都當成欄目 */
  fun feeds(s: AidokuSource, listings: List<AListing>, filters: List<AidokuFilter>, home: List<AHomeSection>): List<Feed> {
    val source = wrap(s)
    val out = ArrayList<Feed>()
    val seen = HashSet<String>()
    fun add(title: String, url: String, sec: Set<Section>? = null) { val n = label(title); if (n.isNotEmpty() && seen.add(url)) out += Feed(source, n, url, sec ?: sections(n), feedKey(n)) }
    fun filter(t: String, f: List<AFilter>, sec: Set<Section>? = null) = add(t, FILTER + java.util.Base64.getEncoder().encodeToString(PostcardWriter().apply { list(f) { it.write(this) } }.data), sec)
    fun list(l: AListing, sec: Set<Section>) = add(l.name, LIST + Json.string(mapOf("id" to l.id, "name" to l.name, "kind" to l.kind)), sec)
    // 清單和首頁區塊不是題材，名字看不出來就當推薦
    fun place(t: String) = sections(t).let { if (it == setOf(Section.CATEGORY)) setOf(Section.PICK) else it }
    for (l in listings) list(l, place(l.name))
    home.forEachIndexed { i, h ->
      val t = h.title?.trim() ?: ""
      val l = h.listing
      if (h.kind == 5) for ((n, v) in h.filters) { if (!v.isNullOrEmpty()) filter(n, v) }
      else if (l != null) list(l, if (h.ranking) place(l.name) - Section.PICK + Section.RANK else place(l.name))
      else if (Aidoku.books(s, h).isNotEmpty()) add(t.ifEmpty { "推薦" }, "$HOME$i", if (h.ranking) setOf(Section.RANK) else if (t.isEmpty()) setOf(Section.PICK) else place(t))
    }
    fun value(f: AidokuFilter, i: Int): AFilter? = when (f.type) { "select" -> AFilter.Select(f.id, f.value(i)); "multi-select" -> AFilter.Multi(f.id, listOf(f.value(i)), emptyList()); else -> null }
    for (f in filters) {
      val n = SearchRank.norm(f.title + f.id)
      if (f.type == "sort") for (w in listOf(Section.RANK, Section.FRESH)) {
        if (out.any { it.has(w) }) continue
        val i = f.options.indexOfFirst { w in sections(it) }
        if (i >= 0) filter(f.options[i], listOf(AFilter.Sort(f.id, i, false)), setOf(w))
      } else if (n.has("状态|进度|status")) {
        val i = f.options.indexOfFirst { Section.DONE in sections(it) }
        if (i >= 0 && out.none { it.has(Section.DONE) }) value(f, i)?.let { filter(f.options[i], listOf(it), setOf(Section.DONE)) }
      } else if (n.has("类型|分类|题材|标签|主题|genre|tag|categor|theme")) {
        for (i in f.options.indices.take(60)) if (!SearchRank.norm(f.options[i]).has("^(全部|不限|所有|all|any|none|其他|其它|)$")) value(f, i)?.let { filter(f.options[i], listOf(it), setOf(Section.CATEGORY)) }
      }
    }
    // 至少要有一個能當推薦候選的
    if (out.none { !it.has(Section.CATEGORY) }) filter("全部", emptyList(), setOf(Section.PICK))
    return out
  }
  fun filters(url: String): List<AFilter> = PostcardReader(java.util.Base64.getDecoder().decode(url.removePrefix(FILTER))).list { AFilter.read(this) }

  private val homes = ConcurrentHashMap<String, List<AHomeSection>>()
  private suspend fun kinds(s: AidokuSource): List<Feed> {
    val rt = Aidoku.runtime(s.id)
    val l = Aidoku.listings(s)
    val h = if (rt.has("get_home")) try { rt.home {} } catch (e: CancellationException) { throw e } catch (_: Exception) { emptyList() } else emptyList()
    homes[s.id] = h
    return feeds(s, l, Aidoku.filters(s), h)
  }
  private suspend fun books(s: AidokuSource, url: String, page: Int): List<Book> = when {
    // 欄目是上次記住的，首頁內容這次可能還沒抓
    url.startsWith(HOME) -> if (page > 1) emptyList() else (homes[s.id] ?: run { kinds(s); homes[s.id] })?.getOrNull(url.removePrefix(HOME).toIntOrNull() ?: -1)?.let { Aidoku.books(s, it) } ?: emptyList()
    url.startsWith(LIST) -> { val j = Json.parse(url.removePrefix(LIST)).asMap(); Aidoku.list(s, AListing(Json.text(j["id"]), Json.text(j["name"]), (j["kind"] as? Number)?.toInt() ?: 0), page).first }
    else -> Aidoku.search(s, "", page, filters(url)).first
  }

  /** 同名分類合併，照第一次出現的順序 */
  fun grouped(l: List<Feed>): List<Group> = l.groupBy { it.key.ifEmpty { it.title } }.values.map { Group(label(it[0].title.substringBefore('・')), it) }

  private val keys = ConcurrentHashMap<String, String>()
  /** 繁簡轉換不便宜，同一本書只算一次 */
  fun key(b: Book): String { if (keys.size > 8000) keys.clear(); return keys.getOrPut(b.name + "\n" + b.author) { SearchRank.title(b.name) + "|" + SearchRank.norm(b.author) } }
  /** 各書源輪流各出一本，同一本書只留第一個 */
  fun merge(lists: List<List<Book>>, skip: Set<String> = emptySet()): List<Book> {
    val seen = HashSet(skip)
    val out = ArrayList<Book>()
    for (i in 0 until (lists.maxOfOrNull { it.size } ?: 0)) for (l in lists) if (i < l.size && seen.add(key(l[i]))) out += l[i]
    return out
  }

  // MARK: 看得出來的狀態

  /** 書源有標示、或書名寫著（全本）才知道；null 是沒標 */
  fun finished(b: Book): Boolean? {
    val t = SearchRank.norm(b.kind)
    if (t.has("完本|完结|已完|全本") || b.name.has("[（(\\[【]\\s*(全本|全集|完|已?完[结結本])\\s*[)）\\]】]") || b.lastChapter.has("大结局|大結局|全书完|全書完|完本感言|完[结結]感言")) return true
    return if (t.has("连载|更新中")) false else null
  }
  /** 最新章節是第幾章 */
  fun chapter(b: Book): Int? {
    val m = b.lastChapter.rx("第\\s*([0-9]+|[零〇一二两兩三四五六七八九十百千]+)\\s*[章回話话節节]")?.get(1) ?: return null
    m.toIntOrNull()?.let { return it }
    var all = 0
    var now = 0
    for (c in m) when (c) {
      '千', '百', '十' -> { all += maxOf(now, 1) * (if (c == '千') 1000 else if (c == '百') 100 else 10); now = 0 }
      '两', '兩' -> now = 2
      else -> now = maxOf("零一二三四五六七八九".indexOf(c), 0)
    }
    return all + now
  }
  fun words(b: Book): Double? {
    b.wordCount.rx("([0-9]+(?:\\.[0-9]+)?)\\s*([万萬wk千亿億]?)(?![a-z])", true)?.let { m ->
      val n = m[1]?.toDoubleOrNull() ?: return@let
      return n * when (m[2]?.lowercase()) { "万", "萬", "w" -> 1e4; "k", "千" -> 1e3; "亿", "億" -> 1e8; else -> 1.0 }
    }
    return b.kind.rx("([0-9]+(?:\\.[0-9]+)?)\\s*[万萬]字")?.get(1)?.toDoubleOrNull()?.times(1e4)
  }
  /** 十分制評分 */
  // 「1.62 万字」的 1.62 不是評分
  fun rating(b: Book): Double? = b.kind.cut("[0-9.]+\\s*[万萬]?\\s*字").parts("[,，;；\\s/|·]+").firstNotNullOfOrNull { it.rx("^([1-9]\\.[0-9]{1,2}|10(?:\\.0)?|[1-9](?=分))分?$")?.get(1)?.toDoubleOrNull() }
  /** 還在連載、章數或字數不多；null 是書源沒給，看不出來 */
  fun fresh(b: Book): Boolean? {
    if (finished(b) == true) return false
    chapter(b)?.let { return it in 1..200 }
    words(b)?.let { if (it > 100) return it <= 500_000 }
    return null
  }

  // MARK: 書籍資訊

  /** 從書源混在一起的標籤裡分出狀態、評分、字數、更新日，剩下的才是題材 */
  data class Info(val state: String = "", val words: String = "", val updated: String = "", val rating: Double? = null, val tags: List<String> = emptyList())
  fun info(b: Book, year: Int = java.util.Calendar.getInstance()[java.util.Calendar.YEAR]): Info {
    var k = b.kind.cut("[0-9]+(?:\\.[0-9]+)?\\s*[万萬]?\\s*字")
    val w = words(b)
    val text = if (w == null || w < 1000) "" else if (w < 1e4) "${w.toInt()}" else String.format(java.util.Locale.US, if (w >= 1e6) "%.0f 萬" else "%.1f 萬", if (w >= 1e6) Math.rint(w / 1e4) else w / 1e4).replace(".0 ", " ")
    var updated = ""
    val d = k.rx("(20[0-9]{2})[-/.年]([0-9]{1,2})[-/.月]([0-9]{1,2})日?(?:[\\sT]+[0-9]{1,2}:[0-9]{2}(?::[0-9]{2})?)?")
    if (d != null) {
      updated = "${d[2]!!.toInt()}/${d[3]!!.toInt()}".let { if (d[1]!!.toInt() == year) it else "${d[1]}/$it" }
      k = k.replace(d[0]!!, ",")
    } else k.rx("[0-9]+\\s*(?:分钟|分鐘|小时|小時|天|周|週|个月|個月|年)前")?.let { updated = it[0]!!; k = k.replace(it[0]!!, ",") }
    val seen = HashSet<String>()
    val tags = k.parts(if (Aidoku.isAidoku(b.origin)) "[,，;；/|・·\\n]+" else "[,，;；\\s/|・·]+").map { it.trim() }.filter { it.isNotEmpty() }.map(::label).filter { t ->
      val n = SearchRank.norm(t)
      !(t.isEmpty() || t.length > 12 || ':' in t || n.has("^[0-9.]+(分|万|字|万字)?$|^(字|万|万字|分)$|^(已?完[结本]|全本|连载中?|连载|更新中|已完成|ongoing|completed)$")) && seen.add(n)
    }
    return Info(finished(b)?.let { if (it) "完結" else "連載中" } ?: "", text, updated, rating(b), tags)
  }

  // MARK: 推薦過的書

  /** 哪幾天推薦過、點過沒有 */
  class Seen(var days: Int = 0, var last: Int = 0, var open: Boolean = false) {
    fun show(day: Int) {
      if (last == day) return
      // 隔了一個月就當成沒推薦過
      if (day - last > 30) { days = 0; open = false }
      days++
      last = day
    }
    /** 今天推薦的今天不算，同一天看到的才不會一直變 */
    fun fade(day: Int): Double {
      if (day - last > 30) return 1.0
      val n = if (last == day) days - 1 else days
      return if (n >= 3) 0.0 else (if (open) 0.3 else 1.0) * 0.75.pow(n)
    }
  }
  fun day(now: Long = System.currentTimeMillis()): Int = ((now + java.util.TimeZone.getDefault().getOffset(now)) / 86_400_000).toInt()
  private var seenStore: HashMap<String, Seen>? = null
  private fun seen() = seenStore ?: HashMap<String, Seen>().also { m ->
    KvStore.get("discoverSeen")?.let(Json::parse).asMap().forEach { (k, v) -> v.asList().map { (it as? Number)?.toInt() ?: 0 }.let { if (it.size == 3) m[k] = Seen(it[0], it[1], it[2] > 0) } }
    seenStore = m
  }
  @Synchronized private fun mark(l: List<Book>, f: (Seen) -> Unit) {
    if (l.isEmpty() || Prefs.bool("incognito")) return
    val m = seen()
    for (b in l) f(m.getOrPut(key(b)) { Seen() })
    val old = day() - 30
    m.values.removeAll { it.last < old }
    if (m.size > 1000) m.entries.sortedByDescending { it.value.last }.drop(800).forEach { m.remove(it.key) }
    KvStore.put("discoverSeen", Json.string(m.mapValues { listOf(it.value.days, it.value.last, if (it.value.open) 1 else 0) }))
  }
  fun shown(l: List<Book>) = mark(l) { it.show(day()) }
  /** 沒推薦過的點開不用記 */
  @Synchronized fun opened(b: Book) { if (key(b) in seen()) mark(listOf(b)) { it.open = true } }
  /** 看過好幾天都沒加入的慢慢退場 */
  val fades: Map<String, Double> @Synchronized get() = seen().mapValues { it.value.fade(day()) }

  // MARK: 依書架推薦

  /** 書名、簡介裡看得出來的題材；很多書源不給分類，靠這個補 */
  private val themes = "玄幻 仙侠 修仙 修真 武侠 都市 言情 历史 军事 科幻 游戏 电竞 体育 悬疑 推理 侦探 灵异 惊悚 恐怖 末世 末日 丧尸 无限流 诸天 系统 穿越 重生 快穿 穿书 签到 种田 经营 基建 领主 御兽 奇幻 魔法 校园 青春 娱乐 明星 直播 豪门 总裁 甜宠 宫斗 宅斗 女强 古言 现言 权谋 争霸 三国 大明 大唐 大秦 盗墓 探险 克苏鲁 赛博朋克 机甲 星际 洪荒 西游 神豪 赘婿 医生 官场 职场 复仇 搞笑 百合 耽美 治愈 冒险 热血 恋爱 后宫 变身 反派 病娇 群聊 聊天群 无敌 模拟器".split(' ')
  /** 到處都有的題材：看過穿越書不代表想看所有穿越書 */
  private val common = setOf("系统", "穿越", "重生", "签到", "搞笑", "热血", "冒险", "恋爱", "校园", "青春", "无敌", "直播", "游戏", "魔法", "争霸", "小说", "爽文", "男频", "女频", "男生", "女生", "脑洞", "轻松", "其他")
  /** 同人圈：書名多半只寫角色或地名，要認得出是哪部作品 */
  private val works = listOf(
    "崩坏" to "崩坏 崩铁 星铁 星穹 黑塔 知更鸟 流萤 卡芙卡 开拓者 三月七 镜流 星核猎手 昔涟 遐蝶 符玄 翁法罗斯 匹诺康尼", "原神" to "原神 提瓦特 蒙德 璃月 稻妻 须弥 枫丹 纳塔 派蒙",
    "宝可梦" to "宝可梦 神奇宝贝 口袋妖怪 精灵球 皮卡丘 伊布 道馆", "火影" to "火影 木叶 忍界 宇智波 鸣人 纲手 查克拉", "海贼" to "海贼 恶魔果实 路飞 海军大将",
    "型月" to "型月 箱庭 圣杯战争 迦勒底 英灵殿 问题儿童 fgo fate", "地错" to "地错 地下城邂逅 欧拉丽", "实教" to "实教 实力至上 高度育成", "死神" to "尸魂界 斩魄刀 静灵庭",
    "柯南" to "柯南 酒厂 米花", "东方" to "幻想乡 博丽", "鬼灭" to "鬼灭 鬼杀队", "咒术" to "咒术 五条悟", "龙族" to "路明非 卡塞尔", "斗罗" to "斗罗 武魂殿", "斗破" to "斗破 萧炎 斗气大陆",
    "漫威" to "漫威 美漫 哥谭 蝙蝠侠 钢铁侠", "哈利波特" to "哈利波特 霍格沃", "喰种" to "喰种 食尸鬼", "方舟" to "明日方舟 罗德岛", "绝区零" to "绝区零 新艾利都", "鸣潮" to "鸣潮 今州",
    "碧蓝" to "碧蓝 蔚蓝档案", "一人之下" to "一人之下 异人界", "综漫" to "综漫 二次元 动漫 动画 轻小说 次元").map { it.first to it.second.split(' ') }

  private val clueCache = ConcurrentHashMap<String, Map<String, Double>>()
  /** 看得出哪些題材、各有多確定：書源標的分類 1，書名 0.8，簡介提到兩次 0.6、一次 0.35。[extra] 是在書源的哪些分類裡抓到的 */
  fun clues(b: Book, extra: Set<String> = emptySet()): Map<String, Double> {
    val intro = b.intro.take(300)
    val own = clueCache.getOrPut("${b.origin.startsWith(Aidoku.PREFIX)}\n${b.name}\n${b.kind}\n$intro") {
      if (clueCache.size > 4000) clueCache.clear()
      val out = HashMap<String, Double>()
      fun add(t: String, v: Double) { if (v > (out[t] ?: 0.0)) out[t] = v }
      for (k in b.kind.parts(if (Aidoku.isAidoku(b.origin)) "[,，;；/|・·]+" else "[,，;；\\s/|・·]+").map(::feedKey)) if (k.length in 2..6 && !k.has("完|连载|更新|字|分$|频$|vip|免费|\\d")) add(k, 1.0)
      labels(SearchRank.norm(b.kind), ::add)
      val all = themes + works.flatMap { it.second } + listOf("同人", "衍生")
      val name = Words.count(SearchRank.plain(b.name), all)
      val text = Words.count(SearchRank.plain(intro), all)
      for (w in name.keys + text.keys) {
        val weak = if (w in name) 0.8 else if (text[w]!! > 1) 0.6 else 0.35
        if (w in themes) add(w, weak)
        if (w == "同人" || w == "衍生") add("同人", weak)
        // 角色、地名很少有別的意思；「動畫、輕小說」這種就跟題材一樣看
        for ((n, l) in works) if (w in l) { val v = if (n == "综漫") weak else maxOf(weak, 0.7); add("作品:$n", v); add("同人", v) }
      }
      out
    }
    if (extra.isEmpty()) return own
    val out = HashMap(own)
    for (x in extra) if (x.isNotEmpty()) out[x] = 1.0
    labels(extra.joinToString("|")) { t, v -> out[t] = v }
    return out
  }
  /** 書源標的分類：寫「玄幻奇幻」也算玄幻 */
  private fun labels(t: String, add: (String, Double) -> Unit) {
    for (x in themes) if (x in t) add(x, 1.0)
    for ((n, l) in works) if (l.any { it in t }) { add("作品:$n", 1.0); add("同人", 1.0) }
    if (t.has("同人|衍生")) add("同人", 1.0)
  }
  fun tags(b: Book, extra: Set<String> = emptySet()): Set<String> = clues(b, extra).keys
  private fun weight(t: String) = if (t in common) 0.15 else if (t.startsWith("作品:")) 1.6 else if (t == "都市" || t == "玄幻") 0.7 else 1.0

  /** [why]：跟書架上哪一本像；空的是單純照好壞和書源順序。[same]：真正加分的題材，由大到小。[sure]：夠像，可以放今日精選 */
  class Pick(val book: Book, val why: String = "", /** 試新題材：書架上沒有的題材 */ val new: String = "", val same: List<String> = emptyList(), val author: Boolean = false, val sure: Boolean = false) {
    /** 寫給人看的原因 */
    val reason: String get() {
      val l = same.take(2).map(::tagName)
      return if (author) "你看過這位作者" else if (l.isEmpty()) "" else "同類：" + l.joinToString("、")
    }
  }
  /** 書架歸納出來的口味。最近在看、真的花時間看、看完的影響大；加了沒看的小；翻幾章就放著的和說過不喜歡的會拉低同類。
   *  [past]：看過但已經不在書架上的。[seconds]：每本書讀了幾秒 */
  class Taste(books: List<Book>, dislike: List<Book> = emptyList(), past: List<Book> = emptyList(), seconds: Map<String, Int> = emptyMap(), now: Long = System.currentTimeMillis()) {
    internal class Liked(val book: Book, val tags: Map<String, Double>, val weight: Double) { var group = "" }
    internal val tags = HashMap<String, Double>()
    internal val authors = HashMap<String, Double>()
    internal val have = HashSet<String>()
    internal val shelf = ArrayList<Liked>()
    /** 口味分成幾群、各佔多少：同時看同人和末世，兩種都要推 */
    var groups: Map<String, Double> = emptyMap(); private set
    /** 完全不要的題材 */
    val banned = HashSet<String>()
    init {
      val warm = HashMap<String, Double>()
      val cold = HashMap<String, Double>()
      (books + past).forEachIndexed { i, b ->
        have += key(b)
        val sec = seconds[b.bookUrl] ?: 0
        val gone = i >= books.size
        // 看不到半小時就移出書架，多半是不合口味
        if (gone && sec < 1800) return@forEachIndexed
        val t = clues(b)
        if (dropped(b, sec, now)) { for (x in t.keys) cold.merge(x, 1.0, Double::plus); return@forEachIndexed }
        val days = maxOf(0.0, (now - b.lastReadTime) / 86_400_000.0)
        var w = if (b.lastReadTime > 0) 0.4 + exp(-days / 45) else 0.3
        w += minOf(b.durChapterIndex, 200) / 200.0 * 0.6
        w += minOf(ln(1 + sec / 3600.0) / ln(2.0) / 4, 1.0) * 1.2
        if (b.totalChapters > 20 && b.durChapterIndex + 1 >= b.totalChapters * 95 / 100) w += 0.4
        if (gone) w *= 0.6
        val n = sqrt(maxOf(t.values.sum(), 1.0))
        for ((x, v) in t) { tags.merge(x, w * weight(x) * v / n, Double::plus); warm.merge(x, 1.0, Double::plus) }
        val a = SearchRank.author(b.author)
        if (a.length > 1) authors.merge(a, w, Double::plus)
        shelf += Liked(b, t, w)
      }
      // 只有一本書有的題材先打折，可能只是那本的簡介剛好寫到
      if (shelf.size > 2) for ((x, n) in warm) if (n < 2) tags.computeIfPresent(x) { _, v -> v * 0.5 }
      for ((x, n) in cold) { val k = (warm[x] ?: 0.0) + 1; tags.computeIfPresent(x) { _, v -> v * k / (k + n * 0.5) } }
      for (b in dislike) {
        have += key(b)
        for (x in tags(b)) tags.computeIfPresent(x) { _, v -> v * 0.85 }
        authors.remove(SearchRank.author(b.author))
      }
      val g = HashMap<String, Double>()
      for (s in shelf) {
        val work = s.tags.keys.any { it.startsWith("作品:") }
        s.group = s.tags.keys.filter { it !in common && !(work && it == "同人") }.minWithOrNull(compareBy({ -(tags[it] ?: 0.0) }, { it })) ?: ""
        g.merge(s.group, s.weight, Double::plus)
      }
      share(g)
    }
    private fun share(g: Map<String, Double>) { val all = g.values.sum(); groups = if (all > 0) g.mapValues { it.value / all } else g }
    /** 照「我的口味」裡調的比重改：2 多推、0.4 少推、0 不推 */
    fun adjust(m: Map<String, Double>) {
      val most = maxOf(tags.filterKeys { it !in common }.values.maxOrNull() ?: 0.0, 0.5)
      val g = HashMap(groups)
      for ((x, v) in m) {
        if (v == 0.0) { banned += x; tags.remove(x); g.remove(x) }
        // 書架上沒有的題材也可以自己加
        else if (v > 1) { tags[x] = maxOf((tags[x] ?: 0.0) * v, most * 0.8); g[x] = maxOf((g[x] ?: 0.0) * v, 0.15) }
        else { tags.computeIfPresent(x) { _, o -> o * v }; g.computeIfPresent(x) { _, o -> o * v } }
      }
      share(g)
    }
    class Row(val tag: String, val share: Double, val books: List<String>)
    /** 給「我的口味」看的：題材、佔多少、從哪幾本書看出來的 */
    val rows: List<Row> get() {
      val l = tags.filterKeys { it !in common && it != "同人" }
      val full = maxOf(l.values.maxOrNull() ?: 0.0, 0.001)
      return l.entries.sortedWith(compareBy({ -it.value }, { it.key })).map { x -> Row(x.key, x.value / full, shelf.filter { x.key in it.tags }.sortedByDescending { it.weight }.take(3).map { it.book.name }) }
    }
    /** 最常看的作者（原本的寫法） */
    val writers: List<String> get() = authors.entries.sortedWith(compareBy({ -it.value }, { it.key })).mapNotNull { a -> shelf.firstOrNull { SearchRank.author(it.book.author) == a.key }?.book?.author?.trim() }.filter { it !in setOf("佚名", "未知", "匿名") }
    /** 讀得最多的書 */
    val favorites: List<String> get() = shelf.sortedByDescending { it.weight }.map { it.book.name }
    /** 最常看的題材 */
    val top: List<String> get() = tags.filterKeys { it !in common }.entries.sortedWith(compareBy({ -it.value }, { it.key })).map { it.key }
  }

  /** 書本身好不好：評分、上榜名次、資料齊不齊 */
  fun quality(b: Book, hot: Double = 0.0): Double {
    var q = 1 + 0.5 * minOf(hot, 1.0)
    rating(b)?.let { q *= (1 + (it - 8.5) * 0.35).coerceIn(0.4, 1.5) }
    if (b.coverUrl.isEmpty()) q *= 0.8
    if (b.intro.length < 20) q *= 0.85
    if (b.intro.has("QQ|扣扣|加群|书友群|書友群|求票|求收藏", true)) q *= 0.85
    return q
  }

  /** 翻了幾章就放著兩個禮拜以上；短篇不算 */
  fun dropped(b: Book, seconds: Int, now: Long = System.currentTimeMillis()) = b.lastReadTime > 0 && now - b.lastReadTime > 14 * 86_400_000L && b.durChapterIndex < 10 && seconds < 1200 && (b.totalChapters == 0 || b.totalChapters > 30)
  /** 這支手機上這一類書的口味；同類的書架是空的就看整個書架 */
  fun taste(all: List<Book>, type: Int, totals: List<ReadingStats.Entry> = ReadingStats.totals()): Taste {
    fun kind(t: Int) = if (t == 3) 0 else t
    val same = all.filter { kind(it.type) == type }
    val on = all.map { it.bookUrl }.toSet()
    val past = ArrayList<Book>()
    val sec = HashMap<String, Int>()
    for (e in totals) {
      sec[e.url] = e.seconds
      if (e.url in on || e.seconds < 600 || e.last <= 0) continue
      val n = ReadingStats.names[e.url] ?: continue
      if (n.size > 1 && n[0].isNotEmpty() && kind(n.getOrNull(4)?.toIntOrNull() ?: 0) == type) past += Book(name = n[0], author = n[1], bookUrl = e.url, lastReadTime = e.last)
    }
    return Taste(same.ifEmpty { all }, disliked, past, sec).also { it.adjust(tuning) }
  }

  /** 先挑真的跟書架同類的（光是都有穿越、系統不算），再比好壞；同一群口味、同書源、同作者的不會擠在一起 */
  fun recommend(l: List<Book>, tags: Map<String, Set<String>> = emptyMap(), hot: Map<String, Double> = emptyMap(), fades: Map<String, Double> = emptyMap(), taste: Taste): List<Pick> {
    val seen = HashSet(taste.have)
    fun of(b: Book) = clues(b, tags[key(b)] ?: emptySet())
    val c = l.filter { b -> fades[key(b)] != 0.0 && seen.add(key(b)) && (taste.banned.isEmpty() || of(b).none { it.value >= 0.5 && it.key in taste.banned }) }
    val t = c.map(::of)
    val q = c.map { quality(it, hot[key(it)] ?: 0.0) * (fades[key(it)] ?: 1.0) }
    val df = t.flatMap { it.keys }.groupingBy { it }.eachCount()
    val full = maxOf(taste.tags.values.maxOrNull() ?: 0.0, 0.001)
    val fullAuthor = maxOf(taste.authors.values.maxOrNull() ?: 0.0, 0.001)
    val score = DoubleArray(c.size)
    val why = Array(c.size) { "" }
    val group = Array(c.size) { "" }
    val same = Array(c.size) { emptyList<String>() }
    val known = BooleanArray(c.size)
    val sure = BooleanArray(c.size)
    val near = ArrayList<Int>()
    for (i in c.indices) {
      // 每個題材加了多少分；只在書架出現一點點的題材不足以當理由，簡介提到一次的要有兩個以上
      val part = HashMap<String, Double>()
      var proof = 0.0
      var strong = 0
      for ((k, s) in t[i]) {
        val v = taste.tags[k] ?: continue
        val x = sqrt(v / full) * weight(k) * s * (0.6 + ln(1 + c.size.toDouble() / df[k]!!))
        score[i] += x
        if (weight(k) <= 0.5 || v / full <= 0.12) continue
        part[k] = x
        proof += s * weight(k)
        if (k != "同人" && s >= 0.5) strong += if (v / full >= 0.3) 2 else 1
      }
      var real = proof >= 0.4
      if (t[i].isNotEmpty()) score[i] /= sqrt(maxOf(t[i].entries.sumOf { weight(it.key) * it.value }, 0.3))
      taste.authors[SearchRank.author(c[i].author)]?.let { score[i] += 1.5 + it / fullAuthor; real = true; known[i] = true }
      sure[i] = known[i] || strong >= 2
      same[i] = part.entries.sortedWith(compareBy({ -it.value }, { it.key })).map { it.key }.let { p -> if (p.any { it.startsWith("作品:") }) p - "同人" else p }
      score[i] *= q[i]
      if (real) {
        near += i
        val a = SearchRank.author(c[i].author)
        var best = 0.0
        for (s in taste.shelf) {
          // 照真正加分的題材來比，不是看有沒有隨便一個詞相同
          var v = s.tags.entries.sumOf { (part[it.key] ?: 0.0) * it.value }
          if (a.length > 1 && a == SearchRank.author(s.book.author)) v += 3
          v *= s.weight
          if (v > best) { best = v; why[i] = s.book.name; group[i] = s.group }
        }
      }
    }
    val left = ArrayList(near)
    val out = ArrayList<Pick>()
    val source = HashMap<String, Int>()
    val author = HashMap<String, Int>()
    val used = HashMap<String, Int>()
    while (left.isNotEmpty()) {
      val i = left.maxByOrNull { score[it] * 0.92.pow(source[c[it].origin] ?: 0) * 0.4.pow(if (c[it].author.isEmpty()) 0 else author[c[it].author] ?: 0) / (1 + (used[group[it]] ?: 0) / (1 + 4 * (taste.groups[group[it]] ?: 0.0))) }!!
      used.merge(group[i], 1, Int::plus)
      left.remove(i)
      out += Pick(c[i], why[i], same = same[i], author = known[i], sure = sure[i])
      source.merge(c[i].origin, 1, Int::plus)
      author.merge(c[i].author, 1, Int::plus)
    }
    val picked = near.toSet()
    return out + c.indices.filter { it !in picked }.sortedByDescending { q[it] }.map { Pick(c[it]) }
  }

  /** 每十本換一本書架上沒有的題材；每個題材只試一本 */
  fun mix(l: List<Pick>, tags: Map<String, Set<String>> = emptyMap(), hot: Map<String, Double> = emptyMap(), taste: Taste, every: Int = 10): List<Pick> {
    val known = taste.tags.keys
    if (known.isEmpty()) return l
    val used = HashSet<String>()
    val new = ArrayList<Pick>()
    for (p in l.filter { it.why.isEmpty() && it.book.coverUrl.isNotEmpty() }.sortedByDescending { quality(it.book, hot[key(it.book)] ?: 0.0) }) {
      // 要很確定是這個題材才拿來試
      val t = clues(p.book, tags[key(p.book)] ?: emptySet()).filter { it.key !in common && it.value >= 0.6 }.keys
      val x = t.sorted().firstOrNull { it in themes || it.startsWith("作品:") } ?: continue
      if (t.any { it in known } || !used.add(x)) continue
      new += Pick(p.book, new = x)
      if (new.size >= 12) break
    }
    val ids = new.map { it.book.id }.toSet()
    val out = ArrayList(l.filter { it.book.id !in ids })
    var at = every - 3
    for (p in new) { if (at > out.size) break; out.add(at, p); at += every }
    return out
  }

  // MARK: 我的口味

  val tuning: Map<String, Double> get() = Prefs.map("discoverTaste").mapNotNull { (k, v) -> (v as? Number)?.let { k to it.toDouble() } }.toMap()
  fun tune(x: String, v: Double) = Prefs.set("discoverTaste", if (v == 1.0) tuning - x else tuning + (x to v))
  /** 內部都用簡體比對，顯示時照介面語言 */
  fun tagName(t: String): String { val s = if (t.startsWith("作品:")) t.drop(3) + "同人" else t; return if (AppLocale.simplified) s else ChineseConvert.convert(s, "s2tw") }
  val allThemes: List<String> get() = themes.filter { it !in common }
  fun undislike(b: Book) = Prefs.set("discoverDislike", (Prefs.list("discoverDislike") ?: emptyList<Any?>()).filter { key(Book.of(it.asMap())) != key(b) })

  class Wish(val word: String, val author: Boolean)
  /** 分類和榜單以外的書：用口味去常用的書源搜。每天換一組 */
  fun wishes(t: Taste, day: Int = day()): List<Wish> {
    fun turn(l: List<String>, n: Int) = if (l.isEmpty()) emptyList() else List(minOf(n, l.size)) { l[(day * n + it) % l.size] }
    return turn(t.writers.take(8), 2).map { Wish(it, true) } + turn(t.top.filter { it != "同人" }.take(6), 2).map { Wish(it.removePrefix("作品:"), false) }
  }
  suspend fun widen(t: Taste, src: List<BookSource>): List<Book> = coroutineScope {
    val s = src.filter { it.searchUrl.isNotBlank() || Aidoku.isAidoku(it.url) }
    if (s.isEmpty()) return@coroutineScope emptyList()
    wishes(t).flatMapIndexed { i, w -> List(minOf(2, s.size)) { k ->
      async {
        val l = try { limited(15) { search(s[(i + k) % minOf(s.size, 4)], w.word, i + k) } } catch (e: CancellationException) { throw e } catch (_: Exception) { emptyList() }
        if (w.author) l.filter { SearchRank.author(it.author) == SearchRank.author(w.word) } else l.filter { b -> tags(b).any { it.endsWith(w.word) } || w.word in SearchRank.norm(b.name) }.take(20)
      }
    } }.awaitAll().flatten()
  }

  /** 跟這本同類的；[have] 是不用再推的 */
  fun similar(b: Book, l: List<Book>, tags: Map<String, Set<String>> = emptyMap(), hot: Map<String, Double> = emptyMap(), have: Set<String> = emptySet()): List<Book> {
    val t = Taste(listOf(only(b)))
    t.have += have
    return recommend(l, tags, hot, taste = t).filter { it.why.isNotEmpty() }.map { it.book }
  }
  /** 只看這本書是什麼，不管讀到哪 */
  fun only(b: Book) = b.copy(lastReadTime = System.currentTimeMillis())
  /** 看不出是什麼題材（書源沒給標籤，簡介也看不出來） */
  fun vague(b: Book) = clues(b).none { it.key !in common && it.value >= 0.5 }
  /** 借別的書源同一本書的標籤和簡介，只拿來比對 */
  fun borrow(b: Book, l: List<Book>): Book {
    var x = b
    for (c in l) {
      if (ChangeSource.score(x, c) != 2) continue
      if (c.kind.isNotEmpty()) x = x.copy(kind = x.kind + (if (x.kind.isEmpty()) "" else ",") + c.kind)
      if (x.intro.isEmpty()) x = x.copy(intro = c.intro)
      if (!vague(x)) break
    }
    return x
  }
  /** 書架上最常用的書源排前面 */
  fun usual(l: List<BookSource>, shelf: List<Book>): List<BookSource> = shelf.groupingBy { it.origin }.eachCount().let { n -> l.sortedByDescending { n[it.url] ?: 0 } }
  /** 用書源搜尋；[i] 錯開執行緒 */
  suspend fun search(s: BookSource, k: String, i: Int = 0): List<Book> = Aidoku.source(s.url)?.let { a -> withContext(Quiet.on) { Aidoku.find(a, k) } } ?: WebBook(s, ScriptWorker.search[i % ScriptWorker.search.size]).search(k)

  /** 說過不喜歡的書 */
  val disliked get() = (Prefs.list("discoverDislike") ?: emptyList<Any?>()).map { Book.of(it.asMap()) }
  fun dislike(b: Book) = Prefs.set("discoverDislike", (listOf(mapOf("name" to b.name, "author" to b.author, "kind" to b.kind, "intro" to b.intro.take(300), "origin" to b.origin, "bookUrl" to b.bookUrl)) + (Prefs.list("discoverDislike") ?: emptyList<Any?>())).take(200))
  /** 今日精選：從最合口味的前幾本裡每天換一組 */
  fun today(l: List<Pick>, count: Int = 5, day: Int = day()): List<Pick> {
    val n = minOf(l.size, count * 3)
    return if (n <= count) l.take(n) else (0 until count).map { l[(day * count + it) % n] }
  }
  /** 書源照讀者資料算的（個性推薦、猜你喜歡），比編輯推薦更有參考價值 */
  fun personal(f: Feed) = f.has(Section.PICK) && SearchRank.norm(f.title).has("个性|猜你|为你|专属|foryou")
  /** 書源自己的推薦欄，一個書源最多兩欄 */
  fun picks(f: List<Feed>): List<Feed> {
    val n = HashMap<String, Int>()
    return f.filter { it.has(Section.PICK) && it.key != "全部" }.sortedBy { !personal(it) }.filter { n.merge(it.origin, 1, Int::plus)!! <= 2 }.take(12)
  }
  /** 推薦的候選：書源的個人化推薦、各書源裡符合每一群口味的分類，加上前兩個榜單 */
  fun favorites(f: List<Feed>, taste: Taste): List<Feed> {
    val out = LinkedHashMap<String, Feed>()
    for (x in picks(f).filter(::personal).take(6)) out[x.id] = x
    val groups = taste.groups.filter { it.key.isNotEmpty() && it.value > 0.05 }.entries.sortedWith(compareBy({ -it.value }, { it.key })).take(5).map { it.key }
    for (t in (groups + taste.top).distinct().take(7)) {
      val p = if (t == "同人" || t.startsWith("作品:")) "同人|衍生|轻小说|综漫|动漫|二次元" + (if (t.startsWith("作品:")) "|" + t.drop(3) else "") else Regex.escape(t)
      val used = HashSet<String>()
      for (x in f) if (x.has(Section.CATEGORY) && used.size < 4 && x.key.has(p) && x.id !in out && used.add(x.source.url)) out[x.id] = x
    }
    val ranks = HashMap<String, Int>()
    var n = 0
    for (x in f) if (n < 12 && x.has(Section.RANK) && (ranks[x.origin] ?: 0) < 2) { ranks.merge(x.origin, 1, Int::plus); n++; out[x.id] = x }
    return out.values.toList()
  }

  // MARK: 參與的書源

  fun type(s: BookSource) = if (s.type == 3) 0 else s.type
  /** 在設定裡關掉的書源 */
  val blocked get() = Prefs.strings("discoverBlocked").toSet()
  fun block(u: Set<String>, on: Boolean) { if (!on) DiscoverCache.shared.revive(u); Prefs.set("discoverBlocked", (if (on) blocked + u else blocked - u).sorted()) }
  fun chosen(all: List<BookSource>, type: Int): List<BookSource> = blocked.let { b -> all.filter { type(it) == type && it.url !in b } }

  // MARK: 連線

  /** 自己的執行緒，慢的書源不會擋到搜尋和一般發現頁 */
  private val workers = List(4) { ScriptWorker("discover$it") }
  private fun web(s: BookSource) = WebBook(s, workers[Math.floorMod(s.url.hashCode(), workers.size)])
  private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

  suspend fun kinds(s: BookSource, refresh: Boolean): List<Feed> = withContext(Dispatchers.Default) {
    val a = Aidoku.source(s.url)
    val hash = if (a != null) "aidoku ${a.version}" else s.exploreUrl.md5
    if (!refresh) DiscoverCache.shared.feeds(s, hash)?.let { return@withContext it }
    val l = if (a != null) limited(30) { kinds(a) } else limited { feeds(s, web(s).kinds(refresh)) }
    if (l.isNotEmpty()) DiscoverCache.shared.put(s, hash, l)
    l
  }
  suspend fun books(f: Feed, page: Int): List<Book> = try {
    (Aidoku.source(f.origin)?.let { a -> limited(30) { books(a, f.url, page) } } ?: limited { web(f.source).explore(f.url, page) })
      // 主執行緒合併書單時直接用，不用當場轉換
      .also { l -> withContext(Dispatchers.Default) { l.forEach { key(it) } }; DiscoverCache.shared.ok(f.origin) }
  } catch (e: CancellationException) { throw e } catch (e: Exception) { DiscoverCache.shared.fail(f.origin); throw e }

  /** 太久沒回應就先放棄，讓其他書源的結果出來。背景載入時網站要驗證也不跳視窗，直接算這個書源失敗 */
  suspend fun <T : Any> limited(seconds: Int = 20, f: suspend () -> T): T {
    val t = scope.async(Quiet.on) { f() }
    return withTimeoutOrNull(seconds * 1000L) { t.await() } ?: run { t.cancel(); throw AppError("連線逾時") }
  }
}
