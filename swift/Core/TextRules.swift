import Foundation
import JavaScriptCore

/// 淨化規則，格式同 Legado
struct ReplaceRule: Identifiable, @unchecked Sendable {
  var id: Int
  var name = "", group = "", pattern = "", replacement = "", scope = ""
  var title = false, content = true, enabled = true, isRegex = false
  var order = 0
  /// 沒用到的欄位原樣留著
  private var raw: [String: Any] = [:]

  static func newId() -> Int { Int(Date().timeIntervalSince1970 * 1e6) }
  init() { id = Self.newId() }
  init(_ m: [String: Any]) {
    func flag(_ k: String, _ d: Bool) -> Bool {
      guard let v = m[k], !(v is NSNull) else { return d }
      return ["1", "true"].contains(JSON.text(v))
    }
    func n(_ k: String) -> Int? { (m[k] as? NSNumber)?.intValue }
    raw = m
    id = n("id") ?? Self.newId() + Int.random(in: 0..<100_000)
    name = JSON.text(m["name"])
    group = JSON.text(m["group"])
    pattern = JSON.text(m["pattern"])
    replacement = JSON.text(m["replacement"])
    scope = JSON.text(m["scope"])
    title = flag("scopeTitle", false)
    content = flag("scopeContent", true)
    enabled = flag("isEnabled", true)
    isRegex = flag("isRegex", false)
    order = n("order") ?? n("serialNumber") ?? 0
  }
  var json: [String: Any] {
    raw.merging([
      "id": id, "name": name, "group": group, "pattern": pattern, "replacement": replacement, "scope": scope, "scopeTitle": title, "scopeContent": content, "isEnabled": enabled,
      "isRegex": isRegex, "order": order,
    ] as [String: Any]) { $1 }
  }

  var scopes: [String] { scope.splitting("[,;，；\\n]").map(\.trimmed).filter { !$0.isEmpty } }
  enum Kind { case global, book, source }
  var kind: Kind { scopes.isEmpty ? .global : scopes.contains { $0.contains("://") } ? .source : .book }
  var groups: [String] { group.splitting("[,，]").map(\.trimmed).filter { !$0.isEmpty } }
  var regex: NSRegularExpression? { Rx.make(pattern, .anchorsMatchLines) }
  var valid: Bool { !isRegex || regex != nil }

  func applies(_ b: Book) -> Bool { scopes.isEmpty || scopes.contains { $0 == b.name || $0 == b.origin || ($0.contains("://") && b.origin.hasPrefix($0)) } }
  func apply(_ s: String) -> String {
    if pattern.isEmpty { return s }
    if !isRegex { return s.replacingOccurrences(of: pattern, with: replacement) }
    guard let regex else { return s }
    let r = replacement
    return s.replacing(regex) { g in r.replacing("\\$(\\d+)") { d in Int(d[1] ?? "").flatMap { $0 < g.count ? g[$0] ?? "" : nil } ?? d[0] ?? "" } }
  }
}

enum ReplaceRules {
  private static let cache = Locked<[ReplaceRule]?>(nil)
  static var all: [ReplaceRule] {
    cache.with { r in
      if let r { return r }
      let l = (Backup.rules("replaceRules") ?? []).map(ReplaceRule.init).filter { !$0.pattern.isEmpty }.enumerated().sorted { ($0.element.order, $0.offset) < ($1.element.order, $1.offset) }.map(\.element)
      r = l
      return l
    }
  }
  static func reload() { cache.with { $0 = nil } }
  static func save(_ l: [ReplaceRule]) {
    Backup.setRules("replaceRules", l.map(\.json))
    reload()
  }
  static func put(_ r: ReplaceRule) {
    var l = all
    if let i = l.firstIndex(where: { $0.id == r.id }) { l[i] = r } else { l.append(r) }
    save(l)
  }
  static func remove(_ ids: Set<Int>) { save(all.filter { !ids.contains($0.id) }) }
  static var groups: [String] {
    var seen = Set<String>()
    return all.flatMap(\.groups).filter { seen.insert($0).inserted }
  }

  /// 同編號或同名同規則的覆蓋；回傳匯入幾條，不是規則就是 0
  static func add(_ text: String) -> Int {
    let j = JSON.parse(text.trimmed), l = (j as? [Any] ?? [j as Any]).compactMap { $0 as? [String: Any] }.map(ReplaceRule.init).filter { !$0.pattern.isEmpty }
    if l.isEmpty { return 0 }
    var o = all
    for r in l { if let i = o.firstIndex(where: { $0.id == r.id || ($0.name == r.name && $0.pattern == r.pattern) }) { o[i] = r } else { o.append(r) } }
    save(o)
    return l.count
  }
  static func export(_ l: [ReplaceRule]) -> Data { (try? JSONSerialization.data(withJSONObject: l.map(\.json), options: [.prettyPrinted, .withoutEscapingSlashes])) ?? Data() }

  private static func active(_ b: Book) -> [ReplaceRule] { all.filter { $0.enabled && $0.applies(b) } }
  static func title(_ b: Book, _ t: String) -> String { active(b).filter(\.title).reduce(t) { $1.apply($0) } }

