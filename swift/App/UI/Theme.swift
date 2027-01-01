import SwiftUI
import UIKit

/// ARGB 顏色；設定裡存的就是這個數字
struct RGB: Hashable {
  var v: UInt32
  init(_ x: UInt32) { v = x }
  init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) {
    func c(_ x: Double) -> UInt32 { UInt32(min(max((x * 255).rounded(), 0), 255)) }
    v = c(a) << 24 | c(r) << 16 | c(g) << 8 | c(b)
  }
  init?(any: Any?) {
    guard let n = any as? NSNumber else { return nil }
    v = UInt32(truncatingIfNeeded: n.int64Value)
  }
  var a: Double { Double(v >> 24) / 255 }
  var r: Double { Double(v >> 16 & 255) / 255 }
  var g: Double { Double(v >> 8 & 255) / 255 }
  var b: Double { Double(v & 255) / 255 }
  var color: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: a) }
  var cg: CGColor { ui.cgColor }
  var ui: UIColor { UIColor(red: r, green: g, blue: b, alpha: a) }
  var hex: String { String(format: "#%06X", v & 0xFFFFFF) }

  static func lerp(_ x: RGB, _ y: RGB, _ t: Double) -> RGB {
    RGB(x.r + (y.r - x.r) * t, x.g + (y.g - x.g) * t, x.b + (y.b - x.b) * t, x.a + (y.a - x.a) * t)
  }
  func alpha(_ x: Double) -> RGB { RGB(r, g, b, x) }
  var luminance: Double {
    func f(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    return 0.2126 * f(r) + 0.7152 * f(g) + 0.0722 * f(b)
  }
  /// 依底色亮度挑黑或白字
  var on: RGB { luminance > 0.45 ? RGB(0xFF15181E) : .white }
  static let white = RGB(0xFFFFFFFF), black = RGB(0xFF000000)

  var hsl: (h: Double, s: Double, l: Double) {
    let mx = max(r, g, b), mn = min(r, g, b), d = mx - mn, l = (mx + mn) / 2
    if d == 0 { return (0, 0, l) }
    let h = mx == r ? (g - b) / d + (g < b ? 6 : 0) : mx == g ? (b - r) / d + 2 : (r - g) / d + 4
    return (h * 60, d / (1 - abs(2 * l - 1)), l)
  }
  static func hsl(_ h: Double, _ s: Double, _ l: Double) -> RGB {
    let c = (1 - abs(2 * l - 1)) * s
    return wheel(h, c, l - c / 2)
  }
  var hsv: (h: Double, s: Double, v: Double) {
    let mx = max(r, g, b), d = mx - min(r, g, b)
    return (hsl.h, mx == 0 ? 0 : d / mx, mx)
  }
  static func hsv(_ h: Double, _ s: Double, _ v: Double) -> RGB { wheel(h, v * s, v - v * s) }
  private static func wheel(_ h: Double, _ c: Double, _ m: Double) -> RGB {
    let k = h.truncatingRemainder(dividingBy: 360) / 60, x = c * (1 - abs(k.truncatingRemainder(dividingBy: 2) - 1))
    let (r, g, b) = k < 1 ? (c, x, 0) : k < 2 ? (x, c, 0) : k < 3 ? (0, c, x) : k < 4 ? (0, x, c) : k < 5 ? (x, 0, c) : (c, 0, x)
    return RGB(r + m, g + m, b + m)
  }
}

/// 一組配色（日間、夜間各一套）；數值與正式版相同
struct Palette: Identifiable {
  struct Set {
    var bg, card, deep, ink, soft, accent: RGB
    /// 導覽列與「繼續閱讀」卡的底色；nil 表示用文字色
    var nav: RGB?, hero: RGB?
  }
  var name: String
  var day: Set, night: Set
  var id: String { name }

