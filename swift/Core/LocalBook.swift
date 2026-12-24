import CoreGraphics
import Foundation
import ImageIO
import SwiftSoup

/// 讀二進位檔，超出範圍一律當 0
struct Bytes {
  let d: [UInt8]
  init(_ x: [UInt8]) { d = x }
  init(_ x: Data) { d = [UInt8](x) }
  var count: Int { d.count }
  subscript(_ i: Int) -> Int { d.indices.contains(i) ? Int(d[i]) : 0 }
  func be16(_ i: Int) -> Int { self[i] << 8 | self[i + 1] }
  func be32(_ i: Int) -> Int { be16(i) << 16 | be16(i + 2) }
  func le16(_ i: Int) -> Int { self[i] | self[i + 1] << 8 }
  func le32(_ i: Int) -> Int { le16(i) | le16(i + 2) << 16 }
  func slice(_ a: Int, _ b: Int) -> [UInt8] {
    let s = min(max(a, 0), d.count), e = min(max(b, s), d.count)
    return Array(d[s..<e])
  }
  func tag(_ i: Int, _ n: Int = 4) -> String { String(decoding: slice(i, i + n), as: UTF8.self) }
}

/// 匯入 TXT／MOBI／AZW3／UMD／PDF：拆好章節存進書的資料夾，之後和已下載的書一樣讀。
/// 存法與正式版相同（`<img src="localfile:img/0001.jpg">` 一行一張圖）。
enum LocalBook {
  static let extensions = ["txt", "epub", "mobi", "azw", "azw3", "prc", "umd", "pdf"]
  static let pdfType = 5

  struct Parsed {
    var name: String, author: String, intro = ""
    var chapters: [(title: String, body: String)] = []
    var cover: Data?
    var images: [(name: String, data: Data)] = []
    var comic = false
    var source: String?
  }

  static func isEPUB(_ b: Book) -> Bool { b.isLocal && b.bookUrl.lowercased().hasSuffix(".epub") }
  static func isPDF(_ b: Book) -> Bool { b.isLocal && (b.type == pdfType || b.bookUrl.lowercased().hasSuffix(".pdf")) }
  static func isTXT(_ b: Book) -> Bool { b.isLocal && b.originName.uppercased().hasSuffix("TXT") }
  static func pdfURL(_ b: Book) -> URL { ChapterStore.bookDir(b).appendingPathComponent("book.pdf") }

  static func imageLine(_ n: String) -> String { "<img src=\"localfile:img/\(n)\">" }
  static func imageOf(_ l: String) -> String? { l.contains("<img") ? l.groups("^\\s*<img\\s+src=\"([^\"]+)\"[^>]*>\\s*$")?[1] : nil }
  static func looksLikeComic(_ c: [(title: String, body: String)], _ n: Int) -> Bool {
    n >= 5 && c.reduce(0) { $0 + $1.body.components(separatedBy: "\n").reduce(0) { $0 + (imageOf($1) == nil ? $1.trimmed.count : 0) } } < n * 30
  }
  static func imageExt(_ b: [UInt8]) -> String {
    if b.starts(with: [0x89, 0x50]) { return "png" }
    if b.starts(with: [0x47, 0x49]) { return "gif" }
    if b.count > 11, b[8] == 0x57, b[9] == 0x45, b[10] == 0x42 { return "webp" }
    return b.starts(with: [0xFF, 0xD8]) ? "jpg" : ""
  }

  /// 檔名裡的書名與作者
  static func names(_ file: String) -> (String, String) {
    var base = file.components(separatedBy: "/").last ?? file
    if let d = base.lastIndex(of: "."), d > base.startIndex { base = String(base[..<d]) }
    let author = base.groups("作者\\s*[:：]?\\s*([^\\s\\]】)）]+)")?[1] ?? ""
    let n = base.groups("《(.+?)》")?[1] ?? base.removing("[（(\\[【].*?[)）\\]】]").splitting("\\s*作者")[0].trimmed
    return (n.isEmpty ? base : n, author)
  }

