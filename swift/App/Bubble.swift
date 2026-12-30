import PhotosUI
import SwiftUI
import UIKit

/// 畫段評氣泡，閱讀頁和設定預覽共用
enum BubbleArt {
  private static let cache = NSCache<NSString, UIImage>()
  static func picture(_ s: BubbleStyle) -> UIImage? {
    if s.file.isEmpty { return nil }
    if let i = cache.object(forKey: s.file as NSString) { return i }
    guard let i = UIImage(contentsOfFile: s.url.path) else { return nil }
    cache.setObject(i, forKey: s.file as NSString)
    return i
  }

  static func draw(_ ctx: CGContext, _ r: CGRect, _ c: ParaComment, _ size: CGFloat, _ fg: RGB, _ s: BubbleStyle) {
    let tint = s.color.map { RGB($0) } ?? fg, k = CGFloat(s.scale)
    let fs = min(max(size * 0.58, 10), 15) * k
    var ink = tint.alpha(0.8), body = r
    switch s.shape {
    case .image:
      picture(s)?.draw(in: r)
      ink = tint
    case .plain: break
    case .pill, .tail, .box:
      let p: UIBezierPath
      if s.shape == .tail {
        body.size.height -= r.height * 0.14
        p = tail(body.insetBy(dx: 0.5, dy: 0.5), r.height * 0.14)
      } else { p = UIBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), cornerRadius: s.shape == .box ? r.height * 0.22 : r.height / 2) }
      tint.alpha(s.fill).ui.setFill()
      p.fill()
      tint.alpha(max(0.28, s.fill)).ui.setStroke()
      p.lineWidth = 0.9
      p.stroke()
      // 底色夠濃時改用看得清楚的字
      if s.fill > 0.5 { ink = tint.on }
    }
    let icon = s.showsIcon && s.shape != .image, f = UIFont.systemFont(ofSize: fs, weight: .semibold), text = c.shown as NSString
    let w = s.count ? text.size(withAttributes: [.font: f]).width : 0, all = w + (icon ? fs : 0) + (icon && s.count ? 3 * k : 0)
    // 圖比較窄時字縮小，不超出去
    let fit = min(1, (body.width - 2) / max(all, 1))
    ctx.saveGState()
    ctx.translateBy(x: body.midX, y: body.midY)
    ctx.scaleBy(x: fit, y: fit)
    if icon { TextCanvas.icon("chat_bubble_outline_rounded", fs, ink, CGPoint(x: -all / 2, y: -fs / 2)) }
    if s.count { text.draw(at: CGPoint(x: all / 2 - w, y: -f.lineHeight / 2), withAttributes: [.font: f, .foregroundColor: ink.ui]) }
    ctx.restoreGState()
  }
  /// 左下角有小尾巴的對話框
  private static func tail(_ r: CGRect, _ t: CGFloat) -> UIBezierPath {
    let q = r.height * 0.4, p = UIBezierPath()
    p.move(to: CGPoint(x: r.minX + q, y: r.minY))
    p.addArc(withCenter: CGPoint(x: r.maxX - q, y: r.minY + q), radius: q, startAngle: -.pi / 2, endAngle: 0, clockwise: true)
    p.addArc(withCenter: CGPoint(x: r.maxX - q, y: r.maxY - q), radius: q, startAngle: 0, endAngle: .pi / 2, clockwise: true)
    p.addLine(to: CGPoint(x: r.minX + q + t * 1.8, y: r.maxY))
    p.addLine(to: CGPoint(x: r.minX + q * 0.8, y: r.maxY + t))
    p.addLine(to: CGPoint(x: r.minX + q, y: r.maxY))
    p.addArc(withCenter: CGPoint(x: r.minX + q, y: r.maxY - q), radius: q, startAngle: .pi / 2, endAngle: .pi, clockwise: true)
    p.addArc(withCenter: CGPoint(x: r.minX + q, y: r.minY + q), radius: q, startAngle: .pi, endAngle: .pi * 1.5, clockwise: true)
    p.close()
    return p
  }

  static func image(_ n: String, _ size: CGFloat, _ fg: RGB, _ s: BubbleStyle) -> UIImage {
    let c = ParaComment(count: n, url: "", title: ""), z = s.size(c, size)
    return UIGraphicsImageRenderer(size: z).image { draw($0.cgContext, CGRect(origin: .zero, size: z), c, size, fg, s) }
  }

  /// 縮小後存成有透明背景的圖
  static func add(_ d: Data, _ s: inout BubbleStyle) throws {
    guard let src = CGImageSourceCreateWithData(d as CFData, nil),
      let i = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 300] as CFDictionary),
      i.height > 0, let png = UIImage(cgImage: i).pngData() else { throw AppError("不是可用的圖片") }
    let n = "\(Int(Date().timeIntervalSince1970 * 1000)).png"
    try png.write(to: BubbleStyle.folder.appendingPathComponent(n), options: .atomic)
    if !s.file.isEmpty { try? FileManager.default.removeItem(at: s.url) }
    s.file = n
    s.aspect = min(max(Double(i.width) / Double(i.height), 0.4), 3)
    s.shape = .image
  }
}

