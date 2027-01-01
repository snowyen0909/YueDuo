import SwiftUI

/// 綜合發現怎麼看你的口味；可以自己調
struct TasteView: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  let type: Int
  @State private var taste: Discover.Taste?
  @State private var hate = Discover.disliked

  private static let levels: [(Double, String)] = [(2, "多推"), (1, "正常"), (0.4, "少推"), (0, "不推")]
  private static func name(_ v: Double) -> String { levels.first { $0.0 == v }?.1 ?? "正常" }

  var body: some View {
    let tune = Discover.tuning, rows = taste?.rows ?? [], seen = Set(rows.map(\.tag))
    let extra = tune.filter { !seen.contains($0.key) }.map(\.key).sorted()
    Page("我的口味", actions: {
      IconButton("add", "加題材") { add() }
    }) {
      ListPage(bottom: 60) {
        if taste == nil { Busy().padding(.top, 80) } else if rows.isEmpty, extra.isEmpty {
          EmptyHint(icon: "psychology_outlined", title: "還看不出口味", message: "多看幾本書，或按右上角加喜歡的題材").padding(.top, 60)
        } else {
          SectionTitle("題材")
          GroupCard {
            ForEach(rows.prefix(20), id: \.tag) { r in line(r.tag, r.share, r.books, tune[r.tag] ?? 1) }
            ForEach(extra, id: \.self) { t in line(t, 0, [], tune[t] ?? 1) }
          }
          if let w = taste?.writers, !w.isEmpty {
            SectionTitle("作者")
            Text(w.prefix(8).joined(separator: "、")).fs(14).lineSpacing(5).padding(16).frame(maxWidth: .infinity, alignment: .leading).background(cs.card.color, in: RoundedRectangle(cornerRadius: 20)).padding(.horizontal, 16)
          }
        }
        if !hate.isEmpty {
          SectionTitle("不喜歡的書")
          GroupCard {
            ForEach(hate, id: \.id) { b in
              ListRow(title: b.name, subtitle: b.author, lines: 1, trailing: { IconButton("close", "移除", size: 18, color: cs.soft) {
                Discover.undislike(b)
                load()
              } })
            }
          }
        }
      }
    }.task { load() }
  }
  private func line(_ t: String, _ share: Double, _ books: [String], _ v: Double) -> some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 6) {
        Text(Discover.tagName(t)).fs(15.5, .semibold).fg(v == 0 ? cs.soft : cs.ink).strikethrough(v == 0)
        if share > 0 { ThinProgress(value: share).frame(maxWidth: 180) }
        if !books.isEmpty { Text(books.map { "《\($0)》" }.joined()).fs(12).fg(cs.soft).lineLimit(1) }
      }.frame(maxWidth: .infinity, alignment: .leading)
      Menu {
        ForEach(Self.levels, id: \.0) { x in Button((x.0 == v ? "✓ " : "") + tr(x.1)) {
          Discover.tune(t, x.0)
          load()
        } }
      } label: {
        HStack(spacing: 2) { Text(tr(Self.name(v))).fs(13.5, .semibold); Icon("expand_more", 18) }.fg(v == 1 ? cs.ink : cs.accent).padding(.leading, 12).padding(.trailing, 6).frame(height: 34).background((v == 1 ? cs.deep : cs.tint).color, in: Capsule())
      }
    }.padding(.horizontal, 18).padding(.vertical, 12)
  }
  private func load() {
    let s = app.books, t = type
    hate = Discover.disliked
    Task { taste = await Task.detached { Discover.taste(s, type: t) }.value }
  }
  private func add() {
    let have = Set(Discover.tuning.filter { $0.value > 1 }.keys)
    Sheet.show(0.6) {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          Text(tr("想多看的題材")).fs(17, .bold)
          Wrap { ForEach(Discover.allThemes, id: \.self) { t in Chip(text: Discover.tagName(t), on: have.contains(t)) { Nav.close {
            Discover.tune(t, have.contains(t) ? 1 : 2)
            load()
          } } } }
        }.padding(.horizontal, 20).padding(.bottom, 24)
      }
    }
  }
}
