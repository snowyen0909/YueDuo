import Foundation

/// 段評氣泡的樣子；內建幾種外框，也可以用自己的圖
struct BubbleStyle: Hashable, Sendable {
  enum Shape: String, CaseIterable, Sendable { case pill, tail, box, plain, image }
  var shape = Shape.pill
  var scale = 1.0
  var icon = true, count = true
  /// 底色濃淡
  var fill = 0.08
  /// 0xAARRGGBB；nil 跟著文字顏色
  var color: UInt32?
  /// 自己的圖與寬高比
  var file = "", aspect = 1.0

  static let key = "commentBubble"
  static var folder: URL { Paths.dir("bubble") }
  var url: URL { Self.folder.appendingPathComponent(file) }

  init() {}
  init(_ m: [String: Any]) {
    func n(_ k: String, _ d: Double, _ r: ClosedRange<Double>) -> Double { min(max((m[k] as? NSNumber)?.doubleValue ?? d, r.lowerBound), r.upperBound) }
    shape = Shape(rawValue: JSON.text(m["shape"])) ?? .pill
    scale = n("scale", 1, 0.7...1.4)
    fill = n("fill", 0.08, 0...1)
    icon = m["icon"] as? Bool ?? true
    count = m["count"] as? Bool ?? true
    color = (m["color"] as? NSNumber).map { UInt32(truncatingIfNeeded: $0.int64Value) }
    file = JSON.text(m["file"])
    if file.contains("/") || file.hasPrefix(".") { file = "" }
    aspect = n("aspect", 1, 0.4...3)
  }
  var dict: [String: Any] {
    var d: [String: Any] = ["shape": shape.rawValue, "scale": scale, "fill": fill, "icon": icon, "count": count, "file": file, "aspect": aspect]
    if let color { d["color"] = Int(color) }
    return d
  }
  /// 圖不見了就用原本的樣子
  static var saved: BubbleStyle {
    var s = BubbleStyle(Prefs.shared.map(key))
    if s.shape == .image, s.file.isEmpty || !FileManager.default.fileExists(atPath: s.url.path) { s.shape = .pill }
    return s
  }
  /// 只有這些會影響排版，換顏色不用重排
  var metrics: BubbleStyle {
    var s = self
    s.color = nil
    s.fill = 0
    s.file = ""
    return s
  }
  /// 兩個都關掉就什麼都看不到了
  var showsIcon: Bool { icon || !count }

  func size(_ c: ParaComment, _ fs: CGFloat) -> CGSize {
    let h = min(max(fs * 1.05, 20), 32), k = CGFloat(scale)
    if shape == .image {
      let b = h * 1.2 * k
      return CGSize(width: b * CGFloat(aspect), height: b)
    }
    let w = (showsIcon ? fs * 0.9 : 0) + (count ? CGFloat(c.shown.count) * fs * 0.44 : 0)
    if shape == .plain { return CGSize(width: (w + 6) * k, height: h * k) }
    return CGSize(width: min(max(w + 14, showsIcon && count ? 36 : h * 1.2), 80) * k, height: h * k)
  }
}
