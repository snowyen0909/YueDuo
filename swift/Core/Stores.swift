import Foundation

enum Paths {
  /// 測試時可換成暫存資料夾
  static var root: URL = {
    let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("yueduo")
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
  }()

  static func dir(_ name: String) -> URL {
    let u = root.appendingPathComponent(name)
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
  }
}

/// 延後合併寫檔，不在呼叫端的執行緒上做
final class JSONFile {
  private let name: String
  private static let queue = DispatchQueue(label: "yueduo.save", qos: .utility)
  private let pending = Locked(false)
  init(_ n: String) { name = n }

  func load() -> [String: Any] {
    guard let d = try? Data(contentsOf: Paths.root.appendingPathComponent(name)) else { return [:] }
    return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
  }

  func save(_ snapshot: @escaping () -> [String: Any]) {
    let already = pending.with { p -> Bool in
      let was = p
      p = true
      return was
    }
    if already { return }
    let url = Paths.root.appendingPathComponent(name)
    Self.queue.asyncAfter(deadline: .now() + 0.3) { [pending] in
      pending.with { $0 = false }
      if let d = try? JSONSerialization.data(withJSONObject: snapshot()) { try? d.write(to: url, options: .atomic) }
    }
  }
}

/// 持久化鍵值表：書源變數、登入資訊、cache.put
final class KvStore: @unchecked Sendable {
  static let shared = KvStore()
  private struct State {
    var data: [String: String] = [:]
    var expire: [String: Double] = [:]
  }
  private let file = JSONFile("kv.json")
  private let state: Locked<State>

  private init() {
    let j = file.load()
    state = Locked(State(data: j["data"] as? [String: String] ?? [:], expire: j["expire"] as? [String: Double] ?? [:]))
  }

  func get(_ k: String) -> String? {
    state.with { s in
      if let e = s.expire[k], e > 0, Date().timeIntervalSince1970 > e {
        s.data[k] = nil
        s.expire[k] = nil
      }
      return s.data[k]
    }
  }

  /// 備份還原：備份裡的值優先。到期時間在備份裡是毫秒
  func restore(_ j: [String: Any], skip: Set<String>) {
    let now = Date().timeIntervalSince1970
    let ex = j["expire"] as? [String: Any] ?? [:]
    state.with { s in
      for (k, v) in j["data"] as? [String: Any] ?? [:] where !skip.contains(k) {
        let e = ((ex[k] as? NSNumber)?.doubleValue ?? 0) / 1000
        if e > 0, e < now { continue }
        s.data[k] = JSON.text(v)
        s.expire[k] = e > 0 ? e : nil
      }
    }
    save()
  }

  func export() -> [String: Any] { state.with { ["data": $0.data, "expire": $0.expire.mapValues { Int($0 * 1000) }] } }

  private func save() { file.save { [state] in state.with { ["data": $0.data, "expire": $0.expire] } } }

  func all(_ prefix: String) -> [String: String] { state.with { $0.data.filter { $0.key.hasPrefix(prefix) } } }

  func put(_ k: String, _ v: String?, seconds: Int = 0) {
    state.with { s in
      s.data[k] = v
      s.expire[k] = v != nil && seconds > 0 ? Date().timeIntervalSince1970 + Double(seconds) : nil
    }
    save()
  }
}

/// 依主網域保存 Cookie（www.a.com 與 m.a.com 共用）
final class CookieStore: @unchecked Sendable {
  static let shared = CookieStore()
  private let file = JSONFile("cookies.json")
  private let jar: Locked<[String: [String: String]]>

  private init() { jar = Locked(file.load() as? [String: [String: String]] ?? [:]) }
  private func save() { file.save { [jar] in jar.with { $0 } } }

  private static let twoLevel: Set<String> = [
    "com.cn", "net.cn", "org.cn", "gov.cn", "edu.cn", "com.tw", "org.tw", "net.tw", "idv.tw", "com.hk", "org.hk", "net.hk",
    "co.jp", "co.uk", "org.uk", "co.kr", "com.au", "com.sg", "com.my",
  ]

  static func domain(_ url: String) -> String {
    let host = (url.groups("^(?:[a-zA-Z][\\w+.-]*://)?([^/:?#]+)")?[1] ?? url).lowercased()
    if host.matches("^[\\d.]+$") || !host.contains(".") { return host }
    let p = host.split(separator: ".").map(String.init)
    if p.count <= 2 { return host }
    let last2 = p.suffix(2).joined(separator: ".")
    return twoLevel.contains(last2) ? p.suffix(3).joined(separator: ".") : last2
  }

  static func parse(_ c: String) -> [String: String] {
    var out: [String: String] = [:]
    for part in c.split(separator: ";") {
      guard let i = part.firstIndex(of: "="), i != part.startIndex else { continue }
      let k = String(part[..<i]).trimmed
      if ["path", "domain", "expires", "max-age", "samesite"].contains(k.lowercased()) { continue }
      out[k] = String(part[part.index(after: i)...]).trimmed
    }
    return out
  }

  static func format(_ m: [String: String]) -> String {
    m.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
  }
  static func merge(_ a: String, _ b: String) -> String { format(parse(a).merging(parse(b)) { $1 }) }

  func restore(_ j: [String: Any]) {
    jar.with { x in
      for (d, v) in j {
        let c = (v as? [String: Any])?.mapValues { JSON.text($0) } ?? (v as? String).map(Self.parse) ?? [:]
        if !c.isEmpty { x[d, default: [:]].merge(c) { $1 } }
      }
    }
    save()
  }
  func export() -> [String: Any] { jar.with { $0 } }

  func get(_ url: String) -> String { Self.format(jar.with { $0[Self.domain(url)] ?? [:] }) }
  func key(_ url: String, _ k: String) -> String { jar.with { $0[Self.domain(url)]?[k] } ?? "" }
  func set(_ url: String, _ c: String) {
    jar.with { $0[Self.domain(url), default: [:]].merge(Self.parse(c)) { $1 } }
    save()
  }
  func replace(_ url: String, _ c: String) {
    jar.with { $0[Self.domain(url)] = Self.parse(c) }
    save()
  }
  func remove(_ url: String) {
    jar.with { $0[Self.domain(url)] = nil }
    save()
  }

  /// URLSession 會把多個 Set-Cookie 用逗號接成一個字串
  func saveResponse(_ url: String, _ header: String?) {
    guard let header, !header.isEmpty else { return }
    jar.with { j in
      var m = j[Self.domain(url)] ?? [:]
      for one in header.splitting(",(?=\\s*[^\\s=;,]+=)") {
        let first = one.split(separator: ";").first.map(String.init) ?? ""
        guard let i = first.firstIndex(of: "="), i != first.startIndex else { continue }
        let k = String(first[..<i]).trimmed, v = String(first[first.index(after: i)...]).trimmed
        let expired = v.isEmpty || v.lowercased() == "deleted" || one.matches("max-age\\s*=\\s*(0|-\\d+)\\b", .caseInsensitive)
        m[k] = expired ? nil : v
      }
      j[Self.domain(url)] = m.isEmpty ? nil : m
    }
    save()
  }
}
