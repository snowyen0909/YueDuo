import Foundation
import SwiftSoup

/// 規則裡的一般片段與 JS 片段
struct RulePiece {
  let text: String
  let isJs: Bool

  /// 沒有 JS 時回傳 nil
  static func split(_ rule: String) -> [RulePiece]? {
    guard rule.range(of: "js", options: .caseInsensitive) != nil,
      let r = Rx.make("<js>([\\s\\S]*?)</js>|@js:([\\s\\S]*)$", .caseInsensitive)
    else { return nil }
    let ms = r.matches(in: rule, range: rule.fullRange)
    if ms.isEmpty { return nil }
    var out: [RulePiece] = []
    var last = 0
    for m in ms {
      let t = rule.ns.substring(with: NSRange(location: last, length: m.range.location - last)).trimmed
      if !t.isEmpty { out.append(RulePiece(text: t, isJs: false)) }
      let g = m.strings(in: rule)
      out.append(RulePiece(text: g[1] ?? g[2] ?? "", isJs: true))
      last = m.range.location + m.range.length
    }
    let tail = rule.ns.substring(from: last).trimmed
    if !tail.isEmpty { out.append(RulePiece(text: tail, isJs: false)) }
    return out
  }
}

/// Legado 書源規則：預設語法、@css:、@json:／$.、XPath、&& || %%、##正則##替換、{{ }}、JS 串接。
/// 只能在建立它的 ScriptWorker 執行緒上使用。
final class AnalyzeRule {
  var baseUrl: String
  let source: BookSource?
  let script: ScriptWorker
  var book: Book?
  var chapter: BookChapter?
  var key: String?
  var page: Int?
  var nextChapterUrl: String?
  /// 腳本改了 book.type 時記在這裡（子規則共用）
  final class Out { var type: Int? }
  let out: Out

  private var root: Any?
  private var raw: String?  // 原始文字：JS 的 result 用這個
  private var isJson = false

  init(_ content: Any?, baseUrl: String, source: BookSource?, script: ScriptWorker, parent: AnalyzeRule? = nil) {
    self.baseUrl = baseUrl
    self.source = source
    self.script = script
    out = parent?.out ?? Out()
    book = parent?.book
    chapter = parent?.chapter
    key = parent?.key
    page = parent?.page
    nextChapterUrl = parent?.nextChapterUrl
    setContent(content)
  }

  func child(_ c: Any?) -> AnalyzeRule { AnalyzeRule(c, baseUrl: baseUrl, source: source, script: script, parent: self) }

  func setContent(_ c: Any?) {
    raw = c as? String
    isJson = false
    if let s = raw {
      let t = s.trimmed
      if t.hasPrefix("{") || t.hasPrefix("["), let j = JSON.parse(s) {
        root = j
        isJson = true
      } else {
        root = nil  // 用到 HTML 規則時才解析，純 JS 規則不必付這個成本
      }
    } else {
      root = c
      isJson = !(c is Node)
    }
  }

  private var node: Node? {
    if root == nil, let r = raw { root = try? HTMLText.parse(r) }
    return root as? Node
  }
  private var jsInput: Any? { raw ?? root }

  // MARK: 對外

  func getElements(_ rule: String) -> [Any] {
    var rule = rule.trimmed
    if rule.isEmpty { return [] }
    var reverse = false
    if rule.hasPrefix("-") {
      reverse = true
      rule.removeFirst()
    } else if rule.hasPrefix("+") {
      rule.removeFirst()
    }
    var out: [Any]
    if let p = RulePiece.split(rule) {
      out = Self.elements(pipeline(p, elements: true))
    } else {
      let (parts, op) = Self.splitTop(rule)
      var rs: [[Any]] = []
      for part in parts {
        let r = elementsSingle(part.trimmed)
        if !r.isEmpty {
          rs.append(r)
          if op == "||" { break }
        }
      }
      out = Self.combine(rs, op)
    }
    return reverse ? out.reversed() : out
  }

  func getString(_ rule: String, isUrl: Bool = false) -> String {
    let l = getStringList(rule, isUrl: isUrl)
    return isUrl ? l.first ?? "" : l.joined(separator: "\n").trimmed
  }

