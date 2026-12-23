import SwiftUI

struct ExploreView: View {
  @EnvironmentObject var app: AppState
  @AppStorage("exploreSource") private var sourceUrl = ""
  @State private var kinds: [ExploreKind] = []
  @State private var info: [String: String] = [:]
  @State private var selected: ExploreKind?
  @State private var books: [Book] = []
  @State private var page = 1
  @State private var loadingKinds = false
  @State private var loadingBooks = false
  @State private var ended = false
  @State private var error: String?
  @State private var showLogin = false
  @State private var loadedFor: String?

  private var list: [BookSource] { app.sources.filter { !$0.exploreUrl.trimmed.isEmpty } }
  private var aidoku: AidokuSource? {
    let l = app.aidoku.filter(\.enabled)
    return l.first { $0.origin == sourceUrl } ?? (list.isEmpty ? l.first : nil)
  }
  private var source: BookSource? { aidoku == nil ? list.first { $0.url == sourceUrl } ?? list.first : nil }

  var body: some View {
    NavigationStack {
      Group { if let aidoku { AidokuExplore(source: aidoku).id(aidoku.id) } else { legado } }
      .navigationTitle(aidoku?.name ?? source?.name ?? "發現").navigationBarTitleDisplayMode(.inline)
      .navigationDestination(for: Book.self) { DetailView(book: $0) }
      .navigationDestination(for: AidokuPlace.self) { AidokuPlaceView(place: $0) }
      .toolbar {
        ToolbarItem(placement: .navigationBarTrailing) {
          Menu {
            Picker("書源", selection: Binding(get: { aidoku?.origin ?? source?.url ?? "" }, set: { sourceUrl = $0 })) {
              ForEach(app.aidoku.filter(\.enabled)) { Text($0.name).tag($0.origin) }
              ForEach(list) { Text($0.name).tag($0.url) }
            }
          } label: { Image(systemName: "chevron.up.chevron.down") }
        }
      }
    }
  }

  private var legado: some View {
      List {
        if loadingKinds { HStack { ProgressView(); Text("載入分類…").foregroundStyle(.secondary) }.listRowSeparator(.hidden) }
        if !kinds.isEmpty { kindGrid.listRowSeparator(.hidden) }
        if let error { Text(error).font(.footnote).foregroundStyle(.red) }
        ForEach(books) { b in
          NavigationLink(value: b) { BookRow(book: b) }
            .onAppear { if b.id == books.last?.id { Task { await more() } } }
        }
        if loadingBooks { HStack { Spacer(); ProgressView(); Spacer() }.listRowSeparator(.hidden) }
        if list.isEmpty { Text("先到「書源」匯入有發現頁的書源").foregroundStyle(.secondary) }
      }
      .listStyle(.plain)
      .refreshable { await loadKinds(refresh: true) }
      .toolbar {
        ToolbarItem(placement: .navigationBarLeading) {
          if source?.loginUrl.isEmpty == false { Button { showLogin = true } label: { Image(systemName: "person.crop.circle") } }
        }
      }
      .task(id: source?.url) { if loadedFor != source?.url || kinds.isEmpty { await loadKinds(refresh: false) } }
      .onChange(of: app.exploreRefresh) { _ in Task { await loadKinds(refresh: true) } }
      .sheet(isPresented: $showLogin) { if let source { LoginView(source: source) } }
  }

