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
    if has("完本|完结|全本") { s.insert(.done) }
    if has("新书|新作|最新|最近更新|新上架|入库|上新|上架") { s.insert(.fresh) }
    if has("榜|排行|热门|人气|畅销|月票|点击|热搜|热读|热播|飙升|收藏|推荐票|^热|top") { s.insert(.rank) }
    if s.isEmpty, has("推荐|精选|首页|猜你|^全部$") { s.insert(.pick) }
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
      if k.isScriptLink { continue }
      raw.append((n, head, k.url))
      seen[n, default: 0] += 1
    }
    return raw.map { r in
      // 男頻、女頻底下常有同名分類，帶上所屬的標題才分得出來
      let t = seen[r.name] ?? 0 > 1 && !r.head.isEmpty ? "\(r.name)・\(r.head)" : r.name
      return Feed(source: s, title: t, url: r.url, sections: sections(r.name), key: SearchRank.norm(r.name).removing("(小说|小說|漫画|类|频道)$"))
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

  /// 書源有標示才知道；nil 是沒標
  static func finished(_ b: Book) -> Bool? {
    let t = SearchRank.norm(b.kind)
    if t.range(of: "完本|完结|已完|全本", options: .regularExpression) != nil { return true }
    if t.range(of: "连载|更新中", options: .regularExpression) != nil { return false }
    return nil
  }

  // MARK: 依書架推薦

  /// 書名、簡介裡看得出來的題材；很多書源不給分類，靠這個補
  private static let themes = "玄幻 仙侠 修仙 修真 武侠 都市 言情 历史 军事 科幻 游戏 电竞 体育 悬疑 推理 侦探 灵异 惊悚 恐怖 末世 末日 丧尸 无限流 诸天 系统 穿越 重生 快穿 穿书 签到 种田 经营 基建 领主 御兽 同人 综漫 动漫 火影 海贼 斗罗 斗破 漫威 奇幻 魔法 轻小说 校园 青春 娱乐 明星 直播 豪门 总裁 甜宠 宫斗 宅斗 女强 古言 现言 权谋 争霸 三国 大明 大唐 大秦 盗墓 探险 克苏鲁 赛博朋克 机甲 星际 洪荒 西游 神豪 赘婿 医生 官场 职场 复仇 搞笑 百合 耽美 治愈 冒险 热血 恋爱 后宫".components(separatedBy: " ")
  static func tags(_ b: Book, _ extra: Set<String> = []) -> Set<String> {
    let kinds = b.kind.splitting("[,，;；\\s/|・·]+").map { SearchRank.norm($0).removing("(小说|类|频道)$") }
      .filter { (2...6).contains($0.count) && $0.range(of: "完|连载|更新|字|分$|频$|vip|免费|\\d", options: .regularExpression) == nil }
    let text = SearchRank.norm(b.name + b.kind + String(b.intro.prefix(300)))
    return Set(kinds).union(themes.filter(text.contains)).union(extra)
  }

  struct Pick: Sendable {
    var book: Book
    /// 跟書架上哪一本像；空的是單純照書源順序
    var why = ""
  }
  /// 書架歸納出來的口味
  struct Taste: Sendable {
    fileprivate var tags: [String: Double] = [:], authors: [String: Double] = [:], have = Set<String>()
    fileprivate var shelf: [(name: String, tags: Set<String>, weight: Double)] = []

    /// 最近在看、看得多的書影響比較大，加了沒看的比較小
    init(_ books: [Book], now: Date = Date()) {
      for b in books {
        have.insert(Discover.key(b))
        let days = max(0, now.timeIntervalSince1970 - b.lastReadTime / 1000) / 86400
        let w = (b.lastReadTime > 0 ? 0.4 + exp(-days / 45) : 0.3) + Double(min(b.durChapterIndex, 200)) / 200
        let t = Discover.tags(b)
        for x in t { tags[x, default: 0] += w / Double(t.count).squareRoot() }
        let a = SearchRank.author(b.author)
        if a.count > 1 { authors[a, default: 0] += w }
        shelf.append((b.name, t, w))
      }
    }
    /// 最常看的題材
    var top: [String] { tags.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.map(\.key) }
  }

  /// 照口味排序：題材越合、越少見的題材分越高，同作者加分；同書源、同作者的不會擠在一起
  static func recommend(_ l: [Book], tags extra: [String: Set<String>] = [:], taste: Taste) -> [Pick] {
    var seen = taste.have
    let c = l.filter { seen.insert(key($0)).inserted }, t = c.map { tags($0, extra[key($0)] ?? []) }
    var df: [String: Double] = [:]
    for x in t { for k in x { df[k, default: 0] += 1 } }
    let full = max(taste.tags.values.max() ?? 0, 0.001), fullAuthor = max(taste.authors.values.max() ?? 0, 0.001)
    var score = [Double](repeating: 0, count: c.count), why = [String](repeating: "", count: c.count)
    for i in c.indices {
      for k in t[i] { if let v = taste.tags[k] { score[i] += v / full * log(1 + Double(c.count) / df[k]!) } }
      if !t[i].isEmpty { score[i] /= Double(t[i].count).squareRoot() }
      if let v = taste.authors[SearchRank.author(c[i].author)] { score[i] += 1.5 + v / fullAuthor }
      if score[i] > 0 {
        why[i] = taste.shelf.map { ($0.name, Double($0.tags.intersection(t[i]).count) * $0.weight) }.filter { $0.1 > 0 }.max { $0.1 < $1.1 }?.0 ?? ""
      }
    }
    var left = Array(c.indices), out: [Pick] = [], source: [String: Double] = [:], author: [String: Double] = [:]
    while !left.isEmpty {
      func now(_ i: Int) -> Double { score[i] * pow(0.88, source[c[i].origin] ?? 0) * pow(0.4, c[i].author.isEmpty ? 0 : author[c[i].author] ?? 0) }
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
    return out
  }
  /// 今日精選：從最合口味的前幾本裡每天換一組
  static func today(_ l: [Pick], count: Int = 5, day: Int = Int(Date().timeIntervalSince1970 + Double(TimeZone.current.secondsFromGMT())) / 86400) -> [Pick] {
    let n = min(l.count, count * 3)
    return n <= count ? Array(l.prefix(n)) : (0..<count).map { l[(day * count + $0) % n] }
  }
  /// 各書源裡符合常看題材的分類，拿來當推薦的候選
  static func favorites(_ f: [Feed], _ taste: Taste) -> [Feed] {
    var out: [Feed] = []
    for t in taste.top.prefix(4) {
      var used = Set<String>()
      for x in f where x.sections.contains(.category) && x.key.contains(t) && used.count < 4 && !out.contains(where: { $0.id == x.id }) && used.insert(x.source.url).inserted { out.append(x) }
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

  static func kinds(_ s: BookSource, refresh: Bool) async throws -> [Feed] { feeds(s, try await limited { try await web(s).exploreKinds(refresh: refresh) }) }
  static func books(_ f: Feed, page: Int) async throws -> [Book] { try await limited { try await web(f.source).explore(f.url, page: page) } }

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
