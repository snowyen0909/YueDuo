import Foundation

/// 書源用得到的 JSONPath：.a、['a']、[0]、[-1]、[1:3]、[*]、.*、..a、[0,2]、[?(@.x == 'y')]
enum JSONPath {
  static func read(_ root: Any?, _ rule: String) -> [Any] {
    var p = rule.trimmed
    if p.lowercased().hasPrefix("@json:") { p = p.dropPrefix(6).trimmed }
    if !p.hasPrefix("$") { p = p.hasPrefix("[") ? "$" + p : "$." + p }
    guard let root else { return [] }
    var cur: [Any] = [root]
    let c = Array(p)
    var i = 1
    func name() -> String {
      let s = i
      while i < c.count, c[i] != ".", c[i] != "[" { i += 1 }
      return String(c[s..<i])
    }
    while i < c.count {
      if c[i] == "." {
        i += 1
        if i < c.count, c[i] == "." {
          i += 1
          let all = cur.flatMap(descend)
          if i < c.count, c[i] == "[" {
            cur = all
          } else {
            let n = name()
            cur = n == "*" ? all.flatMap(children) : all.compactMap { ($0 as? [String: Any])?[n] }
          }
          continue
        }
        let n = name()
        if n.isEmpty { continue }
        if n == "*" {
          cur = cur.flatMap(children)
        } else if n == "length()" {
          cur = cur.map { ($0 as? [Any])?.count ?? ($0 as? [String: Any])?.count ?? JSON.text($0).count }
        } else {
          cur = cur.compactMap { ($0 as? [String: Any])?[n] }
        }
      } else if c[i] == "[" {
        guard let e = close(c, i) else { return [] }
        let inner = String(c[(i + 1)..<e]).trimmed
        i = e + 1
        cur = cur.flatMap { bracket($0, inner) }
      } else {
        // 少了點的寫法（$data）
        let n = name()
        cur = cur.compactMap { ($0 as? [String: Any])?[n] }
      }
    }
    let out = cur.filter { !($0 is NSNull) }
    // 單一陣列結果直接展開（與 Jayway 相同）
    if out.count == 1, let l = out[0] as? [Any] { return l.filter { !($0 is NSNull) } }
    return out
  }

  private static func close(_ c: [Character], _ from: Int) -> Int? {
    var depth = 0
    var q: Character?
    for i in from..<c.count {
      if let k = q {
        if c[i] == k, c[i - 1] != "\\" { q = nil }
      } else if c[i] == "'" || c[i] == "\"" {
        q = c[i]
      } else if c[i] == "[" {
        depth += 1
      } else if c[i] == "]" {
        depth -= 1
        if depth == 0 { return i }
      }
    }
    return nil
  }

  private static func children(_ v: Any) -> [Any] { (v as? [Any]) ?? (v as? [String: Any]).map { Array($0.values) } ?? [] }
  private static func descend(_ v: Any) -> [Any] { [v] + children(v).flatMap(descend) }

  private static func bracket(_ v: Any, _ s: String) -> [Any] {
    if s == "*" { return children(v) }
    if s.hasPrefix("?") {
      var e = s.dropPrefix(1).trimmed
      if e.hasPrefix("("), e.hasSuffix(")") { e = String(e.dropFirst().dropLast()) }
      return children(v).filter { test($0, e) }
    }
    if s.hasPrefix("'") || s.hasPrefix("\"") {
      let keys = s.components(separatedBy: ",").map { $0.trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "'\"")) }
      return keys.compactMap { (v as? [String: Any])?[$0] }
    }
    guard let l = v as? [Any] else { return [] }
    if s.contains(":") {
      let p = s.components(separatedBy: ":").map { Int($0.trimmed) }
      func norm(_ x: Int?, _ d: Int) -> Int { min(max(x.map { $0 < 0 ? l.count + $0 : $0 } ?? d, 0), l.count) }
      let a = norm(p[0], 0), b = norm(p[1], l.count)
      return a < b ? stride(from: a, to: b, by: max(p.count > 2 ? p[2] ?? 1 : 1, 1)).map { l[$0] } : []
    }
    return s.components(separatedBy: ",").compactMap { Int($0.trimmed) }.compactMap { n in
      let i = n < 0 ? l.count + n : n
      return l.indices.contains(i) ? l[i] : nil
    }
  }

  private static func test(_ v: Any, _ e: String) -> Bool {
    for or in [e.components(separatedBy: "||")] where or.count > 1 { return or.contains { test(v, $0.trimmed) } }
    for and in [e.components(separatedBy: "&&")] where and.count > 1 { return and.allSatisfy { test(v, $0.trimmed) } }
    func value(_ t: String) -> Any? {
      if t.hasPrefix("@") { return t == "@" ? v : read(v, "$" + t.dropFirst()).first }
      if t.hasPrefix("'") || t.hasPrefix("\"") { return String(t.dropFirst().dropLast()) }
      return JSON.parse(t) ?? t
    }
    guard let g = e.groups("^(.+?)\\s*(==|!=|<=|>=|=~|<|>)\\s*(.+)$") else { return value(e.trimmed) != nil }
    let a = value((g[1] ?? "").trimmed)
    let rt = (g[3] ?? "").trimmed
    if g[2] == "=~" { return JSON.text(a).matches(rt.trimmingCharacters(in: CharacterSet(charactersIn: "/"))) }
    let b = value(rt)
    if let x = a as? NSNumber, let y = b as? NSNumber, !JSON.isBool(x) {
      switch g[2] {
      case "==": return x == y
      case "!=": return x != y
      case "<": return x.doubleValue < y.doubleValue
      case ">": return x.doubleValue > y.doubleValue
      case "<=": return x.doubleValue <= y.doubleValue
      default: return x.doubleValue >= y.doubleValue
      }
    }
    return (JSON.text(a) == JSON.text(b)) == (g[2] == "==")
  }
}