  private var kindGrid: some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 8)], spacing: 8) {
      ForEach(kinds) { k in
        switch k.type {
        case "select":
          Menu {
            ForEach(k.chars, id: \.self) { c in
              Button(c) {
                info[k.title] = c
                run(k.action)
              }
            }
          } label: { chip("\(k.label)：\(info[k.title] ?? k.defaultValue)", on: false) }
        case "text":
          TextField(k.label, text: Binding(get: { info[k.title] ?? k.defaultValue }, set: { info[k.title] = $0 }))
            .textFieldStyle(.roundedBorder).font(.footnote).onSubmit { run(k.action) }
        case "button", "toggle":
          Button { run(k.action) } label: { chip(k.label, on: false) }.buttonStyle(.plain)
        default:
          if k.isScriptLink {
            Button { run(k.url) } label: { chip(k.label, on: false) }.buttonStyle(.plain)
          } else if k.url.trimmed.isEmpty {
            Text(k.label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
          } else {
            Button { Task { await open(k) } } label: { chip(k.label, on: selected?.id == k.id) }.buttonStyle(.plain)
          }
        }
      }
    }
  }

  private func chip(_ t: String, on: Bool) -> some View {
    Text(t).font(.footnote).lineLimit(1).frame(maxWidth: .infinity).padding(.vertical, 8).padding(.horizontal, 6)
      .background(on ? Color.accentColor : Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 10))
      .foregroundStyle(on ? Color.white : Color.primary)
  }

  private func loadKinds(refresh: Bool) async {
    guard let s = source else { return }
    let old = selected?.title
    loadedFor = s.url
    loadingKinds = true
    error = nil
    if !refresh {
      kinds = []
      books = []
      selected = nil
    }
    info = (KvStore.shared.get("exploreInfo_\(s.url)").flatMap { JSON.parse($0) as? [String: String] }) ?? [:]
    do {
      let t0 = Date()
      let k = try await WebBook(s, on: .explore).exploreKinds(refresh: refresh)
      if source?.url != s.url { return }
      Perf.add("發現分類", t0)
      kinds = k
      for x in k where (x.type == "select" || x.type == "text") && info[x.title] == nil { info[x.title] = x.defaultValue }
      loadingKinds = false
      let links = k.filter { $0.isLink && !$0.isScriptLink && !$0.url.trimmed.isEmpty }
      if let f = links.first(where: { $0.title == old }) ?? links.first { await open(f) }
    } catch is CancellationError {} catch { self.error = error.localizedDescription }
    loadingKinds = false
  }

  private func run(_ action: String) {
    guard let s = source else { return }
    KvStore.shared.put("exploreInfo_\(s.url)", JSON.string(info))
    let i = info
    Task {
      do { try await WebBook(s, on: .explore).action(action, info: i) } catch { self.error = error.localizedDescription }
    }
  }

  private func open(_ k: ExploreKind) async {
    selected = k
    books = []
    page = 1
    ended = false
    error = nil
    loadingBooks = false
    await more()
  }

  private func more() async {
    guard let s = source, let k = selected, !loadingBooks, !ended else { return }
    loadingBooks = true
    defer { if selected?.id == k.id { loadingBooks = false } }
    do {
      let t0 = Date()
      let l = try await WebBook(s, on: .explore).explore(k.url, page: page)
      if selected?.id != k.id { return }
      Perf.add("發現一頁書", t0)
      var seen = Set(books.map(\.id))
      let fresh = l.filter { seen.insert($0.id).inserted }
      books += fresh
      page += 1
      ended = fresh.isEmpty
    } catch {
      if selected?.id == k.id {
        self.error = error.localizedDescription
        ended = true
      }
    }
  }
}

// MARK: - 登入

struct LoginView: View {
  let source: BookSource
  @Environment(\.dismiss) private var dismiss
  @EnvironmentObject var app: AppState
  @State private var form: [String: String] = [:]
  @State private var busy = false
  @State private var web: BrowserRequest?

  struct Field: Identifiable {
    let id = UUID()
    let name: String, type: String, action: String
  }
  private let fields: [Field]

  init(source: BookSource) {
    self.source = source
    fields = (JSON.lenient(source.loginUi) as? [Any] ?? []).compactMap { $0 as? [String: Any] }.map {
      Field(name: JSON.text($0["name"]).trimmed, type: JSON.text($0["type"]), action: JSON.text($0["action"]).trimmed)
    }.filter { !$0.name.isEmpty }
  }

  private var script: String {
    RulePiece.split(source.loginUrl).map { $0.filter(\.isJs).map(\.text).joined(separator: "\n") } ?? source.loginUrl
  }
  private var isWeb: Bool { source.loginUi.trimmed.isEmpty && !source.loginUrl.contains("function login") && RulePiece.split(source.loginUrl) == nil }

  var body: some View {
    NavigationStack {
      Form {
        if isWeb {
          Button("開啟登入網頁") {
            let u = source.loginUrl.components(separatedBy: ",{").first ?? ""
            web = BrowserRequest(url: URLText.absolute(source.url, u), title: "登入", html: nil, done: nil)
          }
        }
        ForEach(fields) { f in
          switch f.type {
          case "button":
            if f.action.isEmpty {
              Text(f.name).font(.caption).foregroundStyle(.secondary)
            } else {
              Button(f.name) { press(f) }
            }
          case "password": SecureField(f.name, text: bind(f.name))
          default: TextField(f.name, text: bind(f.name)).textInputAutocapitalization(.never).autocorrectionDisabled()
          }
        }
        if !isWeb, !fields.contains(where: { $0.action.contains("login(") }) {
          Button("登入") { run("if (typeof login === 'function') login.apply(this);") }
        }
        Text("帳號只存在這台裝置。").font(.caption).foregroundStyle(.secondary)
      }
      .disabled(busy)
      .overlay { if busy { ProgressView() } }
      .navigationTitle(source.name).navigationBarTitleDisplayMode(.inline)
      .toolbar { Button("關閉") { dismiss() } }
      .onAppear { form = saved() }
      .sheet(item: $web) { BrowserView(request: $0) }
    }
  }

