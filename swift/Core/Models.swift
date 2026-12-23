import Foundation

/// Legado 書源；沒用到的欄位原樣留在 raw
struct BookSource: Identifiable, @unchecked Sendable {
  var raw: [String: Any]
  init(_ r: [String: Any]) { raw = r }

  func str(_ k: String) -> String { JSON.text(raw[k]) }
  var id: String { url }
  var url: String { str("bookSourceUrl") }
  var name: String { str("bookSourceName") }
  var group: String { str("bookSourceGroup") }
  var enabledExplore: Bool { (raw["enabledExplore"] as? Bool) ?? true }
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

/// 欄位名稱與 Flutter 版相同，備份可以互通
struct Book: Identifiable, Hashable, Sendable {
  var name = "", author = "", bookUrl = "", tocUrl = "", coverUrl = "", intro = "", kind = "", lastChapter = ""
  var origin = "", originName = ""
  var durChapterIndex = 0, durChapterTitle = ""
  /// Flutter 版的位置：正文每段前有兩個全形空白、段落間一個換行（換算見 ChapterLayout）
  var durChapterPos = 0
  var type = 0
  var totalChapters = 0
  /// 毫秒
  var lastReadTime = 0.0
  /// 書架資料夾，空字串＝不在資料夾裡
  var group = ""
  /// 使用者自己改過、不讓書源覆蓋的欄位
  var customFields: [String] = []

  var id: String { "\(origin)|\(bookUrl)" }
  var isLocal: Bool { origin == "local" }

  init() {}

  init(_ d: [String: Any]) {
    func s(_ k: String) -> String { JSON.text(d[k]) }
    func n(_ k: String) -> Double { (d[k] as? NSNumber)?.doubleValue ?? 0 }
    name = s("name")
    author = s("author")
    bookUrl = s("bookUrl")
    tocUrl = s("tocUrl")
    coverUrl = s("coverUrl")
    intro = s("intro")
    kind = s("kind")
    lastChapter = s("lastChapter")
    origin = s("origin")
    originName = s("originName")
    durChapterIndex = Int(n("durChapterIndex"))
    durChapterTitle = s("durChapterTitle")
    durChapterPos = Int(n("durChapterPos"))
    type = Int(n("type"))
    totalChapters = Int(n("totalChapters"))
    lastReadTime = n("lastReadTime")
    // 0.1.0 存的是秒
    if lastReadTime > 0, lastReadTime < 1e11 { lastReadTime *= 1000 }
    group = s("group")
    customFields = (d["customFields"] as? [Any])?.map { JSON.text($0) } ?? []
  }

  var dict: [String: Any] {
    var d: [String: Any] = [
      "name": name, "author": author, "bookUrl": bookUrl, "tocUrl": tocUrl, "coverUrl": coverUrl, "intro": intro, "kind": kind,
      "lastChapter": lastChapter, "origin": origin, "originName": originName, "durChapterIndex": durChapterIndex, "durChapterTitle": durChapterTitle,
      "durChapterPos": durChapterPos, "type": type, "totalChapters": totalChapters, "lastReadTime": Int(lastReadTime), "group": group,
    ]
    if !customFields.isEmpty { d["customFields"] = customFields }
    return d
  }

  enum Kind: String, CaseIterable { case novel = "小說", manga = "漫畫", audio = "有聲", video = "影片", pdf = "PDF" }
  var shelfKind: Kind {
    switch type {
    case 1: return .audio
    case 2: return .manga
    case 4: return .video
    default: return isLocal && bookUrl.lowercased().hasSuffix(".pdf") ? .pdf : .novel
    }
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
  /// 佔一行的比例（layout_flexBasisPercent），0 沒指定
  var basis = 0.0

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
    let st = (m["style"] as? [String: Any]) ?? (m["style"] as? String).flatMap { JSON.lenient($0) as? [String: Any] }
    basis = (st?["layout_flexBasisPercent"] as? NSNumber)?.doubleValue ?? 0
  }
}
