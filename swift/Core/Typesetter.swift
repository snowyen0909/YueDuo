import CoreText
import Foundation
import ImageIO

#if canImport(UIKit)
  import UIKit
#else
  import AppKit
#endif

enum Block: Codable, Hashable, Sendable {
  case text(String)
  case image(String)
}

/// 匯入的字體。直接用檔案建立，不靠名稱找：不同檔案常常取同一個名字，用名稱會拿到先載入的那個
enum FontFiles {
  private static let all = Locked<[String: CTFontDescriptor]>([:])
  static func add(_ id: String, _ u: URL) -> Bool {
    guard let d = (CTFontManagerCreateFontDescriptorsFromURL(u as CFURL) as? [CTFontDescriptor])?.first else { return false }
    all.with { $0[id] = d }
    return true
  }
  static func remove(_ id: String) { all.with { $0[id] = nil } }
  static func has(_ id: String) -> Bool { all.with { $0[id] != nil } }
  static func font(_ id: String, _ size: CGFloat) -> CTFont? { all.with { $0[id] }.map { CTFontCreateWithFontDescriptor($0, size, nil) } }
}

/// 影響排版的參數；顏色不在裡面，換主題不用重排
struct PageStyle: Hashable, Sendable {
  var fontSize: CGFloat = 20
  /// 行高是字級的幾倍；段距同
  var lineHeight: CGFloat = 1.6
  var paraSpacing: CGFloat = 0.5
  /// 匯入字體的代號；nil 用系統字
  var font: String? = nil
  /// 段首空兩格
  var indent = true
  /// 上下捲動：每一塊只有實際用到的高度，圖不獨佔一頁
  var scroll = false
  /// 文字區大小
  var width: CGFloat = 0
  var height: CGFloat = 0
  var gap: CGFloat { fontSize * paraSpacing }
}

/// 混在字裡的圖、段評氣泡、評論卡片
final class Attachment: NSObject, @unchecked Sendable {
  enum Kind {
    case image(String)
    case badge(ParaComment)
    case card(CommentCard)
  }
  let kind: Kind
  /// 佔的位置與實際畫的大小（圖置中）
  let box: CGSize, size: CGSize
  init(_ k: Kind, box b: CGSize, size s: CGSize? = nil) {
    kind = k
    box = b
    size = s ?? b
  }
}

/// 排好的一頁。CTFrame 建立後不會再變，可以在任何執行緒畫。
/// 對外座標原點都在文字區左上角。
final class LaidPage: @unchecked Sendable {
  let frame: CTFrame
  let start: Int, length: Int
  let items: [(CGRect, Attachment)]
  /// 這頁實際用掉的高度（上下捲動用）
  let used: CGFloat
  private let height: CGFloat
  /// 每一行：範圍、上下緣、左緣
  private let lines: [(line: CTLine, range: NSRange, top: CGFloat, bottom: CGFloat, x: CGFloat)]

  init(frame: CTFrame, height: CGFloat, below: CGFloat, gap: CGFloat, ended: Bool) {
    self.frame = frame
    self.height = height
    let r = CTFrameGetVisibleStringRange(frame)
    start = r.location
    length = r.length
    let ls = CTFrameGetLines(frame) as? [CTLine] ?? []
    var org = [CGPoint](repeating: .zero, count: ls.count)
    CTFrameGetLineOrigins(frame, CFRange(), &org)
    var out: [(CTLine, NSRange, CGFloat, CGFloat, CGFloat)] = []
    var att: [(CGRect, Attachment)] = []
    for (i, l) in ls.enumerated() {
      var asc: CGFloat = 0, desc: CGFloat = 0
      CTLineGetTypographicBounds(l, &asc, &desc, nil)
      let c = CTLineGetStringRange(l), base = height - org[i].y
      out.append((l, NSRange(location: c.location, length: c.length), base - asc, base + desc, org[i].x))
      for r in CTLineGetGlyphRuns(l) as? [CTRun] ?? [] {
        guard let a = (CTRunGetAttributes(r) as NSDictionary)[Typesetter.attachment.rawValue] as? Attachment else { continue }
        let x = org[i].x + CTLineGetOffsetForStringIndex(l, CTRunGetStringRange(r).location, nil)
        // 氣泡跟字的中線對齊，圖和卡片貼著行底
        var y = height - org[i].y - a.box.height + (a.box.height - a.size.height) / 2
        if case .badge = a.kind { y = (base - asc + base + desc) / 2 - a.size.height / 2 }
        att.append((CGRect(x: x + (a.box.width - a.size.width) / 2, y: y, width: a.size.width, height: a.size.height), a))
      }
    }
    lines = out.map { ($0.0, $0.1, $0.2, $0.3, $0.4) }
    items = att
    used = org.last.map { height - $0.y + below + (ended ? gap : 0) } ?? 0
  }

