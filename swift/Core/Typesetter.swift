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

/// 影響排版的參數；顏色不在裡面，換主題不用重排
struct PageStyle: Hashable, Sendable {
  var fontSize: CGFloat = 20
  var lineHeight: CGFloat = 1.6
  var paraSpacing: CGFloat = 0.5
  /// 文字區大小
  var width: CGFloat = 0
  var height: CGFloat = 0
}

/// 排好的一頁。CTFrame 建立後不會再變，可以在任何執行緒畫。
final class LaidPage: @unchecked Sendable {
  let frame: CTFrame
  let start: Int
  let images: [(CGRect, String)]
  init(frame: CTFrame, start: Int, images: [(CGRect, String)]) {
    self.frame = frame
    self.start = start
    self.images = images
  }

  /// [ctx] 原點在左上；[origin] 是文字區左上角
  func draw(_ ctx: CGContext, origin: CGPoint, height: CGFloat, color: CGColor, image: (String) -> CGImage?) {
    ctx.saveGState()
    ctx.translateBy(x: origin.x, y: origin.y + height)
    ctx.scaleBy(x: 1, y: -1)
    ctx.textMatrix = .identity
    ctx.setFillColor(color)
    CTFrameDraw(frame, ctx)
    for (r, name) in images { if let i = image(name) { ctx.draw(i, in: r) } }
    ctx.restoreGState()
  }
}

final class ChapterLayout: @unchecked Sendable {
  let pages: [LaidPage]
  let length: Int
  /// 每段在排版字串裡的起點、在 Flutter 版正文裡的起點、長度
  private let paras: [(start: Int, ext: Int, len: Int)]
  init(pages: [LaidPage], length: Int, paras: [(start: Int, ext: Int, len: Int)]) {
    self.pages = pages
    self.length = length
    self.paras = paras
  }

  /// 排版位置 → Flutter 版位置
  func ext(of pos: Int) -> Int {
    guard let p = paras.last(where: { $0.start <= pos }) else { return 0 }
    return pos == p.start ? p.ext : p.ext + 2 + min(pos - p.start, p.len)
  }
  /// Flutter 版位置 → 排版位置
  func pos(ofExt e: Int) -> Int {
    guard e > 0, let p = paras.last(where: { $0.ext <= e }) else { return 0 }
    return p.start + min(max(e - p.ext - 2, 0), p.len)
  }
  func page(at pos: Int) -> Int { max((pages.firstIndex { $0.start > pos } ?? pages.count) - 1, 0) }
}

enum Typesetter {
  private static let imageKey = NSAttributedString.Key("yueduo.image")

  private final class Box { let size: CGSize; init(_ s: CGSize) { size = s } }

