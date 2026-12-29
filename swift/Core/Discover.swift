import Foundation

/// 綜合發現：把好幾個書源的發現欄目分成完本、新書、榜單、分類，再合併成一份書單
enum Discover {
  enum Section: String, CaseIterable, Sendable { case pick, done, fresh, rank, category }

  struct Feed: Identifiable, Sendable {
    let source: BookSource
    let title: String, url: String
    let sections: Set<Section>
    var id: String { "\(source.url)|\(title)|\(url)" }
    /// 不同書源的同一個分類（玄幻、玄幻小說、簡繁）算同一個
    let key: String
  }

  /// 欄目名稱去掉表情與框線
  static func label(_ t: String) -> String {
    let s = t.trimmed.removing("^[\\p{S}\\p{P}\\p{M}\\s\\x{200D}]+").removing("[\\p{So}\\p{M}\\s\\x{200D}·•|｜~～\\-—_=*:：]+$").trimmed
    return s.isEmpty ? t.trimmed : s
  }
  static func sections(_ title: String) -> Set<Section> {
    let t = SearchRank.norm(title)
    func has(_ p: String) -> Bool { t.range(of: p, options: .regularExpression) != nil }
    var s = Set<Section>()
    if has("完本|完结|全本|^complete|^finished") { s.insert(.done) }
    if has("新书|新作|新品|新人|新锐|新晋|最新|更新|入库|上新|上架|黑马|潜力|^new|latest|recent|update") { s.insert(.fresh) }
    if has("榜|排行|热门|人气|畅销|月票|点击|热搜|热读|热播|飙升|收藏|推荐票|^热|top|popular|trending|^hot|rating|mostviewed|follow") { s.insert(.rank) }
    if s.isEmpty, has("推荐|精选|首页|猜你|^全部$|recommend|featured|foryou") { s.insert(.pick) }
    return s.isEmpty ? [.category] : s
  }

  static func feeds(_ s: BookSource, _ kinds: [ExploreKind]) -> [Feed] {
    var head = "", seen: [String: Int] = [:]
    var raw: [(name: String, head: String, url: String)] = []
    for k in kinds {
      let n = label(k.title)
      if n.isEmpty || !k.isLink { continue }
      if k.url.trimmed.isEmpty {
        head = n
        continue
      }
      // 書源裡自己帳號的書架、紀錄不是用來找新書的
      if k.isScriptLink || SearchRank.norm(n).range(of: "书架|历史阅读|阅读历史|阅读记录|最近阅读|^我的", options: .regularExpression) != nil { continue }
      raw.append((n, head, k.url))
      seen[n, default: 0] += 1
    }
    return raw.map { r in
      // 男頻、女頻底下常有同名分類，帶上所屬的標題才分得出來
      let t = seen[r.name] ?? 0 > 1 && !r.head.isEmpty ? "\(r.name)・\(r.head)" : r.name
      return Feed(source: s, title: t, url: r.url, sections: sections(r.name), key: feedKey(r.name))
    }
  }
  /// 英文分類對到中文，才能跟其他書源合併、也才比得出口味
  private static let english: [String: String] = [
    "action": "动作", "adventure": "冒险", "comedy": "搞笑", "drama": "剧情", "fantasy": "奇幻", "horror": "恐怖", "mystery": "悬疑", "romance": "恋爱", "scifi": "科幻", "sciencefiction": "科幻",
    "sliceoflife": "日常", "sports": "体育", "supernatural": "灵异", "historical": "历史", "martialarts": "武侠", "isekai": "异世界", "schoollife": "校园", "school": "校园", "psychological": "心理",
    "thriller": "惊悚", "harem": "后宫", "mecha": "机甲", "military": "军事", "medical": "医生", "game": "游戏", "games": "游戏", "magic": "魔法", "reincarnation": "重生", "timetravel": "穿越", "tragedy": "悲剧", "girlslove": "百合", "yuri": "百合",
  ]
  static func feedKey(_ t: String) -> String {
    let k = SearchRank.norm(t).removing("(小说|漫画|类|频道)$")
    return english[k] ?? k
  }

