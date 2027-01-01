import SwiftUI
import UniformTypeIdentifiers

/// 「我的」
struct SettingsView: View {
  @Environment(\.cs) private var cs
  @EnvironmentObject var app: AppState
  @State private var bytes: Int?

  var body: some View {
    Page("我的", back: false, big: true) {
      ListPage(bottom: 96) {
        WeekCard()
        // 從導覽列收起來的頁面放最上面
        let hidden = Tabs.order.filter { Tabs.hidden.contains($0) && !Tabs.required($0) }
        if !hidden.isEmpty { MineGroup { ForEach(hidden, id: \.self) { i in MineRow(Tabs.items[i].icon, Tabs.items[i].name) { Nav.push { Hidden(tab: i) } } } } }
        MineGroup {
          MineRow("schedule", "閱讀紀錄", "\(ReadingStats.shared.history().count) 本") { Nav.push { HistoryView() } }
          MineRow("bookmark_border", "書籤與劃線", "\(Bookmarks.shared.all.count)") { Nav.push { BookmarksView() } }
          MineRow("download_outlined", "下載管理", bytes.map(sizeText) ?? "") { Nav.push { DownloadsView() } }
        }
        MineGroup {
          MineRow("contrast", "外觀", note: "配色、字體、開屏圖片、導覽列、語言") { Nav.push { LookHub() } }
          MineRow("auto_awesome_outlined", "多閱 AI", Prefs.shared.bool("readerCompanion") ? "開啟" : "關閉", note: "AI 推書、前情提要、AI 服務") { Nav.push { CompanionSettings() } }
          MineRow("translate_outlined", "翻譯", note: "小說、漫畫") { Nav.push { TranslateHub() } }
          MineRow("headphones_outlined", "朗讀聲音", Voice.name(Voice.current)) { Nav.push { VoicesView() } }
          MineRow("tune", "內容與規則", note: "淨化規則、TXT 目錄、綜合發現、瀏覽器") { Nav.push { RulesHub() } }
        }
        MineGroup {
          MineRow("cloud_outlined", "備份與 iCloud 同步", Prefs.shared.bool("autoBackup") ? "自動備份" : "") { Nav.push { BackupView() } }
          MineRow("info_outline", "關於・日誌", versionText) { Nav.push { AboutView() } }
        }
      }
    }
    .task(id: app.tab) { if app.tab == 5 { bytes = await Task.detached { ChapterStore.totalBytes() }.value } }
  }

  /// 從「我的」打開隱藏的分頁時補一個返回鍵
  private struct Hidden: View {
    let tab: Int
    var body: some View {
      Tabs.page(tab).environment(\.tabBack, true)
    }
  }
}

struct MineGroup<V: View>: View {
  @ViewBuilder let content: () -> V
  var body: some View { GroupCard(radius: 16, content: content).padding(.bottom, 14) }
}
struct MineRow: View {
  @Environment(\.cs) private var cs
  let icon: String, title: String
  var value = "", note: String?
  let tap: () -> Void
  init(_ i: String, _ t: String, _ v: String = "", note n: String? = nil, tap f: @escaping () -> Void) { (icon, title, value, note, tap) = (i, t, v, n, f) }
  var body: some View {
    Button(action: tap) {
      HStack(spacing: 15) {
        Icon(icon, 21).fg(cs.accent)
        VStack(alignment: .leading, spacing: 2) {
          Text(tr(title)).fs(15)
          if let note { Text(tr(note)).fs(12).fg(cs.soft).lineLimit(1) }
        }.frame(maxWidth: .infinity, alignment: .leading)
        Text(tr(value)).fs(12.5).fg(cs.soft).lineLimit(1).frame(maxWidth: 140, alignment: .trailing).fixedSize(horizontal: true, vertical: false)
        Icon("chevron_right", 20).fg(cs.soft.alpha(0.6)).padding(.leading, -9)
      }.padding(.horizontal, 16).frame(height: note == nil ? 50 : 60).contentShape(Rectangle())
    }.buttonStyle(Press())
  }
}

/// 我的 → 外觀
struct LookHub: View {
  @EnvironmentObject private var app: AppState
  var body: some View {
    Page("外觀") {
      ListPage {
        MineGroup {
          MineRow("contrast", "外觀與配色", ["light": "日間", "dark": "夜間"][Prefs.shared.string("themeMode")] ?? "跟隨系統") { Nav.push { AppearanceView() } }
          MineRow("font_download_outlined", "字體設定", CustomFonts.all.first { $0.family == Prefs.shared.string("readerFont") }?.name ?? "系統字體") { Nav.push { FontView() } }
          MineRow("photo_library_outlined", "開屏圖片", Prefs.shared.bool("splashOn") ? "" : "關閉") { Nav.push { SplashSettings() } }
          MineRow("space_dashboard_outlined", "調整導覽列") { Nav.push { NavTabsView() } }
          MineRow("translate_outlined", "介面語言", AppLocale.label) { language() }
        }.padding(.top, 8)
      }
    }
  }
  private func language() {
    Sheet.show {
      VStack(spacing: 0) {
        ForEach([("system", tr("跟隨系統")), ("zh_Hant", "繁體中文"), ("zh_Hans", "简体中文")], id: \.0) { k, t in
          RadioRow(title: t, on: AppLocale.code == k) { Nav.close { Prefs.shared.set("appLanguage", k) } }
        }
      }.padding(.bottom, 8)
    }
  }
}

