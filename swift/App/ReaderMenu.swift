import SwiftUI
import UIKit

/// 小說閱讀頁：內容＋浮動選單，版面同正式版
struct ReaderScreen: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  /// 螢幕現在的實際亮度
  @State private var light = Double(UIScreen.main.brightness)
  @StateObject private var model: ReaderModel
  /// 拖曳章節滑桿時停在哪章
  @State private var seek: Int?
  @State private var attemptedPage: URL?
  private static let ease = Animation.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.22)

  init(target: ReaderTarget) { _model = StateObject(wrappedValue: ReaderModel(target)) }

  var body: some View {
    ZStack {
      model.theme.bg.color.ignoresSafeArea()
      ReaderPages(model: model).ignoresSafeArea()
      if let f = model.fatal ?? model.failure { failed(f) }
      if Prefs.shared.bool("eyeCare") { RGB(0x2EFF_9A3C).color.ignoresSafeArea().allowsHitTesting(false) }
      if model.busy { Spinner() }
      if model.auto, !model.menu { autoPill.frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 40) }
      if !model.menu { speech }
      if let s = model.transStep, !model.menu {
        HStack(spacing: 8) {
          Spinner(size: 14, width: 2, value: s.total > 1 ? Double(s.now) / Double(s.total) : nil)
          Text(tr("翻譯中")).fs(12.5)
        }.padding(.horizontal, 12).padding(.vertical, 7).background(cs.card.alpha(0.95).color, in: Capsule()).frame(maxHeight: .infinity, alignment: .top).padding(.top, 10).allowsHitTesting(false)
      }
      VStack(spacing: 0) {
        topBar.offset(y: model.menu ? 0 : -200)
        Spacer(minLength: 0).allowsHitTesting(false)
        if Prefs.shared.bool("readerCompanion"), !model.panel, !model.chapters.isEmpty {
          Button { companion() } label: {
            Duoyue().frame(width: 46, height: 46).padding(5).background { Circle().fill(cs.card.color).shadow(color: .black.opacity(0.2), radius: 7, y: 3) }
          }.buttonStyle(Press()).frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 6).padding(.bottom, 12).offset(x: model.menu ? 0 : 120)
        }
        bottomBar.offset(y: model.menu ? 0 : 620)
      }
      .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 12)
      .allowsHitTesting(model.menu).accessibilityHidden(!model.menu)
      .animation(Self.ease, value: model.menu)
    }
    .statusBarHidden(true).persistentSystemOverlays(.hidden)
    .onAppear {
      Brightness.apply()
      Nav.onSwipe {
        model.close()
        askAddToShelf(model.book)
      }
    }
    // 只有按返回才算離開；被別頁蓋住不收
    .onDisappear { Brightness.restore() }
    .onChange(of: model.current.chapter) { _ in attemptedPage = nil }
    .onReceive(NotificationCenter.default.publisher(for: UIScreen.brightnessDidChangeNotification)) { _ in light = Double(UIScreen.main.brightness) }
    .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
      Brightness.leave()
      model.flush()
      model.left()
    }
    .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
      Brightness.apply()
      model.returned()
    }
    #if DEBUG
      .onReceive(NotificationCenter.default.publisher(for: Smoke.menu)) { n in
        model.menu = (n.object as? Int ?? 0) > 0
        model.panel = n.object as? Int == 2
        if n.object as? Int == 3 { more() }
        if n.object as? Int == 4 { pageSettings() }
        if n.object as? Int == 5 { model.speak() }
        if n.object as? Int == 6 { companion() }
      }
    #endif
  }

  /// 朗讀中：迷你播放器；自己翻走時右邊多兩顆按鈕
  private var speech: some View {
    ZStack(alignment: .bottom) {
      MiniPlayer(fromReader: true).frame(maxWidth: .infinity, alignment: .leading)
      if model.speaking, model.detached {
        HStack(spacing: 8) {
          pill("回到朗讀處") { model.reattach() }
          pill("從本頁讀") { model.speak() }
        }.frame(maxWidth: .infinity, alignment: .trailing).padding(.bottom, 64)
      }
    }.padding(.horizontal, 14).padding(.bottom, 30).frame(maxHeight: .infinity, alignment: .bottom)
  }
  private func pill(_ t: String, _ f: @escaping () -> Void) -> some View {
    Button(action: f) { Text(tr(t)).fs(13).fg(cs.bg).padding(.horizontal, 14).padding(.vertical, 8).background(cs.ink.alpha(0.88).color, in: Capsule()) }.buttonStyle(.plain)
  }

  private func companion() {
    CompanionView.show(.init(book: model.book, source: model.source, chapters: model.chapters, chapter: model.current.chapter, partial: model.readSoFar))
  }
  private func leave() {
    model.close()
    closeReader(model.book)
  }

  private func failed(_ m: String) -> some View {
    let page = m.matches("通[过過][浏瀏][览覽]器|[浏瀏][览覽]器正常|正文[获獲]取失[败敗]") ? model.readingPage : nil
    return EmptyHint(icon: "cloud_off_outlined", title: model.fatal == nil ? "這章載入失敗" : "打不開這本書",
                     message: page == nil ? m : "網站要求從網頁閱讀，請開啟本章。") {
      HStack(spacing: 12) {
        if model.fatal == nil { Button(tr("重試")) { model.retry() }.buttonStyle(FilledStyle()) } else { Button(tr("返回")) { leave() }.buttonStyle(FilledStyle()) }
        if let page {
          Button(tr("開啟本章")) { Task { await model.readOnSite(page) } }.buttonStyle(FilledStyle(kind: .outline))
        } else if let source = model.source, ChapterStore.chapterNotice(m) != nil,
           let u = URL(string: source.url), ["https", "http"].contains(u.scheme?.lowercased() ?? ""), u.host != nil {
          Button(tr("開啟網站")) {
            Task {
              if await BrowserRequest.login(source.url, source.name, []) != nil { model.retry() }
            }
          }.buttonStyle(FilledStyle(kind: .outline))
        }
        if !model.book.isLocal { Button(tr("換源")) { change() }.buttonStyle(FilledStyle(kind: .outline)) }
      }
    }.fg(model.theme.fg).background(model.theme.bg.color).contentShape(Rectangle()).onTapGesture { model.menu.toggle() }
    .task(id: page) {
      guard let page, model.fatal == nil, attemptedPage != page, WebReader.shouldOpenChapter(page, notice: m) else { return }
      // 等開書或目錄收起的轉場結束。手動關閉網頁後不會一直重開。
      for _ in 0..<16 {
        guard !Task.isCancelled, model.failure == m, model.readingPage == page else { return }
        if UIApplication.shared.applicationState == .active, let nav = Overlay.top as? NavController,
           nav.transitionCoordinator == nil, nav.presentedViewController == nil {
          attemptedPage = page
          await model.readOnSite(page, automatic: true)
          return
        }
        try? await Task.sleep(nanoseconds: 100_000_000)
      }
    }
  }

  private func change() {
    model.menu = false
    ChangeSourceView.show(model.book) { model.changeSource($0) }
  }

  // MARK: 上方

  static let buttons: [(key: String, name: String, icon: String)] = [
    ("shelf", "加入書架", "library_add_outlined"), ("bookmark", "書籤", "bookmark_add_outlined"), ("download", "下載", "download_outlined"), ("source", "換源", "swap_horiz"), ("refresh", "重新載入", "refresh"),
  ]
  static var shown: Set<String> { Prefs.shared.list("readerTopButtons").map { Set($0.map { JSON.text($0) }) } ?? Set(buttons.map(\.key)) }

  private var topBar: some View {
    let i = seek ?? model.current.chapter, on = Self.shown
    return HStack(spacing: 0) {
      IconButton("arrow_back_ios_new", "返回", size: 20) { leave() }
      VStack(alignment: .leading, spacing: 2) {
        Text(model.book.name).fs(14, .bold).lineLimit(1)
        Text((model.chapters.indices.contains(i) ? model.title(i) + " · " : "") + model.book.originName).fs(12).fg(cs.soft).lineLimit(1)
      }.frame(maxWidth: .infinity, alignment: .leading)
      if seek == nil, model.patched(i) {
        Button { model.toggleOriginal() } label: {
          Text(tr(model.original ? "原版" : "未刪減")).fs(11.5, .semibold).fg(model.original ? cs.soft : cs.accent).padding(.horizontal, 8).frame(height: 28).background((model.original ? cs.deep : cs.tint).color, in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain).padding(.trailing, 2)
      }
      if model.foreign || model.translate {
        Button { if model.translate { NovelTransSheet.show(model) } else { model.setTranslate(true) } } label: {
          Text(tr("翻譯")).fs(11.5, .semibold).fg(model.translate ? cs.accent : cs.soft).padding(.horizontal, 8).frame(height: 28).background((model.translate ? cs.tint : cs.deep).color, in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain).padding(.trailing, 2)
      }
      ForEach(Self.buttons.filter { on.contains($0.key) }, id: \.key) { button($0.key) }
    }
    .padding(.horizontal, 6).frame(height: 60)
    .background { RoundedRectangle(cornerRadius: 22).fill(cs.card.color).shadow(color: .black.opacity(0.18), radius: 8, y: 3) }
  }

  @ViewBuilder private func button(_ k: String) -> some View {
    let b = model.book, local = b.isLocal
    switch k {
    case "shelf":
      let on = app.books.contains { $0.id == b.id }
      small(on ? "library_add_check" : "library_add_outlined", on ? "移出書架" : "加入書架", on) { toggleShelf(b) }
    case "bookmark": small(model.mark != nil ? "bookmark" : "bookmark_add_outlined", model.mark != nil ? "移除這頁的書籤" : "加書籤", model.mark != nil) { model.toggleMark() }
    case "download":
      if !local {
        if let p = Downloader.shared.progress[b.id] {
          Button { download() } label: { Spinner(size: 20, width: 2.5, value: p.total == 0 ? nil : Double(p.done) / Double(p.total)).frame(width: 40, height: 44).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel("下載中 \(p.done)/\(p.total)")
        } else { small("download_outlined", "下載章節") { download() } }
      }
    case "source": if !local { small("swap_horiz", "換源") { change() } }
    default: small("refresh", "重新載入本章") { model.reloadChapter() }
    }
  }
  private func small(_ i: String, _ t: String, _ on: Bool = false, _ f: @escaping () -> Void) -> some View {
    Button(action: f) { Icon(i).fg(on ? cs.accent : cs.ink).frame(width: 40, height: 44).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel(tr(t))
  }
  private func download() { downloadSheet(model.book, model.chapters, from: model.current.chapter) {} }
  // MARK: 下方

  private var bottomBar: some View {
    VStack(spacing: 0) {
      if model.panel { panel } else { chapterRow }
      HStack(spacing: 0) {
        tool("format_list_bulleted", "目錄") { toc() }
        tool(model.speaking ? "graphic_eq" : "headphones_outlined", model.speaking ? "朗讀頁" : "朗讀", model.speaking) {
          if model.speaking {
            model.menu = false
            ListenPage.open(fromReader: true)
          } else { model.speak() }
        }
        tool(model.dark ? "light_mode_outlined" : "dark_mode_outlined", model.dark ? "日間" : "夜間") { model.toggleNight() }
        tool("text_fields", "設定", model.panel) { withAnimation(.easeOut(duration: 0.2)) { model.panel.toggle() } }
      }
    }
    .padding(EdgeInsets(top: 8, leading: 8, bottom: 4, trailing: 8))
    .background { RoundedRectangle(cornerRadius: 26).fill(cs.card.color).shadow(color: .black.opacity(0.18), radius: 10, y: 4) }.frame(maxWidth: 620)
  }
  private func tool(_ i: String, _ t: String, _ on: Bool = false, _ f: @escaping () -> Void) -> some View {
    Button(action: f) {
      VStack(spacing: 4) {
        Icon(i)
        Text(tr(t)).fs(12)
      }.fg(on ? cs.accent : cs.ink).padding(.vertical, 8).frame(maxWidth: .infinity).contentShape(Rectangle())
    }.buttonStyle(.plain)
  }
  private var chapterRow: some View {
    let i = model.current.chapter, n = model.chapters.count
    return HStack(spacing: 4) {
      Button(tr("上一章")) { model.open(i - 1) }.buttonStyle(FilledStyle(kind: .text, height: 40)).disabled(i <= 0)
      YDSlider(value: Binding(get: { Double(seek ?? i) }, set: { seek = Int($0) }), range: 0...Double(max(n - 1, 0)), step: 1) {
        if let s = seek, s != i { model.open(s) }
        seek = nil
      }
      Button(tr("下一章")) { model.open(i + 1) }.buttonStyle(FilledStyle(kind: .text, height: 40)).disabled(i + 1 >= n)
    }.frame(height: 48)
  }
  private func toc() {
    let m = model
    Sheet.show(0.75) {
      TocSheet(book: m.book, chapters: m.chapters, current: m.current.chapter, title: { m.title($0) }, extra: {
        Button { Nav.close { PatchSheet.open(m) } } label: { IconLabel("auto_fix_high_outlined", "替換章節") }.buttonStyle(FilledStyle(kind: .text, height: 40))
        if LocalBook.isTXT(m.book) { Button { Nav.close { m.resplit() } } label: { IconLabel("format_list_numbered", "目錄規則") }.buttonStyle(FilledStyle(kind: .text, height: 40)) }
      }) { c, p in
        m.menu = false
        m.open(c, ext: p ?? 0)
      }
    }
  }

  // MARK: 設定面板

  private static let presets: [(String, Double, Double, Double)] = [("寬鬆", 2.2, 1.0, 28), ("適中", 1.8, 0.6, 22), ("緊湊", 1.5, 0.3, 16)]

  private var panel: some View {
    let p = Prefs.shared, fs = p.num("fontSize")
    func same(_ a: Double, _ b: Double, _ d: Double = 0.01) -> Bool { abs(a - b) < d }
    return VStack(spacing: 12) {
      HStack(spacing: 0) {
        label("亮度")
        HStack(spacing: 0) {
          IconButton("brightness_auto_outlined", "跟隨系統亮度", size: 18, color: Brightness.saved == nil ? cs.accent : cs.soft) {
            p.set("readerBrightness", nil)
            Brightness.apply()
          }
          YDSlider(value: Binding(get: { Brightness.saved ?? light }, set: {
            p.set("readerBrightness", $0)
            Brightness.apply()
          }), range: 0...1)
          Icon("light_mode_outlined", 20).fg(cs.soft).padding(.horizontal, 12)
        }.frame(height: 42).background(cs.deep.color, in: Capsule())
        Text(tr("護眼")).fs(13.5).fg(cs.soft).padding(.leading, 10)
        YDSwitch(on: Binding(get: { p.bool("eyeCare") }, set: { p.set("eyeCare", $0) })).scaleEffect(0.8)
      }
      HStack(spacing: 0) {
        label("字號")
        HStack(spacing: 0) {
          IconButton("remove", "縮小字", size: 20) { p.set("fontSize", (fs - 1).rounded()) }.disabled(fs <= 12)
          Text("\(Int(fs.rounded()))").fs(15).frame(maxWidth: .infinity)
          IconButton("add", "放大字", size: 20) { p.set("fontSize", (fs + 1).rounded()) }.disabled(fs >= 36)
        }.frame(height: 42).background(cs.deep.color, in: Capsule())
        chip("字體與間距") { spacing() }.frame(width: 118).padding(.leading, 10)
      }
      HStack(spacing: 8) {
        label("布局").padding(.trailing, -8)
        ForEach(Self.presets, id: \.0) { x in
          chip(x.0 + "排版", on: same(p.num("lineHeight"), x.1) && same(p.num("paraSpacing"), x.2) && same(p.num("padding"), x.3, 0.5)) { p.merge(["lineHeight": x.1, "paraSpacing": x.2, "padding": x.3]) }
        }
        chip("更多") { spacing() }.frame(width: 58)
      }
      HStack(spacing: 6) {
        label(model.dark ? "夜間" : "日間").padding(.trailing, -6)
        ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 10) { ForEach(themes, id: \.self) { dot($0) } }.padding(.horizontal, 2) }.frame(height: 48)
        chip("更多") { ReaderColors.show(model.dark) }.frame(width: 58)
      }
      HStack(spacing: 8) {
        chip(model.auto ? "停止自動" : "自動閱讀", icon: "slow_motion_video", on: model.auto) { model.toggleAuto() }
        chip("翻頁設定", icon: "auto_stories_outlined") { pageSettings() }
        chip("更多設定", icon: "tune") { more() }
      }
    }.padding(EdgeInsets(top: 10, leading: 10, bottom: 12, trailing: 10))
  }
  private var themes: [Int] {
    let p = Prefs.shared
    let own = model.dark ? ReaderTheme.night + (p.value("readerNightCustomBg") == nil ? [] : [ReaderTheme.customNight]) : ReaderTheme.day + (p.value("readerCustomBg") == nil ? [] : [ReaderTheme.customDay])
    return own + (Backdrop.look(model.dark) == nil ? [] : [model.dark ? ReaderTheme.imageNight : ReaderTheme.imageDay])
  }
  private func label(_ t: String) -> some View { Text(tr(t)).fs(13.5).fg(cs.soft).frame(width: 46, alignment: .leading) }
  private func chip(_ t: String, icon: String? = nil, on: Bool = false, _ f: @escaping () -> Void) -> some View {
    Button(action: f) {
      HStack(spacing: 6) {
        if let icon { Icon(icon, 17) }
        Text(tr(t)).fs(13.5).lineLimit(1).minimumScaleFactor(0.7)
      }.fg(on ? cs.accent : cs.ink).padding(.horizontal, 8).frame(maxWidth: .infinity).frame(height: 42).background((on ? cs.tint : cs.deep).color, in: Capsule()).contentShape(Capsule())
    }.buttonStyle(.plain)
  }
  private func dot(_ i: Int) -> some View {
    let t = ReaderTheme.of(i), on = i == model.theme.id
    return Button { ReaderTheme.pick(i, night: model.dark) } label: {
      Circle().fill(t.bg.color).frame(width: 44, height: 44)
        .overlay { if let l = t.look, let i = Backdrop.image(l, CGSize(width: 44, height: 44)) { Image(uiImage: i).clipShape(Circle()) } }
        .overlay { if on { Icon("check", 20).fg(t.fg) } else { Text(i >= 102 ? "圖" : i >= 100 ? "自" : "文").fs(13, .bold).fg(t.fg) } }
        .overlay { Circle().stroke((on ? cs.accent : cs.line).color, lineWidth: on ? 2.5 : 1) }
    }.buttonStyle(.plain).accessibilityLabel(tr(t.name))
  }

  // MARK: 面板

  private func spacing() { Sheet.show { SpacingSheet(book: model.book) } }
  private func pageSettings() {
    let m = model
    Sheet.show { PageSheet(model: m) }
  }
  private func more() {
    let m = model
    Sheet.show { MoreSheet(model: m) }
  }

  // MARK: 自動閱讀

  private var autoPill: some View {
    let scroll = model.mode == .scroll, k = scroll ? "autoScrollSpeed" : "autoReadSec", v = Prefs.shared.num(k)
    func change(_ d: Double) {
      Prefs.shared.set(k, scroll ? min(max(v + d * 10, 10), 200) : min(max(v + d, 3), 60))
      if !scroll { model.startAuto() }
    }
    return HStack(spacing: 0) {
      IconButton("remove", scroll ? "慢一點" : "秒數減少", size: 18, color: cs.bg) { change(-1) }
      Text(tr(scroll ? "自動捲動・\(Int(v))" : "自動翻頁・\(Int(v)) 秒")).fs(13).fg(cs.bg)
      IconButton("add", scroll ? "快一點" : "秒數增加", size: 18, color: cs.bg) { change(1) }
      IconButton("close", "停止自動閱讀", size: 18, color: cs.bg) { model.stopAuto() }
    }.background(cs.ink.alpha(0.88).color, in: Capsule())
  }
}

/// 有標題、會跟著設定即時更新的面板
private struct Panel<V: View>: View {
  let title: String
  @ViewBuilder let content: () -> V
  var body: some View {
    // 放得下就依內容高度，放不下才捲
    ViewThatFits(in: .vertical) {
      inner
      ScrollView { inner }
    }
  }
  private var inner: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(tr(title)).fs(16, .bold)
      content()
    }.padding(EdgeInsets(top: 0, leading: 20, bottom: 16, trailing: 20)).frame(maxWidth: .infinity, alignment: .leading)
  }
}
private struct NumRow: View {
  @EnvironmentObject private var app: AppState
  let label: String, key: String, range: ClosedRange<Double>, step: Double
  let text: (Double) -> String
  init(_ l: String, _ k: String, _ r: ClosedRange<Double>, _ s: Double, _ t: @escaping (Double) -> String) {
    (label, key, range, step, text) = (l, k, r, s, t)
  }
  var body: some View {
    let v = Prefs.shared.num(key)
    HStack(spacing: 8) {
      Text(tr(label)).fs(14).frame(width: 60, alignment: .leading)
      YDSlider(value: Binding(get: { v }, set: { Prefs.shared.set(key, ($0 * 100).rounded() / 100) }), range: range, step: step)
      Text(tr(text(v))).fs(14).frame(width: 44, alignment: .trailing)
    }.frame(height: 44)
  }
}
/// 面板裡的一列，不帶左右留白
private struct Row<T: View>: View {
  let icon: String, title: String
  var subtitle: String?
  @ViewBuilder var trailing: () -> T
  var tap: (() -> Void)?
  var body: some View { ListRow(icon: icon, title: title, subtitle: subtitle, trailing: trailing, tap: tap).padding(.horizontal, -18) }
}
private func toggle(_ i: String, _ t: String, _ s: String?, _ key: String) -> some View { PrefSwitch(i, t, s, key: key).padding(.horizontal, -18) }