  static func imageSize(_ d: Data) -> CGSize? {
    guard let s = CGImageSourceCreateWithData(d as CFData, nil), let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any],
      let w = (p[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue, let h = (p[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, w > 0, h > 0
    else { return nil }
    return CGSize(width: w, height: h)
  }

  /// 可以在背景執行緒呼叫
  static func layout(title: String, blocks: [Block], style s: PageStyle, extBase: Int = 0, imageData: (String) -> Data?) -> ChapterLayout {
    let t0 = Date()
    let str = NSMutableAttributedString()
    let ctColor = NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String)
    let body = CTFontCreateUIFontForLanguage(.system, s.fontSize, "zh-Hant" as CFString)!
    let bold = CTFontCreateUIFontForLanguage(.emphasizedSystem, (s.fontSize * 1.3).rounded(), "zh-Hant" as CFString)!

    func para(_ indent: CGFloat, _ after: CGFloat, _ align: NSTextAlignment) -> NSParagraphStyle {
      let p = NSMutableParagraphStyle()
      p.lineSpacing = s.fontSize * max(s.lineHeight - 1.2, 0)
      p.paragraphSpacing = after
      p.firstLineHeadIndent = indent
      p.alignment = align
      p.lineBreakMode = .byWordWrapping
      return p
    }
    let bodyAttr: [NSAttributedString.Key: Any] = [.font: body, .paragraphStyle: para(s.fontSize * 2, s.fontSize * s.paraSpacing, .justified), ctColor: true]
    let titleAttr: [NSAttributedString.Key: Any] = [.font: bold, .paragraphStyle: para(0, s.fontSize * 1.2, .left), ctColor: true]
    let imgPara = para(0, s.fontSize * s.paraSpacing, .center)

    if !title.isEmpty { str.append(NSAttributedString(string: title + "\n", attributes: titleAttr)) }
    var paras: [(start: Int, ext: Int, len: Int)] = []
    var ext = extBase
    for b in blocks {
      switch b {
      case .text(let t):
        let n = t.utf16.count
        paras.append((str.length, ext, n))
        ext += n + 3
        str.append(NSAttributedString(string: t + "\n", attributes: bodyAttr))
      case .image(let name):
        guard let d = imageData(name), let px = imageSize(d) else { continue }
        let k = min(s.width / px.width, s.height * 0.92 / px.height, 2)
        let size = CGSize(width: px.width * k, height: px.height * k)
        var cb = CTRunDelegateCallbacks(
          version: kCTRunDelegateVersion1,
          dealloc: { Unmanaged<Box>.fromOpaque($0).release() },
          getAscent: { Unmanaged<Box>.fromOpaque($0).takeUnretainedValue().size.height },
          getDescent: { _ in 0 },
          getWidth: { Unmanaged<Box>.fromOpaque($0).takeUnretainedValue().size.width })
        guard let del = CTRunDelegateCreate(&cb, Unmanaged.passRetained(Box(size)).toOpaque()) else { continue }
        // 代理只能掛在圖的字元上，連換行一起掛會變成兩倍寬；顏色標記少了會讓後面的字變黑
        let plain: [NSAttributedString.Key: Any] = [.font: body, .paragraphStyle: imgPara, ctColor: true]
        let pic = plain.merging([imageKey: name, NSAttributedString.Key(kCTRunDelegateAttributeName as String): del]) { $1 }
        str.append(NSAttributedString(string: "\u{FFFC}", attributes: pic))
        str.append(NSAttributedString(string: "\n", attributes: plain))
      }
    }

    let fs = CTFramesetterCreateWithAttributedString(str)
    let path = CGPath(rect: CGRect(x: 0, y: 0, width: max(s.width, 1), height: max(s.height, 1)), transform: nil)
    var pages: [LaidPage] = []
    var pos = 0
    while pos < str.length {
      let f = CTFramesetterCreateFrame(fs, CFRange(location: pos, length: 0), path, nil)
      let n = CTFrameGetVisibleStringRange(f).length
      if n <= 0 { break }
      pages.append(LaidPage(frame: f, start: pos, images: images(in: f)))
      pos += n
    }
    if pages.isEmpty {
      pages = [LaidPage(frame: CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(NSAttributedString(string: " ")), CFRange(), path, nil), start: 0, images: [])]
    }
    Perf.add("排版一章", t0)
    return ChapterLayout(pages: pages, length: str.length, paras: paras)
  }

  private static func images(in f: CTFrame) -> [(CGRect, String)] {
    let lines = CTFrameGetLines(f) as? [CTLine] ?? []
    var org = [CGPoint](repeating: .zero, count: lines.count)
    CTFrameGetLineOrigins(f, CFRange(), &org)
    var out: [(CGRect, String)] = []
    for (i, l) in lines.enumerated() {
      for r in CTLineGetGlyphRuns(l) as? [CTRun] ?? [] {
        guard let name = (CTRunGetAttributes(r) as NSDictionary)[imageKey.rawValue] as? String else { continue }
        var asc: CGFloat = 0
        let w = CTRunGetTypographicBounds(r, CFRange(), &asc, nil, nil)
        if asc < 2 || CTRunGetGlyphCount(r) == 0 { continue }
        let x = CTLineGetOffsetForStringIndex(l, CTRunGetStringRange(r).location, nil)
        // 同一張圖的換行字元會是另一個 run，只取真正有寬度的
        if w > 2 { out.append((CGRect(x: org[i].x + x, y: org[i].y, width: CGFloat(w), height: asc), name)) }
      }
    }
    return out
  }
}
