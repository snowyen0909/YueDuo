import Foundation

struct StrResponse: Sendable {
  var url: String
  var body: String
  var code = 200
  var headers: [String: String] = [:]
}

/// 需要 App 介面配合的動作。Core 不碰 UI，由 App 設定。
struct HostHooks: @unchecked Sendable {
  var toast: (String) -> Void = { _ in }
  var openBrowser: (_ url: String, _ title: String, _ html: String?) -> Void = { _, _, _ in }
  /// 開瀏覽器等使用者完成，回傳頁面 HTML；取消回傳 nil
  var browserAwait: (_ url: String, _ title: String, _ html: String?) async -> String? = { _, _, _ in nil }
  var verificationCode: (_ image: String) async -> String? = { _ in nil }
  var webView: (_ html: String?, _ url: String, _ headers: [String: String], _ webJs: String?, _ sourceRegex: String?) async -> String? = { _, _, _, _, _ in nil }
  var refreshExplore: (_ source: String) -> Void = { _ in }
  var searchBook: (_ key: String) -> Void = { _ in }
  var inShelf: (_ bookUrl: String) -> Bool = { _ in false }
  /// 開網頁讓使用者自己通過真人驗證；通過回傳 true
  var solveChallenge: (_ url: String, _ userAgent: String) async -> Bool = { _, _ in false }
}
var host = HostHooks()

enum HTTP {
  static let userAgent =
    "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

  /// Cookie 與重新導向自己處理（書源常要讀中途的 Set-Cookie）
  static var session: URLSession = make(protocols: [])

  static func make(protocols: [AnyClass]) -> URLSession {
    let c = URLSessionConfiguration.default
    c.httpShouldSetCookies = false
    c.httpCookieStorage = nil
    c.httpCookieAcceptPolicy = .never
    c.requestCachePolicy = .reloadIgnoringLocalCacheData
    c.httpMaximumConnectionsPerHost = 8
    c.timeoutIntervalForRequest = 20
    if !protocols.isEmpty { c.protocolClasses = protocols }
    return URLSession(configuration: c)
  }

  /// 下載到幾成；網站沒給大小時不會叫
  @TaskLocal static var progress: (@Sendable (Double) -> Void)?

