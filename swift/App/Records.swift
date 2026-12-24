import SwiftUI

// MARK: - 閱讀紀錄

@MainActor
private func bookOf(_ url: String) -> (book: Book, onShelf: Bool) {
  if let b = AppState.shared.books.first(where: { $0.bookUrl == url }) { return (b, true) }
  let n = ReadingStats.shared.snapshot.names[url] ?? []
  func at(_ i: Int) -> String { n.indices.contains(i) ? n[i] : "" }
  var b = Book(["name": at(0).isEmpty ? url : at(0), "author": at(1), "coverUrl": at(2), "origin": at(3), "bookUrl": url])
  // 舊紀錄沒存類型，照書源判斷
  b.type = Int(at(4)) ?? Aidoku.source(b.origin).map { $0.novel ? 0 : 2 } ?? 0
  b.type = b.kind(in: AppState.shared.source(b.origin))
  return (b, false)
}

struct HistoryView: View {
  @Environment(\.cs) private var cs
  @EnvironmentObject var app: AppState
  @State private var q = ""
  @State private var searching = false
  @FocusState private var focus: Bool

  private func days(_ ms: Int) -> Int {
    let c = Calendar.current
    return c.dateComponents([.day], from: c.startOfDay(for: Date(timeIntervalSince1970: Double(ms) / 1000)), to: c.startOfDay(for: Date())).day ?? 0
  }
  private func group(_ ms: Int) -> String {
    let d = days(ms)
    return ms == 0 ? "更早" : d <= 0 ? "今天" : d == 1 ? "昨天" : d < 7 ? "這週" : d < 31 ? "這個月" : "更早"
  }
  private func time(_ ms: Int) -> String {
    if ms == 0 { return "" }
    let t = Date(timeIntervalSince1970: Double(ms) / 1000), c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: t)
    let hm = String(format: "%02d:%02d", c.hour!, c.minute!)
    if days(ms) <= 1 { return hm }
    return c.year == Calendar.current.component(.year, from: Date()) ? "\(c.month!)/\(c.day!) \(hm)" : "\(c.year!)/\(c.month!)/\(c.day!)"
  }

  var body: some View {
    let off = Prefs.shared.bool("incognito"), names = ReadingStats.shared.snapshot.names, k = q.trimmed.lowercased()
    let all = ReadingStats.shared.history().filter { k.isEmpty || (names[$0.url] ?? []).prefix(2).joined(separator: " ").lowercased().contains(k) }
    let groups = ["今天", "昨天", "這週", "這個月", "更早"].map { g in (g, all.filter { group($0.last) == g }) }.filter { !$0.1.isEmpty }
    Page(searching ? "" : "閱讀紀錄") {
      if searching { TextField(tr("搜尋書名或作者"), text: $q).fs(17).focused($focus).onAppear { focus = true } }
      IconButton(searching ? "close" : "search", "搜尋") {
        searching.toggle()
        q = ""
      }
      IconButton(off ? "visibility_off" : "visibility_outlined", off ? "關閉無痕模式" : "開啟無痕模式", color: off ? cs.accent : nil) { Prefs.shared.set("incognito", !off) }
      More { Button(tr("清空閱讀紀錄")) { Dialog.confirm("清空閱讀紀錄？", "書架和閱讀進度不受影響。", ok: "清空") { ReadingStats.shared.clearHistory() } }.disabled(all.isEmpty) }
    } content: {
      ListPage(bottom: 40) {
        if off {
          HStack(spacing: 16) {
            Icon("visibility_off")
            VStack(alignment: .leading, spacing: 3) {
              Text(tr("無痕模式開啟中")).fs(16, .semibold)
              Text(tr("不留紀錄，也不算進統計")).fs(12)
            }
            Spacer()
          }.padding(18).background(cs.deep.color, in: RoundedRectangle(cornerRadius: 20)).padding(EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 16))
        }
        if all.isEmpty { EmptyHint(icon: "history", title: k.isEmpty ? "還沒有閱讀紀錄" : "找不到「\(q)」").padding(.top, 80) }
        ForEach(groups, id: \.0) { g, l in
          SectionTitle(g)
          GroupCard { ForEach(l) { e in SwipeDelete { ReadingStats.shared.removeHistory(e.url) } content: { row(e) } } }
        }
      }
    }
  }
  private func row(_ e: ReadingStats.Entry) -> some View {
    let (b, on) = bookOf(e.url), m = e.seconds / 60
    let read = e.seconds == 0 ? "" : "讀了 " + (m < 1 ? "不到 1 分鐘" : m < 60 ? "\(m) 分鐘" : "\(m / 60) 小時 \(m % 60) 分")
    return Button { if on { openBook(b) } else { Nav.push { DetailView(book: b) } } } label: {
      HStack(spacing: 16) {
        BookCover(book: b, width: 40, radius: 4)
        VStack(alignment: .leading, spacing: 3) {
          Text(b.name).fs(16, .semibold).lineLimit(1)
          Text([[1: "聽書", 2: "漫畫", 4: "影片"][b.type] ?? "", on && !b.durChapterTitle.isEmpty ? "讀到 \(b.durChapterTitle)" : b.author, time(e.last), tr(read)].filter { !$0.isEmpty }.joined(separator: "・")).fs(12).fg(cs.soft).lineLimit(2).multilineTextAlignment(.leading)
        }.frame(maxWidth: .infinity, alignment: .leading)
        if on { Text(tr(b.type == 1 ? "繼續聽" : b.type == 4 ? "繼續看" : "繼續讀")).fs(14, .semibold).fg(cs.accent) } else { Text(tr("不在書架")).fs(11.5).fg(cs.soft) }
      }.padding(.horizontal, 18).padding(.vertical, 9).contentShape(Rectangle())
    }.buttonStyle(Press())
  }
}

