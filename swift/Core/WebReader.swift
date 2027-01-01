import Foundation
import SwiftSoup

/// 網頁閱讀模式：從任何小說網頁抽出正文、找下一章與目錄。不需要書源，書的 origin 是 "web"
struct WebPage: Sendable {
  var url = "", title = "", text = ""
  var next: String?, prev: String?, toc: String?
  /// 下一個連結是同一章的「下一頁」
  var nextIsPage = false
  var chapters: [BookChapter] = []
  var bookName = "", author = "", cover = "", intro = ""
  var isToc: Bool { chapters.count >= 5 }
}

enum WebReader {
  static let origin = "web"

  /// 有些書源以數字書號及章節號存 API 網址，網站閱讀頁則用 /read/章節號。
  /// 只有書源、書籍與章節同站、且兩種路徑都吻合才使用，不轉交登入標頭或網址參數。
  static func readingURL(_ book: Book, _ chapter: BookChapter) -> URL? {
    guard let site = URL(string: book.origin), site.scheme == "https", site.user == nil, site.password == nil,
          let bookURL = URL(string: book.bookUrl), HTTP.sameOrigin(site, bookURL),
          bookURL.path.matches("^/api/v1/books/[0-9]+/?$"),
          let api = URL(string: chapter.url), HTTP.sameOrigin(site, api),
          let id = api.path.groups("^/api/v1/chapters/([0-9]+)/?$")?[1] else { return nil }
    return URL(string: "/read/" + id, relativeTo: site)?.absoluteURL
  }

  /// 只對已確認閱讀頁格式的站點及明確的瀏覽器提示自動開頁。
  static func shouldOpenChapter(_ page: URL, notice: String) -> Bool {
    page.scheme == "https" && page.host?.lowercased() == "alicesw5.homes" &&
      (page.port == nil || page.port == 443) && page.path.matches("^/read/[0-9]+$") &&
      notice.matches("通[过過][浏瀏][览覽]器正常[访訪][问問]")
  }

  static func displayedChapter(_ text: String, title: String) -> String? {
    let body = clean(text, title)
    guard body.count >= 100, ChapterStore.chapterNotice(body) == nil,
          !body.matches("请通过浏览器正常访问|請通過瀏覽器正常訪問|登录后[才可]|登入後[才可]|请先登录|請先登入|本章[节節]?(需|尚未|已被)(要)?(付[费費]|解[锁鎖]|[锁鎖]定)|[试試][读讀](已)?[结結]束") else { return nil }
    return body
  }

  static func fetch(_ url: String) async throws -> String {
    let (d, c, h, _) = try await HTTP.data(URLText.encodeFull(url), headers: ["User-Agent": HTTP.userAgent])
    if c >= 400 { throw AppError("HTTP \(c)") }
    let cs = h["content-type"]?.groups("charset=([\\w-]+)", .caseInsensitive)?[1] ?? String(decoding: d.prefix(2048), as: UTF8.self).groups("<meta[^>]+charset=[\"']?([\\w-]+)", .caseInsensitive)?[1]
    return Charset.decode(d, cs)
  }

  private static let nextChapter = "^\\s*(下一?[章节節回话話卷集]|下一[章节節话話]\\s*[>»→]*|next\\s*chapter|下一章节|下章)\\s*[>»→]*\\s*$"
  private static let nextPage = "^\\s*(下一?[页頁]|next(\\s*page)?|[>»→]{1,2}|下一页\\s*[>»→]*)\\s*$"
  private static let prevLink = "^\\s*[<«←]*\\s*(上一?[章节節页頁回话話卷集]|previous|prev)\\s*[<«←]*\\s*$"
  private static let tocWord = "^\\s*(目[录錄]|章[节節]目[录錄]|返回目[录錄]|章[节節]列表|全部章[节節]|[话話]数列表|全部[话話]|漫[画畫]目[录錄]|返回[书書][页頁]|[书書]页|目[录錄]列表|catalog|contents)\\s*$"
  private static let chapterTitle = "(第\\s*[\\d零〇一二三四五六七八九十百千万萬两兩]+\\s*[章节節回卷集部篇话話])|^\\s*\\d{1,5}[\\.、\\s]|chapter\\s*\\d+|\\d\\s*[话話卷]|序[章言]|楔子|番外|尾声|尾聲|后记|後記"
  private static let junk =
    "(上一[章页頁]|下一[章页頁]|返回目[录錄]|加入[书書][签籤架]|投推[荐薦]票|[书書][签籤]|章[节節][错錯]误|章[节節]報錯|章[节節]报错|点此举报|[记記]住本站|手[机機][阅閱][读讀]|最新章[节節]|一秒[记記]住|本章未完|[继繼][续續][阅閱][读讀]|[点點][击擊]下一[页頁])"

