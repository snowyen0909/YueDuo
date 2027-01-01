import SwiftUI
import UIKit

/// Material 圖示，名稱同正式版
struct Icon: View {
  let name: String
  var size: CGFloat = 24
  init(_ n: String, _ s: CGFloat = 24) {
    name = n
    size = s
  }
  var body: some View {
    Text(String(UnicodeScalar(iconMap[name] ?? iconMap["error_outline"]!)!)).font(.custom("YDIcons", fixedSize: size)).frame(width: size, height: size).accessibilityHidden(true)
  }
}

struct Spinner: View {
  @Environment(\.cs) private var cs
  var size: CGFloat = 36, width: CGFloat = 4
  var value: Double?
  /// 角度直接由時間算，不用 repeatForever：那會把同時改變的其他畫面也帶著一直動
  var body: some View { TimelineView(.animation(paused: value != nil)) { t in ring(value == nil ? t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) * 400 : 0) } }
  private func ring(_ a: Double) -> some View {
    Circle().trim(from: 0, to: value.map { max($0, 0.02) } ?? 0.7).stroke(cs.accent.color, style: StrokeStyle(lineWidth: width, lineCap: .round))
      .rotationEffect(.degrees(a - 90)).frame(width: size, height: size)
  }
}

/// 細進度條
struct ThinProgress: View {
  @Environment(\.cs) private var cs
  let value: Double
  var color: RGB? = nil
  var track: RGB? = nil
  var height: CGFloat = 3
  var body: some View {
    GeometryReader { g in
      ZStack(alignment: .leading) {
        (track ?? cs.deep).color
        (color ?? cs.accent).color.frame(width: g.size.width * min(max(value, 0), 1))
      }
    }.frame(height: height).clipShape(Capsule())
  }
}

struct Tag: View {
  @Environment(\.cs) private var cs
  let text: String
  var color: RGB?
  init(_ t: String, _ c: RGB? = nil) {
    text = t
    color = c
  }
  var body: some View {
    Text(tr(text)).fs(11, .semibold).fg(cs.soft).lineLimit(1).padding(.horizontal, 7).padding(.vertical, 3).background((color ?? cs.deep).color, in: RoundedRectangle(cornerRadius: 6))
  }
}

/// 自動換行
struct Wrap: Layout {
  var spacing: CGFloat = 8, run: CGFloat = 8
  func sizeThatFits(proposal p: ProposedViewSize, subviews s: Subviews, cache: inout ()) -> CGSize { place(p.width ?? .infinity, s).0 }
  func placeSubviews(in b: CGRect, proposal p: ProposedViewSize, subviews s: Subviews, cache: inout ()) {
    for (v, r) in zip(s, place(b.width, s).1) { v.place(at: CGPoint(x: b.minX + r.minX, y: b.minY + r.minY), proposal: ProposedViewSize(r.size)) }
  }
  private func place(_ w: CGFloat, _ s: Subviews) -> (CGSize, [CGRect]) {
    var x: CGFloat = 0, y: CGFloat = 0, h: CGFloat = 0, mx: CGFloat = 0
    var out: [CGRect] = []
    for v in s {
      var z = v.sizeThatFits(.unspecified)
      if z.width > w { z = v.sizeThatFits(ProposedViewSize(width: w, height: nil)) }
      if x > 0, x + z.width > w + 0.5 {
        x = 0
        y += h + run
        h = 0
      }
      out.append(CGRect(origin: CGPoint(x: x, y: y), size: z))
      x += z.width + spacing
      h = max(h, z.height)
      mx = max(mx, x - spacing)
    }
    return (CGSize(width: min(mx, w), height: y + h), out)
  }
}

