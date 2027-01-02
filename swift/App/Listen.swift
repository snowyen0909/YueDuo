import SwiftUI
import UIKit

// MARK: - 高亮外觀

enum SpeakStyle {
  static let colors: [(value: Int, name: String)] = [(0, "跟隨紙色"), (0xFF25_63EB, "靛藍"), (0xFFB4_5309, "琥珀"), (0xFF0F_766E, "松綠"), (0xFFBE_123C, "胭脂"), (0xFF7C_3AED, "紫藤")]
  static var kind: String { filled(Prefs.shared.string("ttsHighlightStyle")) ?? "text" }
  static var value: Int { Prefs.shared.int("ttsHighlightColor") }
  static func color(_ cs: CS) -> RGB { value == 0 ? cs.accent : RGB(UInt32(truncatingIfNeeded: value)) }
  static var summary: String {
    if kind == "off" { return "關閉" }
    return (kind == "box" ? "底色塊" : "文字變色") + " · " + (colors.first { $0.value == value }?.name ?? "自訂")
  }
}

struct HighlightSheet: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  @MainActor static func show() { Sheet.show { HighlightSheet() } }
  var body: some View {
    let p = Prefs.shared
    VStack(alignment: .leading, spacing: 14) {
      Text(tr("朗讀高亮")).fs(18, .bold)
      Segmented(items: [("text", "文字變色"), ("box", "底色塊"), ("off", "關閉")], value: Binding(get: { SpeakStyle.kind }, set: { p.set("ttsHighlightStyle", $0) }))
      if SpeakStyle.kind != "off" {
        Text(tr("高亮顏色")).fs(13).fg(cs.soft)
        Wrap(spacing: 10, run: 10) {
          ForEach(SpeakStyle.colors, id: \.value) { c in
            let on = SpeakStyle.value == c.value
            Button { p.set("ttsHighlightColor", c.value) } label: {
              HStack(spacing: 6) {
                Circle().fill((c.value == 0 ? cs.accent : RGB(UInt32(c.value))).color).frame(width: 16, height: 16)
                Text(tr(c.name)).fs(14, .medium)
              }.fg(on ? cs.bg : cs.ink).padding(.horizontal, 12).frame(height: 34).background((on ? cs.ink : cs.card).color, in: RoundedRectangle(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).stroke((on ? cs.ink : cs.line).color, lineWidth: 1) }
            }.buttonStyle(.plain)
          }
        }
      }
    }.padding(EdgeInsets(top: 0, leading: 20, bottom: 20, trailing: 20)).frame(maxWidth: .infinity, minHeight: 210, alignment: .topLeading)
  }
}
/// 設定頁與聽書面板共用的「文字變色 · 靛藍」
struct HighlightSummary: View {
  @Environment(\.cs) private var cs
  var body: some View {
    HStack(spacing: 6) {
      Circle().fill(SpeakStyle.color(cs).color).frame(width: 10, height: 10)
      Text(tr(SpeakStyle.summary)).fs(13).fg(cs.soft).lineLimit(1).fixedSize()
      Icon("chevron_right", 18).fg(cs.soft)
    }
  }
}

// MARK: - 定時

@MainActor
func sleepSheet(long: Bool = false) {
  let a = ReadAloud.shared
  sleepSheet(long: long, end: "唸完這一章", a.sleepAt, a.sleepAtChapterEnd) { a.sleep(minutes: $0, chapterEnd: $1) }
}
@MainActor
func sleepSheet(long: Bool, end: String, _ at: Date?, _ atEnd: Bool, _ set: @escaping (Int?, Bool) -> Void) {
  let l: [(String, Int?, Bool)] =
    [("不開啟", nil, false), ("15 分鐘", 15, false), ("30 分鐘", 30, false), ("45 分鐘", 45, false), ("60 分鐘", 60, false)] + (long ? [("90 分鐘", 90, false)] : []) + [(end, nil, true)]
  Sheet.show {
    VStack(spacing: 0) {
      Text(tr("定時關閉")).fs(17, .bold).padding(.bottom, 8)
      ForEach(l, id: \.0) { x in
        let on = x.2 ? atEnd : x.1 == nil && at == nil && !atEnd
        ListRow(title: x.0, trailing: { if on { Icon("check") } }) { Nav.close { set(x.1, x.2) } }
      }
    }.padding(.bottom, 8)
  }
}

