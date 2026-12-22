import CommonCrypto
import Foundation

/// 對稱加解密，transformation 格式同 Java：AES/CBC/PKCS5Padding、DESede/ECB/PKCS5Padding…
struct SymmetricCrypto {
  let algorithm: String, mode: String, padding: String
  let key: Data
  let iv: Data?

  init(_ t: String, key: Data, iv: Data?) {
    let p = t.split(separator: "/", omittingEmptySubsequences: false).map { String($0).trimmed.uppercased() }
    func part(_ i: Int, _ d: String) -> String { i < p.count && !p[i].isEmpty ? p[i] : d }
    algorithm = part(0, "AES")
    mode = part(1, "ECB")
    padding = part(2, "PKCS5PADDING")
    self.key = key
    self.iv = iv.flatMap { $0.isEmpty ? nil : $0 }
  }

  private var spec: (CCAlgorithm, Int, Data) {
    switch algorithm {
    case "DES": return (CCAlgorithm(kCCAlgorithmDES), 8, Self.fit(key, 8))
    case "DESEDE", "TRIPLEDES", "3DES":
      let k = key.count == 16 ? key + key.prefix(8) : key
      return (CCAlgorithm(kCCAlgorithm3DES), 8, Self.fit(k, 24))
    default:
      let n = key.count <= 16 ? 16 : key.count <= 24 ? 24 : 32
      return (CCAlgorithm(kCCAlgorithmAES), 16, Self.fit(key, n))
    }
  }

  static func fit(_ d: Data, _ n: Int) -> Data {
    d.count >= n ? Data(d.prefix(n)) : Data(d) + Data(count: n - d.count)
  }

  func encrypt(_ d: Data) -> Data { process(true, d) }
  func decrypt(_ d: Data) -> Data { process(false, d) }

  private func crypt(_ enc: Bool, _ data: Data, cbc: Bool, _ iv: Data?) -> Data {
    let (alg, bs, k) = spec
    var out = [UInt8](repeating: 0, count: data.count + bs)
    var moved = 0
    let kb = [UInt8](k), db = [UInt8](data), ib = [UInt8](iv ?? Data(count: bs))
    let st = CCCrypt(
      CCOperation(enc ? kCCEncrypt : kCCDecrypt), alg, CCOptions(cbc ? 0 : kCCOptionECBMode),
      kb, kb.count, ib, db, db.count, &out, out.count, &moved)
    return st == kCCSuccess ? Data(out.prefix(moved)) : Data()
  }

  private func process(_ enc: Bool, _ data: Data) -> Data {
    let bs = spec.1
    let ivb = Self.fit(iv ?? Data(), bs)
    if ["CFB", "OFB", "CTR"].contains(mode) { return stream(enc, data, ivb, bs) }
    var input = enc ? pad(data, bs) : data
    if input.count % bs != 0 { input = Self.fit(input, (input.count / bs + 1) * bs) }
    let out = crypt(enc, input, cbc: mode == "CBC", ivb)
    return enc ? out : unpad(out)
  }

  private func stream(_ enc: Bool, _ data: Data, _ iv: Data, _ bs: Int) -> Data {
    let d = [UInt8](data)
    var out = [UInt8](repeating: 0, count: d.count)
    var reg = [UInt8](iv)
    var off = 0
    while off < d.count {
      let ks = [UInt8](crypt(true, Data(reg), cbc: false, nil))
      guard ks.count == bs else { return Data() }
      let n = min(bs, d.count - off)
      for i in 0..<n { out[off + i] = d[off + i] ^ ks[i] }
      switch mode {
      case "CFB":
        let src = enc ? out : d
        reg = Array(src[off..<(off + n)]) + Array(ks[n...])
      case "OFB": reg = ks
      default:
        for i in stride(from: bs - 1, through: 0, by: -1) {
          reg[i] = reg[i] &+ 1
          if reg[i] != 0 { break }
        }
      }
      off += bs
    }
    return Data(out)
  }

  private func pad(_ d: Data, _ bs: Int) -> Data {
    if padding.hasPrefix("NOPADDING") { return d }
    let n = bs - d.count % bs
    if padding.hasPrefix("ZERO") { return n == bs ? d : d + Data(count: n) }
    return d + Data(repeating: UInt8(n), count: n)
  }

  private func unpad(_ d: Data) -> Data {
    guard let last = d.last, !padding.hasPrefix("NOPADDING") else { return d }
    if padding.hasPrefix("ZERO") {
      var end = d.count
      let b = [UInt8](d)
      while end > 0 && b[end - 1] == 0 { end -= 1 }
      return Data(b.prefix(end))
    }
    let n = Int(last)
    return n < 1 || n > d.count ? d : Data(d.prefix(d.count - n))
  }

  /// 密文字串：自動判斷 Hex 或 Base64
  static func decodeInput(_ v: Any?) -> Data {
    if let l = v as? [Any] { return Data(l.map { UInt8(truncatingIfNeeded: ($0 as? NSNumber)?.intValue ?? 0) }) }
    let s = JSON.text(v).trimmed
    if s.count % 2 == 0, s.matches("^[0-9a-fA-F]+$") { return Data(hexString: s) }
    return Data(looseBase64: s)
  }
}
