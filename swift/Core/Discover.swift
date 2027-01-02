import Foundation

/// 綜合發現：把好幾個書源的發現欄目分成完本、新書、榜單、分類，再合併成一份書單
enum Discover {
  enum Section: String, CaseIterable, Sendable { case pick, done, fresh, rank, category }

  struct Feed: Identifiable, Sendable {
    let source: BookSource
    let title: String, url: String
    let sections: Set<Section>
    /// 不同書源的同一個分類（玄幻、玄幻小說、簡繁）算同一個
    let key: String
    /// 先存起來：書源的網址每次都要查字典，欄目有好幾千個
    let id: String, origin: String
    init(source: BookSource, title: String, url: String, sections: Set<Section>, key: String) {
      (self.source, self.title, self.url, self.sections, self.key) = (source, title, url, sections, key)
      origin = source.url
      id = "\(origin)|\(title)|\(url)"
    }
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
    if s.isEmpty, has("推荐|精选|首页|猜你|为你|个性|专属|^全部$|recommend|featured|foryou") { s.insert(.pick) }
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
      // 欄目是上次記住的，首頁內容這次還沒抓
      if page == 1, homes.with({ $0[s.id] }) == nil { _ = try await kinds(s) }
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

  private static let keys = Locked<[String: String]>([:])
  /// 繁簡轉換不便宜，同一本書只算一次
  static func key(_ b: Book) -> String {
    let k = b.name + "\n" + b.author
    if let v = keys.with({ $0[k] }) { return v }
    let v = SearchRank.title(b.name) + "|" + SearchRank.norm(b.author)
    keys.with {
      if $0.count > 8000 { $0 = [:] }
      $0[k] = v
    }
    return v
  }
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
    // 「1.62 万字」的 1.62 不是評分
    for t in b.kind.removing("[0-9.]+\\s*[万萬]?\\s*字").splitting("[,，;；\\s/|·]+") { if let m = match(t, "^([1-9]\\.[0-9]{1,2}|10(?:\\.0)?|[1-9](?=分))分?$"), let n = Double(m[1]) { return n } }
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

  private static let clueCache = Locked<[String: [String: Double]]>([:])
  private static let clueWords = themes + works.flatMap(\.words) + ["同人", "衍生"], themeSet = Set(themes)
  /// 看得出哪些題材、各有多確定：書源標的分類 1，書名 0.8，簡介提到兩次 0.6、一次 0.35。[extra] 是在書源的哪些分類裡抓到的
  static func clues(_ b: Book, _ extra: Set<String> = []) -> [String: Double] {
    let intro = String(b.intro.prefix(300)), id = "\(b.origin.hasPrefix(Aidoku.prefix))\n\(b.name)\n\(b.kind)\n\(intro)"
    let own = clueCache.with({ $0[id] }) ?? { () -> [String: Double] in
      var out: [String: Double] = [:]
      func add(_ t: String, _ v: Double) { if v > out[t] ?? 0 { out[t] = v } }
      for k in b.kind.splitting(b.origin.hasPrefix(Aidoku.prefix) ? "[,，;；/|・·]+" : "[,，;；\\s/|・·]+").map(feedKey) where (2...6).contains(k.count) && k.range(of: "完|连载|更新|字|分$|频$|vip|免费|\\d", options: .regularExpression) == nil { add(k, 1) }
      labels(SearchRank.norm(b.kind), add)
      let name = Words.count(SearchRank.plain(b.name), clueWords), text = Words.count(SearchRank.plain(intro), clueWords)
      for w in Set(name.keys).union(text.keys) {
        let weak = name[w] != nil ? 0.8 : text[w] ?? 0 > 1 ? 0.6 : 0.35
        if themeSet.contains(w) { add(w, weak) }
        if w == "同人" || w == "衍生" { add("同人", weak) }
        // 角色、地名很少有別的意思；「動畫、輕小說」這種就跟題材一樣看
        for x in works where x.words.contains(w) {
          let v = x.name == "综漫" ? weak : max(weak, 0.7)
          add("作品:\(x.name)", v)
          add("同人", v)
        }
      }
      clueCache.with {
        if $0.count > 4000 { $0 = [:] }
        $0[id] = out
      }
      return out
    }()
    if extra.isEmpty { return own }
    var out = own
    for x in extra where !x.isEmpty { out[x] = 1 }
    labels(extra.joined(separator: "|")) { t, v in out[t] = v }
    return out
  }
  /// 書源標的分類：寫「玄幻奇幻」也算玄幻
  private static func labels(_ t: String, _ add: (String, Double) -> Void) {
    for x in themes where t.contains(x) { add(x, 1) }
    for x in works where x.words.contains(where: t.contains) {
      add("作品:\(x.name)", 1)
      add("同人", 1)
    }
    if t.contains("同人") || t.contains("衍生") { add("同人", 1) }
  }
  static func tags(_ b: Book, _ extra: Set<String> = []) -> Set<String> { Set(clues(b, extra).keys) }
  private static func weight(_ t: String) -> Double { common.contains(t) ? 0.15 : t.hasPrefix("作品:") ? 1.6 : t == "都市" || t == "玄幻" ? 0.7 : 1 }

