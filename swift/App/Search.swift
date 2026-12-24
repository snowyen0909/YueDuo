import SwiftUI

/// 多書源同時搜尋，同名同作者合成一筆
struct SearchView: View {
  @Environment(\.cs) private var cs
  @EnvironmentObject var app: AppState
  var initial = ""
  var only: String? = nil

  @StateObject private var m = SearchModel()
  @State private var key = ""
  @State private var group = ""
  /// 只搜這些書源；空的不限
  @State private var picked: Set<String> = []
  /// 展開「可能不相關」
  @State private var more = false
  @FocusState private var focus: Bool

  private var kind: String { Prefs.shared.string("searchKind").isEmpty ? "all" : Prefs.shared.string("searchKind") }
  private var history: [String] { Prefs.shared.strings("searchHistory") }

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
    VStack(spacing: 0) {
      HStack(spacing: 4) {
        IconButton("arrow_back_ios_new", "返回", size: 20) { Nav.pop() }
        InputBox(icon: "search") {
          TextField(tr("書名、作者或關鍵字"), text: $key).submitLabel(.search).focused($focus).onSubmit(run).autocorrectionDisabled()
          if m.searching { IconButton("stop_circle_outlined", "停止", size: 22, color: cs.soft) { m.stop() }.frame(width: 28, height: 28) }
        }
      }.padding(.leading, 6).padding(.trailing, 12).frame(height: 56)
      if m.searching { ThinProgress(value: Double(m.done) / Double(max(m.asked, 1))) } else { Color.clear.frame(height: 3) }
      if only == nil {
        Segmented(items: [("all", "全部"), ("text", "小說"), ("comic", "漫畫"), ("audio", "有聲"), ("video", "影片")], value: Binding(get: { kind }, set: { v in
          Prefs.shared.set("searchKind", v)
          if !key.trimmed.isEmpty { run() }
        }), height: 36).padding(EdgeInsets(top: 6, leading: 16, bottom: 0, trailing: 16))
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 8) {
            Chip(icon: "tune", text: picked.isEmpty ? "指定書源" : "已選 \(picked.count) 個", on: !picked.isEmpty) { pickSources() }
            Chip(icon: "close", text: skip.isEmpty ? "排除書源" : "已排除 \(skip.count) 個", on: !skip.isEmpty) { pickSources(exclude: true) }
            Chip(text: batch == 0 ? "一次搜全部" : "一次搜 \(batch) 個", on: batch > 0) { pickBatch() }
            ForEach([""] + app.groups + (app.aidoku.isEmpty ? [] : ["Aidoku"]), id: \.self) { g in
              Chip(text: g.isEmpty ? "全部書源" : g, on: picked.isEmpty && group == g) {
                group = g
                picked = []
              }
            }
          }.padding(.horizontal, 16).padding(.vertical, 8)
        }
      }
      if m.asked > 0 { summary }
      if m.shown.isEmpty, m.others.isEmpty, !m.searching {
        if m.asked == 0 { past } else {
          EmptyHint(icon: "search_off", title: "沒有找到", message: m.title != .all || m.from != nil ? "目前有篩選，切回「全部」看看" : "試試別的關鍵字，或到書源頁啟用更多書源") {
            VStack(spacing: 10) {
              ForEach(m.words, id: \.self) { w in Button(tr("搜「\(w)」")) { related(w) }.buttonStyle(FilledStyle(kind: .neutral, height: 38)) }
              next
            }
          }
        }
      } else { results }
    }
    .background(cs.bg.color.ignoresSafeArea())
    .onAppear {
      if key.isEmpty, m.asked == 0 {
        key = initial
        if initial.isEmpty { focus = true } else { run() }
      }
    }
    .onDisappear { if !Overlay.covered { m.stop() } }
  }

  /// 一直不想搜的書源
  private var skip: Set<String> { Set(Prefs.shared.strings("searchExclude")) }
  private var batch: Int { Int(Prefs.shared.num("searchBatch")) }

  /// 進度與篩選
  private var summary: some View {
    VStack(spacing: 6) {
      HStack(spacing: 8) {
        Button { Sheet.show(0.7) { SearchSources(m: m) } } label: {
          HStack(spacing: 4) {
            Text(tr("\(m.done)/\(m.rows.count) 個書源 · \(m.found) 本書")).fs(13)
            if m.failed > 0 { Text(tr("· \(m.failed) 個失敗")).fs(13) }
            Icon("chevron_right", 16)
          }.fg(cs.soft).frame(height: 30).contentShape(Rectangle())
        }.buttonStyle(.plain)
        Spacer()
        if let f = m.from { Chip(icon: "close", text: m.rows.first { $0.id == f }?.name ?? "", on: true) { m.from = nil } }
      }
      Segmented(items: [(SearchModel.TitleFilter.all, "全部"), (.contains, "書名包含"), (.same, "書名相同")], value: Binding(get: { m.title }, set: { m.title = $0 }), height: 34)
      if !m.words.isEmpty, !m.shown.isEmpty {
        HStack(spacing: 8) {
          Text(tr("相關")).fs(12).fg(cs.soft)
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
              ForEach(m.words, id: \.self) { w in
                Button { related(w) } label: { Text(w).fs(13, .medium).fg(cs.accent).lineLimit(1).padding(.vertical, 5).contentShape(Rectangle()) }.buttonStyle(.plain)
                  .contextMenu { Button(tr("不要再顯示「\(w)」"), role: .destructive) { m.hide(w) } }
              }
            }
          }
        }
      }
    }.padding(EdgeInsets(top: 2, leading: 16, bottom: 4, trailing: 16))
  }

  private var results: some View {
    ScrollView {
      LazyVStack(spacing: 0) {
        ForEach(m.shown) { g in
          tile(g)
          Line(indent: 108)
        }
        if !m.others.isEmpty {
          let open = more || (m.shown.isEmpty && !m.searching)
          Button { more.toggle() } label: {
            HStack {
              Text(tr("可能不相關（\(m.others.count) 本）")).fs(14, .semibold)
              Spacer()
              Icon(open ? "expand_less" : "expand_more")
            }.fg(cs.soft).padding(.horizontal, 20).frame(height: 50).contentShape(Rectangle())
          }.buttonStyle(.plain)
          if open {
            ForEach(m.others) { g in
              tile(g)
              Line(indent: 108)
            }
          }
        }
        next.padding(.vertical, 16)
      }
      .padding(.bottom, 24)
      .background(GeometryReader { g in Color.clear.preference(key: TopKey.self, value: g.frame(in: .named("search")).minY) })
    }
    .coordinateSpace(name: "search")
    .onPreferenceChange(TopKey.self) { y in Task { @MainActor in m.away = y < -60 } }
    .scrollDismissesKeyboard(.immediately)
    .overlay(alignment: .top) {
      if m.fresh > 0 { Button(tr("有 \(m.fresh) 本新結果")) { m.refresh(force: true) }.buttonStyle(FilledStyle(height: 36)).shadow(color: .black.opacity(0.15), radius: 8, y: 3).padding(.top, 8) }
    }
  }
  private struct TopKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value += nextValue() }
  }

  /// 還有沒搜的書源、或還有下一頁
  @ViewBuilder private var next: some View {
    if !m.searching {
      if m.left > 0 { Button(tr("繼續搜（還有 \(m.left) 個書源）")) { m.goOn(batch) }.buttonStyle(FilledStyle(kind: .neutral, height: 40)) } else if m.canPage {
        Button(tr("載入更多")) { m.nextPage() }.buttonStyle(FilledStyle(kind: .neutral, height: 40))
      }
    }
  }

  /// 點了相關詞
  private func related(_ w: String) {
    SearchWords.tapped(w, from: m.key)
    key = w
    run()
  }
  private func pickBatch() {
    let l = [0, 20, 50, 100]
    Sheet.pick(l.map { (batch == $0 ? "radio_button_checked" : "radio_button_unchecked", $0 == 0 ? "一次搜全部書源" : "一次搜 \($0) 個，再按「繼續搜」") }) { Prefs.shared.set("searchBatch", l[$0]) }
  }

  @ViewBuilder private var past: some View {
    if history.isEmpty { EmptyHint(icon: "travel_explore", title: "輸入書名或作者開始搜尋") } else {
      ScrollView {
        VStack(alignment: .leading, spacing: 4) {
          HStack {
            SectionLabel("搜尋紀錄")
            Spacer()
            Button(tr("清除")) {
              Prefs.shared.set("searchHistory", [String]())
              SearchWords.forget()
            }.buttonStyle(FilledStyle(kind: .text, height: 36))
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

  private func tile(_ g: SearchModel.Group) -> some View {
    let b = g.best, kinds = b.kind.splitting("[,，\\s]+").filter { !$0.isEmpty }.prefix(3)
    return Button { Nav.push { DetailView(book: b) } } label: {
      HStack(alignment: .top, spacing: 16) {
        BookCover(book: b)
        VStack(alignment: .leading, spacing: 0) {
          Text(b.name).fs(16, .bold).lineLimit(1)
          HStack(spacing: 4) {
            Text(b.author.isEmpty ? tr("佚名") : b.author).fs(13).fg(cs.accent).lineLimit(1).padding(.trailing, 4)
            Tag("\(g.sources) 個來源")
            if let t = [1: "有聲", 2: "漫畫", 4: "影片"][b.type] { Tag(t) }
          }.padding(.top, 4)
          if !kinds.isEmpty { Wrap(spacing: 4, run: 4) { ForEach(Array(kinds.enumerated()), id: \.offset) { Tag($1, cs.tertiary) } }.padding(.top, 6) }
          if !b.intro.isEmpty { Text(b.intro.replacing("\\s+") { _ in " " }).fs(12.5).fg(cs.soft).lineSpacing(3).lineLimit(2).multilineTextAlignment(.leading).padding(.top, 6) }
          if !b.lastChapter.isEmpty { Text(tr("最新：") + b.lastChapter).fs(12).fg(cs.soft.alpha(0.7)).lineLimit(1).padding(.top, 4) }
        }.frame(maxWidth: .infinity, alignment: .leading)
      }.padding(.horizontal, 20).padding(.vertical, 12).contentShape(Rectangle())
    }.buttonStyle(Press())
  }

  private func run() {
    let k = key.trimmed
    if k.isEmpty { return }
    focus = false
    Prefs.shared.set("searchHistory", Array(([k] + history.filter { $0 != k }).prefix(30)))
    let out = skip
    let src = app.sources.filter { s in
      if let only { return s.url == only }
      if !picked.isEmpty { return picked.contains(s.url) }
      return s.enabled && !out.contains(s.url) && !s.searchUrl.isEmpty && (group.isEmpty || s.group.contains(group)) && Self.matches(s, kind)
    }
    let aid = only != nil ? [] : !picked.isEmpty ? app.aidoku.filter { picked.contains($0.origin) }
      : (group.isEmpty || group == "Aidoku") ? app.aidoku.filter { $0.enabled && !out.contains($0.origin) && (kind == "all" || kind == ($0.novel ? "text" : "comic")) } : []
    // 一次搜很多書源時，不要一直跳驗證網頁
    let quiet = src.count + aid.count > 1, kd = k.matches("^[a-z][:：]") ? "all" : kind
    let jobs = src.enumerated().map { i, s in
      SearchModel.Job(id: s.url, name: s.name, key: Self.prefix(s, kd) + k, kind: kd, pages: s.searchUrl.contains("page") || s.searchUrl.contains("Page")) { q, p in
        try await WebBook(s, on: ScriptWorker.search[i % ScriptWorker.search.count]).search(q, page: p).filter { kd == "all" || s.type != 0 || !s.name.contains("聚合") && !s.group.contains("聚合") || Self.fits($0, kd) }
      }
    } + aid.map { s in
      SearchModel.Job(id: s.origin, name: s.name, key: k, kind: "", pages: true) { q, p in try await AidokuRuntime.$quiet.withValue(quiet) { try await Aidoku.find(s, q, page: p) } }
    }
    more = false
    if jobs.isEmpty {
      m.reset()
      return app.show("沒有可用的書源，先到「書源」匯入")
    }
    if k != m.key { SearchWords.searched(k) }
    m.start(k, jobs, batch: only == nil && picked.isEmpty ? batch : 0, chosen: only.map { [$0] } ?? picked)
  }

  private func pickSources(exclude: Bool = false) {
    let l = app.sources.filter { !$0.searchUrl.isEmpty && !app.hiddenSources.contains($0.url) }.map { ($0.url, $0.name, [$0.enabled ? "" : "已停用", $0.group].filter { !$0.isEmpty }.joined(separator: " · "), Self.matches($0, kind)) }
    let all = l.filter(\.3) + l.filter { !$0.3 } + app.aidoku.map { ($0.origin, $0.name, "Aidoku" + ($0.enabled ? "" : " · 已停用"), true) }
    let p = exclude ? skip : picked
    Sheet.show(0.75) { PickSources(title: exclude ? "不搜這些書源" : "只搜這些書源", none: exclude ? "不排除" : "全部", all: all.map { ($0.0, $0.1, $0.2) }, picked: p) { x in
      if exclude { Prefs.shared.set("searchExclude", x.sorted()) } else { picked = x }
      m.refresh(force: true)
    } }
  }
  private struct PickSources: View {
    @Environment(\.cs) private var cs
    let title: String, none: String
    let all: [(String, String, String)]
    @State var picked: Set<String>
    let done: (Set<String>) -> Void
    @State private var q = ""
    var body: some View {
      VStack(spacing: 8) {
        HStack {
          Text(tr(title)).fs(16, .bold)
          Spacer()
          Button(tr("清除")) { picked = [] }.buttonStyle(FilledStyle(kind: .text, height: 38))
          Button(tr(picked.isEmpty ? none : "確定 (\(picked.count))")) { Nav.close { done(picked) } }.buttonStyle(FilledStyle(height: 38))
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

// MARK: - 搜尋的進行與整理

@MainActor
final class SearchModel: ObservableObject {
  struct Job {
    let id: String, name: String, key: String, kind: String, pages: Bool
    let run: (String, Int) async throws -> [Book]
  }
  struct Group: Identifiable {
    let id: Int
    var level: Int
    var title: SearchRank.Title
    var books: [Book]
    /// 優先用有封面又有作者的那筆
    var best: Book { books.first { !$0.coverUrl.isEmpty && !$0.author.isEmpty } ?? books.first { !$0.coverUrl.isEmpty } ?? books.first { !$0.author.isEmpty } ?? books[0] }
    var sources: Int { Set(books.map(\.origin)).count }
  }
  enum State: Equatable { case waiting, running, ok, failed(String), cooling(Int) }
  struct Row: Identifiable {
    let id: String, name: String
    var state = State.waiting
    var count = 0, related = 0, seconds = 0.0, page = 0
    /// 最後一次有沒有拿到新書；沒有就不用再翻頁
    var fresh = false
    var check: SiteCheck?
  }
  enum TitleFilter { case all, contains, same }

  @Published private(set) var key = ""
  @Published private(set) var rows: [Row] = []
  @Published private(set) var shown: [Group] = []
  @Published private(set) var others: [Group] = []
  /// 捲下去之後才來的新結果，先不插進來
  @Published private(set) var fresh = 0
  /// 相關詞
  @Published private(set) var words: [String] = []
  private var mined: [String] = []
  @Published private(set) var searching = false
  @Published var title = TitleFilter.all { didSet { refresh(force: true) } }
  @Published var from: String? { didSet { refresh(force: true) } }
  var away = false { didSet { if oldValue, !away { refresh(force: true) } } }

  private var jobs: [Job] = []
  /// 使用者特別指定要搜的
  private var chosen: Set<String> = []
  private var groups: [Group] = []
  private var byName: [String: [Int]] = [:]
  private var have: Set<String> = []
  private var authors: [Int: String] = [:]
  private var rank = SearchRank("")
  private var task: Task<Void, Never>?
  private var pending = false
  private var turn = 0

  var asked: Int { rows.filter { $0.state != .waiting }.count + (searching ? queued : 0) }
  private var queued = 0
  var left: Int { rows.filter { $0.state == .waiting }.count }
  var done: Int {
    rows.filter {
      switch $0.state {
      case .waiting, .running: return false
      default: return true
      }
    }.count
  }
  var failed: Int { rows.filter { if case .failed = $0.state { return true } else { return false } }.count }
  var found: Int { groups.count }
  var canPage: Bool { zip(jobs, rows).contains { $0.pages && $1.state == .ok && $1.fresh && $1.related > 0 } }

  func reset() {
    task?.cancel()
    turn += 1
    jobs = []
    groups = []
    rows = []
    byName = [:]
    have = []
    authors = [:]
    queued = 0
    searching = false
    away = false
    from = nil
  }
  func start(_ k: String, _ l: [Job], batch: Int, chosen c: Set<String>) {
    reset()
    chosen = c
    key = k
    // 平常快的先搜，常失敗的排最後
    jobs = l.enumerated().map { ($0.offset, SearchHealth.cost($0.element.id), $0.element) }.sorted { ($0.1, $0.0) < ($1.1, $1.0) }.map(\.2)
    rows = jobs.map { Row(id: $0.id, name: $0.name) }
    rank = SearchRank(k)
    mined = []
    words = SearchWords.all(k, [])
    goOn(batch)
  }
  func stop() {
    task?.cancel()
    turn += 1
    searching = false
    queued = 0
    for i in rows.indices where rows[i].state == .running { rows[i].state = .waiting }
    refresh(force: !away)
    if !groups.isEmpty { think() }
  }
  func goOn(_ batch: Int) {
    let l = rows.indices.filter { rows[$0].state == .waiting }
    work(Array(batch > 0 ? l.prefix(batch) : l[...]))
  }
  func nextPage() { work(rows.indices.filter { jobs[$0].pages && rows[$0].state == .ok && rows[$0].fresh && rows[$0].related > 0 }) }
  func retry(_ id: String) {
    guard !searching, let i = rows.firstIndex(where: { $0.id == id }) else { return }
    work([i])
  }
  /// 使用者自己在網頁裡通過驗證後，再搜一次
  func verify(_ id: String) {
    guard let c = rows.first(where: { $0.id == id })?.check else { return }
    Task { if await host.solveChallenge(c.url, c.userAgent) { retry(id) } }
  }

  func hide(_ w: String) {
    SearchWords.hide(w)
    words = SearchWords.all(key, mined)
  }
  /// 從目前的結果統計相關詞
  private func think() {
    let me = turn, k = key, good = groups.filter { $0.level < SearchRank.unrelated }.map { SearchWords.Doc($0.best) }, other = groups.filter { $0.level >= SearchRank.unrelated }.map { SearchWords.Doc($0.best) }
    Task {
      let l = await Task.detached(priority: .utility) { SearchWords.mine(k, good, other) }.value
      if me == turn {
        mined = l
        words = SearchWords.all(k, l)
      }
    }
  }

  private enum End { case ok, later, wait(Int) }
  private func work(_ l: [Int]) {
    if l.isEmpty { return }
    task?.cancel()
    turn += 1
    let me = turn, t0 = Date()
    searching = true
    queued = l.count
    task = Task { [weak self] in
      await withTaskGroup(of: (Int, End, Bool).self) { g in
        var line = l.map { ($0, false) }, busy = 0
        func fill() {
          while busy < 8, !line.isEmpty {
            let (i, last) = line.removeFirst()
            busy += 1
            g.addTask { (i, await self?.one(i, me, last) ?? .ok, true) }
          }
        }
        fill()
        while let (i, e, slot) = await g.next() {
          if Task.isCancelled { return }
          if slot { busy -= 1 }
          switch e {
          case .ok: break
          case .later: line.append((i, true))
          case .wait(let s):
            // 等網站的冷卻時間過了再搜，不佔名額
            g.addTask {
              try? await Task.sleep(nanoseconds: UInt64(s + 1) * 1_000_000_000)
              if Task.isCancelled { return (i, .ok, false) }
              return (i, await self?.one(i, me, true) ?? .ok, false)
            }
          }
          fill()
        }
      }
      guard let self, self.turn == me else { return }
      self.searching = false
      self.queued = 0
      self.refresh()
      self.think()
      SearchHealth.save()
      Perf.add("搜尋全部書源", t0)
    }
  }

  private static var cache: [String: (Date, [Book])] = [:]
  private func one(_ i: Int, _ me: Int, _ last: Bool) async -> End {
    guard me == turn else { return .ok }
    let j = jobs[i], page = rows[i].page + 1, t0 = Date(), id = "\(j.id)|\(j.kind)|\(j.key)|\(page)", alone = jobs.count == 1
    if queued > 0 { queued -= 1 }
    rows[i].state = .running
    rows[i].check = nil
    do {
      let l: [Book]
      if let c = Self.cache[id], Date().timeIntervalSince(c.0) < 300 { l = c.1 } else {
        // 只搜一個書源時可能要使用者操作網頁，不限時
        l = alone ? try await j.run(j.key, page) : try await withLimit(25) { try await j.run(j.key, page) }
        if Self.cache.count > 400 { Self.cache = [:] }
        if !l.isEmpty { Self.cache[id] = (Date(), l) }
      }
      let r = rank
      let hits = await Task.detached(priority: .userInitiated) { l.map { ($0, r.hit($0), SearchRank.title($0.name) + "|\($0.type)", SearchRank.author($0.author)) } }.value
      guard me == turn else { return .ok }
      let ms = Date().timeIntervalSince(t0)
      var new = 0
      for (b, h, n, a) in hits where have.insert(b.origin + "|" + b.bookUrl + "|" + b.name).inserted {
        new += 1
        add(b, h, n, a)
      }
      rows[i].state = .ok
      rows[i].page = page
      rows[i].count += new
      rows[i].related += hits.filter { $0.1.level < SearchRank.unrelated }.count
      rows[i].fresh = new > 0
      rows[i].seconds = ms
      SearchHealth.note(j.id, Int(ms * 1000), ok: true)
      later()
      return .ok
    } catch {
      guard me == turn, !(error is CancellationError) else { return .ok }
      if let w = error as? SearchWait {
        rows[i].state = last ? .failed(w.localizedDescription) : .cooling(w.seconds)
        return last ? .ok : .wait(w.seconds)
      }
      rows[i].check = error as? SiteCheck
      if error is URLError, !last {
        rows[i].state = .running
        return .later
      }
      rows[i].state = .failed(error.localizedDescription)
      SearchHealth.note(j.id, 0, ok: false)
      return .ok
    }
  }

  /// 同名同作者合成一筆；有的書源沒給作者，就併進同名的那筆
  private func add(_ b: Book, _ h: SearchRank.Hit, _ name: String, _ author: String) {
    let same = byName[name] ?? []
    if let g = same.first(where: { authors[$0] == author }) ?? same.first(where: { author.isEmpty || authors[$0] == "" }) {
      groups[g].books.append(b)
      groups[g].level = min(groups[g].level, h.level)
      if h.title.rawValue < groups[g].title.rawValue { groups[g].title = h.title }
      if authors[g] == "" { authors[g] = author }
      return
    }
    byName[name, default: []].append(groups.count)
    authors[groups.count] = author
    groups.append(Group(id: groups.count, level: h.level, title: h.title, books: [b]))
  }

  private func later() {
    if pending { return }
    pending = true
    Task {
      try? await Task.sleep(nanoseconds: 350_000_000)
      pending = false
      refresh()
    }
  }
  func refresh(force: Bool = false) {
    // 剛排除的書源，已經搜到的也收起來；特別指定要搜的不受影響
    let out = Set(Prefs.shared.strings("searchExclude")).subtracting(chosen)
    let l = groups.compactMap { g -> Group? in
      if title == .same, g.title != .same { return nil }
      if title == .contains, g.title == .none { return nil }
      if from == nil, out.isEmpty { return g }
      var x = g
      x.books = g.books.filter { (from == nil || $0.origin == from) && !out.contains($0.origin) }
      return x.books.isEmpty ? nil : x
    }
    let good = l.filter { $0.level < SearchRank.unrelated }
    if away, !force, !shown.isEmpty {
      // 正在往下看：只更新已經在畫面上的
      let m = Dictionary(uniqueKeysWithValues: good.map { ($0.id, $0) })
      shown = shown.map { m[$0.id] ?? $0 }
      fresh = good.count - shown.count
      return
    }
    func order(_ x: [Group]) -> [Group] { x.map { ($0.level, -$0.sources, $0.id, $0) }.sorted { ($0.0, $0.1, $0.2) < ($1.0, $1.1, $1.2) }.map(\.3) }
    shown = order(good)
    others = order(l.filter { $0.level >= SearchRank.unrelated })
    fresh = 0
  }
}

/// 每個書源搜到幾本；點一下只看那個書源
private struct SearchSources: View {
  @Environment(\.cs) private var cs
  @ObservedObject var m: SearchModel
  var body: some View {
    let l = m.rows.enumerated().sorted { ($1.element.related, $1.element.count, $0.offset) < ($0.element.related, $0.element.count, $1.offset) }.map(\.element)
    let hit = l.filter { $0.count > 0 }.count
    VStack(alignment: .leading, spacing: 4) {
      Text(tr("各書源結果")).fs(16, .bold).padding(.horizontal, 20)
      Text(tr("\(hit) 個有結果 · \(m.failed) 個失敗 · 共 \(l.count) 個")).fs(13).fg(cs.soft).padding(.horizontal, 20)
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(l) { r in
            ListRow(title: r.name, subtitle: note(r), lines: 3, trailing: {
              if r.check != nil { Button(tr("去驗證")) { Nav.close { m.verify(r.id) } }.buttonStyle(FilledStyle(height: 32)) } else if case .failed = r.state {
                if !m.searching { Button(tr("重試")) { m.retry(r.id) }.buttonStyle(FilledStyle(kind: .neutral, height: 32)) }
              } else if r.count > 0 { Text(tr("\(r.count) 本")).fs(14, .semibold).fg(m.from == r.id ? cs.accent : cs.ink) }
            }, tap: r.count > 0 ? { Nav.close { m.from = m.from == r.id ? nil : r.id } } : nil)
              .contextMenu {
                Button(tr("以後不搜這個書源"), role: .destructive) {
                  Prefs.shared.set("searchExclude", Set(Prefs.shared.strings("searchExclude") + [r.id]).sorted())
                  m.refresh(force: true)
                }
              }
          }
        }
      }
    }
  }
  private func note(_ r: SearchModel.Row) -> String {
    switch r.state {
    case .waiting: return "還沒搜"
    case .running: return "搜尋中"
    case .cooling(let s): return "網站限制搜尋頻率，\(s) 秒後自動再搜"
    case .failed(let e): return e
    case .ok: return r.count == 0 ? "沒有結果" : String(format: "相關 %d 本・%.1f 秒", r.related, r.seconds)
    }
  }
}
