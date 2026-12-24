import Foundation

/// 與 Flutter 版共用伺服器上的 legado_flutter/ 資料夾與進度檔
struct WebDAV: Sendable {
  let url: String, user: String, pass: String

  init?(url: String, user: String, pass: String) {
    let u = url.trimmed
    if !u.matches("^https?://") { return nil }
    self.url = u.hasSuffix("/") ? u : u + "/"
    self.user = user
    self.pass = pass
  }
  static var saved: WebDAV? { WebDAV(url: Backup.setting("webdavUrl"), user: Backup.setting("webdavUser"), pass: Backup.setting("webdavPass")) }

  static let dir = "legado_flutter/"
  /// 試驗版自己的備份檔；不蓋掉正式版的 backup.zip
  static let mine = dir + "backup_swift.zip"

  @discardableResult
  private func send(_ m: String, _ path: String, _ d: Data? = nil, type: String? = nil, depth: String? = nil) async throws -> (Data, Int) {
    var h = ["Authorization": "Basic " + Data("\(user):\(pass)".utf8).base64EncodedString(), "User-Agent": "legado_flutter"]
    if let type { h["Content-Type"] = type }
    if let depth { h["Depth"] = depth }
    let r = try await HTTP.data(URLText.encodeFull(url + path), method: m, bytes: d, headers: h)
    if r.1 == 401 { throw AppError("帳號或密碼錯誤") }
    return (r.0, r.1)
  }

  func check() async throws {
    let c = try await send("PROPFIND", "", depth: "0").1
    if c >= 400 { throw AppError("連線失敗：HTTP \(c)") }
    try await mkdirs()
  }

  private func mkdirs() async throws {
    for d in [Self.dir, Self.dir + "progress/"] {
      let c = try await send("MKCOL", d).1
      // 405＝已經存在
      if c >= 400, c != 405 { throw AppError("建立資料夾失敗：HTTP \(c)") }
    }
  }

  private func get(_ p: String) async throws -> Data? {
    let (d, c) = try await send("GET", p)
    if c == 404 { return nil }
    if c >= 400 { throw AppError("下載失敗：HTTP \(c)") }
    return d
  }

  func put(_ p: String, _ d: Data, _ type: String) async throws {
    let c = try await send("PUT", p, d, type: type).1
    if c >= 400 { throw AppError("上傳失敗：HTTP \(c)") }
  }

  /// 大檔案傳完後伺服器要時間處理，等久一點
  private static var session: URLSession {
    let c = HTTP.session.configuration
    c.timeoutIntervalForRequest = 300
    return URLSession(configuration: c)
  }
  /// 備份可能很大，直接從檔案上傳、下載到檔案
  private func request(_ m: String, _ p: String) throws -> URLRequest {
    guard let u = URL(string: URLText.encodeFull(url + p)) else { throw AppError("伺服器網址不對") }
    var r = URLRequest(url: u, timeoutInterval: 300)
    r.httpMethod = m
    r.setValue("Basic " + Data("\(user):\(pass)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
    r.setValue("legado_flutter", forHTTPHeaderField: "User-Agent")
    return r
  }
  func backup(_ f: URL) async throws {
    try await mkdirs()
    var r = try request("PUT", Self.mine)
    r.setValue("application/zip", forHTTPHeaderField: "Content-Type")
    let c = (try await Self.session.upload(for: r, fromFile: f).1 as? HTTPURLResponse)?.statusCode ?? 0
    if c == 413 || c == 507 { throw AppError("伺服器放不下這麼大的備份，可以先關掉「匯入的檔案」再試（HTTP \(c)）") }
    if c >= 400 { throw AppError("上傳失敗：HTTP \(c)") }
  }
  func download() async throws -> URL {
    let (f, r) = try await Self.session.download(for: try request("GET", Self.mine))
    let c = (r as? HTTPURLResponse)?.statusCode ?? 0
    if c >= 400 {
      try? FileManager.default.removeItem(at: f)
      throw AppError(c == 404 ? "雲端還沒有新版的備份" : c == 401 ? "帳號或密碼錯誤" : "下載失敗：HTTP \(c)")
    }
    let to = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".zip")
    try FileManager.default.moveItem(at: f, to: to)
    return to
  }

  /// 舊版（Flutter）的備份
  func restoreOld() async throws -> Data {
    if let d = try await get(Self.dir + "backup.zip") { return d }
    if let d = try await get(Self.dir + "backup.json") { return d }
    throw AppError("雲端還沒有備份")
  }

  private static func path(_ b: Book) -> String { dir + "progress/" + "\(b.name)|\(b.author)".md5 + ".json" }

  func push(_ b: Book) async throws {
    let j: [String: Any] = [
      "name": b.name, "author": b.author, "durChapterIndex": b.durChapterIndex, "durChapterTitle": b.durChapterTitle, "durChapterPos": b.durChapterPos,
      "time": Int(b.lastReadTime),
    ]
    try await put(Self.path(b), Data(JSON.string(j).utf8), "application/json; charset=utf-8")
  }

  /// 雲端比較新才回傳更新後的書
  func pull(_ b: Book) async throws -> Book? {
    guard let d = try await get(Self.path(b)), let m = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
    let t = (m["time"] as? NSNumber)?.doubleValue ?? 0
    if t <= b.lastReadTime { return nil }
    var n = b
    n.durChapterIndex = (m["durChapterIndex"] as? NSNumber)?.intValue ?? b.durChapterIndex
    n.durChapterTitle = m["durChapterTitle"].map { JSON.text($0) } ?? b.durChapterTitle
    n.durChapterPos = (m["durChapterPos"] as? NSNumber)?.intValue ?? 0
    n.lastReadTime = t
    return n
  }
}