// MARK: - 書籤

struct BookmarksView: View {
  @Environment(\.cs) private var cs
  @EnvironmentObject var app: AppState
  var body: some View {
    let all = Bookmarks.shared.all.sorted { $0.time > $1.time }
    var seen = Set<String>()
    let urls = all.map(\.bookUrl).filter { seen.insert($0).inserted }
    return Page("書籤與劃線") {
      if all.isEmpty { EmptyHint(icon: "bookmark_border", title: "還沒有書籤", message: "閱讀時下拉頁面或點書籤圖示就能加") } else {
        ListPage {
          ForEach(urls, id: \.self) { u in
            let l = Bookmarks.shared.of(u)
            SectionTitle("\(l.first?.bookName ?? "")　\(l.count)")
            GroupCard {
              ForEach(l) { b in
                SwipeDelete { Bookmarks.shared.remove(b.id) } content: { ListRow(title: b.text.isEmpty ? b.chapterTitle : b.text, subtitle: b.chapterTitle, lines: 1) { open(b) } }
              }
            }
          }
        }
      }
    }
  }
  private func open(_ m: Bookmark) {
    guard var b = app.books.first(where: { $0.bookUrl == m.bookUrl }) else { return app.show("這本書已不在書架上") }
    b.durChapterIndex = m.chapter
    b.durChapterPos = m.pos
    b.durChapterTitle = m.chapterTitle
    app.updateBook(b)
    openBook(b)
  }
}

// MARK: - 下載管理

/// 開始背景下載；完成時提示
@MainActor
func startDownload(_ b: Book, _ c: [BookChapter], from: Int = 0, count: Int? = nil, done: @escaping () -> Void = {}) {
  let app = AppState.shared
  app.addBook(b)
  Notifier.ask()
  Task {
    if let r = await Downloader.shared.run(b, app.source(b.origin), c, from: from, count: count) { Notifier.send(r.title, r.text) }
    done()
  }
}

