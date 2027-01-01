import SwiftUI
import UIKit

/// 吉祥物「多閱」
struct Duoyue: View {
  var full = false
  private static func load(_ n: String) -> UIImage { Bundle.main.url(forResource: n, withExtension: "png").flatMap { UIImage(contentsOfFile: $0.path) } ?? UIImage() }
  private static let head = load("duoyue_head"), whole = load("duoyue")
  @Environment(\.cs) private var cs
  var body: some View {
    if full { Image(uiImage: Self.whole).resizable().scaledToFit().accessibilityLabel(tr("多閱")) } else {
      ZStack(alignment: .bottom) {
        cs.tint.color
        Image(uiImage: Self.head).resizable().scaledToFit()
      }.aspectRatio(1, contentMode: .fit).clipShape(Circle()).accessibilityLabel(tr("多閱"))
    }
  }
}

@MainActor
final class CompanionModel: ObservableObject {
  struct Turn: Identifiable {
    let id = UUID()
    var user: Bool, text: String, sources: [Companion.Passage] = [], failed = false
  }
  @Published var span: Companion.Span
  @Published var recent = 10
  @Published private(set) var recap = ""
  @Published private(set) var step: (now: Int, total: Int)?
  @Published private(set) var error: String?
  @Published private(set) var turns: [Turn] = []
  @Published private(set) var thinking = false
  private var job: Task<Void, Never>?, talk: Task<Void, Never>?

  private static var last: CompanionModel?
  static var current: CompanionModel? { last }
  /// 同一本書關掉再開，對話還在
  static func of(_ s: Companion.Span) -> CompanionModel {
    if let m = last, m.span.book.id == s.book.id {
      if m.step == nil { m.span = s }
      m.reload()
      return m
    }
    last?.stop()
    let m = CompanionModel(s)
    last = m
    return m
  }
  private init(_ s: Companion.Span) {
    span = s
    reload()
  }
  var from: Int { recent == 0 ? 0 : max(span.chapter - recent, 0) / Companion.step * Companion.step }
  func reload() { if step == nil { recap = Companion.saved(span, from: from) ?? "" } }
  func stop() {
    job?.cancel()
    step = nil
  }
  func make() {
    if step != nil { return }
    let s = span, f = from
    error = nil
    step = (0, 1)
    job = Task {
      do {
        let r = try await Companion.recap(s, from: f) { a, b in Task { @MainActor in if self.step != nil { self.step = (a, b) } } }
        if !Task.isCancelled { recap = r }
      } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
      if !Task.isCancelled { step = nil }
    }
  }
  func ask(_ q: String) {
    let q = q.trimmed
    if q.isEmpty || thinking { return }
    let old = turns.filter { !$0.failed }.map { (user: $0.user, text: $0.text) }, s = span, n = Companion.saved(s, from: from) ?? recap
    turns.append(Turn(user: true, text: q))
    thinking = true
    talk = Task {
      do {
        let a = try await Companion.ask(q, s, history: old, notes: n)
        if Task.isCancelled { return }
        turns.append(Turn(user: false, text: a.text, sources: a.sources))
      } catch {
        if Task.isCancelled { return }
        // 沒答成的那題不要留在對話裡影響下一題
        if let i = turns.lastIndex(where: \.user) { turns[i].failed = true }
        turns.append(Turn(user: false, text: error.localizedDescription, failed: true))
      }
      thinking = false
    }
  }
  func reset() {
    talk?.cancel()
    thinking = false
    turns = []
  }
}

