import ImageIO
import PhotosUI
import SwiftUI
import UIKit

/// 開啟 App 時蓋在最上面的圖片，時間到淡出，點一下可跳過
final class SplashView: UIView {
  private var leaving = false

  static func show(on w: UIWindow, _ id: String? = SplashStore.next(), seconds: Double = Prefs.shared.num("splashSec")) {
    guard let id, let u = SplashStore.url(id), let i = SplashImage.load(u, 2600) else { return }
    let v = SplashView(frame: w.bounds)
    v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    v.setUp(i)
    w.addSubview(v)
    DispatchQueue.main.asyncAfter(deadline: .now() + min(max(seconds, 0.5), 5)) { [weak v] in v?.leave() }
  }

  private let front = UIImageView(), back = UIImageView(), blur = UIVisualEffectView(effect: UIBlurEffect(style: .regular))
  private func setUp(_ i: UIImage) {
    backgroundColor = .systemBackground
    clipsToBounds = true
    back.image = i
    back.contentMode = .scaleAspectFill
    front.image = i
    for v in [back, blur, front] { addSubview(v) }
    addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(leave)))
    isAccessibilityElement = true
    accessibilityLabel = tr("開屏圖片")
    accessibilityTraits = [.image, .button]
  }
  override func layoutSubviews() {
    super.layoutSubviews()
    for v in [back, blur, front] { v.frame = bounds }
    guard let s = front.image?.size, s.height > 0, bounds.height > 0 else { return }
    // 比例差太多（iPad、橫放）時完整顯示，兩側用模糊的同一張圖補滿
    let r = (bounds.width / bounds.height) / (s.width / s.height)
    front.contentMode = r > 1.35 || r < 0.6 ? .scaleAspectFit : .scaleAspectFill
  }
  @objc private func leave() {
    if leaving { return }
    leaving = true
    isUserInteractionEnabled = false
    UIView.animate(withDuration: 0.35, animations: { self.alpha = 0 }) { _ in self.removeFromSuperview() }
  }
}

enum SplashImage {
  static func load(_ u: URL, _ side: Int) -> UIImage? { CGImageSourceCreateWithURL(u as CFURL, nil).flatMap { small($0, side) } }
  private static func small(_ s: CGImageSource, _ side: Int) -> UIImage? {
    CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary).map { UIImage(cgImage: $0) }
  }
  /// 縮到夠用的大小再存，順便去掉拍攝地點之類的資訊
  static func add(_ d: Data) throws { try SplashStore.add(try jpeg(d)) }
  static func jpeg(_ d: Data) throws -> Data {
    guard let s = CGImageSourceCreateWithData(d as CFData, nil), let i = small(s, 2600), let j = i.jpegData(compressionQuality: 0.88) else { throw AppError("不是可用的圖片") }
    return j
  }
}

struct SplashSettings: View {
  @Environment(\.cs) private var cs
  @EnvironmentObject var app: AppState
  @State private var all = SplashStore.all
  @State private var thumbs: [String: UIImage] = [:]
  @State private var picking = false
  @State private var picked: [PhotosPickerItem] = []

  var body: some View {
    let off = SplashStore.off, sec = Prefs.shared.num("splashSec")
    Page("開屏圖片") {
      ListPage {
        GroupCard {
          PrefSwitch("photo_library_outlined", "顯示開屏圖片", key: "splashOn")
          HStack(spacing: 8) {
            Text(tr("停留")).fs(16)
            YDSlider(value: Binding(get: { Prefs.shared.num("splashSec") }, set: { Prefs.shared.set("splashSec", ($0 * 10).rounded() / 10) }), range: 0.5...5, step: 0.5)
            Text(tr(String(format: "%.1f 秒", sec))).fs(13).fg(cs.soft).frame(width: 48, alignment: .trailing)
          }.padding(.horizontal, 18).padding(.vertical, 8)
        }.padding(.top, 8)
        SectionTitle("圖片") { Text(tr("選多張會隨機顯示")).fs(12).fg(cs.soft) }
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 100, maximum: 160), spacing: 12)], spacing: 12) {
          ForEach(all, id: \.self) { id in card(id, !off.contains(id)) }
          Menu {
            Button(tr("從相簿選擇")) { picking = true }
            Button(tr("從檔案選擇")) {
              Files.pick([.image], multiple: true) { l in add(l.compactMap { try? Data(contentsOf: $0) }) }
            }
          } label: {
            VStack(spacing: 6) {
              Icon("add")
              Text(tr("加入圖片")).fs(13)
            }.fg(cs.soft).frame(maxWidth: .infinity, maxHeight: .infinity).aspectRatio(9 / 16, contentMode: .fit).overlay { RoundedRectangle(cornerRadius: 16).stroke(cs.line.color) }.contentShape(Rectangle())
          }
        }.padding(.horizontal, 16)
      }
    }
    .photosPicker(isPresented: $picking, selection: $picked, maxSelectionCount: 10, matching: .images)
    .onChange(of: picked) { l in
      if l.isEmpty { return }
      picked = []
      Task {
        var d: [Data] = []
        for i in l { if let x = try? await i.loadTransferable(type: Data.self) { d.append(x) } }
        if d.count < l.count { app.show("有 \(l.count - d.count) 張讀不到") }
        add(d)
      }
    }
    .task(id: all) {
      for id in all where thumbs[id] == nil {
        if let u = SplashStore.url(id) { thumbs[id] = await Task.detached { SplashImage.load(u, 480) }.value }
      }
    }
  }

  private func card(_ id: String, _ on: Bool) -> some View {
    Button { SplashStore.toggle(id) } label: {
      Color.clear.aspectRatio(9 / 16, contentMode: .fit)
        .overlay { if let i = thumbs[id] { Image(uiImage: i).resizable().scaledToFill() } else { cs.deep.color } }
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .opacity(on ? 1 : 0.5)
        .overlay { RoundedRectangle(cornerRadius: 16).stroke((on ? cs.accent : cs.line).color, lineWidth: on ? 2.5 : 1) }
        .overlay(alignment: .bottomTrailing) { Icon(on ? "check_circle" : "radio_button_unchecked", 22).fg(on ? cs.accent : cs.soft).background(Circle().fill(cs.card.color)).padding(8) }
        .contentShape(Rectangle())
    }.buttonStyle(.plain)
      .accessibilityLabel(tr("開屏圖片")).accessibilityAddTraits(on ? .isSelected : [])
      .contextMenu {
        Button(tr("預覽")) { if let w = Overlay.window { SplashView.show(on: w, id) } }
        if !SplashStore.builtin.contains(id) {
          Button(tr("刪除"), role: .destructive) {
            SplashStore.remove(id)
            all = SplashStore.all
          }
        }
      }
  }

  private func add(_ l: [Data]) {
    Task {
      let bad = await Task.detached(priority: .userInitiated) { l.filter { d in (try? SplashImage.add(d)) == nil }.count }.value
      all = SplashStore.all
      if bad > 0 { app.show("\(bad) 張不是可用的圖片") }
    }
  }
}