  private static func text(_ e: Element?) -> String { ((try? e?.text()) ?? "").trimmed }
  private static func attr(_ e: Element?, _ k: String) -> String { ((try? e?.attr(k)) ?? "").trimmed }
  private static func all(_ d: Element, _ q: String) -> [Element] { (try? d.select(q).array()) ?? [] }
  private static func meta(_ d: Document, _ l: [String]) -> String {
    for n in l { for k in ["property", "name"] { if let v = filled(attr(all(d, "meta[\(k)=\(n)]").first, "content")) { return v } } }
    return ""
  }
  private static func link(_ base: String, _ h: String) -> String {
    if h.isEmpty { return "" }
    let u = URLText.absolute(base, h)
    return u.hasPrefix("http") ? u : ""
  }

  static func analyze(_ body: String, _ url: String, block: [String] = []) -> WebPage {
    guard let doc = try? HTMLText.parse(body) else { return WebPage(url: url) }
    var p = WebPage(url: url)
    p.author = meta(doc, ["og:novel:author", "author"])
    if p.author.isEmpty { p.author = String(text(doc.body()).prefix(4000)).groups("作\\s*者\\s*[:：]\\s*([^\\s|<&，,/]{1,20})")?[1] ?? "" }
    p.cover = link(url, meta(doc, ["og:image"]))
    p.intro = meta(doc, ["og:description", "description"])
    for a in all(doc, "a[href]") {
      let t = text(a).removing("\\s+"), h = attr(a, "href")
      if t.isEmpty || h.isEmpty || h.hasPrefix("javascript") || h == "#" { continue }
      let u = link(url, h)
      if u.isEmpty || u == url { continue }
      if p.next == nil, t.matches(nextChapter, .caseInsensitive) { p.next = u } else if p.next == nil, t.matches(nextPage, .caseInsensitive) {
        p.next = u
        p.nextIsPage = true
      } else if p.prev == nil, t.matches(prevLink, .caseInsensitive) { p.prev = u } else if p.toc == nil, t.matches(tocWord, .caseInsensitive) { p.toc = u }
    }
    func rel(_ r: String) -> String? { filled(link(url, attr(all(doc, "link[rel=\(r)]").first ?? all(doc, "a[rel=\(r)]").first, "href"))) }
    p.next = p.next ?? rel("next")
    p.prev = p.prev ?? rel("prev")
    // 有些網站把連結放在 script 變數裡
    let js = all(doc, "script").map { $0.data() }.joined(separator: "\n")
    func variable(_ l: [String]) -> String? {
      for n in l { if let g = js.groups("\(n)\\s*[=:]\\s*[\"']([^\"']+)[\"']", .caseInsensitive)?[1], let u = filled(link(url, g)) { return u } }
      return nil
    }
    p.next = p.next ?? variable(["next_page", "nextpage", "next_url", "nextUrl"])
    p.prev = p.prev ?? variable(["prev_page", "prevpage", "preview_page", "prev_url"])
    p.toc = p.toc ?? variable(["index_page", "bookurl", "chapter_list", "book_url"])

    p.chapters = chapters(doc, url)
    let h1 = text(all(doc, "h1").first), name = meta(doc, ["og:novel:book_name", "og:title"])
    let head = (text(all(doc, "title").first).splitting("\\s*[_|｜\\-–—]\\s*").first ?? "").trimmed
    p.bookName = !name.isEmpty ? name : p.isToc ? (h1.isEmpty ? head : h1) : ""
    for q in ["script", "style", "noscript", "iframe", "form", "button", "select", "input", "textarea", "nav", "footer", "header", "aside", "ins"] + block { for e in all(doc, q) { try? e.remove() } }
    p.title = !h1.isEmpty && h1.count < 60 ? h1 : head
    if let c = content(doc) { p.text = clean(raw(c), p.title) }
    return p
  }

