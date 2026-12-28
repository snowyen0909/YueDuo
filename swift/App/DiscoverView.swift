import SwiftUI

/// 綜合發現的資料：各書源的欄目，以及抓過的第一頁
@MainActor
final class DiscoverStore: ObservableObject {
  static let shared = DiscoverStore()
  @Published private(set) var feeds: [String: [Discover.Feed]] = [:]
  @Published private(set) var failed: [String: String] = [:]
  @Published private(set) var busy: Set<String> = []
  private var pages: [String: (at: Date, books: [Book])] = [:]
  private var flying: [String: Task<[Book], Error>] = [:]

  func load(_ l: [BookSource], refresh: Bool = false) async {
    if refresh { pages = [:] }
    await withTaskGroup(of: Void.self) { g in
      for s in l where refresh || (feeds[s.url] == nil && !busy.contains(s.url)) { g.addTask { await self.kinds(s, refresh) } }
    }
  }
  private func kinds(_ s: BookSource, _ refresh: Bool) async {
    busy.insert(s.url)
    failed[s.url] = nil
    do { feeds[s.url] = try await Discover.kinds(s, refresh: refresh) } catch { failed[s.url] = error.localizedDescription }
    busy.remove(s.url)
  }
  /// 第一頁半小時內不重抓
  func books(_ f: Discover.Feed, page: Int) async throws -> [Book] {
    if page == 1, let c = pages[f.id], c.at.timeIntervalSinceNow > -1800 { return c.books }
    // 同一頁正在抓就等它，不重複連線
    let k = "\(f.id)|\(page)", t = flying[k] ?? Task { try await Discover.books(f, page: page) }
    flying[k] = t
    defer { flying[k] = nil }
    do {
      let l = try await t.value
      if page == 1 { pages[f.id] = (Date(), l) }
      return l
    } catch {
      failed[f.source.url] = error.localizedDescription
      throw error
    }
  }
}

/// 好幾個欄目合成一份可以一直往下捲的書單
@MainActor
final class DiscoverList: ObservableObject {
  @Published private(set) var books: [Book] = []
  @Published private(set) var busy = false
  @Published private(set) var ended = false
  @Published private(set) var error: String?
  private var live: [Discover.Feed] = [], page = 1, run = 0, seen = Set<String>(), started: [String]?

  /// 書源陸續載入時會再叫一次；欄目沒變就不重抓，抓到新的之前先留著舊的
  func start(_ f: [Discover.Feed]) async {
    let ids = f.map(\.id)
    if ids == started { return }
    started = ids
    run += 1
    live = f
    page = 1
    seen = []
    if f.isEmpty { books = [] }
    busy = false
    ended = f.isEmpty
    error = nil
    await more()
  }
  func more() async {
    if busy || ended { return }
    busy = true
    let me = run, p = page, now = live, base = page == 1 ? [] : books, skip = seen
    var got: [Int: [Book]] = [:], left = Set<Int>()
    await withTaskGroup(of: (Int, [Book]?, String?).self) { g in
      for (i, f) in now.enumerated() {
        g.addTask { do { return (i, try await DiscoverStore.shared.books(f, page: p), nil) } catch { return (i, nil, error.localizedDescription) } }
      }
      for await (i, l, e) in g {
        if me != run { continue }
        if let l {
          got[i] = l
          if !l.isEmpty, now[i].url.contains("page") { left.insert(i) }
          // 先到的先顯示，全部到齊前順序還會調整
          let n = base + Discover.merge(now.indices.map { got[$0] ?? [] }, skip: skip)
          if !n.isEmpty { books = n }
        } else { error = e }
      }
    }
    if me != run { return }
    let fresh = books.count > base.count
    seen = Set(books.map(Discover.key))
    live = now.indices.filter(left.contains).map { now[$0] }
    page += 1
    ended = live.isEmpty || !fresh
    busy = false
  }
}