/// 我的 → 內容與規則
struct RulesHub: View {
  @EnvironmentObject private var app: AppState
  var body: some View {
    let off = Discover.blocked.intersection(app.discoverSources.map(\.url)).count
    Page("內容與規則") {
      ListPage {
        MineGroup {
          MineRow("notes", "淨化規則", "\(ReplaceRules.all.filter(\.enabled).count) 條") { Nav.push { ReplaceRulesView() } }
          MineRow("format_list_numbered", "TXT 目錄規則") { Nav.push { TxtTocRulesView() } }
          MineRow("explore_outlined", "綜合發現", off == 0 ? "" : "關閉 \(off) 個書源") { Nav.push { DiscoverSettings() } }
          MineRow("travel_explore_outlined", "瀏覽器", AdBlocker.on ? "去廣告" : "") { Nav.push { BrowserSettings() } }
        }.padding(.top, 8)
      }
    }
  }
}

func sizeText(_ b: Int) -> String { b > 1 << 30 ? String(format: "%.2f GB", Double(b) / 1_073_741_824) : b > 1 << 20 ? String(format: "%.1f MB", Double(b) / 1_048_576) : "\(b / 1024) KB" }

struct RadioRow: View {
  @Environment(\.cs) private var cs
  let title: String, on: Bool
  var subtitle: String?
  let tap: () -> Void
  var body: some View { ListRow(icon: on ? "radio_button_checked" : "radio_button_unchecked", iconColor: on ? cs.accent : nil, title: title, subtitle: subtitle, tap: tap) }
}

/// 本週閱讀長條
private struct WeekCard: View {
  @Environment(\.cs) private var cs
  @EnvironmentObject var app: AppState
  var body: some View {
    let c = Calendar.current, days = ReadingStats.shared.snapshot.days
    let today = (c.component(.weekday, from: Date()) + 5) % 7
    let s = (0..<7).map { days[ReadingStats.key(c.date(byAdding: .day, value: $0 - today, to: Date())!)]?.seconds ?? 0 }
    let sum = s.reduce(0, +), top = max(s.max() ?? 1, 1), h = sum / 3600, m = sum % 3600 / 60, streak = ReadingStats.shared.streak
    let hot = cs.heroBg.luminance < 0.3 ? CS.amber : cs.accent
    Button { Nav.push { StatsView() } } label: {
      VStack(alignment: .leading, spacing: 12) {
        HStack(alignment: .top) {
          VStack(alignment: .leading, spacing: 2) {
            Text(tr("本週閱讀")).fs(12).tracking(2).fg(cs.heroFg.alpha(0.72))
            Text(tr(h > 0 ? "\(h) 小時 \(m) 分" : "\(m) 分鐘")).serif(24).fg(cs.heroFg)
          }
          Spacer()
          if streak > 0 { Text(tr("連續 \(streak) 天")).fs(12, .semibold).fg(hot).padding(.horizontal, 10).padding(.vertical, 4).background(hot.alpha(0.18).color, in: Capsule()) }
        }
        HStack(alignment: .bottom, spacing: 0) {
          ForEach(0..<7) { i in
            VStack(spacing: 6) {
              RoundedRectangle(cornerRadius: 6).fill((i == today ? hot : cs.heroFg.alpha(0.28)).color).frame(width: 22, height: 6 + 46 * CGFloat(s[i]) / CGFloat(top))
              Text(["一", "二", "三", "四", "五", "六", "日"][i]).fs(10).fg(cs.heroFg.alpha(0.75))
            }.frame(maxWidth: .infinity)
          }
        }.frame(height: 76, alignment: .bottom)
      }.padding(16).background(cs.heroBg.color, in: RoundedRectangle(cornerRadius: 20))
    }.buttonStyle(.plain).padding(EdgeInsets(top: 4, leading: 16, bottom: 14, trailing: 16))
  }
}

// MARK: - 外觀