  private static let wrappers: Set<String> = ["li", "dd", "dt", "span", "td", "th", "tr", "tbody", "thead", "p", "b", "strong", "em", "font"]
  /// 同一個容器裡、像章節標題的連結最多的那一組
  static func chapters(_ doc: Document, _ url: String) -> [BookChapter] {
    var groups: [ObjectIdentifier: [(String, String)]] = [:]
    let host = URL(string: url)?.host
    for a in all(doc, "a[href]") {
      let t = text(a).replacing("\\s+") { _ in " " }, h = attr(a, "href")
      if t.isEmpty || t.count > 60 || h.hasPrefix("javascript") || h.hasPrefix("#") { continue }
      let u = link(url, h)
      if u.isEmpty || URL(string: URLText.encodeFull(u))?.host != host { continue }
      var p = a.parent()
      while let x = p, wrappers.contains(x.tagName()) { p = x.parent() }
      if let p { groups[ObjectIdentifier(p), default: []].append((t, u)) }
    }
    var best: [(String, String)] = [], score = 0
    for g in groups.values where g.count >= 5 {
      let hits = g.filter { $0.0.matches(chapterTitle, .caseInsensitive) }.count
      if Double(hits) >= Double(g.count) * 0.3, hits * 2 + g.count > score {
        score = hits * 2 + g.count
        best = g
      }
    }
    // 最新章節區塊常和完整目錄重複
    var seen = Set<String>()
    return best.filter { seen.insert($0.1).inserted }.enumerated().map { BookChapter(title: $1.0, url: $1.1, index: $0) }
  }

  private static let known = [
    "#content", "#chaptercontent", "#chapterContent", "#htmlContent", "#BookText", "#booktxt", "#booktext", "#nr1", "#nr", "#txt", "#TextContent", "#acontent", "#article", ".read-content",
    ".readcontent", ".chapter-content", ".content", ".txt", "article",
  ]
  private static func content(_ doc: Document) -> Element? {
    for q in known { if let e = all(doc, q).first, own(e) > 150 { return e } }
    var best: Element?, top = 0.0
    for e in all(doc, "div, article, section, td, main, body") {
      let n = own(e)
      if n < 30 { continue }
      let t = text(e), links = all(e, "a").reduce(0) { $0 + text($1).count }
      let density = t.isEmpty ? 1 : Double(links) / Double(t.count)
      let marks = t.filter { "，。！？；：、“”,.!?".contains($0) }.count
      let s = Double(n + marks * 20) * (1 - density)
      if s > top {
        top = s
        best = e
      }
    }
    return best
  }
  /// 元素自己的文字，不含更深的區塊
  private static func own(_ e: Element) -> Int {
    e.getChildNodes().reduce(0) { n, c in
      if let t = c as? TextNode { return n + t.getWholeText().trimmed.count }
      if let x = c as? Element, ["p", "span", "font", "b", "strong", "em", "i"].contains(x.tagName()) { return n + text(x).count }
      return n
    }
  }
  private static let blocks: Set<String> = ["p", "div", "br", "h1", "h2", "h3", "h4", "h5", "h6", "li", "dd", "dt", "tr", "section", "article", "blockquote"]
  private static func raw(_ e: Element) -> String {
    var s = ""
    func walk(_ n: Node) {
      if let t = n as? TextNode { s += t.getWholeText() } else if let x = n as? Element {
        let b = blocks.contains(x.tagName())
        if b { s += "\n" }
        for c in x.getChildNodes() { walk(c) }
        if b { s += "\n" }
      }
    }
    walk(e)
    return s
  }
  /// 一段一行；去掉「上一章／加入書籤」這類雜訊和重複的章名
  static func clean(_ raw: String, _ title: String = "") -> String {
    let t0 = title.removing("\\s+")
    var out: [String] = []
    for l in HTMLText.lines(raw).components(separatedBy: "\n") {
      let l = l.replacing("[ \\t\\r\u{A0}\u{3000}]+") { _ in " " }.trimmed
      if l.isEmpty || (l.count < 40 && l.matches(junk)) { continue }
      if out.isEmpty, !t0.isEmpty {
        let c = l.removing("\\s+")
        if c == t0 || (c.contains(t0) && c.count < t0.count + 30) { continue }
      }
      out.append(l)
    }
    return out.joined(separator: "\n")
  }