  private static func s(_ v: [UInt32], nav: UInt32? = nil, hero: UInt32? = nil) -> Set {
    let c = v.map { RGB(0xFF00_0000 | $0) }
    return Set(bg: c[0], card: c[1], deep: c[2], ink: c[3], soft: c[4], accent: c[5], nav: nav.map { RGB(0xFF00_0000 | $0) }, hero: hero.map { RGB(0xFF00_0000 | $0) })
  }
  static let paper = Palette(
    name: "紙本", day: s([0xF4F2ED, 0xFFFFFF, 0xEAE6DE, 0x1A1A1C, 0x6B6A66, 0x2F4A9E], nav: 0xFFFFFF, hero: 0x1F2A44),
    night: s([0x111214, 0x1B1C20, 0x26282D, 0xE9E7E2, 0x9C9A94, 0x8FA6E8], nav: 0x22242A, hero: 0x1F2A44))
  /// 第一個「簡白」是可選的外觀，其餘是自訂配色的範本
  static let samples = [
    Palette(name: "簡白", day: s([0xF7F8FA, 0xFFFFFF, 0xECEEF2, 0x15181E, 0x6B7280, 0x2F6FED]), night: s([0x0E1014, 0x181B21, 0x23272F, 0xE8EAED, 0x9AA0A8, 0x6C9CFF])),
    Palette(name: "松綠", day: s([0xF4F6F2, 0xFFFFFF, 0xE5EBE2, 0x18221C, 0x5F6B5F, 0x2E7D5B]), night: s([0x0D120F, 0x161D18, 0x212A23, 0xE3EBE4, 0x93A397, 0x5CC293])),
    Palette(name: "櫻粉", day: s([0xFFF6F7, 0xFFFFFF, 0xF7E6EA, 0x2A1E21, 0x86696F, 0xDC5A7A]), night: s([0x140E10, 0x1F171A, 0x2B2024, 0xF1E3E6, 0xAE9298, 0xF08AA3])),
    Palette(name: "暮紫", day: s([0xF6F4FB, 0xFFFFFF, 0xEAE6F4, 0x1D1928, 0x6C6680, 0x6E56CF]), night: s([0x0F0D15, 0x18151F, 0x231F2D, 0xE7E3F2, 0x9E97B4, 0x9F8AF0])),
    Palette(name: "墨與紙", day: s([0xF3EEE5, 0xFBF8F2, 0xE9E2D6, 0x1F1B17, 0x6F665B, 0xB5452F]), night: s([0x121110, 0x1C1A17, 0x26231F, 0xECE4D6, 0xA0968A, 0xE07A5F])),
  ]

  /// 自訂配色：只要日間的主色、背景、卡片、文字，其餘自動推算
  static func custom(_ m: [String: Any]) -> Palette {
    func c(_ k: String, _ d: UInt32) -> RGB { RGB(any: m[k]) ?? RGB(d) }
    func o(_ k: String) -> RGB? { RGB(any: m[k]) }
    let accent = c("accent", 0xFF2F6FED), bg = c("bg", 0xFFF7F8FA), card = c("card", 0xFFFFFFFF), ink = c("ink", 0xFF15181E)
    let h = bg.hsl
    let nb = o("nBg") ?? RGB.hsl(h.h, min(max(h.s * 0.6, 0), 0.3), 0.055)
    let ni = o("nInk") ?? RGB.lerp(nb, .white, 0.9)
    return Palette(
      name: "自訂",
      day: Set(bg: bg, card: card, deep: .lerp(bg, ink, 0.07), ink: ink, soft: .lerp(ink, bg, 0.45), accent: accent, nav: o("nav"), hero: o("hero")),
      night: Set(
        bg: nb, card: o("nCard") ?? .lerp(nb, .white, 0.05), deep: .lerp(nb, .white, 0.1), ink: ni, soft: .lerp(ni, nb, 0.4),
        accent: o("nAccent") ?? (accent.hsl.l < 0.6 ? .lerp(accent, .white, 0.28) : accent), nav: o("nNav"), hero: o("nHero")))
  }

  static var usesCustom: Bool { Prefs.shared.bool("useCustomPalette") && !Prefs.shared.map("customPalette").isEmpty }
  static var plain: Bool { Prefs.shared.string("basePalette") == "plain" }
  static var base: Palette { plain ? samples[0] : paper }
  static var current: Palette { usesCustom ? custom(Prefs.shared.map("customPalette")) : base }
}

/// 目前畫面要用的顏色
struct CS: Equatable {
  var dark = false
  var bg, card, deep, highest, ink, soft, accent, line: RGB
  var navBg, navFg, heroBg, heroFg, error: RGB
  /// 使用者選的介面字體代號
  var font: String?

  init(_ p: Palette, dark d: Bool, font f: String? = nil) {
    let s = d ? p.night : p.day
    dark = d
    bg = s.bg
    card = s.card
    deep = s.deep
    highest = .lerp(s.deep, s.ink, 0.06)
    ink = s.ink
    soft = s.soft
    accent = s.accent
    line = .lerp(s.deep, s.ink, d ? 0.08 : 0.05)
    navBg = s.nav ?? s.ink
    navFg = s.nav.map(\.on) ?? s.bg
    heroBg = s.hero ?? s.ink
    heroFg = s.hero.map(\.on) ?? s.bg
    error = RGB(d ? 0xFFFFB4AB : 0xFFBA1A1A)
    font = f
  }
  var tint: RGB { accent.alpha(dark ? 0.25 : 0.12) }
  var onTint: RGB { .lerp(accent, dark ? .white : .black, dark ? 0.7 : 0.55) }
  var tertiary: RGB { RGB(dark ? 0xFF2C3329 : 0xFFE2E6D8) }
  static let amber = RGB(0xFFF2C46D)
  static let update = RGB(0xFFB4532A)
}

/// 分頁從「我的」打開時，標題列自己放返回鍵
private struct TabBackKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
  var tabBack: Bool {
    get { self[TabBackKey.self] }
    set { self[TabBackKey.self] = newValue }
  }
}

private struct CSKey: EnvironmentKey { static let defaultValue = CS(.paper, dark: false) }
extension EnvironmentValues {
  var cs: CS {
    get { self[CSKey.self] }
    set { self[CSKey.self] = newValue }
  }
}