  var images: [(CGRect, String)] { items.compactMap { if case .image(let n) = $0.1.kind { return ($0.0, n) } else { return nil } } }

  /// [ctx] 原點在左上；[origin] 是文字區左上角
  func draw(_ ctx: CGContext, origin: CGPoint, color: CGColor, image: (String) -> CGImage?) {
    ctx.saveGState()
    ctx.translateBy(x: origin.x, y: origin.y + height)
    ctx.scaleBy(x: 1, y: -1)
    ctx.textMatrix = .identity
    ctx.setFillColor(color)
    CTFrameDraw(frame, ctx)
    for (r, name) in images { if let i = image(name) { ctx.draw(i, in: CGRect(x: r.minX, y: height - r.maxY, width: r.width, height: r.height)) } }
    ctx.restoreGState()
  }

  /// 一段字在畫面上的位置，一行一塊
  func rects(_ r: NSRange) -> [CGRect] {
    lines.compactMap { l in
      let i = NSIntersectionRange(l.range, r)
      if i.length == 0 { return nil }
      let a = CTLineGetOffsetForStringIndex(l.line, i.location, nil), b = CTLineGetOffsetForStringIndex(l.line, NSMaxRange(i), nil)
      return CGRect(x: l.x + a, y: l.top - 2, width: max(b - a, 1), height: l.bottom - l.top + 4)
    }
  }
  /// 離這點最近的字
  func index(at p: CGPoint) -> Int? {
    guard let l = lines.min(by: { d($0, p) < d($1, p) }) else { return nil }
    let i = CTLineGetStringIndexForPosition(l.line, CGPoint(x: p.x - l.x, y: 0))
    return i == kCFNotFound ? nil : min(max(i, l.range.location), max(NSMaxRange(l.range) - 1, l.range.location))
  }
  private func d(_ l: (line: CTLine, range: NSRange, top: CGFloat, bottom: CGFloat, x: CGFloat), _ p: CGPoint) -> CGFloat { p.y < l.top ? l.top - p.y : p.y > l.bottom ? p.y - l.bottom : 0 }
}

final class ChapterLayout: @unchecked Sendable {
  let title: String
  let pages: [LaidPage]
  let text: NSString
  var length: Int { text.length }
  /// 每段在排版字串裡的起點、在 Flutter 版正文裡的起點、長度
  private let paras: [Para]
  /// [lead]：正式版正文裡這段前面的空白字數
  struct Para { let start: Int, ext: Int, lead: Int, len: Int }
  init(title: String, pages: [LaidPage], text: NSString, paras: [Para]) {
    self.title = title
    self.pages = pages
    self.text = text
    self.paras = paras
  }

  /// 頁首、段首及捲動座標都已排序，二分搜尋第一個超過目標的位置。
  static func upperBound<T: Comparable>(_ count: Int, _ target: T, _ value: (Int) -> T) -> Int {
    var lo = 0, hi = count
    while lo < hi {
      let mid = lo + (hi - lo) / 2
      if value(mid) <= target { lo = mid + 1 } else { hi = mid }
    }
    return lo
  }

  /// 排版位置 → Flutter 版位置
  func ext(of pos: Int) -> Int {
    let i = Self.upperBound(paras.count, pos) { paras[$0].start }
    guard i > 0 else { return 0 }
    let p = paras[i - 1]
    return pos == p.start ? p.ext : p.ext + p.lead + min(pos - p.start, p.len)
  }
  /// Flutter 版位置 → 排版位置
  func pos(ofExt e: Int) -> Int {
    let i = Self.upperBound(paras.count, e) { paras[$0].ext }
    guard e > 0, i > 0 else { return 0 }
    let p = paras[i - 1]
    return p.start + min(max(e - p.ext - p.lead, 0), p.len)
  }
  func page(at pos: Int) -> Int { max(Self.upperBound(pages.count, pos) { pages[$0].start } - 1, 0) }
  /// 這個位置所在的整段
  func paragraph(at pos: Int) -> NSRange { text.length == 0 ? NSRange() : text.paragraphRange(for: NSRange(location: min(pos, text.length - 1), length: 0)) }
  func string(_ r: NSRange) -> String { text.substring(with: NSIntersectionRange(r, NSRange(location: 0, length: text.length))).replacingOccurrences(of: "\u{FFFC}", with: "") }
}

