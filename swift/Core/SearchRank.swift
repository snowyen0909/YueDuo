import Foundation

/// 替搜尋結果打分數。書源常常回一堆不相干的熱門書，排序不能只看有幾個書源
struct SearchRank: Sendable {
  /// 書名和關鍵字的關係
  enum Title: Int, Sendable { case same, contains, none }
  struct Hit: Sendable {
    /// 0 書名相同 1 書名開頭或作者相同 2 書名包含 3 標籤、作者或讀音相近 4 只有簡介提到 5 都沒有
    var level: Int
    var title: Title
  }
  static let unrelated = 5

  let whole: String
  private let terms: [String]
  private let sounds: [[String]]

  init(_ key: String) {
    let k = key.replacing("^[a-zA-Z][:：]") { _ in "" }
    whole = Self.norm(k)
    let t = k.splitting("\\s+").map(Self.norm).filter { !$0.isEmpty }
    terms = t.isEmpty ? [whole] : t
    sounds = terms.map(Self.sound)
  }

  func hit(_ b: Book) -> Hit {
    if whole.isEmpty { return Hit(level: 2, title: .none) }
    let name = Self.title(b.name), author = Self.norm(b.author)
    if name == whole { return Hit(level: 0, title: .same) }
    if name.hasPrefix(whole) { return Hit(level: 1, title: .contains) }
    if terms.allSatisfy(name.contains) { return Hit(level: 2, title: .contains) }
    if !author.isEmpty, author == whole { return Hit(level: 1, title: .none) }
    let tags = name + "|" + author + "|" + Self.norm(b.kind)
    if terms.allSatisfy(tags.contains) || near(name) { return Hit(level: 3, title: .none) }
    let all = tags + "|" + Self.norm(String(b.intro.prefix(600))) + "|" + Self.norm(b.lastChapter)
    if terms.allSatisfy(all.contains) || near(all) { return Hit(level: 4, title: .none) }
    return Hit(level: Self.unrelated, title: .none)
  }

  /// 打錯字：三個字以上讀音相同，或四個字以上只差一個字
  private func near(_ s: String) -> Bool {
    let c = Array(s)
    var py: [String]?
    for (t, p) in zip(terms, sounds) {
      if s.contains(t) { continue }
      let q = Array(t)
      guard q.count >= 3, c.count >= q.count, q.allSatisfy(Self.han) else { return false }
      if py == nil { py = Self.sound(s) }
      let y = py!, ok = (0...(c.count - q.count)).contains { i in
        if (0..<q.count).allSatisfy({ y[i + $0] == p[$0] }) { return true }
        return q.count >= 4 && (0..<q.count).reduce(0) { $0 + (c[i + $1] == q[$1] ? 0 : 1) } <= 1
      }
      if !ok { return false }
    }
    return true
  }

  // MARK: 比對用的寫法

  /// 不分繁簡、全半形、大小寫、空格與標點
  static func norm(_ s: String) -> String {
    ChineseConvert.shared.convert(s.precomposedStringWithCompatibilityMapping, "t2s").removing("[\\s\\p{P}\\p{S}]").lowercased()
  }
  /// 轉成簡體、半形、小寫，標點留著
  static func plain(_ s: String) -> String { ChineseConvert.shared.convert(s.precomposedStringWithCompatibilityMapping, "t2s").lowercased() }
  /// 書名：再去掉（全本）【完結】(1-200) 這類附註
  static func title(_ s: String) -> String {
    let t = norm(s.removing("[（(\\[【]\\s*(全本|全集|完|完[结結本]|已完[结結]|[连連][载載]中?|精校[^)）\\]】]*|\\d+\\s*[-~－–]\\s*\\d+\\s*章?)\\s*[)）\\]】]"))
    return t.isEmpty ? norm(s) : t
  }
  static func author(_ s: String) -> String { norm(s.removing("^(作\\s*者|author)\\s*[:：]?\\s*", .caseInsensitive)) }

  private static func han(_ c: Character) -> Bool { c.unicodeScalars.first.map { (0x3400...0x9FFF).contains($0.value) } ?? false }
  private static let cache = Locked<[Character: String]>([:])
  private static func sound(_ s: String) -> [String] {
    s.map { c in
      if !han(c) { return String(c) }
      if let x = cache.with({ $0[c] }) { return x }
      let x = String(c).applyingTransform(.mandarinToLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false)?.lowercased() ?? String(c)
      cache.with { $0[c] = x }
      return x
    }
  }

  /// 常一起找的詞，給使用者自己點
  static func related(_ key: String) -> [String] {
    let k = norm(key)
    let l = [
      ["原神", "提瓦特"], ["崩壞", "崩鐵", "星穹鐵道", "崩壞三"], ["鳴潮", "漂泊者"], ["絕區零", "星見雅"], ["貓娘", "貓耳"], ["鬥羅", "鬥羅大陸", "唐三"], ["鬥破", "鬥破蒼穹", "蕭炎"],
      ["明日方舟", "羅德島"], ["碧藍航線", "艦娘"], ["碧藍檔案", "蔚藍檔案"], ["寶可夢", "神奇寶貝", "精靈寶可夢"], ["火影", "火影忍者"], ["海賊王", "航海王"], ["哈利波特", "霍格華茲"],
    ]
    let q = SearchRank(key)
    for g in l where g.contains(where: { norm($0) == k || (k.count >= 3 && q.near(norm($0))) }) { return g.filter { norm($0) != k } }
    return []
  }
}

