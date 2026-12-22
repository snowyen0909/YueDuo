import Foundation

/// Legado 書源；沒用到的欄位原樣留在 raw
struct BookSource: Identifiable, @unchecked Sendable {
  var raw: [String: Any]
  init(_ r: [String: Any]) { raw = r }

  func str(_ k: String) -> String { JSON.text(raw[k]) }
  var id: String { url }
  var url: String { str("bookSourceUrl") }
  var name: String { str("bookSourceName") }
  var type: Int { (raw["bookSourceType"] as? NSNumber)?.intValue ?? 0 }
  var searchUrl: String { str("searchUrl") }
  var exploreUrl: String { str("exploreUrl") }
  var loginUrl: String { str("loginUrl") }
  var loginUi: String { str("loginUi") }
  var jsLib: String { str("jsLib") }
  var enabled: Bool {
    get { (raw["enabled"] as? Bool) ?? true }
    set { raw["enabled"] = newValue }
  }

  var headers: [String: String] {
    let h = raw["header"]
    let m = (h as? [String: Any]) ?? (h as? String).flatMap { JSON.lenient($0) as? [String: Any] } ?? [:]
    return m.mapValues { JSON.text($0) }
  }

  func rule(_ k: String) -> [String: String] {
    let r = raw[k]
    let m = (r as? [String: Any]) ?? (r as? String).flatMap { JSON.parse($0) as? [String: Any] } ?? [:]
    return m.mapValues { JSON.text($0) }
  }

  /// 發現規則沒寫的欄位沿用搜尋規則
  var ruleExplore: [String: String] {
    let e = rule("ruleExplore").filter { !$0.value.isEmpty }
    let s = rule("ruleSearch")
    return e["bookList"] == nil ? s : s.merging(e) { $1 }
  }

  static func parseList(_ text: String) -> [BookSource] {
    let v = JSON.parse(text.trimmed)
    let l = (v as? [Any]) ?? (v.map { [$0] } ?? [])
    return l.compactMap { $0 as? [String: Any] }.map(BookSource.init).filter { !$0.url.isEmpty }
  }
}

struct Book: Codable, Identifiable, Hashable, Sendable {
  var name = "", author = "", bookUrl = "", tocUrl = "", coverUrl = "", intro = "", kind = "", lastChapter = ""
  var origin = "", originName = ""
  var durChapterIndex = 0, durChapterTitle = "", durChapterPos = 0
  var type = 0
  var totalChapters = 0
  var lastReadTime = 0.0
  var id: String { "\(origin)|\(bookUrl)" }
  var isLocal: Bool { origin == "local" }

  var dict: [String: Any] {
    let d = (try? JSONEncoder().encode(self)) ?? Data()
    return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
  }
}

struct BookChapter: Codable, Hashable, Sendable {
  var title: String
  var url: String
  var index: Int
}

/// 發現頁的項目：分類連結、下拉選單、文字框、按鈕
struct ExploreKind: Identifiable, Sendable {
  let id = UUID()
  var title: String
  var url: String
  var type = "url"
  var action = ""
  var chars: [String] = []
  var defaultValue = ""
  var viewName = ""

  var isScriptLink: Bool {
    let u = url.trimmed
    return u.hasPrefix("{{") && u.hasSuffix("}}") && !u.contains("{{page}}") && !u.contains("{{key}}")
  }
  var isLink: Bool { type == "url" || type.isEmpty }
  var label: String { viewName.isEmpty ? title : viewName }

  init(title: String, url: String) {
    self.title = title
    self.url = url
  }

  init?(_ m: [String: Any]) {
    let t = JSON.text(m["title"] ?? m["name"])
    if t.isEmpty { return nil }
    title = t
    url = JSON.text(m["url"]).replacingOccurrences(of: "{\\{", with: "{{")
    type = m["type"] == nil ? "url" : JSON.text(m["type"])
    action = JSON.text(m["action"])
    if let c = m["chars"] as? [Any] {
      chars = c.map { JSON.text($0) }
    } else if let c = m["chars"] as? String {
      chars = c.components(separatedBy: ",")
    }
    defaultValue = JSON.text(m["default"])
    viewName = JSON.text(m["viewName"]).removing("^'|'$")
  }
}
