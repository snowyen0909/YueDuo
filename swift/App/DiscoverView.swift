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

  /// 書源再多，一次也只連幾個
  func load(_ l: [BookSource], refresh: Bool = false) async {
    if refresh { pages = [:] }
    var rest = l.filter { refresh || feeds[$0.url] == nil }.makeIterator()
    await withTaskGroup(of: Void.self) { g in
      func next() { if let s = rest.next() { g.addTask { await self.kinds(s, refresh) } } }
      for _ in 0..<6 { next() }
      for await _ in g { next() }
    }
  }
  private func kinds(_ s: BookSource, _ refresh: Bool) async {
    if busy.contains(s.url) || (!refresh && feeds[s.url] != nil) { return }
    busy.insert(s.url)
    failed[s.url] = nil
    do { feeds[s.url] = try await Discover.kinds(s, refresh: refresh) } catch { failed[s.url] = error.localizedDescription }
    busy.remove(s.url)
  }
  /// 用口味去搜的結果，一天一次
  private var wishes: [String: [Book]] = [:]
  func widen(_ t: Discover.Taste, _ src: [BookSource], _ type: Int, _ shelf: [Book]) async -> [Book] {
    let k = "\(type)|\(Discover.day())|\(Discover.wishes(t).map(\.word))"
    if let l = wishes[k] { return l }
    let l = await Discover.widen(t, Discover.usual(src, shelf))
    if !l.isEmpty { wishes[k] = l }
    return l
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
  /// 這本書是從哪些分類抓到的，書源沒標題材時用得上
  private(set) var tags: [String: Set<String>] = [:]
  /// 上榜名次與出現在幾個欄目，越高越熱門
  private(set) var hot: [String: Double] = [:]
  private var queue: [(feed: Discover.Feed, page: Int)] = [], run = 0, seen = Set<String>(), started: [String] = []
  /// 一次最多同時抓幾個欄目，其他的往下捲再抓
  private static let batch = 8

  /// 書源陸續載入時會再叫一次：多出來的欄目接著抓；有欄目被拿掉才整份重來
  func start(_ f: [Discover.Feed]) async {
    let ids = f.map(\.id)
    if ids == started { return }
    let old = Set(started)
    started = ids
    if !old.isEmpty, old.isSubset(of: ids) {
      queue = f.filter { !old.contains($0.id) }.map { ($0, 1) } + queue
      ended = queue.isEmpty
      if books.count < 24 { await more() }
      return
    }
    run += 1
    queue = f.map { ($0, 1) }
    seen = []
    tags = [:]
    hot = [:]
    books = []
    busy = false
    ended = f.isEmpty
    error = nil
    await more()
  }
  func more() async {
    if busy || queue.isEmpty { return }
    busy = true
    let me = run
    var enough = false
    while !enough, !queue.isEmpty {
      let now = Array(queue.prefix(Self.batch)), base = books, skip = seen
      queue.removeFirst(now.count)
      var got: [Int: [Book]] = [:]
      await withTaskGroup(of: (Int, [Book]?, String?).self) { g in
        for (i, x) in now.enumerated() {
          g.addTask { do { return (i, try await DiscoverStore.shared.books(x.feed, page: x.page), nil) } catch { return (i, nil, error.localizedDescription) } }
        }
        for await (i, l, e) in g {
          if me != run { continue }
          if let l {
            got[i] = l
            if now[i].feed.sections.contains(.category) { for b in l { tags[Discover.key(b), default: []].insert(now[i].feed.key) } }
            let f = now[i].feed, rank = f.sections.contains(.rank) && now[i].page == 1, plus = Discover.personal(f) ? 0.6 : f.sections.contains(.pick) ? 0.2 : 0.05
            for (n, b) in l.enumerated() { hot[Discover.key(b), default: 0] += rank ? max(0.2, 1 - Double(n) / 25) : plus }
            // 先到的先顯示，這一批到齊前順序還會調整
            books = base + Discover.merge(now.indices.map { got[$0] ?? [] }, skip: skip)
          } else { error = e }
        }
      }
      if me != run { return }
      seen = Set(books.map(Discover.key))
      // 沒有新書的欄目就是到底了
      queue += now.indices.filter { i in now[i].feed.url.contains("page") && (got[i] ?? []).contains { !skip.contains(Discover.key($0)) } }.map { (now[$0].feed, now[$0].page + 1) }
      enough = books.count > base.count && books.count >= 24
    }
    ended = queue.isEmpty
    busy = false
  }
}