  // MARK: 書籍資訊

  /// 從書源混在一起的標籤裡分出狀態、評分、字數、更新日，剩下的才是題材
  struct Info: Equatable, Sendable {
    var state = "", words = "", updated = ""
    var rating: Double?
    var tags: [String] = []
  }
  static func info(_ b: Book, now: Date = Date()) -> Info {
    var i = Info(), k = b.kind
    i.state = finished(b).map { $0 ? "完結" : "連載中" } ?? ""
    i.rating = rating(b)
    if let w = words(b), w >= 1000 {
      if w < 1e4 { i.words = "\(Int(w))" } else {
        let f = w >= 1e6 ? "%.0f 萬" : "%.1f 萬"
        i.words = String(format: f, w / 1e4).replacingOccurrences(of: ".0 ", with: " ")
      }
    }
    k = k.removing("[0-9]+(?:\\.[0-9]+)?\\s*[万萬]?\\s*字")
    if let m = match(k, "(20[0-9]{2})[-/.年]([0-9]{1,2})[-/.月]([0-9]{1,2})日?(?:[\\sT]+[0-9]{1,2}:[0-9]{2}(?::[0-9]{2})?)?") {
      let d = "\(Int(m[2]) ?? 0)/\(Int(m[3]) ?? 0)"
      i.updated = Int(m[1]) == Calendar.current.component(.year, from: now) ? d : "\(m[1])/\(d)"
      k = k.replacingOccurrences(of: m[0], with: ",")
    } else if let m = match(k, "[0-9]+\\s*(?:分钟|分鐘|小时|小時|天|周|週|个月|個月|年)前") {
      i.updated = m[0]
      k = k.replacingOccurrences(of: m[0], with: ",")
    }
    var seen = Set<String>()
    for t in k.splitting(b.origin.hasPrefix(Aidoku.prefix) ? "[,，;；/|・·\\n]+" : "[,，;；\\s/|・·]+").map(label) {
      let n = SearchRank.norm(t)
      if t.isEmpty || t.count > 12 || t.contains(":") || n.range(of: "^[0-9.]+(分|万|字|万字)?$|^(字|万|万字|分)$|^(已?完[结本]|全本|连载中?|连载|更新中|已完成|ongoing|completed)$", options: .regularExpression) != nil { continue }
      if seen.insert(n).inserted { i.tags.append(t) }
    }
    return i
  }

  // MARK: 推薦過的書