struct CompanionView: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  @ObservedObject var m: CompanionModel
  @State private var tab = 0
  @State private var q = ""
  @FocusState private var typing: Bool
  private static let hints = ["目前出場的人物有誰？", "主角現在想做什麼？", "有哪些伏筆還沒解開？", "剛剛發生了什麼事？"]

  @MainActor static func show(_ s: Companion.Span, ask: Bool = false) {
    let m = CompanionModel.of(s)
    Sheet.show(0.88) { CompanionView(m: m, tab: ask ? 1 : 0) }
  }
  init(m: CompanionModel, tab: Int = 0) {
    self.m = m
    _tab = State(initialValue: tab)
  }

  private var ready: Bool { AICast.config != nil && Prefs.shared.bool("companionOK") }
  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        Duoyue().frame(width: 46, height: 46)
        VStack(alignment: .leading, spacing: 1) {
          Text(tr("多閱")).fs(18, .heavy)
          Text(tr("只看你讀過的，不劇透")).fs(12).fg(cs.soft)
        }
        Spacer()
        if ready, tab == 1, !m.turns.isEmpty { IconButton("delete_outline", "清除對話", size: 20) { m.reset() } }
        if ready { IconButton("tune", "AI 服務", size: 20) { AIServiceSheet.show() } }
      }.padding(EdgeInsets(top: 0, leading: 18, bottom: 10, trailing: 10))
      if ready {
        Segmented(items: [(0, "前情提要"), (1, "問多閱")], value: $tab).padding(.horizontal, 18).padding(.bottom, 10)
        Line()
        if tab == 0 { recap } else { chat }
      } else { welcome }
    }
  }

  /// 第一次用：說清楚會送什麼出去，按了才開始
  private var welcome: some View {
    ScrollView {
      VStack(spacing: 16) {
        Duoyue(full: true).frame(height: 230)
        Text(tr("好久沒看也不怕忘記")).serif(20)
        Text(tr("我會幫你回顧前面的劇情，也能回答你看到這裡的疑問。\n\n讀過的章節文字會送到你自己設定的 AI 服務，費用由那家服務計算。還沒讀到的不會送出。")).fs(14).fg(cs.soft).lineSpacing(4)
        ListRow(icon: "hub_outlined", title: "AI 服務", subtitle: AICast.config?.label ?? "未設定", trailing: { Icon("chevron_right") }) { AIServiceSheet.show() }.background(cs.card.color, in: RoundedRectangle(cornerRadius: 16))
        Button(tr("開始使用")) { Prefs.shared.set("companionOK", true) }.buttonStyle(FilledStyle(wide: true)).disabled(AICast.config == nil)
      }.padding(.horizontal, 24).padding(.bottom, 24)
    }
  }

  // MARK: 前情提要

  private var recap: some View {
    let s = m.span, end = s.chapter + (s.partial.count > 200 ? 1 : 0)
    return ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        HStack(spacing: 8) {
          ForEach([(10, "最近 10 章"), (30, "最近 30 章"), (0, "從頭")], id: \.0) { x in
            Chip(text: x.1, on: m.recent == x.0) {
              if m.step != nil { return }
              m.recent = x.0
              m.reload()
            }
          }
        }
        if let p = m.step {
          VStack(spacing: 12) {
            Duoyue(full: true).frame(height: 170)
            Text(tr(p.now + 1 >= p.total ? "正在寫前情提要" : "正在翻前面的章節") + " \(p.now + 1)/\(p.total)").fs(14).fg(cs.soft)
            ThinProgress(value: Double(p.now) / Double(max(p.total, 1))).padding(.horizontal, 40)
            Button(tr("停止")) { m.stop() }.buttonStyle(FilledStyle(kind: .text, height: 36))
          }.frame(maxWidth: .infinity).padding(.top, 20)
        } else if m.recap.isEmpty {
          VStack(spacing: 14) {
            Duoyue(full: true).frame(height: 190)
            if let e = m.error { Text(e).fs(13.5).fg(cs.error).multilineTextAlignment(.center) }
            if end == 0 { Text(tr("才剛開始看，還沒有前情可以回顧")).fs(14).fg(cs.soft) } else {
              Text(tr("回顧第 ") + "\(m.from + 1)–\(end)" + tr(" 章，約問 AI ") + "\(Companion.cost(s, from: m.from))" + tr(" 次")).fs(13).fg(cs.soft)
              Button(tr(m.error == nil ? "幫我回顧" : "再試一次")) { start() }.buttonStyle(FilledStyle(wide: true))
            }
          }.frame(maxWidth: .infinity).padding(.top, 16)
        } else {
          Text(tr("第 ") + "\(m.from + 1)–\(end)" + tr(" 章")).fs(12.5).fg(cs.soft)
          ForEach(Array(m.recap.components(separatedBy: "\n").map(\.trimmed).filter { !$0.isEmpty }.enumerated()), id: \.offset) { _, l in
            if l.hasPrefix("【") { Text(l.removing("[【】]")).fs(16, .bold).fg(cs.accent).padding(.top, 6) } else { Text(l).fs(15.5).lineSpacing(5) }
          }.textSelection(.enabled)
          HStack {
            Button { start() } label: { IconLabel("refresh", "重寫") }
            Button { UIPasteboard.general.string = m.recap; app.show("已複製") } label: { IconLabel("copy", "複製") }
          }.buttonStyle(FilledStyle(kind: .text, height: 36))
        }
      }.frame(maxWidth: .infinity, alignment: .leading).padding(EdgeInsets(top: 14, leading: 20, bottom: 30, trailing: 20))
    }
  }
  private func start() {
    let n = Companion.cost(m.span, from: m.from)
    if n > 25 { Dialog.confirm("要回顧這麼多章嗎？", "大約要問 AI \(n) 次，會花比較久，也可能產生費用。整理過的章節下次不用重來。", ok: "開始") { m.make() } } else { m.make() }
  }

  // MARK: 問多閱

  private var chat: some View {
    VStack(spacing: 0) {
      ScrollViewReader { r in
        ScrollView {
          VStack(alignment: .leading, spacing: 14) {
            if m.turns.isEmpty {
              VStack(spacing: 14) {
                Duoyue(full: true).frame(height: 170)
                Wrap(spacing: 8, run: 8) { ForEach(Self.hints, id: \.self) { h in Chip(text: h, on: false) { m.ask(tr(h)) } } }
              }.frame(maxWidth: .infinity).padding(.top, 8)
            }
            ForEach(m.turns) { t in bubble(t) }
            if m.thinking {
              HStack(spacing: 10) {
                Duoyue().frame(width: 34, height: 34)
                Spinner(size: 18, width: 2)
              }
            }
            Color.clear.frame(height: 1).id("end")
          }.padding(18)
        }.scrollDismissesKeyboard(.interactively)
          .onChange(of: m.turns.count) { _ in withAnimation { r.scrollTo("end") } }
      }
      Line()
      HStack(spacing: 8) {
        TextField(tr("問看到這裡的疑問"), text: $q, axis: .vertical).lineLimit(1...4).fs(15.5).focused($typing).padding(.horizontal, 14).padding(.vertical, 10).background(cs.card.color, in: RoundedRectangle(cornerRadius: 20))
        Button {
          m.ask(q)
          q = ""
        } label: { Icon("arrow_upward", 20).fg(cs.bg).frame(width: 40, height: 40).background(cs.ink.color, in: Circle()) }
          .buttonStyle(.plain).disabled(q.trimmed.isEmpty || m.thinking).opacity(q.trimmed.isEmpty || m.thinking ? 0.35 : 1).accessibilityLabel(tr("送出"))
      }.padding(.horizontal, 14).padding(.vertical, 10)
    }
  }
  @ViewBuilder private func bubble(_ t: CompanionModel.Turn) -> some View {
    if t.user {
      Text(t.text).fs(15.5).fg(cs.bg).padding(.horizontal, 14).padding(.vertical, 10).background(cs.ink.alpha(t.failed ? 0.45 : 1).color, in: RoundedRectangle(cornerRadius: 18)).frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 50)
    } else {
      HStack(alignment: .top, spacing: 10) {
        Duoyue().frame(width: 34, height: 34)
        VStack(alignment: .leading, spacing: 8) {
          Text(t.text).fs(15.5).fg(t.failed ? cs.error : cs.ink).lineSpacing(4).textSelection(.enabled)
          if !t.sources.isEmpty {
            Wrap(spacing: 6, run: 6) {
              ForEach(Array(t.sources.enumerated()), id: \.offset) { i, s in
                Button { Dialog.show(s.title, actions: [.init(title: "關閉")]) { ScrollView { Text(s.text).fs(15).lineSpacing(5).textSelection(.enabled) }.frame(maxHeight: 320) } } label: {
                  Text("\(i + 1) \(s.title)").fs(12).fg(cs.soft).lineLimit(1).padding(.horizontal, 9).frame(height: 26).background(cs.deep.color, in: Capsule())
                }.buttonStyle(.plain)
              }
            }
          }
        }.padding(.horizontal, 14).padding(.vertical, 10).background(cs.card.color, in: RoundedRectangle(cornerRadius: 18)).frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }
}