  final class NoRedirect: NSObject, URLSessionTaskDelegate {
    private let tell: (@Sendable (Double) -> Void)?
    private var watch: NSKeyValueObservation?
    init(_ f: (@Sendable (Double) -> Void)? = nil) { tell = f }
    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
      guard let tell else { return }
      watch = task.progress.observe(\.fractionCompleted) { [weak task] p, _ in
        if let n = task?.countOfBytesExpectedToReceive, n > 0 { tell(p.fractionCompleted) }
      }
    }
    func urlSession(
      _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
      completionHandler: @escaping (URLRequest?) -> Void
    ) { completionHandler(nil) }
  }
  private static let noRedirect = NoRedirect()

  static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
    func port(_ u: URL) -> Int { u.port ?? (u.scheme?.lowercased() == "https" ? 443 : 80) }
    return a.host != nil && a.host?.lowercased() == b.host?.lowercased() &&
      a.scheme?.lowercased() == b.scheme?.lowercased() && port(a) == port(b)
  }

  static func data(_ url: String, method: String = "GET", body: String? = nil, bytes: Data? = nil, headers: [String: String] = [:], timeout: Double = 20) async throws
    -> (Data, Int, [String: String], String)
  {
    guard var u = URL(string: url) else { throw AppError("網址格式不對：\(url.prefix(120))") }
    var m = method
    var b = body
    var headers = headers
    for _ in 0..<10 {
      let explicit = headers.first { $0.key.lowercased() == "cookie" }?.value ?? ""
      var r = URLRequest(url: u)
      r.httpMethod = m
      r.timeoutInterval = timeout
      for (k, v) in headers where k.lowercased() != "cookie" { r.setValue(v, forHTTPHeaderField: k) }
      let cookie = CookieStore.merge(CookieStore.shared.get(u.absoluteString), explicit)
      if !cookie.isEmpty { r.setValue(cookie, forHTTPHeaderField: "Cookie") }
      if let b, m != "GET" {
        let t = b.trimmed
        if r.value(forHTTPHeaderField: "Content-Type") == nil {
          r.setValue(t.hasPrefix("{") || t.hasPrefix("[") ? "application/json" : "application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }
        r.httpBody = Data(b.utf8)
      }
      if let bytes, m == method { r.httpBody = bytes }
      let (d, resp) = try await session.data(for: r, delegate: progress.map { NoRedirect($0) } ?? noRedirect)
      guard let h = resp as? HTTPURLResponse else { throw AppError("沒有收到 HTTP 回應") }
      var hs: [String: String] = [:]
      for (k, v) in h.allHeaderFields { hs["\(k)".lowercased()] = "\(v)" }
      CookieStore.shared.saveResponse(u.absoluteString, hs["set-cookie"])
      if [301, 302, 303, 307, 308].contains(h.statusCode), let loc = hs["location"] {
        guard let next = URL(string: URLText.absolute(u.absoluteString, URLText.encodeFull(loc))) else { throw AppError("重新導向網址不對") }
        if !sameOrigin(u, next) {
          headers = headers.filter { !["authorization", "proxy-authorization", "cookie"].contains($0.key.lowercased()) }
        }
        u = next
        if h.statusCode <= 303, m != "GET", m != "HEAD" {
          m = "GET"
          b = nil
        }
        continue
      }
      return (d, h.statusCode, hs, u.absoluteString)
    }
    throw AppError("重新導向次數過多")
  }
}

enum URLText {
  private static let full = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~;,/?:@&=+$!*'()#".utf8)
  private static let unreserved = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~".utf8)
  private static let digits = Array("0123456789ABCDEF".utf8)

  /// 百分比編碼；已經是 %XX 的保留
  private static func encode(_ s: String, _ keep: Set<UInt8>, _ charset: String?) -> String {
    let b = [UInt8](Charset.encode(s, charset))
    func isHex(_ c: UInt8) -> Bool { (48...57).contains(c) || (65...70).contains(c) || (97...102).contains(c) }
    var out: [UInt8] = []
    out.reserveCapacity(b.count + 16)
    let ascii = Charset.encoding(charset) == .utf8
    var i = 0
    while i < b.count {
      let c = b[i]
      // GBK／Big5 的第二個位元組可能落在 ASCII 範圍，要跟前一個一起編碼
      if !ascii, c >= 0x80, i + 1 < b.count {
        for x in [c, b[i + 1]] { out += [37, digits[Int(x >> 4)], digits[Int(x & 15)]] }
        i += 2
        continue
      }
      if keep.contains(c) || (c == 37 && i + 2 < b.count && isHex(b[i + 1]) && isHex(b[i + 2])) {
        out.append(c)
      } else {
        out += [37, digits[Int(c >> 4)], digits[Int(c & 15)]]
      }
      i += 1
    }
    return String(decoding: out, as: UTF8.self)
  }

  static func encodeFull(_ s: String) -> String { encode(s, full, nil) }
  static func encodeComponent(_ s: String, _ charset: String? = nil) -> String { encode(s, unreserved, charset) }

  static func encodeForm(_ q: String, _ charset: String?) -> String {
    q.components(separatedBy: "&").map { kv in
      guard let i = kv.firstIndex(of: "=") else { return encodeComponent(kv, charset) }
      return encodeComponent(String(kv[..<i]), charset) + "=" + encodeComponent(String(kv[kv.index(after: i)...]), charset)
    }.joined(separator: "&")
  }

  static func encodeQuery(_ url: String, _ charset: String?) -> String {
    guard let q = url.firstIndex(of: "?") else { return encodeFull(url) }
    let after = url[url.index(after: q)...]
    let hash = after.firstIndex(of: "#")
    let query = String(hash.map { after[..<$0] } ?? after)
    let rest = hash.map { encodeFull(String(after[$0...])) } ?? ""
    return encodeFull(String(url[..<q])) + "?" + encodeForm(query, charset) + rest
  }

  static func decode(_ s: String) -> String { s.removingPercentEncoding ?? s }

  /// 相對網址 → 絕對網址；保留 Legado 的 `,{...}` 選項
  static func absolute(_ base: String, _ raw: String) -> String {
    var url = raw.trimmed
    if url.isEmpty || url.hasPrefix("<") || url.lowercased().hasPrefix("data:") || url.lowercased().hasPrefix("javascript:") { return url }
    var suffix = ""
    if let r = Rx.make(",\\s*\\{[\\s\\S]*\\}$")?.firstMatch(in: url, range: url.fullRange)?.range {
      suffix = url.ns.substring(from: r.location)
      url = url.ns.substring(to: r.location).trimmed
    }
    if url.matches("^[a-zA-Z][\\w+.-]*://") || !base.matches("^[a-zA-Z][\\w+.-]*://") { return url + suffix }
    guard let b = URL(string: encodeFull(base)), let u = URL(string: encodeFull(url), relativeTo: b) else { return url + suffix }
    return u.absoluteString + suffix
  }
}

/// 解析好的請求：處理 @js、{{key}}、{{page}}、<1,2>、以及網址後面的 `,{"method":…}`
struct AnalyzedURL: Sendable {
  var url = ""
  var method = "GET"
  var body: String?
  var charset: String?
  var headers: [String: String] = [:]
  var webView = false
  var webJs: String?

  init(_ rule: String, baseUrl: String = "", key: String = "", page: Int = 1, source: BookSource? = nil, script: ScriptWorker, vars: [String: Any] = [:], book: Book? = nil, chapter: BookChapter? = nil) {
    var s = rule.trimmed
    let head = vars.map { "var \($0.key)=\(JSON.string($0.value));" }.joined()
    let rule = book.map { b -> AnalyzeRule in
      let r = AnalyzeRule("", baseUrl: baseUrl, source: source, script: script)
      r.book = b
      r.chapter = chapter
      return r
    }
    func js(_ code: String, _ result: Any?) -> Any? {
      script.context(source).eval(head + code, result: result, baseUrl: baseUrl, rule: rule, key: key, page: page)
    }
    if let pieces = RulePiece.split(s) {
      var cur: Any? = ""
      for p in pieces { cur = p.isJs ? js(p.text, cur) : p.text }
      s = JSON.text(cur).trimmed
    }

    var overrides: [String: String] = [:]
    if !s.hasPrefix("data:") {
      s = s.replacing("<([^<>]*,[^<>]*)>") { g in
        let items = (g[1] ?? "").components(separatedBy: ",")
        return items[min(max(page - 1, 0), items.count - 1)].trimmed
      }
      s = s.replacingOccurrences(of: "searchKey", with: key)
      s = s.replacing("searchPage([-+]\\d+)?") { "\(page + (Int($0[1]?.replacingOccurrences(of: "+", with: "") ?? "") ?? 0))" }
    }
    s = s.replacing("\\{\\{([\\s\\S]*?)\\}\\}") { g in
      let e = (g[1] ?? "").trimmed
      if e == "key" { return key }
      if e == "page" { return "\(page)" }
      return JSON.text(js(e, nil))
    }

    if let (head, optText) = Self.splitOptions(s), let opt = JSON.lenient(optText) as? [String: Any] {
      s = head
      if let m = opt["method"] { method = JSON.text(m).uppercased() }
      if let b = opt["body"], !(b is NSNull) { body = JSON.text(b) }
      if let c = opt["charset"], !(c is NSNull) { charset = JSON.text(c) }
      let h = (opt["headers"] as? [String: Any]) ?? (opt["headers"] as? String).flatMap { JSON.lenient($0) as? [String: Any] }
      overrides = h?.mapValues { JSON.text($0) } ?? [:]
      if let c = filled(opt["js"]), let u = filled(js(c, s)) { s = u }
      let wv = JSON.text(opt["webView"]).trimmed.lowercased()
      webView = !wv.isEmpty && wv != "false"
      let wj = JSON.text(opt["webJs"]).trimmed
      webJs = wj.isEmpty ? nil : wj
    }
    let full = URLText.absolute(baseUrl, s.trimmed)
    url = full.hasPrefix("data:") ? full : URLText.encodeQuery(full, charset)
    // 預設 → 書源 → 登入 → 本次請求。HTTP 欄位名稱不分大小寫。
    headers = ["User-Agent": HTTP.userAgent]
    if let source {
      let h = source.str("header").trimmed
      let dynamicHeader = h.lowercased().hasPrefix("@js:") || h.lowercased().hasPrefix("<js>")
      let same = URL(string: source.url).flatMap { origin in URL(string: url).map { HTTP.sameOrigin(origin, $0) } } ?? false
      if dynamicHeader, let piece = RulePiece.split(h)?.first, piece.isJs {
        if !url.hasPrefix("data:") {
          let values = script.context(source).header(piece.text, base: baseUrl, rule: rule, key: key, page: page)
          mergeHeaders(values, allowLogin: same)
        }
      } else { mergeHeaders(source.headers) }
      if let l = KvStore.shared.get("loginHeader_\(source.url)"), let m = JSON.parse(l) as? [String: Any] {
        mergeHeaders(m.mapValues { JSON.text($0) }, allowLogin: !dynamicHeader || same)
      }
    }
    mergeHeaders(overrides)
    if let b = body, !b.trimmed.hasPrefix("{"), !b.trimmed.hasPrefix("[") { body = URLText.encodeForm(b, charset) }
  }

  private mutating func mergeHeaders(_ fields: [String: String], allowLogin: Bool = true) {
    for (k, v) in fields {
      let name = k.lowercased()
      if !allowLogin && ["authorization", "proxy-authorization", "cookie"].contains(name) { continue }
      guard !name.isEmpty, !k.contains(where: { $0.isNewline }), !v.contains(where: { $0.isNewline }) else { continue }
      if let old = headers.keys.first(where: { $0.lowercased() == name }) { headers[old] = nil }
      headers[k] = v
    }
  }

  /// 網址本身可能有逗號（data:;base64,…），所以取第一個能解析成物件的 `,{`
  static func splitOptions(_ s: String) -> (String, String)? {
    guard s.hasSuffix("}") || s.lowercased().hasSuffix("%7d"), let r = Rx.make(",\\s*(?:\\{|%7[bB])") else { return nil }
    for m in r.matches(in: s, range: s.fullRange) {
      var rest = s.ns.substring(from: m.range.location + 1).trimmed
      if rest.lowercased().hasPrefix("%7b") { rest = URLText.decode(rest) }
      if rest.hasSuffix("}"), JSON.lenient(rest) is [String: Any] { return (s.ns.substring(to: m.range.location).trimmed, rest) }
    }
    return nil
  }

  func send(throwOnError: Bool = true, sourceRegex: String? = nil) async throws -> StrResponse {
    // data: 網址不連網，位元組轉成十六進位交給規則（與 Legado 相同）
    if url.hasPrefix("data:") {
      if let g = url.groups("^data:[^,]*?;base64,([^,]*)") { return StrResponse(url: url, body: Data(looseBase64: g[1] ?? "").hex) }
      let i = url.firstIndex(of: ",")
      return StrResponse(url: url, body: i.map { URLText.decode(String(url[url.index(after: $0)...])) } ?? "")
    }
    if webView, let html = await host.webView(nil, url, headers, webJs, sourceRegex) { return StrResponse(url: url, body: html) }
    let (d, code, hs, finalUrl) = try await HTTP.data(url, method: method, body: body, headers: headers)
    if code >= 400, throwOnError {
      if AidokuRuntime.isChallenge(code, hs, d) {
        // 驗證是整站的，開首頁就好（搜尋頁多半要 POST）
        throw SiteCheck(url: finalUrl.groups("^https?://[^/?#]+")?[0].map { $0 + "/" } ?? finalUrl, userAgent: headers.first { $0.key.lowercased() == "user-agent" }?.value ?? HTTP.userAgent)
      }
      throw AppError("HTTP \(code)  \(finalUrl.prefix(160))")
    }
    let cs =
      charset ?? hs["content-type"]?.groups("charset=([\\w-]+)", .caseInsensitive)?[1]
      ?? String(decoding: d.prefix(2048), as: UTF8.self).groups("<meta[^>]+charset=[\"']?([\\w-]+)", .caseInsensitive)?[1]
    return StrResponse(url: finalUrl, body: Charset.decode(d, cs), code: code, headers: hs)
  }

  /// 給 JS 的 java.ajax 用：擋住目前這條腳本執行緒直到拿到結果。只能在 ScriptWorker 的執行緒上呼叫。
  func sendSync() -> StrResponse {
    blocking { do { return try await send(throwOnError: false) } catch {
      Log.add("ajax 失敗 \(url.prefix(160))：\(error.localizedDescription)")
      return StrResponse(url: url, body: "", code: 0)
    } }
  }
}

/// 在專用執行緒上等一段非同步工作做完
func blocking<T>(_ f: @escaping () async -> T) -> T {
  let sem = DispatchSemaphore(value: 0)
  let box = Locked<T?>(nil)
  Task.detached(priority: .userInitiated) {
    let v = await f()
    box.with { $0 = v }
    sem.signal()
  }
  sem.wait()
  return box.with { $0! }
}