  // MARK: 匯入

  static func parse(_ d: Data, _ file: String) throws -> Parsed {
    switch (file as NSString).pathExtension.lowercased() {
    case "mobi", "azw", "azw3", "prc": return try Mobi.parse(d, file)
    case "umd": return try Umd.parse(d, file)
    default: return txt(d, file)
    }
  }

  /// Windows-1252 文字 → 原本的位元組；0x80–0x9F 的符號不在 Latin-1 裡，要另外對
  private static func western(_ s: String) -> Data? {
    let high: [UInt32: UInt8] = [
      0x20AC: 0x80, 0x201A: 0x82, 0x0192: 0x83, 0x201E: 0x84, 0x2026: 0x85, 0x2020: 0x86, 0x2021: 0x87, 0x02C6: 0x88, 0x2030: 0x89, 0x0160: 0x8A, 0x2039: 0x8B, 0x0152: 0x8C, 0x017D: 0x8E,
      0x2018: 0x91, 0x2019: 0x92, 0x201C: 0x93, 0x201D: 0x94, 0x2022: 0x95, 0x2013: 0x96, 0x2014: 0x97, 0x02DC: 0x98, 0x2122: 0x99, 0x0161: 0x9A, 0x203A: 0x9B, 0x0153: 0x9C, 0x017E: 0x9E, 0x0178: 0x9F,
    ]
    var d = Data()
    for c in s.precomposedStringWithCanonicalMapping.unicodeScalars {
      guard let b = c.value < 0x100 ? UInt8(c.value) : high[c.value] else { return nil }
      d.append(b)
    }
    return d
  }
  /// 網站給的檔名：簡體站常直接放 GBK 位元組，會被當成西歐文字變亂碼
  static func fileName(_ s: String) -> String {
    var n = URLText.decode(s)
    if !n.matches("[\\u4e00-\\u9fff]"), n.unicodeScalars.contains(where: { $0.value >= 0x80 }), let d = western(n) {
      if let t = String(data: d, encoding: .utf8) { n = t } else if let t = String(data: d, encoding: Charset.gb18030), t.matches("[\\u4e00-\\u9fff]") { n = t }
    }
    n = n.replacing("[/\\\\:\\u0000-\\u001f]") { _ in "_" }.trimmed
    return n.isEmpty ? "下載" : String(n.suffix(120))
  }

  static func `import`(_ d: Data, _ file: String) throws -> Book {
    let ext = (file as NSString).pathExtension.lowercased()
    var b = Book()
    b.origin = "local"
    b.originName = "本機 " + (ext.isEmpty ? "TXT" : ext.uppercased())
    let fm = FileManager.default
    if ext == "pdf" {
      guard d.starts(with: Data("%PDF-".utf8)) else { throw AppError("不是 PDF 檔") }
      (b.name, b.author) = names(file)
      b.bookUrl = "local://" + "\(file)|\(d.count)".md5 + "/" + file
      b.type = pdfType
      b.totalChapters = 1
      b.lastChapter = "全文"
      try d.write(to: pdfURL(b), options: .atomic)
      ChapterStore.saveToc(b, [BookChapter(title: "全文", url: b.bookUrl + "#0", index: 0)])
      if let c = PDFPages.render(pdfURL(b), 0, 600) { try? c.write(to: ChapterStore.bookDir(b).appendingPathComponent("cover")); b.coverUrl = "cover:local" }
      return b
    }
    let p = try parse(d, file)
    if p.chapters.isEmpty { throw AppError("讀不到內容") }
    b.name = p.name
    b.author = p.author
    b.intro = p.intro
    // 編號算法與正式版相同：同一個檔案在兩邊是同一本書
    b.bookUrl = "local://" + "\(file)|\(d.count)|\(p.name)".md5 + "/" + file
    b.type = p.comic ? 2 : 0
    let dir = ChapterStore.bookDir(b)
    if let s = p.source { try s.write(to: dir.appendingPathComponent("source.txt"), atomically: true, encoding: .utf8) }
    if !p.images.isEmpty {
      let i = dir.appendingPathComponent("img")
      try fm.createDirectory(at: i, withIntermediateDirectories: true)
      for (n, x) in p.images { try x.write(to: i.appendingPathComponent(n)) }
    }
    write(&b, p.chapters, comic: p.comic)
    if let c = p.cover ?? (p.comic ? p.images.first?.data : nil) {
      try? c.write(to: dir.appendingPathComponent("cover"))
      b.coverUrl = "cover:local"
    }
    return b
  }

