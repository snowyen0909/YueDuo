import CoreGraphics
import CoreText
import Foundation
import ImageIO
import JavaScriptCore
import SwiftSoup
import WasmKit

/// 網站要求真人驗證，使用者還沒通過
struct AidokuChallenge: LocalizedError {
  let url: String
  var errorDescription: String? { "網站要求真人驗證（\(URL(string: url)?.host ?? url)），請按重試，在網頁裡通過" }
}

/// 通過驗證的網站要沿用驗證時的 User-Agent（Cookie 綁定 UA）
enum VerifiedHosts {
  private static let key = "aidoku.verifiedUA"
  private static var all: [String: String] { KvStore.shared.get(key).flatMap { JSON.parse($0) as? [String: String] } ?? [:] }
  static func set(_ url: String, _ ua: String) { KvStore.shared.put(key, JSON.string(all.merging([CookieStore.domain(url): ua]) { $1 })) }
  static func ua(_ url: String) -> String? { all[CookieStore.domain(url)] }
}

/// 書源設定：鍵名與值的寫法和 Flutter 版相同
final class AidokuSettings: @unchecked Sendable {
  let id: String
  private let defaults = Locked<[String: Any]>([:])
  init(_ i: String) { id = i }

  func setDefault(_ k: String, _ v: Any?) { if let v, !k.isEmpty { defaults.with { $0[k] = v } } }

  func get(_ k: String) -> Any? {
    guard let raw = KvStore.shared.get("aidoku.\(id).\(k)") else { return defaults.with { $0[k] } }
    // 1.0 是小數、1 是整數，書源要分得出來
    if raw.matches("^-?\\d+$") { return Int(raw) }
    if let d = Double(raw) { return d }
    let v = JSON.parse(raw)
    if let m = v as? [String: Any], let b = m["__bytes"] as? String { return Data(looseBase64: b) }
    if let l = v as? [Any] { return l.map { JSON.text($0) } }
    if let n = v as? NSNumber { return n.boolValue }
    return v
  }

  func set(_ k: String, _ v: Any?) {
    let s: String?
    switch v {
    case nil: s = nil
    case let d as Data: s = JSON.string(["__bytes": d.base64EncodedString()])
    case let b as Bool: s = b ? "true" : "false"
    case let i as Int: s = "\(i)"
    case let d as Double: s = "\(d)"
    default: s = JSON.string(v)
    }
    KvStore.shared.put("aidoku.\(id).\(k)", s)
  }

  func register(_ items: [Any]) {
    for case let s as [String: Any] in items {
      let k = JSON.text(s["key"]), d = s["default"]
      switch JSON.text(s["type"]) {
      case "group", "page": register(s["items"] as? [Any] ?? [])
      case "select", "picker": setDefault(k, (d ?? (s["values"] as? [Any])?.first).map { JSON.text($0) })
      case "multi-select", "editable-list": setDefault(k, (d as? [Any])?.map { JSON.text($0) })
      case "switch", "toggle": setDefault(k, (d as? Bool) ?? false)
      case "stepper": setDefault(k, (d as? NSNumber)?.doubleValue)
      case "segment": setDefault(k, (d as? NSNumber)?.intValue)
      case "text": setDefault(k, d.map { JSON.text($0) })
      default: break
      }
    }
  }
}

/// 執行一個 Aidoku 書源（新版 SDK，Aidoku 0.7 以上）。
/// 每個書源有自己的執行緒，網路請求直接停下來等。
final class AidokuRuntime: @unchecked Sendable {
  /// 背景工作（全部書源搜尋、檢查更新）遇到真人驗證時不要跳網頁
  @TaskLocal static var quiet = false

  let id: String
  let settings: AidokuSettings
  private let module: Module
  private let exports: Set<String>
  private let worker: ScriptWorker

  // 以下只在 worker 執行緒上使用
  private var instance: Instance!
  private var memory: Memory!
  private var objects: [Int: Any] = [:]
  private var next = 1
  private var partial: ((Data) -> Void)?
  private var challenge: String?
  private var quiet = false
  private var rate: (permits: Int, period: Double) = (0, 0)
  private var sent: [Date] = []

  static func parse(_ wasm: Data) throws -> Module { try parseWasm(bytes: [UInt8](wasm)) }

  init(_ i: String, _ wasm: Data, _ s: AidokuSettings) async throws {
    id = i
    settings = s
    module = try Self.parse(wasm)
    exports = Set(module.exports.map(\.name))
    worker = ScriptWorker("aidoku.\(i)")
    try await worker.run { _ in try self.boot() }
  }

  func has(_ n: String) -> Bool { exports.contains(n) }
  private func log(_ s: String) { Log.add("[\(id)] \(s)") }