  static func content(_ b: Book, _ blocks: [Block], raw: Bool = false) -> [Block] {
    let rs = active(b).filter(\.content)
    if rs.isEmpty { return blocks }
    var out: [Block] = []
    var run: [String] = []
    func flush() {
      if run.isEmpty { return }
      let t = rs.reduce(run.joined(separator: "\n")) { $1.apply($0) }
      out += ChapterStore.blocks(raw ? t : HTMLText.lines(t), raw: raw)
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

/// TXT 目錄規則（相容 Legado 的 txtTocRule）：用正則找出章節標題來拆章
struct TxtTocRule: Identifiable, Sendable {
  var id: Int
  var name = "", rule = "", replacement = "", example = "", titleJs = ""
  var enabled = true

  init(id: Int = Int(Date().timeIntervalSince1970 * 1e6), name: String = "", rule: String = "", example: String = "") {
    self.id = id
    self.name = name
    self.rule = rule
    self.example = example
  }
  init(_ j: [String: Any]) {
    id = (j["id"] as? NSNumber)?.intValue ?? Int(Date().timeIntervalSince1970 * 1e6) + Int.random(in: 0..<100_000)
    name = JSON.text(j["name"])
    rule = JSON.text(j["rule"])
    replacement = JSON.text(j["replacement"])
    example = JSON.text(j["example"])
    titleJs = JSON.text(j["titleJs"])
    enabled = (j["enable"] as? Bool) ?? true
  }
  func json(_ n: Int) -> [String: Any] {
    var d: [String: Any] = ["id": id, "name": name, "rule": rule, "replacement": replacement, "example": example, "enable": enabled, "serialNumber": n]
    if !titleJs.isEmpty { d["titleJs"] = titleJs }
    return d
  }

  /// 沒有正則：按長度分段
  var bySize: Bool { rule.trimmed.isEmpty }
  var regex: NSRegularExpression? { bySize ? nil : Rx.make(rule, .anchorsMatchLines) }
  var valid: Bool { bySize || regex != nil }

  /// 找到的標題與位置；標題依 replacement、titleJs 改寫
  func titles(_ text: String) -> [(range: NSRange, title: String)] {
    guard let regex else { return [] }
    let ms = regex.matches(in: text, range: text.fullRange)
    var out: [(NSRange, String)] = []
    for m in ms {
      let g = m.strings(in: text), t = (g.first ?? nil)?.trimmed ?? ""
      if t.isEmpty { continue }
      out.append((m.range, replacement.isEmpty ? t : replacement.replacing("\\$(\\d)") { d in Int(d[1] ?? "").flatMap { $0 < g.count ? g[$0] : nil } ?? "" }.trimmed))
    }
    if titleJs.trimmed.isEmpty { return out }
    return out.map { r, t in (r, TxtTocRules.script(titleJs, t)) }
  }
}

enum TxtTocRules {
  static let builtin = TxtTocRule(
    id: 0, name: "內建（繁簡通用）",
    rule: "^[ \\t　]*(?:第[0-9０-９零〇一二两兩三四五六七八九十百千万萬]+[章节節回卷集部篇話话幕][^\\n]{0,30}|(?:chapter|Chapter|CHAPTER)\\s*\\d+[^\\n]{0,30}|(?:序章|序言|序|楔子|引子|前言|尾声|尾聲|后记|後記|终章|終章|番外)[^\\n]{0,24})[ \\t　]*$",
    example: "第一章 起點\n第十二回　終局\nChapter 3 Home")

  static var defaults: [TxtTocRule] {
    let u = ChineseConvert.bundle.url(forResource: "txt_toc_rules", withExtension: "json")
    return [builtin] + (u.flatMap { try? String(contentsOf: $0, encoding: .utf8) }.map(parse) ?? [])
  }
  static var all: [TxtTocRule] { Backup.rules("txtTocRules").map { sorted($0) } ?? defaults }
  static func save(_ l: [TxtTocRule]) { Backup.setRules("txtTocRules", l.enumerated().map { $1.json($0) }) }

  private static func sorted(_ l: [[String: Any]]) -> [TxtTocRule] {
    func n(_ m: [String: Any]) -> Int { (m["serialNumber"] as? NSNumber)?.intValue ?? 0 }
    return l.enumerated().sorted { (n($0.element), $0.offset) < (n($1.element), $1.offset) }.map { TxtTocRule($0.element) }
  }
  static func parse(_ t: String) -> [TxtTocRule] {
    let j = JSON.parse(t.trimmed)
    return sorted((j as? [Any] ?? [j as Any]).compactMap { $0 as? [String: Any] }.filter { $0["rule"] != nil || $0["name"] != nil })
  }
  /// 同名的覆蓋；回傳新增與更新數
  static func add(_ t: String) -> (Int, Int)? {
    let l = parse(t)
    if l.isEmpty { return nil }
    var o = all, a = 0, u = 0
    for var r in l {
      if let i = o.firstIndex(where: { $0.name == r.name }) {
        r.id = o[i].id
        o[i] = r
        u += 1
      } else {
        r.id = Int(Date().timeIntervalSince1970 * 1e6) + a
        o.append(r)
        a += 1
      }
    }
    save(o)
    return (a, u)
  }
  static func export() -> Data { (try? JSONSerialization.data(withJSONObject: all.enumerated().map { $1.json($0) }, options: [.prettyPrinted, .withoutEscapingSlashes])) ?? Data() }

  /// 在書的前段找到最多標題的那條（至少 2 個）
  static func pick(_ text: String) -> TxtTocRule? {
    let s = String(text.prefix(300_000)), l = all
    var best: TxtTocRule?, most = 1
    for r in l.isEmpty ? [builtin] : l where r.enabled {
      guard let re = r.regex else { continue }
      let n = re.numberOfMatches(in: s, range: s.fullRange)
      if n > most { (best, most) = (r, n) }
    }
    return best
  }

  /// 標題處理 JavaScript：result 是標題
  static func script(_ js: String, _ t: String) -> String {
    guard let c = JSContext() else { return t }
    c.setObject(t, forKeyedSubscript: "result" as NSString)
    let v = c.evaluateScript(js)
    guard let v, !v.isUndefined, !v.isNull, let s = v.toString()?.trimmed, !s.isEmpty else { return t }
    return s
  }
}
