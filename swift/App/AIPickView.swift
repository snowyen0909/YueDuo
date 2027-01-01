import SwiftUI

@MainActor
final class AIPickModel: ObservableObject {
  /// 離開再回來，結果還在
  static let shared = AIPickModel()
  struct Round: Identifiable {
    let id = UUID()
    var ask: String, text = "", books: [AIPick.Found] = [], missing: [String] = [], busy = true, failed = false
  }
  @Published private(set) var rounds: [Round] = []
  private var turns: [(user: Bool, text: String)] = []
  private var job: Task<Void, Never>?
  var busy: Bool { rounds.last?.busy == true }

  func ask(_ q: String) {
    let q = q.trimmed
    if q.isEmpty || busy { return }
    rounds.append(Round(ask: q))
    let n = rounds.count - 1, app = AppState.shared, shelf = app.books, use = Prefs.shared.string("aiPickShelf") == "yes"
    let all = Discover.usual(app.sources.filter { $0.enabled && !$0.searchUrl.trimmed.isEmpty && [0, 2].contains($0.type) }, shelf)
    job = Task {
      do {
        let taste = await Task.detached { Discover.taste(shelf, type: 0) }.value
        let msg = AIPick.ask(q, taste: use ? taste : nil), raw = try await AIChat.send(AIPick.prompt(), turns + [(true, msg)], temperature: 0.8), r = AIPick.parse(raw)
        if Task.isCancelled { return }
        turns = Array((turns + [(true, msg), (false, raw)]).suffix(6))
        rounds[n].text = r.text
        let have = Set(shelf.map(Discover.key)), names = Set(shelf.map { SearchRank.title($0.name) })
        let ideas = r.ideas.filter { !names.contains(SearchRank.title($0.name)) }
        // AI 給的順序就是推薦順序；先找到的先顯示
        var got: [Int: AIPick.Found] = [:], lost: [Int] = []
        await withTaskGroup(of: (Int, Book?).self) { g in
          var next = 0
          while next < min(5, ideas.count) {
            let k = next, x = ideas[k], s = all.filter { $0.type == x.kind }
            g.addTask { (k, await AIPick.find(x, s, k)) }
            next += 1
          }
          while let (k, b) = await g.next() {
            if Task.isCancelled { break }
            if let b { got[k] = .init(book: b, why: ideas[k].why) } else { lost.append(k) }
            rounds[n].books = got.sorted { $0.key < $1.key }.map(\.value)
            rounds[n].missing = lost.sorted().map { ideas[$0].name }
            if next < ideas.count {
              let k = next, x = ideas[k], s = all.filter { $0.type == x.kind }
              g.addTask { (k, await AIPick.find(x, s, k)) }
              next += 1
            }
          }
        }
        if Task.isCancelled { return }
        // 指名的找不到幾本，就照方向搜，再用口味排
        if got.count < 4, !r.words.isEmpty {
          let src = all.filter { $0.type == (ideas.first?.kind ?? 0) }
          var more: [Book] = []
          await withTaskGroup(of: [Book].self) { g in
            for (i, w) in r.words.prefix(3).enumerated() { for s in src.prefix(2) { g.addTask { (try? await Discover.limited(12) { try await Discover.search(s, w, i) }) ?? [] } } }
            for await l in g { more += l }
          }
          let old = Set(rounds[n].books.map { Discover.key($0.book) }), pool = more.filter { !old.contains(Discover.key($0)) && !have.contains(Discover.key($0)) }
          let best = await Task.detached { Discover.recommend(pool, taste: taste) }.value
          if Task.isCancelled { return }
          rounds[n].books += best.prefix(8 - got.count).map { .init(book: $0.book, why: $0.why.isEmpty ? "" : tr("和《\($0.why)》同類"), loose: true) }
        }
        if rounds[n].books.isEmpty, rounds[n].text.isEmpty { rounds[n].text = tr("這次沒有想到合適的書，換個說法再問我。") }
      } catch {
        if Task.isCancelled { return }
        rounds[n].text = error.localizedDescription
        rounds[n].failed = true
      }
      if rounds.indices.contains(n) { rounds[n].busy = false }
    }
  }
  func stop() {
    job?.cancel()
    if let i = rounds.indices.last { rounds[i].busy = false }
  }
  func clear() {
    job?.cancel()
    rounds = []
    turns = []
  }
}