struct AppearanceView: View {
  @Environment(\.cs) private var cs
  @EnvironmentObject var app: AppState
  var body: some View {
    let custom = Prefs.shared.map("customPalette")
    Page("外觀與配色") {
      ListPage {
        SectionTitle("配色")
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(alignment: .top, spacing: 12) {
            swatch(.paper, !Palette.usesCustom && !Palette.plain) { base("paper") }
            swatch(Palette.samples[0], !Palette.usesCustom && Palette.plain) { base("plain") }
            if !custom.isEmpty {
              swatch(.custom(custom), Palette.usesCustom) { if Palette.usesCustom { Nav.push { PaletteEditor() } } else { Prefs.shared.set("useCustomPalette", true) } }
            }
            Button { Nav.push { PaletteEditor() } } label: {
              VStack(spacing: 6) {
                Icon(custom.isEmpty ? "add" : "palette_outlined").fg(cs.soft).frame(width: 64, height: 60).overlay { RoundedRectangle(cornerRadius: 16).stroke(cs.line.color) }
                Text(tr(custom.isEmpty ? "自訂" : "編輯自訂")).fs(12)
              }
            }.buttonStyle(.plain)
          }.padding(.horizontal, 16).padding(.vertical, 2)
        }
        Segmented(items: [("system", "跟隨系統"), ("light", "日間"), ("dark", "夜間")], value: Binding(get: { Prefs.shared.string("themeMode") }, set: { Prefs.shared.set("themeMode", $0) })).padding(16)
        GroupCard {
          PrefSwitch("play_circle_outline", "書架顯示「繼續閱讀」卡片", "書架最上方的大卡片", key: "showContinueCard")
          PrefSwitch("auto_stories_outlined", "開書動畫", "從書架打開時，封面像書一樣翻開", key: "bookOpenAnim")
        }
        SectionTitle("閱讀紀錄與書架")
        GroupCard {
          PrefSwitch("library_add_outlined", "退出時詢問加入書架", key: "askAddToShelf")
          PrefSwitch("visibility_off_outlined", "無痕模式", "不留閱讀紀錄、不算進統計", key: "incognito")
        }
      }
    }
  }
  private func base(_ k: String) {
    Prefs.shared.set("basePalette", k)
    Prefs.shared.set("useCustomPalette", false)
  }
  private func swatch(_ p: Palette, _ on: Bool, _ f: @escaping () -> Void) -> some View {
    let s = cs.dark ? p.night : p.day
    return Button(action: f) {
      VStack(spacing: 6) {
        VStack(alignment: .leading, spacing: 5) {
          Capsule().fill(s.ink.color).frame(width: 34, height: 8)
          RoundedRectangle(cornerRadius: 6).fill(s.card.color)
          Capsule().fill(s.accent.color).frame(width: 20, height: 8)
        }.padding(8).frame(width: 64, height: 60).background(s.bg.color, in: RoundedRectangle(cornerRadius: 16)).overlay { RoundedRectangle(cornerRadius: 16).stroke((on ? cs.accent : cs.line).color, lineWidth: on ? 2.5 : 1) }
        Text(tr(p.name)).fs(12, on ? .heavy : .medium)
      }
    }.buttonStyle(.plain)
  }
}

struct PaletteEditor: View {
  @Environment(\.cs) private var cs
  @State private var m: [String: Any] = {
    let s = Prefs.shared.map("customPalette")
    return s.isEmpty ? PaletteEditor.start(.base) : s
  }()
  @State private var night = false

  private static let rows: [(k: String, name: String, hint: String)] = [
    ("accent", "主色", "按鈕、進度條、選取狀態"), ("bg", "背景", "整個畫面的底色"), ("card", "卡片", "書籍卡片、設定群組"), ("ink", "文字", "標題與內文"),
    ("nav", "下方導覽列", "書架、發現、訂閱…那排膠囊"), ("hero", "繼續閱讀卡片", "書架最上方的大卡片"),
  ]
  static func start(_ p: Palette) -> [String: Any] { ["accent": Int(p.day.accent.v), "bg": Int(p.day.bg.v), "card": Int(p.day.card.v), "ink": Int(p.day.ink.v)] }
  private func key(_ k: String) -> String { night ? "n" + k.prefix(1).uppercased() + k.dropFirst() : k }
  private func color(_ k: String) -> RGB {
    let p = Palette.custom(m), s = night ? p.night : p.day
    switch k {
    case "accent": return s.accent
    case "bg": return s.bg
    case "card": return s.card
    case "nav": return s.nav ?? s.ink
    case "hero": return s.hero ?? s.ink
    default: return s.ink
    }
  }

