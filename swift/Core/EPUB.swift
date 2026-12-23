import Foundation
import SwiftSoup
import ZIPFoundation

/// EPUB：匯入時建好目錄，章節內容用到才讀。
final class EPUBFile: @unchecked Sendable {
  private let zip: Archive
  private let lock = NSLock()
  private var names: [String: String] = [:]  // 小寫路徑 → 實際路徑

  init(_ url: URL) throws {
    zip = try Archive(url: url, accessMode: .read)
    for e in zip { names[e.path.lowercased()] = e.path }
  }

  func data(_ path: String) -> Data? {
    lock.lock()
    defer { lock.unlock() }
    guard let e = zip[path] ?? names[path.lowercased()].flatMap({ zip[$0] }) else { return nil }
    var d = Data(capacity: Int(e.uncompressedSize))
    guard (try? zip.extract(e, consumer: { d.append($0) })) != nil else { return nil }
    return d
  }

  private func text(_ path: String) -> String? {
    guard let d = data(path) else { return nil }
    let head = String(decoding: d.prefix(200), as: UTF8.self)
    if d.starts(with: [0xFF, 0xFE]) || d.starts(with: [0xFE, 0xFF]) { return String(data: d, encoding: .utf16) }
    return Charset.decode(d, head.groups("encoding=[\"']([\\w-]+)")?[1])
  }

  private static func xml(_ s: String) -> Document? { try? SwiftSoup.parse(s, "", Parser.xmlParser()) }

  /// 找標籤，相容 `opf:item` 這類前綴
  private static func tags(_ e: Element?, _ name: String) -> [Element] {
    guard let e, let all = try? e.getAllElements().array() else { return [] }
    let n = name.lowercased()
    return all.filter { let t = $0.tagName().lowercased(); return t == n || t.hasSuffix(":" + n) }
  }

  static func resolve(_ dir: String, _ href: String) -> String {
    let h = (href.components(separatedBy: "#").first ?? "").removingPercentEncoding ?? href
    var out: [Substring] = []
    for p in (h.hasPrefix("/") ? h : dir + h).split(separator: "/") {
      if p == ".." { _ = out.popLast() } else if p != "." { out.append(p) }
    }
    return out.joined(separator: "/")
  }
  private static func dir(_ p: String) -> String { p.lastIndex(of: "/").map { String(p[...$0]) } ?? "" }

  struct Info {
    var title = "", author = "", intro = ""
    var cover: Data?
    var comic = false
    var chapters: [BookChapter] = []
  }

