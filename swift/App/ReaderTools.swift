import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit
import WebKit

// MARK: - 點擊區

/// 上方分左、中、右三欄，下方一整條；小說和漫畫各存一組
struct TapZones: Equatable {
  var left = 0.3, right = 0.7, bottom = 0.8
  var l = "prev", c = "menu", r = "next", b = "next"
  static let novel = "tapZones", manga = "mangaTapZones"
  static let labels = [("prev", "上一頁"), ("next", "下一頁"), ("menu", "顯示選單"), ("none", "不動作")]

  static func load(_ key: String = novel) -> TapZones {
    let m = Prefs.shared.map(key)
    var z = TapZones()
    func d(_ k: String, _ v: inout Double) { if let n = m[k] as? NSNumber { v = n.doubleValue } }
    func s(_ k: String, _ v: inout String) { if let n = m[k] as? String { v = n } }
    d("left", &z.left); d("right", &z.right); d("bottom", &z.bottom)
    s("l", &z.l); s("c", &z.c); s("r", &z.r); s("b", &z.b)
    return z
  }
  func save(_ key: String) { Prefs.shared.set(key, ["left": left, "right": right, "bottom": bottom, "l": l, "c": c, "r": r, "b": b] as [String: Any]) }
  func action(_ p: CGPoint, _ s: CGSize) -> String {
    if bottom < 0.995, p.y > s.height * bottom { return b }
    return p.x < s.width * left ? l : p.x > s.width * right ? r : c
  }
}

struct TapZoneView: View {
  let bg: RGB, fg: RGB
  var key = TapZones.novel
  @State private var z: TapZones
  init(bg: RGB, fg: RGB, key: String = TapZones.novel) {
    self.bg = bg
    self.fg = fg
    self.key = key
    _z = State(initialValue: TapZones.load(key))
  }

  var body: some View {
    GeometryReader { g in
      let w = g.size.width, h = g.size.height, has = z.bottom < 0.995, top = has ? h * z.bottom : h
      ZStack(alignment: .topLeading) {
        bg.color
        zone(\.l, CGRect(x: 0, y: 0, width: w * z.left, height: top), 0.10)
        zone(\.c, CGRect(x: w * z.left, y: 0, width: w * (z.right - z.left), height: top), 0.22)
        zone(\.r, CGRect(x: w * z.right, y: 0, width: w * (1 - z.right), height: top), 0.06)
        if has { zone(\.b, CGRect(x: 0, y: top, width: w, height: h - top), 0.14) }
        bar(CGRect(x: w * z.left - 16, y: 0, width: 32, height: top), 3, nil) { z.left = min(max($0.x / w, 0.08), z.right - 0.12) }
        bar(CGRect(x: w * z.right - 16, y: 0, width: 32, height: top), 3, nil) { z.right = min(max($0.x / w, z.left + 0.12), 0.92) }
        bar(CGRect(x: 0, y: min(top, h - (has ? 0 : 40)) - 16, width: w, height: 32), has ? nil : 60, has ? 3 : 5) {
          let v = min(max($0.y / h, 0.5), 1)
          z.bottom = v > 0.97 ? 1 : v
        }
        if !has { Text(tr("往上拖橫條可加底部點擊區")).fs(12.5).fg(fg.alpha(0.75)).frame(width: w).position(x: w / 2, y: h - 66).allowsHitTesting(false) }
        HStack {
          Button(tr("取消")) { Nav.pop() }
          Spacer()
          Button(tr("恢復預設")) { z = TapZones() }
          Spacer()
          Button(tr("完成")) {
            z.save(key)
            Nav.pop()
          }.fontWeight(.bold)
        }.buttonStyle(.plain).fs(14, .semibold).fg(fg).padding(.horizontal, 20).frame(height: 44).padding(.top, SafeArea.top + 4)
      }.coordinateSpace(name: "zones")
    }.ignoresSafeArea().statusBarHidden(true)
  }

  private func zone(_ k: WritableKeyPath<TapZones, String>, _ r: CGRect, _ shade: Double) -> some View {
    let name = TapZones.labels.first { $0.0 == z[keyPath: k] }?.1 ?? ""
    return Button {
      Sheet.show {
        VStack(spacing: 0) {
          ForEach(TapZones.labels, id: \.0) { a in
            ListRow(title: a.1, trailing: { if a.0 == z[keyPath: k] { Icon("check") } }) { Nav.close { z[keyPath: k] = a.0 } }
          }
        }.padding(.bottom, 8)
      }
    } label: {
      Text(tr("點擊") + "\n" + tr(name)).fs(14).lineSpacing(4).multilineTextAlignment(.center).fg(fg).frame(width: max(r.width, 0), height: max(r.height, 0)).background(fg.alpha(shade).color).contentShape(Rectangle())
    }.buttonStyle(.plain).offset(x: r.minX, y: r.minY)
  }
  private func bar(_ r: CGRect, _ w: CGFloat?, _ h: CGFloat?, _ f: @escaping (CGPoint) -> Void) -> some View {
    RoundedRectangle(cornerRadius: 2).fill(fg.alpha(0.6).color).frame(width: w, height: h).frame(width: r.width, height: max(r.height, 0)).contentShape(Rectangle())
      .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("zones")).onChanged { f($0.location) }).offset(x: r.minX, y: r.minY)
  }
}

