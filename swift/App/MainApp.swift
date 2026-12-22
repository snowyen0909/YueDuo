import SwiftUI
import UniformTypeIdentifiers

@main
struct YueduoSwiftApp: App {
  @StateObject private var app = AppState.shared
  init() { HitchMonitor.shared.start() }

  var body: some Scene {
    WindowGroup {
      TabView(selection: $app.tab) {
        ShelfView().tabItem { Label("書架", systemImage: "books.vertical") }.tag(0)
        ExploreView().tabItem { Label("發現", systemImage: "safari") }.tag(1)
        SearchView().tabItem { Label("搜尋", systemImage: "magnifyingglass") }.tag(2)
        SourcesView().tabItem { Label("書源", systemImage: "square.stack.3d.up") }.tag(3)
        PerfView().tabItem { Label("效能", systemImage: "gauge.with.needle") }.tag(4)
      }
      .environmentObject(app)
      .sheet(item: $app.browser) { BrowserView(request: $0) }
      .background { Color.clear.sheet(item: $app.captcha) { CaptchaView(request: $0) } }
      .overlay(alignment: .bottom) {
        if let t = app.toast {
          Text(t).font(.callout).padding(.horizontal, 16).padding(.vertical, 10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal, 24).padding(.bottom, 80).transition(.opacity).allowsHitTesting(false)
        }
      }
      .animation(.easeOut(duration: 0.2), value: app.toast)
    }
  }
}

// MARK: - 書架

struct ShelfView: View {
  @EnvironmentObject var app: AppState
  @State private var importing = false
  @State private var busy = false
  @State private var reading: ReaderTarget?

  var body: some View {
    NavigationStack {
      Group {
        if app.books.isEmpty {
          VStack(spacing: 14) {
            Image(systemName: "books.vertical").font(.largeTitle).foregroundStyle(.secondary)
            Text("書架是空的").foregroundStyle(.secondary)
            Button("匯入 EPUB") { importing = true }.buttonStyle(.borderedProminent)
          }
        } else {
          ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 16)], spacing: 18) {
              ForEach(app.books) { b in
                Button {
                  reading = ReaderTarget(book: b)
                } label: {
                  VStack(alignment: .leading, spacing: 6) {
                    CoverView(book: b)
                    Text(b.name).font(.footnote.weight(.medium)).lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
                  }
                }
                .buttonStyle(.plain)
                .contextMenu { Button("移出書架", role: .destructive) { app.removeBook(b) } }
              }
            }.padding(16)
          }
        }
      }
      .navigationTitle("閱多試驗版")
      .toolbar { if busy { ProgressView() } else { Button { importing = true } label: { Image(systemName: "plus") } } }
      .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "epub") ?? .epub, .epub]) { r in
        guard case .success(let u) = r else { return }
        busy = true
        Task {
          await app.importEPUB(u)
          busy = false
        }
      }
      .fullScreenCover(item: $reading) { ReaderScreen(target: $0) }
    }
  }
}

struct BookRow: View {
  let book: Book
  var body: some View {
    HStack(alignment: .top, spacing: 12) {
      CoverView(book: book).frame(width: 62)
      VStack(alignment: .leading, spacing: 4) {
        Text(book.name).font(.headline).lineLimit(1)
        Text([book.author, book.originName].filter { !$0.isEmpty }.joined(separator: "・")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        Text(book.intro.isEmpty ? book.kind : book.intro).font(.caption).foregroundStyle(.secondary).lineLimit(2)
      }
    }
  }
}

// MARK: - 詳情

struct DetailView: View {
  @EnvironmentObject var app: AppState
  @State var book: Book
  @State private var chapters: [BookChapter] = []
  @State private var error: String?
  @State private var loading = true
  @State private var reading: ReaderTarget?

  var body: some View {
    List {
      Section {
        BookRow(book: book)
        if !book.intro.isEmpty { Text(book.intro).font(.subheadline).lineLimit(8) }
        HStack {
          Button(inShelf ? "移出書架" : "加入書架") { inShelf ? app.removeBook(book) : app.addBook(book) }.buttonStyle(.bordered)
          Spacer()
          Button("開始閱讀") { reading = ReaderTarget(book: current) }.buttonStyle(.borderedProminent).disabled(chapters.isEmpty)
        }
      }
      Section(chapters.isEmpty ? "目錄" : "目錄（\(chapters.count)）") {
        if loading { ProgressView() }
        if let error {
          Text(error).font(.footnote).foregroundStyle(.red)
          Button("重試") { Task { await load() } }
        }
        ForEach(chapters, id: \.index) { c in
          Button(c.title) {
            var b = current
            b.durChapterIndex = c.index
            b.durChapterPos = 0
            reading = ReaderTarget(book: b)
          }.foregroundStyle(.primary).lineLimit(1)
        }
      }
    }
    .navigationTitle(book.name).navigationBarTitleDisplayMode(.inline)
    .task { if chapters.isEmpty { await load() } }
    .fullScreenCover(item: $reading) { ReaderScreen(target: $0) }
  }