// MARK: - 朗讀頁

struct ListenPage: View {
  @EnvironmentObject private var app: AppState
  @ObservedObject private var aloud = ReadAloud.shared
  let fromReader: Bool

  @MainActor static func open(fromReader: Bool) { Nav.cover { ListenPage(fromReader: fromReader) } }

  private let fg = RGB.white, blue = RGB(0xFF7C_B8FF), base = RGB(0xFF2B_3544)

  var body: some View {
    GeometryReader { g in
      let b = aloud.book ?? Book()
      ZStack {
        base.color.ignoresSafeArea()
        BookCover(book: b, width: 300, radius: 0).scaleEffect(max(g.size.width / 300, g.size.height / 414) * 1.2).blur(radius: 40).frame(width: g.size.width, height: g.size.height).clipped().ignoresSafeArea()
        LinearGradient(colors: [.black.opacity(0.45), base.alpha(0.82).color, RGB(0xFF1C_232E).color], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
        content(b, g.size).frame(maxWidth: 560)
      }
    }.background(base.color.ignoresSafeArea())
      .onChange(of: aloud.active) { on in if !on { Nav.close() } }
  }

  private func content(_ b: Book, _ z: CGSize) -> some View {
    let w = min(max(z.width > 700 ? 240 : z.width * 0.52, 140), min(260, z.height * 0.3))
    return VStack(spacing: 0) {
      HStack {
        IconButton("keyboard_arrow_down", "收起", size: 30, color: fg) { Nav.close() }
        Spacer()
        IconButton("tune", "聽書設定", color: fg) { settings() }
      }.padding(.horizontal, 6)
      VStack(alignment: .leading, spacing: 4) {
        Text(aloud.title).fs(21, .bold).fg(fg).lineLimit(2)
        Text(b.name).fs(14).fg(fg.alpha(0.62)).lineLimit(1)
      }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 24)
      Spacer(minLength: 8)
      BookCover(book: b, width: w, radius: 14).shadow(color: .black.opacity(0.38), radius: 20, y: 12)
      who.padding(.top, 16)
      Text(aloud.loading ? tr("載入下一章…") : aloud.sentence.trimmed).fs(15).lineSpacing(4).fg(fg.alpha(0.85)).multilineTextAlignment(.center).lineLimit(3)
        .frame(maxWidth: .infinity).frame(height: 70).padding(.horizontal, 32)
      Spacer(minLength: 8)
      HStack(spacing: 10) {
        ThinProgress(value: aloud.progress, color: fg, track: fg.alpha(0.18))
        Text("\(aloud.chapter + 1)/\(aloud.chapters.count) " + tr("章")).fs(12).fg(fg.alpha(0.62))
      }.padding(.horizontal, 28)
      HStack(spacing: 0) {
        sleepAction
        action("speed", String(format: "%.1f×", speed)) { settings() }
        action("format_list_bulleted", "章節") { chapterSheet() }
        action("article_outlined", "原文") { openText() }
      }.padding(.top, 18).padding(.horizontal, 8)
      HStack(spacing: 32) {
        IconButton("skip_previous_rounded", "上一章", size: 34, color: fg) { aloud.jump(aloud.chapter - 1) }.disabled(aloud.chapter <= 0)
        Button { aloud.toggle() } label: {
          ZStack {
            Circle().stroke(fg.alpha(0.5).color, lineWidth: 2)
            if aloud.loading { Spinner(size: 74, width: 2) }
            Icon(aloud.paused ? "play_arrow_rounded" : "pause_rounded", 40).fg(fg)
          }.frame(width: 78, height: 78).contentShape(Circle())
        }.buttonStyle(.plain).accessibilityLabel(tr(aloud.paused ? "繼續" : "暫停"))
        IconButton("skip_next_rounded", "下一章", size: 34, color: fg) { aloud.jump(aloud.chapter + 1) }.disabled(aloud.chapter + 1 >= aloud.chapters.count)
      }.padding(.top, 22)
      Button { VoicePicker.show() } label: {
        HStack(spacing: 6) {
          Text(tr(Voice.name(Voice.current))).fs(13.5, .medium).fg(fg.alpha(0.9)).lineLimit(1)
          Icon("swap_horiz", 18).fg(fg.alpha(0.72))
        }.padding(.horizontal, 16).padding(.vertical, 10).background(fg.alpha(0.12).color, in: Capsule())
      }.buttonStyle(.plain).padding(.top, 22)
      if let e = aloud.error, aloud.paused { Text(e).fs(12).fg(RGB(0xFFFF_B4A9)).multilineTextAlignment(.center).lineLimit(2).padding(EdgeInsets(top: 10, leading: 24, bottom: 0, trailing: 24)) }
    }.padding(.bottom, 16)
  }

