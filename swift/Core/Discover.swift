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

  /// 跟書架上的書分類相近的排前面，其餘保持原順序
  static func taste(_ l: [Book], like shelf: [Book]) -> [Book] {
    func tags(_ b: Book) -> Set<String> { Set(b.kind.splitting("[,，\\s/|・·]+").map(SearchRank.norm).filter { (2...6).contains($0.count) && $0.range(of: "完|连载|更新|万字|\\d", options: .regularExpression) == nil }) }
    var w: [String: Int] = [:]
    for b in shelf.prefix(60) { for t in tags(b) { w[t, default: 0] += 1 } }
    let have = Set(shelf.map(key))
    let rest = l.filter { !have.contains(key($0)) }
    if w.isEmpty { return rest }
    let score = rest.map { b in tags(b).reduce(0) { $0 + min(w[$1] ?? 0, 5) } }
    return rest.indices.sorted { score[$0] == score[$1] ? $0 < $1 : score[$0] > score[$1] }.map { rest[$0] }
  }

  // MARK: 參與的書源

  /// 一次最多幾個，免得同時連太多網站
  static let limit = 12
  private static func store(_ type: Int) -> String { "discoverSources_\(type)" }
  static func type(_ s: BookSource) -> Int { s.type == 3 ? 0 : s.type }
  /// 使用者挑過的；沒挑過就用前六個
  static func chosen(_ all: [BookSource], type t: Int) -> [BookSource] {
    let l = all.filter { type($0) == t }
    guard let p = KvStore.shared.get(store(t)).flatMap({ JSON.parse($0) as? [Any] })?.map({ JSON.text($0) }) else { return Array(l.prefix(6)) }
    let s = l.filter { p.contains($0.url) }
    return s.isEmpty ? Array(l.prefix(6)) : Array(s.prefix(limit))
  }
  static func choose(_ urls: [String], type t: Int) { KvStore.shared.put(store(t), JSON.string(urls)) }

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