// MARK: - 音量鍵翻頁

/// iOS 沒有音量鍵事件：看系統音量變大或變小，翻完再調回去。最後打開的閱讀頁接收
@MainActor
final class VolumeKeys {
  private static var stack: [VolumeKeys] = []
  private static var watch: NSKeyValueObservation?
  /// base 是翻頁時停住的音量，original 是使用者自己的音量，last 是上一次看到的
  private static var base: Float = 0.5, original: Float = 0.5, last: Float = 0.5, turned = Date.distantPast, ignore = Date.distantPast
  /// 切到別的 App 或拉下控制中心時不管，讓使用者調自己的
  private static var away = false, events: [NSObjectProtocol] = []
  private static let slider = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 100, height: 40))
  /// 朗讀時音量鍵要拿來調音量
  static var paused = false { didSet { refresh() } }

  private let turn: (Bool) -> Void
  init(_ f: @escaping (Bool) -> Void) { turn = f }
  var visible = false { didSet { sync() } }

  func sync() {
    let on = visible && Prefs.shared.bool("volumeKeyTurn"), has = Self.stack.contains { $0 === self }
    if on == has { return }
    if on { Self.stack.append(self) } else { Self.stack.removeAll { $0 === self } }
    Self.refresh()
  }

  private static func listen() {
    if !events.isEmpty { return }
    func on(_ n: Notification.Name, _ f: @escaping @MainActor () -> Void) { events.append(NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { _ in MainActor.assumeIsolated { f() } }) }
    on(UIApplication.willResignActiveNotification) { away = true; refresh() }
    on(UIApplication.didBecomeActiveNotification) { away = false; refresh() }
    // 接上或拔掉耳機時音量本來就會跳，不是按鍵
    on(AVAudioSession.routeChangeNotification) {
      ignore = Date().addingTimeInterval(1)
      DispatchQueue.main.asyncAfter(deadline: .now() + 1) { if watch != nil { settle() } }
    }
  }
  private static func refresh() {
    listen()
    let on = !stack.isEmpty && !paused && !away
    if on == (watch != nil) { return }
    let s = AVAudioSession.sharedInstance()
    if !on {
      watch = nil
      // 還給使用者原本的音量
      if abs(s.outputVolume - original) > 0.01 { set(original) }
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { if watch == nil { slider.removeFromSuperview() } }
      return
    }
    // 不打斷正在放的音樂
    if s.category != .playback { try? s.setCategory(.ambient, options: .mixWithOthers) }
    try? s.setActive(true)
    Overlay.window?.insertSubview(slider, at: 0)
    ignore = Date().addingTimeInterval(0.5)
    settle()
    watch = s.observe(\.outputVolume, options: .new) { _, c in
      guard let v = c.newValue else { return }
      DispatchQueue.main.async { MainActor.assumeIsolated { changed(v) } }
    }
    // 滑桿放進畫面後要等一下才能用
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { if watch != nil, abs(base - original) > 0.01 { set(base) } }
  }
  /// 記住使用者現在的音量；在最大或最小時按了不會變，翻頁期間先往中間挪一點
  private static func settle() {
    original = AVAudioSession.sharedInstance().outputVolume
    last = original
    base = min(max(original, 0.1), 0.9)
  }
  private static func changed(_ v: Float) {
    let up = v > last
    last = v
    if watch == nil || abs(v - base) < 0.01 || Date() < ignore { return }
    // 彈窗蓋著時當一般音量鍵
    if Overlay.covered {
      original = v
      return base = min(max(v, 0.1), 0.9)
    }
    // 每次都調回去；按得再快也不會真的改到音量
    set(base)
    if Date().timeIntervalSince(turned) < 0.1 { return }
    turned = Date()
    stack.last?.turn(!up)
  }
  /// 系統偶爾會漏掉一次，隔一下沒到位就再調
  private static func set(_ v: Float, again: Bool = true) {
    guard let s = slider.subviews.compactMap({ $0 as? UISlider }).first else { return }
    let on = watch != nil
    s.value = v
    s.sendActions(for: .valueChanged)
    if !again { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
      if on == (watch != nil), v == (on ? base : original), abs(AVAudioSession.sharedInstance().outputVolume - v) > 0.01 { set(v, again: false) }
    }
  }
}

// MARK: - 亮度