  private var speed: Double { min(max(Prefs.shared.num("ttsRate") / 0.5, 0.8), 3) }

  /// 誰在說話、什麼情緒
  @ViewBuilder private var who: some View {
    let e = aloud.delivery.flatMap { $0.emotion == .neutral ? nil : $0.emotion.label }
    let l = [aloud.speakerName, e].compactMap { $0 }
    if RoleCast.enabled, !l.isEmpty {
      Button { Nav.push { RoleCastView() } } label: { Text(l.joined(separator: " · ")).fs(12, .semibold).fg(fg).padding(.horizontal, 12).padding(.vertical, 4).background(fg.alpha(0.14).color, in: Capsule()) }.buttonStyle(.plain).padding(.bottom, 8)
    }
  }

  private var sleepAction: some View {
    TimelineView(.periodic(from: .now, by: 1)) { t in
      let left = aloud.sleepAt.map { Int(max($0.timeIntervalSince(t.date), 0)) }
      action("timer_outlined", aloud.sleepAtChapterEnd ? "本章結束" : left.map { String(format: "%d:%02d", $0 / 60, $0 % 60) } ?? "定時", on: left != nil || aloud.sleepAtChapterEnd) { sleepSheet(long: true) }
    }.frame(maxWidth: .infinity)
  }
  private func action(_ i: String, _ t: String, on: Bool = false, _ f: @escaping () -> Void) -> some View {
    Button(action: f) {
      VStack(spacing: 6) {
        Icon(i, 25).fg(on ? blue : fg.alpha(0.88))
        Text(tr(t)).fs(12).fg(on ? blue : fg.alpha(0.62)).lineLimit(1)
      }.frame(maxWidth: .infinity).padding(.vertical, 6).contentShape(Rectangle())
    }.buttonStyle(.plain)
  }

  private func settings() { ListenSheet.show(inPage: true) { openText() } }
  private func openText() {
    guard !fromReader, let b = aloud.book else { return Nav.close() }
    Nav.close { read(ReaderTarget(book: b)) }
  }
  private func chapterSheet() {
    let l = aloud.chapters, cur = aloud.chapter
    Sheet.show(0.7) { ChapterPick(chapters: l, current: cur) }
  }
}