@MainActor
func downloadSheet(_ b: Book, _ chapters: [BookChapter], from: Int, changed: @escaping () -> Void) {
  let app = AppState.shared
  if app.source(b.origin) == nil, Aidoku.source(b.origin) == nil { return app.show("這本書沒有可用的書源，無法下載") }
  if chapters.isEmpty { return }
  let have = ChapterStore.cached(b), n = chapters.filter { have.contains($0.url.md5) }.count, cur = min(max(from, 0), chapters.count - 1)
  func go(_ f: Int, _ c: Int?) {
    startDownload(b, chapters, from: f, count: c, done: changed)
    app.show("開始下載，完成會通知你")
  }
  Sheet.show {
    VStack(spacing: 0) {
      ListRow(title: "離線快取（已快取 \(n)/\(chapters.count) 章）")
      if Downloader.shared.progress[b.id] != nil { ListRow(icon: "stop_circle_outlined", title: "停止下載") { Nav.close { Downloader.shared.cancel(b) } } } else {
        ListRow(icon: "download_outlined", title: "從目前章節往後 50 章") { Nav.close { go(cur, 50) } }
        ListRow(icon: "tune", title: "自訂下載章數…") { Nav.close { customRange(chapters.count, cur, go) } }
        ListRow(icon: "download_for_offline_outlined", title: "從目前章節到最後") { Nav.close { go(cur, nil) } }
        ListRow(icon: "library_books_outlined", title: "全部章節") { Nav.close { go(0, nil) } }
      }
      ListRow(icon: "delete_sweep_outlined", title: "清除本書快取") { Nav.close { Task { await ChapterStore.shared.clear(b); changed() } } }
    }.padding(.bottom, 8)
  }
}

@MainActor
private func customRange(_ total: Int, _ cur: Int, _ f: @escaping (Int, Int?) -> Void) {
  final class Box: ObservableObject {
    @Published var a = ""
    @Published var n = ""
    var from: Int { Int(a) ?? 0 }
    var count: Int { Int(n) ?? 0 }
  }
  struct V: View {
    @Environment(\.cs) private var cs
    @ObservedObject var b: Box
    let total: Int
    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        Labeled("從第幾章開始（1～\(total)）") { TextField("", text: $b.a).keyboardType(.numberPad) }
        Labeled("下載幾章") { TextField("", text: $b.n).keyboardType(.numberPad) }
        Wrap {
          ForEach([10, 50, 100, 200], id: \.self) { k in Chip(text: "\(k) 章") { b.n = "\(k)" } }
          Chip(text: "到最後") { b.n = "\(total - b.from + 1)" }
        }
        let ok = b.from >= 1 && b.from <= total && b.count >= 1, end = min(b.from + b.count - 1, total)
        Text(tr(ok ? "第 \(b.from) 章到第 \(end) 章，共 \(end - b.from + 1) 章；下載完會通知你" : "請輸入正確的章數")).fs(13).fg(cs.soft)
      }
    }
  }
  let b = Box()
  b.a = "\(cur + 1)"
  b.n = "\(min(max(total - cur, 1), 100))"
  Dialog.show("自訂下載", actions: [.init(title: "取消"), .init(title: "開始下載", filled: true, enabled: { b.from >= 1 && b.from <= total && b.count >= 1 }) { f(b.from - 1, b.count) }]) { V(b: b, total: total) }
}

struct DownloadsView: View {
  @Environment(\.cs) private var cs
  @EnvironmentObject var app: AppState
  @State private var items: [(Book, ChapterStore.Stat)]?

  var body: some View {
    let run = Downloader.shared.progress
    Page("下載管理") {
      if let items {
        ListPage {
          if !run.isEmpty {
            SectionTitle("正在下載")
            GroupCard {
              ForEach(run.keys.sorted(), id: \.self) { k in
                let p = run[k]!, b = app.books.first { $0.id == k }
                HStack {
                  VStack(alignment: .leading, spacing: 6) {
                    Text(b?.name ?? k).fs(16, .semibold).lineLimit(1)
                    ThinProgress(value: Double(p.done) / Double(max(p.total, 1)))
                    Text("\(p.done) / \(p.total) 章").fs(12).fg(cs.soft)
                  }
                  if let b { IconButton("stop_circle_outlined", "停止") { Downloader.shared.cancel(b) } }
                }.padding(.horizontal, 18).padding(.vertical, 10)
              }
            }
          }
          SectionTitle("已下載") { Text(sizeText(items.reduce(0) { $0 + $1.1.bytes })).fs(14).fg(cs.soft) }
          if items.isEmpty { EmptyHint(icon: "download_outlined", title: "還沒有下載", message: "在書籍詳情頁按「下載」存章節").padding(.top, 40) } else {
            GroupCard {
              ForEach(items, id: \.0.id) { b, s in
                Button { open(b) } label: {
                  HStack(spacing: 16) {
                    BookCover(book: b, width: 40, radius: 4)
                    VStack(alignment: .leading, spacing: 4) {
                      Text(b.name).fs(16, .semibold).lineLimit(1)
                      Text("\(b.originName)・\(sizeText(s.bytes))").fs(12).fg(cs.soft).lineLimit(1)
                      HStack(spacing: 8) {
                        ThinProgress(value: Double(s.chapters) / Double(max(s.total, 1)))
                        Text("\(s.chapters) / \(s.total) 章").fs(12).fg(cs.soft)
                      }
                    }
                  }.padding(.horizontal, 18).padding(.vertical, 10).contentShape(Rectangle())
                }.buttonStyle(Press())
              }
            }
          }
        }
      } else { Busy() }
    }.task(id: run.count) { await load() }
  }