private struct SpacingSheet: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  let book: Book
  var body: some View {
    let p = Prefs.shared, cur = p.string("readerFont"), fonts = CustomFonts.all
    Panel(title: "字體與間距") {
      Wrap {
        Chip(text: "系統字體", on: CustomFonts.usable(cur) == nil) { p.set("readerFont", "") }
        ForEach(fonts) { f in
          Chip(text: FontFiles.has(f.family) ? f.name : f.name + tr("（缺檔）"), on: f.family == cur && FontFiles.has(f.family)) { CustomFonts.pick(f, "readerFont") }
            .contextMenu { Button(tr("刪除"), role: .destructive) { CustomFonts.remove(f) } }
        }
        Chip(icon: "add", text: "匯入字體") { CustomFonts.choose("readerFont") }
      }
      if !fonts.isEmpty { Text(tr("長按字體可刪除")).fs(12).fg(cs.soft) }
      NumRow("字級", "fontSize", 12...36, 1) { "\(Int($0))" }
      NumRow("行距", "lineHeight", 1.2...2.8, 0.1) { String(format: "%.1f", $0) }
      NumRow("段距", "paraSpacing", 0...2, 0.1) { String(format: "%.1f", $0) }
      NumRow("邊距", "padding", 8...48, 2) { "\(Int($0))" }
      Line()
      SwitchRow(icon: "format_indent_increase", title: "全域段首縮排兩格", subtitle: "已有空兩格的段落不重複縮排", on: Binding(get: { p.bool("globalParaIndent") }, set: { on in
        var m = p.map("bookParaIndentMap")
        m[book.bookUrl] = nil
        p.merge(["globalParaIndent": on, "bookParaIndentMap": m, "bookParaIndent": p.strings("bookParaIndent").filter { $0 != book.bookUrl }])
      })).padding(.horizontal, -18)
      SwitchRow(icon: "menu_book_outlined", title: "本書段首縮排兩格", on: Binding(get: { paraIndent(book) }, set: { on in
        var m = p.map("bookParaIndentMap")
        m[book.bookUrl] = on
        p.set("bookParaIndentMap", m)
      })).padding(.horizontal, -18)
    }
  }
}
/// 單本設定優先，沒設過跟著全域
func paraIndent(_ b: Book) -> Bool {
  let p = Prefs.shared
  if let v = p.map("bookParaIndentMap")[b.bookUrl] as? Bool { return v }
  return p.strings("bookParaIndent").contains(b.bookUrl) || p.bool("globalParaIndent")
}