private struct ChapterPick: View {
  @Environment(\.cs) private var cs
  let chapters: [BookChapter], current: Int
  var body: some View {
    ScrollViewReader { r in
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(chapters.indices, id: \.self) { i in
            Button { Nav.close { ReadAloud.shared.jump(i) } } label: {
              HStack {
                Text(chapters[i].title).fs(14, i == current ? .bold : .regular).fg(i == current ? cs.accent : cs.ink).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                if i == current { Icon("graphic_eq", 18).fg(cs.accent) }
              }.padding(.horizontal, 20).frame(height: 48).contentShape(Rectangle())
            }.buttonStyle(.plain).id(i)
          }
        }
      }.onAppear { r.scrollTo(current, anchor: .center) }
    }
  }
}

// MARK: - 迷你播放器

struct MiniPlayer: View {
  @ObservedObject private var aloud = ReadAloud.shared
  @ObservedObject private var hub = AudioHub.shared
  var fromReader = false
  var body: some View {
    if let m = hub.model { AudioCapsule(m: m) } else if aloud.active, let b = aloud.book {
      Capsuled(book: b, paused: aloud.paused, progress: aloud.loading ? 0.25 : aloud.progress, word: "朗讀", toggle: aloud.toggle, stop: aloud.stop) { ListenPage.open(fromReader: fromReader) }
    }
  }
}
private struct AudioCapsule: View {
  @ObservedObject var m: MediaModel
  var body: some View {
    Capsuled(book: m.book, paused: !m.playing && !m.loading, progress: m.loading || m.duration <= 0 ? 0.25 : min(m.position / m.duration, 1), word: "播放", toggle: m.toggle, stop: AudioHub.shared.stop) {
      Nav.push { AudioScreen(target: ReaderTarget(book: m.book)) }
    }
  }
}
/// 封面、播放／暫停加進度圈、關閉；點其他地方回到完整的頁面
private struct Capsuled: View {
  let book: Book, paused: Bool, progress: Double, word: String
  let toggle: () -> Void, stop: () -> Void, open: () -> Void
  var body: some View {
    let fg = RGB.white
    HStack(spacing: 0) {
      Color.clear.frame(width: 64)
      Button(action: toggle) {
        ZStack {
          Circle().stroke(fg.alpha(0.2).color, lineWidth: 2.2)
          Circle().trim(from: 0, to: progress).stroke(fg.color, style: StrokeStyle(lineWidth: 2.2, lineCap: .round)).rotationEffect(.degrees(-90))
          Icon(paused ? "play_arrow" : "pause", 22).fg(fg)
        }.frame(width: 36, height: 36).frame(width: 44, height: 48).contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityLabel(tr((paused ? "繼續" : "暫停") + word))
      IconButton("close", "停止" + word, size: 20, color: fg.alpha(0.7), tap: stop)
      Spacer(minLength: 0)
    }
    .frame(width: 170, height: 52).background(RGB(0xEE2A_2D33).color, in: Capsule()).shadow(color: .black.opacity(0.26), radius: 4, y: 2)
    .contentShape(Capsule()).onTapGesture(perform: open)
    .overlay(alignment: .bottomLeading) { BookCover(book: book, width: 42).padding(.leading, 10).padding(.bottom, 6).onTapGesture(perform: open) }
  }
}

// MARK: - 聽書面板

struct ListenSheet: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  @ObservedObject private var aloud = ReadAloud.shared
  let inPage: Bool
  let openText: () -> Void

  @MainActor static func show(inPage: Bool = false, openText: @escaping () -> Void = {}) { Sheet.show { ListenSheet(inPage: inPage, openText: openText) } }

  var body: some View {
    let p = Prefs.shared, id = Voice.current, sp = min(max(p.num("ttsRate") / 0.5, 0.8), 3), follow = p.bool("ttsVolumeFollowSystem"), vol = p.num("ttsVolume")
    let sleepOn = aloud.sleepAt != nil || aloud.sleepAtChapterEnd
    ViewThatFits(in: .vertical) {
      inner(id, sp, follow, vol, sleepOn)
      ScrollView { inner(id, sp, follow, vol, sleepOn) }
    }
  }

  private func set(_ x: Double) { Prefs.shared.set("ttsRate", min(max(x * 0.5, 0.2), 1.5)) }