  @discardableResult
  private static func write(_ b: inout Book, _ l: [(title: String, body: String)], comic: Bool = false) -> [BookChapter] {
    let dir = ChapterStore.bookDir(b), url = b.bookUrl
    let toc = l.enumerated().map { BookChapter(title: $1.title, url: "\(url)#\($0)", index: $0) }
    for (c, x) in zip(toc, l) {
      let t = comic ? x.body.components(separatedBy: "\n").compactMap(imageOf).joined(separator: "\n") : x.body
      try? t.write(to: dir.appendingPathComponent(c.url.md5 + ".txt"), atomically: true, encoding: .utf8)
    }
    ChapterStore.saveToc(b, toc)
    b.totalChapters = toc.count
    b.lastChapter = toc.last?.title ?? ""
    return toc
  }

  // MARK: TXT

  static func decode(_ d: Data) -> String {
    if d.starts(with: [0xEF, 0xBB, 0xBF]) { return String(decoding: d.dropFirst(3), as: UTF8.self) }
    if d.starts(with: [0xFF, 0xFE]) || d.starts(with: [0xFE, 0xFF]) { return String(data: d, encoding: .utf16) ?? "" }
    return String(data: d, encoding: .utf8) ?? Charset.decode(d, "gbk")
  }

  private static func txt(_ d: Data, _ file: String) -> Parsed {
    let t = decode(d).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    let (n, a) = names(file)
    var p = split(t, n, a)
    p.source = t
    return p
  }

  /// 依目錄規則拆章；沒指定就自動挑，找不到標題就每 6000 字一段
  static func split(_ text: String, _ name: String, _ author: String, rule: TxtTocRule? = nil) -> Parsed {
    let t = text as NSString
    let a = author.isEmpty ? t.substring(to: min(3000, t.length)).groups("作\\s*者\\s*[:：]\\s*([^\\s\\n]{1,20})")?[1] ?? "" : author
    var p = Parsed(name: name, author: a)
    let used = rule ?? TxtTocRules.pick(text)
    let l = (used?.titles(text) ?? []).filter { t.substring(with: $0.range).trimmed.count <= 60 }
    if l.count >= (rule == nil ? 2 : 1) {
      let pre = t.substring(to: l[0].range.location).trimmed
      if pre.count > 30 { p.chapters.append(("前言", pre)) }
      for (i, m) in l.enumerated() {
        let s = NSMaxRange(m.range), e = i + 1 < l.count ? l[i + 1].range.location : t.length
        let body = t.substring(with: NSRange(location: s, length: max(e - s, 0))).trimmed
        if body.isEmpty, i + 1 < l.count { continue }  // 卷名之類的空章
        p.chapters.append((m.title, body))
      }
    } else {
      var s = 0
      while s < t.length {
        var e = min(s + 6000, t.length)
        if e < t.length {
          let nl = t.range(of: "\n", range: NSRange(location: e, length: t.length - e)).location
          e = nl != NSNotFound && nl - e < 1500 ? nl : NSMaxRange(t.rangeOfComposedCharacterSequence(at: e - 1))
        }
        let body = t.substring(with: NSRange(location: s, length: e - s)).trimmed
        if !body.isEmpty { p.chapters.append(("第 \(p.chapters.count + 1) 段", body)) }
        s = e
      }
    }
    return p
  }