  func index() throws -> Info {
    guard let c = text("META-INF/container.xml"),
      let opfPath = Self.tags(Self.xml(c), "rootfile").compactMap({ try? $0.attr("full-path") }).first(where: { !$0.isEmpty }),
      let opf = text(opfPath).flatMap(Self.xml)
    else { throw AppError("不是有效的 EPUB") }
    let base = Self.dir(opfPath)
    func meta(_ n: String) -> String { Self.tags(opf, n).compactMap { (try? $0.text())?.trimmed }.first { !$0.isEmpty } ?? "" }
    var info = Info(title: meta("title"), author: meta("creator"), intro: HTMLText.format(meta("description")))

    struct Item { var id: String, path: String, type: String, props: String }
    func at(_ e: Element, _ k: String) -> String { (try? e.attr(k)) ?? "" }
    let items = Self.tags(opf, "item").map {
      Item(id: at($0, "id"), path: Self.resolve(base, at($0, "href")), type: at($0, "media-type"), props: at($0, "properties"))
    }
    let byId = Dictionary(items.map { ($0.id, $0) }) { a, _ in a }
    func isHTML(_ i: Item) -> Bool { i.type.contains("html") || i.path.lowercased().matches("\\.x?html?$") }

    // 封面：明確標示的優先，再來才是檔名含 cover 的圖
    let coverMeta = Self.tags(opf, "meta").first { at($0, "name") == "cover" }.map { at($0, "content") } ?? ""
    let covers = items.filter { $0.props.contains("cover-image") } + items.filter { !coverMeta.isEmpty && ($0.id == coverMeta || $0.path.hasSuffix(coverMeta)) }
      + items.filter { $0.type.hasPrefix("image/") && ($0.id + $0.path).lowercased().contains("cover") }
    info.cover = covers.lazy.compactMap { self.data($0.path) }.first { Typesetter.imageSize($0) != nil }

    // 目錄標題
    var titles: [String: String] = [:]
    func add(_ d: String, _ href: String, _ t: String) {
      let k = Self.resolve(d, href), v = WebBook.clean(t)
      if !v.isEmpty, titles[k] == nil { titles[k] = v }
    }
    for i in items where i.type.contains("ncx") || i.path.lowercased().hasSuffix(".ncx") {
      for p in Self.tags(text(i.path).flatMap(Self.xml), "navPoint") {
        let label = Self.tags(p, "navLabel").first.flatMap { try? $0.text() } ?? ""
        if let src = Self.tags(p, "content").first.map({ at($0, "src") }) { add(Self.dir(i.path), src, label) }
      }
    }
    for i in items where i.props.contains("nav") {
      let navs = Self.tags(text(i.path).flatMap(Self.xml), "nav")
      let toc = navs.first { at($0, "epub:type").contains("toc") } ?? navs.first
      for a in Self.tags(toc, "a") { add(Self.dir(i.path), at(a, "href"), (try? a.text()) ?? "") }
    }

    var spine = Self.tags(opf, "itemref").compactMap { byId[at($0, "idref")] }.filter(isHTML)
    if spine.isEmpty { spine = items.filter(isHTML) }
    var pics = 0, words = 0
    for i in spine {
      let (blocks, heading) = one(i.path)
      if blocks.isEmpty { continue }
      for b in blocks { if case .text(let t) = b { words += t.count } else { pics += 1 } }
      if titles[i.path] == nil, heading == nil, let last = info.chapters.indices.last {
        info.chapters[last].url += Self.join + i.path
        continue
      }
      let t = titles[i.path] ?? heading ?? (blocks.contains { if case .text = $0 { return true } else { return false } } ? "第 \(info.chapters.count + 1) 節" : "插圖")
      info.chapters.append(BookChapter(title: t, url: i.path, index: info.chapters.count))
    }
    if info.chapters.isEmpty { throw AppError("EPUB 裡沒有可讀的內容") }
    info.comic = pics >= 5 && words < pics * 30
    return info
  }

  private static let blockTags: Set<String> = [
    "p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "li", "tr", "section", "article", "blockquote", "ul", "ol", "table", "figure", "body", "hr", "dt", "dd",
  ]

  /// 一章由好幾個檔案接成時，路徑中間的分隔
  static let join = "\u{1F}"
  func content(_ path: String) -> ([Block], String?) {
    let l = path.components(separatedBy: Self.join).map(one)
    return (l.flatMap(\.0), l.first?.1)
  }
  private func one(_ path: String) -> ([Block], String?) {
    guard let h = text(path), let doc = try? SwiftSoup.parse(h) else { return ([], nil) }
    let d = Self.dir(path)
    var out: [Block] = []
    var buf = ""
    var heading: String?
    func flush() {
      for l in HTMLText.lines(buf).components(separatedBy: "\n") where !l.isEmpty { out.append(.text(l)) }
      buf = ""
    }
    func walk(_ n: Node) {
      if let t = n as? TextNode {
        buf += t.getWholeText().replacing("[\\r\\n\\t]+") { _ in " " }
        return
      }
      guard let e = n as? Element else { return }
      let t = e.tagName().lowercased()
      if ["script", "style", "rt", "rp", "head", "title"].contains(t) { return }
      if t == "br" { return flush() }
      if t == "img" || t == "image" {
        let src = ["src", "xlink:href", "href"].lazy.compactMap { try? e.attr($0) }.first { !$0.isEmpty }
        if let src, !src.hasPrefix("data:") {
          flush()
          out.append(.image(Self.resolve(d, src)))
        }
        return
      }
      let block = Self.blockTags.contains(t)
      if block { flush() }
      for c in e.getChildNodes() { walk(c) }
      if block {
        if heading == nil, t.matches("^h[1-3]$"), !buf.trimmed.isEmpty { heading = WebBook.clean(buf) }
        flush()
      }
    }
    if let b = doc.body() { walk(b) }
    if heading == nil, let t = (try? doc.title())?.trimmed, !t.isEmpty { heading = WebBook.clean(t) }
    return (out, heading)
  }
}
