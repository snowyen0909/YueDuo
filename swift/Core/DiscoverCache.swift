import Foundation

/// 綜合發現記住的東西：各書源的欄目（下次打開不用重新載入），還有最近一直連不上的書源
final class DiscoverCache: @unchecked Sendable {
  static let shared = DiscoverCache("discover.json")
  /// 連續失敗幾次、最後一次是什麼時候
  struct Bad: Equatable, Sendable { var count = 0, at = 0.0 }
  private struct State {
    var kinds: [String: [String: Any]] = [:], bad: [String: Bad] = [:]
    /// 上次有書源連得上
    var good = 0.0
  }
  private let file: JSONFile, state: Locked<State>
  private static let week = 7.0 * 86400, rest = 3.0 * 86400

  init(_ name: String) {
    file = JSONFile(name)
    let j = file.load()
    state = Locked(State(
      kinds: j["kinds"] as? [String: [String: Any]] ?? [:],
      bad: (j["bad"] as? [String: [NSNumber]] ?? [:]).compactMapValues { $0.count == 2 ? Bad(count: $0[0].intValue, at: $0[1].doubleValue) : nil }))
  }
  private func save() { file.save { [state] in state.with { ["kinds": $0.kinds, "bad": $0.bad.mapValues { [Double($0.count), $0.at] }] } } }

  // MARK: 欄目

  /// [hash] 變了就是書源改過，要重新載入
  func feeds(_ s: BookSource, _ hash: String, now: Date = Date()) -> [Discover.Feed]? {
    guard let k = state.with({ $0.kinds[s.url] }), k["h"] as? String == hash, let at = (k["t"] as? NSNumber)?.doubleValue, now.timeIntervalSince1970 - at < Self.week, let l = k["v"] as? [[String]] else { return nil }
    return l.compactMap { x in x.count == 4 ? Discover.Feed(source: s, title: x[0], url: x[1], sections: Set(x[2].components(separatedBy: ",").compactMap(Discover.Section.init)), key: x[3]) : nil }
  }
  func put(_ s: BookSource, _ hash: String, _ l: [Discover.Feed], now: Date = Date()) {
    let v = l.map { [$0.title, $0.url, $0.sections.map(\.rawValue).joined(separator: ","), $0.key] }
    state.with { $0.kinds[s.url] = ["h": hash, "t": now.timeIntervalSince1970, "v": v] }
    save()
  }

  // MARK: 連不上的書源

  func ok(_ u: String, now: Date = Date()) {
    if state.with({ s in s.good = now.timeIntervalSince1970; return s.bad.removeValue(forKey: u) != nil }) { save() }
  }
  /// 別的書源都還連得上才算它的錯（不是手機沒網路）；十分鐘內只算一次
  func fail(_ u: String, now: Date = Date()) {
    let t = now.timeIntervalSince1970
    let changed = state.with { s -> Bool in
      var b = s.bad[u] ?? Bad()
      if t - s.good > 60 || t - b.at < 600 { return false }
      b.count += 1
      b.at = t
      s.bad[u] = b
      return true
    }
    if changed { save() }
  }
  /// 連續失敗三次就先跳過三天，到期再試；nil 是沒有跳過
  func until(_ u: String, now: Date = Date()) -> Date? {
    guard let b = state.with({ $0.bad[u] }), b.count >= 3, now.timeIntervalSince1970 < b.at + Self.rest else { return nil }
    return Date(timeIntervalSince1970: b.at + Self.rest)
  }
  /// 使用者重新打開、或檢測通過的
  func revive(_ u: Set<String>) {
    if state.with({ s in
      let n = s.bad.count
      s.bad = s.bad.filter { !u.contains($0.key) }
      return s.bad.count != n
    }) { save() }
  }
}

extension Discover {
  /// 先載入幾個書源；往下滑再補
  static let first = 15, step = 10

  /// 今天載入書源的順序：書架上用過的優先，其他的每天換一批上來；一直連不上的先跳過
  static func order(_ l: [BookSource], _ shelf: [Book], day d: Int = day(), skip: (String) -> Bool = { DiscoverCache.shared.until($0) != nil }) -> [BookSource] {
    let n = Dictionary(shelf.map { ($0.origin, 1) }, uniquingKeysWith: +)
    let live = l.filter { !skip($0.url) }
    let used = live.filter { n[$0.url] != nil }.enumerated().sorted { a, b in
      let x = n[a.element.url] ?? 0, y = n[b.element.url] ?? 0
      return x == y ? a.offset < b.offset : x > y
    }.prefix(10).map(\.element)
    let have = Set(used.map(\.url)), rest = live.filter { !have.contains($0.url) }
    if rest.count + used.count <= first { return used + rest }
    let k = d * 5 % rest.count
    return used + rest[k...] + rest[..<k]
  }

  /// 畫面要用的都先分好。書源一多，一邊畫一邊翻會卡住，所以在背景算
  struct Board: Sendable {
    var type = -1, version = -1
    var feeds: [Feed] = [], lead: [Feed] = [], ranks: [Feed] = [], picks: [Feed] = []
    var done: [Feed] = [], fresh: [Feed] = [], rank: [Feed] = [], pool: [Feed] = []
    var cats: [(name: String, feeds: [Feed])] = []
    init() {}
    /// [by]：照順序，一個書源一組
    init(type t: Int, version v: Int, _ by: [[Feed]]) {
      type = t
      version = v
      feeds = by.flatMap { $0 }
      // 每個書源各出一個最能代表的欄目：先推薦、再榜單，都沒有就第一個
      lead = by.compactMap { l in l.first { $0.sections.contains(.pick) } ?? l.first { $0.sections.contains(.rank) } ?? l.first }
      ranks = by.compactMap { l in l.first { $0.sections.contains(.rank) } }
      picks = Discover.picks(feeds)
      done = feeds.filter { $0.sections.contains(.done) }
      fresh = feeds.filter { $0.sections.contains(.fresh) }
      rank = feeds.filter { $0.sections.contains(.rank) }
      cats = Discover.grouped(feeds.filter { $0.sections.contains(.category) })
      // 沒有新書、完本欄目時，從分類和榜單裡挑；各書源輪流，免得都抓同一家
      let p = by.map { l in l.filter { $0.sections.contains(.category) && !$0.sections.contains(.done) } + l.filter { !$0.sections.contains(.category) && !$0.sections.contains(.done) } }
      pool = (0..<(p.map(\.count).max() ?? 0)).flatMap { i in p.compactMap { i < $0.count ? $0[i] : nil } }
    }
  }
}