  /// 換一條目錄規則重新拆章（nil 自動挑）
  static func resplit(_ b: inout Book, _ rule: TxtTocRule?) throws -> [BookChapter] {
    let dir = ChapterStore.bookDir(b), src = dir.appendingPathComponent("source.txt"), old = ChapterStore.loadToc(b) ?? []
    func body(_ c: BookChapter) -> URL { dir.appendingPathComponent(c.url.md5 + ".txt") }
    let text: String
    if let t = try? String(contentsOf: src, encoding: .utf8) { text = t } else {
      text = old.map { c in (c.title == "前言" || c.title.matches("^第 \\d+ 段$") ? "" : c.title + "\n") + ((try? String(contentsOf: body(c), encoding: .utf8)) ?? "") + "\n" }.joined()
      try text.write(to: src, atomically: true, encoding: .utf8)
    }
    let p = split(text, b.name, b.author, rule: rule)
    if p.chapters.isEmpty { throw AppError("讀不到內容") }
    for c in old { try? FileManager.default.removeItem(at: body(c)) }
    return write(&b, p.chapters)
  }

  // MARK: HTML

  private static let blocks: Set<String> = ["p", "div", "br", "h1", "h2", "h3", "h4", "h5", "h6", "li", "tr", "blockquote", "section", "article", "pre", "hr"]
  /// 一段一行的文字；[image] 把圖的位址換成存好的檔名
  static func text(_ root: Node?, image: (String) -> String?) -> String {
    guard let root else { return "" }
    var s = ""
    func walk(_ n: Node) {
      if let t = n as? TextNode { return s += t.getWholeText().replacing("[ \\t\\r\\n]+") { _ in " " } }
      guard let e = n as? Element else { return }
      let t = e.tagName().lowercased()
      if ["script", "style", "rt", "rp", "head"].contains(t) { return }
      if t == "img" || t == "image" {
        let src = ["src", "xlink:href", "href", "recindex"].lazy.compactMap { try? e.attr($0) }.first { !$0.isEmpty }
        if let n = src.flatMap(image) { s += "\n\(imageLine(n))\n" }
        return
      }
      let b = blocks.contains(t)
      if b { s += "\n" }
      for c in e.getChildNodes() { walk(c) }
      if b { s += "\n" }
    }
    walk(root)
    return HTMLText.lines(s)
  }
}

// MARK: - MOBI／AZW／AZW3（沒有 DRM 的）

private enum Mobi {
  /// PalmDOC（LZ77 變形）
  static func palm(_ s: [UInt8]) -> [UInt8] {
    var o: [UInt8] = []
    o.reserveCapacity(s.count * 2)
    var i = 0
    while i < s.count {
      let c = s[i]
      i += 1
      switch c {
      case 1...8:
        let e = min(i + Int(c), s.count)
        o += s[i..<e]
        i = e
      case 0..<0x80: o.append(c)
      case 0xC0...:
        o.append(0x20)
        o.append(c ^ 0x80)
      default:
        if i >= s.count { return o }
        let p = Int(c) << 8 | Int(s[i])
        i += 1
        let dist = (p >> 3) & 0x7FF, n = (p & 7) + 3
        if dist == 0 || dist > o.count { continue }
        for _ in 0..<n { o.append(o[o.count - dist]) }
      }
    }
    return o
  }

  /// HUFF/CDIC（霍夫曼字典壓縮）
  final class Huff {
    private var first: [(len: Int, term: Bool, max: UInt64)] = []
    private var lo = [UInt64](repeating: 0, count: 33), hi = [UInt64](repeating: 0, count: 33)
    private var dict: [(data: [UInt8], done: Bool)?] = []