struct DiscoverView: View {
  enum Tab: String, CaseIterable { case home = "推薦", done = "完本", fresh = "新書", rank = "榜單", category = "分類", source = "書源" }
  @Environment(\.cs) private var cs
  @EnvironmentObject private var app: AppState
  @ObservedObject private var store = DiscoverStore.shared
  @State private var tab: Tab
  @State private var type = Int(KvStore.shared.get("discoverType") ?? "") ?? 0
  @State private var round = 0
  @State private var pickedKey = ""

  init(start: Tab = .home) { _tab = State(initialValue: start) }

  private var types: [Int] { [0, 1, 2, 4].filter { t in app.exploreSources.contains { Discover.type($0) == t } } }
  private var kind: Int { types.contains(type) ? type : types.first ?? 0 }
  private var sources: [BookSource] { Discover.chosen(app.exploreSources, type: kind) }
  private var all: [Discover.Feed] { sources.flatMap { store.feeds[$0.url] ?? [] } }
  private static let names = [0: "小說", 1: "聽書", 2: "漫畫", 4: "影片"]

  var body: some View {
    let src = sources, feeds = all, waiting = src.contains { store.busy.contains($0.url) }
    Page("綜合發現") {
      if types.count > 1 {
        Menu { ForEach(types, id: \.self) { t in Button(tr(Self.names[t] ?? "")) { KvStore.shared.put("discoverType", "\(t)"); type = t } } } label: {
          HStack(spacing: 2) { Text(tr(Self.names[kind] ?? "")).fs(14, .bold); Icon("expand_more", 18) }.fg(cs.ink).padding(.leading, 12).padding(.trailing, 6).frame(height: 34).background(cs.deep.color, in: Capsule())
        }
      }
      Button { SourcesSheet.show(app.exploreSources.filter { Discover.type($0) == kind }, src.map(\.url), kind) { round += 1 } } label: {
        Text(tr("\(src.count) 個書源")).fs(13, .semibold).fg(cs.accent).padding(.horizontal, 12).frame(height: 34).background(cs.tint.color, in: Capsule())
      }.buttonStyle(.plain).padding(.leading, 8)
      IconButton("refresh", "重新整理", size: 22) { Task { await store.load(src, refresh: true); round += 1 } }
    } content: {
      VStack(spacing: 0) {
        HStack(spacing: 0) {
          ForEach(Tab.allCases, id: \.self) { t in
            Button { tab = t } label: {
              Text(tr(t.rawValue)).fs(15.5, tab == t ? .bold : .regular).fg(tab == t ? cs.ink : cs.soft).frame(maxWidth: .infinity).frame(height: 40)
                .overlay(alignment: .bottom) { if tab == t { Capsule().fill(cs.ink.color).frame(width: 24, height: 2.5) } }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityAddTraits(tab == t ? .isSelected : [])
          }
        }.padding(.horizontal, 10).padding(.bottom, 8)
        if feeds.isEmpty {
          if waiting || src.contains(where: { store.feeds[$0.url] == nil && store.failed[$0.url] == nil }) { Busy() } else {
            EmptyHint(icon: "cloud_off", title: "載入失敗", message: src.compactMap { s in store.failed[s.url].map { "\(s.name)：\($0)" } }.joined(separator: "\n")) {
              Button(tr("重試")) { Task { await store.load(src, refresh: true) } }.buttonStyle(FilledStyle(kind: .outline))
            }.padding(.top, 60)
          }
        } else { content(feeds).id("\(kind)|\(tab.rawValue)|\(round)") }
      }
    }
    .task(id: src.map(\.url)) { await store.load(src) }
  }

  @ViewBuilder private func content(_ f: [Discover.Feed]) -> some View {
    switch tab {
    case .home: DiscoverHome(feeds: f, sources: sources) { t, k in pickedKey = k; tab = t }
    case .done: FeedPage(feeds: f.filter { $0.sections.contains(.done) }, finished: true)
    case .fresh: FeedPage(feeds: f.filter { $0.sections.contains(.fresh) })
    case .rank: FeedPage(feeds: f.filter { $0.sections.contains(.rank) }, ranked: true)
    case .category: CategoryPage(feeds: f, sources: sources, start: pickedKey)
    case .source: SourcePage(feeds: f, sources: sources)
    }
  }
}

/// 挑哪些書源參與
private struct SourcesSheet: View {
  @Environment(\.cs) private var cs
  let all: [BookSource], type: Int
  let done: () -> Void
  @State var on: [String]
  @State private var q = ""

