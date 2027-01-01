import SwiftUI
import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
  func application(_ a: UIApplication, didFinishLaunchingWithOptions o: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
    HitchMonitor.shared.start()
    CustomFonts.loadAll()
    // 第一次用到中文字型要載入一陣子，先在背景暖機，開書才不用等
    Task.detached(priority: .utility) { _ = Typesetter.layout(title: "閱", blocks: [.text("多「。」")], style: PageStyle(width: 300, height: 400)) { _ in nil } }
    return true
  }
}

extension AppDelegate {
  func application(_ a: UIApplication, supportedInterfaceOrientationsFor w: UIWindow?) -> UIInterfaceOrientationMask { Orientation.mask }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
  var window: UIWindow?

  func scene(_ scene: UIScene, willConnectTo s: UISceneSession, options: UIScene.ConnectionOptions) {
    guard let ws = scene as? UIWindowScene else { return }
    let w = TouchWindow(windowScene: ws)
    window = w
    #if DEBUG
      if let m = Smoke.mode {
        Prefs.shared.set("disclaimerAcceptedVersion", disclaimerVersion)
        w.rootViewController = NavController(rootViewController: Host { SmokeView(mode: m) })
        w.makeKeyAndVisible()
        return applyTheme()
      }
    #endif
    w.rootViewController = NavController(rootViewController: Host { RootView() })
    w.makeKeyAndVisible()
    applyTheme()
    // 從連結打開、還沒同意協議時不擋
    if options.urlContexts.isEmpty, Prefs.shared.string("disclaimerAcceptedVersion") == disclaimerVersion { SplashView.show(on: w) }
    if let u = options.urlContexts.first?.url { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { DeepLink.open(u) } }
  }
  func scene(_ s: UIScene, openURLContexts l: Set<UIOpenURLContext>) { for c in l { DeepLink.open(c.url) } }
  func sceneDidBecomeActive(_ s: UIScene) { ReadingStats.shared.foreground = true }
  func sceneDidEnterBackground(_ s: UIScene) {
    ReadingStats.shared.tick()
    ReadingStats.shared.foreground = false
  }

  /// 日間／夜間／跟隨系統
  func applyTheme() { window?.overrideUserInterfaceStyle = ["light": .light, "dark": .dark][Prefs.shared.string("themeMode")] ?? .unspecified }
}

/// 測試版才有：B1、B2…
let betaTag = { () -> String in
  let b = Bundle.main.object(forInfoDictionaryKey: "YDBeta") as? String ?? ""
  return b.isEmpty || b.hasPrefix("$") ? "" : "B" + b
}()
var versionText: String { "v\(appVersion)" + (betaTag.isEmpty ? "" : " " + betaTag) }
let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
let appBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""

struct RootView: View {
  @EnvironmentObject var app: AppState
  var body: some View { if Prefs.shared.string("disclaimerAcceptedVersion") == disclaimerVersion { HomeView() } else { DisclaimerView(blocking: true) } }
}

// MARK: - 導覽列

/// 編號固定：0 書架 1 發現 2 訂閱 3 書源 4 統計 5 我的 6 瀏覽；順序與顯示由使用者設定
enum Tabs {
  static let items: [(icon: String, on: String, name: String)] = [
    ("auto_stories_outlined", "auto_stories", "書架"), ("explore_outlined", "explore", "發現"), ("rss_feed_outlined", "rss_feed", "訂閱"), ("hub_outlined", "hub", "書源"),
    ("insights_outlined", "insights", "統計"), ("person_outline", "person", "我的"), ("travel_explore_outlined", "travel_explore", "瀏覽"),
  ]
  static let defaultOrder = [0, 1, 6, 3, 2, 5]
  static func required(_ i: Int) -> Bool { i == 0 || i == 5 }
  static var order: [Int] {
    var out: [Int] = []
    for i in (Prefs.shared.list("tabOrder") ?? []).compactMap({ ($0 as? NSNumber)?.intValue }) + defaultOrder where defaultOrder.contains(i) && !out.contains(i) { out.append(i) }
    return out
  }
  static var hidden: Set<Int> { Set(Prefs.shared.list("hiddenTabs").map { $0.compactMap { ($0 as? NSNumber)?.intValue } } ?? [2]) }
  static var visible: [Int] { order.filter { required($0) || !hidden.contains($0) } }

  @ViewBuilder static func page(_ i: Int) -> some View {
    switch i {
    case 0: ShelfView()
    case 1: ExploreView()
    case 3: SourcesView()
    case 5: SettingsView()
    case 2: RssView()
    case 4: StatsView()
    default: BrowserTab()
    }
  }
}

struct HomeView: View {
  @EnvironmentObject var app: AppState
  @ObservedObject private var select = ShelfSelect.shared
  /// 第一次打開才建立，之後留著
  @State private var opened: Set<Int> = [0]

