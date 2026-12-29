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
    val id = "${source.url}|$title|$url"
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
    if (s.isEmpty() && t.has("推荐|精选|首页|猜你|^全部$|recommend|featured|foryou")) s += Section.PICK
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
    url.startsWith(HOME) -> if (page > 1) emptyList() else homes[s.id]?.getOrNull(url.removePrefix(HOME).toIntOrNull() ?: -1)?.let { Aidoku.books(s, it) } ?: emptyList()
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
  fun rating(b: Book): Double? = b.kind.parts("[,，;；\\s/|·]+").firstNotNullOfOrNull { it.rx("^([1-9]\\.[0-9]{1,2}|10(?:\\.0)?|[1-9](?=分))分?$")?.get(1)?.toDoubleOrNull() }
  /** 還在連載、章數或字數不多；null 是書源沒給，看不出來 */
  fun fresh(b: Book): Boolean? {
    if (finished(b) == true) return false
    chapter(b)?.let { return it in 1..200 }
    words(b)?.let { if (it > 100) return it <= 500_000 }
    return null
  }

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

  fun tags(b: Book, extra: Set<String> = emptySet()): Set<String> {
    val kinds = b.kind.parts(if (Aidoku.isAidoku(b.origin)) "[,，;；/|・·]+" else "[,，;；\\s/|・·]+").map(::feedKey).filter { it.length in 2..6 && !it.has("完|连载|更新|字|分$|频$|vip|免费|\\d") }
    val text = SearchRank.norm(b.name + b.kind + b.intro.take(300)) + "|" + extra.joinToString("|")
    val out = (kinds + themes.filter { it in text } + extra.filter { it.isNotEmpty() }).toMutableSet()
    val ip = works.filter { (_, l) -> l.any { it in text } }.map { it.first }
    if (ip.isNotEmpty() || text.has("同人|衍生")) out += ip.map { "作品:$it" } + "同人"
    return out
  }
  private fun weight(t: String) = if (t in common) 0.15 else if (t.startsWith("作品:")) 1.6 else if (t == "都市" || t == "玄幻") 0.7 else 1.0

  /** [why]：跟書架上哪一本像；空的是單純照好壞和書源順序 */
  class Pick(val book: Book, val why: String = "")
  /** 書架歸納出來的口味。最近在看、看得多的書影響比較大，加了沒看的比較小；說過不喜歡的會拉低同類 */
  class Taste(books: List<Book>, dislike: List<Book> = emptyList(), now: Long = System.currentTimeMillis()) {
    internal class Liked(val name: String, val tags: Set<String>, val weight: Double)
    internal val tags = HashMap<String, Double>()
    internal val authors = HashMap<String, Double>()
    internal val have = HashSet<String>()
    internal val shelf = ArrayList<Liked>()
    init {
      for (b in books) {
        have += key(b)
        val days = maxOf(0.0, (now - b.lastReadTime) / 86_400_000.0)
        val w = (if (b.lastReadTime > 0) 0.4 + exp(-days / 45) else 0.3) + minOf(b.durChapterIndex, 200) / 200.0
        val t = tags(b)
        for (x in t) tags.merge(x, w * weight(x) / sqrt(t.size.toDouble()), Double::plus)
        val a = SearchRank.author(b.author)
        if (a.length > 1) authors.merge(a, w, Double::plus)
        shelf += Liked(b.name, t, w)
      }
      for (b in dislike) {
        have += key(b)
        for (x in tags(b)) tags.computeIfPresent(x) { _, v -> v * 0.85 }
        authors.remove(SearchRank.author(b.author))
      }
    }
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

  /** 先挑真的跟書架同類的（光是都有穿越、系統不算），再比好壞；同書源、同作者的不會擠在一起 */
  fun recommend(l: List<Book>, tags: Map<String, Set<String>> = emptyMap(), hot: Map<String, Double> = emptyMap(), taste: Taste): List<Pick> {
    val seen = HashSet(taste.have)
    val c = l.filter { seen.add(key(it)) }
    val t = c.map { tags(it, tags[key(it)] ?: emptySet()) }
    val q = c.map { quality(it, hot[key(it)] ?: 0.0) }
    val df = t.flatten().groupingBy { it }.eachCount()
    val full = maxOf(taste.tags.values.maxOrNull() ?: 0.0, 0.001)
    val fullAuthor = maxOf(taste.authors.values.maxOrNull() ?: 0.0, 0.001)
    val score = DoubleArray(c.size)
    val why = Array(c.size) { "" }
    val near = ArrayList<Int>()
    for (i in c.indices) {
      var real = false
      for (k in t[i]) {
        val v = taste.tags[k] ?: continue
        // 只在書架出現一點點的題材不足以當理由
        if (weight(k) > 0.5 && v / full > 0.12) real = true
        score[i] += v / full * weight(k) * (0.6 + ln(1 + c.size.toDouble() / df[k]!!))
      }
      if (t[i].isNotEmpty()) score[i] /= sqrt(t[i].sumOf { weight(it) })
      taste.authors[SearchRank.author(c[i].author)]?.let { score[i] += 1.5 + it / fullAuthor; real = true }
      score[i] *= q[i]
      if (real) {
        near += i
        why[i] = taste.shelf.map { s -> s.name to s.tags.filter { it in t[i] && weight(it) > 0.5 }.sumOf { weight(it) } * s.weight }.filter { it.second > 0 }.maxByOrNull { it.second }?.first ?: ""
      }
    }
    val left = ArrayList(near)
    val out = ArrayList<Pick>()
    val source = HashMap<String, Int>()
    val author = HashMap<String, Int>()
    while (left.isNotEmpty()) {
      val i = left.maxByOrNull { score[it] * 0.92.pow(source[c[it].origin] ?: 0) * 0.4.pow(if (c[it].author.isEmpty()) 0 else author[c[it].author] ?: 0) }!!
      left.remove(i)
      out += Pick(c[i], why[i])
      source.merge(c[i].origin, 1, Int::plus)
      author.merge(c[i].author, 1, Int::plus)
    }
    val picked = near.toSet()
    return out + c.indices.filter { it !in picked }.sortedByDescending { q[it] }.map { Pick(c[it]) }
  }

  /** 說過不喜歡的書 */
  val disliked get() = (Prefs.list("discoverDislike") ?: emptyList<Any?>()).map { Book.of(it.asMap()) }
  fun dislike(b: Book) = Prefs.set("discoverDislike", (listOf(mapOf("name" to b.name, "author" to b.author, "kind" to b.kind, "intro" to b.intro.take(300), "origin" to b.origin, "bookUrl" to b.bookUrl)) + (Prefs.list("discoverDislike") ?: emptyList<Any?>())).take(200))
  /** 今日精選：從最合口味的前幾本裡每天換一組 */
  fun today(l: List<Pick>, count: Int = 5, day: Int = ((System.currentTimeMillis() + java.util.TimeZone.getDefault().getOffset(System.currentTimeMillis())) / 86_400_000).toInt()): List<Pick> {
    val n = minOf(l.size, count * 3)
    return if (n <= count) l.take(n) else (0 until count).map { l[(day * count + it) % n] }
  }
  /** 推薦的候選：各書源裡符合常看題材的分類，加上前兩個榜單 */
  fun favorites(f: List<Feed>, taste: Taste): List<Feed> {
    val out = LinkedHashMap<String, Feed>()
    for (t in taste.top.take(6)) {
      val p = if (t == "同人" || t.startsWith("作品:")) "同人|衍生|轻小说|综漫|动漫|二次元" + (if (t.startsWith("作品:")) "|" + t.drop(3) else "") else Regex.escape(t)
      val used = HashSet<String>()
      for (x in f) if (x.has(Section.CATEGORY) && used.size < 4 && x.key.has(p) && x.id !in out && used.add(x.source.url)) out[x.id] = x
    }
    val ranks = HashMap<String, Int>()
    var n = 0
    for (x in f) if (n < 12 && x.has(Section.RANK) && (ranks[x.source.url] ?: 0) < 2) { ranks.merge(x.source.url, 1, Int::plus); n++; out[x.id] = x }
    return out.values.toList()
  }

  // MARK: 參與的書源

  fun type(s: BookSource) = if (s.type == 3) 0 else s.type
  /** 在設定裡關掉的書源 */
  val blocked get() = Prefs.strings("discoverBlocked").toSet()
  fun block(u: Set<String>, on: Boolean) = Prefs.set("discoverBlocked", (if (on) blocked + u else blocked - u).sorted())
  fun chosen(all: List<BookSource>, type: Int): List<BookSource> = blocked.let { b -> all.filter { type(it) == type && it.url !in b } }

  // MARK: 連線

  /** 自己的執行緒，慢的書源不會擋到搜尋和一般發現頁 */
  private val workers = List(4) { ScriptWorker("discover$it") }
  private fun web(s: BookSource) = WebBook(s, workers[Math.floorMod(s.url.hashCode(), workers.size)])
  private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

  suspend fun kinds(s: BookSource, refresh: Boolean): List<Feed> = Aidoku.source(s.url)?.let { a -> limited(30) { kinds(a) } } ?: limited { feeds(s, web(s).kinds(refresh)) }
  suspend fun books(f: Feed, page: Int): List<Book> = (Aidoku.source(f.source.url)?.let { a -> limited(30) { books(a, f.url, page) } } ?: limited { web(f.source).explore(f.url, page) })
    // 主執行緒合併書單時直接用，不用當場轉換
    .also { l -> withContext(Dispatchers.Default) { l.forEach { key(it) } } }

  /** 太久沒回應就先放棄，讓其他書源的結果出來。背景載入時網站要驗證也不跳視窗，直接算這個書源失敗 */
  suspend fun <T : Any> limited(seconds: Int = 20, f: suspend () -> T): T {
    val t = scope.async(Quiet.on) { f() }
    return withTimeoutOrNull(seconds * 1000L) { t.await() } ?: run { t.cancel(); throw AppError("連線逾時") }
  }
}