    init(_ h: Bytes, _ cdics: [Bytes]) throws {
      guard h.tag(0) == "HUFF" else { throw AppError("HUFF 資料損毀") }
      let a = h.be32(8), b = h.be32(12)
      for i in 0..<256 {
        let v = h.be32(a + i * 4), n = v & 0x1F
        first.append((n, v & 0x80 != 0, n == 0 ? 0 : (UInt64((v >> 8) + 1) << UInt64(32 - n)) &- 1))
      }
      for n in 1...32 {
        lo[n] = UInt64(h.be32(b + (n - 1) * 8)) << UInt64(32 - n)
        hi[n] = (UInt64(h.be32(b + (n - 1) * 8 + 4) + 1) << UInt64(32 - n)) &- 1
      }
      for c in cdics where c.tag(0) == "CDIC" {
        let n = min(1 << c.be32(12), c.be32(8) - dict.count)
        for i in 0..<max(n, 0) {
          let o = c.be16(16 + i * 2), l = c.be16(16 + o)
          dict.append((c.slice(18 + o, 18 + o + (l & 0x7FFF)), l & 0x8000 != 0))
        }
      }
    }
    func unpack(_ d: [UInt8]) -> [UInt8] {
      let b = Bytes(d)
      var o: [UInt8] = [], left = d.count * 8, pos = 0, n = 32
      func word(_ p: Int) -> UInt64 { UInt64(b.be32(p)) << 32 | UInt64(b.be32(p + 4)) }
      var x = word(0)
      while true {
        if n <= 0 {
          pos += 4
          x = word(pos)
          n += 32
        }
        let code = (x >> UInt64(n)) & 0xFFFF_FFFF
        var (len, term, top) = first[Int(code >> 24)]
        if !term {
          while len < 32, code < lo[len] { len += 1 }
          top = hi[len]
        }
        if len == 0 { break }
        n -= len
        left -= len
        if left < 0 { break }
        let r = Int((top &- code) >> UInt64(32 - len))
        guard dict.indices.contains(r), var e = dict[r] else { break }
        if !e.done {
          dict[r] = nil  // 避免循環參照
          e = (unpack(e.data), true)
          dict[r] = e
        }
        o += e.data
      }
      return o
    }
  }

  /// 每筆文字紀錄後面的附加資料長度
  static func trailing(_ r: [UInt8], _ flags: Int) -> Int {
    var size = 0
    for bit in 1..<16 where flags & (1 << bit) != 0 {
      let end = r.count - size
      if end <= 0 { break }
      var v = 0
      for i in max(end - 4, 0)..<end {
        if r[i] & 0x80 != 0 { v = 0 }
        v = v << 7 | Int(r[i] & 0x7F)
      }
      size += v
    }
    if flags & 1 != 0, r.count - size - 1 >= 0 { size += Int(r[r.count - size - 1] & 3) + 1 }
    return size
  }