  var body: some View {
    let v = Tabs.visible, tab = v.contains(app.tab) ? app.tab : 0
    ZStack(alignment: .bottom) {
      ForEach(opened.union([tab]).sorted(), id: \.self) { TabPage(id: $0) }
      if !select.active { MiniPlayer().frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 16).padding(.bottom, 84) }
      if tab == 0, select.active { ShelfActionBar() } else {
        PillBottom { safe in NavPill(items: v, safe: safe) { i in
          select.end()
          app.tab = i
          opened.insert(i)
        } }
      }
    }
    .ignoresSafeArea(.keyboard, edges: .bottom)
  }
}

/// 把底部安全區高度當參數傳進去
private struct PillBottom<V: View>: View {
  @ViewBuilder let content: (CGFloat) -> V
  var body: some View { GeometryReader { g in content(g.safeAreaInsets.bottom).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom) }.frame(height: 90) }
}

private struct TabPage: View {
  @EnvironmentObject var app: AppState
  let id: Int
  var body: some View {
    let on = id == (Tabs.visible.contains(app.tab) ? app.tab : 0)
    Tabs.page(id).opacity(on ? 1 : 0).allowsHitTesting(on).accessibilityHidden(!on)
  }
}

/// 浮在底部的膠囊導覽列；選到哪頁自己看，不靠外面傳
private struct NavPill: View {
  @Environment(\.cs) private var cs
  @EnvironmentObject private var app: AppState
  let items: [Int]
  let safe: CGFloat
  let tap: (Int) -> Void

  var body: some View {
    let l = Prefs.shared.string("navLabels"), mode = l.isEmpty ? "all" : l
    let tab = items.contains(app.tab) ? app.tab : 0
    HStack(spacing: 0) {
      ForEach(items.map { Item(id: $0, on: $0 == tab, mode: mode) }) { i in
        Button { tap(i.id) } label: { NavItem(item: i) }.buttonStyle(.plain).accessibilityLabel(tr(Tabs.items[i.id].name)).accessibilityAddTraits(i.on ? .isSelected : [])
      }
    }
    .padding(mode == "all" ? 6 : 8).frame(height: 64).frame(maxWidth: 520)
    .background { Capsule().fill(cs.navBg.color).shadow(color: .black.opacity(0.18), radius: 12, y: 8) }
    .padding(.horizontal, mode == "all" ? 20 : 16).padding(.bottom, safe > 0 ? 0 : 10)
  }
  struct Item: Identifiable, Equatable {
    let id: Int
    let on: Bool
    let mode: String
  }
}

private struct NavItem: View {
  @Environment(\.cs) private var cs
  let item: NavPill.Item
  var body: some View {
    let t = Tabs.items[item.id], on = item.on
    if item.mode == "all" {
      VStack(spacing: 2) {
        Icon(on ? t.on : t.icon, 22)
        Text(tr(t.name)).fs(11, on ? .bold : .medium).lineLimit(1)
      }.fg(on ? cs.navFg : cs.navFg.alpha(0.6)).frame(maxWidth: .infinity, maxHeight: .infinity).background(Capsule().fill(cs.navFg.alpha(on ? 0.14 : 0).color)).contentShape(Rectangle())
    } else {
      // 淺色導覽列選中的是淡主色底，深色反白
      let light = cs.navBg.luminance > 0.5
      let bg = light ? RGB.lerp(cs.navBg, cs.accent, 0.12) : cs.navFg, fg = light ? cs.accent : cs.navBg, idle = light ? cs.soft : cs.navFg.alpha(0.7)
      HStack(spacing: 6) {
        Icon(on ? t.on : t.icon, 22)
        if on, item.mode == "selected" { Text(tr(t.name)).fs(14, .bold).lineLimit(1).fixedSize() }
      }.fg(on ? fg : idle).frame(maxWidth: .infinity, maxHeight: .infinity).background(Capsule().fill((on ? bg : bg.alpha(0)).color)).contentShape(Rectangle())
    }
  }
}

@MainActor
enum SafeArea {
  /// 由 NavController 更新。不能在 body 裡直接問視窗：畫面算到一半重入，那個元件之後就不再更新
  static var insets = UIEdgeInsets.zero
  static var top: CGFloat { insets.top }
  static var bottom: CGFloat { insets.bottom }
}