  var body: some View {
    Page("自訂配色") {
      Button(tr("套用")) {
        Prefs.shared.set("customPalette", m)
        Prefs.shared.set("useCustomPalette", true)
        Nav.pop()
      }.buttonStyle(FilledStyle(height: 38)).padding(.trailing, 8)
    } content: {
      ListPage {
        VStack(alignment: .leading, spacing: 12) {
          HStack(spacing: 12) {
            preview(false)
            preview(true)
          }
          Segmented(items: [(false, "日間"), (true, "夜間")], icons: ["light_mode_outlined", "dark_mode_outlined"], value: $night).padding(.top, 4)
          GroupCard(margin: 0) {
            ForEach(Self.rows, id: \.k) { r in
              let optional = r.k == "nav" || r.k == "hero", auto = m[key(r.k)] == nil
              Button { ColorPicker.show(color(r.k), (night ? "夜間" : "日間") + r.name) { m[key(r.k)] = Int($0.v) } } label: {
                HStack(spacing: 16) {
                  dot(color(r.k), 32)
                  VStack(alignment: .leading, spacing: 3) {
                    Text(tr(r.name)).fs(16, .semibold)
                    Text(tr(optional && auto ? "\(r.hint)（自動：跟文字色一樣）" : night && auto ? "自動（依日間配色推算）" : r.hint)).fs(12).fg(cs.soft).multilineTextAlignment(.leading)
                  }.frame(maxWidth: .infinity, alignment: .leading)
                  Text(color(r.k).hex).font(.system(size: 13, design: .monospaced)).fg(cs.soft)
                  if night || optional, !auto { IconButton("restart_alt", "改回自動", size: 20) { m[key(r.k)] = nil } } else { Icon("chevron_right").fg(cs.soft) }
                }.padding(.horizontal, 18).padding(.vertical, 9).frame(minHeight: 60).contentShape(Rectangle())
              }.buttonStyle(Press())
            }
          }
          SectionLabel("從範本開始").padding(.top, 8)
          Wrap { ForEach(Palette.samples) { p in Button { m = Self.start(p) } label: { HStack(spacing: 8) { dot(p.day.accent, 16); Text(tr(p.name)).fs(14, .medium) }.padding(.horizontal, 12).frame(height: 34).background(cs.card.color, in: RoundedRectangle(cornerRadius: 10)).overlay { RoundedRectangle(cornerRadius: 10).stroke(cs.line.color) } }.buttonStyle(.plain) } }
          Text(tr("文字和背景對比要夠，看久才不累。")).fs(12).fg(cs.soft)
        }.padding(.horizontal, 16)
      }
    }
  }
  private func dot(_ c: RGB, _ s: CGFloat) -> some View { Circle().fill(c.color).frame(width: s, height: s).overlay { Circle().stroke(cs.line.color) } }

  /// 迷你書架
  private func preview(_ n: Bool) -> some View {
    let p = Palette.custom(m), s = n ? p.night : p.day, on = n == night
    return VStack(alignment: .leading, spacing: 0) {
      Text(tr(n ? "夜間" : "日間")).fs(10, .bold).fg(s.soft)
      Text(tr("今天讀點什麼？")).fs(13, .heavy).fg(s.ink).padding(.top, 4)
      HStack(spacing: 8) {
        RoundedRectangle(cornerRadius: 3).fill(s.deep.color).frame(width: 22, height: 30)
        VStack(alignment: .leading, spacing: 5) {
          Capsule().fill(s.ink.color).frame(width: 54, height: 7)
          Capsule().fill(s.soft.color).frame(width: 34, height: 5)
          ThinProgress(value: 0.4, color: s.accent, track: s.deep)
        }
      }.padding(8).background(s.card.color, in: RoundedRectangle(cornerRadius: 10)).padding(.top, 8)
      Spacer()
      HStack(spacing: 6) { ForEach(0..<3) { _ in RoundedRectangle(cornerRadius: 4).fill(s.deep.color).frame(height: 40) } }
      Text(tr("開始閱讀")).fs(10, .bold).foregroundStyle(.white).frame(maxWidth: .infinity).frame(height: 22).background(s.accent.color, in: Capsule()).padding(.top, 8)
    }.padding(12).frame(height: 210).background(s.bg.color, in: RoundedRectangle(cornerRadius: 18)).overlay { RoundedRectangle(cornerRadius: 18).stroke((on ? cs.accent : cs.line).color, lineWidth: on ? 2.5 : 1) }
      .onTapGesture { night = n }
  }
}

/// 選顏色：常用色、色相／飽和／亮度、色碼
struct ColorPicker: View {
  @Environment(\.cs) private var cs
  let title: String
  let done: (RGB) -> Void
  @State private var h: Double
  @State private var s: Double
  @State private var v: Double
  @State private var hex: String

  private static let swatches: [UInt32] = [
    0xF7F8FA, 0xFFFFFF, 0xF3EEE5, 0xFFF6F7, 0xF4F6F2, 0xEEF3FA, 0xFDF6E3, 0xE8E4DA, 0x15181E, 0x2B2B2B, 0x3C3A36, 0x1F2A44, 0x0E1014, 0x1C1A17, 0x26302B, 0x4A4458,
    0x2F6FED, 0x0A84FF, 0x2E7D5B, 0x34A853, 0xDC5A7A, 0xE0457B, 0x6E56CF, 0xAF52DE, 0xB5452F, 0xE07A5F, 0xF29D38, 0xC9A227, 0x00A6A6, 0x5B8C85, 0x8D6E63, 0x607D8B,
  ].map { 0xFF00_0000 | $0 }