private struct PageSheet: View {
  @EnvironmentObject private var app: AppState
  @ObservedObject var model: ReaderModel
  private static let modes = [("slide", "滑動", "swipe_outlined"), ("cover", "覆蓋", "layers_outlined"), ("curl", "仿真", "auto_stories_outlined"), ("scroll", "捲動", "swap_vert"), ("none", "無", "crop_portrait")]
  var body: some View {
    Panel(title: "翻頁設定") {
      Wrap { ForEach(Self.modes, id: \.0) { m in Chip(icon: m.2, text: m.1, on: model.mode.rawValue == m.0) { Prefs.shared.set("pageMode", m.0) } } }
      Row(icon: "touch_app_outlined", title: "點擊翻頁區", subtitle: "調整各區大小與動作", trailing: { Icon("chevron_right") }) {
        let t = model.theme
        Nav.close { Nav.push(swipeBack: false) { TapZoneView(bg: t.bg, fg: t.fg) } }
      }
      toggle("volume_up_outlined", "音量鍵翻頁", "音量－下一頁，＋上一頁", "volumeKeyTurn")
      toggle("auto_stories_outlined", "開書動畫", "從書架翻開與闔上封面", "bookOpenAnim")
      if model.mode == .scroll { NumRow("自動捲動", "autoScrollSpeed", 10...200, 10) { "\(Int($0))" } } else { NumRow("自動翻頁", "autoReadSec", 3...60, 1) { "\(Int($0)) 秒" } }
    }
  }
}

