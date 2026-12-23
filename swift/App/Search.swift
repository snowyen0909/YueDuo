import SwiftUI

/// 多書源同時搜尋，同名同作者合成一筆
struct SearchView: View {
  @Environment(\.cs) private var cs
  @EnvironmentObject var app: AppState
  var initial = ""
  var only: String? = nil

  struct Group: Identifiable {
    let id: String
    var books: [Book]
    var best: Book { books.first { !$0.coverUrl.isEmpty } ?? books[0] }
  }
  @State private var key = ""
  @State private var groups: [Group] = []
  @State private var errors: [(String, String)] = []
  @State private var done = 0
  @State private var total = 0
  @State private var group = ""
  /// 只搜這些書源；空的不限
  @State private var picked: Set<String> = []
  @State private var task: Task<Void, Never>?
  @FocusState private var focus: Bool

  private var kind: String { Prefs.shared.string("searchKind").isEmpty ? "all" : Prefs.shared.string("searchKind") }
  private var history: [String] { Prefs.shared.strings("searchHistory") }
  private var searching: Bool { total > 0 && done < total }

  private static let words = [
    "text": ["小說", "小说", "文字", "轻小说", "輕小說"], "comic": ["漫畫", "漫画", "comic", "manga"], "audio": ["有聲", "有声", "听书", "聽書", "音頻", "音频"],
    "video": ["影視", "影视", "影院", "視頻", "视频", "電影", "电影", "短劇", "短剧"],
  ]
  /// 書源類型相符，或分組、名稱有對應字；「聚合」都算
  static func matches(_ s: BookSource, _ k: String) -> Bool {
    if k == "all" || s.type == ["comic": 2, "audio": 1, "video": 4][k] ?? 0 { return true }
    let t = "\(s.group) \(s.name)".lowercased()
    return t.contains("聚合") || (words[k] ?? []).contains(where: t.contains)
  }

  /// 聚合書源自己有「t:書名」這類寫法時，依目前的篩選自動加上
  static func prefix(_ s: BookSource, _ k: String) -> String {
    guard s.type == 0, let w = ["comic": "漫画", "audio": "听书", "video": "短剧", "text": "小说"][k] else { return "" }
    return s.jsLib.groups("['\"]\(w)['\"]\\s*:\\s*['\"]([a-z]:)['\"]")?[1] ?? ""
  }
  static func fits(_ b: Book, _ k: String) -> Bool { k == "all" || b.type == ["comic": 2, "audio": 1, "video": 4][k] ?? 0 }

