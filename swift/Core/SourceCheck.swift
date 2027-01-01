import Foundation

/// 書源檢測：實際搜一次、開目錄、抓一章
enum SourceCheck {
  enum State: String, Codable, CaseIterable, Sendable { case fail, verify, login, empty, ok }
  struct Result: Codable, Equatable, Sendable {
    var state: State, stage = "", message = "", ms = 0, at = Date().timeIntervalSince1970
  }
  /// 沒有網路，整批都不用測了
  struct Offline: LocalizedError { var errorDescription: String? { "沒有網路" } }
  /// 書源要開網頁給使用者操作
  static let needPage = "書源要開網頁操作"

  // MARK: 紀錄

  private static let state = Locked<[String: Result]?>(nil)
  private static func load(_ s: inout [String: Result]?) -> [String: Result] {
    if let s { return s }
    let v = KvStore.shared.get("sourceCheck").flatMap { try? JSONDecoder().decode([String: Result].self, from: Data($0.utf8)) } ?? [:]
    s = v
    return v
  }
  static var all: [String: Result] { state.with { load(&$0) } }
  static func set(_ id: String, _ r: Result?) {
    state.with { s in
      var m = load(&s)
      m[id] = r
      s = m
    }
  }
  static func save(keep: Set<String>) {
    let m = state.with { s -> [String: Result] in
      let m = load(&s).filter { keep.contains($0.key) }
      s = m
      return m
    }
    if let d = try? JSONEncoder().encode(m) { KvStore.shared.put("sourceCheck", String(decoding: d, as: UTF8.self)) }
  }

  // MARK: 檢測

  static func words(_ s: BookSource) -> [String] {
    var l = (filled(s.rule("ruleSearch")["checkKeyWord"]?.trimmed)).map { [$0] } ?? []
    l += s.type == 2 ? ["戀", "王"] : ["我的", "重生"]
    return Array(l.prefix(2))
  }
  static func sort(_ e: Error, _ s: BookSource, _ stage: String) -> Result {
    let m = e.localizedDescription
    if e is SiteCheck || m.contains(needPage) || m.matches("真人驗證|人机验证|驗證碼|验证码") { return Result(state: .verify, stage: stage, message: m) }
    let can = !s.loginUrl.isEmpty || !s.loginUi.isEmpty
    if can, m.matches("登[入錄录]|HTTP 40[13]|[Tt]oken|[Ll]ogin") { return Result(state: .login, stage: stage, message: m) }
    return Result(state: .fail, stage: stage, message: m)
  }

  /// 網站規定隔幾秒才能搜，就等一次
  private static func search(_ w: WebBook, _ k: String) async throws -> [Book] {
    do { return try await withLimit(30) { try await w.search(k) } } catch let e as SearchWait {
      try await Task.sleep(nanoseconds: UInt64(e.seconds + 1) * 1_000_000_000)
      return try await withLimit(30) { try await w.search(k) }
    }
  }

  static func run(_ s: BookSource, on worker: ScriptWorker) async throws -> Result {
    let w = WebBook(s, on: worker), t0 = Date()
    var stage = "搜尋", found: [Book] = [], searched = false
    do {
      if !s.searchUrl.trimmed.isEmpty {
        for k in words(s) where found.isEmpty { found = try await search(w, k) }
        searched = !found.isEmpty
      }
      let ms = Int(Date().timeIntervalSince(t0) * 1000)
      if found.isEmpty, !s.exploreUrl.trimmed.isEmpty {
        stage = "發現"
        let f = Discover.feeds(s, try await withLimit(30) { try await w.exploreKinds(refresh: false) })
        if let x = f.first { found = try await withLimit(30) { try await w.explore(x.url, page: 1) } }
      }
      if found.isEmpty { return Result(state: .empty, stage: stage, message: "沒有找到任何書") }
      var last: Error?
      for b in found.prefix(2) {
        do {
          try Task.checkCancellation()
          stage = "目錄"
          let (i, l) = try await withLimit(40) { try await BookLoader.update(b, s, on: worker) }
          guard let c = l.first else { throw AppError("目錄是空的") }
          stage = "內文"
          let next = l.count > 1 ? l[1].url : nil
          let some: Bool
          switch i.type {
          case 1, 4: some = !(try await withLimit(30) { try await w.raw(c, book: i) }).trimmed.isEmpty
          case 2: some = !(try await withLimit(30) { try await w.images(c, book: i, nextUrl: next) }).isEmpty
          default: some = !(try await withLimit(30) { try await w.content(c, book: i, nextUrl: next) }).trimmed.isEmpty
          }
          if !some { throw AppError("內文是空的") }
          if !searched, !s.searchUrl.trimmed.isEmpty { return Result(state: .empty, stage: "搜尋", message: "搜尋沒有結果，發現頁可以用", ms: ms) }
          return Result(state: .ok, ms: ms)
        } catch {
          if error is SiteCheck || (error as? URLError)?.code == .notConnectedToInternet { throw error }
          last = error
        }
      }
      if let last { throw last }
      return Result(state: .fail, stage: stage, message: "沒有結果")
    } catch {
      if error is CancellationError || Task.isCancelled { throw CancellationError() }
      if (error as? URLError)?.code == .notConnectedToInternet { throw Offline() }
      return sort(error, s, stage)
    }
  }
}
