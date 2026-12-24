import Foundation

/// 開屏圖片：內建兩張，加上自己放的。選了好幾張就輪流隨機出現
enum SplashStore {
  static let builtin = ["splash1", "splash2"]
  static var folder: URL { Paths.dir("splash") }
  static var custom: [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".jpg") }.sorted()
  }
  static var all: [String] { builtin + custom }
  /// 記沒選的，新加的圖片就自動算選中
  static var off: Set<String> { Set(Prefs.shared.strings("splashOff")) }
  static var chosen: [String] { let o = off; return all.filter { !o.contains($0) } }
  static func toggle(_ id: String) {
    var o = off
    if o.remove(id) == nil { o.insert(id) }
    Prefs.shared.set("splashOff", o.sorted())
  }

  static func url(_ id: String) -> URL? { builtin.contains(id) ? Bundle.main.url(forResource: id, withExtension: "jpg") : folder.appendingPathComponent(id) }

  static func add(_ jpeg: Data) throws { try jpeg.write(to: folder.appendingPathComponent("\(Int(Date().timeIntervalSince1970 * 1000))_\(UUID().uuidString.prefix(4)).jpg"), options: .atomic) }
  static func remove(_ id: String) {
    guard !builtin.contains(id) else { return }
    try? FileManager.default.removeItem(at: folder.appendingPathComponent(id))
    Prefs.shared.set("splashOff", off.subtracting([id]).sorted())
  }

  /// 這次開啟要顯示的；盡量不跟上次同一張
  static func next() -> String? {
    guard Prefs.shared.bool("splashOn") else { return nil }
    let l = chosen, last = Prefs.shared.string("splashLast")
    guard let x = l.filter({ $0 != last }).randomElement() ?? l.first else { return nil }
    if x != last { Prefs.shared.set("splashLast", x) }
    return x
  }
}
