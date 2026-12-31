import CommonCrypto
import Foundation
import Security

/// 用 ChatGPT 帳號登入（OpenAI 的 Sign in with ChatGPT，開源工具適用的流程），請求算在使用者自己的方案裡。
/// 憑證只放鑰匙圈，不進設定、備份和日誌。
enum ChatGPT {
  /// 測試時換成假伺服器
  static var auth = "https://auth.openai.com", api = "https://api.openai.com/v1"
  static let issuer = "https://auth.openai.com", resource = "https://api.openai.com/v1"
  static let scope = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
  static let path = "/auth/callback", providerId = "_chatgpt"

  struct Account: Codable, Equatable, Sendable {
    var email = "", subject = "", client = "", idToken = "", access = "", refresh = "", expires = 0.0
  }
  /// 第一次登入時 OpenAI 發給這支手機的編號，之後都用同一個
  struct Device: Codable, Equatable, Sendable { var client = "", host = UUID().uuidString }

  // MARK: 鑰匙圈

  private static func query(_ k: String) -> [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrService: "com.yueduo.reader.chatgpt", kSecAttrAccount: k] }
  private static func read<T: Decodable>(_ k: String) -> T? {
    var q = query(k), r: CFTypeRef?
    q[kSecReturnData] = true
    guard SecItemCopyMatching(q as CFDictionary, &r) == errSecSuccess, let d = r as? Data else { return nil }
    return try? JSONDecoder().decode(T.self, from: d)
  }
  private static func write<T: Encodable>(_ k: String, _ v: T?) throws {
    SecItemDelete(query(k) as CFDictionary)
    guard let v else { return }
    var q = query(k)
    q[kSecValueData] = try JSONEncoder().encode(v)
    q[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    let s = SecItemAdd(q as CFDictionary, nil)
    if s != errSecSuccess { throw AppError("這支手機存不了登入資訊（鑰匙圈 \(s)）") }
  }
  private static let cache = Locked<Account??>(nil)
  static var account: Account? {
    cache.with { c in
      if let c { return c }
      let a: Account? = read("account")
      c = .some(a)
      return a
    }
  }
  static func save(_ a: Account?) throws {
    try write("account", a)
    cache.with { $0 = .some(a) }
  }
  static var device: Device {
    get { read("device") ?? Device() }
  }
  static func save(_ d: Device) throws { try write("device", d) }

  // MARK: 登入

  static func base64url(_ d: Data) -> String { d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
  private static func random() -> String {
    var b = [UInt8](repeating: 0, count: 32)
    _ = SecRandomCopyBytes(kSecRandomDefault, b.count, &b)
    return base64url(Data(b))
  }
  static func challenge(_ v: String) -> String {
    let d = Data(v.utf8)
    var h = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
    d.withUnsafeBytes { _ = CC_SHA256($0.baseAddress, CC_LONG(d.count), &h) }
    return base64url(Data(h))
  }
  struct Attempt: Sendable {
    var state = random(), nonce = random(), verifier = random(), redirect: String, device: Device
    init(port: UInt16, device: Device) {
      redirect = "http://127.0.0.1:\(port)\(path)"
      self.device = device
    }
    var url: URL {
      var c = URLComponents(string: auth + "/api/accounts/authorize")!
      var q = [("client_id", device.client.isEmpty ? "dynamic_agent_client" : device.client), ("ext_agent_host_id", device.host), ("response_type", "code"), ("redirect_uri", redirect), ("scope", scope), ("resource", resource),
               ("state", state), ("nonce", nonce), ("code_challenge_method", "S256"), ("code_challenge", challenge(verifier))]
      if device.client.isEmpty { q.append(("agent_name_hint", "YueDuo")) }
      c.queryItems = q.map { URLQueryItem(name: $0.0, value: $0.1) }
      return c.url!
    }
    /// 瀏覽器帶回來的網址 → 授權碼和這支手機的編號
    func accept(_ target: String) throws -> (code: String, client: String) {
      let q = URLComponents(string: target)?.queryItems ?? []
      func v(_ k: String) -> String { q.first { $0.name == k }?.value ?? "" }
      if v("state") != state { throw AppError("登入回傳的資料對不上，請重新登入") }
      if !v("error").isEmpty { throw AppError(v("error") == "access_denied" ? "已取消授權" : "登入失敗：\(v("error"))") }
      let c = v("client_id")
      if !device.client.isEmpty, !c.isEmpty, c != device.client { throw AppError("登入回傳的資料對不上，請重新登入") }
      let id = c.isEmpty ? device.client : c
      if v("code").isEmpty || id.isEmpty || id == "dynamic_agent_client" { throw AppError("登入沒有完成，請再試一次") }
      return (v("code"), id)
    }
  }

  private static let session: URLSession = {
    let c = URLSessionConfiguration.ephemeral
    c.timeoutIntervalForRequest = 120
    return URLSession(configuration: c)
  }()
  private static func form(_ url: String, _ m: [String: String]) async throws -> (Int, [String: Any]) {
    guard let u = URL(string: url) else { throw AppError("網址不對") }
    var r = URLRequest(url: u, timeoutInterval: 30), c = URLComponents()
    r.httpMethod = "POST"
    r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    c.queryItems = m.map { URLQueryItem(name: $0.key, value: $0.value) }
    // 加號在表單裡是空白
    r.httpBody = Data((c.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
    let (d, x) = try await session.data(for: r)
    return ((x as? HTTPURLResponse)?.statusCode ?? 0, JSON.parse(String(decoding: d, as: UTF8.self)) as? [String: Any] ?? [:])
  }
  /// 憑證是直接從 OpenAI 的伺服器拿到的，核對內容是不是給這次登入的
  static func claims(_ jwt: String, client: String, nonce: String?, now: Date = Date()) throws -> (subject: String, email: String) {
    let p = jwt.components(separatedBy: ".")
    var b = p.count == 3 ? p[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/") : ""
    while b.count % 4 != 0 { b += "=" }
    guard let d = Data(base64Encoded: b), let m = JSON.parse(String(decoding: d, as: UTF8.self)) as? [String: Any] else { throw AppError("登入憑證看不懂") }
    let aud = (m["aud"] as? [Any])?.map { JSON.text($0) } ?? [JSON.text(m["aud"])]
    guard JSON.text(m["iss"]) == issuer, aud.contains(client), (m["exp"] as? NSNumber)?.doubleValue ?? 0 > now.timeIntervalSince1970 - 60, nonce == nil || JSON.text(m["nonce"]) == nonce, !JSON.text(m["sub"]).isEmpty else { throw AppError("登入憑證對不上，請重新登入") }
    return (JSON.text(m["sub"]), JSON.text(m["email"]))
  }
  static func finish(_ a: Attempt, _ target: String) async throws {
    let (code, client) = try a.accept(target)
    let (s, m) = try await form(auth + "/api/accounts/oauth/token", ["grant_type": "authorization_code", "client_id": client, "code": code, "code_verifier": a.verifier, "redirect_uri": a.redirect, "resource": resource])
    if s != 200 { throw AppError("登入失敗（HTTP \(s)）\(JSON.text(m["error"]))") }
    // 編號先留著，下次登入才不會又註冊一個
    try save(Device(client: client, host: a.device.host))
    if !JSON.text(m["scope"]).components(separatedBy: " ").contains("chatgpt.tokens.use.direct") { throw AppError("沒有允許使用 ChatGPT 方案的額度，請重新登入並同意") }
    let c = try claims(JSON.text(m["id_token"]), client: client, nonce: a.nonce)
    try save(Account(email: c.email, subject: c.subject, client: client, idToken: JSON.text(m["id_token"]), access: JSON.text(m["access_token"]), refresh: JSON.text(m["refresh_token"]), expires: Date().timeIntervalSince1970 + ((m["expires_in"] as? NSNumber)?.doubleValue ?? 3600)))
  }
  /// 回傳 OpenAI 那邊有沒有確認登出
  static func signOut() async -> Bool {
    guard let a = account else { return true }
    try? save(nil as Account?)
    guard let u = URL(string: auth + "/.well-known/openid-configuration"), let (d, _) = try? await session.data(from: u), let m = JSON.parse(String(decoding: d, as: UTF8.self)) as? [String: Any], let end = filled(m["revocation_endpoint"]), end.hasPrefix(auth) else { return false }
    return (try? await form(end, ["token": a.refresh, "token_type_hint": "refresh_token", "client_id": a.client]))?.0 == 200
  }

  // MARK: 憑證

  /// 換新憑證會讓舊的失效，同時只能有一個在換
  private actor Renewer {
    var job: Task<String, Error>?
    func token(force: Bool) async throws -> String {
      if let job { return try await job.value }
      guard let a = account else { throw AppError("還沒登入 ChatGPT") }
      if !force, a.expires > Date().timeIntervalSince1970 + 90 { return a.access }
      let t = Task { try await renew(a) }
      job = t
      defer { job = nil }
      return try await t.value
    }
  }
  private static let renewer = Renewer()
  private static func renew(_ old: Account) async throws -> String {
    let (s, m) = try await form(auth + "/api/accounts/oauth/token", ["grant_type": "refresh_token", "client_id": old.client, "refresh_token": old.refresh, "resource": resource])
    if s != 200 {
      let e = (m["error"] as? [String: Any]).map { JSON.text($0["code"]) } ?? JSON.text(m["error"])
      if ["invalid_grant", "refresh_token_invalidated", "refresh_token_reused", "refresh_token_expired"].contains(e) {
        try? save(nil as Account?)
        throw AppError("ChatGPT 登入過期了，請重新登入")
      }
      throw AppError("ChatGPT 暫時連不上（HTTP \(s)），等一下再試")
    }
    var a = old
    a.access = JSON.text(m["access_token"])
    if let r = filled(m["refresh_token"]) { a.refresh = r }
    if let i = filled(m["id_token"]) { a.idToken = i }
    a.expires = Date().timeIntervalSince1970 + ((m["expires_in"] as? NSNumber)?.doubleValue ?? 3600)
    try save(a)
    return a.access
  }

  // MARK: 使用

  struct Model: Identifiable, Equatable, Sendable { var id: String, name: String }
  static func models(_ s: String) -> [Model] {
    let m = JSON.parse(s) as? [String: Any]
    return (m?["models"] as? [[String: Any]] ?? []).filter { JSON.text($0["visibility"]) == "list" }.compactMap { x in filled(x["slug"]).map { Model(id: $0, name: filled(x["display_name"]) ?? $0) } }
  }
  static var model: String { Prefs.shared.string("chatgptModel") }
  static var label: String { filled(Prefs.shared.string("chatgptModelName")) ?? model }
  static func use(_ m: Model?) { Prefs.shared.merge(["chatgptModel": m?.id ?? "", "chatgptModelName": m?.name ?? ""]) }
  static func models() async throws -> [Model] {
    let t = try await call("/models", nil)
    let l = models(t)
    if l.isEmpty { throw AppError("這個 ChatGPT 帳號沒有可以用的模型") }
    return l
  }

  static func body(_ model: String, _ system: String, _ turns: [(user: Bool, text: String)]) -> String {
    let input = turns.map { t -> [String: Any] in ["role": t.user ? "user" : "assistant", "content": [["type": t.user ? "input_text" : "output_text", "text": t.text]]] }
    return JSON.string(["model": model, "instructions": system, "input": input, "store": false, "stream": true] as [String: Any])
  }
  static func trouble(_ code: String, _ status: Int, _ message: String = "") -> AppError {
    switch code {
    case "subscription_sharing_usage_limit_exceeded": return AppError("ChatGPT 方案的額度用完了，可以到 ChatGPT 設定的用量頁查看")
    case "subscription_sharing_user_not_eligible": return AppError("這個 ChatGPT 帳號不能在其他 App 使用方案額度")
    case "subscription_sharing_invalid_user": return AppError("ChatGPT 登入失效了，請重新登入")
    case "subscription_sharing_user_unavailable", "subscription_sharing_usage_unavailable": return AppError("ChatGPT 暫時沒辦法用，等一下再試")
    default: return AppError(status == 403 ? "ChatGPT 不允許這次使用，可能是地區或帳號限制" : "ChatGPT 出錯（\(status)）\(code) \(message.prefix(100))")
    }
  }
  private static func code(_ s: String) -> (String, String) {
    let m = JSON.parse(s) as? [String: Any], e = m?["error"] as? [String: Any]
    return (JSON.text(e?["code"]), JSON.text(e?["message"]))
  }
  /// 收串流回來的文字；要看到 completed 才算成功
  struct Reader {
    var text = "", done = false
    mutating func line(_ l: String) throws {
      guard l.hasPrefix("data:"), let m = JSON.parse(String(l.dropFirst(5)).trimmed) as? [String: Any] else { return }
      switch JSON.text(m["type"]) {
      case "response.output_text.delta": text += JSON.text(m["delta"])
      case "response.completed": done = true
      case "response.failed", "error":
        let e = (m["response"] as? [String: Any])?["error"] as? [String: Any] ?? m["error"] as? [String: Any] ?? m
        throw trouble(JSON.text(e["code"]), 200, JSON.text(e["message"]))
      case "response.incomplete": throw AppError("ChatGPT 沒有寫完，再試一次")
      default: break
      }
    }
  }
  private static func call(_ p: String, _ body: String?) async throws -> String {
    guard let u = URL(string: api + p) else { throw AppError("網址不對") }
    for n in 0..<2 {
      var r = URLRequest(url: u, timeoutInterval: 120)
      r.setValue("Bearer \(try await renewer.token(force: n > 0))", forHTTPHeaderField: "Authorization")
      if let body {
        r.httpMethod = "POST"
        r.httpBody = Data(body.utf8)
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
      }
      let (s, x) = try await session.bytes(for: r), status = (x as? HTTPURLResponse)?.statusCode ?? 0
      if status == 401, n == 0 { continue }
      if status >= 400 || body == nil {
        var d = Data()
        for try await b in s { d.append(b) }
        let t = String(decoding: d, as: UTF8.self)
        if status < 400 { return t }
        let (c, m) = code(t)
        if status == 401 { try? save(nil as Account?) }
        throw trouble(status == 401 && c.isEmpty ? "subscription_sharing_invalid_user" : c, status, m)
      }
      var o = Reader()
      for try await l in s.lines { try o.line(l) }
      if !o.done { throw AppError("ChatGPT 的回答中斷了，再試一次") }
      return o.text
    }
    throw AppError("ChatGPT 登入失效了，請重新登入")
  }
  static func send(_ system: String, _ turns: [(user: Bool, text: String)]) async throws -> String {
    var m = model
    if m.isEmpty {
      let first = try await models()[0]
      use(first)
      m = first.id
    }
    return try await call("/responses", body(m, system, turns))
  }
}
