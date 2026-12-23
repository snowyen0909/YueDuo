import Foundation
import ZIPFoundation

/// 與 Flutter 版相同的完整備份（.zip 內含 backup.json；也讀舊版 .json）。
///
/// 試驗版還用不到的部分（設定、書籤、統計、替換章節…）原樣留在 base，匯出時一起寫回去。
enum Backup {
  struct Content: @unchecked Sendable {
    var json: [String: Any]
    var files: [String: Data] = [:]
    var sources: [BookSource] { (json["sources"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }.map(BookSource.init).filter { !$0.url.isEmpty } }
    var books: [Book] { (json["shelf"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }.map(Book.init).filter { !$0.bookUrl.isEmpty } }
  }

  // MARK: 讀寫檔案

  static func read(_ d: Data) throws -> Content {
    var c: Content?
    if d.starts(with: [0x50, 0x4B]) {
      let z = try Archive(data: d, accessMode: .read)
      var files: [String: Data] = [:]
      var main: Data?
      for e in z where e.type == .file {
        let n = e.path.replacingOccurrences(of: "\\", with: "/")
        let isMain = n == "backup.json" || (main == nil && !n.contains("/") && n.lowercased().hasSuffix(".json"))
        if !isMain, n.contains("..") || !(n.hasPrefix("chapter_patches/") || n.hasPrefix("custom_covers/")) { continue }
        var b = Data()
        _ = try z.extract(e) { b.append($0) }
        if isMain { main = b } else { files[n] = b }
      }
      guard let main else { throw AppError("備份壓縮檔裡找不到 backup.json") }
      if let j = try? JSONSerialization.jsonObject(with: main) as? [String: Any] { c = Content(json: j, files: files) }
    } else if let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
      c = Content(json: j)
    }
    guard let c, c.json["sources"] != nil || c.json["shelf"] != nil else { throw AppError("這不是「閱多」的備份檔") }
    return c
  }

  static func write(_ c: Content) throws -> Data {
    let z = try Archive(data: Data(), accessMode: .create)
    func add(_ n: String, _ d: Data) throws {
      try z.addEntry(with: n, type: .file, uncompressedSize: Int64(d.count), compressionMethod: .deflate) { p, s in d.subdata(in: Int(p)..<(Int(p) + s)) }
    }
    try add("backup.json", try JSONSerialization.data(withJSONObject: c.json, options: [.withoutEscapingSlashes]))
    for (n, d) in c.files.sorted(by: { $0.key < $1.key }) { try add(n, d) }
    guard let d = z.data else { throw AppError("產生備份失敗") }
    return d
  }

  // MARK: 原樣保留的部分

  private static var baseURL: URL { Paths.root.appendingPathComponent("backup-base.json") }
  private static var filesDir: URL { Paths.dir("backup-files") }
  private static let base = Locked<[String: Any]?>(nil)

  private static func withBase<R>(_ f: (inout [String: Any]) -> R) -> R {
    base.with { b in
      if b == nil { b = (try? Data(contentsOf: baseURL)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:] }
      return f(&b!)
    }
  }
  private static func saveBase() {
    withBase { b in if let d = try? JSONSerialization.data(withJSONObject: b) { try? d.write(to: baseURL, options: .atomic) } }
  }

  /// 0.2.0 還不能用 Aidoku，當時還原的備份把書源留在 base，這裡補裝。回傳裝了幾個
  static func installPendingAidoku() -> Int {
    // 統計和書籤當時也只是原樣留著
    let (st, bm) = withBase { ($0["readingStats"] as? [String: Any], $0["bookmarks"] as? [Any]) }
    if let st { ReadingStats.shared.merge(st) }
    if let bm { Bookmarks.shared.merge(bm) }
    if st != nil || bm != nil {
      withBase {
        $0["readingStats"] = nil
        $0["bookmarks"] = nil
      }
      saveBase()
    }
    guard let a = withBase({ $0["aidoku"] as? [String: Any] }) else { return 0 }
    let n = Aidoku.restore(a)
    withBase { $0["aidoku"] = nil }
    saveBase()
    return n
  }