/// 網站規定隔幾秒才能再搜
struct SearchWait: LocalizedError {
  let seconds: Int
  var errorDescription: String? { "網站限制 \(seconds) 秒才能搜一次" }
  static func find(_ body: String) -> SearchWait? {
    guard body.contains("搜索") || body.contains("搜尋") || body.contains("检索"),
      let n = body.groups("[间間]隔\\D{0,30}?(\\d{1,3})\\s*(?:&nbsp;|<[^>]*>|\\s)*秒")?[1].flatMap(Int.init), n > 0
    else { return nil }
    return SearchWait(seconds: min(n, 180))
  }
}

/// 網站要真人驗證；只能由使用者自己在網頁裡完成
struct SiteCheck: LocalizedError {
  let url: String, userAgent: String
  var errorDescription: String? { "網站要求真人驗證" }
}

/// 同一個關鍵字該用繁體還是簡體去問書源
enum SearchForms {
  private static let last = Locked<[String: Date]>([:])

  static func charset(_ s: BookSource) -> String { s.searchUrl.groups("charset\\\\?[\"']?\\s*[:=]\\s*\\\\?[\"']?([\\w-]+)", .caseInsensitive)?[1]?.lowercased() ?? "" }

  static func run(_ key: String, charset: String, id: String, page: Int = 1, _ f: (String) async throws -> [Book]) async throws -> [Book] {
    let kv = KvStore.shared, hans = ChineseConvert.shared.convert(key, "t2s"), cool = Int(kv.get("searchCool_\(id)") ?? "") ?? 0
    let hant = hans != key ? key : ChineseConvert.shared.convert(key, "s2t")
    var forms: [String]
    if charset.hasPrefix("gb") || cool > 0 { forms = [hans] } else if charset.hasPrefix("big5") { forms = [hant] } else {
      // 上次哪一種搜得到就先用哪一種
      let first = ["hans": hans, "hant": hant][kv.get("searchForm_\(id)") ?? ""] ?? key
      forms = hans == hant || page > 1 ? [first] : [first, first == hans ? hant : hans]
    }
    if cool > 0, let t = last.with({ $0[id] }) {
      let left = Double(cool) - Date().timeIntervalSince(t)
      if left > 0 { throw SearchWait(seconds: Int(left.rounded(.up))) }
    }
    let rank = SearchRank(key)
    var spare: [Book] = []
    for (i, k) in forms.enumerated() {
      last.with { $0[id] = Date() }
      do {
        let l = try await f(k)
        if l.contains(where: { rank.hit($0).level < SearchRank.unrelated }) {
          if i > 0 { kv.put("searchForm_\(id)", k == hans ? "hans" : "hant") }
          return l
        }
        if spare.isEmpty { spare = l }
      } catch let e as SearchWait {
        kv.put("searchCool_\(id)", "\(e.seconds)")
        throw e
      } catch {
        if i == 0 || error is CancellationError { throw error }
      }
    }
    return spare
  }
}

/// 記住每個書源平常多快；慢的、常失敗的排後面搜
enum SearchHealth {
  private static let state = Locked<[String: Int]?>(nil)
  private static func load(_ s: inout [String: Int]?) -> [String: Int] {
    if let s { return s }
    let v = (KvStore.shared.get("searchHealth").flatMap(JSON.parse) as? [String: Any])?.compactMapValues { ($0 as? NSNumber)?.intValue } ?? [:]
    s = v
    return v
  }
  static func cost(_ id: String) -> Int { state.with { load(&$0)[id] ?? 3000 } }
  static func note(_ id: String, _ ms: Int, ok: Bool) {
    state.with { s in
      var m = load(&s)
      m[id] = ((m[id] ?? 3000) + (ok ? ms : 30000)) / 2
      s = m
    }
  }
  static func save() { KvStore.shared.put("searchHealth", JSON.string(state.with { load(&$0) })) }
}

/// 限時；時間到就不等了，就算裡面停不下來
func withLimit<T>(_ s: Double, _ f: @escaping () async throws -> T) async throws -> T {
  let wait = Locked<CheckedContinuation<T, Error>?>(nil), tasks = Locked<[Task<Void, Never>]>([])
  @Sendable func end(_ r: Result<T, Error>) {
    let c = wait.with { x -> CheckedContinuation<T, Error>? in
      let y = x
      x = nil
      return y
    }
    c?.resume(with: r)
    if c != nil { for t in tasks.with({ $0 }) { t.cancel() } }
  }
  return try await withTaskCancellationHandler {
    try await withCheckedThrowingContinuation { c in
      wait.with { $0 = c }
      let work = Task { do { end(.success(try await f())) } catch { end(.failure(error)) } }
      let clock = Task {
        try? await Task.sleep(nanoseconds: UInt64(s * 1e9))
        if !Task.isCancelled { end(.failure(URLError(.timedOut))) }
      }
      tasks.with { $0 = [work, clock] }
      if Task.isCancelled { end(.failure(CancellationError())) }
    }
  } onCancel: { end(.failure(CancellationError())) }
}