/// 發現頁的「綜合發現」分頁
struct DiscoverView: View {
  enum Tab: String, CaseIterable { case home = "推薦", done = "完本", fresh = "新書", rank = "榜單", category = "分類" }
  @Environment(\.cs) private var cs
  @EnvironmentObject private var app: AppState
  @ObservedObject private var store = DiscoverStore.shared
  @State private var tab: Tab
  @State private var type = Int(KvStore.shared.get("discoverType") ?? "") ?? 0
  @State private var round = 0
  @State private var pickedKey = ""

  init(start: Tab = .home, type: Int? = nil) {
    _tab = State(initialValue: start)
    if let type { _type = State(initialValue: type) }
  }

  static let names = [0: "小說", 1: "聽書", 2: "漫畫", 4: "影片"]
  static func types(_ l: [BookSource]) -> [Int] { [0, 1, 2, 4].filter { t in l.contains { Discover.type($0) == t } } }
  private var types: [Int] { Self.types(app.discoverSources) }
  private var kind: Int { types.contains(type) ? type : types.first ?? 0 }

  var body: some View {
    let src = Discover.chosen(app.discoverSources, type: kind), feeds = src.flatMap { store.feeds[$0.url] ?? [] }
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        if types.count > 1 {
          Menu { ForEach(types, id: \.self) { t in Button(tr(Self.names[t] ?? "")) { KvStore.shared.put("discoverType", "\(t)"); type = t } } } label: {
            HStack(spacing: 2) { Text(tr(Self.names[kind] ?? "")).fs(14, .bold); Icon("expand_more", 18) }.fg(cs.ink).padding(.leading, 12).padding(.trailing, 6).frame(height: 34).background(cs.deep.color, in: Capsule())
          }.padding(.trailing, 8)
        }
        Button { Nav.push { DiscoverSettings(type: kind) } } label: {
          Text(tr("\(src.count) 個書源")).fs(13, .semibold).fg(cs.accent).padding(.horizontal, 12).frame(height: 34).background(cs.tint.color, in: Capsule())
        }.buttonStyle(.plain)
        if src.contains(where: { store.busy.contains($0.url) }) { Spinner(size: 16, width: 2).padding(.leading, 10) }
        Spacer()
        if Prefs.shared.bool("readerCompanion") {
          Button { Nav.push { AIPickView() } } label: { Duoyue().frame(width: 30, height: 30).frame(width: 40, height: 44).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel(tr("AI 推書"))
        }
        IconButton("search", "搜尋", size: 22) { Nav.push { SearchView() } }
        IconButton("history", "閱讀紀錄", size: 22) { Nav.push { HistoryView() } }
        IconButton("refresh", "重新整理", size: 22) { Task { await store.load(src, refresh: true); round += 1 } }
      }.padding(.leading, 16).padding(.trailing, 6)
      HStack(spacing: 0) {
        ForEach(Tab.allCases, id: \.self) { t in
          Button { tab = t } label: {
            Text(tr(t.rawValue)).fs(15.5, tab == t ? .bold : .regular).fg(tab == t ? cs.ink : cs.soft).lineLimit(1).frame(maxWidth: .infinity).frame(height: 40)
              .overlay(alignment: .bottom) { if tab == t { Capsule().fill(cs.ink.color).frame(width: 24, height: 2.5) } }.contentShape(Rectangle())
          }.buttonStyle(.plain).accessibilityAddTraits(tab == t ? .isSelected : [])
        }
      }.padding(.horizontal, 10).padding(.bottom, 8)
      if src.isEmpty {
        EmptyHint(icon: "explore_off_outlined", title: "書源都關掉了") { Button(tr("選擇書源")) { Nav.push { DiscoverSettings(type: kind) } }.buttonStyle(FilledStyle(kind: .outline)) }.padding(.top, 60)
      } else if feeds.isEmpty {
        if src.contains(where: { store.busy.contains($0.url) || (store.feeds[$0.url] == nil && store.failed[$0.url] == nil) }) { Busy() } else {
          EmptyHint(icon: "cloud_off", title: "載入失敗", message: src.prefix(6).compactMap { s in store.failed[s.url].map { "\(s.name)：\($0)" } }.joined(separator: "\n")) {
            Button(tr("重試")) { Task { await store.load(src, refresh: true) } }.buttonStyle(FilledStyle(kind: .outline))
          }.padding(.top, 60)
        }
      } else { content(feeds, src).id("\(kind)|\(tab.rawValue)|\(round)") }
    }.frame(maxHeight: .infinity, alignment: .top)
    .task(id: src.map(\.url)) { await store.load(src) }
  }

  /// 沒有新書、完本欄目時，從分類和榜單裡挑；各書源輪流，免得都抓同一家
  private func pool(_ f: [Discover.Feed]) -> [Discover.Feed] {
    let by = Dictionary(grouping: f.filter { !$0.sections.contains(.done) }, by: \.source.url).values.map { $0.sorted { $0.sections.contains(.category) && !$1.sections.contains(.category) } }.sorted { $0[0].id < $1[0].id }
    return (0..<(by.map(\.count).max() ?? 0)).flatMap { i in by.compactMap { i < $0.count ? $0[i] : nil } }
  }

  @ViewBuilder private func content(_ f: [Discover.Feed], _ src: [BookSource]) -> some View {
    switch tab {
    case .home: DiscoverHome(feeds: f, sources: src, type: kind) { t, k in pickedKey = k; tab = t }
    case .done: FeedPage(feeds: f.filter { $0.sections.contains(.done) }, finished: true, pool: pool(f))
    case .fresh: FeedPage(feeds: f.filter { $0.sections.contains(.fresh) }, pool: pool(f))
    case .rank: FeedPage(feeds: f.filter { $0.sections.contains(.rank) }, ranked: true)
    case .category: CategoryPage(feeds: f, sources: src, start: pickedKey)
    }
  }
}