  private func load() async {
    let l = app.books.filter { !$0.isLocal }
    items = await Task.detached { l.compactMap { b in ChapterStore.stat(b).map { (b, $0) } }.sorted { $0.1.bytes > $1.1.bytes } }.value
  }
  private func open(_ b: Book) {
    let toc = ChapterStore.loadToc(b) ?? [], have = ChapterStore.cached(b), l = toc.filter { have.contains($0.url.md5) }
    func go(_ i: Int) {
      var n = b
      if i != b.durChapterIndex {
        n.durChapterIndex = i
        n.durChapterPos = 0
      }
      read(ReaderTarget(book: n, chosen: i != b.durChapterIndex))
    }
    Sheet.show(0.7) {
      VStack(spacing: 8) {
        ListRow(title: b.name, subtitle: "已下載 \(l.count) / \(toc.count) 章")
        HStack(spacing: 8) {
          Button { Nav.close { go(b.durChapterIndex) } } label: { IconLabel("menu_book_outlined", "繼續閱讀") }.buttonStyle(FilledStyle(wide: true)).disabled(toc.isEmpty)
          Button {
            Dialog.confirm("刪除「\(b.name)」已下載的章節？", "書架和閱讀進度不受影響。", ok: "刪除") {
              Nav.close()
              Task {
                await ChapterStore.shared.clear(b)
                await load()
              }
            }
          } label: { IconLabel("delete_outline", "刪除下載") }.buttonStyle(FilledStyle(kind: .outline, wide: true))
        }.padding(.horizontal, 12)
        Line()
        ScrollView { LazyVStack(spacing: 0) { ForEach(l, id: \.index) { c in ListRow(title: c.title, trailing: { if c.index == b.durChapterIndex { Icon("bookmark", 18) } }) { Nav.close { go(c.index) } } } } }
      }
    }
  }
}

// MARK: - 統計

struct StatsView: View {
  @Environment(\.cs) private var cs
  @EnvironmentObject var app: AppState
  @State private var year = Calendar.current.component(.year, from: Date())
  @State private var metric = 0
  private let units = ["章", "頁", "作品", "小時"]

  private func hours(_ s: Int) -> String {
    let h = Double(s) / 3600
    return h == 0 ? "0" : h < 10 ? String(format: "%.1f", h) : "\(Int(h.rounded()))"
  }

