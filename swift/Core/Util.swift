import CommonCrypto
import Foundation

/// 有鎖的值：多條執行緒共用的狀態都用它包起來
final class Locked<T>: @unchecked Sendable {
  private var value: T
  private let lock = NSRecursiveLock()
  init(_ v: T) { value = v }
  @discardableResult
  func with<R>(_ f: (inout T) throws -> R) rethrows -> R {
    lock.lock()
    defer { lock.unlock() }
    return try f(&value)
  }
}

struct AppError: LocalizedError {
  let message: String
  init(_ m: String) { message = m }
  var errorDescription: String? { message }
}

/// 除錯日誌（JS 錯誤、java.log…）
enum Log {
  private static let lines = Locked<[String]>([])
  static func add(_ s: String) {
    lines.with {
      $0.append(s)
      if $0.count > 300 { $0.removeFirst($0.count - 300) }
    }
  }
  static var all: [String] { lines.with { $0 } }
  static func clear() { lines.with { $0.removeAll() } }
}

// MARK: - 正則

enum Rx {
  private static let cache = Locked<[String: NSRegularExpression]>([:])

  static func make(_ p: String, _ o: NSRegularExpression.Options = []) -> NSRegularExpression? {
    let key = "\(o.rawValue)|\(p)"
    if let r = cache.with({ $0[key] }) { return r }
    guard let r = try? NSRegularExpression(pattern: p, options: o) else { return nil }
    cache.with {
      if $0.count > 500 { $0.removeAll() }
      $0[key] = r
    }
    return r
  }
}

extension String {
  var ns: NSString { self as NSString }
  var fullRange: NSRange { NSRange(location: 0, length: utf16.count) }
  var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }

  /// 第一個符合的各群組（沒對到的群組是 nil）
  func groups(_ p: String, _ o: NSRegularExpression.Options = []) -> [String?]? {
    guard let r = Rx.make(p, o), let m = r.firstMatch(in: self, range: fullRange) else { return nil }
    return m.strings(in: self)
  }

  func matches(_ p: String, _ o: NSRegularExpression.Options = []) -> Bool {
    Rx.make(p, o)?.firstMatch(in: self, range: fullRange) != nil
  }

  func replacing(_ p: String, _ o: NSRegularExpression.Options = [], _ f: ([String?]) -> String) -> String {
    guard let r = Rx.make(p, o) else { return self }
    return replacing(r, f)
  }

  func replacing(_ r: NSRegularExpression, _ f: ([String?]) -> String) -> String {
    let ms = r.matches(in: self, range: fullRange)
    if ms.isEmpty { return self }
    let s = ns
    var out = ""
    var last = 0
    for m in ms {
      out += s.substring(with: NSRange(location: last, length: m.range.location - last))
      out += f(m.strings(in: self))
      last = m.range.location + m.range.length
    }
    out += s.substring(from: last)
    return out
  }

  func removing(_ p: String, _ o: NSRegularExpression.Options = []) -> String { replacing(p, o) { _ in "" } }

  func splitting(_ p: String) -> [String] {
    guard let r = Rx.make(p) else { return [self] }
    let s = ns
    var out: [String] = []
    var last = 0
    for m in r.matches(in: self, range: fullRange) {
      out.append(s.substring(with: NSRange(location: last, length: m.range.location - last)))
      last = m.range.location + m.range.length
    }
    out.append(s.substring(from: last))
    return out
  }

  func dropPrefix(_ n: Int) -> String { String(dropFirst(n)) }
  var md5: String { Hash.digest(Data(utf8), "MD5").hex }
}

extension NSTextCheckingResult {
  func strings(in s: String) -> [String?] {
    (0..<numberOfRanges).map { i in
      let r = range(at: i)
      return r.location == NSNotFound ? nil : s.ns.substring(with: r)
    }
  }
}

// MARK: - 位元組

extension Data {
  var hex: String { map { String(format: "%02x", $0) }.joined() }

  init(hexString s: String) {
    let c = Array(s.utf8)
    var out = Data(capacity: c.count / 2)
    func v(_ b: UInt8) -> UInt8 {
      switch b {
      case 48...57: return b - 48
      case 65...70: return b - 55
      case 97...102: return b - 87
      default: return 0
      }
    }
    var i = 0
    while i + 1 < c.count {
      out.append(v(c[i]) << 4 | v(c[i + 1]))
      i += 2
    }
    self = out
  }

  /// 寬鬆的 Base64：接受網址安全字元、缺少的補位與空白
  init(looseBase64 s: String) {
    var t = s.removing("\\s").replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while t.hasSuffix("=") { t.removeLast() }
    t += String(repeating: "=", count: (4 - t.count % 4) % 4)
    self = Data(base64Encoded: t, options: .ignoreUnknownCharacters) ?? Data()
  }
}

enum Hash {
  static func digest(_ d: Data, _ algorithm: String) -> Data {
    let a = algorithm.uppercased().replacingOccurrences(of: "-", with: "")
    let n = CC_LONG(d.count)
    func run(_ len: Int32, _ f: (UnsafeRawPointer?, CC_LONG, UnsafeMutablePointer<UInt8>?) -> UnsafeMutablePointer<UInt8>?) -> Data {
      var out = [UInt8](repeating: 0, count: Int(len))
      d.withUnsafeBytes { _ = f($0.baseAddress, n, &out) }
      return Data(out)
    }
    switch a {
    case "SHA1", "SHA": return run(CC_SHA1_DIGEST_LENGTH) { CC_SHA1($0, $1, $2) }
    case "SHA224": return run(CC_SHA224_DIGEST_LENGTH) { CC_SHA224($0, $1, $2) }
    case "SHA256": return run(CC_SHA256_DIGEST_LENGTH) { CC_SHA256($0, $1, $2) }
    case "SHA384": return run(CC_SHA384_DIGEST_LENGTH) { CC_SHA384($0, $1, $2) }
    case "SHA512": return run(CC_SHA512_DIGEST_LENGTH) { CC_SHA512($0, $1, $2) }
    default: return run(CC_MD5_DIGEST_LENGTH) { CC_MD5($0, $1, $2) }
    }
  }