  func getStringList(_ r: String, isUrl: Bool = false) -> [String] {
    var rule = r.trimmed
    if rule.isEmpty { return [] }
    var values: [String]
    if let p = RulePiece.split(rule) {
      values = Self.strings(pipeline(p, elements: false))
      return isUrl ? absolutize(values) : values
    }
    let rx = RegexPart(rule)
    rule = rx.rule
    if rule.contains("{{"), rule.contains("}}") {
      values = [template(rule)]
    } else if isJson, rule.contains("{$"), !rule.hasPrefix("$") {
      values = [
        rule.replacing("\\{(\\$[^{}]+)\\}") { g in JSONPath.read(self.root, g[1] ?? "").flatMap(Self.strings).joined(separator: ",") }
      ]
    } else {
      let (parts, op) = Self.splitTop(rule)
      var rs: [[String]] = []
      for part in parts {
        let r = stringsSingle(part.trimmed).filter { !$0.isEmpty }
        if !r.isEmpty {
          rs.append(r)
          if op == "||" { break }
        }
      }
      values = Self.combine(rs, op)
    }
    values = values.map(rx.apply)
    return isUrl ? absolutize(values) : values
  }

  private func absolutize(_ v: [String]) -> [String] {
    v.flatMap { $0.components(separatedBy: "\n") }.map(\.trimmed)
      .filter { !$0.isEmpty && $0 != "#" && !$0.matches("^(javascript|about|mailto|tel):", .caseInsensitive) }
      .map { URLText.absolute(baseUrl, $0) }
  }

  // MARK: JS

  func eval(_ code: String, _ result: Any?) -> Any? { script.context(source).eval(code, result: result, baseUrl: baseUrl, rule: self) }

  private func pipeline(_ ps: [RulePiece], elements: Bool) -> Any? {
    var cur = jsInput
    for (i, p) in ps.enumerated() {
      if p.isJs {
        cur = eval(p.text, cur)
        continue
      }
      let r = i == 0 ? self : child(cur)
      if elements, i == ps.count - 1 { return r.getElements(p.text) }
      let l = r.getStringList(p.text)
      cur = l.count == 1 ? l[0] : l.isEmpty ? "" : l
    }
    return cur
  }

  private func template(_ rule: String) -> String {
    rule.replacing("\\{\\{([\\s\\S]*?)\\}\\}") { g in
      let e = (g[1] ?? "").trimmed
      if e.hasPrefix("@") || e.hasPrefix("$.") || e.hasPrefix("$[") || e.hasPrefix("//") { return self.getString(e) }
      return Self.strings(self.eval(e, self.jsInput)).joined(separator: "\n")
    }
  }

  static func strings(_ v: Any?) -> [String] {
    switch v {
    case nil, is NSNull: return []
    case let l as [Any]: return l.flatMap { strings($0) }
    case let n as Node: return [(try? n.outerHtml()) ?? ""]
    default:
      let s = JSON.text(v)
      return s.isEmpty ? [] : [s]
    }
  }

  static func elements(_ v: Any?) -> [Any] {
    switch v {
    case nil, is NSNull: return []
    case let l as [Any]: return l
    case let s as String:
      if s.trimmed.isEmpty { return [] }
      if s.trimmed.hasPrefix("["), let l = JSON.parse(s) as? [Any] { return l }
      return [s]
    default: return [v!]
    }
  }

  // MARK: 分派

  private enum Mode { case def, css, json, xpath }
  private func mode(_ r: String) -> Mode {
    let l = r.prefix(8).lowercased()
    if l.hasPrefix("@css:") { return .css }
    if l.hasPrefix("@json:") || r.hasPrefix("$.") || r.hasPrefix("$[") || r == "$" { return .json }
    if l.hasPrefix("@xpath:") || r.hasPrefix("/") { return .xpath }
    return isJson ? .json : .def
  }

  private func xpath(_ r: String) -> [(html: String, text: String)] {
    let xp = r.lowercased().hasPrefix("@xpath:") ? r.dropPrefix(7).trimmed : r
    guard let h = raw ?? node.flatMap({ try? $0.outerHtml() }) else { return [] }
    return XPathQuery.run(h, xp)
  }