  private var inShelf: Bool { app.books.contains { $0.id == book.id } }
  private var current: Book { app.books.first { $0.id == book.id } ?? book }

  private func load() async {
    guard let s = app.source(book.origin) else {
      error = "找不到書源"
      loading = false
      return
    }
    loading = true
    error = nil
    do {
      let web = WebBook(s, on: .reader)
      let t0 = Date()
      let (b, res) = try await web.info(book)
      Perf.add("載入詳情", t0)
      book = b
      let t1 = Date()
      let c = try await web.toc(b, preloaded: res)
      Perf.add("載入目錄", t1)
      if c.isEmpty { throw AppError("目錄是空的") }
      chapters = c
      book.totalChapters = c.count
      let bk = book
      await Task.detached { ChapterStore.saveToc(bk, c) }.value
      if var k = app.books.first(where: { $0.id == bk.id }) {
        k.tocUrl = bk.tocUrl
        k.totalChapters = c.count
        app.updateBook(k)
      }
    } catch { self.error = error.localizedDescription }
    loading = false
  }
}

// MARK: - 搜尋

struct SearchView: View {
  @EnvironmentObject var app: AppState
  @State private var key = ""
  @State private var only = ""
  @State private var results: [Book] = []
  @State private var done = 0
  @State private var total = 0
  @State private var failures: [String] = []
  @State private var task: Task<Void, Never>?

  var body: some View {
    NavigationStack {
      List {
        if total > 0, done < total { ProgressView(value: Double(done), total: Double(total)) }
        if total > 0, done == total, results.isEmpty {
          Text("沒有結果").foregroundStyle(.secondary)
          ForEach(failures, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
        }
        ForEach(results) { b in NavigationLink(value: b) { BookRow(book: b) } }
      }
      .listStyle(.plain)
      .navigationTitle("搜尋")
      .navigationDestination(for: Book.self) { DetailView(book: $0) }
      .searchable(text: $key, placement: .navigationBarDrawer(displayMode: .always), prompt: "書名、作者")
      .onSubmit(of: .search) { run() }
      .toolbar {
        Menu {
          Picker("書源", selection: $only) {
            Text("全部書源").tag("")
            ForEach(app.sources.filter { !$0.searchUrl.isEmpty }) { Text($0.name).tag($0.url) }
          }
        } label: { Image(systemName: only.isEmpty ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill") }
      }
      .onChange(of: app.searchKey) { k in
        if !k.isEmpty {
          key = k
          app.searchKey = ""
          run()
        }
      }
    }
  }

  private func run() {
    let k = key.trimmed
    if k.isEmpty { return }
    task?.cancel()
    let list = app.sources.filter { !$0.searchUrl.isEmpty && (only.isEmpty ? $0.enabled : $0.url == only) }
    if list.isEmpty { return app.show("先到「書源」匯入書源") }
    results = []
    failures = []
    done = 0
    total = list.count
    task = Task {
      let t0 = Date()
      await withTaskGroup(of: (String, Result<[Book], Error>).self) { g in
        var next = 0
        func add() {
          guard next < list.count else { return }
          let s = list[next], w = ScriptWorker.search[next % ScriptWorker.search.count]
          next += 1
          g.addTask {
            do { return (s.name, .success(try await WebBook(s, on: w).search(k))) } catch { return (s.name, .failure(error)) }
          }
        }
        for _ in 0..<8 { add() }
        for await (n, r) in g {
          if Task.isCancelled { return }
          done += 1
          switch r {
          case .success(let b):
            var seen = Set(results.map(\.id))
            results += b.filter { seen.insert($0.id).inserted }
          case .failure(let e): failures.append("\(n)：\(e.localizedDescription)")
          }
          add()
        }
      }
      if !Task.isCancelled { Perf.add("搜尋全部書源", t0) }
    }
  }
}