  /// 哪幾天推薦過、點過沒有
  struct Seen: Equatable, Sendable {
    var days = 0, last = 0, open = false
    mutating func show(_ day: Int) {
      if last == day { return }
      // 隔了一個月就當成沒推薦過
      if day - last > 30 { (days, open) = (0, false) }
      days += 1
      last = day
    }
    /// 今天推薦的今天不算，同一天看到的才不會一直變
    func fade(_ day: Int) -> Double {
      if day - last > 30 { return 1 }
      let n = last == day ? days - 1 : days
      return n >= 3 ? 0 : (open ? 0.3 : 1) * pow(0.75, Double(n))
    }
  }
  static func day(_ d: Date = Date()) -> Int { (Int(d.timeIntervalSince1970) + TimeZone.current.secondsFromGMT(for: d)) / 86400 }
  private static let seenStore = Locked<[String: Seen]?>(nil)
  private static func seen<T>(_ f: (inout [String: Seen]) -> T) -> T {
    seenStore.with { s in
      var m = s ?? (JSON.parse(KvStore.shared.get("discoverSeen") ?? "") as? [String: [NSNumber]] ?? [:]).compactMapValues { $0.count == 3 ? Seen(days: $0[0].intValue, last: $0[1].intValue, open: $0[2].intValue > 0) : nil }
      defer { s = m }
      return f(&m)
    }
  }
  private static func mark(_ l: [Book], _ f: (inout Seen) -> Void) {
    if l.isEmpty || Prefs.shared.bool("incognito") { return }
    let old = day() - 30
    let j: [String: [Int]] = seen { m in
      for b in l { f(&m[key(b), default: Seen()]) }
      m = m.filter { $0.value.last >= old }
      if m.count > 1000 { m = Dictionary(uniqueKeysWithValues: m.sorted { $0.value.last > $1.value.last }.prefix(800).map { ($0.key, $0.value) }) }
      return m.mapValues { [$0.days, $0.last, $0.open ? 1 : 0] }
    }
    KvStore.shared.put("discoverSeen", JSON.string(j))
  }
  static func shown(_ l: [Book]) { mark(l) { $0.show(day()) } }
  static func opened(_ b: Book) {
    // 沒推薦過的點開不用記
    if seen({ $0[key(b)] }) != nil { mark([b]) { $0.open = true } }
  }
  /// 看過好幾天都沒加入的慢慢退場
  static var fades: [String: Double] { seen { $0.mapValues { $0.fade(day()) } } }

  struct Pick: Sendable {
    var book: Book
    /// 跟書架上哪一本像；空的是單純照好壞和書源順序
    var why = ""
    /// 試新題材：書架上沒有的題材
    var new = ""
    /// 真正加分的題材，由大到小
    var same: [String] = []
    /// 看過這位作者
    var author = false
    /// 夠像，可以放今日精選
    var sure = false
    /// 寫給人看的原因
    var reason: String {
      if author { return AppLocale.simplified ? "你看过这位作者" : "你看過這位作者" }
      let l = same.prefix(2).map(Discover.tagName)
      return l.isEmpty ? "" : (AppLocale.simplified ? "同类：" : "同類：") + l.joined(separator: "、")
    }
  }
  /// 書架歸納出來的口味
  struct Taste: Sendable {
    fileprivate var tags: [String: Double] = [:], authors: [String: Double] = [:], have = Set<String>()
    fileprivate var shelf: [(book: Book, tags: [String: Double], weight: Double, group: String)] = []
    /// 口味分成幾群、各佔多少：同時看同人和末世，兩種都要推
    fileprivate(set) var groups: [String: Double] = [:]