  private func elementsSingle(_ rule: String) -> [Any] {
    switch mode(rule) {
    case .css: return node.map { Self.select($0, rule.dropPrefix(5).trimmed) } ?? []
    case .json:
      let r = JSONPath.read(root, rule)
      // 整份就是清單時，`$` 指的是裡面每一項
      return r.count == 1 ? r[0] as? [Any] ?? r : r
    case .xpath: return xpath(rule).map { $0.html }
    case .def:
      guard let n = node else { return [] }
      return walk(n, rule.components(separatedBy: "@"))
    }
  }

  private func stringsSingle(_ rule: String) -> [String] {
    switch mode(rule) {
    case .xpath: return xpath(rule).map { $0.text }
    case .json: return JSONPath.read(root, rule).flatMap { Self.strings($0) }
    case .css:
      let b = rule.dropPrefix(5).trimmed
      let at = b.lastIndex(of: "@")
      let sel = at.map { String(b[..<$0]) } ?? b
      let attr = at.map { String(b[b.index(after: $0)...]) } ?? "text"
      return node.map { Self.select($0, sel).map { Self.attr($0, attr) } } ?? []
    case .def:
      guard let n = node else { return Self.strings(root) }
      var segs = rule.components(separatedBy: "@")
      let attr = segs.removeLast().trimmed
      return walk(n, segs).map { Self.attr($0, attr) }
    }
  }

  private func walk(_ n: Node, _ segs: [String]) -> [Node] {
    var cur = [n]
    for s in segs where !s.trimmed.isEmpty { cur = cur.flatMap { segment($0, s.trimmed) } }
    return cur
  }

  // MARK: 預設語法

  private func segment(_ n: Node, _ seg: String) -> [Node] {
    var base = seg
    var index: ((Int) -> [Int])?
    var exclude = false
    if seg.hasSuffix("]"), let i = seg.lastIndex(of: "["), String(seg[seg.index(after: i)...].dropLast()).matches("^!?[\\s\\d:,\\-]+$") {
      base = String(seg[..<i])
      var spec = String(seg[seg.index(after: i)...].dropLast()).trimmed
      if spec.hasPrefix("!") {
        exclude = true
        spec.removeFirst()
      }
      index = { Self.range(spec, $0) }
    } else if let g = seg.groups("^(.*?)([.!])(-?\\d+(?::-?\\d+)*)$"), let b = g[1],
      b.contains(".") || b == "children" || !["class", "id", "tag", "text"].contains(b)
    {
      base = b
      exclude = g[2] == "!"
      let idx = (g[3] ?? "").components(separatedBy: ":").compactMap { Int($0) }
      index = { len in idx.map { $0 < 0 ? len + $0 : $0 } }
    }
    let dot = base.firstIndex(of: ".")
    let type = dot.map { $0 > base.startIndex ? String(base[..<$0]) : base } ?? base
    let name = dot.map { $0 > base.startIndex ? String(base[base.index(after: $0)...]) : "" } ?? ""
    let el = n as? Element
    let found: [Node]
    switch type {
    case "class":
      let cs = name.split(whereSeparator: \.isWhitespace)
      found = cs.isEmpty ? [] : Self.select(n, cs.map { "." + $0.description.replacing("([^\\w-])") { "\\" + ($0[1] ?? "") } }.joined())
    case "tag": found = (try? el?.getElementsByTag(name).array()) ?? []
    case "id": found = Self.select(n, "[id=\"\(name)\"]")
    case "text": found = (try? el?.getElementsContainingOwnText(name).array()) ?? []
    case "children": found = el?.children().array() ?? []
    default: found = base.isEmpty ? [n] : Self.select(n, base)
    }
    guard let index else { return found }
    let ids = index(found.count)
    if exclude {
      let ex = Set(ids)
      return found.enumerated().filter { !ex.contains($0.offset) }.map(\.element)
    }
    return ids.filter(found.indices.contains).map { found[$0] }
  }