private struct MoreSheet: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  @ObservedObject var model: ReaderModel
  private static let steps = [0, 1, 2, 3, 5, 10, 20]

  var body: some View {
    let p = Prefs.shared, on = ReaderScreen.shown, n = p.int("preloadChapters"), k = Self.steps.firstIndex { $0 >= n } ?? Self.steps.count - 1
    Panel(title: "更多設定") {
      Row(icon: "view_week_outlined", title: "上方按鈕", subtitle: "選要放在閱讀頁上方的按鈕", trailing: { EmptyView() })
      Wrap {
        ForEach(ReaderScreen.buttons, id: \.key) { b in
          Chip(icon: b.icon, text: b.name, on: on.contains(b.key)) {
            let next = on.symmetricDifference([b.key])
            p.set("readerTopButtons", ReaderScreen.buttons.map(\.key).filter(next.contains))
          }
        }
      }
      Row(icon: "downloading_outlined", title: "預先載入", subtitle: n == 0 ? "關閉；讀到哪章才抓哪章" : "先抓好後面 \(n) 章", trailing: {
        HStack(spacing: 0) {
          IconButton("remove_circle_outline", "少一點") { p.set("preloadChapters", Self.steps[k - 1]) }.disabled(k == 0)
          Text(tr(n == 0 ? "關" : "\(n) 章")).fs(14, .semibold).fg(cs.ink).frame(width: 44)
          IconButton("add_circle_outline", "多一點") { p.set("preloadChapters", Self.steps[Self.steps[k] == n ? k + 1 : k]) }.disabled(k == Self.steps.count - 1)
        }
      })
      toggle("auto_awesome_outlined", "多閱", "前情提要、問答與 AI 推書", "readerCompanion")
      toggle("brightness_6_outlined", "跟隨 App 的日夜模式", "和 App 一起切換日夜", "readerFollowApp")
      toggle("volume_up_outlined", "音量鍵翻頁", "音量－下一頁，＋上一頁", "volumeKeyTurn")
      Row(icon: "translate", title: "簡繁轉換", subtitle: "再點一次取消", trailing: {
        let m = ChineseConvert.mode
        HStack(spacing: 6) {
          ForEach([("s2tw", "繁體"), ("t2s", "簡體")], id: \.0) { x in Chip(text: x.1, on: m == x.0) { p.set("chineseConvert", m == x.0 ? "" : x.0) } }
        }
      })
      Row(icon: "translate_outlined", title: "小說翻譯", subtitle: model.translate ? "這本書會翻成中文" : nil, trailing: { Icon("chevron_right") }) {
        let m = model
        Nav.close { NovelTransSheet.show(m) }
      }
      Row(icon: "cleaning_services_outlined", title: "淨化規則", subtitle: "已啟用 \(ReplaceRules.all.filter(\.enabled).count) 條", trailing: { Icon("chevron_right") }) {
        let m = model
        Nav.close { Nav.push { ReplaceRulesView().onDisappear { m.reloadChapter(forget: false) } } }
      }
      let n2 = ChapterPatches.of(model.book).count
      Row(icon: "auto_fix_high_outlined", title: "替換章節（匯入未刪減）", subtitle: n2 == 0 ? "支援單檔、多檔、ZIP 匯入或貼上正文" : "已套用 \(n2) 章", trailing: { Icon("chevron_right") }) {
        let m = model
        Nav.close { PatchSheet.open(m) }
      }
      Row(icon: "chat_bubble_outline_rounded", title: "段評氣泡", trailing: { Icon("chevron_right") }) {
        let t = model.theme
        Nav.close { BubbleEditor.show(t) }
      }
      Row(icon: "palette_outlined", title: "自訂背景與文字顏色", trailing: { Icon("chevron_right") }) {
        let d = model.dark
        Nav.close { ReaderColors.show(d) }
      }
    }
  }
}