/// 離開閱讀或切到別的 App 時還原
@MainActor
enum Brightness {
  private static var original: CGFloat?
  /// 切出去時還原成多少；回來時不一樣，就是使用者在控制中心調過
  private static var left: CGFloat?
  static var saved: Double? { (Prefs.shared.value("readerBrightness") as? NSNumber)?.doubleValue }
  static func apply() {
    if let l = left, saved != nil, abs(UIScreen.main.brightness - l) > 0.02 { Prefs.shared.set("readerBrightness", nil) }
    left = nil
    guard let b = saved else { return restore() }
    if original == nil { original = UIScreen.main.brightness }
    UIScreen.main.brightness = b
  }
  static func restore() {
    if let o = original { UIScreen.main.brightness = o }
    original = nil
  }
  static func leave() {
    if original == nil { return }
    restore()
    left = UIScreen.main.brightness
  }
}

// MARK: - 段評

struct CommentSheet: View {
  @Environment(\.cs) private var cs
  let url: String, title: String
  @StateObject private var holder = WebHolder()

  @MainActor static func show(_ u: String, _ t: String) { Sheet.show(0.84) { CommentSheet(url: u, title: t) } }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        Text(title.isEmpty ? tr("段評") : tr(title)).fs(16, .bold).lineLimit(1)
        Spacer()
        IconButton("refresh", "重新整理", size: 20) { holder.web.reload() }
        IconButton("open_in_full", "全螢幕開啟", size: 19) {
          let u = holder.web.url?.absoluteString ?? url
          Nav.close { Overlay.present(BrowserView(request: BrowserRequest(url: u, title: title, html: nil, done: nil))) }
        }
        IconButton("close", "關閉", size: 20) { Nav.close() }
      }.padding(.leading, 16).padding(.trailing, 4).frame(height: 46)
      if holder.loading { ProgressView().progressViewStyle(.linear).tint(cs.accent.color).frame(height: 2) } else { Line() }
      WebContainer(web: holder.web)
    }.onAppear {
      Task {
        await WebCookies.load(holder.web, url)
        holder.open(BrowserRequest(url: url, title: title, html: nil, done: nil))
      }
    }
  }
}
extension WebCookies {
  /// 書源登入過的 Cookie 帶進網頁
  static func load(_ web: WKWebView, _ url: String) async {
    guard let h = URL(string: URLText.encodeFull(url))?.host else { return }
    let s = web.configuration.websiteDataStore.httpCookieStore
    for (k, v) in CookieStore.parse(CookieStore.shared.get(url)) {
      if let c = HTTPCookie(properties: [.name: k, .value: v, .domain: h, .path: "/"]) { await s.setCookie(c) }
    }
  }
}

// MARK: - 目錄與書籤

struct TocSheet<X: View>: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  let book: Book
  let chapters: [BookChapter]
  let current: Int
  let title: (Int) -> String
  @ViewBuilder let extra: () -> X
  /// 章、位置（書籤才有）
  let pick: (Int, Int?) -> Void
  @State private var tab = 0

  var body: some View {
    let marks = Bookmarks.shared.of(book.bookUrl)
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        Spacer()
        extra()
      }.padding(.trailing, 6)
      HStack(spacing: 0) {
        head("目錄（\(chapters.count)）", 0)
        head("書籤（\(marks.count)）", 1)
      }
      Line()
      if tab == 0 {
        ScrollViewReader { p in
          ScrollView {
            LazyVStack(spacing: 0) {
              ForEach(chapters.indices, id: \.self) { i in
                Button { Nav.close { pick(i, nil) } } label: {
                  HStack(spacing: 8) {
                    Text(title(i)).fs(14, i == current ? .bold : .regular).fg(i == current ? cs.accent : cs.ink).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    if ChapterPatches.inserted(chapters[i]) { Tag("已插入") } else if ChapterPatches.replacement(book, chapters[i]) != nil { Tag("已替換", cs.tint) }
                  }.padding(.horizontal, 16).frame(height: 48).contentShape(Rectangle())
                }.buttonStyle(Press()).id(i)
              }
            }
          }.onAppear { p.scrollTo(current, anchor: .center) }
        }
      } else if marks.isEmpty {
        Text(tr("還沒有書籤\n下拉頁面或點上方書籤圖示就能加")).fs(14).fg(cs.soft).lineSpacing(6).multilineTextAlignment(.center).padding(32)
      } else {
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(marks) { m in
              SwipeDelete { Bookmarks.shared.remove(m.id) } content: {
                ListRow(icon: "bookmark", iconColor: cs.accent, title: m.text.isEmpty ? m.chapterTitle : ChineseConvert.shared.convert(m.text), subtitle: chapters.indices.contains(m.chapter) ? title(m.chapter) : m.chapterTitle, lines: 1) {
                  Nav.close { pick(min(m.chapter, chapters.count - 1), m.pos) }
                }
              }
            }
          }
        }
      }
    }.frame(maxHeight: .infinity, alignment: .top)
  }
  private func head(_ t: String, _ i: Int) -> some View {
    Button { tab = i } label: {
      Text(tr(t)).fs(14, .semibold).fg(tab == i ? cs.accent : cs.soft).frame(maxWidth: .infinity).frame(height: 46)
        .overlay(alignment: .bottom) { if tab == i { Capsule().fill(cs.accent.color).frame(width: 72, height: 3) } }.contentShape(Rectangle())
    }.buttonStyle(.plain)
  }
}