struct EmptyHint<A: View>: View {
  @Environment(\.cs) private var cs
  let icon: String, title: String
  var message: String?
  @ViewBuilder var action: () -> A
  var body: some View {
    VStack(spacing: 0) {
      Icon(icon, 44).fg(cs.soft.alpha(0.6))
      Text(tr(title)).fs(16, .bold).padding(.top, 16)
      if let message { Text(tr(message)).fs(14).fg(cs.soft).lineSpacing(5).multilineTextAlignment(.center).padding(.top, 8) }
      action().padding(.top, 20)
    }.padding(32).frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
extension EmptyHint where A == EmptyView {
  init(icon: String, title: String, message: String? = nil) {
    self.init(icon: icon, title: title, message: message) { EmptyView() }
  }
}

struct SectionTitle<T: View>: View {
  @Environment(\.cs) private var cs
  let text: String
  @ViewBuilder var trailing: () -> T
  init(_ t: String, @ViewBuilder trailing: @escaping () -> T) {
    text = t
    self.trailing = trailing
  }
  var body: some View {
    HStack {
      SectionLabel(text)
      Spacer()
      trailing()
    }.padding(EdgeInsets(top: 24, leading: 22, bottom: 8, trailing: 12))
  }
}
extension SectionTitle where T == EmptyView { init(_ t: String) { self.init(t) { EmptyView() } } }

struct SectionLabel: View {
  @Environment(\.cs) private var cs
  let text: String
  init(_ t: String) { text = t }
  var body: some View { Text(tr(text)).fs(12, .bold).tracking(2.4).fg(cs.soft) }
}

struct Line: View {
  @Environment(\.cs) private var cs
  var indent: CGFloat = 0
  var body: some View { cs.line.color.frame(height: 0.6).padding(.leading, indent) }
}

/// 分組卡片；項目之間自動加分隔線
struct GroupCard<V: View>: View {
  @Environment(\.cs) private var cs
  var margin: CGFloat = 16, radius: CGFloat = 20
  @ViewBuilder var content: () -> V
  var body: some View {
    _VariadicView.Tree(Lines()) { content() }
      .background(cs.card.color).clipShape(RoundedRectangle(cornerRadius: radius)).padding(.horizontal, margin)
  }
  private struct Lines: _VariadicView_MultiViewRoot {
    func body(children: _VariadicView.Children) -> some View {
      VStack(spacing: 0) {
        ForEach(children) { c in
          if c.id != children.first?.id { Line(indent: 56) }
          c
        }
      }
    }
  }
}

/// 設定頁的一列
struct ListRow<T: View>: View {
  @Environment(\.cs) private var cs
  @Environment(\.isEnabled) private var enabled
  var icon: String? = nil
  var iconColor: RGB? = nil
  var title: String
  var titleColor: RGB? = nil
  var subtitle: String? = nil
  var lines = 2
  @ViewBuilder var trailing: () -> T
  var tap: (() -> Void)? = nil

  var body: some View {
    let row = HStack(spacing: 16) {
      if let icon { Icon(icon).fg(iconColor ?? cs.soft) }
      VStack(alignment: .leading, spacing: 3) {
        Text(tr(title)).fs(16, .semibold).fg(titleColor ?? cs.ink).lineLimit(2)
        if let subtitle, !subtitle.isEmpty { Text(tr(subtitle)).fs(12).fg(cs.soft).lineLimit(lines) }
      }.frame(maxWidth: .infinity, alignment: .leading)
      trailing().fg(cs.soft)
    }
    .padding(.horizontal, 18).padding(.vertical, 9).frame(minHeight: 56).contentShape(Rectangle()).opacity(enabled ? 1 : 0.4)
    if let tap { Button(action: tap) { row }.buttonStyle(Press()) } else { row }
  }
}
extension ListRow where T == EmptyView {
  init(icon: String? = nil, iconColor: RGB? = nil, title: String, titleColor: RGB? = nil, subtitle: String? = nil, lines: Int = 2, tap: (() -> Void)? = nil) {
    self.init(icon: icon, iconColor: iconColor, title: title, titleColor: titleColor, subtitle: subtitle, lines: lines, trailing: { EmptyView() }, tap: tap)
  }
}

struct SwitchRow: View {
  var icon: String? = nil
  var title: String
  var subtitle: String? = nil
  @Binding var on: Bool
  var body: some View { ListRow(icon: icon, title: title, subtitle: subtitle, trailing: { YDSwitch(on: $on) }) }
}
/// 直接綁設定鍵
struct PrefSwitch: View {
  @EnvironmentObject private var app: AppState
  var icon: String?
  var title: String, subtitle: String?
  let key: String
  init(_ i: String?, _ t: String, _ s: String? = nil, key k: String) {
    icon = i
    title = t
    subtitle = s
    key = k
  }
  var body: some View { SwitchRow(icon: icon, title: title, subtitle: subtitle, on: Binding(get: { Prefs.shared.bool(key) }, set: { Prefs.shared.set(key, $0) })) }
}

struct YDSwitch: View {
  @Environment(\.cs) private var cs
  @Environment(\.isEnabled) private var enabled
  @Binding var on: Bool
  var body: some View {
    Capsule().fill((on ? cs.accent : cs.deep).color).frame(width: 52, height: 32)
      .overlay(alignment: on ? .trailing : .leading) { Circle().fill((on ? RGB.white : cs.soft).color).frame(width: on ? 24 : 16, height: on ? 24 : 16).padding(.horizontal, on ? 4 : 8) }
      .opacity(enabled ? 1 : 0.4).contentShape(Capsule())
      .onTapGesture { if enabled { withAnimation(.easeOut(duration: 0.15)) { on.toggle() } } }
      .accessibilityElement().accessibilityAddTraits(.isButton).accessibilityValue(on ? "開" : "關")
  }
}

/// 按下時變淡
struct Press: ButtonStyle {
  @Environment(\.cs) private var cs
  func makeBody(configuration c: Configuration) -> some View { c.label.background(cs.ink.alpha(c.isPressed ? 0.06 : 0).color) }
}

struct FilledStyle: ButtonStyle {
  enum Kind { case primary, neutral, outline, text, danger }
  @Environment(\.cs) private var cs
  @Environment(\.isEnabled) private var enabled
  var kind = Kind.primary
  var height: CGFloat = 44, wide = false
  func makeBody(configuration c: Configuration) -> some View {
    let fg: RGB = kind == .primary ? .white : kind == .danger ? cs.error.on : kind == .text ? cs.accent : cs.ink
    let bg: RGB = kind == .primary ? cs.accent : kind == .danger ? cs.error : kind == .neutral ? cs.deep : cs.card.alpha(0)
    c.label.fs(kind == .primary || kind == .danger ? 15 : 14, kind == .outline || kind == .text ? .semibold : .bold).lineLimit(1).fg(enabled ? fg : cs.ink.alpha(0.38))
      .padding(.horizontal, kind == .text ? 12 : 18).frame(maxWidth: wide ? .infinity : nil).frame(height: height)
      .background((enabled || kind == .outline || kind == .text ? bg : cs.ink.alpha(0.12)).color, in: RoundedRectangle(cornerRadius: kind == .neutral ? 12 : 14))
      .overlay { if kind == .outline { RoundedRectangle(cornerRadius: 14).stroke(cs.line.color) } }
      .opacity(c.isPressed ? 0.7 : 1).contentShape(Rectangle())
  }
}
struct IconLabel: View {
  let icon: String, text: String
  init(_ i: String, _ t: String) {
    icon = i
    text = t
  }
  var body: some View {
    HStack(spacing: 8) {
      Icon(icon, 18)
      Text(tr(text))
    }
  }
}

struct IconButton: View {
  @Environment(\.cs) private var cs
  @Environment(\.isEnabled) private var enabled
  let icon: String, label: String
  var size: CGFloat = 24, color: RGB?
  let tap: () -> Void
  init(_ i: String, _ l: String, size s: CGFloat = 24, color c: RGB? = nil, tap t: @escaping () -> Void) {
    icon = i
    label = l
    size = s
    color = c
    tap = t
  }
  var body: some View {
    Button(action: tap) { Icon(icon, size).fg(color ?? cs.ink).frame(width: 44, height: 44).contentShape(Rectangle()).opacity(enabled ? 1 : 0.35) }.buttonStyle(.plain).accessibilityLabel(tr(label))
  }
}

struct Chip: View {
  @Environment(\.cs) private var cs
  var icon: String?
  let text: String
  var on = false
  let tap: () -> Void
  var body: some View {
    Button(action: tap) {
      HStack(spacing: 6) {
        if let icon { Icon(icon, 16) }
        Text(tr(text)).fs(14, .medium).lineLimit(1)
      }
      .fg(on ? cs.bg : cs.ink).padding(.horizontal, 14).frame(height: 34)
      .background((on ? cs.ink : cs.card).color, in: RoundedRectangle(cornerRadius: 10)).overlay { RoundedRectangle(cornerRadius: 10).stroke((on ? cs.ink : cs.line).color, lineWidth: 1) }
    }.buttonStyle(.plain)
  }
}

struct Segmented<T: Hashable>: View {
  @Environment(\.cs) private var cs
  let items: [(T, String)]
  var icons: [String] = []
  @Binding var value: T
  var height: CGFloat = 40
  var body: some View {
    HStack(spacing: 0) {
      ForEach(items.indices, id: \.self) { i in
        let on = items[i].0 == value
        Button { value = items[i].0 } label: {
          HStack(spacing: 6) {
            if icons.indices.contains(i) { Icon(icons[i], 18) }
            Text(tr(items[i].1)).fs(14, .semibold).lineLimit(1).minimumScaleFactor(0.8)
          }.fg(on ? cs.bg : cs.ink).padding(.horizontal, 4).frame(maxWidth: .infinity, maxHeight: .infinity).background((on ? cs.ink : cs.card.alpha(0)).color).contentShape(Rectangle())
        }.buttonStyle(.plain)
        if i < items.count - 1 { cs.line.color.frame(width: 1) }
      }
    }.frame(height: height).clipShape(Capsule()).overlay { Capsule().stroke(cs.line.color, lineWidth: 1) }
  }
}

/// 灰底圓角輸入框
struct InputBox<V: View>: View {
  @Environment(\.cs) private var cs
  var icon: String?
  @ViewBuilder var field: () -> V
  init(icon: String? = nil, @ViewBuilder _ f: @escaping () -> V) {
    self.icon = icon
    field = f
  }
  var body: some View {
    HStack(spacing: 10) {
      if let icon { Icon(icon, 22).fg(cs.soft) }
      field().fs(16)
    }.padding(.horizontal, 14).frame(minHeight: 46).background(cs.deep.color, in: RoundedRectangle(cornerRadius: 14))
  }
}
/// 有標題的輸入框
struct Labeled<V: View>: View {
  @Environment(\.cs) private var cs
  let label: String
  @ViewBuilder var field: () -> V
  init(_ l: String, @ViewBuilder _ f: @escaping () -> V) {
    label = l
    field = f
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(tr(label)).fs(12).fg(cs.soft)
      field().fs(16)
    }.padding(.horizontal, 14).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading).background(cs.deep.color, in: RoundedRectangle(cornerRadius: 12))
  }
}