/// 每個獨立畫面的最外層：給配色、預設文字色、語言改變時重畫
struct Themed<V: View>: View {
  @ObservedObject var app = AppState.shared
  @Environment(\.colorScheme) private var scheme
  @ViewBuilder var content: () -> V
  var body: some View {
    let cs = CS(.current, dark: scheme == .dark, font: CustomFonts.usable(Prefs.shared.string("appFont")))
    content()
      .environment(\.cs, cs).environmentObject(app)
      .modifier(FS(size: 14, weight: .regular)).foregroundStyle(cs.ink.color).tint(cs.accent.color)
  }
}

struct FS: ViewModifier {
  @Environment(\.cs) private var cs
  let size: CGFloat, weight: Font.Weight
  func body(content: Content) -> some View { content.font(cs.font.flatMap { CustomFonts.font($0, size) }.map { $0.weight(weight) } ?? .system(size: size, weight: weight)) }
}
/// 標題、書名用的明體
struct Serif: ViewModifier {
  @Environment(\.cs) private var cs
  let size: CGFloat
  static let has = UIFont(name: "STSongti-TC-Bold", size: 12) != nil
  func body(content: Content) -> some View { content.font(cs.font.flatMap { CustomFonts.font($0, size) }.map { $0.bold() } ?? (Self.has ? .custom("STSongti-TC-Bold", fixedSize: size) : .system(size: size, weight: .bold))) }
}
extension View {
  func fs(_ s: CGFloat, _ w: Font.Weight = .regular) -> some View { modifier(FS(size: s, weight: w)) }
  func serif(_ s: CGFloat) -> some View { modifier(Serif(size: s)) }
  func fg(_ c: RGB) -> some View { foregroundStyle(c.color) }
}

// MARK: - 自訂字體

struct CustomFont: Identifiable, Hashable {
  let family: String, name: String, file: String
  var id: String { family }
}

/// 從「檔案」匯入的 TTF／OTF；清單存在設定 customFonts
enum CustomFonts {
  static var all: [CustomFont] {
    (Prefs.shared.list("customFonts") ?? []).compactMap { $0 as? [String: Any] }.map { CustomFont(family: JSON.text($0["family"]), name: JSON.text($0["name"]), file: JSON.text($0["file"])) }
  }
  /// 檔案還在、能用才回傳
  static func usable(_ id: String) -> String? { FontFiles.has(id) ? id : nil }
  static func font(_ id: String, _ size: CGFloat) -> Font? { FontFiles.font(id, size).map { Font($0) } }

  static func loadAll() { for f in all where !FontFiles.has(f.family) { _ = FontFiles.add(f.family, Paths.dir("fonts").appendingPathComponent(f.file)) } }

  /// 選字體。從備份還原的只有名稱沒有檔案，請使用者重新選一次檔
  @MainActor static func pick(_ f: CustomFont, _ key: String) {
    if FontFiles.has(f.family) { return Prefs.shared.set(key, f.family) }
    Dialog.confirm("要重新匯入「\(f.name)」", "備份只記得字體名稱，這支手機上沒有字體檔。", ok: "選擇檔案") { choose(key, replacing: f) }
  }
  @MainActor static func choose(_ key: String, replacing old: CustomFont? = nil) {
    Files.pick([.font]) { l in
      guard let u = l.first else { return }
      do {
        let f = try add(u)
        Prefs.shared.set(key, f.family)
        if let old {
          for k in ["readerFont", "appFont"] where Prefs.shared.string(k) == old.family { Prefs.shared.set(k, f.family) }
          remove(old)
        }
        AppState.shared.show("已匯入字體「\(f.name)」")
      } catch { AppState.shared.show("匯入失敗：\(error.localizedDescription)") }
    }
  }
  static func add(_ u: URL) throws -> CustomFont {
    let id = Int(Date().timeIntervalSince1970 * 1000), ext = u.pathExtension.isEmpty ? "ttf" : u.pathExtension
    let f = CustomFont(family: "userfont_\(id)", name: u.deletingPathExtension().lastPathComponent, file: "\(id).\(ext)")
    let dst = Paths.dir("fonts").appendingPathComponent(f.file)
    try FileManager.default.copyItem(at: u, to: dst)
    guard FontFiles.add(f.family, dst) else {
      try? FileManager.default.removeItem(at: dst)
      throw AppError("不是可用的字體檔")
    }
    save(all + [f])
    return f
  }
  static func remove(_ f: CustomFont) {
    FontFiles.remove(f.family)
    try? FileManager.default.removeItem(at: Paths.dir("fonts").appendingPathComponent(f.file))
    for k in ["readerFont", "appFont"] where Prefs.shared.string(k) == f.family { Prefs.shared.set(k, "") }
    save(all.filter { $0 != f })
  }
  private static func save(_ l: [CustomFont]) { Prefs.shared.set("customFonts", l.map { ["family": $0.family, "name": $0.name, "file": $0.file] }) }
}
