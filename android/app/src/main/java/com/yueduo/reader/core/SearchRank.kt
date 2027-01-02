package com.yueduo.reader.core

import kotlinx.coroutines.CancellationException
import java.text.Normalizer
import java.util.concurrent.ConcurrentHashMap

/** 替搜尋結果打分數。書源常常回一堆不相干的熱門書，排序不能只看有幾個書源 */
class SearchRank(key: String) {
  /** 書名和關鍵字的關係 */
  enum class Title { SAME, CONTAINS, NONE }
  /** 0 書名相同 1 書名開頭或作者相同 2 書名包含 3 標籤、作者或讀音相近 4 只有簡介提到 5 都沒有 */
  class Hit(val level: Int, val title: Title)

  private val k = key.cut("^[a-zA-Z][:：]")
  private val whole = norm(k)
  private val terms = k.trim().parts("\\s+").map(::norm).filter { it.isNotEmpty() }.ifEmpty { listOf(whole) }
  private val sounds = terms.map(::sound)

  fun hit(b: Book): Hit {
    if (whole.isEmpty()) return Hit(2, Title.NONE)
    val n = title(b.name)
    val a = norm(b.author)
    if (n == whole) return Hit(0, Title.SAME)
    if (n.startsWith(whole)) return Hit(1, Title.CONTAINS)
    if (terms.all { it in n }) return Hit(2, Title.CONTAINS)
    if (a.isNotEmpty() && a == whole) return Hit(1, Title.NONE)
    val tags = n + "|" + a + "|" + norm(b.kind)
    if (terms.all { it in tags } || near(n)) return Hit(3, Title.NONE)
    val all = tags + "|" + norm(b.intro.take(600)) + "|" + norm(b.lastChapter)
    return Hit(if (terms.all { it in all } || near(all)) 4 else UNRELATED, Title.NONE)
  }
  /** 打錯字：三個字以上讀音相同，或四個字以上只差一個字 */
  private fun near(s: String): Boolean {
    var py: List<String>? = null
    for ((t, p) in terms.zip(sounds)) {
      if (t in s) continue
      if (t.length < 3 || s.length < t.length || !t.all(::han)) return false
      val y = py ?: sound(s).also { py = it }
      if ((0..s.length - t.length).none { i -> t.indices.all { y[i + it] == p[it] } || t.length >= 4 && t.indices.count { s[i + it] != t[it] } <= 1 }) return false
    }
    return true
  }

  companion object {
    const val UNRELATED = 5
    /** 不分繁簡、全半形、大小寫、空格與標點 */
    fun norm(s: String): String = ChineseConvert.convert(Normalizer.normalize(s, Normalizer.Form.NFKC), "t2s").cut("[\\s\\p{P}\\p{S}]").lowercase()
    /** 轉成簡體、半形、小寫，標點留著 */
    fun plain(s: String): String = ChineseConvert.convert(Normalizer.normalize(s, Normalizer.Form.NFKC), "t2s").lowercase()
    /** 書名：再去掉（全本）【完結】(1-200) 這類附註 */
    fun title(s: String): String = norm(s.cut("[（(\\[【]\\s*(全本|全集|完|完[结結本]|已完[结結]|[连連][载載]中?|精校[^)）\\]】]*|\\d+\\s*[-~－–]\\s*\\d+\\s*章?)\\s*[)）\\]】]")).ifEmpty { norm(s) }
    fun author(s: String) = norm(s.cut("^(作\\s*者|author)\\s*[:：]?\\s*", true))
    private fun han(c: Char) = c.code in 0x3400..0x9FFF
    private val cache = ConcurrentHashMap<Char, String>()
    private fun sound(s: String): List<String> = s.map { c -> if (!han(c)) c.toString() else cache.getOrPut(c) { Host.pinyin(c.toString()) ?: c.toString() } }

    private val groups = listOf(listOf("原神", "提瓦特"), listOf("崩壞", "崩鐵", "星穹鐵道", "崩壞三"), listOf("鳴潮", "漂泊者"), listOf("絕區零", "星見雅"), listOf("貓娘", "貓耳"), listOf("鬥羅", "鬥羅大陸", "唐三"), listOf("鬥破", "鬥破蒼穹", "蕭炎"),
      listOf("明日方舟", "羅德島"), listOf("碧藍航線", "艦娘"), listOf("碧藍檔案", "蔚藍檔案"), listOf("寶可夢", "神奇寶貝", "精靈寶可夢"), listOf("火影", "火影忍者"), listOf("海賊王", "航海王"), listOf("哈利波特", "霍格華茲"))
    /** 常一起找的詞，給使用者自己點 */
    fun related(key: String): List<String> { val k = norm(key); val q = SearchRank(key); return groups.firstOrNull { g -> g.any { norm(it) == k || k.length >= 3 && q.near(norm(it)) } }?.filter { norm(it) != k } ?: emptyList() }
  }
}