  // MARK: Aidoku 書源

  /// 包成一般書源的樣子，跟其他書源一起排、一起開關
  static func wrap(_ s: AidokuSource) -> BookSource {
    BookSource(["bookSourceUrl": s.origin, "bookSourceName": s.name, "bookSourceType": s.novel ? 0 : 2, "bookSourceGroup": "Aidoku"])
  }
  private static let listTag = "aidoku-page-list:", filterTag = "aidoku-page-filter:", homeTag = "aidoku-home:"

  /// 清單、首頁區塊、篩選裡的分類與狀態，都當成欄目
  static func feeds(_ s: AidokuSource, listings: [AListing], filters: [AidokuFilter], home: [AHomeSection]) -> [Feed] {
    let source = wrap(s)
    var out: [Feed] = [], seen = Set<String>()
    func add(_ title: String, _ url: String, _ sec: Set<Section>? = nil) {
      let n = label(title)
      if n.isEmpty || !seen.insert(url).inserted { return }
      out.append(Feed(source: source, title: n, url: url, sections: sec ?? sections(n), key: feedKey(n)))
    }
    func filter(_ t: String, _ f: [AFilter], _ sec: Set<Section>? = nil) { add(t, filterTag + code(f), sec) }
    func list(_ l: AListing, _ sec: Set<Section>? = nil) { add(l.name, listTag + JSON.string(["id": l.id, "name": l.name, "kind": l.kind]), sec) }
    // 清單和首頁區塊不是題材，名字看不出來就當推薦
    func place(_ t: String) -> Set<Section> { sections(t) == [.category] ? [.pick] : sections(t) }
    for l in listings { list(l, place(l.name)) }
    for (i, h) in home.enumerated() {
      let t = h.title?.trimmed ?? ""
      if h.kind == 5 {
        for f in h.filters { if let v = f.values, !v.isEmpty { filter(f.title, v) } }
      } else if let l = h.listing {
        list(l, h.ranking ? place(l.name).subtracting([.pick]).union([.rank]) : place(l.name))
      } else if !Aidoku.books(s, h).isEmpty {
        add(t.isEmpty ? "推薦" : t, homeTag + "\(i)", h.ranking ? [.rank] : t.isEmpty ? [.pick] : place(t))
      }
    }
    func value(_ f: AidokuFilter, _ i: Int) -> AFilter? { f.type == "select" ? .select(f.id, f.value(i)) : f.type == "multi-select" ? .multi(f.id, [f.value(i)], []) : nil }
    for f in filters {
      let n = SearchRank.norm(f.title + f.id)
      func has(_ p: String) -> Bool { n.range(of: p, options: .regularExpression) != nil }
      if f.type == "sort" {
        for w in [Section.rank, .fresh] where !out.contains(where: { $0.sections.contains(w) }) {
          if let i = f.options.firstIndex(where: { sections($0).contains(w) }) { filter(f.options[i], [.sort(f.id, i, false)], [w]) }
        }
      } else if has("状态|进度|status") {
        if !out.contains(where: { $0.sections.contains(.done) }), let i = f.options.firstIndex(where: { sections($0).contains(.done) }), let v = value(f, i) { filter(f.options[i], [v], [.done]) }
      } else if has("类型|分类|题材|标签|主题|genre|tag|categor|theme") {
        for i in f.options.indices.prefix(60) where SearchRank.norm(f.options[i]).range(of: "^(全部|不限|所有|all|any|none|其他|其它|)$", options: .regularExpression) == nil {
          if let v = value(f, i) { filter(f.options[i], [v], [.category]) }
        }
      }
    }
    // 至少要有一個能當推薦候選的
    if !out.contains(where: { !$0.sections.contains(.category) }) { filter("全部", [], [.pick]) }
    return out
  }
  private static func code(_ f: [AFilter]) -> String {
    var w = PostcardWriter()
    w.list(f) { $1.write(&$0) }
    return w.data.base64EncodedString()
  }
  static func filters(_ url: String) throws -> [AFilter] {
    var r = PostcardReader(Data(base64Encoded: url.dropPrefix(filterTag.count)) ?? Data())
    return try r.list { try AFilter(&$0) }
  }