  /// 0.3 以前的設定放在這裡
  static func legacySettings() -> [String: Any] { withBase { $0["settings"] as? [String: Any] ?? [:] } }
  static func value(_ k: String) -> Any? { Prefs.shared.value(k) }
  static func setting(_ k: String) -> String { Prefs.shared.string(k) }
  static func set(_ k: String, _ v: Any) {
    Prefs.shared.set(k, v)
  }

  static func customCover(_ b: Book) -> URL? {
    guard b.coverUrl.hasPrefix("localfile:custom_cover_") else { return nil }
    return filesDir.appendingPathComponent("custom_covers/\(b.bookUrl.md5)/\(b.coverUrl.dropPrefix(10))")
  }

  /// 自訂封面存在備份檔案區，跟著備份走
  static func saveCover(_ b: Book, _ d: Data, ext: String) throws -> String {
    guard Pictures.size(d) != nil else { throw AppError("不是圖片") }
    let dir = filesDir.appendingPathComponent("custom_covers/\(b.bookUrl.md5)")
    try? FileManager.default.removeItem(at: dir)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let e = ext.lowercased().removing("[^a-z0-9]"), n = "custom_cover_\(Int(Date().timeIntervalSince1970 * 1000)).\(e.isEmpty ? "jpg" : e)"
    try d.write(to: dir.appendingPathComponent(n))
    return "localfile:" + n
  }

  // MARK: 還原與匯出

  /// 書源變數、登入資訊、Cookie、淨化規則與原樣保留的部分。書源和書架由 App 合併。
  /// 已經有自己存放位置的部分
  private static let own = ["sources", "aidoku", "settings", "readingStats", "bookmarks"]

  @discardableResult
  static func apply(_ c: Content) -> Int {
    withBase { b in
      for (k, v) in c.json where !own.contains(k) { b[k] = v }
      for k in own { b[k] = nil }
    }
    saveBase()
    // 備份裡沒有 WebDAV 帳號時，不要蓋掉這裡已經填好的
    Prefs.shared.merge((c.json["settings"] as? [String: Any] ?? [:]).filter { !($0.key.hasPrefix("webdav") && JSON.text($0.value).isEmpty) })
    if let j = c.json["readingStats"] as? [String: Any] { ReadingStats.shared.merge(j) }
    if let l = c.json["bookmarks"] as? [Any] { Bookmarks.shared.merge(l) }
    if let k = c.json["kv"] as? [String: Any] { KvStore.shared.restore(k, skip: ["aidoku.installed", "aidoku.repos"]) }
    if let k = c.json["cookies"] as? [String: Any] { CookieStore.shared.restore(k) }
    for (n, d) in c.files {
      let u = filesDir.appendingPathComponent(n)
      try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
      try? d.write(to: u, options: .atomic)
    }
    ReplaceRules.reload()
    return (c.json["aidoku"] as? [String: Any]).map(Aidoku.restore) ?? 0
  }

  static func merge(_ mine: [BookSource], _ theirs: [BookSource]) -> [BookSource] {
    var out = mine
    var at = Dictionary(mine.enumerated().map { ($1.url, $0) }) { a, _ in a }
    for s in theirs {
      if let i = at[s.url] {
        out[i] = s
      } else {
        at[s.url] = out.count
        out.append(s)
      }
    }
    return out
  }

  /// 同一本書取比較晚讀的那份
  static func merge(_ mine: [Book], _ theirs: [Book]) -> [Book] {
    var out = mine
    for b in theirs {
      if let i = out.firstIndex(where: { $0.bookUrl == b.bookUrl }) {
        if b.lastReadTime > out[i].lastReadTime { out[i] = b }
      } else {
        out.append(b)
      }
    }
    return out
  }