/** 同一個關鍵字該用繁體還是簡體去問書源 */
object SearchForms {
  private val last = ConcurrentHashMap<String, Long>()
  fun charset(s: BookSource) = s.searchUrl.rx("charset\\\\?[\"']?\\s*[:=]\\s*\\\\?[\"']?([\\w-]+)", true)?.get(1)?.lowercase() ?: ""

  suspend fun run(key: String, charset: String, id: String, page: Int = 1, f: suspend (String) -> List<Book>): List<Book> {
    val hans = ChineseConvert.convert(key, "t2s")
    val cool = KvStore.get("searchCool_$id")?.toIntOrNull() ?: 0
    val hant = if (hans != key) key else ChineseConvert.convert(key, "s2t")
    val forms = if (charset.startsWith("gb") || cool > 0) listOf(hans) else if (charset.startsWith("big5")) listOf(hant) else {
      // 上次哪一種搜得到就先用哪一種
      val first = mapOf("hans" to hans, "hant" to hant)[KvStore.get("searchForm_$id")] ?: key
      if (hans == hant || page > 1) listOf(first) else listOf(first, if (first == hans) hant else hans)
    }
    if (cool > 0) last[id]?.let { val left = cool * 1000L - (System.currentTimeMillis() - it); if (left > 0) throw SearchWait(((left + 999) / 1000).toInt()) }
    val rank = SearchRank(key)
    var spare = emptyList<Book>()
    forms.forEachIndexed { i, k ->
      last[id] = System.currentTimeMillis()
      try {
        val l = f(k)
        if (l.any { rank.hit(it).level < SearchRank.UNRELATED }) { if (i > 0) KvStore.put("searchForm_$id", if (k == hans) "hans" else "hant"); return l }
        if (spare.isEmpty()) spare = l
      } catch (e: SearchWait) { KvStore.put("searchCool_$id", "${e.seconds}"); throw e } catch (e: Exception) { if (i == 0 || e is CancellationException) throw e }
    }
    return spare
  }
}

/** 記住每個書源平常多快；慢的、常失敗的排後面搜 */
object SearchHealth {
  private val m by lazy { ConcurrentHashMap(KvStore.get("searchHealth")?.let(Json::parse).asMap().mapValues { (it.value as? Number)?.toInt() ?: 3000 }) }
  fun cost(id: String) = m[id] ?: 3000
  fun note(id: String, ms: Int, ok: Boolean) { m[id] = (cost(id) + if (ok) ms else 30000) / 2 }
  fun save() = KvStore.put("searchHealth", Json.string(m))
}

/** 相關詞：從搜尋結果統計出來，再加上使用者自己的搜尋習慣。全部在手機上算，不多發請求 */
object SearchWords {
  class Doc(b: Book) { val name = b.name; val kind = b.kind; val intro = b.intro.take(160) }

