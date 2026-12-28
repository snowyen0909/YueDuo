import CoreImage.CIFilterBuiltins
import PhotosUI
import SwiftUI
import UIKit

/// 閱讀頁的圖片背景：日間、夜間各一張，可調遮罩、模糊和文字深淺
enum Backdrop {
  struct Look: Equatable {
    var file = "", mask = 0.35, blur = 0.0
    /// 文字用淺色（遮罩跟著用深色）
    var light = false
    var dict: [String: Any] { ["file": file, "mask": mask, "blur": blur, "light": light] }
  }
  private static func key(_ night: Bool) -> String { night ? "readerImageNight" : "readerImageDay" }
  private static var folder: URL { Paths.dir("reader_bg") }
  private static func url(_ l: Look) -> URL { folder.appendingPathComponent(l.file) }

  static func look(_ night: Bool) -> Look? {
    let m = Prefs.shared.map(key(night)), f = JSON.text(m["file"])
    guard !f.isEmpty, !f.contains("/"), FileManager.default.fileExists(atPath: folder.appendingPathComponent(f).path) else { return nil }
    func n(_ k: String, _ d: Double) -> Double { (m[k] as? NSNumber)?.doubleValue ?? d }
    return Look(file: f, mask: n("mask", 0.35), blur: n("blur", 0), light: m["light"] as? Bool ?? night)
  }
  static func save(_ l: Look, _ night: Bool) { Prefs.shared.set(key(night), l.dict) }
  static func add(_ d: Data, _ night: Bool) throws {
    let j = try SplashImage.jpeg(d), n = "\(Int(Date().timeIntervalSince1970 * 1000)).jpg"
    try j.write(to: folder.appendingPathComponent(n), options: .atomic)
    var l = look(night) ?? Look(light: night)
    let old = l.file
    l.file = n
    save(l, night)
    drop(old)
  }
  static func remove(_ night: Bool) {
    let old = look(night)?.file ?? ""
    Prefs.shared.set(key(night), nil)
    drop(old)
  }
  /// 日夜都沒在用才刪檔
  private static func drop(_ f: String) { if !f.isEmpty, look(false)?.file != f, look(true)?.file != f { try? FileManager.default.removeItem(at: folder.appendingPathComponent(f)) } }

  static func ink(_ l: Look) -> RGB { l.light ? RGB(0xFFE4_DED2) : RGB(0xFF1F_1B17) }
  private static let cache = {
    let c = NSCache<NSString, UIImage>()
    c.totalCostLimit = 64 << 20
    return c
  }()
  private static let context = CIContext()

  /// 依畫面大小裁好、模糊、蓋上遮罩；翻頁時直接貼，不用重算
  static func image(_ l: Look, _ size: CGSize, scale: CGFloat = UIScreen.main.scale) -> UIImage? {
    guard size.width > 1, size.height > 1 else { return nil }
    let k = "\(l.file)|\(l.mask)|\(l.blur)|\(l.light)|\(Int(size.width))x\(Int(size.height))@\(scale)" as NSString
    if let i = cache.object(forKey: k) { return i }
    guard var src = SplashImage.load(url(l), Int(max(size.width, size.height) * scale)) else { return nil }
    if l.blur > 0.5, let small = SplashImage.load(url(l), 700), let c = small.cgImage {
      let f = CIFilter.gaussianBlur(), i = CIImage(cgImage: c)
      f.inputImage = i.clampedToExtent()
      f.radius = Float(l.blur * 0.8)
      if let o = f.outputImage?.cropped(to: i.extent), let g = context.createCGImage(o, from: i.extent) { src = UIImage(cgImage: g) }
    }
    let fm = UIGraphicsImageRendererFormat()
    fm.scale = scale
    fm.opaque = true
    let out = UIGraphicsImageRenderer(size: size, format: fm).image { c in
      let s = src.size, r = max(size.width / s.width, size.height / s.height), w = s.width * r, h = s.height * r
      src.draw(in: CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h))
      (l.light ? UIColor.black : UIColor.white).withAlphaComponent(l.mask).setFill()
      c.cgContext.fill(CGRect(origin: .zero, size: size))
    }
    cache.setObject(out, forKey: k, cost: Int(size.width * size.height * scale * scale * 4))
    return out
  }
  /// 整張圖的平均色，給選單、載入中這些地方當底色
  static func average(_ l: Look) -> RGB {
    guard let c = image(l, CGSize(width: 12, height: 24), scale: 1)?.cgImage else { return l.light ? RGB(0xFF15_171A) : RGB(0xFFF2_EBDD) }
    var p = [UInt8](repeating: 0, count: 4)
    guard let x = CGContext(data: &p, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return RGB(0xFFF2_EBDD) }
    x.interpolationQuality = .medium
    x.draw(c, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    return RGB(0xFF00_0000 | UInt32(p[0]) << 16 | UInt32(p[1]) << 8 | UInt32(p[2]))
  }
}