  @MainActor static func show(_ c: RGB, _ t: String = "選擇顏色", _ f: @escaping (RGB) -> Void) { Sheet.show { ColorPicker(c, t, f) } }
  init(_ c: RGB, _ t: String, _ f: @escaping (RGB) -> Void) {
    title = t
    done = f
    let x = c.hsv
    _h = State(initialValue: x.h)
    _s = State(initialValue: x.s)
    _v = State(initialValue: x.v)
    _hex = State(initialValue: c.hex)
  }
  private var color: RGB { .hsv(h, s, v) }
  private func set(_ c: RGB, text: Bool = true) {
    (h, s, v) = c.hsv
    if text { hex = c.hex }
  }

  var body: some View {
    VStack(spacing: 14) {
      HStack(spacing: 14) {
        RoundedRectangle(cornerRadius: 14).fill(color.color).frame(width: 52, height: 52).overlay { RoundedRectangle(cornerRadius: 14).stroke(cs.line.color) }
        Text(tr(title)).fs(16, .bold).frame(maxWidth: .infinity, alignment: .leading)
        TextField("#", text: $hex).font(.system(size: 15, design: .monospaced)).multilineTextAlignment(.center).frame(width: 110, height: 40).background(cs.deep.color, in: RoundedRectangle(cornerRadius: 12)).autocorrectionDisabled()
          .onChange(of: hex) { t in
            let x = t.replacingOccurrences(of: "#", with: "")
            if x.count == 6, let n = UInt32(x, radix: 16), 0xFF00_0000 | n != color.v { set(RGB(0xFF00_0000 | n), text: false) }
          }
      }
      Wrap(spacing: 10, run: 10) { ForEach(Self.swatches, id: \.self) { x in Circle().fill(RGB(x).color).frame(width: 34, height: 34).overlay { Circle().stroke((color.v == x ? cs.accent : cs.line).color, lineWidth: color.v == x ? 3 : 1) }.onTapGesture { set(RGB(x)) } } }
      bar("色相", $h, 360, (0...6).map { .hsv(Double($0) * 60, 1, 1) })
      bar("飽和", $s, 1, [.hsv(h, 0, v), .hsv(h, 1, v)])
      bar("亮度", $v, 1, [.black, .hsv(h, s, 1)])
      Button(tr("確定")) { let c = color; Nav.close { done(c) } }.buttonStyle(FilledStyle(wide: true))
    }.padding(EdgeInsets(top: 0, leading: 20, bottom: 16, trailing: 20))
  }
  private func bar(_ t: String, _ b: Binding<Double>, _ mx: Double, _ c: [RGB]) -> some View {
    HStack {
      Text(tr(t)).fs(13).frame(width: 44, alignment: .leading)
      GeometryReader { g in
        let w = g.size.width - 22
        ZStack(alignment: .leading) {
          LinearGradient(colors: c.map(\.color), startPoint: .leading, endPoint: .trailing).frame(height: 14).clipShape(Capsule())
          Circle().fill(.white).frame(width: 22, height: 22).shadow(radius: 2).offset(x: w * b.wrappedValue / mx)
        }.frame(maxHeight: .infinity).contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 0).onChanged {
          b.wrappedValue = min(max(($0.location.x - 11) / w, 0), 1) * mx
          hex = color.hex
        })
      }.frame(height: 32)
    }
  }
}

// MARK: - 字體