  /** 含這些字的多半是句子的一部分，不是名詞 */
  private val glue = "的了是在我你他她它们們有不就也都和与與及或被把让讓给給从從到对對向为為之其此这這那哪什么麼吗嗎呢吧啊嘛着著过過得地很更最又再还還没沒会會能可要想说說上下里裡中个個一二两兩几幾来來去后後前时時当當而但却卻如若因所以于於".toSet()
  private val plain = ("小说 小说网 同人 同人小说 轻小说 漫画 动漫 全本 完结 完本 连载 连载中 已完结 作者 作品 简介 本书 书名 书友 读者 更新 最新 章节 第一章 免费 网友 上传 衍生 衍生同人 原创 其他 其它 其他小说 男生 女生 男频 女频 " +
    "穿越 重生 系统 世界 主角 开局 无敌 无限 故事 都市 玄幻 奇幻 武侠 仙侠 科幻 悬疑 历史 言情 现代 古代 游戏 竞技 校园 青春 恋爱 日常 爽文 热血 后宫 冒险 搞笑 幻想 异世界 综漫 诸天 群聊 聊天 聊天群 变身 直播 " +
    "开始 成为 发现 自己 人生 生活 时间 时代 时候 力量 实力 强者 最强 少年 少女 男人 女人 美女 女主 男主 女友 老婆 妹妹 姐姐 朋友 敌人 人类 众人 大家 所有 全部 一切 突然 居然 竟然 终于 只能 只要 只有 不断 选择 决定 需要 能力 任务 奖励 获得 觉醒 签到 金手指 " +
    "有声 有声书 听书 主播 演播 播讲 音频 视频 电影 短剧 影视 文学 网络 推荐 热门 排行 分类 标签 状态 字数 收藏 点击 阅读 在线 在线阅读 下载 目录 真的 知道 觉得 起来 出来 看到 听到 告诉 起点 番茄 飞卢 刺猬猫 晋江").split(' ').toSet()

  private class Stat { var docs = 0; var count = 0; var titles = 0; var last = -1; var lastTitle = -1; val left = HashMap<Char, Int>(); val right = HashMap<Char, Int>() }

  /** good：相關的結果；other：不相關的結果，拿來看哪些詞到處都有 */
  fun mine(key: String, all: List<Doc>, other: List<Doc>): List<String> {
    val q = SearchRank.norm(key)
    val good = all.take(250)
    if (q.isEmpty() || good.size < 3) return emptyList()
    val stat = HashMap<String, Stat>()
    val face = HashMap<String, String>()
    val tags = HashMap<String, Int>()
    var chars = 0
    good.forEachIndexed { i, d ->
      d.kind.parts("[,，、/|\\s]+").map(SearchRank::norm).toSet().filter { it.length in 2..8 }.forEach { tags.merge(it, 1, Int::plus) }
      for ((text, title) in listOf(d.name to true, d.kind to false, d.intro to false)) for (raw in pieces(text)) {
        val s = ChineseConvert.convert(raw, "t2s")
        val o = if (s.length == raw.length) raw else s
        chars += s.length
        for (a in s.indices) for (n in 1..6) {
          if (a + n > s.length) break
          // 每個字都是詞的開頭或結尾才數；單字只拿來算黏著度
          if (n > 1 && (s[a + n - 1] in glue || s[a] in glue)) break
          val w = s.substring(a, a + n)
          val x = stat.getOrPut(w) { Stat() }
          x.count++
          if (x.last != i) { x.last = i; x.docs++ }
          if (title && x.lastTitle != i) { x.lastTitle = i; x.titles++ }
          if (n > 1) {
            if (a > 0) x.left.merge(s[a - 1], 1, Int::plus)
            if (a + n < s.length) x.right.merge(s[a + n], 1, Int::plus)
            face.putIfAbsent(w, o.substring(a, a + n))
          }
        }
      }
    }
    val far = other.take(200).map { SearchRank.norm(it.name + it.kind + it.intro) }
    val out = ArrayList<Pair<String, Double>>()
    for ((w, x) in stat) {
      if (w.length < 2 || x.docs < 3 || w in q || w in plain) continue
      val tagged = (tags[w] ?: 0) >= 3
      if (!tagged) {
        // 旁邊幾乎總是同一個字：只是更長的詞的一截
        if (maxOf(x.left.values.maxOrNull() ?: 0, x.right.values.maxOrNull() ?: 0) >= x.count * 0.7) continue
        // 拆開來各自也很常見：只是剛好排在一起
        if ((1 until w.length).minOf { k -> x.count.toDouble() * chars / ((stat[w.substring(0, k)]?.count ?: 1).toDouble() * (stat[w.substring(k)]?.count ?: 1)) } < 6) continue
      }
      val near = x.docs.toDouble() / good.size
      val away = if (far.isEmpty()) 0.0 else far.count { w in it }.toDouble() / far.size
      if (away > 0 && near / away < 3) continue
      // 幾乎每本都有的是站方的固定文字
      if (good.size >= 8 && near > 0.8 && x.titles < 3) continue
      out += w to (x.docs + x.titles * 1.5 + if (tagged) 1 else 0) * when (w.length) { 2 -> 1.0; 3 -> 1.5; 4 -> 1.8; else -> 1.6 }
    }
    val pick = ArrayList<String>()
    for ((w, _) in out.sortedWith(compareBy({ -it.second }, { it.first }))) if (pick.none { w in it || it in w }) { pick += w; if (pick.size == 6) break }
    return pick.map { face[it] ?: it }
  }
  /** 連續的漢字 */
  private fun pieces(s: String) = s.split(Regex("[^\\u3400-\\u9FFF]+")).filter { it.length > 1 }