struct YDSlider: View {
  @Environment(\.cs) private var cs
  @Binding var value: Double
  let range: ClosedRange<Double>
  var step: Double = 0
  var onEnd: () -> Void = {}
  var body: some View {
    GeometryReader { g in
      let w = g.size.width - 20, t = (min(max(value, range.lowerBound), range.upperBound) - range.lowerBound) / max(range.upperBound - range.lowerBound, 1e-9)
      ZStack(alignment: .leading) {
        Capsule().fill(cs.deep.color).frame(height: 3)
        Capsule().fill(cs.accent.color).frame(width: 10 + w * t, height: 3)
        Circle().fill(cs.accent.color).frame(width: 20, height: 20).offset(x: w * t)
      }
      .frame(maxHeight: .infinity).contentShape(Rectangle())
      .gesture(DragGesture(minimumDistance: 0).onChanged { d in
        var v = range.lowerBound + min(max((d.location.x - 10) / w, 0), 1) * (range.upperBound - range.lowerBound)
        if step > 0 { v = range.lowerBound + ((v - range.lowerBound) / step).rounded() * step }
        if v != value { value = v }
      }.onEnded { _ in onEnd() })
    }.frame(height: 32)
  }
}

/// 白色圓形按鈕
struct RoundButton: View {
  @Environment(\.cs) private var cs
  let icon: String, label: String
  var size: CGFloat = 44, border = true
  let tap: () -> Void
  var body: some View {
    Button(action: tap) {
      Icon(icon, border ? 22 : 21).fg(cs.ink).frame(width: size, height: size).background(cs.card.color, in: Circle()).overlay { if border { Circle().stroke(cs.line.color, lineWidth: 1) } }
    }.buttonStyle(.plain).accessibilityLabel(tr(label))
  }
}