  // MARK: 網頁書

  /// 同一章分成好幾頁時自動接下去
  static func chapterText(_ ch: BookChapter, html: String? = nil) async throws -> String {
    let block = WebData.blocks(ch.url)
    func get(_ u: String) async throws -> String { try await fetch(u) }
    let first = if let html { html } else { try await get(ch.url) }
    var p = analyze(first, ch.url, block: block), parts = [p.text], seen: Set = [ch.url]
    for _ in 0..<12 {
      guard p.nextIsPage, let n = p.next, seen.insert(n).inserted else { break }
      p = analyze(try await get(n), n, block: block)
      parts.append(p.text)
    }
    let t = parts.filter { !$0.isEmpty }.joined(separator: "\n")
    if t.isEmpty { throw AppError("這一頁抓不到正文") }
    return t
  }

  static func toc(_ url: String, html: String? = nil) async throws -> [BookChapter] {
    let first = if let html { html } else { try await fetch(url) }
    var p = analyze(first, url), l = p.chapters, seen: Set = [url]
    for _ in 0..<60 {
      guard p.nextIsPage, let n = p.next, seen.insert(n).inserted else { break }
      p = analyze(try await fetch(n), n)
      if p.chapters.isEmpty { break }
      let have = Set(l.map(\.url))
      l += p.chapters.filter { !have.contains($0.url) }
    }
    return readingOrder(l.enumerated().map { BookChapter(title: $1.title, url: $1.url, index: $0) })
  }

  /// 合併所有分頁後才判斷方向。整份反轉可保留相鄰的序章、番外和卷名。
  static func readingOrder(_ chapters: [BookChapter]) -> [BookChapter] {
    guard chapters.count >= 4 else { return chapters }
    var up = 0, down = 0
    var first: Int?, previous: Int?
    for ch in chapters {
      let t = ch.title
      guard let n = ChapterDoc.number(t) ?? t.groups("^chapter\\s*(\\d+)", .caseInsensitive).flatMap({ Int($0[1] ?? "") }) else { continue }
      if let old = previous {
        if n > old { up += 1 }
        if n < old { down += 1 }
      } else { first = n }
      previous = n
    }
    guard let first, let previous, first > previous, down >= 3, down >= up * 4 else { return chapters }
    return chapters.reversed().enumerated().map { BookChapter(title: $1.title, url: $1.url, index: $0) }
  }