/// 問多閱要看什麼書
struct AIPickView: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  @ObservedObject private var m = AIPickModel.shared
  @State private var q = ""
  @FocusState private var typing: Bool
  private static let hints = ["照我的口味推幾本", "想看輕鬆好笑的", "節奏快、主角聰明的", "已完結的長篇", "有沒有類似我最近在看的", "沒看過的冷門好書"]

  var body: some View {
    let asked = !Prefs.shared.string("aiPickShelf").isEmpty
    Page("AI 推書", actions: {
      if !m.rounds.isEmpty { IconButton("delete_outline", "清除") { m.clear() } }
      IconButton("tune", "多閱 AI") { Nav.push { CompanionSettings() } }
    }) {
      VStack(spacing: 0) {
        if AICast.config == nil { setup } else if !asked { consent } else {
          ScrollViewReader { r in
            ScrollView {
              LazyVStack(alignment: .leading, spacing: 16) {
                if m.rounds.isEmpty { hello }
                ForEach(m.rounds) { x in round(x).id(x.id) }
              }.padding(.horizontal, 16).padding(.vertical, 12)
            }.onChange(of: m.rounds.count) { _ in if let i = m.rounds.last?.id { withAnimation { r.scrollTo(i, anchor: .top) } } }
              .scrollDismissesKeyboard(.interactively)
          }
          input
        }
      }
    }
  }

  private var setup: some View {
    VStack(spacing: 16) {
      Duoyue(full: true).frame(height: 220)
      Text(tr("先設定 AI 服務，才能幫你找書。")).fs(15).multilineTextAlignment(.center)
      Button(tr("設定 AI 服務")) { AIServiceSheet.show() }.buttonStyle(FilledStyle())
    }.padding(.horizontal, 32).padding(.top, 40)
  }
  private var consent: some View {
    VStack(spacing: 14) {
      Duoyue(full: true).frame(height: 200)
      Text(tr("可以參考你的書架嗎？")).fs(18, .bold)
      Text(tr("同意的話，會把常看的題材和最多 15 本書名送給你設定的 AI 服務。不同意也能用，只送你打的字。")).fs(13.5).fg(cs.soft).lineSpacing(4).multilineTextAlignment(.center)
      Button(tr("可以參考")) { Prefs.shared.set("aiPickShelf", "yes") }.buttonStyle(FilledStyle(wide: true))
      Button(tr("不要，只送我打的字")) { Prefs.shared.set("aiPickShelf", "no") }.buttonStyle(FilledStyle(kind: .text))
    }.padding(.horizontal, 32).padding(.top, 30)
  }
  private var hello: some View {
    VStack(spacing: 14) {
      Duoyue(full: true).frame(height: 190)
      Text(tr("想看什麼樣的書？")).fs(18, .bold)
      Wrap { ForEach(Self.hints, id: \.self) { h in Chip(text: h) { m.ask(tr(h)) } } }
    }.frame(maxWidth: .infinity).padding(.top, 10)
  }

  private func round(_ x: AIPickModel.Round) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(x.ask).fs(15).fg(cs.ink).padding(.horizontal, 14).padding(.vertical, 10).background(cs.tint.color, in: RoundedRectangle(cornerRadius: 18)).frame(maxWidth: .infinity, alignment: .trailing)
      HStack(alignment: .top, spacing: 10) {
        Duoyue().frame(width: 34, height: 34)
        VStack(alignment: .leading, spacing: 10) {
          if !x.text.isEmpty { Text(x.text).fs(15).lineSpacing(4).fg(x.failed ? cs.error : cs.ink).padding(.top, 6) }
          if x.busy {
            HStack(spacing: 8) {
              Spinner(size: 16, width: 2)
              Text(tr(x.text.isEmpty ? "想一想…" : "到書源找書…")).fs(13).fg(cs.soft)
            }.padding(.top, x.text.isEmpty ? 9 : 0)
          }
        }
      }
      if !x.books.isEmpty {
        VStack(spacing: 0) {
          ForEach(x.books) { f in
            row(f)
            if f.id != x.books.last?.id { Line(indent: 84) }
          }
        }.background(cs.card.color, in: RoundedRectangle(cornerRadius: 20))
      }
      if !x.busy, !x.missing.isEmpty { Text(tr("你的書源找不到：") + x.missing.map { "《\($0)》" }.joined()).fs(12.5).fg(cs.soft).lineSpacing(3) }
    }
  }
  private func row(_ f: AIPick.Found) -> some View {
    let b = f.book
    return Button { enter(b) } label: {
      HStack(alignment: .top, spacing: 12) {
        BookCover(book: b, width: 54)
        VStack(alignment: .leading, spacing: 4) {
          Text(b.name).fs(15.5, .bold).lineLimit(1)
          Text([b.author, b.originName].filter { !$0.isEmpty }.joined(separator: " · ")).fs(12).fg(cs.soft).lineLimit(1)
          if f.loose { Tag("方向相近") }
          let t = f.why.isEmpty ? b.intro.replacing("\\s+") { _ in " " } : f.why
          if !t.isEmpty { Text(t).fs(13).lineLimit(2).multilineTextAlignment(.leading) }
        }.frame(maxWidth: .infinity, alignment: .leading)
      }.padding(.horizontal, 16).padding(.vertical, 12).contentShape(Rectangle())
    }.buttonStyle(Press())
  }

  private var input: some View {
    HStack(spacing: 8) {
      TextField(tr("想看什麼樣的書"), text: $q, axis: .vertical).fs(15.5).lineLimit(1...4).focused($typing).padding(.horizontal, 16).padding(.vertical, 11).background(cs.deep.color, in: RoundedRectangle(cornerRadius: 22))
      if m.busy { IconButton("close", "停止") { m.stop() } } else {
        IconButton("arrow_upward", "送出", color: q.trimmed.isEmpty ? cs.soft : cs.accent) {
          m.ask(q)
          q = ""
          typing = false
        }.disabled(q.trimmed.isEmpty)
      }
    }.padding(.horizontal, 12).padding(.vertical, 8).background(cs.bg.color)
  }
}