  static func parse(_ d: Data, _ file: String) throws -> LocalBook.Parsed {
    let b = Bytes(d)
    if b.count < 78 { throw AppError("檔案太小，不是 MOBI") }
    let count = b.be16(76)
    func rec(_ i: Int) -> [UInt8] { i < count ? b.slice(b.be32(78 + i * 8), i + 1 < count ? b.be32(78 + (i + 1) * 8) : b.count) : [] }
    var (name, author) = LocalBook.names(file)
    let h = Bytes(rec(0))
    if h.be16(12) != 0 { throw AppError("這本書有 DRM 保護，沒辦法開啟") }
    guard h.tag(16) == "MOBI" else { throw AppError("不是 MOBI 格式") }
    let zip = h.be16(0), textLen = h.be32(4), texts = h.be16(8), head = h.be32(20), utf8 = h.be32(28) == 65001, version = h.be32(36)
    let firstImage = h.count > 112 ? h.be32(108) : 0xFFFF_FFFF
    let flags = head >= 0xE4 && h.count > 0xF4 ? h.be16(0xF2) : 0
    func str(_ x: [UInt8]) -> String { utf8 ? String(decoding: x, as: UTF8.self) : Charset.decode(Data(x), "gbk") }

    let off = h.be32(84), len = h.be32(88)
    if len > 0, off + len <= h.count {
      let t = str(h.slice(off, off + len)).trimmed
      if !t.isEmpty { name = t }
    }
    var intro = "", coverAt: Int?
    if h.be32(128) & 0x40 != 0, h.tag(16 + head) == "EXTH" {
      var p = 16 + head + 12
      for _ in 0..<h.be32(16 + head + 8) where p + 8 <= h.count {
        let type = h.be32(p), n = h.be32(p + 4)
        if n < 8 || p + n > h.count { break }
        let x = h.slice(p + 8, p + n), s = str(x).trimmed
        switch type {
        case 100: if !s.isEmpty { author = s }
        case 103: intro = HTMLText.format(s)
        case 503: if !s.isEmpty { name = s }
        case 201: coverAt = Bytes(x).be32(0)
        default: break
        }
        p += n
      }
    }

    var huff: Huff?
    if zip == 17480 {
      let r = h.be32(112), n = h.be32(116)
      if r == 0 || n == 0 { throw AppError("MOBI 壓縮資料不完整") }
      huff = try Huff(Bytes(rec(r)), (1..<max(n, 1)).map { Bytes(rec(r + $0)) })
    } else if zip != 1, zip != 2 { throw AppError("不支援的 MOBI 壓縮方式（\(zip)）") }
    var raw: [UInt8] = []
    for i in 1...max(texts, 1) where i < count {
      var r = rec(i)
      let t = trailing(r, flags)
      if t > 0, t < r.count { r.removeLast(t) }
      raw += zip == 2 ? palm(r) : huff?.unpack(r) ?? r
    }
    if textLen > 0, raw.count > textLen { raw.removeLast(raw.count - textLen) }

    var p = LocalBook.Parsed(name: name, author: author, intro: intro)
    if let c = coverAt, firstImage != 0xFFFF_FFFF, c < count {
      let i = rec(firstImage + c)
      if !LocalBook.imageExt(i).isEmpty { p.cover = Data(i) }
    }
    // 書裡的圖：MOBI 6 用 recindex，KF8 用 kindle:embed:XXXX（32 進位，從 1 起算）
    var have: [Int: String] = [:]
    func img(_ s: String) -> String? {
      let k = s.groups("kindle:embed:([0-9A-Va-v]+)")?[1].flatMap { Int($0, radix: 32) } ?? Int(s.trimmed)
      guard firstImage != 0xFFFF_FFFF, let k, k >= 1 else { return nil }
      if let n = have[k] { return n }
      let x = rec(firstImage + k - 1), e = LocalBook.imageExt(x)
      if e.isEmpty { return nil }
      let n = String(format: "%04d.%@", p.images.count + 1, e)
      p.images.append((n, Data(x)))
      have[k] = n
      return n
    }

    p.chapters = version >= 8 ? kf8(str(raw), img) : try mobi6(raw, str, img)
    // 圖沒被引用到（少數漫畫檔）：依序全收
    if p.images.isEmpty, p.chapters.reduce(0, { $0 + $1.body.trimmed.count }) < 200, firstImage < count {
      var l: [String] = []
      for r in firstImage..<count {
        guard let n = img("\(r - firstImage + 1)") else { break }
        l.append(LocalBook.imageLine(n))
      }
      if !l.isEmpty { p.chapters = [(name, l.joined(separator: "\n"))] }
    }
    p.comic = LocalBook.looksLikeComic(p.chapters, p.images.count)
    if p.comic, p.chapters.count > 1 {
      // 沒有圖的章（版權頁之類）略過；一頁一章的合成一章
      p.chapters = p.chapters.filter { $0.body.contains("<img") }
      if p.images.count < p.chapters.count * 2 { p.chapters = [(name, p.chapters.map(\.body).joined(separator: "\n"))] }
    }
    if p.chapters.count < 2, !p.comic {
      let plain = LocalBook.text(try HTMLText.parse(str(raw)).body(), image: img)
      p.chapters = LocalBook.split(plain, name, author).chapters
    }
    return p
  }