  private static func range(_ spec: String, _ len: Int) -> [Int] {
    spec.components(separatedBy: ",").map(\.trimmed).filter { !$0.isEmpty }.flatMap { p -> [Int] in
      func norm(_ s: String, _ d: Int) -> Int { Int(s.trimmed).map { $0 < 0 ? len + $0 : $0 } ?? d }
      guard p.contains(":") else { return [norm(p, 0)] }
      let q = p.components(separatedBy: ":")
      let a = norm(q[0], 0), b = min(norm(q[1], len - 1), len), step = max(abs(q.count > 2 ? Int(q[2].trimmed) ?? 1 : 1), 1)
      return Array(stride(from: a, through: b, by: a <= b ? step : -step))
    }
  }

  static func select(_ n: Node, _ css: String) -> [Node] {
    guard let e = n as? Element else { return [] }
    return (try? e.select(css).array()) ?? []
  }

  static func attr(_ n: Node, _ a: String) -> String {
    let e = (n as? Document)?.body() ?? n as? Element
    switch a {
    case "text": return (try? e?.text()) ?? (n as? TextNode)?.text() ?? ""
    case "textNodes": return e?.textNodes().map { $0.text().trimmed }.filter { !$0.isEmpty }.joined(separator: "\n") ?? ""
    case "ownText": return e?.ownText().trimmed ?? ""
    case "html":
      guard let e, let c = e.copy() as? Element else { return "" }
      _ = try? c.select("script,style").remove()
      return (try? c.outerHtml()) ?? ""
    case "all": return (try? n.outerHtml()) ?? ""
    default: return (try? e?.attr(a)) ?? ""
    }
  }

  // MARK: 工具

  private static func splitTop(_ r: String) -> ([String], String) {
    for op in ["&&", "||", "%%"] where r.contains(op) {
      let p = splitOutside(Array(r), Array(op))
      if p.count > 1 { return (p, op) }
    }
    return ([r], "")
  }

  /// 依運算子切開，忽略括號與引號裡的內容
  private static func splitOutside(_ s: [Character], _ op: [Character]) -> [String] {
    var out: [String] = []
    var depth = 0, last = 0, i = 0
    var q: Character?
    while i < s.count {
      let c = s[i]
      if let k = q {
        if c == k, i == 0 || s[i - 1] != "\\" { q = nil }
      } else if c == "\"" || c == "'" {
        q = c
      } else if "[({".contains(c) {
        depth += 1
      } else if "])}".contains(c) {
        depth -= 1
      } else if depth == 0, c == op[0], i + 1 < s.count, s[i + 1] == op[1] {
        out.append(String(s[last..<i]))
        i += 2
        last = i
        continue
      }
      i += 1
    }
    out.append(String(s[last...]))
    return out
  }

  private static func combine<T>(_ rs: [[T]], _ op: String) -> [T] {
    guard op == "%%" else { return rs.flatMap { $0 } }
    return (0..<(rs.map(\.count).max() ?? 0)).flatMap { i in rs.compactMap { i < $0.count ? $0[i] : nil } }
  }
}

/// 規則尾端的 `##正則##替換`（`###` 結尾＝只取第一個）
struct RegexPart {
  let rule: String
  private var re: NSRegularExpression?
  private var repl = ""
  private var firstOnly = false

  init(_ r: String) {
    guard r.contains("##"), let i = Self.find(r) else {
      rule = r
      return
    }
    rule = r.ns.substring(to: i)
    var tail = r.ns.substring(from: i + 2)
    if tail.hasSuffix("###") {
      firstOnly = true
      tail = String(tail.dropLast(3))
    }
    let j = Self.find(tail)
    repl = j.map { tail.ns.substring(from: $0 + 2) } ?? ""
    re = Rx.make(j.map { tail.ns.substring(to: $0) } ?? tail, [.anchorsMatchLines, .dotMatchesLineSeparators])
  }

  /// 找 ##，略過 {{ }} 裡面的
  private static func find(_ s: String) -> Int? {
    let c = Array(s.utf16)
    var depth = 0, k = 0
    while k + 1 < c.count {
      if c[k] == 123, c[k + 1] == 123 {
        depth += 1
        k += 2
      } else if c[k] == 125, c[k + 1] == 125, depth > 0 {
        depth -= 1
        k += 2
      } else if depth == 0, c[k] == 35, c[k + 1] == 35 {
        return k
      } else {
        k += 1
      }
    }
    return nil
  }

