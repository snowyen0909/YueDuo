import Foundation
import SwiftSoup

/// 閱讀（Legado）的訂閱源；沒寫 ruleArticles 的就是一般 RSS／Atom
struct RssSource: Identifiable, @unchecked Sendable {
  var raw: [String: Any]
  func str(_ k: String) -> String { JSON.text(raw[k]) }
  var id: String { url }
  var url: String { str("sourceUrl") }
  var name: String { filled(raw["sourceName"]) ?? url }
  var icon: String { str("sourceIcon") }
  var group: String { str("sourceGroup") }
  var single: Bool { raw["singleUrl"] as? Bool ?? false }
  var enabled: Bool {
    get { raw["enabled"] as? Bool ?? true }
    set { raw["enabled"] = newValue }
  }
  /// 用書源的引擎跑訂閱源
  var source: BookSource {
    var m: [String: Any] = ["bookSourceUrl": url, "bookSourceName": name, "bookSourceGroup": group, "enabledCookieJar": raw["enabledCookieJar"] ?? true]
    for k in ["header", "jsLib", "loginUrl", "loginUi", "loginCheckJs"] { if let v = raw[k], !(v is NSNull) { m[k] = v } }
    return BookSource(m)
  }
  static func parse(_ t: String) -> [RssSource] {
    let v = JSON.parse(t.replacingOccurrences(of: "\u{FEFF}", with: "").trimmed)
    return ((v as? [Any]) ?? v.map { [$0] } ?? []).compactMap { $0 as? [String: Any] }.filter { $0["sourceUrl"] != nil && $0["bookSourceUrl"] == nil }.map { RssSource(raw: $0) }.filter { !$0.url.isEmpty }
  }

  static var all: [RssSource] { (Backup.rules("rssSources") ?? []).map { RssSource(raw: $0) } }
  static func save(_ l: [RssSource]) { Backup.setRules("rssSources", l.map(\.raw)) }
  /// 回傳（新增, 更新）
  @discardableResult
  static func add(_ l: [RssSource]) -> (Int, Int) {
    var a = all, n = 0
    for s in l { if let i = a.firstIndex(where: { $0.url == s.url }) { a[i] = s } else {
      a.append(s)
      n += 1
    } }
    save(a)
    return (n, l.count - n)
  }
}

struct RssArticle: Identifiable, Sendable {
  var title = "", link = "", date = "", text = "", image = ""
  var id: String { link + "|" + title }
}

struct RssEngine: Sendable {
  let s: RssSource
  private static let worker = ScriptWorker("rss")

  /// 一行一個「名稱::網址」，也可以是 JS 算出來的
  func sorts() async throws -> [(name: String, url: String)] {
    var t = s.str("sortUrl").trimmed
    if let l = RulePiece.split(t) {
      let v: Any? = try await Self.worker.run { w in
        var cur: Any? = ""
        for p in l { cur = p.isJs ? w.context(s.source).eval(p.text, result: cur, baseUrl: s.url) : p.text }
        return cur
      }
      t = (v as? [Any])?.map { JSON.text($0) }.joined(separator: "\n") ?? JSON.text(v)
    }
    let out = t.splitting("\\n|&&").map(\.trimmed).filter { !$0.isEmpty }.map { l -> (name: String, url: String) in
      guard let r = l.range(of: "::") else { return (s.name, l) }
      return (String(l[..<r.lowerBound]).trimmed, String(l[r.upperBound...]).trimmed)
    }
    return out.isEmpty ? [(s.name, s.url)] : out
  }