  private func inner(_ id: String, _ sp: Double, _ follow: Bool, _ vol: Double, _ sleepOn: Bool) -> some View {
    VStack(spacing: 0) {
      HStack(spacing: 4) {
        Text(tr("聽書")).fs(20, .bold)
        Spacer()
        if aloud.active {
          IconButton(aloud.paused ? "play_arrow_rounded" : "pause_rounded", aloud.paused ? "繼續" : "暫停") { aloud.toggle() }
          IconButton("stop_circle_outlined", "停止朗讀") { Nav.close { aloud.stop() } }
        }
        Button { sleepSheet() } label: { Icon("timer_outlined", 20).fg(sleepOn ? cs.accent : cs.soft).frame(width: 36, height: 36).background((sleepOn ? cs.tint : cs.deep).color, in: Circle()) }.buttonStyle(.plain).accessibilityLabel(tr("定時關閉"))
      }
      voiceCard(id).padding(.top, 12)
      HStack(spacing: 8) {
        Text(tr("速度")).fs(14, .semibold)
        Text(String(format: "%.1f×", sp)).fs(18, .heavy)
        Tag("不變調")
        Spacer()
        if aloud.remaining > 0 { Text(tr("本章約剩 \(aloud.remaining) 分鐘")).fs(12.5).fg(cs.soft) }
      }.padding(.top, 16)
      YDSlider(value: Binding(get: { sp }, set: { set($0) }), range: 0.8...3, step: 0.1) { aloud.applyRate() }.padding(.top, 4)
      HStack {
        ForEach([0.8, 1.0, 1.5, 2.0, 2.5, 3.0], id: \.self) { x in
          let on = abs(sp - x) < 0.06
          Button {
            set(x)
            aloud.applyRate()
          } label: { Text(String(format: "%.1f", x)).fs(11.5, on ? .bold : .regular).fg(on ? cs.ink : cs.soft).padding(4).contentShape(Rectangle()) }.buttonStyle(.plain)
          if x < 3 { Spacer(minLength: 0) }
        }
      }.padding(.horizontal, 2)
      HStack(spacing: 6) {
        Text(tr("音量")).fs(14, .semibold)
        Spacer()
        Text(tr("跟隨系統")).fs(13).fg(cs.soft)
        YDSwitch(on: Binding(get: { follow }, set: { v in
          Prefs.shared.set("ttsVolumeFollowSystem", v)
          if v {
            Prefs.shared.set("ttsVolume", 1.0)
            aloud.applyRate()
          }
        })).scaleEffect(0.8)
      }.padding(.top, 8)
      HStack(spacing: 10) {
        Icon(follow ? "volume_mute_outlined" : vol <= 0.01 ? "volume_off_outlined" : "volume_up_outlined", 19).fg(cs.soft)
        YDSlider(value: Binding(get: { follow ? 1 : vol }, set: { Prefs.shared.set("ttsVolume", $0) }), range: 0...1) { aloud.applyRate() }.disabled(follow).opacity(follow ? 0.45 : 1)
      }.padding(.horizontal, 12).frame(height: 42).background(cs.deep.color, in: Capsule())
      HStack(spacing: 8) {
        Text(tr("放大音量")).fs(14, .semibold)
        Spacer(minLength: 0)
        ForEach(Loudness.steps, id: \.self) { x in
          Chip(text: Loudness.label(x), on: abs(Prefs.shared.num("ttsBoost") - x) < 0.01) {
            Prefs.shared.set("ttsBoost", x)
            aloud.applyBoost()
          }
        }
      }.padding(.top, 10)
      Button { HighlightSheet.show() } label: {
        HStack(spacing: 10) {
          Icon("edit_outlined", 19)
          Text(tr("朗讀高亮")).fs(14.5, .semibold)
          Spacer()
          HighlightSummary()
        }.padding(.horizontal, 4).padding(.vertical, 12).contentShape(Rectangle())
      }.buttonStyle(.plain).padding(.top, 8)
      grid.padding(.top, 6)
    }.padding(EdgeInsets(top: 0, leading: 18, bottom: 16, trailing: 18))
  }