  private static let homes = Locked<[String: [AHomeSection]]>([:])
  /// 背景載入，網站要驗證時不跳視窗，直接算這個書源失敗
  private static func kinds(_ s: AidokuSource) async throws -> [Feed] {
    try await limited(30) {
      try await AidokuRuntime.$quiet.withValue(true) {
        let rt = try await Aidoku.runtime(s.id), l = try await Aidoku.listings(s)
        let h = rt.has("get_home") ? (try? await rt.home { _ in }) ?? [] : []
        homes.with { $0[s.id] = h }
        return feeds(s, listings: l, filters: Aidoku.filters(s), home: h)
      }
    }
  }
  private static func books(_ s: AidokuSource, _ url: String, page: Int) async throws -> [Book] {
    if url.hasPrefix(homeTag) {
      let l = homes.with { $0[s.id] } ?? [], i = Int(url.dropPrefix(homeTag.count)) ?? -1
      return page == 1 && l.indices.contains(i) ? Aidoku.books(s, l[i]) : []
    }
    return try await limited(30) {
      try await AidokuRuntime.$quiet.withValue(true) {
        if url.hasPrefix(listTag), let j = JSON.parse(url.dropPrefix(listTag.count)) as? [String: Any] {
          return try await Aidoku.list(s, AListing(id: JSON.text(j["id"]), name: JSON.text(j["name"]), kind: (j["kind"] as? NSNumber)?.intValue ?? 0), page: page).0
        }
        return try await Aidoku.search(s, "", page: page, filters: try filters(url)).0
      }
    }
  }

  /// 同名分類合併，照第一次出現的順序
  static func grouped(_ l: [Feed]) -> [(name: String, feeds: [Feed])] {
    var order: [String] = [], m: [String: [Feed]] = [:]
    for f in l {
      let k = f.key.isEmpty ? f.title : f.key
      if m[k] == nil { order.append(k) }
      m[k, default: []].append(f)
    }
    return order.map { (label(m[$0]![0].title.components(separatedBy: "・")[0]), m[$0]!) }
  }

  static func key(_ b: Book) -> String { SearchRank.title(b.name) + "|" + SearchRank.norm(b.author) }
  /// 各書源輪流各出一本，同一本書只留第一個
  static func merge(_ lists: [[Book]], skip: Set<String> = []) -> [Book] {
    var seen = skip, out: [Book] = []
    for i in 0..<(lists.map(\.count).max() ?? 0) {
      for l in lists where i < l.count && seen.insert(key(l[i])).inserted { out.append(l[i]) }
    }
    return out
  }