struct FontView: View {
  @Environment(\.cs) private var cs
  @EnvironmentObject var app: AppState
  var body: some View {
    let fonts = CustomFonts.all, r = Prefs.shared.string("readerFont"), a = Prefs.shared.string("appFont"), size = Prefs.shared.num("fontSize"), line = Prefs.shared.num("lineHeight")
    Page("字體設定") {
      ListPage {
        SectionTitle("字體預覽")
        Text(tr("春眠不覺曉，處處聞啼鳥。夜來風雨聲，花落知多少。")).font(font(r, min(max(size, 14), 28))).lineSpacing(size * (line - 1.2)).padding(18).frame(maxWidth: .infinity, alignment: .leading)
          .background(cs.card.color, in: RoundedRectangle(cornerRadius: 20)).padding(.horizontal, 16)
        SectionTitle("閱讀字體")
        GroupCard {
          RadioRow(title: "系統字體", on: CustomFonts.usable(r) == nil) { Prefs.shared.set("readerFont", "") }
          ForEach(fonts) { f in
            HStack(spacing: 0) {
              pick(f, r == f.family) { CustomFonts.pick(f, "readerFont") }
              IconButton("delete_outline", "刪除", size: 20) { Dialog.confirm("刪除字體「\(f.name)」？", ok: "刪除") { CustomFonts.remove(f) } }.padding(.trailing, 8)
            }
          }
          ListRow(icon: "add_circle_outline", iconColor: cs.accent, title: "匯入自訂字體", titleColor: cs.accent, subtitle: "支援 TTF／OTF／TTC 字體檔") { CustomFonts.choose("readerFont") }
        }
        if !fonts.isEmpty {
          SectionTitle("介面字體")
          GroupCard {
            RadioRow(title: "系統預設", on: CustomFonts.usable(a) == nil) { Prefs.shared.set("appFont", "") }
            ForEach(fonts) { f in pick(f, a == f.family) { CustomFonts.pick(f, "appFont") } }
          }
        }
        SectionTitle("預設閱讀排版")
        GroupCard {
          slider("字級", "fontSize", 12...36, 1) { "\(Int($0))" }
          slider("行距", "lineHeight", 1.2...2.8, 0.1) { String(format: "%.1f", $0) }
        }
      }
    }
  }
  private func font(_ f: String, _ s: CGFloat) -> Font { CustomFonts.font(f, s) ?? .system(size: s) }
  private func pick(_ f: CustomFont, _ on: Bool, _ tap: @escaping () -> Void) -> some View {
    let ok = FontFiles.has(f.family)
    return Button(action: tap) {
      HStack(spacing: 16) {
        Icon(on && ok ? "radio_button_checked" : "radio_button_unchecked").fg(on && ok ? cs.accent : cs.soft)
        Text(f.name).font(font(f.family, 16)).lineLimit(1)
        if !ok { Text(tr("缺檔，點一下重新匯入")).fs(12).fg(cs.soft) }
        Spacer()
      }.padding(.horizontal, 18).frame(minHeight: 56).contentShape(Rectangle())
    }.buttonStyle(Press())
  }
  private func slider(_ t: String, _ k: String, _ r: ClosedRange<Double>, _ step: Double, _ f: (Double) -> String) -> some View {
    HStack(spacing: 8) {
      Text(tr(t)).frame(width: 40, alignment: .leading)
      YDSlider(value: Binding(get: { Prefs.shared.num(k) }, set: { Prefs.shared.set(k, ($0 * 10).rounded() / 10) }), range: r, step: step)
      Text(f(Prefs.shared.num(k))).frame(width: 36, alignment: .trailing)
    }.padding(.horizontal, 18).padding(.vertical, 8)
  }
}

// MARK: - 備份

struct BackupView: View {
  @Environment(\.cs) private var cs
  @EnvironmentObject var app: AppState
  @State private var busy = false
  @State private var done = 0.0
  @State private var size: Int?

  private func sizeNote(_ t: String, _ n: Int?) -> String { n.map { $0 > 0 ? "\(t)・\(sizeText($0))" : "\(t)・目前沒有" } ?? t }

  var body: some View {
    Page("備份與同步") {
      ListPage {
        if busy {
          if done > 0 { ProgressView(value: done).progressViewStyle(.linear) } else { ProgressView().progressViewStyle(.linear) }
        }
        SectionTitle("備份內容")
        GroupCard {
          SwitchRow(icon: "folder_outlined", title: "匯入的檔案", subtitle: sizeNote("本機書、字體、複刻聲音、開屏圖片", size), on: Binding(get: { Prefs.shared.bool("backupFiles") }, set: { Prefs.shared.set("backupFiles", $0) }))
        }
        SectionTitle("iCloud 雲碟／檔案")
        GroupCard {
          ListRow(icon: "cloud_upload_outlined", title: "完整備份到 iCloud 雲碟", subtitle: "ZIP 壓縮封裝：含書源、書架、登入資訊、Cookie、設定與已替換章節，請勿公開分享", lines: 3) {
            work { let u = try await app.backupFile(tell); Files.save(file: u) { app.show("已儲存備份") }; return nil }
          }
          ListRow(icon: "cloud_download_outlined", title: "從 iCloud 雲碟還原", subtitle: "選擇 .zip 或舊版 .json 備份檔，與目前資料合併") {
            Files.pick([.zip, .json]) { l in if let u = l.first { work { try await app.restore(file: u, tell) } } }
          }
          SwitchRow(icon: "save_outlined", title: "自動備份", subtitle: "存到 檔案 App →「我的 iPhone」→「閱多」，不含匯入的檔案", on: Binding(get: { Prefs.shared.bool("autoBackup") }, set: { v in
            Prefs.shared.set("autoBackup", v)
            if v { app.autoBackup(now: true) }
          }))
        }
        SectionTitle("WebDAV 同步")
        GroupCard {
          let u = Prefs.shared.string("webdavUrl")
          ListRow(icon: "cloud_outlined", title: "伺服器", subtitle: u.isEmpty ? "尚未設定（堅果雲、Nextcloud…）" : u, lines: 1, trailing: { Icon("chevron_right") }) { server() }
          ListRow(icon: "backup_outlined", title: "完整備份到雲端", subtitle: "ZIP 壓縮：含書源、書架、登入資訊、Cookie、設定與已替換章節") { dav { d in
            let u = try await app.backupFile(tell)
            defer { try? FileManager.default.removeItem(at: u) }
            done = 0
            try await d.backup(u)
            return "備份完成"
          } }
          ListRow(icon: "settings_backup_restore", title: "從雲端還原", subtitle: "與目前資料合併") { dav { try await app.restore(file: try await $0.download(), tell) } }
          ListRow(icon: "settings_backup_restore", title: "從舊版（Flutter）的雲端備份還原", subtitle: "新版另存一份，不會蓋掉舊版的備份") { dav { try await app.restore(try await $0.restoreOld()) } }
          PrefSwitch("sync", "同步閱讀進度", key: "syncProgress")
        }
      }
    }.disabled(busy).task { await measure() }
  }