  static func content(sources: [BookSource], books: [Book]) -> Content {
    var c = Content(json: withBase { $0 })
    let old = Dictionary((c.json["shelf"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }.map { (JSON.text($0["bookUrl"]), $0) }) { a, _ in a }
    c.json["app"] = "legado_flutter"
    c.json["version"] = 3
    c.json["time"] = Int(Date().timeIntervalSince1970 * 1000)
    c.json["sources"] = sources.map(\.raw)
    c.json["shelf"] = books.map { b in (old[b.bookUrl] ?? [:]).merging(b.dict) { $1 } }
    var kv = c.json["kv"] as? [String: Any] ?? [:]
    let mine = KvStore.shared.export()
    for k in ["data", "expire"] { kv[k] = (kv[k] as? [String: Any] ?? [:]).merging(mine[k] as? [String: Any] ?? [:]) { $1 } }
    c.json["kv"] = kv
    c.json["cookies"] = CookieStore.shared.export()
    c.json["aidoku"] = Aidoku.backup()
    c.json["settings"] = Prefs.shared.all.filter { !($0.value is NSNull) }
    c.json["readingStats"] = ReadingStats.shared.json
    c.json["bookmarks"] = Bookmarks.shared.all.map(\.json)
    let root = filesDir.standardizedFileURL.path + "/"
    if let e = FileManager.default.enumerator(at: filesDir, includingPropertiesForKeys: [.isRegularFileKey]) {
      for case let u as URL in e where (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
        if let d = try? Data(contentsOf: u) { c.files[u.standardizedFileURL.path.replacingOccurrences(of: root, with: "")] = d }
      }
    }
    return c
  }

  static var fileName: String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyyMMdd_HHmm"
    return "閱多備份_\(f.string(from: Date())).zip"
  }

  static func replaceRules() -> [[String: Any]] { withBase { ($0["replaceRules"] as? [Any])?.compactMap { $0 as? [String: Any] } ?? [] } }
}

/// 淨化規則（從備份帶過來的），格式同 Legado
enum ReplaceRules {
  private struct Rule {
    let pattern: String, replacement: String, scopes: [String]
    let title: Bool, content: Bool
    let re: NSRegularExpression?
    let regex: Bool

    func applies(_ b: Book) -> Bool {
      scopes.isEmpty || scopes.contains { $0 == b.name || $0 == b.origin || ($0.contains("://") && b.origin.hasPrefix($0)) }
    }
    func apply(_ s: String) -> String {
      if !regex { return s.replacingOccurrences(of: pattern, with: replacement) }
      guard let re else { return s }
      let r = replacement
      return s.replacing(re) { g in r.replacing("\\$(\\d+)") { d in Int(d[1] ?? "").flatMap { $0 < g.count ? g[$0] ?? "" : nil } ?? d[0] ?? "" } }
    }
  }
  private static let rules = Locked<[Rule]?>(nil)

  static func reload() { rules.with { $0 = nil } }

  private static func active(_ b: Book) -> [Rule] {
    let all = rules.with { r -> [Rule] in
      if let r { return r }
      func flag(_ v: Any?, _ d: Bool) -> Bool { v == nil || v is NSNull ? d : ["1", "true"].contains(JSON.text(v)) }
      let l = Backup.replaceRules().filter { flag($0["isEnabled"], true) && !JSON.text($0["pattern"]).isEmpty }
        .sorted { (($0["order"] ?? $0["serialNumber"]) as? NSNumber)?.intValue ?? 0 < (($1["order"] ?? $1["serialNumber"]) as? NSNumber)?.intValue ?? 0 }
        .map { m -> Rule in
          let p = JSON.text(m["pattern"]), rx = flag(m["isRegex"], false)
          return Rule(
            pattern: p, replacement: JSON.text(m["replacement"]),
            scopes: JSON.text(m["scope"]).splitting("[,;，；\\n]").map(\.trimmed).filter { !$0.isEmpty },
            title: flag(m["scopeTitle"], false), content: flag(m["scopeContent"], true), re: rx ? Rx.make(p, .anchorsMatchLines) : nil, regex: rx)
        }
      r = l
      return l
    }
    return all.filter { $0.applies(b) }
  }

  static func title(_ b: Book, _ t: String) -> String { active(b).filter(\.title).reduce(t) { $1.apply($0) } }

  static func content(_ b: Book, _ blocks: [Block]) -> [Block] {
    let rs = active(b).filter(\.content)
    if rs.isEmpty { return blocks }
    var out: [Block] = []
    var run: [String] = []
    func flush() {
      if run.isEmpty { return }
      out += ChapterStore.blocks(HTMLText.lines(rs.reduce(run.joined(separator: "\n")) { $1.apply($0) }))
      run = []
    }
    for x in blocks {
      if case .text(let t) = x { run.append(t) } else {
        flush()
        out.append(x)
      }
    }
    flush()
    return out
  }
}