  /// 書源有標示、或書名寫著（全本）才知道；nil 是沒標
  static func finished(_ b: Book) -> Bool? {
    let t = SearchRank.norm(b.kind)
    if t.range(of: "完本|完结|已完|全本", options: .regularExpression) != nil { return true }
    if b.name.range(of: "[（(\\[【]\\s*(全本|全集|完|已?完[结結本])\\s*[)）\\]】]", options: .regularExpression) != nil { return true }
    if b.lastChapter.range(of: "大结局|大結局|全书完|全書完|完本感言|完[结結]感言", options: .regularExpression) != nil { return true }
    if t.range(of: "连载|更新中", options: .regularExpression) != nil { return false }
    return nil
  }
  private static func match(_ s: String, _ p: String) -> [String]? {
    guard let r = try? NSRegularExpression(pattern: p, options: .caseInsensitive), let m = r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
    return (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } ?? "" }
  }
  /// 最新章節是第幾章
  static func chapter(_ b: Book) -> Int? {
    guard let m = match(b.lastChapter, "第\\s*([0-9]+|[零〇一二两兩三四五六七八九十百千]+)\\s*[章回话話节節]") else { return nil }
    if let n = Int(m[1]) { return n }
    var all = 0, now = 0
    for c in m[1] {
      switch c {
      case "千", "百", "十":
        all += max(now, 1) * (c == "千" ? 1000 : c == "百" ? 100 : 10)
        now = 0
      case "两", "兩": now = 2
      default: now = Array("零一二三四五六七八九").firstIndex(of: c) ?? 0
      }
    }
    return all + now
  }
  static func words(_ b: Book) -> Double? {
    if let m = match(b.wordCount, "([0-9]+(?:\\.[0-9]+)?)\\s*([万萬wk千亿億]?)(?![a-z])"), let n = Double(m[1]) {
      return n * (["万": 1e4, "萬": 1e4, "w": 1e4, "k": 1e3, "千": 1e3, "亿": 1e8, "億": 1e8][m[2].lowercased()] ?? 1)
    }
    return match(b.kind, "([0-9]+(?:\\.[0-9]+)?)\\s*[万萬]字").flatMap { Double($0[1]) }.map { $0 * 1e4 }
  }
  /// 十分制評分
  static func rating(_ b: Book) -> Double? {
    for t in b.kind.splitting("[,，;；\\s/|·]+") { if let m = match(t, "^([1-9]\\.[0-9]{1,2}|10(?:\\.0)?|[1-9](?=分))分?$"), let n = Double(m[1]) { return n } }
    return nil
  }
  /// 還在連載、章數或字數不多；nil 是書源沒給，看不出來
  static func fresh(_ b: Book) -> Bool? {
    if finished(b) == true { return false }
    if let c = chapter(b) { return c > 0 && c <= 200 }
    if let w = words(b), w > 100 { return w <= 500_000 }
    return nil
  }

  // MARK: 依書架推薦

  /// 書名、簡介裡看得出來的題材；很多書源不給分類，靠這個補
  private static let themes = "玄幻 仙侠 修仙 修真 武侠 都市 言情 历史 军事 科幻 游戏 电竞 体育 悬疑 推理 侦探 灵异 惊悚 恐怖 末世 末日 丧尸 无限流 诸天 系统 穿越 重生 快穿 穿书 签到 种田 经营 基建 领主 御兽 奇幻 魔法 校园 青春 娱乐 明星 直播 豪门 总裁 甜宠 宫斗 宅斗 女强 古言 现言 权谋 争霸 三国 大明 大唐 大秦 盗墓 探险 克苏鲁 赛博朋克 机甲 星际 洪荒 西游 神豪 赘婿 医生 官场 职场 复仇 搞笑 百合 耽美 治愈 冒险 热血 恋爱 后宫 变身 反派 病娇 群聊 聊天群 无敌 模拟器".components(separatedBy: " ")
  /// 到處都有的題材：看過穿越書不代表想看所有穿越書
  private static let common: Set<String> = ["系统", "穿越", "重生", "签到", "搞笑", "热血", "冒险", "恋爱", "校园", "青春", "无敌", "直播", "游戏", "魔法", "争霸", "小说", "爽文", "男频", "女频", "男生", "女生", "脑洞", "轻松", "其他"]
  /// 同人圈：書名多半只寫角色或地名，要認得出是哪部作品
  private static let works: [(name: String, words: [String])] = [
    ("崩坏", "崩坏 崩铁 星铁 星穹 黑塔 知更鸟 流萤 卡芙卡 开拓者 三月七 镜流 星核猎手 昔涟 遐蝶 符玄 翁法罗斯 匹诺康尼"), ("原神", "原神 提瓦特 蒙德 璃月 稻妻 须弥 枫丹 纳塔 派蒙"),
    ("宝可梦", "宝可梦 神奇宝贝 口袋妖怪 精灵球 皮卡丘 伊布 道馆"), ("火影", "火影 木叶 忍界 宇智波 鸣人 纲手 查克拉"), ("海贼", "海贼 恶魔果实 路飞 海军大将"),
    ("型月", "型月 箱庭 圣杯战争 迦勒底 英灵殿 问题儿童 fgo fate"), ("地错", "地错 地下城邂逅 欧拉丽"), ("实教", "实教 实力至上 高度育成"), ("死神", "尸魂界 斩魄刀 静灵庭"),
    ("柯南", "柯南 酒厂 米花"), ("东方", "幻想乡 博丽"), ("鬼灭", "鬼灭 鬼杀队"), ("咒术", "咒术 五条悟"), ("龙族", "路明非 卡塞尔"), ("斗罗", "斗罗 武魂殿"), ("斗破", "斗破 萧炎 斗气大陆"),
    ("漫威", "漫威 美漫 哥谭 蝙蝠侠 钢铁侠"), ("哈利波特", "哈利波特 霍格沃"), ("喰种", "喰种 食尸鬼"), ("方舟", "明日方舟 罗德岛"), ("绝区零", "绝区零 新艾利都"), ("鸣潮", "鸣潮 今州"),
    ("碧蓝", "碧蓝 蔚蓝档案"), ("一人之下", "一人之下 异人界"), ("综漫", "综漫 二次元 动漫 动画 轻小说 次元"),
  ].map { ($0.0, $0.1.components(separatedBy: " ")) }

  static func tags(_ b: Book, _ extra: Set<String> = []) -> Set<String> {
    let kinds = b.kind.splitting(b.origin.hasPrefix(Aidoku.prefix) ? "[,，;；/|・·]+" : "[,，;；\\s/|・·]+").map(feedKey)
      .filter { (2...6).contains($0.count) && $0.range(of: "完|连载|更新|字|分$|频$|vip|免费|\\d", options: .regularExpression) == nil }
    let text = SearchRank.norm(b.name + b.kind + String(b.intro.prefix(300))) + "|" + extra.joined(separator: "|")
    var out = Set(kinds).union(themes.filter(text.contains)).union(extra.filter { !$0.isEmpty })
    let ip = works.filter { $0.words.contains(where: text.contains) }.map(\.name)
    if !ip.isEmpty || text.range(of: "同人|衍生", options: .regularExpression) != nil { out.formUnion(ip.map { "作品:\($0)" } + ["同人"]) }
    return out
  }
  private static func weight(_ t: String) -> Double { common.contains(t) ? 0.15 : t.hasPrefix("作品:") ? 1.6 : t == "都市" || t == "玄幻" ? 0.7 : 1 }

  struct Pick: Sendable {
    var book: Book
    /// 跟書架上哪一本像；空的是單純照好壞和書源順序
    var why = ""
  }
  /// 書架歸納出來的口味
  struct Taste: Sendable {
    fileprivate var tags: [String: Double] = [:], authors: [String: Double] = [:], have = Set<String>()
    fileprivate var shelf: [(name: String, tags: Set<String>, weight: Double)] = []

    /// 最近在看、看得多的書影響比較大，加了沒看的比較小；說過不喜歡的會拉低同類
    init(_ books: [Book], dislike: [Book] = [], now: Date = Date()) {
      for b in books {
        have.insert(Discover.key(b))
        let days = max(0, now.timeIntervalSince1970 - b.lastReadTime / 1000) / 86400
        let w = (b.lastReadTime > 0 ? 0.4 + exp(-days / 45) : 0.3) + Double(min(b.durChapterIndex, 200)) / 200
        let t = Discover.tags(b)
        for x in t { tags[x, default: 0] += w * Discover.weight(x) / Double(t.count).squareRoot() }
        let a = SearchRank.author(b.author)
        if a.count > 1 { authors[a, default: 0] += w }
        shelf.append((b.name, t, w))
      }
      for b in dislike {
        have.insert(Discover.key(b))
        for x in Discover.tags(b) { tags[x]? *= 0.85 }
        authors[SearchRank.author(b.author)] = nil
      }
    }
    /// 最常看的題材
    var top: [String] { tags.filter { !Discover.common.contains($0.key) }.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.map(\.key) }
  }

  /// 書本身好不好：評分、上榜名次、資料齊不齊
  static func quality(_ b: Book, hot: Double = 0) -> Double {
    var q = 1 + 0.5 * min(hot, 1)
    if let r = rating(b) { q *= min(max(1 + (r - 8.5) * 0.35, 0.4), 1.5) }
    if b.coverUrl.isEmpty { q *= 0.8 }
    if b.intro.count < 20 { q *= 0.85 }
    if b.intro.range(of: "QQ|扣扣|加群|书友群|書友群|求票|求收藏", options: [.regularExpression, .caseInsensitive]) != nil { q *= 0.85 }
    return q
  }

  /// 先挑真的跟書架同類的（光是都有穿越、系統不算），再比好壞；同書源、同作者的不會擠在一起
  static func recommend(_ l: [Book], tags extra: [String: Set<String>] = [:], hot: [String: Double] = [:], taste: Taste) -> [Pick] {
    var seen = taste.have
    let c = l.filter { seen.insert(key($0)).inserted }, t = c.map { tags($0, extra[key($0)] ?? []) }, q = c.map { quality($0, hot: hot[key($0)] ?? 0) }
    var df: [String: Double] = [:]
    for x in t { for k in x { df[k, default: 0] += 1 } }
    let full = max(taste.tags.values.max() ?? 0, 0.001), fullAuthor = max(taste.authors.values.max() ?? 0, 0.001)
    var score = [Double](repeating: 0, count: c.count), why = [String](repeating: "", count: c.count), near: [Int] = []
    for i in c.indices {
      var real = false
      for k in t[i] {
        guard let v = taste.tags[k] else { continue }
        // 只在書架出現一點點的題材不足以當理由
        if weight(k) > 0.5, v / full > 0.12 { real = true }
        score[i] += v / full * weight(k) * (0.6 + log(1 + Double(c.count) / df[k]!))
      }
      if !t[i].isEmpty { score[i] /= t[i].reduce(0) { $0 + weight($1) }.squareRoot() }
      if let v = taste.authors[SearchRank.author(c[i].author)] {
        score[i] += 1.5 + v / fullAuthor
        real = true
      }
      score[i] *= q[i]
      if real {
        near.append(i)
        why[i] = taste.shelf.map { s in (s.name, s.tags.intersection(t[i]).reduce(0) { $0 + (weight($1) > 0.5 ? weight($1) : 0) } * s.weight) }.filter { $0.1 > 0 }.max { $0.1 < $1.1 }?.0 ?? ""
      }
    }
    let picked = Set(near)
    var left = near, out: [Pick] = [], source: [String: Double] = [:], author: [String: Double] = [:]
    while !left.isEmpty {
      func now(_ i: Int) -> Double { score[i] * pow(0.92, source[c[i].origin] ?? 0) * pow(0.4, c[i].author.isEmpty ? 0 : author[c[i].author] ?? 0) }
      var best = 0, s = now(left[0])
      for j in left.indices.dropFirst() {
        let v = now(left[j])
        if v > s { (best, s) = (j, v) }
      }
      let i = left.remove(at: best)
      out.append(Pick(book: c[i], why: why[i]))
      source[c[i].origin, default: 0] += 1
      author[c[i].author, default: 0] += 1
    }
    return out + c.indices.filter { !picked.contains($0) }.sorted { q[$0] == q[$1] ? $0 < $1 : q[$0] > q[$1] }.map { Pick(book: c[$0]) }
  }

  /// 說過不喜歡的書
  static var disliked: [Book] { (Prefs.shared.list("discoverDislike") ?? []).compactMap { ($0 as? [String: Any]).map { Book($0) } } }
  static func dislike(_ b: Book) {
    let d: [String: Any] = ["name": b.name, "author": b.author, "kind": b.kind, "intro": String(b.intro.prefix(300)), "origin": b.origin, "bookUrl": b.bookUrl]
    Prefs.shared.set("discoverDislike", Array(([d] + (Prefs.shared.list("discoverDislike") ?? [])).prefix(200)))
  }

  /// 今日精選：從最合口味的前幾本裡每天換一組
  static func today(_ l: [Pick], count: Int = 5, day: Int = Int(Date().timeIntervalSince1970 + Double(TimeZone.current.secondsFromGMT())) / 86400) -> [Pick] {
    let n = min(l.count, count * 3)
    return n <= count ? Array(l.prefix(n)) : (0..<count).map { l[(day * count + $0) % n] }
  }
  /// 推薦的候選：各書源裡符合常看題材的分類，加上前兩個榜單
  static func favorites(_ f: [Feed], _ taste: Taste) -> [Feed] {
    var out: [Feed] = []
    for t in taste.top.prefix(6) {
      let p = t == "同人" || t.hasPrefix("作品:") ? "同人|衍生|轻小说|综漫|动漫|二次元" + (t.hasPrefix("作品:") ? "|" + t.dropFirst(3) : "") : NSRegularExpression.escapedPattern(for: t)
      var used = Set<String>()
      for x in f where x.sections.contains(.category) && used.count < 4 && x.key.range(of: p, options: .regularExpression) != nil && !out.contains(where: { $0.id == x.id }) && used.insert(x.source.url).inserted { out.append(x) }
    }
    var ranks: [String: Int] = [:]
    for x in f where x.sections.contains(.rank) && ranks[x.source.url] ?? 0 < 2 && ranks.values.reduce(0, +) < 12 {
      ranks[x.source.url, default: 0] += 1
      out.append(x)
    }
    return out
  }

  // MARK: 參與的書源

  static func type(_ s: BookSource) -> Int { s.type == 3 ? 0 : s.type }
  /// 在設定裡關掉的書源
  static var blocked: Set<String> { Set(Prefs.shared.strings("discoverBlocked")) }
  static func block(_ u: Set<String>, _ on: Bool) { Prefs.shared.set("discoverBlocked", (on ? blocked.union(u) : blocked.subtracting(u)).sorted()) }
  static func chosen(_ all: [BookSource], type t: Int) -> [BookSource] {
    let b = blocked
    return all.filter { type($0) == t && !b.contains($0.url) }
  }

  // MARK: 連線

  /// 自己的執行緒，慢的書源不會擋到搜尋和一般發現頁
  private static let workers = (0..<4).map { ScriptWorker("discover\($0)") }
  private static func web(_ s: BookSource) -> WebBook { WebBook(s, on: workers[abs(s.url.hashValue % workers.count)]) }

  static func kinds(_ s: BookSource, refresh: Bool) async throws -> [Feed] {
    if let a = Aidoku.source(s.url) { return try await kinds(a) }
    return feeds(s, try await limited { try await web(s).exploreKinds(refresh: refresh) })
  }
  static func books(_ f: Feed, page: Int) async throws -> [Book] {
    if let a = Aidoku.source(f.source.url) { return try await books(a, f.url, page: page) }
    return try await limited { try await web(f.source).explore(f.url, page: page) }
  }

  /// 太久沒回應就先放棄，讓其他書源的結果出來
  static func limited<T>(_ seconds: Double = 20, _ f: @escaping () async throws -> T) async throws -> T {
    let once = Once()
    return try await withCheckedThrowingContinuation { c in
      Task {
        do {
          let v = try await f()
          if once.first() { c.resume(returning: v) }
        } catch { if once.first() { c.resume(throwing: error) } }
      }
      Task {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
        if once.first() { c.resume(throwing: AppError("連線逾時")) }
      }
    }
  }
  private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false
    func first() -> Bool {
      lock.lock()
      defer { lock.unlock() }
      if used { return false }
      used = true
      return true
    }
  }
}