/// 一般頁面：上方標題列（返回、標題靠左、右邊按鈕）
/// 只有從「我的」打開的分頁才會出現
struct TabBack: View {
  @Environment(\.tabBack) private var on
  var body: some View { if on { IconButton("arrow_back_ios_new", "返回", size: 20) { Nav.pop() } } }
}

struct Page<A: View, V: View>: View {
  @Environment(\.cs) private var cs
  @Environment(\.tabBack) private var hosted
  let title: String
  var back = true, big = false
  var background: RGB? = nil
  @ViewBuilder var actions: () -> A
  @ViewBuilder var content: () -> V
  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        if back || hosted { IconButton("arrow_back_ios_new", "返回", size: 20) { Nav.pop() } }
        Group { if big { Text(tr(title)).serif(30).tracking(1) } else { Text(tr(title)).fs(back ? 20 : 22, .heavy) } }.lineLimit(1).padding(.leading, back || hosted ? 4 : 16)
        Spacer(minLength: 8)
        actions()
      }.padding(.horizontal, 6).frame(height: big ? 64 : 56).background((background ?? cs.bg).color.ignoresSafeArea(edges: .top))
      // 內容給好幾塊時先疊起來，不然每一塊都會各分一份高度
      VStack(spacing: 0) { content() }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }.background(cs.bg.color.ignoresSafeArea())
  }
}
extension Page where A == EmptyView {
  init(_ t: String, back: Bool = true, big: Bool = false, @ViewBuilder content: @escaping () -> V) {
    self.init(title: t, back: back, big: big, actions: { EmptyView() }, content: content)
  }
}
extension Page {
  init(_ t: String, back: Bool = true, big: Bool = false, @ViewBuilder actions: @escaping () -> A, @ViewBuilder content: @escaping () -> V) {
    self.init(title: t, back: back, big: big, actions: actions, content: content)
  }
}