  private func measure() async {
    let b = app.books
    size = await Task.detached { UserFiles.size(UserFiles.imported(b)) }.value
  }
  private var tell: @Sendable (Double) -> Void { { p in Task { @MainActor in if p >= done + 0.01 || p >= 1 { done = p } } } }

  private func work(_ f: @escaping () async throws -> String?) {
    busy = true
    done = 0
    // 檔案多時要一陣子，別讓螢幕自動鎖定中斷
    UIApplication.shared.isIdleTimerDisabled = true
    Task {
      defer {
        UIApplication.shared.isIdleTimerDisabled = false
        Task { await measure() }
      }
      do { if let m = try await f() { app.show(m) } } catch { app.show("失敗：\(error.localizedDescription)") }
      busy = false
    }
  }
  private func dav(_ f: @escaping (WebDAV) async throws -> String?) {
    guard let d = WebDAV.saved else { return app.show("請先設定 WebDAV") }
    work { try await f(d) }
  }
  private final class Form: ObservableObject {
    @Published var url = Prefs.shared.string("webdavUrl")
    @Published var user = Prefs.shared.string("webdavUser")
    @Published var pass = Prefs.shared.string("webdavPass")
  }
  private struct FormView: View {
    @ObservedObject var f: Form
    var body: some View {
      VStack(spacing: 10) {
        Labeled("伺服器網址") { TextField("https://dav.jianguoyun.com/dav/", text: $f.url).keyboardType(.URL) }
        Labeled("帳號") { TextField("", text: $f.user) }
        Labeled("密碼（堅果雲請用應用密碼）") { SecureField("", text: $f.pass) }
      }.textInputAutocapitalization(.never).autocorrectionDisabled()
    }
  }
  private func server() {
    let f = Form()
    Dialog.show("WebDAV 設定", actions: [.init(title: "取消"), .init(title: "儲存並測試", filled: true) {
      Prefs.shared.merge(["webdavUrl": f.url.trimmed, "webdavUser": f.user.trimmed, "webdavPass": f.pass])
      dav { try await $0.check(); return "連線成功" }
    }]) { FormView(f: f) }
  }
}

// MARK: - 關於

struct AboutView: View {
  @Environment(\.cs) private var cs
  @EnvironmentObject var app: AppState
  @State private var bytes: Int?
  private let repo = "https://github.com/snowyen0909/YueDuo"