/// 閱讀設定 → 段評氣泡
struct BubbleEditor: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  let theme: ReaderTheme
  @State private var s = BubbleStyle.saved
  @State private var picking = false
  @State private var picked: PhotosPickerItem?
  private static let shapes: [(BubbleStyle.Shape, String)] = [(.pill, "膠囊"), (.tail, "對話框"), (.box, "方框"), (.plain, "無框"), (.image, "圖片")]

  @MainActor static func show(_ t: ReaderTheme) { Sheet.show { BubbleEditor(theme: t) } }

  var body: some View {
    let fs = CGFloat(Prefs.shared.num("fontSize"))
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text(tr("段評氣泡")).fs(16, .bold)
        Spacer()
        Button(tr("還原")) {
          var n = BubbleStyle()
          (n.file, n.aspect) = (s.file, s.aspect)
          put(n)
        }.buttonStyle(FilledStyle(kind: .text, height: 32))
      }
      VStack(alignment: .leading, spacing: fs * 0.7) {
        ForEach([("天色漸暗，街燈亮起來。", "8"), ("他翻開書，紙頁沙沙作響。", "126")], id: \.1) { t, n in
          HStack(spacing: 4) {
            Text(tr(t)).font(.system(size: fs)).fg(theme.fg).lineLimit(1).minimumScaleFactor(0.6)
            Image(uiImage: BubbleArt.image(n, fs, theme.fg, s))
          }
        }
      }.padding(16).frame(maxWidth: .infinity, alignment: .leading).background(theme.bg.color, in: RoundedRectangle(cornerRadius: 16))
      Segmented(items: Self.shapes, value: Binding(get: { s.shape }, set: { v in
        if v == .image, BubbleArt.picture(s) == nil { return picking = true }
        change { $0.shape = v }
      }))
      if s.shape == .image {
        Menu {
          Button(tr("從相簿選擇")) { picking = true }
          Button(tr("從檔案選擇")) { Files.pick([.image]) { l in if let u = l.first, let d = try? Data(contentsOf: u) { add(d) } } }
        } label: { IconLabel("photo_library_outlined", "換一張").fs(14, .bold).fg(cs.ink).frame(maxWidth: .infinity).frame(height: 44).background(cs.deep.color, in: RoundedRectangle(cornerRadius: 12)) }
      }
      slider("大小", s.scale, 0.7...1.4) { v in s.scale = (v * 20).rounded() / 20 }
      if s.shape != .image, s.shape != .plain { slider("濃淡", s.fill, 0...1) { v in s.fill = (v * 50).rounded() / 50 } }
      HStack(spacing: 8) {
        Text(tr(s.shape == .image ? "數字" : "顏色")).fs(14).frame(width: 40, alignment: .leading)
        Chip(text: "跟隨文字", on: s.color == nil) { change { $0.color = nil } }
        Button { ColorPicker.show(s.color.map { RGB($0) } ?? theme.fg, tr("氣泡顏色")) { c in change { $0.color = c.v } } } label: {
          HStack(spacing: 6) {
            Circle().fill((s.color.map { RGB($0) } ?? theme.fg).color).frame(width: 16, height: 16)
            Text(tr("自訂")).fs(14, .medium)
          }.fg(cs.ink).padding(.horizontal, 12).frame(height: 34).background(cs.card.color, in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).stroke((s.color == nil ? cs.line : cs.ink).color, lineWidth: s.color == nil ? 1 : 1.5) }
        }.buttonStyle(.plain)
      }
      HStack(spacing: 8) {
        Text(tr("顯示")).fs(14).frame(width: 40, alignment: .leading)
        Chip(text: "數量", on: s.count) { change { $0.count.toggle(); if !$0.count { $0.icon = true } } }
        if s.shape != .image { Chip(text: "圖示", on: s.icon) { change { $0.icon.toggle(); if !$0.icon { $0.count = true } } } }
      }
    }
    .padding(EdgeInsets(top: 0, leading: 20, bottom: 16, trailing: 20))
    .photosPicker(isPresented: $picking, selection: $picked, matching: .images)
    .onChange(of: picked) { i in
      guard let i else { return }
      picked = nil
      Task { if let d = try? await i.loadTransferable(type: Data.self) { add(d) } else { app.show("讀不到這張圖片") } }
    }
  }
  private func slider(_ t: String, _ v: Double, _ r: ClosedRange<Double>, _ f: @escaping (Double) -> Void) -> some View {
    HStack(spacing: 12) {
      Text(tr(t)).fs(14).frame(width: 40, alignment: .leading)
      // 放手才存，免得邊拖邊重排整章
      YDSlider(value: Binding(get: { v }, set: f), range: r) { put(s) }
      Text("\(Int((v * 100).rounded()))%").fs(13).fg(cs.soft).frame(width: 44, alignment: .trailing)
    }.frame(height: 36)
  }
  private func change(_ f: (inout BubbleStyle) -> Void) {
    var n = s
    f(&n)
    put(n)
  }
  private func put(_ n: BubbleStyle) {
    s = n
    Prefs.shared.set(BubbleStyle.key, n.dict)
  }
  private func add(_ d: Data) {
    var n = s
    do {
      try BubbleArt.add(d, &n)
      put(n)
    } catch { app.show(error.localizedDescription) }
  }
}