/// 我的 → 綜合發現：關掉的書源不會出現在綜合發現，一般發現頁和搜尋不受影響
struct DiscoverSettings: View {
  @Environment(\.cs) private var cs
  @EnvironmentObject private var app: AppState
  @ObservedObject private var store = DiscoverStore.shared
  @State var type = 0
  @State private var q = ""

  var body: some View {
    let types = DiscoverView.types(app.discoverSources), now = types.contains(type) ? type : types.first ?? 0
    let all = app.discoverSources.filter { Discover.type($0) == now }, off = Discover.blocked, k = q.trimmed
    let shown = all.filter { k.isEmpty || $0.name.localizedCaseInsensitiveContains(k) || $0.group.localizedCaseInsensitiveContains(k) }
    Page("綜合發現") {
      More {
        Button(tr("全部開啟")) { Discover.block(Set(shown.map(\.url)), false) }
        Button(tr("全部關閉")) { Discover.block(Set(shown.map(\.url)), true) }
      }
    } content: {
      VStack(spacing: 0) {
        if types.count > 1 { Segmented(items: types.map { ($0, DiscoverView.names[$0] ?? "") }, value: Binding(get: { now }, set: { type = $0 })).padding(.horizontal, 16).padding(.bottom, 10) }
        InputBox(icon: "search") { TextField(tr("搜尋書源"), text: $q) }.padding(.horizontal, 16)
        ScrollView {
          LazyVStack(spacing: 0) {
            GroupCard {
              ListRow(icon: "psychology_outlined", title: "我的口味", trailing: { Icon("chevron_right") }) { Nav.push { TasteView(type: now) } }
              PrefSwitch("explore_outlined", "試新題材", "每 10 本換 1 本沒看過的", key: "discoverTry")
              PrefSwitch("search", "擴大找書", "用口味去書源搜，不只看分類和榜單", key: "discoverWiden")
            }.padding(.top, 10)
            SectionTitle("參與的書源") { Text("\(all.filter { !off.contains($0.url) }.count)／\(all.count)").fs(13).fg(cs.soft) }
            ForEach(shown, id: \.url) { s in
              let on = !off.contains(s.url), e = store.failed[s.url]
              ListRow(title: s.name, subtitle: on ? e ?? s.group : s.group, lines: 1, trailing: { YDSwitch(on: Binding(get: { on }, set: { Discover.block([s.url], !$0) })) }) { Discover.block([s.url], on) }
            }
            if shown.isEmpty { EmptyHint(icon: "inbox_outlined", title: all.isEmpty ? "沒有可用的發現頁" : "找不到「\(k)」").padding(.top, 60) }
          }.padding(.bottom, 40)
        }
      }
    }
  }
}

@MainActor func enter(_ b: Book) {
  Discover.opened(b)
  Nav.push { DetailView(book: b) }
}

/// 長按書：看詳情以外的快速操作
private struct BookMenu: ViewModifier {
  let book: Book
  func body(content: Content) -> some View {
    content.contextMenu {
      Button(tr("不喜歡，少推這類")) {
        Discover.dislike(book)
        AppState.shared.show("會少推這類書")
      }
      Button(tr("綜合發現不顯示「\(book.originName)」")) {
        Discover.block([book.origin], true)
        AppState.shared.show("已關閉，可在「我的 → 綜合發現」打開")
      }
    }
  }
}

private struct Offset: PreferenceKey {
  static let defaultValue = false
  static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}