extension PatchSheet {
  @MainActor static func open(_ m: ReaderModel) {
    let b = m.book
    show(b, m.chapters, current: m.current.chapter) { m.retoc(ChapterPatches.toc(b, m.chapters)) }
  }
}

/// 日間、夜間各自的自訂背景與文字顏色，有預覽
struct ReaderColors: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  @State var night: Bool
  @State var photo: Bool

  @MainActor static func show(_ night: Bool, photo: Bool? = nil) {
    let k = (night ? ReaderTheme.nightId : ReaderTheme.dayId) >= ReaderTheme.imageDay, p = photo ?? k
    if !p { use(night) }
    Sheet.show(0.64) { ScrollView { ReaderColors(night: night, photo: p) } }
  }
  /// 切到圖片時，有圖就馬上套用
  private func turn(_ p: Bool, _ n: Bool) {
    if !p { Self.use(n) } else if Backdrop.look(n) != nil { ReaderTheme.pick(n ? ReaderTheme.imageNight : ReaderTheme.imageDay, night: n) }
  }
  private static func keys(_ n: Bool) -> (String, String) { n ? ("readerNightCustomBg", "readerNightCustomFg") : ("readerCustomBg", "readerCustomFg") }
  /// 第一次用：從目前的配色開始改
  private static func prepare(_ n: Bool) {
    let k = keys(n)
    if Prefs.shared.value(k.0) != nil { return }
    let t = ReaderTheme.of(n ? ReaderTheme.nightId : ReaderTheme.dayId)
    Prefs.shared.merge([k.0: Int(t.bg.v), k.1: Int(t.fg.v)])
  }
  private static func use(_ n: Bool) {
    prepare(n)
    ReaderTheme.pick(n ? ReaderTheme.customNight : ReaderTheme.customDay, night: n)
  }

  var body: some View {
    let t = ReaderTheme.of(night ? ReaderTheme.customNight : ReaderTheme.customDay), k = Self.keys(night)
    VStack(spacing: 12) {
      Segmented(items: [(false, "日間自訂"), (true, "夜間自訂")], icons: ["light_mode_outlined", "dark_mode_outlined"], value: Binding(get: { night }, set: {
        if !photo { Self.prepare($0) }
        night = $0
      }))
      Segmented(items: [(false, "純色"), (true, "圖片")], icons: ["palette_outlined", "photo_library_outlined"], value: Binding(get: { photo }, set: {
        photo = $0
        turn($0, night)
      }))
      if photo { BackdropEditor(night: night).id(night) } else {
      Text(tr("　　天色漸暗，街燈一盞一盞亮起來。他翻開書，紙頁發出細微的聲響。")).fs(17).lineSpacing(9).fg(t.fg).padding(16).frame(maxWidth: .infinity, alignment: .leading).background(t.bg.color, in: RoundedRectangle(cornerRadius: 16))
      VStack(spacing: 0) {
        row("背景顏色", k.0, t.bg)
        row("文字顏色", k.1, t.fg)
      }
      }
    }.padding(EdgeInsets(top: 0, leading: 16, bottom: 12, trailing: 16))
  }
  private func row(_ n: String, _ key: String, _ c: RGB) -> some View {
    Button {
      ColorPicker.show(c, n) {
        Prefs.shared.set(key, Int($0.v))
        Self.use(night)
      }
    } label: {
      HStack(spacing: 16) {
        Circle().fill(c.color).frame(width: 30, height: 30).overlay { Circle().stroke(.black.opacity(0.26)) }
        Text(tr(n)).fs(16).frame(maxWidth: .infinity, alignment: .leading)
        Text(String(format: "#%06X", c.v & 0xFFFFFF)).fs(14)
        Icon("chevron_right").fg(cs.soft)
      }.frame(height: 56).contentShape(Rectangle())
    }.buttonStyle(.plain)
  }
}
