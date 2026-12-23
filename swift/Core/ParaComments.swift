import Foundation

/// 段落末尾的段評氣泡
struct ParaComment: Hashable, Sendable {
  var count: String, url: String, title: String
  var shown: String {
    let c = count.trimmed
    guard let n = Int(c) else { return c.isEmpty ? "評" : c }
    return n > 999 ? "999+" : "\(n)"
  }
}

/// 獨立成行的評論卡片（神評論／本章說）
struct CommentCard: Hashable, Sendable {
  var url: String, title: String
  var subtitle = "", image = ""
  var height: CGFloat { subtitle.isEmpty ? 48 : 64 }
  var label: String { title == "段评" || title == "段評" ? "查看神評論" : title }
  var chapter: Bool { title.contains("本章") || url.contains("get_review") }
}

/// 書源送來的段評／神評論，先轉成純文字標記留在正文裡（格式與正式版相同，離線章節互通）。
/// 網址用 Base64URL 存，免得被簡繁轉換或淨化規則改壞。
enum ParaComments {
  private static let any = "⟦CMT(?:_CARD)?\\|[^⟧]*⟧"
  private static let inline = "⟦CMT\\|([^|⟧]*)\\|([^|⟧]+)\\|([^⟧]*)⟧"
  private static let card = "^[\\s\u{3000}\u{00A0}]*⟦CMT_CARD\\|([^|⟧]+)\\|([^|⟧]*)\\|([^|⟧]*)\\|([^⟧]*)⟧[\\s\u{3000}\u{00A0}]*$"