  private static func title(_ d: Document, _ body: String, _ n: Int) -> String {
    let h = (try? d.select("h1, h2, h3").first()?.text())?.trimmed ?? ""
    let t = h.isEmpty ? body.components(separatedBy: "\n").first { !$0.trimmed.isEmpty && LocalBook.imageOf($0) == nil } ?? "第 \(n) 部分" : h
    return t.count > 40 ? t.prefix(40) + "…" : t
  }
  private static func drop(_ b: String, _ t: String) -> String { b.trimmed.hasPrefix(t) ? b.trimmed.dropPrefix(t.count).trimmed : b.trimmed }

  /// 依書內目錄（<a filepos=…>）切章；沒有就依分頁符號
  private static func mobi6(_ raw: [UInt8], _ str: ([UInt8]) -> String, _ img: (String) -> String?) throws -> [(title: String, body: String)] {
    // 位置是位元組，用 Latin-1 找連結才對得上
    let s = String(bytes: raw, encoding: .isoLatin1) ?? ""
    var marks: [Int: String] = [:]
    _ = s.replacing("<a[^>]*filepos=[\"']?0*(\\d+)[\"']?[^>]*>([\\s\\S]*?)</a>", .caseInsensitive) { g in
      let t = HTMLText.format(str((g[2] ?? "").unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) })).replacingOccurrences(of: "\n", with: " ").trimmed
      if let p = Int(g[1] ?? ""), p > 0, p < raw.count, !t.isEmpty, t.count < 60, marks[p] == nil { marks[p] = t }
      return ""
    }
    var out: [(String, String)] = []
    if marks.count >= 2 {
      let k = marks.keys.sorted()
      for (i, a) in k.enumerated() {
        let b = LocalBook.text(try HTMLText.parse(str(Array(raw[a..<(i + 1 < k.count ? k[i + 1] : raw.count)]))).body(), image: img)
        if !b.trimmed.isEmpty { out.append((marks[a]!, drop(b, marks[a]!))) }
      }
      return out
    }
    for x in str(raw).splitting("(?i)<mbp:pagebreak\\s*/?>") {
      let d = try HTMLText.parse(x), b = LocalBook.text(d.body(), image: img)
      if !b.trimmed.isEmpty { out.append((title(d, b, out.count + 1), b)) }
    }
    return out
  }

  /// KF8（AZW3）：每個內部 HTML 檔當成一章
  private static func kf8(_ s: String, _ img: (String) -> String?) -> [(title: String, body: String)] {
    var out: [(String, String)] = []
    for x in s.splitting("(?i)(?=<\\?xml|<html)") {
      guard let d = try? HTMLText.parse(x) else { continue }
      let b = LocalBook.text(d.body(), image: img)
      if b.trimmed.count < 2 { continue }
      let t = title(d, b, out.count + 1)
      out.append((t, drop(b, t)))
    }
    return out
  }
}

// MARK: - UMD