/// 可捲動的設定類頁面，寬螢幕置中
struct ListPage<V: View>: View {
  var bottom: CGFloat = 32
  @ViewBuilder var content: () -> V
  var body: some View {
    ScrollView { VStack(spacing: 0) { content() }.padding(.bottom, bottom).frame(maxWidth: 720).frame(maxWidth: .infinity) }.scrollDismissesKeyboard(.interactively)
  }
}

/// 右上角選單
struct More<V: View>: View {
  @Environment(\.cs) private var cs
  var icon = "more_vert"
  @ViewBuilder var items: () -> V
  var body: some View { Menu { items() } label: { Icon(icon).fg(cs.ink).frame(width: 44, height: 44).contentShape(Rectangle()) }.accessibilityLabel(tr("更多")) }
}

/// 左滑刪除
struct SwipeDelete<V: View>: View {
  @Environment(\.cs) private var cs
  let delete: () -> Void
  @ViewBuilder var content: () -> V
  @State private var x: CGFloat = 0
  var body: some View {
    ZStack(alignment: .trailing) {
      if x < 0 { cs.error.color.overlay(alignment: .trailing) { Icon("delete_outline").fg(cs.error.on).padding(.trailing, 20) } }
      content().background(cs.card.color).offset(x: x)
        .simultaneousGesture(DragGesture(minimumDistance: 24).onChanged { d in if abs(d.translation.width) > abs(d.translation.height) * 1.5 { x = min(d.translation.width, 0) } }
          .onEnded { d in
            if x < -120 {
              withAnimation(.easeOut(duration: 0.18)) { x = -600 }
              DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: delete)
            } else { withAnimation(.easeOut(duration: 0.15)) { x = 0 } }
          })
    }.clipped()
  }
}