enum Typesetter {
  static let attachment = NSAttributedString.Key("yueduo.attachment")

  private final class Box { let size: CGSize; init(_ s: CGSize) { size = s } }

  static func imageSize(_ d: Data) -> CGSize? {
    guard let s = CGImageSourceCreateWithData(d as CFData, nil), let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any],
      let w = (p[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue, let h = (p[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, w > 0, h > 0
    else { return nil }
    return CGSize(width: w, height: h)
  }

  static func badgeSize(_ c: ParaComment, _ fs: CGFloat) -> CGSize {
    CGSize(width: min(max(fs * 0.9 + CGFloat(c.shown.count) * fs * 0.44 + 14, 36), 80), height: min(max(fs * 1.05, 20), 32))
  }

  /// 可以在背景執行緒呼叫。[raw]：本機檔的原文，自帶縮排與空行
  /// 朗讀用的正文：每個字的位置和進度算法（ext）相同，看不到的東西用空白佔位
  static func spoken(_ blocks: [Block], extBase: Int = 0, raw: Bool = false) -> String {
    var s = String(repeating: " ", count: extBase)
    for b in blocks {
      switch b {
      case .text(let t): s += (raw ? "" : "\u{3000}\u{3000}") + ParaComments.mask(t) + "\n"
      case .image(let n): if raw { s += String(repeating: " ", count: n.utf16.count + 12) + "\n" }
      }
    }
    return s
  }

  static func layout(title: String, blocks: [Block], style s: PageStyle, extBase: Int = 0, raw: Bool = false, imageData: (String) -> Data?) -> ChapterLayout {
    let t0 = Date()
    let str = NSMutableAttributedString()
    let ctColor = NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String)
    let big = s.fontSize * 1.35
    let body: CTFont, bold: CTFont
    if let n = s.font, let x = FontFiles.font(n, s.fontSize), let f = FontFiles.font(n, big) {
      body = x
      bold = CTFontCreateCopyWithSymbolicTraits(f, big, nil, .traitBold, .traitBold) ?? f
    } else {
      body = CTFontCreateUIFontForLanguage(.system, s.fontSize, "zh-Hant" as CFString)!
      bold = CTFontCreateUIFontForLanguage(.emphasizedSystem, big, "zh-Hant" as CFString)!
    }

    func para(_ indent: CGFloat, _ line: CGFloat, _ after: CGFloat, _ align: NSTextAlignment) -> NSParagraphStyle {
      let p = NSMutableParagraphStyle()
      p.minimumLineHeight = line
      p.maximumLineHeight = line
      p.paragraphSpacing = after
      p.firstLineHeadIndent = indent
      p.alignment = align
      p.lineBreakMode = .byWordWrapping
      return p
    }
    let bodyLine = s.fontSize * s.lineHeight
    let bodyAttr: [NSAttributedString.Key: Any] = [.font: body, .kern: 0.4, .paragraphStyle: para(s.fontSize * 2, bodyLine, s.gap, .justified), ctColor: true]
    let flush = bodyAttr.merging([.paragraphStyle: para(0, bodyLine, s.gap, .justified)]) { $1 }
    let titleAttr: [NSAttributedString.Key: Any] = [.font: bold, .paragraphStyle: para(0, big * 1.5, s.gap * 2, .left), ctColor: true]
    // 圖和卡片那行依內容高度
    let plain: [NSAttributedString.Key: Any] = [.font: body, .paragraphStyle: para(0, 0, s.gap, .center), ctColor: true]

    /// 代理只能掛在佔位字元上，連換行一起掛會變成兩倍寬；顏色標記少了會讓後面的字變黑
    func attach(_ a: Attachment, _ base: [NSAttributedString.Key: Any], ascent: CGFloat? = nil) {
      var cb = CTRunDelegateCallbacks(
        version: kCTRunDelegateVersion1,
        dealloc: { Unmanaged<Box>.fromOpaque($0).release() },
        getAscent: { Unmanaged<Box>.fromOpaque($0).takeUnretainedValue().size.height },
        getDescent: { _ in 0 },
        getWidth: { Unmanaged<Box>.fromOpaque($0).takeUnretainedValue().size.width })
      let size = CGSize(width: a.box.width, height: ascent ?? a.box.height)
      guard let del = CTRunDelegateCreate(&cb, Unmanaged.passRetained(Box(size)).toOpaque()) else { return }
      str.append(NSAttributedString(string: "\u{FFFC}", attributes: base.merging([attachment: a, NSAttributedString.Key(kCTRunDelegateAttributeName as String): del]) { $1 }))
    }

    if !title.isEmpty { str.append(NSAttributedString(string: title + "\n", attributes: titleAttr)) }
    var paras: [ChapterLayout.Para] = []
    var ext = extBase
    for b in blocks {
      switch b {
      case .text(let t):
        let n = t.utf16.count
        if raw, t.trimmed.isEmpty {
          ext += n + 1
          continue
        }
        if let c = ParaComments.card(t) {
          paras.append(.init(start: str.length, ext: ext, lead: raw ? 0 : 2, len: 0))
          attach(Attachment(.card(c), box: CGSize(width: s.width, height: c.height)), plain)
          str.append(NSAttributedString(string: "\n", attributes: plain))
        } else {
          let (whole, cmt) = ParaComments.split(t)
          let lead = raw ? whole.prefix { " \t\u{3000}\u{A0}".contains($0) }.utf16.count : 2
          let clean = raw ? String(whole.dropFirst(lead)) : whole
          let bodyAttr = raw && lead == 0 && !s.indent ? flush : bodyAttr
          paras.append(.init(start: str.length, ext: ext, lead: lead, len: clean.utf16.count))
          str.append(NSAttributedString(string: clean, attributes: bodyAttr))
          if let cmt {
            let z = badgeSize(cmt, s.fontSize)
            attach(Attachment(.badge(cmt), box: CGSize(width: z.width + 6, height: z.height), size: z), bodyAttr, ascent: CTFontGetAscent(body))
          }
          str.append(NSAttributedString(string: "\n", attributes: bodyAttr))
        }
        ext += raw ? n + 1 : n + 3
      case .image(let name):
        if raw { ext += name.utf16.count + 13 }  // <img src="…"> 那行
        guard let d = imageData(name), let px = imageSize(d) else { continue }
        let fit = min(s.width / px.width, s.height / px.height)
        let k = min(s.width / px.width, s.height * 0.92 / px.height, 2)
        var size = CGSize(width: px.width * k, height: px.height * k), box = size
        // 夠大的插圖自己一頁、置中
        if !s.scroll, size.height > s.height * 0.55 {
          size = CGSize(width: px.width * fit, height: px.height * fit)
          box = CGSize(width: size.width, height: s.height * 0.995)
          size.height = min(size.height, box.height)
        }
        attach(Attachment(.image(name), box: box, size: size), plain)
        str.append(NSAttributedString(string: "\n", attributes: plain))
      }
    }

    let empty = str.length == 0
    if empty { str.append(NSAttributedString(string: " ", attributes: bodyAttr)) }
    let fs = CTFramesetterCreateWithAttributedString(str)
    let h = max(s.height, 1), path = CGPath(rect: CGRect(x: 0, y: 0, width: max(s.width, 1), height: h), transform: nil)
    // 固定行高時 CoreText 會把多出來的空間平分在字的上下
    let desc = CTFontGetDescent(body), below = desc + max((bodyLine - CTFontGetAscent(body) - desc) / 2, 0)
    var pages: [LaidPage] = []
    var pos = 0
    let all = str.string as NSString
    while pos < str.length {
      let f = CTFramesetterCreateFrame(fs, CFRange(location: pos, length: 0), path, nil)
      let n = CTFrameGetVisibleStringRange(f).length
      if n <= 0 { break }
      pages.append(LaidPage(frame: f, height: h, below: below, gap: s.gap, ended: all.character(at: pos + n - 1) == 10))
      pos += n
    }
    if pages.isEmpty { pages = [LaidPage(frame: CTFramesetterCreateFrame(fs, CFRange(), path, nil), height: h, below: below, gap: 0, ended: false)] }
    Perf.add("排版一章", t0)
    return ChapterLayout(title: title, pages: pages, text: empty ? "" : all.copy() as! NSString, paras: paras)
  }
}