/// 我的 → 多閱 AI
struct CompanionSettings: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  @State private var notes = 0
  var body: some View {
    let on = Prefs.shared.bool("readerCompanion")
    Page("多閱 AI") {
      ListPage(bottom: 60) {
        Duoyue(full: true).frame(height: 150).frame(maxWidth: .infinity).padding(.vertical, 8).saturation(on ? 1 : 0).opacity(on ? 1 : 0.5)
        GroupCard {
          PrefSwitch("auto_awesome_outlined", "多閱", key: "readerCompanion")
          if on {
            ListRow(icon: "menu_book_outlined", title: "AI 推書", trailing: { Icon("chevron_right") }) { Nav.push { AIPickView() } }
            ListRow(icon: "auto_stories_outlined", title: "AI 推書參考我的書架", trailing: { YDSwitch(on: Binding(get: { Prefs.shared.string("aiPickShelf") == "yes" }, set: { Prefs.shared.set("aiPickShelf", $0 ? "yes" : "no") })) })
            ListRow(icon: "delete_outline", title: "清除前情提要", trailing: { Text(notes == 0 ? "" : "\(notes)").fs(14).fg(cs.soft) }) {
            Dialog.confirm("清除所有書的前情提要？", "下次回顧要重新整理，會再用到 AI。", ok: "清除") {
              Companion.clearAll()
              count()
              app.show("已清除")
            }
          }
          }
        }
        SectionTitle("AI 服務")
        AIServiceForm().padding(16).background(cs.card.color, in: RoundedRectangle(cornerRadius: 20)).padding(.horizontal, 16)
      }
    }.onAppear { count() }
  }
  private func count() { notes = Companion.count }
}