/// 捲下去超過一頁後右下角出現回到頂端
private struct TopScroll<V: View>: View {
  @ViewBuilder var content: () -> V
  @State private var far = false
  var body: some View {
    ScrollViewReader { p in
      GeometryReader { g in ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          Color.clear.frame(height: 1).id("top")
          content()
        }.padding(.bottom, 110)
          .background { GeometryReader { c in Color.clear.preference(key: Offset.self, value: c.frame(in: .named("top")).minY < -g.size.height) } }
      }.coordinateSpace(name: "top").onPreferenceChange(Offset.self) { far = $0 } }.overlay(alignment: .bottomTrailing) {
        if far { RoundButton(icon: "arrow_upward", label: "回到頂端") { withAnimation { p.scrollTo("top", anchor: .top) } }.padding(.trailing, 16).padding(.bottom, 100) }
      }
    }
  }
}

/// 四格封面
private struct Tiles: View {
  @Environment(\.cs) private var cs
  let books: [Book]
  /// 書的 id → 小標，例如「換口味・歷史」
  var notes: [String: String] = [:]
  var body: some View {
    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: 4), spacing: 14) {
      ForEach(books) { b in
        Button { enter(b) } label: {
          VStack(alignment: .leading, spacing: 2) {
            FitCover(book: b)
            Text(b.name).fs(12.5, .semibold).lineLimit(1).padding(.top, 6)
            if let n = notes[b.id] { Text(n).fs(11, .semibold).fg(cs.accent).lineLimit(1) } else { Text(b.author.isEmpty ? b.originName : b.author).fs(11).fg(cs.soft).lineLimit(1) }
          }.contentShape(Rectangle())
        }.buttonStyle(.plain).modifier(BookMenu(book: b))
      }
    }.padding(.horizontal, 16)
  }
}

// MARK: 推薦

private struct DiscoverHome: View {
  @Environment(\.cs) private var cs
  @EnvironmentObject private var app: AppState
  @ObservedObject private var store = DiscoverStore.shared
  let feeds: [Discover.Feed], sources: [BookSource], type: Int
  let go: (DiscoverView.Tab, String) -> Void
  /// 各書源的代表欄目，也是最下面的「全部發現」
  @StateObject private var list = DiscoverList()
  /// 各書源裡符合書架口味的分類
  @StateObject private var mine = DiscoverList()
  @State private var star: [Discover.Pick] = []
  @State private var rest: [Book] = []
  @State private var notes: [String: String] = [:]
  /// 用口味搜來的
  @State private var wide: [Book] = []
  @State private var top = 0
  @State private var shift = 0
  @State private var rank = 0
  @State private var settled = false
  @State private var again = 0
  @State private var hated = -1
  @State private var used = 0

  /// 不喜歡的書、調過的口味有變就重算
  private var dislikes: Int { (Prefs.shared.list("discoverDislike")?.count ?? 0) &+ Discover.tuning.sorted { $0.key < $1.key }.description.hashValue &+ (Prefs.shared.bool("discoverTry") ? 1 : 0) }
  /// 每個書源各出一個最能代表的欄目：先推薦、再榜單，都沒有就第一個
  private var lead: [Discover.Feed] {
    sources.compactMap { s in
      let l = feeds.filter { $0.source.url == s.url }
      return l.first { $0.sections.contains(.pick) } ?? l.first { $0.sections.contains(.rank) } ?? l.first
    }
  }
  private var ranks: [Discover.Feed] { sources.compactMap { s in feeds.first { $0.source.url == s.url && $0.sections.contains(.rank) } } }