  /// 只清理畫面上的重複章號。原始章名和網址仍用來比對書籤、進度。
  static func displayTitle(_ title: String) -> String {
    title.replacing(#"^(第\s*([0-9]+)\s*章)\s*\2\s*[:：]\s*(?=\S)"#) { ($0[1] ?? "") + " " }
  }

  /// 0.8.5 以前記住的索引可能從書尾數起。只在章名能唯一對應時修正。
  static func index(_ old: Int, title: String, in chapters: [BookChapter]) -> Int {
    if title.isEmpty || (chapters.indices.contains(old) && chapters[old].title == title) { return old }
    guard let i = chapters.firstIndex(where: { $0.title == title }),
      !chapters.dropFirst(i + 1).contains(where: { $0.title == title }) else { return old }
    return i
  }

  /// 目前的網頁做成一本書；找不到目錄就從這一章開始，讀的時候沿著「下一章」接下去
  static func book(_ url: String, _ html: String) async throws -> (Book, [BookChapter], Int) {
    let p = analyze(html, url)
    var tocUrl = "", tp: WebPage?, l: [BookChapter] = []
    if p.isToc {
      tocUrl = url
      tp = p
      l = try await toc(url, html: html)
    } else if let u = p.toc, let h = try? await fetch(u) {
      let q = analyze(h, u)
      tp = q
      if q.isToc {
        tocUrl = u
        l = try await toc(u, html: h)
      }
    }
    let comic = !p.isToc && WebManga.looks(html, p) || p.isToc && WebManga.looks(l)
    if l.isEmpty {
      if p.text.isEmpty, !comic { throw AppError("這一頁沒有正文、漫畫圖片，也不是目錄") }
      l = [BookChapter(title: p.title.isEmpty ? "第 1 章" : p.title, url: url, index: 0)]
    }
    let exact = l.firstIndex { $0.url == url }
    let byTitle = p.isToc ? 0 : index(0, title: p.title, in: l)
    let i = exact ?? byTitle, host = URL(string: url)?.host ?? ""
    var b = Book()
    b.name = [tp?.bookName, p.bookName, tp?.title, p.title, host].compactMap(filled).first ?? host
    b.author = filled(tp?.author) ?? p.author
    b.coverUrl = filled(tp?.cover) ?? p.cover
    b.intro = tp?.intro ?? p.intro
    b.bookUrl = tocUrl.isEmpty ? url : tocUrl
    b.tocUrl = tocUrl
    b.origin = origin
    b.originName = host
    b.type = comic ? 2 : 0
    b.totalChapters = l.count
    b.lastChapter = l.last?.title ?? ""
    b.durChapterIndex = i
    b.durChapterTitle = l[i].title
    return (b, l, i)
  }

  /// 沒有目錄的網頁書讀到最後時，把下一章接進來
  static func extend(_ l: [BookChapter]) async -> BookChapter? {
    guard let last = l.last, let h = try? await fetch(last.url) else { return nil }
    var p = analyze(h, last.url), next = p.next
    for _ in 0..<12 {
      guard p.nextIsPage, let n = next, let h = try? await fetch(n) else { break }
      p = analyze(h, n)
      next = p.next
    }
    guard let n = next, !l.contains(where: { $0.url == n }), let q = try? await fetch(n) else { return nil }
    let np = analyze(q, n)
    return np.text.count < 50 ? nil : BookChapter(title: np.title.isEmpty ? "第 \(l.count + 1) 章" : np.title, url: n, index: l.count)
  }
}

/// 導航捷徑、收藏、瀏覽紀錄、每個網站遮蔽的區塊；跟著備份走
enum WebData {
  struct Link: Identifiable, Equatable, Sendable {
    var title: String, url: String, time = 0
    var id: String { url }
  }
  enum List: String { case shortcuts, bookmarks, history }
  static var onChange: () -> Void = {}

  private static var raw: [String: Any] { Backup.part("webData") as? [String: Any] ?? [:] }
  private static func save(_ k: String, _ v: Any) {
    var m = raw
    m[k] = v
    Backup.setPart("webData", m)
    onChange()
  }
  static func host(_ u: String) -> String { URL(string: URLText.encodeFull(u))?.host ?? "" }

  static func list(_ k: List) -> [Link] {
    (raw[k.rawValue] as? [Any] ?? []).compactMap { $0 as? [String: Any] }.map { Link(title: JSON.text($0["t"]), url: JSON.text($0["u"]), time: ($0["at"] as? NSNumber)?.intValue ?? 0) }
  }
  static func set(_ k: List, _ l: [Link]) { save(k.rawValue, l.map { ["t": $0.title, "u": $0.url, "at": $0.time] as [String: Any] }) }
  private static var now: Int { Int(Date().timeIntervalSince1970 * 1000) }