  private func boot() throws {
    objects = [:]
    next = 1
    let store = Store(engine: Engine(configuration: EngineConfiguration(stackSize: 1 << 21)))
    var imports = Imports()
    for i in module.imports {
      guard case .function(let t) = i.descriptor else { continue }
      let type = module.types[Int(t)], name = i.module + "." + i.name
      imports.define(
        module: i.module, name: i.name,
        Function(store: store, type: type) { [unowned self] _, a in
          let r = try self.dispatch(name, Args(a))
          guard let want = type.results.first else { return [] }
          switch want {
          case .f64: return [.f64((r as? Double ?? Double(r as? Int ?? 0)).bitPattern)]
          case .f32: return [.f32(Float(r as? Double ?? Double(r as? Int ?? 0)).bitPattern)]
          case .i64: return [.i64(UInt64(bitPattern: Int64(r as? Int ?? 0)))]
          default: return [.i32(UInt32(bitPattern: Int32(truncatingIfNeeded: r as? Int ?? -1)))]
          }
        })
    }
    instance = try module.instantiate(store: store, imports: imports)
    guard let m = instance.exports[memory: "memory"] else { throw AppError("書源沒有記憶體") }
    memory = m
    if has("start") { _ = try call("start", []) }
  }

  // MARK: 記憶體與物件