  private func voiceCard(_ id: String) -> some View {
    Button { VoicePicker.show() } label: {
      HStack(spacing: 11) {
        Icon("graphic_eq", 20).fg(cs.accent).frame(width: 38, height: 38).background(cs.card.color, in: RoundedRectangle(cornerRadius: 10))
        VStack(alignment: .leading, spacing: 2) {
          Text(tr(Voice.name(id))).fs(15, .bold).lineLimit(1)
          Text(tr(Voice.origin(id))).fs(12).fg(cs.soft).lineLimit(1)
        }.frame(maxWidth: .infinity, alignment: .leading)
        Button { VoicePreview.play(id) } label: {
          HStack(spacing: 2) {
            Icon("play_arrow_rounded", 16)
            Text(tr("試聽")).fs(12.5, .semibold)
          }.padding(.horizontal, 10).frame(height: 32).background(cs.card.color, in: Capsule())
        }.buttonStyle(.plain)
        HStack(spacing: 0) {
          Text(tr("換聲音")).fs(13)
          Icon("chevron_right", 17)
        }.fg(cs.soft)
      }.padding(.horizontal, 12).padding(.vertical, 11).background(cs.deep.color, in: RoundedRectangle(cornerRadius: 16)).contentShape(Rectangle())
    }.buttonStyle(.plain)
  }

  private var grid: some View {
    let p = Prefs.shared, role = RoleCast.enabled, n = aloud.book.map { RoleCast.load($0.bookUrl).count } ?? 0, one = p.bool("ttsSentenceMode"), mix = p.bool("ttsMixWithOthers")
    return VStack(spacing: 10) {
      HStack(spacing: 10) {
        card("people_outline", "人物聲音", !role ? "全部跟隨旁白" : n > 0 ? "已配 \(n) 位角色" : "已開啟多角色", role) {
          if !role {
            p.set("ttsRoleMode", true)
            aloud.refresh()
          }
          Nav.close { Nav.push { RoleCastView() } }
        }
        card("arrow_downward_rounded", "逐句模式", one ? "每句唸完暫停" : "關", one) { p.set("ttsSentenceMode", !one) }
      }
      HStack(spacing: 10) {
        if inPage { card("article_outlined", "看原文", "返回閱讀頁") { Nav.close(then: openText) } } else { card("visibility_off_outlined", "只聽", "隱藏原文") { Nav.close { ListenPage.open(fromReader: true) } } }
        card(mix ? "music_note" : "music_off_outlined", "背景混音", mix ? "與音樂同播中" : "關", mix) {
          p.set("ttsMixWithOthers", !mix)
          aloud.applyMix()
        }
      }
    }
  }
  private func card(_ i: String, _ t: String, _ s: String, _ on: Bool = false, _ f: @escaping () -> Void) -> some View {
    Button(action: f) {
      HStack(spacing: 10) {
        Icon(i, 21).fg(on ? cs.accent : cs.ink)
        VStack(alignment: .leading, spacing: 1) {
          Text(tr(t)).fs(14, .semibold).fg(on ? cs.accent : cs.ink).lineLimit(1)
          Text(tr(s)).fs(12).fg(cs.soft).lineLimit(1)
        }.frame(maxWidth: .infinity, alignment: .leading)
      }.padding(.horizontal, 13).padding(.vertical, 11).background((on ? cs.accent.alpha(0.13) : cs.deep).color, in: RoundedRectangle(cornerRadius: 14))
        .overlay { if on { RoundedRectangle(cornerRadius: 14).stroke(cs.accent.alpha(0.32).color) } }.contentShape(Rectangle())
    }.buttonStyle(.plain)
  }
}