private enum Umd {
  static func parse(_ d: Data, _ file: String) throws -> LocalBook.Parsed {
    let b = Bytes(d)
    guard d.starts(with: [0x89, 0x9B, 0x9A, 0xDE]) else { throw AppError("不是 UMD 格式") }
    var (name, author) = LocalBook.names(file)
    var i = 4, last = 0, type = 1
    var offs: [Int] = [], titles: [String] = [], text: [UInt8] = [], cover: Data?
    func u16(_ x: [UInt8]) -> String { String(decoding: stride(from: 0, to: x.count - 1, by: 2).map { UInt16(x[$0]) | UInt16(x[$0 + 1]) << 8 }, as: UTF16.self) }
    while i < b.count {
      if b[i] == 0x23, i + 5 <= b.count {
        let id = b.le16(i + 1), n = b[i + 4], x = b.slice(i + 5, i + n)
        if id == 1, let t = x.first { type = Int(t) }
        if id == 2, !u16(x).trimmed.isEmpty { name = u16(x).trimmed }
        if id == 3 { author = u16(x).trimmed }
        last = id
        i += max(n, 5)
      } else if b[i] == 0x24, i + 9 <= b.count {
        let e = min(max(i + b.le32(i + 5), i + 9), b.count), x = b.slice(i + 9, e)
        switch last {
        case 0x83: offs += stride(from: 0, to: x.count - 3, by: 4).map { Bytes(x).le32($0) }
        case 0x84:
          var k = 0
          while k < x.count {
            let l = Int(x[k])
            titles.append(u16(Bytes(x).slice(k + 1, k + 1 + l)).trimmed)
            k += 1 + l
          }
        case 0x82: cover = cover ?? Data(x)
        default:
          // zlib：去掉兩個位元組的檔頭就是 deflate
          if x.count > 2, x[0] == 0x78, let o = try? (Data(x.dropFirst(2)) as NSData).decompressed(using: .zlib) { text += [UInt8](o as Data) }
        }
        if [0x83, 0x84, 0x82].contains(last) { last = -1 }
        i = e
      } else { i += 1 }
    }
    if type != 1 { throw AppError("只支援文字版 UMD（漫畫版 UMD 不支援）") }
    // U+2029 是段落分隔
    let all = u16(text).replacingOccurrences(of: "\u{2029}", with: "\n").replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    let raw = u16(text) as NSString
    if all.trimmed.isEmpty { throw AppError("讀不到 UMD 的內容") }
    var p = LocalBook.Parsed(name: name, author: author, cover: cover)
    if offs.count >= 2, offs.count == titles.count {
      for k in offs.indices {
        let a = min(offs[k] / 2, raw.length), e = k + 1 < offs.count ? min(max(offs[k + 1] / 2, a), raw.length) : raw.length
        let body = raw.substring(with: NSRange(location: a, length: e - a)).replacingOccurrences(of: "\u{2029}", with: "\n").replacingOccurrences(of: "\r", with: "\n").trimmed
        if !body.isEmpty { p.chapters.append((titles[k].isEmpty ? "第 \(k + 1) 章" : titles[k], body)) }
      }
    }
    if p.chapters.count < 2 { p.chapters = LocalBook.split(all, name, author).chapters }
    return p
  }
}

// MARK: - PDF

/// 漫畫模式：一頁畫成一張圖
enum PDFPages {
  static func count(_ u: URL) -> Int { CGPDFDocument(u as CFURL)?.numberOfPages ?? 0 }
  static func render(_ u: URL, _ i: Int, _ width: CGFloat) -> Data? {
    guard let p = CGPDFDocument(u as CFURL)?.page(at: i + 1) else { return nil }
    let box = p.getBoxRect(.cropBox), turned = p.rotationAngle % 180 != 0
    let size = turned ? CGSize(width: box.height, height: box.width) : box.size
    if size.width < 1 || size.height < 1 { return nil }
    let k = min(width / size.width, 6000 / size.height), w = Int(size.width * k), h = Int(size.height * k)
    guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
    c.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    c.fill(CGRect(x: 0, y: 0, width: w, height: h))
    c.interpolationQuality = .high
    c.scaleBy(x: k, y: k)
    c.concatenate(p.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
    c.drawPDFPage(p)
    guard let m = c.makeImage() else { return nil }
    let out = NSMutableData()
    guard let d = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(d, m, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
    return CGImageDestinationFinalize(d) ? out as Data : nil
  }
}