struct NavTabsView: View {
  @Environment(\.cs) private var cs
  @EnvironmentObject var app: AppState
  var body: some View {
    Page("調整導覽列") {
      Button(tr("恢復預設")) {
        for k in ["tabOrder", "navLabels"] { Prefs.shared.set(k, nil) }
        Prefs.shared.set("hiddenTabs", [2])
      }.buttonStyle(FilledStyle(kind: .text))
    } content: {
      VStack(alignment: .leading, spacing: 0) {
        Text(tr("拖曳把手排序；關掉的分頁可從「我的」進入。")).fs(13).fg(cs.soft).padding(.horizontal, 20).padding(.vertical, 8)
        HStack(alignment: .top, spacing: 16) {
          Icon("space_bar").fg(cs.soft)
          VStack(alignment: .leading, spacing: 8) {
            Text(tr("導覽列文字")).fs(16, .semibold)
            Segmented(items: [("selected", "選中時"), ("all", "全部"), ("none", "不顯示")], value: Binding(get: { Prefs.shared.string("navLabels").isEmpty ? "all" : Prefs.shared.string("navLabels") }, set: { Prefs.shared.set("navLabels", $0) }))
          }
        }.padding(18)
        Line()
        List {
          ForEach(Tabs.order, id: \.self) { i in
            let on = Tabs.required(i) || !Tabs.hidden.contains(i)
            HStack(spacing: 16) {
              Icon(Tabs.items[i].icon).fg(on ? cs.soft : cs.soft.alpha(0.5))
              VStack(alignment: .leading, spacing: 2) {
                Text(tr(Tabs.items[i].name)).fs(16, .semibold).fg(on ? cs.ink : cs.soft.alpha(0.6))
                if Tabs.required(i) { Text(tr("一定會顯示")).fs(12).fg(cs.soft) }
              }
              Spacer()
              YDSwitch(on: Binding(get: { on }, set: { v in
                var h = Tabs.hidden
                if v { h.remove(i) } else { h.insert(i) }
                Prefs.shared.set("hiddenTabs", h.sorted())
              })).disabled(Tabs.required(i))
            }.listRowBackground(cs.bg.color).listRowSeparator(.hidden)
          }
          .onMove { f, t in
            var l = Tabs.order
            l.move(fromOffsets: f, toOffset: t)
            Prefs.shared.set("tabOrder", l)
          }
        }.listStyle(.plain).scrollContentBackground(.hidden).environment(\.editMode, .constant(.active))
      }
    }
  }
}

// MARK: - 免責協議

let disclaimerVersion = "v1.0"
private let disclaimerDate = "2026-12-19"

struct DisclaimerView: View {
  @Environment(\.cs) private var cs
  let blocking: Bool
  @State private var left = 30

  var body: some View {
    let wait = blocking && left > 0
    VStack(spacing: 0) {
      if blocking { Text(tr("免責協議")).fs(20, .heavy).frame(height: 56) } else {
        HStack {
          IconButton("arrow_back_ios_new", "返回", size: 20) { Nav.pop() }
          Text(tr("免責協議")).fs(20, .heavy)
          Spacer()
        }.padding(.horizontal, 6).frame(height: 56)
      }
      if wait { ThinProgress(value: Double(30 - left) / 30) }
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          Text(tr("協議版本：\(disclaimerVersion) · 更新日期：\(disclaimerDate)")).fs(12.5, .semibold).fg(cs.soft).padding(.horizontal, 14).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading).background(cs.highest.alpha(0.55).color, in: RoundedRectangle(cornerRadius: 12))
          Text(tr("閱讀前的重要說明")).fs(20, .heavy).padding(.top, 16).padding(.bottom, 12)
          ForEach(disclaimerBlocks.indices, id: \.self) { i in
            let (head, t) = disclaimerBlocks[i]
            if head { Text(tr(t)).fs(16, .bold).padding(.top, 18).padding(.bottom, 8) } else {
              Text((try? AttributedString(markdown: tr(t).replacingOccurrences(of: "1. ", with: "1\\. ").replacingOccurrences(of: "^(\\d)\\. ", with: "$1\\\\. ", options: .regularExpression))) ?? AttributedString(t))
                .fs(14).fg(cs.ink.alpha(0.9)).lineSpacing(6).padding(.bottom, 10)
            }
          }
        }.padding(EdgeInsets(top: 16, leading: 20, bottom: 28, trailing: 20)).frame(maxWidth: 680).frame(maxWidth: .infinity)
      }
      Line()
      HStack(spacing: 12) {
        if blocking {
          Button(tr("不同意並退出")) { exit(0) }.buttonStyle(FilledStyle(kind: .outline, wide: true))
          Button(tr(wait ? "請閱讀協議（\(left) 秒）" : "我已閱讀並同意")) { Prefs.shared.set("disclaimerAcceptedVersion", disclaimerVersion) }.buttonStyle(FilledStyle(wide: true)).disabled(wait)
        } else {
          Button(tr("我知道了")) { Nav.pop() }.buttonStyle(FilledStyle(wide: true))
        }
      }.padding(.horizontal, 16).padding(.vertical, 12).frame(maxWidth: 680)
    }
    .background(cs.bg.color.ignoresSafeArea())
    .task {
      while blocking, left > 0, !Task.isCancelled {
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        left -= 1
      }
    }
  }
}