  static func show(_ all: [BookSource], _ on: [String], _ type: Int, _ done: @escaping () -> Void) { Sheet.show(0.75) { SourcesSheet(all: all, type: type, done: done, on: on) } }
  var body: some View {
    let k = q.trimmed
    VStack(spacing: 0) {
      HStack {
        VStack(alignment: .leading, spacing: 2) { Text(tr("參與的書源")).fs(18, .heavy); Text(tr("已選 \(on.count) 個，最多 \(Discover.limit) 個")).fs(12).fg(cs.soft) }
        Spacer()
        Button(tr("完成")) {
          Discover.choose(on, type: type)
          Nav.close(then: done)
        }.buttonStyle(FilledStyle(height: 38)).disabled(on.isEmpty)
      }.padding(EdgeInsets(top: 0, leading: 20, bottom: 10, trailing: 16))
      InputBox(icon: "search") { TextField(tr("搜尋 \(all.count) 個書源"), text: $q) }.padding(.horizontal, 16).padding(.bottom, 6)
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(all.filter { k.isEmpty || $0.name.localizedCaseInsensitiveContains(k) || $0.group.localizedCaseInsensitiveContains(k) }, id: \.url) { s in
            let x = on.contains(s.url)
            ListRow(icon: x ? "check_circle" : "radio_button_unchecked", title: s.name, subtitle: s.group) {
              if x { on.removeAll { $0 == s.url } } else if on.count < Discover.limit { on.append(s.url) } else { AppState.shared.show("最多選 \(Discover.limit) 個") }
            }
          }
        }
      }
    }
  }
}

// MARK: 推薦

private struct DiscoverHome: View {
  @Environment(\.cs) private var cs
  @EnvironmentObject private var app: AppState
  let feeds: [Discover.Feed], sources: [BookSource]
  let go: (DiscoverView.Tab, String) -> Void
  @StateObject private var list = DiscoverList()
  @State private var top = 0
  @State private var shift = 0
  @State private var rest: [Book] = []
  @State private var rank = 0

  /// 每個書源各出一個最能代表的欄目：先推薦、再榜單，都沒有就第一個
  private var lead: [Discover.Feed] {
    sources.compactMap { s in
      let l = feeds.filter { $0.source.url == s.url }
      return l.first { $0.sections.contains(.pick) } ?? l.first { $0.sections.contains(.rank) } ?? l.first
    }
  }
  private var ranks: [Discover.Feed] { sources.compactMap { s in feeds.first { $0.source.url == s.url && $0.sections.contains(.rank) } } }