  var body: some View {
    let books = list.books, ranks = ranks, picks = Discover.picks(feeds), cats = Discover.grouped(feeds.filter { $0.sections.contains(.category) })
    TopScroll {
      if books.isEmpty, star.isEmpty {
        if list.busy || !list.ended { Busy().frame(maxWidth: .infinity).padding(.top, 60) } else { EmptyHint(icon: "inbox_outlined", title: "沒有抓到書", message: list.error).frame(maxWidth: .infinity).padding(.top, 60) }
      }
      if !star.isEmpty {
        SectionTitle("今日精選")
        TabView(selection: $top) { ForEach(star.indices, id: \.self) { i in feature(star[i]).padding(.horizontal, 16).tag(i) } }
          .tabViewStyle(.page(indexDisplayMode: .never)).frame(height: 150)
          .task(id: top) {
            do { try await Task.sleep(nanoseconds: 6_000_000_000) } catch { return }
            withAnimation { top = (top + 1) % max(star.count, 1) }
          }
        HStack(spacing: 6) { ForEach(star.indices, id: \.self) { i in Capsule().fill((i == top ? cs.accent : cs.line).color).frame(width: i == top ? 18 : 6, height: 6) } }.frame(maxWidth: .infinity).padding(.top, 10)
      }
      if !rest.isEmpty {
        SectionTitle("為你推薦") {
          HStack(spacing: 0) {
            Button(tr("我的口味")) { Nav.push { TasteView(type: type) } }.buttonStyle(FilledStyle(kind: .text, height: 32))
            if rest.count > 8 { Button { swap() } label: { IconLabel("refresh", "換一批") }.buttonStyle(FilledStyle(kind: .text, height: 32)) }
          }
        }
        Tiles(books: batch, notes: notes)
      }
      if !picks.isEmpty { SourcePicks(feeds: picks) }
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
      if !books.isEmpty {
        SectionTitle("全部發現")
        ForEach(Array(books.enumerated()), id: \.element.id) { i, b in DiscoverRow(book: b).onAppear { if i >= books.count - 6 { Task { await list.more() } } } }
        if !list.ended { Spinner(size: 24, width: 2).padding(24).frame(maxWidth: .infinity) }
      }
    }
    .task(id: lead.map(\.id)) { await list.start(lead) }
    .task(id: feeds.count) { 
      let s = app.books, t = type
      let taste = await Task.detached { Discover.taste(s, type: t) }.value
      await mine.start(Discover.favorites(feeds, taste))
      if Prefs.shared.bool("discoverWiden"), wide.isEmpty, !sources.isEmpty { wide = await DiscoverStore.shared.widen(taste, sources, t, s) }
    }
    .task(id: "\(list.books.count)|\(mine.books.count)|\(list.busy)|\(mine.busy)|\(store.busy.count)|\(again)|\(dislikes)|\(wide.count)") { await think() }
  }

  /// 書源還在陸續載入時會重算幾次；都到齊就固定，往下捲不會讓上面跳動
  private func think() async {
    let no = dislikes, changed = hated != no
    if settled, !changed, wide.count == used { return }
    do { try await Task.sleep(nanoseconds: 300_000_000) } catch { return }
    let w = wide, l = Discover.merge([mine.books, w, list.books]), extra = mine.tags.merging(list.tags) { $0.union($1) }, s = app.books, t = type, hot = mine.hot.merging(list.hot) { $0 + $1 }
    if l.isEmpty { return }
    let done = !list.busy && !mine.busy && store.busy.isEmpty
    let p = await Task.detached { Discover.recommend(l, tags: extra, hot: hot, fades: Discover.fades, taste: Discover.taste(s, type: t)) }.value
    let all = Prefs.shared.bool("discoverTry") ? await Task.detached { Discover.mix(p, tags: extra, hot: hot, taste: Discover.taste(s, type: t)) }.value : p
    if Task.isCancelled { return }
    hated = no
    used = w.count
    if again == 0 || changed {
      // 精選要有封面，也要真的跟書架同類；不夠才放寬
      let good = p.filter { !$0.book.coverUrl.isEmpty && !$0.why.isEmpty }, some = p.filter { !$0.book.coverUrl.isEmpty }
      star = Discover.today(good.count >= 5 ? good : some.count >= 5 ? some : p)
      top = min(top, max(star.count - 1, 0))
    }
    let have = Set(star.map(\.book.id))
    rest = all.map(\.book).filter { !have.contains($0.id) }
    notes = Dictionary(all.filter { !$0.new.isEmpty }.map { ($0.book.id, tr("換口味・") + Discover.tagName($0.new)) }) { a, _ in a }
    settled = done
    if done { Discover.shown(star.map(\.book) + batch) }
  }
  private var batch: [Book] { Array(rest.dropFirst(shift).prefix(8)) }
  /// 看完了就多抓一些再重新排
  private func swap() {
    shift += 8
    if shift < rest.count { return Discover.shown(batch) }
    shift = 0
    Task {
      await list.more()
      await mine.more()
      settled = false
      again += 1
    }
  }
  private func feature(_ p: Discover.Pick) -> some View {
    let b = p.book
    return Button { enter(b) } label: {
      HStack(alignment: .top, spacing: 14) {
        BookCover(book: b, width: 84)
        VStack(alignment: .leading, spacing: 5) {
          Text(p.why.isEmpty ? b.originName : tr("和《\(p.why)》同類")).fs(11.5, .semibold).fg(cs.accent).lineLimit(1)
          Text(b.name).fs(17, .heavy).lineLimit(1)
          Text([b.author, b.originName].filter { !$0.isEmpty }.joined(separator: " · ")).fs(12.5).fg(cs.soft).lineLimit(1)
          Text(b.intro.replacing("\\s+") { _ in " " }).fs(12.5).fg(cs.soft).lineSpacing(3).lineLimit(2).multilineTextAlignment(.leading)
        }.frame(maxWidth: .infinity, alignment: .leading)
      }.padding(14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(cs.card.color, in: RoundedRectangle(cornerRadius: 22))
    }.buttonStyle(.plain).modifier(BookMenu(book: b))
  }
}

/// 書源自己的推薦欄
private struct SourcePicks: View {
  @Environment(\.cs) private var cs
  let feeds: [Discover.Feed]
  @StateObject private var list = DiscoverList()
  @State private var at = 0
  @State private var shift = 0
  var body: some View {
    let now = feeds[min(at, feeds.count - 1)]
    VStack(alignment: .leading, spacing: 0) {
      SectionTitle("書源推薦") { if list.books.count > 8 { Button { swap() } label: { IconLabel("refresh", "換一批") }.buttonStyle(FilledStyle(kind: .text, height: 32)) } }
      if feeds.count > 1 {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 8) {
            ForEach(feeds.indices, id: \.self) { i in Chip(text: feeds.filter { $0.source.url == feeds[i].source.url }.count > 1 ? feeds[i].title : feeds[i].source.name, on: feeds[i].id == now.id) { at = i } }
          }.padding(.horizontal, 16).padding(.bottom, 10)
        }
      }
      if list.books.isEmpty {
        Group { if list.ended, !list.busy { Text(list.error ?? tr("沒有抓到書")).fs(12.5).fg(cs.soft) } else { Spinner(size: 24, width: 2) } }.padding(24).frame(maxWidth: .infinity)
      } else { Tiles(books: Array(list.books.dropFirst(shift).prefix(8))) }
    }.task(id: now.id) {
      shift = 0
      await list.start([now])
    }
  }
  private func swap() {
    if shift + 8 < list.books.count { return shift += 8 }
    Task {
      let n = list.books.count
      await list.more()
      shift = list.books.count > n ? shift + 8 : 0
    }
  }
}