    /// 最近在看、真的花時間看、看完的影響大；加了沒看的小；翻幾章就放著的和說過不喜歡的會拉低同類。
    /// [past]：看過但已經不在書架上的
    init(_ books: [Book], dislike: [Book] = [], past: [Book] = [], seconds: [String: Int] = [:], now: Date = Date()) {
      var warm: [String: Double] = [:], cold: [String: Double] = [:]
      for (i, b) in (books + past).enumerated() {
        have.insert(Discover.key(b))
        let sec = seconds[b.bookUrl] ?? 0
        // 看不到半小時就移出書架，多半是不合口味
        if i >= books.count, sec < 1800 { continue }
        let t = Discover.clues(b)
        if Discover.dropped(b, sec, now) {
          for x in t.keys { cold[x, default: 0] += 1 }
          continue
        }
        let days = max(0, now.timeIntervalSince1970 - b.lastReadTime / 1000) / 86400
        var w = b.lastReadTime > 0 ? 0.4 + exp(-days / 45) : 0.3
        w += Double(min(b.durChapterIndex, 200)) / 200 * 0.6
        let hours = Double(sec) / 3600
        w += min(log2(1 + hours) / 4, 1) * 1.2
        if b.totalChapters > 20, b.durChapterIndex + 1 >= b.totalChapters * 95 / 100 { w += 0.4 }
        if i >= books.count { w *= 0.6 }
        let n = max(t.values.reduce(0, +), 1).squareRoot()
        for (x, v) in t {
          tags[x, default: 0] += w * Discover.weight(x) * v / n
          warm[x, default: 0] += 1
        }
        let a = SearchRank.author(b.author)
        if a.count > 1 { authors[a, default: 0] += w }
        shelf.append((b, t, w, ""))
      }
      // 只有一本書有的題材先打折，可能只是那本的簡介剛好寫到
      if shelf.count > 2 { for (x, n) in warm where n < 2 { tags[x]? *= 0.5 } }
      for (x, n) in cold { tags[x]? *= (warm[x, default: 0] + 1) / (warm[x, default: 0] + 1 + n * 0.5) }
      for b in dislike {
        have.insert(Discover.key(b))
        for x in Discover.tags(b) { tags[x]? *= 0.85 }
        authors[SearchRank.author(b.author)] = nil
      }
      for i in shelf.indices {
        let t = shelf[i].tags.keys, work = t.contains { $0.hasPrefix("作品:") }
        shelf[i].group = t.filter { !Discover.common.contains($0) && !(work && $0 == "同人") }.max { x, y in
          let p: Double = tags[x] ?? 0, q: Double = tags[y] ?? 0
          return p == q ? x > y : p < q
        } ?? ""
        groups[shelf[i].group, default: 0] += shelf[i].weight
      }
      let all = max(groups.values.reduce(0, +), 0.001)
      groups = groups.mapValues { $0 / all }
    }
    /// 完全不要的題材
    fileprivate(set) var banned = Set<String>()
    /// 照「我的口味」裡調的比重改：2 多推、0.4 少推、0 不推
    mutating func adjust(_ m: [String: Double]) {
      let most = max(tags.filter { !Discover.common.contains($0.key) }.values.max() ?? 0, 0.5)
      for (x, v) in m {
        if v == 0 {
          banned.insert(x)
          tags[x] = nil
          groups[x] = nil
        } else if v > 1 {
          // 書架上沒有的題材也可以自己加
          tags[x] = max((tags[x] ?? 0) * v, most * 0.8)
          groups[x] = max((groups[x] ?? 0) * v, 0.15)
        } else {
          tags[x]? *= v
          groups[x]? *= v
        }
      }
      let all = groups.values.reduce(0, +)
      if all > 0 { groups = groups.mapValues { $0 / all } }
    }
    /// 給「我的口味」看的：題材、佔多少、從哪幾本書看出來的
    var rows: [(tag: String, share: Double, books: [String])] {
      let l = tags.filter { !Discover.common.contains($0.key) && $0.key != "同人" }, full = max(l.values.max() ?? 0, 0.001)
      return l.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.map { x in
        (x.key, x.value / full, shelf.filter { $0.tags[x.key] != nil }.sorted { $0.weight > $1.weight }.prefix(3).map(\.book.name))
      }
    }
    /// 最常看的作者（原本的寫法）
    var writers: [String] {
      authors.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.compactMap { a in shelf.first { SearchRank.author($0.book.author) == a.key }?.book.author.trimmed }.filter { !["佚名", "未知", "匿名"].contains($0) }
    }
    /// 讀得最多的書
    var favorites: [String] { shelf.sorted { $0.weight > $1.weight }.map(\.book.name) }
    /// 最常看的題材
    var top: [String] { tags.filter { !Discover.common.contains($0.key) }.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.map(\.key) }
  }
  /// 翻了幾章就放著兩個禮拜以上；短篇不算
  static func dropped(_ b: Book, _ seconds: Int, _ now: Date = Date()) -> Bool {
    b.lastReadTime > 0 && now.timeIntervalSince1970 - b.lastReadTime / 1000 > 14 * 86400 && b.durChapterIndex < 10 && seconds < 1200 && (b.totalChapters == 0 || b.totalChapters > 30)
  }
  /// 這支手機上這一類書的口味；同類的書架是空的就看整個書架
  static func taste(_ all: [Book], type t: Int) -> Taste {
    let same = all.filter { ($0.type == 3 ? 0 : $0.type) == t }, st = ReadingStats.shared.snapshot, on = Set(all.map(\.bookUrl))
    var sec: [String: Int] = [:]
    for d in st.days.values { sec.merge(d.books) { $0 + $1 } }
    let past = st.last.compactMap { u, at -> Book? in
      guard !on.contains(u), sec[u] ?? 0 >= 600, let n = st.names[u], n.count > 1, !n[0].isEmpty else { return nil }
      let k = n.count > 4 ? Int(n[4]) ?? 0 : 0
      return (k == 3 ? 0 : k) == t ? Book(["name": n[0], "author": n[1], "bookUrl": u, "lastReadTime": at]) : nil
    }
    var out = Taste(same.isEmpty ? all : same, dislike: disliked, past: past, seconds: sec)
    out.adjust(tuning)
    return out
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

  /// 先挑真的跟書架同類的（光是都有穿越、系統不算），再比好壞；同一群口味、同書源、同作者的不會擠在一起
  static func recommend(_ l: [Book], tags extra: [String: Set<String>] = [:], hot: [String: Double] = [:], fades: [String: Double] = [:], taste: Taste) -> [Pick] {
    var seen = taste.have
    let c = l.filter { b in fades[key(b)] != 0 && seen.insert(key(b)).inserted && (taste.banned.isEmpty || !clues(b, extra[key(b)] ?? []).contains { $0.value >= 0.5 && taste.banned.contains($0.key) }) }, t = c.map { clues($0, extra[key($0)] ?? []) }, q = c.map { quality($0, hot: hot[key($0)] ?? 0) * (fades[key($0)] ?? 1) }
    var df: [String: Double] = [:]
    for x in t { for k in x.keys { df[k, default: 0] += 1 } }
    let full = max(taste.tags.values.max() ?? 0, 0.001), fullAuthor = max(taste.authors.values.max() ?? 0, 0.001)
    var score = [Double](repeating: 0, count: c.count), why = [String](repeating: "", count: c.count), group = why, near: [Int] = []
    var same = [[String]](repeating: [], count: c.count), known = [Bool](repeating: false, count: c.count), sure = known
    for i in c.indices {
      // 每個題材加了多少分；只在書架出現一點點的題材不足以當理由，簡介提到一次的要有兩個以上
      var part: [String: Double] = [:], proof = 0.0, strong = 0
      for (k, s) in t[i] {
        guard let v = taste.tags[k] else { continue }
        let rare: Double = 0.6 + log(1 + Double(c.count) / df[k]!), x: Double = (v / full).squareRoot() * weight(k) * s * rare
        score[i] += x
        if weight(k) <= 0.5 || v / full <= 0.12 { continue }
        part[k] = x
        proof += s * weight(k)
        if k != "同人", s >= 0.5 { strong += v / full >= 0.3 ? 2 : 1 }
      }
      var real = proof >= 0.4
      if !t[i].isEmpty { score[i] /= max(t[i].reduce(0.0) { $0 + weight($1.key) * $1.value }, 0.3).squareRoot() }
      if let v = taste.authors[SearchRank.author(c[i].author)] {
        score[i] += 1.5 + v / fullAuthor
        real = true
        known[i] = true
      }
      sure[i] = known[i] || strong >= 2
      same[i] = part.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.map(\.key)
      if same[i].contains(where: { $0.hasPrefix("作品:") }) { same[i].removeAll { $0 == "同人" } }
      score[i] *= q[i]
      if real {
        near.append(i)
        let a = SearchRank.author(c[i].author)
        var like: (name: String, group: String, score: Double)?
        for b in taste.shelf {
          var v = 0.0
          // 照真正加分的題材來比，不是看有沒有隨便一個詞相同
          for (k, x) in part { v += x * (b.tags[k] ?? 0) }
          if a.count > 1, a == SearchRank.author(b.book.author) { v += 3 }
          v *= b.weight
          if v > like?.score ?? 0 { like = (b.book.name, b.group, v) }
        }
        why[i] = like?.name ?? ""
        group[i] = like?.group ?? ""
      }
    }
    let picked = Set(near)
    var left = near, out: [Pick] = [], source: [String: Double] = [:], author: [String: Double] = [:], used: [String: Double] = [:]
    while !left.isEmpty {
      func now(_ i: Int) -> Double {
        let share: Double = taste.groups[group[i]] ?? 0, n: Double = used[group[i]] ?? 0
        let same: Double = c[i].author.isEmpty ? 0 : author[c[i].author] ?? 0
        let v: Double = score[i] * pow(0.92, source[c[i].origin] ?? 0) * pow(0.4, same)
        return v / (1 + n / (1 + 4 * share))
      }
      var best = 0, s = now(left[0])
      for j in left.indices.dropFirst() {
        let v = now(left[j])
        if v > s { (best, s) = (j, v) }
      }
      let i = left.remove(at: best)
      out.append(Pick(book: c[i], why: why[i], same: same[i], author: known[i], sure: sure[i]))
      source[c[i].origin, default: 0] += 1
      author[c[i].author, default: 0] += 1
      used[group[i], default: 0] += 1
    }
    return out + c.indices.filter { !picked.contains($0) }.sorted { q[$0] == q[$1] ? $0 < $1 : q[$0] > q[$1] }.map { Pick(book: c[$0]) }
  }

  /// 每十本換一本書架上沒有的題材；每個題材只試一本
  static func mix(_ l: [Pick], tags extra: [String: Set<String>] = [:], hot: [String: Double] = [:], taste: Taste, every n: Int = 10) -> [Pick] {
    let known = Set(taste.tags.keys)
    if known.isEmpty { return l }
    var used = Set<String>(), new: [Pick] = []
    for p in l.filter({ $0.why.isEmpty && !$0.book.coverUrl.isEmpty }).sorted(by: { quality($0.book, hot: hot[key($0.book)] ?? 0) > quality($1.book, hot: hot[key($1.book)] ?? 0) }) {
      // 要很確定是這個題材才拿來試
      let t = Set(clues(p.book, extra[key(p.book)] ?? []).filter { $0.value >= 0.6 && !common.contains($0.key) }.keys)
      guard let x = t.sorted().first(where: { themes.contains($0) || $0.hasPrefix("作品:") }), t.isDisjoint(with: known), used.insert(x).inserted else { continue }
      new.append(Pick(book: p.book, new: x))
      if new.count >= 12 { break }
    }
    let ids = Set(new.map(\.book.id))
    var out = l.filter { !ids.contains($0.book.id) }, at = n - 3
    for p in new where at <= out.count {
      out.insert(p, at: at)
      at += n
    }
    return out
  }

  // MARK: 我的口味

  static var tuning: [String: Double] { Prefs.shared.map("discoverTaste").compactMapValues { ($0 as? NSNumber)?.doubleValue } }
  static func tune(_ x: String, _ v: Double) {
    var m = tuning
    m[x] = v == 1 ? nil : v
    Prefs.shared.set("discoverTaste", m)
  }
  /// 內部都用簡體比對，顯示時照介面語言
  static func tagName(_ t: String) -> String {
    let s = t.hasPrefix("作品:") ? String(t.dropFirst(3)) + "同人" : t
    return AppLocale.simplified ? s : ChineseConvert.shared.convert(s, "s2tw")
  }
  static var allThemes: [String] { themes.filter { !common.contains($0) } }
  static func undislike(_ b: Book) { Prefs.shared.set("discoverDislike", (Prefs.shared.list("discoverDislike") ?? []).filter { ($0 as? [String: Any]).map { Book($0) }.map { key($0) != key(b) } ?? true }) }

  /// 分類和榜單以外的書：用口味去常用的書源搜。每天換一組
  static func wishes(_ t: Taste, day: Int = Discover.day()) -> [(word: String, author: Bool)] {
    func turn(_ l: [String], _ n: Int) -> [String] { l.isEmpty ? [] : (0..<min(n, l.count)).map { l[(day * n + $0) % l.count] } }
    let a = turn(Array(t.writers.prefix(8)), 2).map { ($0, true) }, g = turn(Array(t.top.filter { $0 != "同人" }.prefix(6)), 2).map { ($0.hasPrefix("作品:") ? String($0.dropFirst(3)) : $0, false) }
    return a + g
  }
  static func widen(_ t: Taste, _ src: [BookSource]) async -> [Book] {
    let s = src.filter { !$0.searchUrl.trimmed.isEmpty }
    if s.isEmpty { return [] }
    var out: [Book] = []
    await withTaskGroup(of: [Book].self) { g in
      for (i, w) in wishes(t).enumerated() {
        for k in 0..<min(2, s.count) {
          let x = s[(i + k) % min(s.count, 4)]
          g.addTask {
            let l = (try? await limited(15) { try await search(x, w.word, i + k) }) ?? []
            return w.author ? l.filter { SearchRank.author($0.author) == SearchRank.author(w.word) } : Array(l.filter { Discover.tags($0).contains { $0.hasSuffix(w.word) } || SearchRank.norm($0.name).contains(w.word) }.prefix(20))
          }
        }
      }
      for await l in g { out += l }
    }
    return out
  }

  /// 跟這本同類的；[have] 是不用再推的
  static func similar(_ b: Book, _ l: [Book], tags extra: [String: Set<String>] = [:], hot: [String: Double] = [:], have: Set<String> = []) -> [Book] {
    var t = Taste([only(b)])
    t.have.formUnion(have)
    return recommend(l, tags: extra, hot: hot, taste: t).filter { !$0.why.isEmpty }.map(\.book)
  }
  /// 只看這本書是什麼，不管讀到哪
  static func only(_ b: Book) -> Book {
    var b = b
    b.lastReadTime = Date().timeIntervalSince1970 * 1000
    return b
  }

  /// 看不出是什麼題材（書源沒給標籤，簡介也看不出來）
  static func vague(_ b: Book) -> Bool { !clues(b).contains { $0.value >= 0.5 && !common.contains($0.key) } }
  /// 借別的書源同一本書的標籤和簡介，只拿來比對
  static func borrow(_ b: Book, _ l: [Book]) -> Book {
    var b = b
    for c in l where ChangeSource.score(b, c) == 2 {
      if !c.kind.isEmpty { b.kind += (b.kind.isEmpty ? "" : ",") + c.kind }
      if b.intro.isEmpty { b.intro = c.intro }
      if !vague(b) { break }
    }
    return b
  }
  /// 書架上最常用的書源排前面
  static func usual(_ l: [BookSource], _ shelf: [Book]) -> [BookSource] {
    let n = Dictionary(shelf.map { ($0.origin, 1) }, uniquingKeysWith: +)
    return l.enumerated().sorted { (n[$1.element.url] ?? 0, $0.offset) < (n[$0.element.url] ?? 0, $1.offset) }.map(\.element)
  }
  /// 用書源搜尋；[i] 錯開執行緒
  static func search(_ s: BookSource, _ k: String, _ i: Int = 0) async throws -> [Book] {
    if let a = Aidoku.source(s.url) { return try await AidokuRuntime.$quiet.withValue(true) { try await Aidoku.find(a, k) } }
    return try await WebBook(s, on: ScriptWorker.search[i % ScriptWorker.search.count]).search(k)
  }

  /// 說過不喜歡的書
  static var disliked: [Book] { (Prefs.shared.list("discoverDislike") ?? []).compactMap { ($0 as? [String: Any]).map { Book($0) } } }
  static func dislike(_ b: Book) {
    let d: [String: Any] = ["name": b.name, "author": b.author, "kind": b.kind, "intro": String(b.intro.prefix(300)), "origin": b.origin, "bookUrl": b.bookUrl]
    Prefs.shared.set("discoverDislike", Array(([d] + (Prefs.shared.list("discoverDislike") ?? [])).prefix(200)))
  }

  /// 今日精選：從最合口味的前幾本裡每天換一組
  static func today(_ l: [Pick], count: Int = 5, day: Int = Discover.day()) -> [Pick] {
    let n = min(l.count, count * 3)
    return n <= count ? Array(l.prefix(n)) : (0..<count).map { l[(day * count + $0) % n] }
  }
  /// 書源照讀者資料算的（個性推薦、猜你喜歡），比編輯推薦更有參考價值
  static func personal(_ f: Feed) -> Bool { f.sections.contains(.pick) && SearchRank.norm(f.title).range(of: "个性|猜你|为你|专属|foryou", options: .regularExpression) != nil }
  /// 書源自己的推薦欄，一個書源最多兩欄
  static func picks(_ f: [Feed]) -> [Feed] {
    let l = f.filter { $0.sections.contains(.pick) && $0.key != "全部" }
    var n: [String: Int] = [:]
    return Array((l.filter(personal) + l.filter { !personal($0) }).filter { n[$0.origin, default: 0] += 1; return n[$0.origin]! <= 2 }.prefix(12))
  }
  /// 推薦的候選：書源的個人化推薦、各書源裡符合每一群口味的分類，加上前兩個榜單
  static func favorites(_ f: [Feed], _ taste: Taste) -> [Feed] {
    var out = Array(picks(f).filter(personal).prefix(6)), order: [String] = []
    let groups = taste.groups.filter { !$0.key.isEmpty && $0.value > 0.05 }.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.prefix(5).map(\.key)
    for t in groups + taste.top where !order.contains(t) { order.append(t) }
    for t in order.prefix(7) {
      let p = t == "同人" || t.hasPrefix("作品:") ? "同人|衍生|轻小说|综漫|动漫|二次元" + (t.hasPrefix("作品:") ? "|" + t.dropFirst(3) : "") : NSRegularExpression.escapedPattern(for: t)
      var used = Set<String>()
      for x in f where x.sections.contains(.category) && used.count < 4 && x.key.range(of: p, options: .regularExpression) != nil && !out.contains(where: { $0.id == x.id }) && used.insert(x.origin).inserted { out.append(x) }
    }
    var ranks: [String: Int] = [:]
    for x in f where x.sections.contains(.rank) && ranks[x.origin] ?? 0 < 2 && ranks.values.reduce(0, +) < 12 {
      ranks[x.origin, default: 0] += 1
      out.append(x)
    }
    return out
  }

  // MARK: 參與的書源

  static func type(_ s: BookSource) -> Int { s.type == 3 ? 0 : s.type }
  /// 在設定裡關掉的書源
  static var blocked: Set<String> { Set(Prefs.shared.strings("discoverBlocked")) }
  static func block(_ u: Set<String>, _ on: Bool) {
    if !on { DiscoverCache.shared.revive(u) }
    Prefs.shared.set("discoverBlocked", (on ? blocked.union(u) : blocked.subtracting(u)).sorted())
  }
  static func chosen(_ all: [BookSource], type t: Int) -> [BookSource] {
    let b = blocked
    return all.filter { type($0) == t && !b.contains($0.url) }
  }

  // MARK: 連線

  /// 自己的執行緒，慢的書源不會擋到搜尋和一般發現頁
  private static let workers = (0..<4).map { ScriptWorker("discover\($0)") }
  private static func web(_ s: BookSource) -> WebBook { WebBook(s, on: workers[abs(s.url.hashValue % workers.count)]) }

  static func kinds(_ s: BookSource, refresh: Bool) async throws -> [Feed] {
    let a = Aidoku.source(s.url), hash = a.map { "aidoku \($0.version)" } ?? s.exploreUrl.md5
    if !refresh, let l = DiscoverCache.shared.feeds(s, hash) { return l }
    let l: [Feed]
    if let a { l = try await kinds(a) } else { l = feeds(s, try await limited { try await web(s).exploreKinds(refresh: refresh) }) }
    if !l.isEmpty { DiscoverCache.shared.put(s, hash, l) }
    return l
  }
  static func books(_ f: Feed, page: Int) async throws -> [Book] {
    do {
      let l: [Book]
      if let a = Aidoku.source(f.origin) { l = try await books(a, f.url, page: page) } else { l = try await limited { try await web(f.source).explore(f.url, page: page) } }
      // 主執行緒合併書單時直接用，不用當場轉換
      for b in l { _ = key(b) }
      DiscoverCache.shared.ok(f.origin)
      return l
    } catch {
      if !(error is CancellationError) { DiscoverCache.shared.fail(f.origin) }
      throw error
    }
  }

  /// 太久沒回應就先放棄，讓其他書源的結果出來
  static func limited<T>(_ seconds: Double = 20, late: Error = AppError("連線逾時"), _ f: @escaping () async throws -> T) async throws -> T {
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
        if once.first() { c.resume(throwing: late) }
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