/// 選圖片、調遮罩和模糊，有預覽
struct BackdropEditor: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  let night: Bool
  @State private var look: Backdrop.Look?
  @State private var picking = false
  @State private var picked: PhotosPickerItem?

  var body: some View {
    VStack(spacing: 12) {
      if let l = look {
        Text(tr("　　天色漸暗，街燈一盞一盞亮起來。他翻開書，紙頁發出細微的聲響。")).fs(17).lineSpacing(9).fg(Backdrop.ink(l)).padding(16).frame(maxWidth: .infinity, minHeight: 170, alignment: .topLeading)
          .background { GeometryReader { g in if let i = Backdrop.image(l, CGSize(width: g.size.width.rounded(), height: g.size.height.rounded()), scale: 2) { Image(uiImage: i) } } }
          .clipShape(RoundedRectangle(cornerRadius: 16))
        slider("遮罩", l.mask, 0...0.9, "\(Int((l.mask * 100).rounded()))%") { look?.mask = $0 }
        slider("模糊", l.blur, 0...20, "\(Int(l.blur.rounded()))") { look?.blur = $0.rounded() }
        HStack(spacing: 12) {
          Text(tr("文字")).fs(14).frame(width: 40, alignment: .leading)
          Segmented(items: [(false, "深色"), (true, "淺色")], value: Binding(get: { l.light }, set: { look?.light = $0; store() }))
        }
      }
      HStack(spacing: 10) {
        Menu {
          Button(tr("從相簿選擇")) { picking = true }
          Button(tr("從檔案選擇")) { Files.pick([.image]) { l in if let u = l.first, let d = try? Data(contentsOf: u) { add(d) } } }
        } label: { IconLabel("photo_library_outlined", look == nil ? "選擇圖片" : "換一張").fs(14, .bold).fg(cs.ink).frame(maxWidth: .infinity).frame(height: 44).background(cs.deep.color, in: RoundedRectangle(cornerRadius: 12)) }
        if look != nil {
          Button(tr("移除")) {
            Backdrop.remove(night)
            look = nil
            ReaderTheme.pick(night ? ReaderTheme.night[0] : ReaderTheme.day[0], night: night)
          }.buttonStyle(FilledStyle(kind: .outline))
        }
      }
    }
    .onAppear { look = Backdrop.look(night) }
    .photosPicker(isPresented: $picking, selection: $picked, matching: .images)
    .onChange(of: picked) { i in
      guard let i else { return }
      picked = nil
      Task { if let d = try? await i.loadTransferable(type: Data.self) { add(d) } else { app.show("讀不到這張圖片") } }
    }
  }
  private func slider(_ t: String, _ v: Double, _ r: ClosedRange<Double>, _ s: String, _ f: @escaping (Double) -> Void) -> some View {
    HStack(spacing: 12) {
      Text(tr(t)).fs(14).frame(width: 40, alignment: .leading)
      YDSlider(value: Binding(get: { v }, set: f), range: r, onEnd: store)
      Text(s).fs(13).fg(cs.soft).frame(width: 40, alignment: .trailing)
    }
  }
  private func store() { if let look { Backdrop.save(look, night) } }
  private func add(_ d: Data) {
    do {
      try Backdrop.add(d, night)
      look = Backdrop.look(night)
      ReaderTheme.pick(night ? ReaderTheme.imageNight : ReaderTheme.imageDay, night: night)
    } catch { app.show(error.localizedDescription) }
  }
}