  var body: some View {
    let days = ReadingStats.shared.snapshot.days, y = days.filter { $0.key.hasPrefix("\(year)-") }
    let books = Set(y.values.flatMap(\.books.keys)).count
    let vals = ["\(y.values.reduce(0) { $0 + $1.chapters })", "\(y.values.reduce(0) { $0 + $1.pages })", "\(books)", hours(y.values.reduce(0) { $0 + $1.seconds })]
    let years = Set(days.keys.compactMap { Int($0.prefix(4)) } + [Calendar.current.component(.year, from: Date())]).sorted(by: >)
    Page("閱讀統計") {
      IconButton("history", "閱讀紀錄") { Nav.push { HistoryView() } }
      More { Button(tr("清除統計資料")) { Dialog.confirm("清除統計資料？", "閱讀時間和每日紀錄都會清除，無法復原。", ok: "清除") { ReadingStats.shared.clearStats() } } }
    } content: {
      ListPage {
        SectionTitle("連續閱讀天數")
        card { streak(days) }
        card(14) { Heatmap(days: days) }.padding(.top, 12)
        SectionTitle("統計資料") {
          if years.count < 2 { Text("\(String(year)) 年").fs(14).fg(cs.soft) } else {
            Menu { ForEach(years, id: \.self) { v in Button("\(String(v)) 年") { year = v } } } label: { HStack(spacing: 0) { Text("\(String(year)) 年").fs(14); Icon("arrow_drop_down") }.fg(cs.ink) }
          }
        }
        card {
          HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
              Text(vals[metric]).fs(52, .heavy).lineLimit(1).minimumScaleFactor(0.4)
              Text(tr(units[metric])).fs(18, .bold)
            }.frame(width: 104, alignment: .leading)
            Bars(values: monthly(y))
          }.frame(height: 132, alignment: .bottom)
        }
        HStack(spacing: 10) {
          ForEach(0..<4) { i in
            Button { metric = i } label: {
              VStack(spacing: 2) {
                Text(vals[i]).fs(28, .heavy).lineLimit(1).minimumScaleFactor(0.4)
                Text(tr(units[i])).fs(14).fg(metric == i ? cs.onTint : cs.soft)
              }.fg(metric == i ? cs.onTint : cs.ink).padding(.horizontal, 4).frame(maxWidth: .infinity).padding(.vertical, 18).background((metric == i ? cs.tint : cs.dark ? .black : .white).color, in: RoundedRectangle(cornerRadius: 16))
            }.buttonStyle(.plain)
          }
        }.padding(.horizontal, 16).padding(.top, 12)
      }
    }
  }
  private func card<V: View>(_ p: CGFloat = 18, @ViewBuilder _ v: () -> V) -> some View { v().padding(p).frame(maxWidth: .infinity).background(cs.card.color, in: RoundedRectangle(cornerRadius: 20)).padding(.horizontal, 16) }

  private func monthly(_ y: [String: ReadingStats.Day]) -> [Double] {
    var out = [Double](repeating: 0, count: 12), b = [Set<String>](repeating: [], count: 12)
    for (k, d) in y {
      guard let m = Int(k.dropFirst(5).prefix(2)), (1...12).contains(m) else { continue }
      b[m - 1].formUnion(d.books.keys)
      out[m - 1] += metric == 0 ? Double(d.chapters) : metric == 1 ? Double(d.pages) : Double(d.seconds) / 3600
    }
    return metric == 2 ? b.map { Double($0.count) } : out
  }

  @ViewBuilder private func streak(_ days: [String: ReadingStats.Day]) -> some View {
    let n = ReadingStats.shared.streak, best = ReadingStats.shared.longest, today = days[ReadingStats.key(Date())], m = (today?.seconds ?? 0) / 60
    if n == 0 {
      VStack(spacing: 4) {
        Text(tr("未連續閱讀")).fs(20, .bold)
        Text(tr(best > 0 ? "最長紀錄 \(best) 天，每天閱讀來開啟新紀錄。" : "每天閱讀來開啟新紀錄。")).fs(15)
      }.frame(height: 96)
    } else {
      HStack(spacing: 12) {
        Icon("local_fire_department", 44).fg(RGB(0xFFFB8C00))
        VStack(alignment: .leading, spacing: 2) {
          HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text("\(n)").fs(34, .heavy)
            Text("天").fs(18, .bold)
          }
          Text(tr("最長紀錄 \(best) 天・" + (today?.active == true ? "今天讀了 " + (m < 60 ? "\(m) 分鐘" : "\(m / 60) 小時 \(m % 60) 分") : "今天還沒讀，讀一下保持紀錄"))).fs(13).fg(cs.soft)
        }
        Spacer()
      }
    }
  }

  private struct Bars: View {
    @Environment(\.cs) private var cs
    let values: [Double]
    var body: some View {
      let mx = values.max() ?? 0, p = mx > 0 ? pow(10, floor(log10(mx))) : 1
      let top = mx <= 0 ? 10 : ([1, 2, 5, 10].first { mx <= $0 * p } ?? 10) * p
      let now = Calendar.current.component(.month, from: Date()) - 1
      VStack(spacing: 4) {
        ZStack(alignment: .bottom) {
          VStack(spacing: 0) {
            ForEach([1.0, 0.5, 0], id: \.self) { f in
              HStack(spacing: 0) {
                cs.line.alpha(0.6).color.frame(height: 1)
                Text(top * f == (top * f).rounded() ? "\(Int(top * f))" : String(format: "%.1f", top * f)).fs(10).fg(cs.soft).frame(width: 30, alignment: .trailing)
              }.frame(height: 12)
              if f > 0 { Spacer(minLength: 0) }
            }
          }
          GeometryReader { g in
            HStack(alignment: .bottom, spacing: 0) {
              ForEach(0..<12) { i in
                RoundedRectangle(cornerRadius: 3).fill((values[i] <= 0 ? cs.line : i == now ? cs.accent : cs.accent.alpha(0.55)).color)
                  .frame(width: 9, height: g.size.height * (values[i] <= 0 ? 0.03 : max(values[i] / top, 0.04))).frame(maxWidth: .infinity)
              }
            }.frame(maxHeight: .infinity, alignment: .bottom)
          }.padding(.trailing, 34).padding(.vertical, 6)
        }
        HStack(spacing: 0) { ForEach(0..<12) { i in Text(i % 2 == 0 ? "\(i + 1)月" : "").fs(10).fg(cs.soft).fixedSize().frame(maxWidth: .infinity) } }.padding(.trailing, 34)
      }
    }
  }

  /// 一欄一週，最右邊是這週
  private struct Heatmap: View {
    @Environment(\.cs) private var cs
    let days: [String: ReadingStats.Day]
    var body: some View {
      let c = Calendar.current, today = c.startOfDay(for: Date()), wd = c.component(.weekday, from: today) - 1
      VStack(alignment: .leading, spacing: 6) {
        GeometryReader { g in
          let gap: CGFloat = 4, n = Int((g.size.width + gap) / 22), size = (g.size.width - gap * CGFloat(n - 1)) / CGFloat(n)
          let first = c.date(byAdding: .day, value: -wd - 7 * (n - 1), to: today)!
          let month: (Int) -> Int = { c.component(.month, from: c.date(byAdding: .day, value: 7 * $0 + 6, to: first)!) }
          let labels = (0..<n).reduce(into: [Int]()) { l, w in if w == 0 || month(w) != month(w - 1), l.last.map({ w - $0 >= 3 }) ?? true { l.append(w) } }
          ZStack(alignment: .topLeading) {
            ForEach(labels, id: \.self) { w in Text("\(month(w))月").fs(12, .semibold).fixedSize().offset(x: CGFloat(w) * (size + gap)) }
            Canvas { ctx, _ in
              for w in 0..<n {
                for r in 0..<7 {
                  let d = c.date(byAdding: .day, value: 7 * w + r, to: first)!
                  if d > today { continue }
                  let s = days[ReadingStats.key(d)], m = Double(s?.seconds ?? 0) / 60
                  let col = s?.active == true ? cs.accent.alpha(m < 10 ? 0.3 : m < 30 ? 0.5 : m < 60 ? 0.75 : 1) : cs.highest
                  let p = Path(roundedRect: CGRect(x: CGFloat(w) * (size + gap), y: CGFloat(r) * (size + gap), width: size, height: size), cornerRadius: 4)
                  ctx.fill(p, with: .color(col.color))
                  if d == today { ctx.stroke(p, with: .color(cs.accent.color), lineWidth: 1.5) }
                }
              }
            }.padding(.top, 24)
          }
        }.frame(height: 24 + 7 * 20 + 6 * 4)
        HStack(spacing: 3) {
          Spacer()
          Text("少").fs(11).fg(cs.soft)
          ForEach([0, 0.3, 0.5, 0.75, 1], id: \.self) { a in RoundedRectangle(cornerRadius: 3).fill((a == 0 ? cs.highest : cs.accent.alpha(a)).color).frame(width: 11, height: 11) }
          Text("多").fs(11).fg(cs.soft)
        }
      }
    }
  }
}