  private func read(_ p: Int, _ n: Int) throws -> Data {
    if n <= 0 { return Data() }
    let size = memory.data.count
    guard p >= 0, p + n <= size else { throw AppError("書源讀取超出範圍") }
    return memory.withUnsafeMutableBufferPointer(offset: UInt(p), count: n) { Data($0) }
  }
  private func write(_ p: Int, _ d: Data) throws {
    if d.isEmpty { return }
    guard p >= 0, p + d.count <= memory.data.count else { throw AppError("書源寫入超出範圍") }
    memory.withUnsafeMutableBufferPointer(offset: UInt(p), count: d.count) { $0.copyBytes(from: d) }
  }
  private func u32(_ p: Int) throws -> Int { try read(p, 4).enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) } }
  private func text(_ p: Int, _ n: Int) throws -> String { n <= 0 || p < 0 ? "" : String(decoding: try read(p, n), as: UTF8.self) }
  /// 書源放在記憶體裡的資料：前 4 位元組是含標頭的總長度
  private func encoded(_ p: Int) throws -> Data { try read(p + 8, max(try u32(p) - 8, 0)) }

  private func put(_ o: Any) -> Int {
    defer { next += 1 }
    objects[next] = o
    return next
  }
  private func pack(_ f: (inout PostcardWriter) -> Void) -> Int {
    var w = PostcardWriter()
    f(&w)
    return put(w.data)
  }

  // MARK: 呼叫書源

  private func call(_ n: String, _ a: [Int]) throws -> Int {
    guard let f = instance.exports[function: n] else { throw AppError("書源沒有 \(n)") }
    let r = try f(a.map { .i32(UInt32(bitPattern: Int32(truncatingIfNeeded: $0))) })
    if case .i32(let v)? = r.first { return Int(Int32(bitPattern: v)) }
    return 0
  }

  private func result(_ n: String, _ a: [Int]) throws -> Data {
    let r = try call(n, a)
    if r < 0 {
      let m = [-2: "書源沒有這個功能", -3: "網路錯誤", -4: "網頁解析錯誤", -5: "JavaScript 錯誤", -6: "圖片處理錯誤", -8: "JSON 解析錯誤", -9: "資料格式錯誤"]
      throw AppError(m[r] ?? "書源沒有回傳結果（\(r)）")
    }
    defer { if has("free_result") { _ = try? call("free_result", [r]) } }
    let len = try u32(r)
    if len == 0xFFFF_FFFF { throw AppError(try text(r + 12, try u32(r + 8) - 12)) }
    return try read(r + 8, len - 8)
  }

  /// 在書源的執行緒上跑一件事。[args] 用完就清掉；執行中崩潰就重開書源。
  private func run<T>(_ name: String, empty: ((T) -> Bool)? = nil, _ f: @escaping () throws -> T) async throws -> T {
    let q = Self.quiet
    return try await worker.run { [self] _ in
      quiet = q
      challenge = nil
      let t0 = Date()
      let keep = Set(objects.keys)
      defer {
        for k in objects.keys where !keep.contains(k) { objects[k] = nil }
        Perf.add("Aidoku \(name)", t0)
      }
      do {
        let v = try f()
        if let c = challenge, empty?(v) ?? false { throw AidokuChallenge(url: c) }
        return v
      } catch {
        if error is Trap {
          log("\(name) 執行中斷：\(error)")
          try? boot()
          if challenge == nil { throw AppError("書源執行出錯，已重新啟動") }
        }
        if let c = challenge { throw AidokuChallenge(url: c) }
        throw error
      }
    }
  }

  func search(_ q: String, page: Int, filters: [AFilter] = []) async throws -> ([AManga], Bool) {
    try await run("搜尋", empty: { $0.0.isEmpty }) { [self] in
      try Self.mangas(result("get_search_manga_list", [put(Data(q.utf8)), page, pack { $0.list(filters) { $1.write(&$0) } }]))
    }
  }

  func list(_ l: AListing, page: Int) async throws -> ([AManga], Bool) {
    try await run("清單", empty: { $0.0.isEmpty }) { [self] in try Self.mangas(result("get_manga_list", [pack { l.write(&$0) }, page])) }
  }

  private static func mangas(_ d: Data) throws -> ([AManga], Bool) {
    var r = PostcardReader(d)
    let l = try r.list { try AManga(&$0) }
    return (l, try r.bool())
  }

  func update(_ m: AManga) async throws -> AManga {
    try await run("詳情與目錄") { [self] in
      var r = PostcardReader(try result("get_manga_update", [pack { m.write(&$0) }, 1, 1]))
      return try AManga(&r)
    }
  }

  enum Page: @unchecked Sendable {
    case url(String, [String: String]?)
    case text(String)
    case image(CGImage)
    case data(Data)
    case zip(String, String)
  }

  func pages(_ m: AManga, _ c: AChapter) async throws -> [Page] {
    try await run("章節內容", empty: { $0.isEmpty }) { [self] in
      var r = PostcardReader(try result("get_page_list", [pack { m.write(&$0) }, pack { c.write(&$0) }]))
      return try r.list { try APage(&$0) }.compactMap { p -> Page? in
        switch p.content {
        case .url(let u, let c): return .url(u, c)
        case .text(let t): return .text(t)
        case .zip(let u, let f): return .zip(u, f)
        case .image(let i): return (objects[i] as? Data).map { Page.data($0) } ?? image(i).map { Page.image($0) }
        }
      }
    }
  }

  func home(_ onPartial: @escaping ([AHomeSection]) -> Void) async throws -> [AHomeSection] {
    try await run("首頁", empty: { $0.allSatisfy(\.isEmpty) }) { [self] in
      var cur: [AHomeSection] = []
      partial = { d in
        do {
          cur = try AHomeSection.merge(cur, d)
          onPartial(cur)
        } catch { self.log("首頁資料解析失敗：\(error.localizedDescription)") }
      }
      defer { partial = nil }
      let full = try AHomeSection.read(try result("get_home", []))
      return full.isEmpty ? cur : full
    }
  }

  func listings() async throws -> [AListing] {
    try await run("清單列表") { [self] in
      var r = PostcardReader(try result("get_listings", []))
      return try r.list { try AListing(&$0) }
    }
  }

  func imageRequest(_ url: String, _ ctx: [String: String]?) async throws -> (String, [String: String]) {
    guard has("get_image_request") else { return (url, [:]) }
    return try await run("圖片請求") { [self] in
      var r = PostcardReader(try result("get_image_request", [pack { $0.string(url) }, ctx.map { c in pack { $0.map(c) } } ?? -1]))
      guard let q = objects[try r.i32()] as? NetRequest else { return (url, [:]) }
      return (q.url ?? url, q.headers)
    }
  }

  /// 書源自己重組被打亂的圖
  func process(_ d: Data, code: Int, headers: [String: String], url: String, request: [String: String], context: [String: String]?) async throws -> CGImage {
    try await run("重組圖片") { [self] in
      let img = put(d)
      let resp = pack { w in
        w.int(code)
        w.map(headers)
        w.option(url) { $0.string($1) }
        w.map(request)
        w.i32(img)
      }
      var r = PostcardReader(try result("process_page_image", [resp, context.map { c in pack { $0.map(c) } } ?? -1]))
      guard let o = image(try r.i32()) else { throw AppError("書源處理圖片失敗") }
      return o
    }
  }

  func basicLogin(_ k: String, _ u: String, _ p: String) async throws -> Bool {
    try await run("登入") { [self] in
      var r = PostcardReader(try result("handle_basic_login", [pack { $0.string(k) }, pack { $0.string(u) }, pack { $0.string(p) }]))
      return try r.bool()
    }
  }
  func webLogin(_ k: String, _ c: [String: String]) async throws -> Bool {
    let l = c.sorted { $0.key < $1.key }
    return try await run("登入") { [self] in
      var r = PostcardReader(try result("handle_web_login", [pack { $0.string(k) }, pack { $0.strings(l.map(\.key)) }, pack { $0.strings(l.map(\.value)) }]))
      return try r.bool()
    }
  }
  func notify(_ n: String) async throws {
    if !n.isEmpty, has("handle_notification") { try await run("通知") { [self] in _ = try call("handle_notification", [pack { $0.string(n) }]) } }
  }

  // MARK: 書源呼叫 App

  private struct Args {
    let a: [Value]
    init(_ v: [Value]) { a = v }
    subscript(_ i: Int) -> Int {
      switch i < a.count ? a[i] : .i32(0) {
      case .i32(let v): return Int(Int32(bitPattern: v))
      case .i64(let v): return Int(Int64(bitPattern: v))
      default: return 0
      }
    }
    func f(_ i: Int) -> Double {
      switch i < a.count ? a[i] : .i32(0) {
      case .f32(let v): return Double(Float(bitPattern: v))
      case .f64(let v): return Double(bitPattern: v)
      case .i32(let v): return Double(Int32(bitPattern: v))
      default: return 0
      }
    }
  }

  private final class NetRequest {
    let method: String
    var url: String?
    var headers: [String: String] = [:]
    var body: Data?
    var timeout: Double?
    var status: Int?
    var finalUrl = ""
    var reply: [String: String] = [:]
    var data: Data?
    init(_ m: String) { method = m }
  }

  private final class Canvas {
    let ctx: CGContext
    var transform = CGAffineTransform.identity
    init?(_ w: Int, _ h: Int) {
      guard
        let c = CGContext(
          data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return nil }
      ctx = c
      // 原點改到左上、往下為正
      c.translateBy(x: 0, y: CGFloat(h))
      c.scaleBy(x: 1, y: -1)
    }
    func draw(_ f: (CGContext) -> Void) {
      ctx.saveGState()
      ctx.concatenate(transform)
      f(ctx)
      ctx.restoreGState()
    }
    func image(_ i: CGImage, _ r: CGRect, copy: Bool) {
      draw { c in
        c.setBlendMode(copy ? .copy : .normal)
        c.interpolationQuality = CGFloat(i.width) == r.width && CGFloat(i.height) == r.height ? .none : .high
        c.translateBy(x: r.minX, y: r.maxY)
        c.scaleBy(x: 1, y: -1)
        c.draw(i, in: CGRect(origin: .zero, size: r.size))
      }
    }
  }

  static func decode(_ d: Data) -> CGImage? {
    CGImageSourceCreateWithData(d as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) }
  }
  static func encode(_ i: CGImage, _ type: String, quality: Double = 0.92) -> Data? {
    let d = NSMutableData()
    guard let t = CGImageDestinationCreateWithData(d, type as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(t, i, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    return CGImageDestinationFinalize(t) ? d as Data : nil
  }

  /// 圖片第一次用到才解碼
  private func image(_ i: Int) -> CGImage? {
    switch objects[i] {
    case let c as Canvas: return c.ctx.makeImage()
    case let d as Data:
      guard let m = Self.decode(d) else { return nil }
      objects[i] = m
      return m
    case let o?: return CFGetTypeID(o as CFTypeRef) == CGImage.typeID ? (o as! CGImage) : nil
    default: return nil
    }
  }

  private func dispatch(_ n: String, _ a: Args) throws -> Any? {
    let p = n.split(separator: ".", maxSplits: 1).map(String.init)
    switch p[0] {
    case "env": return try env(p[1], a)
    case "std": return try std(p[1], a)
    case "defaults": return try defaultsCall(p[1], a)
    case "net": return try net(p[1], a)
    case "html": return try html(p[1], a)
    case "canvas": return try canvas(p[1], a)
    case "js": return try js(p[1], a)
    default:
      log("不支援 \(n)")
      return -1
    }
  }

  private func env(_ n: String, _ a: Args) throws -> Any? {
    switch n {
    case "print": log(try text(a[0], a[1]))
    case "sleep": Thread.sleep(forTimeInterval: Double(min(max(a[0], 0), 30)))
    case "send_partial_result": if let partial, a[0] > 0 { partial(try encoded(a[0])) }
    default: break
    }
    return nil
  }

  private func bytes(_ i: Int) -> Data? { (objects[i] as? Data) ?? (objects[i] as? String).map { Data($0.utf8) } }

  private func std(_ n: String, _ a: Args) throws -> Any? {
    switch n {
    case "destroy":
      objects[a[0]] = nil
      return nil
    case "buffer_len": return bytes(a[0])?.count ?? -1
    case "read_buffer":
      guard let b = bytes(a[0]) else { return -1 }
      if a[2] > b.count { return -2 }
      try write(a[1], b.prefix(a[2]))
      return 0
    case "current_date": return Date().timeIntervalSince1970
    case "utc_offset": return -TimeZone.current.secondsFromGMT()
    case "parse_date":
      let f = DateFormatter()
      let loc = try text(a[4], a[5]), tz = try text(a[6], a[7])
      f.locale = Locale(identifier: loc.isEmpty || loc == "current" ? "en_US_POSIX" : loc)
      f.timeZone = tz.isEmpty || tz == "current" ? .current : TimeZone(identifier: tz) ?? TimeZone(abbreviation: tz) ?? .current
      f.dateFormat = try text(a[2], a[3])
      return f.date(from: try text(a[0], a[1]).trimmed)?.timeIntervalSince1970 ?? -5.0
    default: return -1
    }
  }

  private func defaultsCall(_ n: String, _ a: Args) throws -> Any? {
    let k = try text(a[0], a[1])
    if n == "get" {
      guard let v = settings.get(k) else { return -2 }
      if let d = v as? Data { return put(d) }
      return pack { w in
        switch v {
        case let i as Int: w.i32(i)
        case let d as Double: w.f32(d)
        case let l as [String]: w.strings(l)
        case let s as String: w.string(s)
        case let b as Bool: w.bool(b)
        default: w.string(JSON.text(v))
        }
      }
    }
    if a[2] == 6 {
      settings.set(k, nil)
      return 0
    }
    let d = try encoded(a[3])
    var r = PostcardReader(d)
    switch a[2] {
    case 0: settings.set(k, d)
    case 1: settings.set(k, try r.bool())
    case 2: settings.set(k, try r.i32())
    case 3: settings.set(k, try r.f32())
    case 4: settings.set(k, try r.string())
    case 5: settings.set(k, try r.strings())
    default: return -4
    }
    return 0
  }

  // MARK: net

  private func net(_ n: String, _ a: Args) throws -> Any? {
    if n == "init" {
      let m = ["GET", "POST", "PUT", "HEAD", "DELETE", "PATCH", "OPTIONS", "CONNECT", "TRACE"]
      return m.indices.contains(a[0]) ? put(NetRequest(m[a[0]])) : -3
    }
    if n == "set_rate_limit" {
      rate = (a[0], Double(a[1]) * (a[2] == 1 ? 60 : a[2] == 2 ? 3600 : 1))
      return nil
    }
    if n == "send_all" {
      let ids = try (0..<max(a[1], 0)).map { Int(Int32(truncatingIfNeeded: try u32(a[0] + $0 * 4))) }
      let rs = ids.map { objects[$0] as? NetRequest }
      let ready = rs.compactMap { $0 }.filter { $0.url != nil }
      for _ in ready { waitRate() }
      let ok = Locked<Set<ObjectIdentifier>>([])
      blocking { [self] in
        await withTaskGroup(of: Void.self) { g in
          for r in ready { g.addTask { if await self.fetch(r) { ok.with { _ = $0.insert(ObjectIdentifier(r)) } } } }
        }
      }
      for r in ready { recheck(r) }
      var bad = false
      for (k, r) in rs.enumerated() {
        let c = r == nil ? -1 : r!.url == nil ? -9 : ok.with { $0.contains(ObjectIdentifier(r!)) } ? 0 : -10
        if c != 0 { bad = true }
        try write(a[0] + k * 4, withUnsafeBytes(of: Int32(c).littleEndian) { Data($0) })
      }
      return bad ? -10 : 0
    }
    guard let r = objects[a[0]] as? NetRequest else { return -1 }
    switch n {
    case "set_url":
      let u = try text(a[1], a[2])
      if u.isEmpty { return -2 }
      r.url = URLText.encodeFull(u)
      return 0
    case "set_header":
      let k = try text(a[1], a[2])
      if k.isEmpty { return -2 }
      r.headers[k] = try text(a[3], a[4])
      return 0
    case "set_body":
      if a[2] <= 0 { return -2 }
      r.body = try read(a[1], a[2])
      return 0
    case "set_timeout":
      r.timeout = a.f(1)
      return 0
    case "send":
      if r.url == nil { return -9 }
      waitRate()
      let ok = blocking { await self.fetch(r) }
      if ok { recheck(r) }
      return ok ? 0 : -10
    case "data_len": return r.data?.count ?? -7
    case "read_data":
      guard let d = r.data else { return -7 }
      if a[2] > d.count { return -6 }
      try write(a[1], d.prefix(a[2]))
      return 0
    case "get_image": return r.data.map { put($0) } ?? -7
    case "get_status_code": return r.status ?? -8
    case "get_url": return r.status == nil ? -8 : put(r.finalUrl)
    case "get_header":
      if r.status == nil { return -8 }
      return r.reply[try text(a[1], a[2]).lowercased()].map { put($0) } ?? -7
    case "html":
      guard let d = r.data else { return -7 }
      let doc = try SwiftSoup.parse(Charset.decode(d, r.reply["content-type"]?.groups("charset=([\\w-]+)", .caseInsensitive)?[1]), r.finalUrl)
      doc.outputSettings().prettyPrint(pretty: false)
      return put(doc)
    default: return -1
    }
  }

  private func waitRate() {
    guard rate.permits > 0, rate.period > 0 else { return }
    while true {
      let now = Date()
      sent.removeAll { now.timeIntervalSince($0) >= rate.period }
      if sent.count < rate.permits {
        sent.append(now)
        return
      }
      Thread.sleep(forTimeInterval: max(rate.period - now.timeIntervalSince(sent[0]), 0.05))
    }
  }

  private func fetch(_ r: NetRequest) async -> Bool {
    let url = r.url ?? ""
    var h = r.headers
    let k = h.keys.first { $0.lowercased() == "user-agent" } ?? "User-Agent"
    h[k] = VerifiedHosts.ua(url) ?? h[k] ?? HTTP.userAgent
    do {
      let (d, c, hs, u) = try await HTTP.data(url, method: r.method, bytes: r.body, headers: h, timeout: min(max(r.timeout ?? 30, 1), 120))
      r.data = d
      r.status = c
      r.reply = hs
      r.finalUrl = u
      return true
    } catch {
      log("網路錯誤 \(url.prefix(160))：\(error.localizedDescription)")
      return false
    }
  }

  static func isChallenge(_ c: Int, _ h: [String: String], _ d: Data) -> Bool {
    if h["cf-mitigated"]?.lowercased() == "challenge" { return true }
    guard [403, 503, 429].contains(c) else { return false }
    let s = String(decoding: d.prefix(20000), as: UTF8.self)
    return ["challenge-platform", "cf-browser-verification", "cf_chl_", "<title>Just a moment", "Attention Required! | Cloudflare", "ddos-guard", "DDoS-Guard"].contains(where: s.contains)
  }

  /// 被擋下來要求驗證：開網頁讓使用者自己通過，過了才重送
  private func recheck(_ r: NetRequest) {
    guard let c = r.status, Self.isChallenge(c, r.reply, r.data ?? Data()), let u = r.url else { return }
    let ua = VerifiedHosts.ua(u) ?? r.headers.first { $0.key.lowercased() == "user-agent" }?.value ?? HTTP.userAgent
    log("網站要求真人驗證：\(u.prefix(160))")
    if challenge == nil, !quiet, blocking({ await host.solveChallenge(u, ua) }) {
      VerifiedHosts.set(u, ua)
      _ = blocking { await self.fetch(r) }
      if !Self.isChallenge(r.status ?? 0, r.reply, r.data ?? Data()) { return }
    }
    challenge = u
  }

  // MARK: html

  private static func elements(_ l: [Element]) -> [Node] { l }

  private func attr(_ e: Element, _ k: String) -> String? {
    if k.hasPrefix("abs:") {
      guard let v = attr(e, k.dropPrefix(4)) else { return nil }
      return v.isEmpty ? v : URLText.absolute(e.getBaseUri(), v)
    }
    return e.hasAttr(k) ? try? e.attr(k) : nil
  }

  private static func whole(_ n: Node) -> String {
    if let t = n as? TextNode { return t.getWholeText() }
    return n.getChildNodes().map(whole).joined()
  }

  private func html(_ n: String, _ a: Args) throws -> Any? {
    switch n {
    case "parse", "parse_fragment":
      let s = try text(a[0], a[1]), b = try text(a[2], a[3])
      let d = try n == "parse" ? SwiftSoup.parse(s, b) : SwiftSoup.parseBodyFragment(s, b)
      d.outputSettings().prettyPrint(pretty: false)
      return put(d)
    case "escape":
      return put(try text(a[0], a[1]).replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;"))
    case "unescape":
      let s = try text(a[0], a[1])
      return put((try? Entities.unescape(s)) ?? s)
    default: break
    }
    guard let o = objects[a[0]] else { return -1 }
    let list = o as? [Node], node = o as? Node, el = o as? Element

    switch n {
    case "kind":
      if node is Document { return 7 }
      if el != nil { return 5 }
      if list != nil { return 6 }
      if node is Comment { return 4 }
      if node is TextNode { return 2 }
      return node == nil ? 0 : 1
    case "size": return list?.count ?? -1
    case "first": return list.map { $0.first.map { put($0) } ?? -5 } ?? -1
    case "last": return list.map { $0.last.map { put($0) } ?? -5 } ?? -1
    case "get": return list.map { $0.indices.contains(a[1]) ? put($0[a[1]]) : -5 } ?? -1
    case "select", "select_first":
      let q = try text(a[1], a[2])
      if q.isEmpty { return -2 }
      let roots = list ?? node.map { [$0] } ?? []
      if roots.isEmpty { return -5 }
      do {
        var seen = Set<ObjectIdentifier>()
        var out: [Node] = []
        for case let r as Element in roots {
          let f = try r.select(q).array()
          if n == "select_first", let x = f.first { return put(x) }
          for x in f where seen.insert(ObjectIdentifier(x)).inserted { out.append(x) }
        }
        return n == "select_first" ? -5 : put(out)
      } catch {
        log("選擇器錯誤「\(q)」：\(error)")
        return -4
      }
    case "attr":
      let k = try text(a[1], a[2])
      return put((list ?? node.map { [$0] } ?? []).lazy.compactMap { $0 as? Element }.compactMap { self.attr($0, k) }.first ?? "")
    case "text":
      if let list { return put(try list.map { try ($0 as? Element)?.text() ?? ($0 as? TextNode)?.text() ?? "" }.filter { !$0.isEmpty }.joined(separator: " ")) }
      return put(try el?.text() ?? (node as? TextNode)?.text() ?? "")
    case "untrimmed_text": return put((list ?? [node!]).map(Self.whole).joined())
    case "outer_html": return put(try (list ?? [node!]).map { try $0.outerHtml() }.joined(separator: "\n"))
    case "html":
      if let list { return put(try list.compactMap { try ($0 as? Element)?.html() }.joined(separator: "\n")) }
      return try el.map { put(try $0.html()) } ?? -5
    case "remove":
      for x in list ?? [node!] { try x.remove() }
      return 0
    case "base_uri": return put((node ?? list?.first)?.getBaseUri() ?? "")
    default: break
    }

    guard let node else { return -1 }
    switch n {
    case "child_nodes": return put(node.getChildNodes())
    case "parent": return node.parent().map { put($0) } ?? -5
    case "siblings":
      if let el { return put(Self.elements(el.siblingElements().array())) }
      return put((node.parent()?.getChildNodes() ?? []).filter { $0 !== node })
    case "next": let x: Node? = try el != nil ? el!.nextElementSibling() : node.nextSibling()
      return x.map { put($0) } ?? -5
    case "previous": let x: Node? = try el != nil ? el!.previousElementSibling() : node.previousSibling()
      return x.map { put($0) } ?? -5
    case "data":
      if let c = node as? Comment { return put(c.getData()) }
      if let t = node as? TextNode { return put(t.getWholeText()) }
      guard let el else { return -1 }
      let d = el.data()
      return put(try d.isEmpty ? el.text() : d)
    default: break
    }

    guard let el else { return n == "has_attr" ? 0 : -1 }
    func s(_ i: Int) throws -> String { try text(a[i], a[i + 1]) }
    switch n {
    case "children": return put(Self.elements(el.children().array()))
    case "has_attr": return attr(el, try s(1)) == nil ? 0 : 1
    case "set_attr":
      let v = try s(3)
      if v.isEmpty { try el.removeAttr(try s(1)) } else { try el.attr(try s(1), v) }
    case "remove_attr": try el.removeAttr(try s(1))
    case "set_text": try el.text(try s(1))
    case "set_html": try el.html(try s(1))
    case "prepend": try el.prepend(try s(1))
    case "append": try el.append(try s(1))
    case "own_text": return put(el.ownText())
    case "id": return put(el.id())
    case "tag_name": return put(el.tagName())
    case "class_name": return put(try el.className())
    case "has_class": return el.hasClass(try s(1)) ? 1 : 0
    case "add_class": try el.addClass(try s(1))
    case "remove_class": try el.removeClass(try s(1))
    default: return -1
    }
    return 0
  }

  // MARK: canvas

  private func canvas(_ n: String, _ a: Args) throws -> Any? {
    switch n {
    case "new_context":
      let w = Int(a.f(0).rounded()), h = Int(a.f(1).rounded())
      guard w > 0, h > 0, w <= 20000, h <= 60000, let c = Canvas(w, h) else { return -6 }
      return put(c)
    case "new_font", "system_font", "load_font": return put("font")
    case "new_image": return Self.decode(try read(a[0], a[1])).map { put($0) } ?? -3
    case "get_image_data":
      if let d = objects[a[0]] as? Data { return put(d) }
      return image(a[0]).flatMap { Self.encode($0, "public.png") }.map { put($0) } ?? -2
    case "get_image_width": return Double(image(a[0])?.width ?? 0)
    case "get_image_height": return Double(image(a[0])?.height ?? 0)
    default: break
    }
    guard let c = objects[a[0]] as? Canvas else { return -1 }
    func color(_ i: Int) -> CGColor { CGColor(srgbRed: a.f(i), green: a.f(i + 1), blue: a.f(i + 2), alpha: a.f(i + 3)) }
    switch n {
    case "set_transform":
      c.transform = CGAffineTransform(translationX: a.f(1), y: a.f(2)).scaledBy(x: a.f(3), y: a.f(4)).rotated(by: a.f(5))
    case "copy_image":
      guard let i = image(a[1]) else { return -2 }
      let s = CGRect(x: a.f(2).rounded(), y: a.f(3).rounded(), width: a.f(4).rounded(), height: a.f(5).rounded())
      guard s.width > 0, s.height > 0 else { return -4 }
      if let part = i.cropping(to: s) { c.image(part, CGRect(x: a.f(6), y: a.f(7), width: a.f(8), height: a.f(9)), copy: true) }
    case "draw_image":
      guard let i = image(a[1]) else { return -2 }
      c.image(i, CGRect(x: a.f(2), y: a.f(3), width: a.f(4), height: a.f(5)), copy: false)
    case "fill":
      let p = try Self.path(try encoded(a[1]))
      c.draw {
        $0.setFillColor(color(2))
        $0.addPath(p)
        $0.fillPath()
      }
    case "stroke":
      let p = try Self.path(try encoded(a[1]))
      var r = PostcardReader(try encoded(a[2]))
      let col = CGColor(srgbRed: try r.f32(), green: try r.f32(), blue: try r.f32(), alpha: try r.f32())
      let width = try r.f32(), cap = try r.int(), join = try r.int(), miter = try r.f32()
      let dash = try r.list { try $0.f32() }.map { CGFloat($0) }, phase = try r.f32()
      c.draw {
        $0.setStrokeColor(col)
        $0.setLineWidth(width)
        $0.setLineCap(cap == 0 ? .round : cap == 1 ? .square : .butt)
        $0.setLineJoin(join == 0 ? .round : join == 1 ? .bevel : .miter)
        $0.setMiterLimit(miter)
        if !dash.isEmpty { $0.setLineDash(phase: phase, lengths: dash) }
        $0.addPath(p)
        $0.strokePath()
      }
    case "draw_text":
      let f = CTFontCreateUIFontForLanguage(.system, a.f(3), nil)!
      let s = NSAttributedString(
        string: try text(a[1], a[2]),
        attributes: [NSAttributedString.Key(kCTFontAttributeName as String): f, NSAttributedString.Key(kCTForegroundColorAttributeName as String): color(7)])
      c.draw {
        $0.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        $0.textPosition = CGPoint(x: a.f(4), y: a.f(5) + CTFontGetAscent(f))
        CTLineDraw(CTLineCreateWithAttributedString(s), $0)
      }
    case "get_image": return c.ctx.makeImage().map { put($0) } ?? -1
    default: return -1
    }
    return 0
  }

  private static func path(_ d: Data) throws -> CGPath {
    var r = PostcardReader(d)
    let p = CGMutablePath()
    func pt() throws -> CGPoint {
      let x = try r.f32()
      return CGPoint(x: x, y: try r.f32())
    }
    for _ in 0..<(try r.int()) {
      switch try r.int() {
      case 0: p.move(to: try pt())
      case 1: p.addLine(to: try pt())
      case 2:
        let t = try pt()
        p.addQuadCurve(to: t, control: try pt())
      case 3:
        let t = try pt(), a = try pt()
        p.addCurve(to: t, control1: a, control2: try pt())
      case 4:
        let c = try pt(), rad = try r.f32(), s = try r.f32(), sweep = try r.f32()
        p.addArc(center: c, radius: rad, startAngle: s, endAngle: abs(sweep), clockwise: sweep >= 0)
      case 5: p.closeSubpath()
      default: throw AppError("路徑格式錯誤")
      }
    }
    return p
  }

  // MARK: js

  private func js(_ n: String, _ a: Args) throws -> Any? {
    if n == "context_create" { return put(JSContext(virtualMachine: JSVirtualMachine())!) }
    guard let c = objects[a[0]] as? JSContext else {
      log("尚未支援 js.\(n)")
      return -1
    }
    let s = try text(a[1], a[2])
    c.exception = nil
    let v: JSValue?
    switch n {
    case "context_eval": v = c.evaluateScript(s)
    case "context_eval_async":
      c.evaluateScript("var __r=null,__e=null;")
      c.setObject(s, forKeyedSubscript: "__code" as NSString)
      c.evaluateScript("Promise.resolve(eval(__code)).then(function(v){__r=[v]},function(e){__e=[e]})")
      guard c.exception == nil, c.evaluateScript("__r!==null")?.toBool() == true else { return -3 }
      v = c.evaluateScript("__r[0]")
    case "context_get":
      v = c.objectForKeyedSubscript(s)
      if v?.isUndefined ?? true { return -3 }
    default: return -1
    }
    if let e = c.exception {
      log("JS 錯誤：\(e)")
      return -3
    }
    return put(v?.toString() ?? "")
  }
}