  var body: some View {
    let books = list.books, star = Array(books.prefix(5))
    let ranks = ranks, cats = Discover.grouped(feeds.filter { $0.sections.contains(.category) })
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        if books.isEmpty {
          if list.busy || !list.ended { Busy().padding(.top, 60) } else { EmptyHint(icon: "inbox_outlined", title: "沒有抓到書", message: list.error).padding(.top, 60) }
        } else {
          SectionTitle("今日精選")
          TabView(selection: $top) { ForEach(star.indices, id: \.self) { i in feature(star[i]).padding(.horizontal, 16).tag(i) } }
            .tabViewStyle(.page(indexDisplayMode: .never)).frame(height: 150)
          HStack(spacing: 6) { ForEach(star.indices, id: \.self) { i in Capsule().fill((i == top ? cs.accent : cs.line).color).frame(width: i == top ? 18 : 6, height: 6) } }.frame(maxWidth: .infinity).padding(.top, 10)
          if !rest.isEmpty {
            SectionTitle("為你推薦") { if rest.count > 8 { Button { shift = (shift + 8) % rest.count } label: { IconLabel("refresh", "換一批") }.buttonStyle(FilledStyle(kind: .text, height: 32)) } }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: 4), spacing: 14) {
              ForEach((0..<min(8, rest.count)).map { rest[(shift + $0) % rest.count] }) { b in
                Button { Nav.push { DetailView(book: b) } } label: {
                  VStack(alignment: .leading, spacing: 2) {
                    FitCover(book: b)
                    Text(b.name).fs(12.5, .semibold).lineLimit(1).padding(.top, 6)
                    Text(b.author.isEmpty ? b.originName : b.author).fs(11).fg(cs.soft).lineLimit(1)
                  }.contentShape(Rectangle())
                }.buttonStyle(.plain)
              }
            }.padding(.horizontal, 16)
          }
        }
        if !ranks.isEmpty {
          SectionTitle("熱榜") { Button(tr("完整榜單")) { go(.rank, "") }.buttonStyle(FilledStyle(kind: .text, height: 32)) }
          let r = min(rank, ranks.count - 1)
          if ranks.count > 1 { ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 8) { ForEach(ranks.indices, id: \.self) { i in Chip(text: ranks[i].source.name, on: i == r) { rank = i } } }.padding(.horizontal, 16).padding(.bottom, 4) } }
          RankTop(feed: ranks[r]).id(ranks[r].id)
        }
        if !cats.isEmpty {
          SectionTitle("分類") { Button(tr("全部分類")) { go(.category, "") }.buttonStyle(FilledStyle(kind: .text, height: 32)) }
          Wrap { ForEach(cats.prefix(12), id: \.name) { c in Chip(text: c.name) { go(.category, c.name) } } }.padding(.horizontal, 16)
        }
      }.padding(.bottom, 40)
    }
    .task(id: lead.map(\.id)) { await list.start(lead) }
    .onChange(of: list.books) { l in rest = Discover.taste(Array(l.dropFirst(5)), like: app.books) }
  }
  private func feature(_ b: Book) -> some View {
    Button { Nav.push { DetailView(book: b) } } label: {
      HStack(alignment: .top, spacing: 14) {
        BookCover(book: b, width: 84)
        VStack(alignment: .leading, spacing: 5) {
          Text(b.originName).fs(11.5, .semibold).fg(cs.accent).lineLimit(1)
          Text(b.name).fs(17, .heavy).lineLimit(1)
          Text([b.author, b.kind.splitting("[,，\\s]+").first ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")).fs(12.5).fg(cs.soft).lineLimit(1)
          Text(b.intro.replacing("\\s+") { _ in " " }).fs(12.5).fg(cs.soft).lineSpacing(3).lineLimit(2).multilineTextAlignment(.leading)
        }.frame(maxWidth: .infinity, alignment: .leading)
      }.padding(14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(cs.card.color, in: RoundedRectangle(cornerRadius: 22))
    }.buttonStyle(.plain)
  }
}

private struct RankTop: View {
  let feed: Discover.Feed
  @StateObject private var list = DiscoverList()
  @Environment(\.cs) private var cs
  var body: some View {
    VStack(spacing: 0) {
      if list.books.isEmpty { if list.error != nil { Text(list.error ?? "").fs(12.5).fg(cs.soft).padding(24) } else { Spinner(size: 24, width: 2).padding(24) } }
      ForEach(Array(list.books.prefix(5).enumerated()), id: \.element.id) { i, b in DiscoverRow(book: b, rank: i + 1) }
    }.frame(maxWidth: .infinity).task { await list.start([feed]) }
  }
}

// MARK: 書單

/// 一本書一列；右邊可以直接加入書架
private struct DiscoverRow: View {
  @Environment(\.cs) private var cs
  @EnvironmentObject private var app: AppState
  let book: Book
  var rank: Int?
  var finished = false
  var body: some View {
    let on = app.books.contains { $0.id == book.id }
    let state = (Discover.finished(book) ?? (finished ? true : nil)).map { $0 ? "完結" : "連載中" }
    Button { Nav.push { DetailView(book: book) } } label: {
      HStack(spacing: 12) {
        if let rank { Text("\(rank)").fs(16, .heavy).fg(rank <= 3 ? cs.accent : cs.soft).frame(width: 26) }
        BookCover(book: book, width: rank == nil ? 60 : 46)
        VStack(alignment: .leading, spacing: 4) {
          Text(book.name).fs(15.5, .bold).lineLimit(1)
          Text([book.author, state ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")).fs(12.5).fg(cs.soft).lineLimit(1)
          if rank == nil {
            let t = book.intro.isEmpty ? book.lastChapter : book.intro
            if !t.isEmpty { Text(t.replacing("\\s+") { _ in " " }).fs(12.5).fg(cs.soft).lineLimit(1) }
          }
          Text(book.originName).fs(11.5, .semibold).fg(cs.accent).lineLimit(1)
        }.frame(maxWidth: .infinity, alignment: .leading)
        IconButton(on ? "bookmark" : "add", on ? "已在書架" : "加入書架", size: 22, color: on ? cs.accent : cs.soft) {
          if on { return }
          app.addBook(book)
          app.show("已加入書架")
        }
      }.padding(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 8)).contentShape(Rectangle())
    }.buttonStyle(.plain)
  }
}

private struct FeedList: View {
  @Environment(\.cs) private var cs
  let feeds: [Discover.Feed]
  var ranked = false, finished = false, filter = false
  @StateObject private var list = DiscoverList()
  @State private var state = 0
  var body: some View {
    let shown = state == 0 ? list.books : list.books.filter { Discover.finished($0) == (state == 2) }
    LazyVStack(spacing: 0) {
      if filter, list.books.contains(where: { Discover.finished($0) != nil }) {
        HStack(spacing: 8) { ForEach(Array(["全部", "連載", "完結"].enumerated()), id: \.offset) { i, t in Chip(text: t, on: state == i) { state = i } }; Spacer() }.padding(.horizontal, 16).padding(.vertical, 6)
      }
      ForEach(Array(shown.enumerated()), id: \.element.id) { i, b in
        DiscoverRow(book: b, rank: ranked ? i + 1 : nil, finished: finished).onAppear { if i >= shown.count - 6 { Task { await list.more() } } }
      }
      if list.busy || (!list.ended && (state == 0 || !shown.isEmpty)) { Spinner(size: 24, width: 2).padding(24) } else if shown.isEmpty {
        EmptyHint(icon: list.error == nil ? "inbox_outlined" : "cloud_off", title: list.error == nil || !list.books.isEmpty ? "沒有符合的書" : "載入失敗", message: list.books.isEmpty ? list.error : nil).padding(.top, 40)
      }
    }.task(id: feeds.map(\.id)) { await list.start(feeds) }
    // 篩選後不夠一個畫面就再往後抓，抓到兩百本還沒有就停
    .task(id: "\(state)|\(list.busy)|\(list.books.count)") { if state != 0, !list.busy, shown.count < 6, list.books.count < 200 { await list.more() } }
  }
}

/// 完本、新書、榜單：上面選欄目，下面是書單
private struct FeedPage: View {
  let feeds: [Discover.Feed]
  var ranked = false, finished = false
  @State private var name = ""
  var body: some View {
    // 不同榜單混在一起名次沒有意義，榜單沒有「全部」，從第一個開始
    let g = Discover.grouped(feeds), now = g.first { $0.name == name } ?? (ranked ? g.first : nil)
    if feeds.isEmpty { EmptyHint(icon: "inbox_outlined", title: "這些書源沒有這類欄目").padding(.top, 80) } else {
      ScrollView {
        VStack(spacing: 0) {
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
              if !ranked { Chip(text: "全部", on: now == nil) { name = "" } }
              ForEach(g, id: \.name) { c in Chip(text: c.name, on: c.name == now?.name) { name = c.name } }
            }.padding(.horizontal, 16).padding(.vertical, 4)
          }
          // 「全部」每個書源只取一個欄目，免得一次連太多次
          let one = now?.feeds ?? feeds.reduce(into: [Discover.Feed]()) { l, f in if !l.contains(where: { $0.source.url == f.source.url }) { l.append(f) } }
          if ranked, one.count > 1 { ForEach(one) { f in SectionTitle(f.source.name); RankTop(feed: f) } } else { FeedList(feeds: one, ranked: ranked, finished: finished).id(now?.name ?? "") }
        }.padding(.bottom, 40)
      }
    }
  }
}

private struct CategoryPage: View {
  @Environment(\.cs) private var cs
  let feeds: [Discover.Feed], sources: [BookSource]
  @State private var only = ""
  @State private var name: String
  @State private var open = false
  init(feeds: [Discover.Feed], sources: [BookSource], start: String) {
    self.feeds = feeds
    self.sources = sources
    _name = State(initialValue: start)
  }
  var body: some View {
    let g = Discover.grouped(feeds.filter { $0.sections.contains(.category) && (only.isEmpty || $0.source.url == only) }), now = g.first { $0.name == name } ?? g.first
    ScrollView {
      VStack(spacing: 0) {
        SourceChips(sources: sources, all: true, value: $only)
        if let now {
          VStack(spacing: 8) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
              ForEach(open ? g : Array(g.prefix(12)), id: \.name) { c in KindButton(text: c.name, on: c.name == now.name) { name = c.name } }
            }
            if g.count > 12 { Button { open.toggle() } label: { IconLabel(open ? "expand_less" : "expand_more", open ? "收起" : "展開全部 \(g.count) 個分類") }.buttonStyle(FilledStyle(kind: .text, height: 36)) }
          }.padding(12).background(cs.card.color, in: RoundedRectangle(cornerRadius: 20)).padding(EdgeInsets(top: 4, leading: 16, bottom: 6, trailing: 16))
          FeedList(feeds: now.feeds, filter: true).id(only + now.name)
        } else { EmptyHint(icon: "inbox_outlined", title: "這些書源沒有這類欄目").padding(.top, 60) }
      }.padding(.bottom, 40)
    }
  }
}