// MARK: - 書封

/// 有圖用圖，沒有就畫一張線裝書風格的封面
struct BookCover: View {
  let book: Book
  var width: CGFloat = 72, radius: CGFloat = 6
  @State private var image: UIImage?

  var body: some View {
    let h = width * 1.38
    ZStack(alignment: .leading) {
      if let i = image ?? CoverLoader.cached(book.id + book.coverUrl) { Image(uiImage: i).resizable().scaledToFill().frame(width: width, height: h) } else { bound(h) }
      // 書脊的光影
      LinearGradient(colors: [.black.opacity(0.18), .white.opacity(0.1), .clear], startPoint: .leading, endPoint: .trailing).frame(width: width * 0.07)
    }
    .frame(width: width, height: h).clipShape(RoundedRectangle(cornerRadius: radius)).background(CoverAnchor(id: book.id))
    .shadow(color: .black.opacity(0.16), radius: width * 0.06, y: width * 0.05)
    .task(id: book.id + book.coverUrl) { image = await CoverLoader.load(book) }
  }

  private static let colors: [UInt32] = [0xFF3E5468, 0xFF6B3A30, 0xFF465843, 0xFF5C4867, 0xFF7D6440, 0xFF2F5552, 0xFF7A3440, 0xFF45484D]
  private func bound(_ h: CGFloat) -> some View {
    let k = book.name.utf16.reduce(7) { ($0 * 31 + Int($1)) & 0x7FFF_FFFF }
    let small = width < 56, label = width * 0.26
    let chars = Array(book.name.removing("[\\s（(].*$").prefix(small ? 4 : 7))
    // 名字長的字縮小一點，不超出封面
    let cell = min(label * 0.72, (h * 0.84 - label * 0.5) / CGFloat(max(chars.count, 1)))
    return ZStack(alignment: .topTrailing) {
      RGB(Self.colors[k % 8]).color
      if !small {
        VStack { ForEach(0..<4) { _ in Spacer(); Circle().fill(.black.opacity(0.35)).frame(width: 3, height: 3); Spacer() } }
          .padding(.vertical, h * 0.06).padding(.leading, width * 0.09).frame(maxWidth: .infinity, alignment: .leading)
        Text(book.author).fs(width * 0.085).tracking(1).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading).padding(EdgeInsets(top: 0, leading: width * 0.2, bottom: h * 0.06, trailing: width * 0.08))
      }
      VStack(spacing: 0) { ForEach(chars.indices, id: \.self) { Text(String(chars[$0])).fs(cell * 0.86, .bold).fg(RGB(0xFF2A241E)).frame(height: cell) } }
        .padding(.vertical, label * 0.25).frame(width: label).background(RGB(0xFFF4EDE0).color).overlay { Rectangle().stroke(.black.opacity(0.25), lineWidth: 0.6) }
        .padding(.top, h * 0.08).padding(.trailing, width * 0.12)
    }.frame(width: width, height: h)
  }
}
/// 寬度跟著格子走
struct FitCover: View {
  let book: Book
  var radius: CGFloat = 6
  var body: some View { Color.clear.aspectRatio(1 / 1.38, contentMode: .fit).overlay { GeometryReader { BookCover(book: book, width: $0.size.width, radius: radius) } } }
}

struct Busy: View {
  var body: some View { Spinner().frame(maxWidth: .infinity, maxHeight: .infinity).padding(32) }
}