  /// 回傳（文章, 下一頁網址）
  func articles(_ url: String, page: Int) async throws -> ([RssArticle], String?) {
    let src = s.source
    let req = try await Self.worker.run { AnalyzedURL(url, baseUrl: s.url, page: page, source: src, script: $0) }
    let res = try await req.send()
    var rule = s.str("ruleArticles").trimmed
    if rule.isEmpty { return (Self.feed(res.body, res.url), nil) }
    let reverse = rule.hasPrefix("-")
    if reverse || rule.hasPrefix("+") { rule.removeFirst() }
    return try await Self.worker.run { w in
      let a = AnalyzeRule(res.body, baseUrl: res.url, source: src, script: w)
      let l = a.getElements(rule).compactMap { e -> RssArticle? in
        let c = a.child(e)
        var x = RssArticle(title: c.getString(s.str("ruleTitle")), link: c.getString(s.str("ruleLink"), isUrl: true))
        if x.title.isEmpty, x.link.isEmpty { return nil }
        x.date = c.getString(s.str("rulePubDate"))
        x.text = Self.plain(c.getString(s.str("ruleDescription")))
        if !s.str("ruleImage").isEmpty { x.image = c.getString(s.str("ruleImage"), isUrl: true) }
        return x
      }
      let np = s.str("ruleNextPage").trimmed
      var next: String?
      if np.uppercased() == "PAGE" { next = url.contains("{{page") || url.contains("<") ? url : nil } else if !np.isEmpty {
        let n = a.getString(np, isUrl: true)
        if !n.isEmpty, n != res.url { next = n }
      }
      return (reverse ? l.reversed() : l, next)
    }
  }

  func content(_ a: RssArticle) async throws -> String {
    let src = s.source, rule = s.str("ruleContent")
    let req = try await Self.worker.run { AnalyzedURL(a.link, baseUrl: s.url, source: src, script: $0) }
    let res = try await req.send()
    return try await Self.worker.run { AnalyzeRule(res.body, baseUrl: res.url, source: src, script: $0).getString(rule) }
  }

  static func plain(_ h: String) -> String {
    let t = h.replacing("<[^>]+>") { _ in " " }
    return ((try? Entities.unescape(t)) ?? t).replacing("\\s+") { _ in " " }.trimmed
  }

  static func feed(_ body: String, _ base: String) -> [RssArticle] {
    guard let doc = try? SwiftSoup.parse(body.trimmed, base, Parser.xmlParser()) else { return [] }
    let nodes = (try? doc.getAllElements().array()) ?? []
    func named(_ e: Element, _ n: String) -> Element? { ((try? e.getAllElements().array()) ?? []).first { $0 !== e && $0.tagName().lowercased() == n } }
    func text(_ e: Element, _ l: [String]) -> String {
      for n in l { if let t = filled(try? named(e, n)?.text()) { return t } }
      return ""
    }
    func image(_ e: Element, _ html: String) -> String {
      for x in (try? e.getAllElements().array()) ?? [] {
        let n = x.tagName().lowercased(), t = (try? x.attr("type")) ?? "", m = (try? x.attr("medium")) ?? ""
        if n == "media:thumbnail" || (n == "enclosure" && t.hasPrefix("image")) || (n == "media:content" && (m == "image" || t.hasPrefix("image"))), let u = filled(try? x.attr("url")) { return u }
      }
      return html.groups("<img[^>]+src=[\"']([^\"']+)")?[1] ?? ""
    }
    let items = nodes.filter { $0.tagName().lowercased() == "item" }
    if !items.isEmpty {
      return items.map { e in
        let d = text(e, ["content:encoded", "description"])
        return RssArticle(title: plain(text(e, ["title"])), link: URLText.absolute(base, text(e, ["link", "guid"])), date: text(e, ["pubdate", "dc:date"]), text: plain(d), image: image(e, d))
      }
    }
    return nodes.filter { $0.tagName().lowercased() == "entry" }.map { e in
      let links = e.children().array().filter { $0.tagName().lowercased() == "link" }
      let l = links.first { ["", "alternate"].contains((try? $0.attr("rel")) ?? "") } ?? links.first, d = text(e, ["content", "summary"])
      return RssArticle(title: plain(text(e, ["title"])), link: URLText.absolute(base, (try? l?.attr("href")) ?? ""), date: text(e, ["updated", "published"]), text: plain(d), image: image(e, d))
    }
  }
}