  // MARK: 使用者的習慣

  private var last: Pair<String, Long>? = null
  private fun habits() = KvStore.get("searchHabit")?.let(Json::parse).asMap().mapValues { e -> e.value.asMap().mapValues { (it.value as? Number)?.toDouble() ?: 0.0 } }
  @Synchronized private fun learn(a: String, b: String) {
    val k = SearchRank.norm(a)
    if (k.isEmpty() || k == SearchRank.norm(b)) return
    val h = habits().toMutableMap()
    var m = h[k] ?: emptyMap()
    val w = m.keys.firstOrNull { SearchRank.norm(it) == SearchRank.norm(b) } ?: b
    m = m + (w to minOf((m[w] ?: 0.0) + 1, 50.0))
    if (m.size > 20) m = m.entries.sortedByDescending { it.value }.take(15).associate { it.key to it.value }
    h[k] = m
    if (h.size > 200) h.entries.filter { it.key != k }.minByOrNull { it.value.values.maxOrNull() ?: 0.0 }?.let { h.remove(it.key) }
    KvStore.put("searchHabit", Json.string(h))
  }
  /** 每次搜尋都記；三分鐘內接著搜的算有關，出現兩次才會列出來 */
  fun searched(k: String, now: Long = System.currentTimeMillis()) { val p = last; last = k to now; if (p != null && now - p.second < 180_000) learn(p.first, k) }
  /** 點了相關詞，下次就排前面 */
  fun tapped(w: String, from: String) = learn(from, w)
  fun hide(w: String) = Prefs.set("searchHiddenWords", (Prefs.strings("searchHiddenWords") + SearchRank.norm(w)).takeLast(300))
  fun forget() { KvStore.put("searchHabit", null); last = null }
  /** 習慣 → 統計 → 內建；內建的只在不夠時補 */
  fun all(key: String, mined: List<String>): List<String> {
    val l = (habits()[SearchRank.norm(key)] ?: emptyMap()).entries.filter { it.value >= 2 }.sortedWith(compareBy({ -it.value }, { it.key })).map { it.key } + mined
    val have = (Prefs.strings("searchHiddenWords") + SearchRank.norm(key)).toHashSet()
    return (l + if (l.size < 3) SearchRank.related(key) else emptyList()).filter { have.add(SearchRank.norm(it)) }.take(6)
  }
}