  var body: some View {
    Page("關於・日誌") {
      ListPage {
        SectionTitle("資料")
        GroupCard {
          ListRow(icon: "cookie_outlined", title: "Cookie 管理", trailing: { Icon("chevron_right") }) { Nav.push { CookieView() } }
          ListRow(icon: "cleaning_services_outlined", title: "清除離線快取", trailing: { Text(bytes.map(sizeText) ?? "").fs(14) }) {
            Task {
              await ChapterStore.shared.clearAll(keep: app.books)
              bytes = 0
              app.show("已清除")
            }
          }
          ListRow(icon: "receipt_long_outlined", title: "日誌", subtitle: "朗讀、聽書、影片、書源 JS 的執行紀錄", trailing: { Icon("chevron_right") }) { Nav.push { LogView() } }
          ListRow(icon: "speed", title: "效能", subtitle: "各步驟花的時間", trailing: { Icon("chevron_right") }) { Nav.push { PerfView() } }
        }
        SectionTitle("關於")
        GroupCard {
          ListRow(icon: "auto_stories", iconColor: cs.accent, title: "閱多（YueDuo）", subtitle: "相容 Legado 與 Aidoku 書源 · GPL-3.0", trailing: { Icon("open_in_new", 18) }) { UIApplication.shared.open(URL(string: repo)!) }
          ListRow(icon: "new_releases_outlined", title: "版本", trailing: { Text("\(versionText)（\(appBuild)）").fs(14) })
          ListRow(icon: "code_outlined", title: "開源專案與參考致謝", subtitle: "Legado、legado-ios、Aidoku、VeneraX 等", trailing: { Icon("chevron_right") }) { credits() }
          ListRow(icon: "balance_outlined", title: "開源協議", subtitle: "GNU GPL-3.0 與第三方套件授權", trailing: { Icon("chevron_right") }) {
            Dialog.message("開源協議（GPL-3.0）", tr("本專案依 GNU General Public License v3.0（GPL-3.0）授權開源。\n\n・可自由使用、研究、修改與散布原始碼。\n・公開散布修改後的衍生版本時，須維持 GPL-3.0 授權並保留原始版權聲明。\n・本軟體按「現狀」提供，不附帶任何擔保。\n\n完整授權全文請見專案根目錄 LICENSE 檔案。"))
          }
          ListRow(icon: "gavel_outlined", title: "免責協議", trailing: { Icon("chevron_right") }) { Nav.push { DisclaimerView(blocking: false) } }
        }
      }
    }.task { bytes = await Task.detached { ChapterStore.totalBytes() }.value }
  }
  private func credits() {
    let t = """
      專案位址：
      \(repo)

      參考項目：
      ・gedoor/legado（GPL-3.0）
      ・Aminark/legado-ios
      ・Aidoku/Aidoku（MIT）
      ・Kyosee/VeneraX
      ・CHANG-JUI-LIN/Yuedu-reader（MPL-2.0）
      ・autobcb/read、autobcb/qysg

      第三方開源元件：
      ・SwiftSoup（MIT）、Kanna（MIT）
      ・WasmKit（MIT）、swift-system（Apache-2.0）
      ・ZIPFoundation（MIT）
      ・OpenCC 字典（Apache-2.0）
      ・Material Icons（Apache-2.0）
      """
    Dialog.show("開源專案與參考致謝", actions: [.init(title: "複製網址") { UIPasteboard.general.string = repo; app.show("已複製專案網址") }, .init(title: "關閉", filled: true)]) { Text(t).fs(13).lineSpacing(5).textSelection(.enabled) }
  }
}

struct LogView: View {
  @Environment(\.cs) private var cs
  @EnvironmentObject var app: AppState
  @State private var lines = Log.all
  var body: some View {
    Page("日誌") {
      IconButton("copy", "複製") { UIPasteboard.general.string = lines.joined(separator: "\n"); app.show("已複製") }
      IconButton("delete_outline", "清除") { Log.clear(); lines = [] }
    } content: {
      if lines.isEmpty { EmptyHint(icon: "receipt_long_outlined", title: "還沒有日誌") } else {
        ScrollView { LazyVStack(alignment: .leading, spacing: 8) { ForEach(lines.indices.reversed(), id: \.self) { Text(lines[$0]).font(.system(size: 11.5, design: .monospaced)).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) } }.padding(16) }
      }
    }
  }
}

struct CookieView: View {
  @Environment(\.cs) private var cs
  @EnvironmentObject var app: AppState
  @State private var all: [(String, String)] = []
  var body: some View {
    Page("Cookie 管理") {
      IconButton("add", "新增") { Dialog.prompt("網址", hint: "https://…") { u in edit(u, "") } }
    } content: {
      if all.isEmpty { EmptyHint(icon: "cookie_outlined", title: "沒有 Cookie", message: "登入書源或在瀏覽器登入網站後會出現在這裡") } else {
        ListPage {
          GroupCard { ForEach(all, id: \.0) { d, c in SwipeDelete { CookieStore.shared.remove("https://\(d)"); load() } content: { ListRow(title: d, subtitle: c, trailing: { Icon("chevron_right") }) { edit("https://\(d)", c) } } } }.padding(.top, 8)
        }
      }
    }.onAppear(perform: load)
  }
  private func load() {
    all = CookieStore.shared.export().compactMap { k, v in (v as? [String: String]).map { (k, CookieStore.format($0)) } }.filter { !$0.1.isEmpty }.sorted { $0.0 < $1.0 }
  }
  private func edit(_ u: String, _ c: String) { editCookie(u, c, load) }
}
@MainActor
func editCookie(_ url: String, _ c: String? = nil, _ f: @escaping () -> Void = {}) {
  Dialog.prompt("編輯 Cookie", c ?? CookieStore.shared.get(url), hint: "a=1; b=2", ok: "儲存", allowEmpty: true) {
    if $0.isEmpty { CookieStore.shared.remove(url) } else { CookieStore.shared.replace(url, $0) }
    f()
  }
}