  private static func enc(_ s: String) -> String { Data(s.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_") }
  private static func dec(_ s: String?) -> String {
    guard var b = s, !b.isEmpty else { return "" }
    b = b.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/").replacingOccurrences(of: "=", with: "")
    b += String(repeating: "=", count: (4 - b.count % 4) % 4)
    return Data(base64Encoded: b).map { String(decoding: $0, as: UTF8.self).replacingOccurrences(of: "¶", with: "&para") } ?? ""
  }
  private static func clean(_ s: String) -> String { s.replacingOccurrences(of: "|", with: " ").replacingOccurrences(of: "⟧", with: "").replacingOccurrences(of: "\n", with: " ").trimmed }

  static func encode(_ c: ParaComment) -> String { "⟦CMT|\(clean(c.count))|\(enc(c.url))|\(clean(c.title))⟧" }
  static func encode(_ c: CommentCard) -> String { "⟦CMT_CARD|\(enc(c.url))|\(clean(c.title))|\(clean(c.subtitle))|\(enc(c.image))⟧" }

  /// 整個 HTML5 解碼會把網址裡的 `&para_index` 變成 `¶`，所以只還原標準的幾個
  private static func unescape(_ s: String) -> String {
    if !s.contains("&") { return s }
    return [("&quot;", "\""), ("&#34;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")].reduce(s) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
  }
  private static func attr(_ a: String, _ n: String) -> String? {
    (a.groups("\(n)\\s*=\\s*\"([^\"]*)\"", .caseInsensitive)?[1] ?? a.groups("\(n)\\s*=\\s*'([^']*)'", .caseInsensitive)?[1]).map(unescape)
  }

  /// `java.showReadingBrowser('url','title')`、`showCmt('url','src','title')` 之類
  private static func action(_ s: String) -> (String, String)? {
    let s = unescape(s)
    let args = s.groups("(?:showReadingBrowser|startBrowserDp|startBrowser|showBrowser|showCmt)\\s*\\(([^)]*)\\)", .caseInsensitive)?[1] ?? s
    var l: [String] = []
    _ = args.replacing("['\"]([^'\"]*)['\"]") {
      l.append(($0[1] ?? "").trimmed)
      return ""
    }
    guard let u = l.first, u.hasPrefix("http://") || u.hasPrefix("https://") else { return nil }
    return (u, l.count >= 3 ? (l[1] + l[2]).trimmed : l.count >= 2 ? l[1] : "")
  }

  /// SVG 小圖裡寫的字（數量或副標）
  private static func svg(_ src: String) -> String {
    guard src.hasPrefix("data:image/svg+xml"), let r = src.range(of: "base64,") else { return "" }
    var b = String(src[r.upperBound...].prefix { $0 != "," }).trimmed.replacingOccurrences(of: "=", with: "")
    b += String(repeating: "=", count: (4 - b.count % 4) % 4)
    guard let d = Data(base64Encoded: b) else { return "" }
    var out: [String] = []
    _ = String(decoding: d, as: UTF8.self).replacing("<text\\b[^>]*>([\\s\\S]*?)</text>", .caseInsensitive) {
      let t = unescape(($0[1] ?? "").removing("<[^>]+>")).replacing("\\s+") { _ in " " }.trimmed
      if !t.isEmpty { out.append(t) }
      return ""
    }
    return out.joined(separator: " · ")
  }
  private static func raster(_ s: String) -> String {
    let l = s.trimmed.lowercased()
    guard l.hasPrefix("http://") || l.hasPrefix("https://"), !(URL(string: l)?.path ?? l).hasSuffix(".svg"), !l.contains("review_svg") else { return "" }
    return s.trimmed
  }

  /// 要在去掉 HTML 標籤之前呼叫
  static func preprocess(_ html: String) -> String {
    var h = html
    if h.range(of: "<comment", options: .caseInsensitive) != nil {
      h = h.replacing("<comment\\b([^>]*?)/?>(?:</comment>)?", .caseInsensitive) { g in
        let a = g[1] ?? "", count = (attr(a, "count") ?? "").trimmed
        var url = "", title = "段評"
        if let p = attr(a, "onPress"), let (u, t) = action(p) {
          url = u
          if !t.isEmpty { title = t }
        }
        if url.isEmpty, let i = attr(a, "ident"), i.hasPrefix("http://") || i.hasPrefix("https://") { url = i }
        return url.isEmpty ? "" : encode(ParaComment(count: count.isEmpty ? "評" : count, url: url, title: title))
      }
    }
    guard h.matches("onPress|showCmt\\(|showReadingBrowser\\(|startBrowser\\(", .caseInsensitive) else { return h }
    for (tag, _) in HTMLText.imageTags(h) {
      let src = (attr(tag, "src") ?? "").trimmed
      if let p = attr(tag, "onPress"), let (u, t) = action(p) {
        let title = !t.isEmpty ? t : u.contains("get_review") ? "本章說" : "神評論"
        h = h.replacingOccurrences(of: tag, with: "\n" + encode(CommentCard(url: u, title: title, subtitle: svg(src), image: raster(src))) + "\n")
      } else if tag.matches("showCmt\\(|showReadingBrowser\\(|startBrowser\\("), let (u, t) = action(tag) {
        let title = t.isEmpty ? "段評" : t, text = svg(src)
        if unescape(tag).matches("['\"]style['\"]\\s*:\\s*['\"]text['\"]", .caseInsensitive) {
          h = h.replacingOccurrences(of: tag, with: encode(ParaComment(count: text.isEmpty ? "評" : text, url: u, title: title)))
        } else {
          let img = raster(src.components(separatedBy: ",{")[0])
          h = h.replacingOccurrences(of: tag, with: "\n" + encode(CommentCard(url: u, title: title, subtitle: text, image: img)) + "\n")
        }
      }
    }
    return h
  }

  static func card(_ line: String) -> CommentCard? {
    guard line.contains("⟦CMT_CARD|"), let g = line.groups(card) else { return nil }
    let u = dec(g[1]), t = (g[2] ?? "").trimmed
    return u.isEmpty ? nil : CommentCard(url: u, title: t.isEmpty ? "評論" : t, subtitle: (g[3] ?? "").trimmed, image: dec(g[4]))
  }
  /// 乾淨正文是原字串的前綴，位置不會跑掉
  static func split(_ line: String) -> (String, ParaComment?) {
    guard line.contains("⟦CMT|"), let g = line.groups(inline) else { return (line, nil) }
    var s = line.removing(inline)
    while let c = s.last, c.isWhitespace { s.removeLast() }
    let u = dec(g[2]), c = (g[1] ?? "").trimmed, t = (g[3] ?? "").trimmed
    return (s, u.isEmpty ? nil : ParaComment(count: c.isEmpty ? "評" : c, url: u, title: t.isEmpty ? "段評" : t))
  }
  /// 換成一樣長的空白，位置不變
  static func mask(_ s: String) -> String { s.contains("⟦CMT") ? s.replacing(any) { String(repeating: " ", count: ($0[0] ?? "").utf16.count) } : s }
  static func strip(_ s: String) -> String { s.contains("⟦CMT") ? s.removing(any) : s }
}