  func apply(_ s: String) -> String {
    guard let re else { return s }
    let expand: ([String?]) -> String = { g in
      self.repl.replacing("\\$(\\d)") { d in
        let n = Int(d[1] ?? "") ?? 0
        return n < g.count ? g[n] ?? "" : ""
      }
    }
    if firstOnly { return re.firstMatch(in: s, range: s.fullRange).map { expand($0.strings(in: s)) } ?? "" }
    return s.replacing(re, expand)
  }
}

enum HTMLText {
  static func parse(_ h: String) throws -> Document {
    let d = try SwiftSoup.parse(h)
    d.outputSettings().prettyPrint(pretty: false)
    return d
  }

  /// 正文 HTML → 一行一段的文字
  static func format(_ html: String) -> String { format(html, images: nil) }

  /// [images] 給了這頁的網址時，插圖留成獨立一行的 <img src="…">
  static func format(_ html: String, images base: String?) -> String {
    var html = base == nil ? html : ParaComments.preprocess(html)
    var pics: [String] = []
    if let base, html.contains("<img") {
      for (tag, src) in Self.images(html) {
        // 段評圖示之類的（data: 圖、帶點擊動作或當文字排的小圖）不是插圖
        let skip = !src.contains("/") || src.hasPrefix("data:") || src.matches("[\"'](js|click)[\"']\\s*:|[\"']style[\"']\\s*:\\s*[\"']text", .caseInsensitive)
        if !skip { pics.append(URLText.absolute(base, AnalyzedURL.splitOptions(src)?.0 ?? src)) }
        html = html.replacingOccurrences(of: tag, with: skip ? "" : "\n\u{E002}\(pics.count - 1)\u{E003}\n")
      }
    }
    let s = html.removing("<(script|style)[\\s\\S]*?</\\1>", .caseInsensitive)
      .replacing("<br\\s*/?>|</?(p|div|h\\d|li|tr|section|article|blockquote)(\\s[^>]*)?>", .caseInsensitive) { _ in "\n" }
      .removing("<!--[\\s\\S]*?-->").removing("<[^>]+>")
    let t = lines((try? Entities.unescape(s)) ?? s)
    return pics.isEmpty ? t : t.replacing("\u{E002}(\\d+)\u{E003}") { Int($0[1] ?? "").map { "<img src=\"\(pics[$0])\">" } ?? "" }
  }

  static func imageTags(_ html: String) -> [(String, String)] { images(html, all: true) }

  /// 所有 <img> 標籤和圖片網址（延遲載入的屬性優先；網址可能帶 `,{"headers":…}`）
  static func images(_ html: String, all: Bool = false) -> [(String, String)] {
    var out: [(String, String)] = []
    _ = html.replacing("<img(?:[^>\"']|\"[^>]*?\\}\\s*\"|\"[^\"]*\"|'[^>]*?\\}\\s*'|'[^']*')*>", .caseInsensitive) { g in
      let tag = g[0] ?? ""
      func attr(_ n: String) -> String? {
        tag.groups("\\s(?:\(n))\\s*=\\s*(?:\"([^\"]*?,\\s*\\{[\\s\\S]*?\\})\\s*\"\\s*(?=[/>\\s])|'([^']*?,\\s*\\{[\\s\\S]*?\\})\\s*'\\s*(?=[/>\\s])|\"([^\"]*)\"|'([^']*)')", .caseInsensitive)?
          .dropFirst().compactMap { $0 }.first { !$0.isEmpty }
      }
      if all { out.append((tag, "")) } else if let s = attr("data-original|data-src|data-lazy") ?? attr("src"), !s.hasPrefix("data:image/gif") { out.append((tag, s.replacingOccurrences(of: "&amp;", with: "&"))) }
      return ""
    }
    return out
  }

  /// 去頭尾空白（含全形）、空行；縮排由排版處理
  static func lines(_ s: String) -> String {
    let ws = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{3000}\u{00A0}\u{200B}\u{FEFF}"))
    return s.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: ws) }.filter { !$0.isEmpty }.joined(separator: "\n")
  }
}
