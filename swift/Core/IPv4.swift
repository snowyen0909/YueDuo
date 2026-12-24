import Foundation
import Network

/// 邊收邊拆的 HTTP/1.1 回應
struct HTTPReply {
  private(set) var code = 0
  private(set) var headers: [String: String] = [:]
  private(set) var ready = false, done = false
  private var buf = Data()
  private var left: Int?
  private var chunked = false
  var total: Int? { chunked ? nil : Int(headers["content-length"] ?? "") }

  /// 餵進新收到的資料，回傳這次拆出來的內容
  mutating func feed(_ d: Data) throws -> Data {
    buf.append(d)
    if !ready {
      guard let r = buf.range(of: Data("\r\n\r\n".utf8)) else {
        if buf.count > 65536 { throw AppError("回應標頭太長") }
        return Data()
      }
      let l = String(decoding: buf[..<r.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
      buf = Data(buf[r.upperBound...])
      guard let c = l[0].groups("^HTTP/[\\d.]+ (\\d{3})")?[1].flatMap(Int.init) else { throw AppError("不是 HTTP 回應") }
      code = c
      for x in l.dropFirst() { if let i = x.firstIndex(of: ":") { headers[String(x[..<i]).lowercased()] = String(x[x.index(after: i)...]).trimmed } }
      ready = true
      chunked = headers["transfer-encoding"]?.lowercased().contains("chunked") == true
      left = chunked ? nil : headers["content-length"].flatMap(Int.init)
      if left == 0 { done = true }
    }
    if done { return Data() }
    if !chunked {
      var out = buf
      buf = Data()
      if let n = left {
        out = Data(out.prefix(n))
        left = n - out.count
        done = left == 0
      }
      return out
    }
    var out = Data()
    while true {
      if let n = left {
        // 每塊後面多一個換行
        guard buf.count >= n + 2 else { break }
        out.append(buf.prefix(n))
        buf = Data(buf.dropFirst(n + 2))
        left = nil
      }
      guard let r = buf.range(of: Data("\r\n".utf8)) else { break }
      let hex = String(decoding: buf[..<r.lowerBound], as: UTF8.self).components(separatedBy: ";")[0].trimmed
      guard let n = Int(hex, radix: 16) else { throw AppError("分塊格式不對") }
      buf = Data(buf[r.upperBound...])
      if n == 0 {
        done = true
        break
      }
      left = n
    }
    return out
  }
}

/// 只走 IPv4 的下載。有些音檔伺服器的 IPv6 節點沒有檔案，會回 404，而系統的連線不能指定走哪一種。
enum IPv4 {
  static func download(_ url: String, _ headers: [String: String], to file: URL, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> Int {
    var u = url
    for _ in 0..<6 {
      guard let x = URL(string: u) else { throw AppError("播放網址不對") }
      let r = try await once(x, headers, file, progress)
      if [301, 302, 303, 307, 308].contains(r.code), let l = r.headers["location"] {
        u = URLText.absolute(u, URLText.encodeFull(l))
        continue
      }
      return r.code
    }
    throw AppError("重新導向次數過多")
  }

  private static func once(_ u: URL, _ headers: [String: String], _ file: URL, _ progress: @escaping @Sendable (Double) -> Void) async throws -> HTTPReply {
    guard let host = u.host else { throw AppError("播放網址不對") }
    let tls = u.scheme == "https"
    let p = NWParameters(tls: tls ? NWProtocolTLS.Options() : nil, tcp: NWProtocolTCP.Options())
    (p.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
    let port = NWEndpoint.Port(rawValue: UInt16(u.port ?? (tls ? 443 : 80))) ?? 443
    let c = Conn(NWConnection(host: NWEndpoint.Host(host), port: port, using: p))
    defer { c.close() }
    try await c.start()

    let parts = URLComponents(url: u, resolvingAgainstBaseURL: false)
    var path = parts?.percentEncodedPath ?? ""
    if path.isEmpty { path = "/" }
    if let q = parts?.percentEncodedQuery { path += "?" + q }
    var req = "GET \(path) HTTP/1.1\r\nHost: \(host)\(u.port.map { ":\($0)" } ?? "")\r\nAccept: */*\r\nAccept-Encoding: identity\r\nConnection: close\r\n"
    for (k, v) in headers where !["host", "accept", "accept-encoding", "connection", "range", "content-length"].contains(k.lowercased()) && !(k + v).contains(where: \.isNewline) { req += "\(k): \(v)\r\n" }
    try await c.send(Data((req + "\r\n").utf8))

    FileManager.default.createFile(atPath: file.path, contents: nil)
    let h = try FileHandle(forWritingTo: file)
    defer { try? h.close() }
    var r = HTTPReply(), got = 0
    while !r.done {
      try Task.checkCancellation()
      let (d, end) = try await c.receive()
      let b = try r.feed(d)
      if r.ready, r.code >= 300 { return r }
      try h.write(contentsOf: b)
      got += b.count
      if let t = r.total, t > 0 { progress(Double(got) / Double(t)) }
      if end { break }
    }
    guard r.ready else { throw AppError("連線中斷") }
    if let t = r.total, got < t { throw AppError("下載不完整") }
    return r
  }

  private final class Conn: @unchecked Sendable {
    private let c: NWConnection
    private let q = DispatchQueue(label: "ipv4")
    private var alarm: DispatchWorkItem?
    private var waiting: CheckedContinuation<Void, Error>?
    init(_ x: NWConnection) { c = x }

    /// 一段時間沒動靜就斷線，讓等待中的動作失敗
    private func arm(_ s: Double) {
      alarm?.cancel()
      let w = DispatchWorkItem { [c] in c.cancel() }
      alarm = w
      q.asyncAfter(deadline: .now() + s, execute: w)
    }
    func close() { q.async { [self] in
      alarm?.cancel()
      c.cancel()
      c.stateUpdateHandler = nil
    } }
    func start() async throws {
      try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
        q.async { [self] in
          waiting = k
          func end(_ r: Result<Void, Error>) {
            let w = waiting
            waiting = nil
            w?.resume(with: r)
          }
          c.stateUpdateHandler = { s in
            switch s {
            case .ready: end(.success(()))
            case .failed(let e), .waiting(let e): end(.failure(e))
            case .cancelled: end(.failure(AppError("連線逾時")))
            default: break
            }
          }
          arm(10)
          c.start(queue: q)
        }
      }
    }
    func send(_ d: Data) async throws {
      try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
        c.send(content: d, completion: .contentProcessed { e in if let e { k.resume(throwing: e) } else { k.resume() } })
      }
    }
    func receive() async throws -> (Data, Bool) {
      try await withCheckedThrowingContinuation { (k: CheckedContinuation<(Data, Bool), Error>) in
        q.async { [self] in
          arm(20)
          c.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { d, _, end, e in
            if let e, d == nil { k.resume(throwing: e) } else { k.resume(returning: (d ?? Data(), end || e != nil)) }
          }
        }
      }
    }
  }
}