// MARK: 同類推薦

/// 書籍詳情裡的同類推薦：先看這個書源、同作者和已經載入過的書源；不夠再多問幾個常用的；真的沒有就列熱門書
struct SimilarBooks: View {
  @Environment(\.cs) private var cs
  let book: Book
  @StateObject private var list = DiscoverList()
  @State private var books: [Book]?
  @State private var title = "同類推薦"
  @State private var started = false
  /// 這次開 App 找過的，再進來不用重找
  private static var done: [String: (title: String, books: [Book])] = [:]

  private var type: Int { book.type == 3 ? 0 : book.type }
  private var all: [BookSource] { Discover.chosen(AppState.shared.discoverSources, type: type) }
  var body: some View {
    if book.shelfKind != .pdf, books?.isEmpty != true, books != nil || !all.isEmpty || AppState.shared.source(book.origin) != nil {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Text(tr(title)).serif(17)
          Spacer()
          if let books, books.count > 6 { Button(tr("查看更多")) { Nav.push { SimilarList(title: title, books: books) } }.buttonStyle(FilledStyle(kind: .text, height: 32)) }
        }.frame(height: 32).padding(.leading, 20).padding(.trailing, 8)
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(alignment: .top, spacing: 14) {
            if let books {
              ForEach(books.prefix(12)) { b in
                Button { enter(b) } label: {
                  VStack(alignment: .leading, spacing: 2) {
                    BookCover(book: b, width: 84)
                    Text(b.name).fs(12.5, .semibold).lineLimit(1).padding(.top, 6)
                    Text(b.author.isEmpty ? b.originName : b.author).fs(11).fg(cs.soft).lineLimit(1)
                  }.frame(width: 84, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
              }
            } else { ForEach(0..<5, id: \.self) { _ in RoundedRectangle(cornerRadius: 6).fill(cs.card.color).frame(width: 84, height: 116) } }
          }.padding(.horizontal, 20)
        }.frame(height: 158, alignment: .top)
      }.padding(.top, 18).onAppear {
        if started { return }
        started = true
        if let d = Self.done[book.id] { return (title, books) = (d.title, d.books) }
        // 推到下一頁也要讓它抓完
        Task { await find() }
      }
    }
  }

  private func find() async {
    let app = AppState.shared, st = DiscoverStore.shared, b = book, all = self.all
    let usual = Discover.usual(all, app.books).filter { $0.url != b.origin }
    async let mine = Self.sameAuthor(b, app.source(b.origin) ?? usual.first)
    let me = await Self.describe(b, Discover.usual(app.sources.filter { $0.enabled && !$0.searchUrl.isEmpty && $0.type == b.type && $0.url != b.origin }, app.books))
    let taste = Discover.Taste([Discover.only(me)]), have = Set(app.books.map(Discover.key) + Discover.disliked.map(Discover.key) + [Discover.key(b)])
    var src = all.filter { $0.url == b.origin }
    await st.load(src)
    src += usual.filter { st.feeds[$0.url] != nil }
    var feeds = Array(Discover.favorites(src.flatMap { st.feeds[$0.url] ?? [] }, taste).prefix(8))
    await list.start(feeds)
    let own = await mine
    func match() async -> [Book] {
      let l = own + list.books, tags = list.tags, hot = list.hot
      return await Task.detached { Discover.similar(me, l, tags: tags, hot: hot, have: have) }.value
    }
    var r = await match()
    let more = Array(usual.filter { st.feeds[$0.url] == nil }.prefix(3))
    if r.count < 6, !more.isEmpty {
      await st.load(more)
      src += more
      let old = Set(feeds.map(\.id))
      feeds += Discover.favorites(more.flatMap { st.feeds[$0.url] ?? [] }, taste).filter { !old.contains($0.id) }.prefix(8)
      await list.start(feeds)
      r = await match()
    }
    if r.isEmpty {
      // 沒有同類就不假裝，改列這個書源的熱門書
      let f = src.flatMap { st.feeds[$0.url] ?? [] }, top = f.filter { $0.sections.contains(.rank) } + Discover.picks(f)
      let old = Set(list.books.map(Discover.key))
      let hot = DiscoverList()
      if old.count < 12 { await hot.start(Array(top.prefix(3))) }
      r = (hot.books + list.books).reduce(into: [Book]()) { l, x in if !have.contains(Discover.key(x)), !l.contains(where: { Discover.key($0) == Discover.key(x) }) { l.append(x) } }
      if !r.isEmpty { title = "大家也在看" }
    }
    withAnimation(.easeOut(duration: 0.2)) { books = Array(r.prefix(60)) }
    if !r.isEmpty { Self.done[b.id] = (title, Array(r.prefix(60))) }
  }
  private static func sameAuthor(_ b: Book, _ s: BookSource?) async -> [Book] {
    let a = SearchRank.author(b.author)
    guard let s, a.count > 1, !["佚名", "未知", "匿名"].contains(b.author.trimmed), !s.searchUrl.isEmpty else { return [] }
    let l = (try? await Discover.limited(12) { try await Discover.search(s, b.author.trimmed) }) ?? []
    return l.filter { SearchRank.author($0.author) == a }
  }
  /// 看不出題材時，問最多三個書源同一本書的標籤
  private static func describe(_ b: Book, _ l: [BookSource]) async -> Book {
    if !Discover.vague(b) { return b }
    var got: [Book] = []
    await withTaskGroup(of: [Book].self) { g in
      for (i, s) in l.prefix(3).enumerated() { g.addTask { (try? await Discover.limited(10) { try await Discover.search(s, b.name.trimmed, i) }) ?? [] } }
      for await x in g { got += x }
    }
    return Discover.borrow(b, got)
  }
}
private struct SimilarList: View {
  let title: String, books: [Book]
  var body: some View { Page(title) { ScrollView { LazyVStack(spacing: 0) { ForEach(books) { DiscoverRow(book: $0) } }.padding(.bottom, 40) } } }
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
    Button { enter(book) } label: {
      HStack(spacing: 12) {
        if let rank { Text("\(rank)").fs(16, .heavy).fg(rank <= 3 ? cs.accent : cs.soft).frame(width: 26) }
        BookCover(book: book, width: rank == nil ? 60 : 46)
        VStack(alignment: .leading, spacing: 4) {
          Text(book.name).fs(15.5, .bold).lineLimit(1)
          Text([book.author, state ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")).fs(12.5).fg(cs.soft).lineLimit(1)
          if rank == nil {
            if !book.lastChapter.isEmpty { Text(tr("最新：\(book.lastChapter)")).fs(12.5).fg(cs.soft).lineLimit(1) }
            let t = book.intro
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
    }.buttonStyle(.plain).modifier(BookMenu(book: book))
  }
}

private struct FeedList: View {
  @Environment(\.cs) private var cs
  let feeds: [Discover.Feed]
  var ranked = false, finished = false, filter = false
  /// 前四本用封面排在最上面
  var covers = ""
  /// 只留符合的；看不出來的（nil）另外排在後面
  var test: ((Book) -> Bool?)?
  @StateObject private var list = DiscoverList()
  @State private var state = 0
  var body: some View {
    let sure = test.map { t in list.books.filter { t($0) == true } } ?? []
    let shown = test != nil ? sure : state == 0 ? list.books : list.books.filter { Discover.finished($0) == (state == 2) }
    let head = !covers.isEmpty && state == 0 && shown.count > 8 ? 4 : 0
    LazyVStack(spacing: 0) {
      if filter, list.books.contains(where: { Discover.finished($0) != nil }) {
        HStack(spacing: 8) { ForEach(Array(["全部", "連載", "完結"].enumerated()), id: \.offset) { i, t in Chip(text: t, on: state == i) { state = i } }; Spacer() }.padding(.horizontal, 16).padding(.vertical, 6)
      }
      if head > 0 {
        SectionTitle(covers)
        Tiles(books: Array(shown.prefix(head)))
        SectionTitle("更多") { Text(tr("\(shown.count) 本")).fs(13).fg(cs.soft) }
      }
      ForEach(Array(shown.enumerated()).dropFirst(head), id: \.element.id) { i, b in
        DiscoverRow(book: b, rank: ranked ? i + 1 : nil, finished: finished).onAppear { if i >= shown.count - 6 { Task { await list.more() } } }
      }
      if let test, !finished, !list.busy, list.ended || list.books.count >= 300 {
        let maybe = list.books.filter { test($0) == nil }.prefix(60)
        if !maybe.isEmpty {
          SectionTitle("近期連載")
          ForEach(Array(maybe)) { DiscoverRow(book: $0) }
        }
      }
      if list.busy || (!list.ended && (test == nil || list.books.count < 300) && (state == 0 || !shown.isEmpty)) { Spinner(size: 24, width: 2).padding(24) } else if shown.isEmpty, test == nil || finished || !list.books.contains(where: { test?($0) == nil }) {
        EmptyHint(icon: list.error == nil ? "inbox_outlined" : "cloud_off", title: list.error == nil || !list.books.isEmpty ? "沒有符合的書" : "載入失敗", message: list.books.isEmpty ? list.error : nil).padding(.top, 40)
      }
    }.task(id: feeds.map(\.id)) { await list.start(feeds) }
    // 篩選後不夠一個畫面就再往後抓，抓到兩百本還沒有就停
    .task(id: "\(state)|\(list.busy)|\(list.books.count)") { if state != 0 || test != nil, !list.busy, !list.ended, shown.count < (test == nil ? 6 : 20), list.books.count < (test == nil ? 200 : 300) { await list.more() } }
  }
}

/// 完本、新書、榜單：上面選欄目，下面是書單
private struct FeedPage: View {
  let feeds: [Discover.Feed]
  var ranked = false, finished = false
  var pool: [Discover.Feed] = []
  @State private var name = ""
  var body: some View {
    // 不同榜單混在一起名次沒有意義，榜單沒有「全部」，從第一個開始
    let g = Discover.grouped(feeds), now = g.first { $0.name == name } ?? (ranked ? g.first : nil)
    if feeds.isEmpty, !pool.isEmpty {
      TopScroll { FeedList(feeds: pool, finished: finished, covers: finished ? "精選完本" : "新書搶先", test: finished ? { Discover.finished($0) } : { Discover.fresh($0) }) }
    } else if feeds.isEmpty { EmptyHint(icon: "inbox_outlined", title: "這些書源沒有這類欄目").padding(.top, 80) } else {
      TopScroll {
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
              if !ranked { Chip(text: "全部", on: now == nil) { name = "" } }
              ForEach(g, id: \.name) { c in Chip(text: c.name, on: c.name == now?.name) { name = c.name } }
            }.padding(.horizontal, 16).padding(.vertical, 4)
          }
          // 「全部」每個書源只取一個欄目，免得一次連太多次
          let one = now?.feeds ?? feeds.reduce(into: [Discover.Feed]()) { l, f in if !l.contains(where: { $0.source.url == f.source.url }) { l.append(f) } }
          if ranked, one.count > 1 { ForEach(one) { f in SectionTitle(f.source.name); RankTop(feed: f) } } else { FeedList(feeds: one, ranked: ranked, finished: finished, covers: ranked ? "" : finished ? "精選完本" : "新書搶先").id(now?.name ?? "") }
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
    TopScroll {
        SourceChips(sources: sources, all: true, value: $only)
        if let now {
          VStack(spacing: 8) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
              ForEach(open ? g : Array(g.prefix(12)), id: \.name) { c in KindButton(text: c.name, on: c.name == now.name) { name = c.name } }
            }
            if g.count > 12 { Button { open.toggle() } label: { IconLabel(open ? "expand_less" : "expand_more", open ? "收起" : "展開全部 \(g.count) 個分類") }.buttonStyle(FilledStyle(kind: .text, height: 36)) }
          }.padding(12).background(cs.card.color, in: RoundedRectangle(cornerRadius: 20)).padding(EdgeInsets(top: 4, leading: 16, bottom: 6, trailing: 16))
          FeedList(feeds: now.feeds, filter: true, covers: now.name).id(only + now.name)
        } else { EmptyHint(icon: "inbox_outlined", title: "這些書源沒有這類欄目").frame(maxWidth: .infinity).padding(.top, 60) }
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