private struct SourcePage: View {
  @Environment(\.cs) private var cs
  let feeds: [Discover.Feed], sources: [BookSource]
  @State private var url = ""
  @State private var feed = ""
  var body: some View {
    let have = sources.filter { s in feeds.contains { $0.source.url == s.url } }, now = have.first { $0.url == url } ?? have.first
    let l = feeds.filter { $0.source.url == now?.url }, f = l.first { $0.id == feed } ?? l.first
    ScrollView {
      VStack(spacing: 0) {
        SourceChips(sources: have, value: Binding(get: { now?.url ?? "" }, set: { url = $0 }))
        ScrollView(.horizontal, showsIndicators: false) { LazyHStack(spacing: 8) { ForEach(l) { x in Chip(text: x.title, on: x.id == f?.id) { feed = x.id } } }.padding(.horizontal, 16) }.frame(height: 42)
        if let f { FeedList(feeds: [f], filter: true).id(f.id) }
      }.padding(.bottom, 40)
    }
  }
}
private struct SourceChips: View {
  let sources: [BookSource]
  var all = false
  @Binding var value: String
  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 8) {
        if all { Chip(text: "全部書源", on: value.isEmpty) { value = "" } }
        ForEach(sources, id: \.url) { s in Chip(text: s.name, on: value == s.url) { value = s.url } }
      }.padding(.horizontal, 16).padding(.vertical, 4)
    }
  }
}
private struct KindButton: View {
  @Environment(\.cs) private var cs
  let text: String, on: Bool
  let tap: () -> Void
  var body: some View {
    Button(action: tap) { Text(text).fs(14, on ? .bold : .medium).lineLimit(1).minimumScaleFactor(0.75).fg(on ? cs.accent.on : cs.ink).padding(.horizontal, 6).frame(maxWidth: .infinity).frame(height: 40).background((on ? cs.accent : cs.deep).color, in: RoundedRectangle(cornerRadius: 12)) }.buttonStyle(.plain)
  }
}