  var body: some View {
    let k = key.trimmed
    let l = groups.sorted { a, b in
      let x = a.best.name == k, y = b.best.name == k
      return x != y ? x : a.books.count > b.books.count
    }
    VStack(spacing: 0) {
      HStack(spacing: 4) {
        IconButton("arrow_back_ios_new", "返回", size: 20) { Nav.pop() }
        InputBox(icon: "search") {
          TextField(tr("書名或作者"), text: $key).submitLabel(.search).focused($focus).onSubmit(run).autocorrectionDisabled()
          if searching { IconButton("stop_circle_outlined", "停止", size: 22, color: cs.soft) { stop() }.frame(width: 28, height: 28) }
        }
      }.padding(.leading, 6).padding(.trailing, 12).frame(height: 56)
      if searching { ThinProgress(value: Double(done) / Double(total)) } else { Color.clear.frame(height: 3) }
      if only == nil {
        Segmented(items: [("all", "全部"), ("text", "小說"), ("comic", "漫畫"), ("audio", "有聲"), ("video", "影片")], value: Binding(get: { kind }, set: { v in
          Prefs.shared.set("searchKind", v)
          if !key.trimmed.isEmpty { run() }
        }), height: 36).padding(EdgeInsets(top: 6, leading: 16, bottom: 0, trailing: 16))
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 8) {
            Chip(icon: "tune", text: picked.isEmpty ? "指定書源" : "已選 \(picked.count) 個", on: !picked.isEmpty) { pickSources() }
            ForEach([""] + app.groups + (app.aidoku.isEmpty ? [] : ["Aidoku"]), id: \.self) { g in
              Chip(text: g.isEmpty ? "全部書源" : g, on: picked.isEmpty && group == g) {
                group = g
                picked = []
              }
            }
          }.padding(.horizontal, 16).padding(.vertical, 8)
        }
      }
      if total > 0 {
        HStack {
          Text(tr("\(done)/\(total) 個書源 · \(groups.count) 本書")).fs(13).fg(cs.soft)
          Spacer()
          if !errors.isEmpty { Button { showErrors() } label: { IconLabel("error_outline", "\(errors.count) 個失敗") }.buttonStyle(FilledStyle(kind: .text, height: 30)) }
        }.padding(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 12))
      }
      if l.isEmpty, !searching {
        if total == 0 { past } else { EmptyHint(icon: "search_off", title: "沒有找到", message: "試試別的關鍵字，或到書源頁啟用更多書源") }
      } else {
        ScrollView { LazyVStack(spacing: 0) { ForEach(l) { g in tile(g); Line(indent: 108) } }.padding(.bottom, 24) }.scrollDismissesKeyboard(.immediately)
      }
    }
    .background(cs.bg.color.ignoresSafeArea())
    .onAppear {
      if key.isEmpty, total == 0 {
        key = initial
        if initial.isEmpty { focus = true } else { run() }
      }
    }
    .onDisappear { if !Overlay.covered { stop() } }
  }

  @ViewBuilder private var past: some View {
    if history.isEmpty { EmptyHint(icon: "travel_explore", title: "輸入書名或作者開始搜尋") } else {
      ScrollView {
        VStack(alignment: .leading, spacing: 4) {
          HStack {
            SectionLabel("搜尋紀錄")
            Spacer()
            Button(tr("清除")) { Prefs.shared.set("searchHistory", [String]()) }.buttonStyle(FilledStyle(kind: .text, height: 36))
          }
          Wrap {
            ForEach(history, id: \.self) { h in
              HStack(spacing: 6) {
                Text(h).fs(14, .medium).lineLimit(1).onTapGesture {
                  key = h
                  run()
                }
                Icon("close", 16).fg(cs.soft).onTapGesture { Prefs.shared.set("searchHistory", history.filter { $0 != h }) }
              }.padding(.horizontal, 12).frame(height: 34).background(cs.card.color, in: RoundedRectangle(cornerRadius: 10)).overlay { RoundedRectangle(cornerRadius: 10).stroke(cs.line.color) }
            }
          }
        }.padding(EdgeInsets(top: 8, leading: 20, bottom: 24, trailing: 20))
      }
    }
  }

  private func tile(_ g: Group) -> some View {
    let b = g.best, kinds = b.kind.splitting("[,，\\s]+").filter { !$0.isEmpty }.prefix(3)
    return Button { Nav.push { DetailView(book: b) } } label: {
      HStack(alignment: .top, spacing: 16) {
        BookCover(book: b)
        VStack(alignment: .leading, spacing: 0) {
          Text(b.name).fs(16, .bold).lineLimit(1)
          HStack(spacing: 4) {
            Text(b.author.isEmpty ? tr("佚名") : b.author).fs(13).fg(cs.accent).lineLimit(1).padding(.trailing, 4)
            Tag("\(g.books.count) 個來源")
            if let t = [1: "有聲", 2: "漫畫", 4: "影片"][b.type] { Tag(t) }
          }.padding(.top, 4)
          if !kinds.isEmpty { Wrap(spacing: 4, run: 4) { ForEach(Array(kinds.enumerated()), id: \.offset) { Tag($1, cs.tertiary) } }.padding(.top, 6) }
          if !b.intro.isEmpty { Text(b.intro.replacing("\\s+") { _ in " " }).fs(12.5).fg(cs.soft).lineSpacing(3).lineLimit(2).multilineTextAlignment(.leading).padding(.top, 6) }
          if !b.lastChapter.isEmpty { Text(tr("最新：") + b.lastChapter).fs(12).fg(cs.soft.alpha(0.7)).lineLimit(1).padding(.top, 4) }
        }.frame(maxWidth: .infinity, alignment: .leading)
      }.padding(.horizontal, 20).padding(.vertical, 12).contentShape(Rectangle())
    }.buttonStyle(Press())
  }

  private func stop() {
    task?.cancel()
    total = done
  }

  private func run() {
    let k = key.trimmed
    if k.isEmpty { return }
    focus = false
    task?.cancel()
    Prefs.shared.set("searchHistory", Array(([k] + history.filter { $0 != k }).prefix(30)))
    let src = app.sources.filter { s in
      if let only { return s.url == only }
      if !picked.isEmpty { return picked.contains(s.url) }
      return s.enabled && !s.searchUrl.isEmpty && (group.isEmpty || s.group.contains(group)) && Self.matches(s, kind)
    }
    let aid = only != nil ? [] : !picked.isEmpty ? app.aidoku.filter { picked.contains($0.origin) }
      : (group.isEmpty || group == "Aidoku") ? app.aidoku.filter { $0.enabled && (kind == "all" || kind == ($0.novel ? "text" : "comic")) } : []
    typealias Job = (name: String, run: () async throws -> [Book])
    // 一次搜很多書源時，不要一直跳驗證網頁
    let quiet = src.count + aid.count > 1, kd = k.matches("^[a-z][:：]") ? "all" : kind
    let jobs: [Job] =
      src.enumerated().map { i, s in (s.name, { try await WebBook(s, on: ScriptWorker.search[i % ScriptWorker.search.count]).search(Self.prefix(s, kd) + k).filter { kd == "all" || s.type != 0 || !s.name.contains("聚合") && !s.group.contains("聚合") || Self.fits($0, kd) } }) }
      + aid.map { s in (s.name, { try await AidokuRuntime.$quiet.withValue(quiet) { try await Aidoku.search(s, k).0 } }) }
    groups = []
    errors = []
    done = 0
    total = jobs.count
    if jobs.isEmpty { return app.show("沒有可用的書源，先到「書源」匯入") }
    task = Task {
      let t0 = Date()
      await withTaskGroup(of: (String, Result<[Book], Error>).self) { g in
        var next = 0
        func add() {
          guard next < jobs.count else { return }
          let j = jobs[next]
          next += 1
          g.addTask { do { return (j.name, .success(try await j.run())) } catch { return (j.name, .failure(error)) } }
        }
        for _ in 0..<8 { add() }
        for await (n, r) in g {
          if Task.isCancelled { return }
          done += 1
          switch r {
          case .success(let l):
            for b in l {
              let id = "\(b.name)|\(b.author)"
              if let i = groups.firstIndex(where: { $0.id == id }) { groups[i].books.append(b) } else { groups.append(Group(id: id, books: [b])) }
            }
          case .failure(let e): errors.append((n, e.localizedDescription))
          }
          add()
        }
      }
      if !Task.isCancelled { Perf.add("搜尋全部書源", t0) }
    }
  }

  private func showErrors() {
    let e = errors
    Sheet.show(0.6) { ScrollView { LazyVStack(spacing: 0) { ForEach(e.indices, id: \.self) { ListRow(title: e[$0].0, subtitle: e[$0].1, lines: 4) } } } }
  }

  private func pickSources() {
    let l = app.sources.filter { !$0.searchUrl.isEmpty && !app.hiddenSources.contains($0.url) }.map { ($0.url, $0.name, [$0.enabled ? "" : "已停用", $0.group].filter { !$0.isEmpty }.joined(separator: " · "), Self.matches($0, kind)) }
    let all = l.filter(\.3) + l.filter { !$0.3 } + app.aidoku.map { ($0.origin, $0.name, "Aidoku" + ($0.enabled ? "" : " · 已停用"), true) }
    let p = picked
    Sheet.show(0.75) { PickSources(all: all.map { ($0.0, $0.1, $0.2) }, picked: p) { picked = $0 } }
  }
  private struct PickSources: View {
    @Environment(\.cs) private var cs
    let all: [(String, String, String)]
    @State var picked: Set<String>
    let done: (Set<String>) -> Void
    @State private var q = ""
    var body: some View {
      VStack(spacing: 8) {
        HStack {
          Text(tr("只搜這些書源")).fs(16, .bold)
          Spacer()
          Button(tr("清除")) { picked = [] }.buttonStyle(FilledStyle(kind: .text, height: 38))
          Button(tr(picked.isEmpty ? "全部" : "確定 (\(picked.count))")) { Nav.close { done(picked) } }.buttonStyle(FilledStyle(height: 38))
        }.padding(.leading, 20).padding(.trailing, 12)
        InputBox(icon: "search") { TextField(tr("搜尋書源名稱"), text: $q).autocorrectionDisabled() }.padding(.horizontal, 16)
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(all.filter { q.trimmed.isEmpty || $0.1.localizedCaseInsensitiveContains(q.trimmed) }, id: \.0) { u, n, s in
              let on = picked.contains(u)
              ListRow(icon: Aidoku.isAidoku(u) ? "extension_outlined" : nil, title: n, subtitle: s, lines: 1, trailing: { Icon(on ? "check_box_rounded" : "check_box_outline_blank_rounded").fg(on ? cs.accent : cs.soft) }) {
                if on { picked.remove(u) } else { picked.insert(u) }
              }
            }
          }
        }
      }
    }
  }
}