  static func blocks(_ url: String) -> [String] { ((raw["blocks"] as? [String: Any])?[host(url)] as? [Any] ?? []).map { JSON.text($0) } }
  static func setBlocks(_ url: String, _ l: [String]) {
    var m = raw["blocks"] as? [String: Any] ?? [:]
    m[host(url)] = l.isEmpty ? nil : l
    save("blocks", m)
  }
  /// 網頁縮放（百分比），每個網站各自記
  static func zoom(_ url: String) -> Int { min(max(((raw["zoom"] as? [String: Any])?[host(url)] as? NSNumber)?.intValue ?? Prefs.shared.int("browserZoom"), 50), 200) }
  static func setZoom(_ url: String, _ n: Int) {
    if host(url).isEmpty { return }
    var m = raw["zoom"] as? [String: Any] ?? [:]
    m[host(url)] = n == Prefs.shared.int("browserZoom") ? nil : n
    save("zoom", m)
  }
  /// 手動遮蔽過的網站 → 區塊數
  static var blockedHosts: [(host: String, count: Int)] { (raw["blocks"] as? [String: Any] ?? [:]).map { ($0.key, ($0.value as? [Any])?.count ?? 0) }.sorted { $0.0 < $1.0 } }

  /// 不擋廣告的網站，含子網域
  static var noAds: [String] { (raw["noAds"] as? [Any] ?? []).map { JSON.text($0) } }
  private static func site(_ u: String) -> String { host(u).lowercased().removing("^(www|m|wap)\\.") }
  static func allowsAds(_ url: String) -> Bool {
    let h = host(url).lowercased()
    return !h.isEmpty && noAds.contains { h == $0 || h.hasSuffix("." + $0) }
  }
  static func setAds(_ url: String, allowed: Bool) {
    let h = host(url).lowercased(), rest = noAds.filter { h != $0 && !h.hasSuffix("." + $0) }
    save("noAds", allowed ? rest + [site(url)] : rest)
  }
  static func removeNoAds(_ h: String) { save("noAds", noAds.filter { $0 != h }) }

  static func visit(_ t: String, _ u: String) {
    if u.hasPrefix("http") { set(.history, Array(([Link(title: t, url: u, time: now)] + list(.history).filter { $0.url != u }).prefix(300))) }
  }
  static func marked(_ u: String) -> Bool { list(.bookmarks).contains { $0.url == u } }
  static func toggleMark(_ t: String, _ u: String) { set(.bookmarks, marked(u) ? list(.bookmarks).filter { $0.url != u } : [Link(title: t, url: u, time: now)] + list(.bookmarks)) }
  static func addShortcut(_ t: String, _ u: String) { set(.shortcuts, list(.shortcuts).filter { $0.url != u } + [Link(title: t, url: u)]) }

  static let engines: [(key: String, name: String, url: String)] = [
    ("bing", "Bing", "https://www.bing.com/search?q="), ("google", "Google", "https://www.google.com/search?q="), ("baidu", "百度", "https://www.baidu.com/s?wd="), ("ddg", "DuckDuckGo", "https://duckduckgo.com/?q="),
  ]
  static var engine: (key: String, name: String, url: String) { engines.first { $0.key == Prefs.shared.string("searchEngine") } ?? engines[0] }
  /// 網址列輸入的文字 → 要開的網址
  static func resolve(_ s: String) -> String {
    let t = s.trimmed
    if t.isEmpty || t.matches("^https?://", .caseInsensitive) { return t }
    if !t.contains(" "), t.matches("^[\\w-]+(\\.[\\w-]+)+(:\\d+)?(/.*)?$") { return "https://" + t }
    return engine.url + URLText.encodeComponent(t)
  }
}