  static func hmac(_ algorithm: String, key: Data, data: Data) -> Data {
    let a = algorithm.uppercased().replacingOccurrences(of: "HMAC", with: "").replacingOccurrences(of: "-", with: "")
    let (alg, len): (Int, Int32)
    switch a {
    case "MD5": (alg, len) = (kCCHmacAlgMD5, CC_MD5_DIGEST_LENGTH)
    case "SHA1": (alg, len) = (kCCHmacAlgSHA1, CC_SHA1_DIGEST_LENGTH)
    case "SHA224": (alg, len) = (kCCHmacAlgSHA224, CC_SHA224_DIGEST_LENGTH)
    case "SHA384": (alg, len) = (kCCHmacAlgSHA384, CC_SHA384_DIGEST_LENGTH)
    case "SHA512": (alg, len) = (kCCHmacAlgSHA512, CC_SHA512_DIGEST_LENGTH)
    default: (alg, len) = (kCCHmacAlgSHA256, CC_SHA256_DIGEST_LENGTH)
    }
    var out = [UInt8](repeating: 0, count: Int(len))
    let k = [UInt8](key), d = [UInt8](data)
    CCHmac(CCHmacAlgorithm(alg), k, k.count, d, d.count, &out)
    return Data(out)
  }
}

// MARK: - 文字編碼

enum Charset {
  static let gb18030 = String.Encoding(
    rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
  static let big5 = String.Encoding(
    rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.big5.rawValue)))

  static func encoding(_ cs: String?) -> String.Encoding {
    let c = (cs ?? "").lowercased()
    if c.contains("gb") { return gb18030 }
    if c.contains("big5") { return big5 }
    return .utf8
  }

  static func decode(_ d: Data, _ charset: String?) -> String {
    let e = encoding(charset)
    if e == .utf8 { return String(decoding: d, as: UTF8.self) }
    if let s = String(data: d, encoding: e) { return s }
    // 夾雜壞字元時整份解不開：允許遺失再試
    var out: NSString?
    let r = NSString.stringEncoding(
      for: d,
      encodingOptions: [
        .suggestedEncodingsKey: [NSNumber(value: e.rawValue)],
        .useOnlySuggestedEncodingsKey: true,
        .allowLossyKey: true,
      ], convertedString: &out, usedLossyConversion: nil)
    if r != 0, let s = out { return s as String }
    return String(decoding: d, as: UTF8.self)
  }

  static func encode(_ s: String, _ charset: String?) -> Data {
    s.data(using: encoding(charset), allowLossyConversion: true) ?? Data(s.utf8)
  }
}

// MARK: - JSON

/// JSONSerialization 的值（NSDictionary／NSArray／NSNumber／NSNull…）與字串互轉
enum JSON {
  static func parse(_ s: String) -> Any? {
    try? JSONSerialization.jsonObject(with: Data(s.utf8), options: [.fragmentsAllowed])
  }

  static func string(_ v: Any?) -> String {
    guard let v, !(v is NSNull) else { return "null" }
    if let s = v as? String { return literal(s) }
    guard JSONSerialization.isValidJSONObject([v]),
      let d = try? JSONSerialization.data(withJSONObject: v, options: [.fragmentsAllowed, .withoutEscapingSlashes])
    else { return literal("\(v)") }
    return String(decoding: d, as: UTF8.self)
  }

  /// JS 字串常值（U+2028／2029 也跳脫，舊引擎不接受）
  static func literal(_ s: String) -> String {
    guard let d = try? JSONSerialization.data(withJSONObject: s, options: [.fragmentsAllowed, .withoutEscapingSlashes]) else { return "\"\"" }
    return String(decoding: d, as: UTF8.self)
      .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
      .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
  }

  static func isBool(_ n: NSNumber) -> Bool { CFGetTypeID(n) == CFBooleanGetTypeID() }

  /// 值的文字（true／false、整數不帶 .0）
  static func text(_ v: Any?) -> String {
    guard let v, !(v is NSNull) else { return "" }
    if let s = v as? String { return s }
    if let n = v as? NSNumber { return isBool(n) ? (n.boolValue ? "true" : "false") : n.stringValue }
    return string(v)
  }

  /// 書源常把選項寫成 JS 物件：鍵不加引號、單引號、中文引號
  static func lenient(_ text: String) -> Any? {
    if let v = parse(text) { return v }
    var t = text.removingQuotes()
    t = t.replacing("'((?:[^'\\\\]|\\\\.)*)'") { "\"" + ($0[1] ?? "").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
    t = t.replacing("([{,]\\s*)([A-Za-z_$][\\w$-]*)\\s*:") { "\($0[1] ?? "")\"\($0[2] ?? "")\":" }
    t = t.replacing(",\\s*([}\\]])") { $0[1] ?? "" }
    return parse(t)
  }
}

private extension String {
  func removingQuotes() -> String {
    replacing("[“”„‟″]") { _ in "\"" }.replacing("[‘’‚‛′]") { _ in "'" }
  }
}
