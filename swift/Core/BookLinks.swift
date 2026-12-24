import Foundation
import SwiftSoup

/// 搜尋結果的一筆裡常有好幾個連結；書源指定的那個不是書頁時，從其他的找
enum BookLinks {
  private static let seen = Locked<[String: [String]]>([:])

  static func remember(_ b: Book, _ l: [String]) {
    let o = l.filter { $0 != b.bookUrl }
    seen.with {
      if $0.count > 3000 { $0 = [:] }
      $0[b.id + "|" + b.name] = o.isEmpty ? nil : o
    }
  }

  /// 文字就是書名的排前面
  static func inside(_ e: Any?, name: String, base: String) -> [String] { (e as? Element).map { pick($0, name, base, any: true) } ?? [] }

  private static func pick(_ e: Element, _ name: String, _ base: String, any: Bool) -> [String] {
    let n = SearchRank.title(name)
    var good: [String] = [], rest: [String] = []
    for a in (try? e.select("a[href]").array()) ?? [] {
      let h = ((try? a.attr("href")) ?? "").trimmed, low = h.lowercased()
      if h.isEmpty || h.hasPrefix("#") || low.hasPrefix("javascript:") || low.hasPrefix("mailto:") { continue }
      let u = URLText.absolute(base, h)
      let t = [(try? a.text()) ?? "", (try? a.attr("title")) ?? ""].map(SearchRank.title)
      if t.contains(n) { good.append(u) } else if any { rest.append(u) }
    }
    // 沒對到書名時，像 /123.html 這種帶編號的比較可能是書頁
    rest = rest.filter { $0.matches("\\d+(\\.\\w+|/)?$") } + rest.filter { !$0.matches("\\d+(\\.\\w+|/)?$") }
    var have = Set<String>()
    return (good + rest).filter { have.insert($0).inserted }
  }

  static func others(_ b: Book, page: StrResponse?, home: String) -> [String] {
    guard b.bookUrl.hasPrefix("http") else { return [] }
    var l = seen.with { $0[b.id + "|" + b.name] } ?? []
    if let page {
      // 停在轉址頁、分類頁或搜尋頁
      if page.body.count < 4000, let r = page.body.groups("location(?:\\.href)?\\s*=\\s*[\"']([^\"']+)[\"']|http-equiv=[\"']?refresh[^>]*url=([^\"'>\\s]+)", .caseInsensitive), let u = filled(r[1]) ?? filled(r[2]) {
        l.insert(URLText.absolute(page.url, u), at: 0)
      }
      if let d = try? HTMLText.parse(page.body) { l += pick(d, b.name, page.url, any: false) }
    }
    // 連到別的網域（手機版之類）：同一個路徑換回書源的網域
    if let o = home.groups("^https?://[^/?#,]+")?[0] {
      for u in [b.bookUrl] + l where !u.hasPrefix(o + "/") { if let p = u.groups("^https?://[^/]+(/.+)$")?[1] { l.append(o + p) } }
    }
    let bad = Set([b.bookUrl, page?.url ?? ""])
    var have = Set<String>()
    return Array(l.filter { $0.hasPrefix("http") && !bad.contains($0) && have.insert($0).inserted }.prefix(4))
  }
}

/// 書頁打得開，但網站沒放線上章節
struct NoChapters: LocalizedError {
  let txt: String
  var errorDescription: String? { "網站上這本書沒有線上章節，只提供 TXT 下載" }

  /// 有 TXT 下載、又完全沒有「第幾章」的連結才算；不然多半是書源規則的問題
  static func find(_ page: StrResponse) -> NoChapters? {
    guard let d = try? HTMLText.parse(page.body), let l = try? d.select("a[href]").array() else { return nil }
    let all = l.map { ((try? $0.text()) ?? "", (try? $0.attr("href")) ?? "") }
    if all.contains(where: { $0.0.matches("第\\s*[\\d一二三四五六七八九十百千零〇两兩]+\\s*[章节節回话話卷]") }) { return nil }
    guard let t = all.first(where: { $0.0.matches("txt\\s*(全集|全文)?\\s*下[载載]|下[载載]\\s*txt|全文下[载載]", .caseInsensitive) && !$0.1.isEmpty && !$0.1.hasPrefix("#") && !$0.1.lowercased().hasPrefix("javascript:") }) else { return nil }
    return NoChapters(txt: URLText.absolute(page.url, t.1))
  }
}