  private func bind(_ k: String) -> Binding<String> { Binding(get: { form[k] ?? "" }, set: { form[k] = $0 }) }
  private func saved() -> [String: String] {
    (KvStore.shared.get("loginInfo_\(source.url)").flatMap { JSON.parse($0) as? [String: Any] })?.mapValues { JSON.text($0) } ?? [:]
  }

  private func press(_ f: Field) {
    if f.action.hasPrefix("http") {
      web = BrowserRequest(url: f.action, title: f.name, html: nil, done: nil)
    } else {
      run(f.action)
    }
  }

  private func run(_ action: String) {
    KvStore.shared.put("loginInfo_\(source.url)", JSON.string(form))
    busy = true
    let f = form
    Task {
      do { try await WebBook(source, on: .explore).action(action, prefix: script, result: f) } catch { app.show(error.localizedDescription) }
      form.merge(saved()) { $1 }
      busy = false
    }
  }
}

// MARK: - 書源

struct SourcesView: View {
  @EnvironmentObject var app: AppState
  @State private var picking = false
  @State private var asking = false
  @State private var url = ""
  @State private var login: BookSource?
  @State private var setting: AidokuSource?

  var body: some View {
    NavigationStack {
      List {
        ForEach(Aidoku.repos, id: \.self) { u in
          NavigationLink { AidokuRepoView(url: u) } label: {
            VStack(alignment: .leading) {
              Text("Aidoku 清單").lineLimit(1)
              Text(u).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
          }
        }
        .onDelete { i in
          Aidoku.repos.remove(atOffsets: i)
          app.objectWillChange.send()
        }
        ForEach(app.aidoku) { s in
          HStack(spacing: 12) {
            if let i = UIImage(contentsOfFile: s.icon.path) { Image(uiImage: i).resizable().frame(width: 34, height: 34).clipShape(RoundedRectangle(cornerRadius: 8)) }
            VStack(alignment: .leading) {
              Text(s.name).lineLimit(1)
              Text("Aidoku・v\(s.version)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("設定") { setting = s }.buttonStyle(.bordered).font(.caption)
            Toggle("", isOn: Binding(get: { s.enabled }, set: { v in app.setAidoku(s) { $0.enabled = v } })).labelsHidden()
          }
        }
        .onDelete { i in for s in i.map({ app.aidoku[$0] }) { app.removeAidoku(s) } }
        ForEach(app.sources) { s in
          HStack {
            VStack(alignment: .leading) {
              Text(s.name).lineLimit(1)
              Text(s.url).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if !s.loginUrl.isEmpty { Button("登入") { login = s }.buttonStyle(.bordered).font(.caption) }
            Toggle("", isOn: Binding(get: { s.enabled }, set: { v in
              if let i = app.sources.firstIndex(where: { $0.url == s.url }) {
                app.sources[i].enabled = v
                app.saveSources()
              }
            })).labelsHidden()
          }
        }
        .onDelete { i in
          app.sources.remove(atOffsets: i)
          app.saveSources()
        }
      }
      .overlay { if app.sources.isEmpty, app.aidoku.isEmpty, Aidoku.repos.isEmpty { Text("右上角匯入書源").foregroundStyle(.secondary) } }
      .navigationTitle("書源")
      .toolbar {
        Menu {
          Button("從檔案匯入") { picking = true }
          Button("從剪貼簿匯入") { app.importSources(UIPasteboard.general.string ?? "") }
          Button("從網址匯入") { asking = true }
        } label: { Image(systemName: "plus") }
      }
      .fileImporter(isPresented: $picking, allowedContentTypes: [.json, .plainText, .data]) { r in
        guard case .success(let u) = r else { return }
        let ok = u.startAccessingSecurityScopedResource()
        defer { if ok { u.stopAccessingSecurityScopedResource() } }
        if let d = try? Data(contentsOf: u) { Task { await app.importAny(d) } } else { app.show("讀不到檔案") }
      }
      .alert("從網址匯入", isPresented: $asking) {
        TextField("https://…", text: $url)
        Button("匯入") {
          let u = url.trimmed
          Task {
            do { await app.importAny(try await HTTP.data(u, headers: ["User-Agent": HTTP.userAgent], timeout: 60).0, from: u) } catch { app.show(error.localizedDescription) }
          }
        }
        Button("取消", role: .cancel) {}
      }
      .sheet(item: $login) { LoginView(source: $0) }
      .sheet(item: $setting) { s in NavigationStack { AidokuSettingsView(source: s) } }
    }
  }
}
