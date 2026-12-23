import AuthenticationServices
import SwiftUI

// MARK: - 發現

struct AidokuExplore: View {
  let source: AidokuSource
  @State private var tabs: [Tab] = []
  @State private var tab: Tab?
  @State private var error: String?
  @State private var settings = false
  @State private var filtering = false
  @State private var key = ""
  @State private var query = ""
  @State private var filters: [String: AFilter] = [:]
  @State private var generation = 0

  enum Tab: Hashable {
    case home, listing(AListing), all
    var name: String {
      switch self {
      case .home: return "首頁"
      case .listing(let l): return l.name
      case .all: return "全部"
      }
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          ForEach(tabs, id: \.self) { t in
            Button { tab = t } label: {
              Text(t.name).font(.footnote.weight(tab == t ? .semibold : .regular)).padding(.horizontal, 14).padding(.vertical, 8)
                .background(tab == t ? Color.primary : Color(.secondarySystemFill), in: Capsule())
                .foregroundStyle(tab == t ? Color(.systemBackground) : Color.primary)
            }.buttonStyle(.plain)
          }
        }.padding(.horizontal, 16).padding(.vertical, 8)
      }
      if tab == .all {
        HStack {
          TextField("在這個書源搜尋", text: $key).textFieldStyle(.roundedBorder).submitLabel(.search).onSubmit { query = key.trimmed }
          if !Aidoku.filters(source).isEmpty {
            Button { filtering = true } label: { Image(systemName: filters.isEmpty ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill") }
          }
        }.padding(.horizontal, 16).padding(.bottom, 8)
      }
      if let error { Failure(message: error) { Task { await load() } } } else {
        switch tab {
        case nil: ProgressView().frame(maxHeight: .infinity)
        case .home: AidokuHome(source: source).id(generation)
        case .listing(let l): AidokuBooks(id: "\(l.id)|\(generation)") { try await Aidoku.list(source, l, page: $0) }
        case .all:
          let q = query, f = Array(filters.values)
          AidokuBooks(id: "\(q)|\(f.hashValue)|\(generation)") { try await Aidoku.search(source, q, page: $0, filters: f) }
        }
      }
    }
    .toolbar {
      ToolbarItem(placement: .navigationBarLeading) { Button { settings = true } label: { Image(systemName: "gearshape") } }
    }
    .task(id: source.id) { await load() }
    .sheet(isPresented: $settings, onDismiss: { generation += 1 }) { NavigationStack { AidokuSettingsView(source: source) } }
    .sheet(isPresented: $filtering) { FilterSheet(list: Aidoku.filters(source), picked: $filters) }
  }

  private func load() async {
    error = nil
    tab = nil
    tabs = []
    filters = [:]
    key = ""
    query = ""
    do {
      let rt = try await Aidoku.runtime(source.id)
      tabs = (rt.has("get_home") ? [.home] : []) + (try await Aidoku.listings(source)).map { .listing($0) } + [.all]
      tab = tabs[0]
    } catch is CancellationError {} catch { self.error = error.localizedDescription }
  }
}

struct Failure: View {
  let message: String
  let retry: () -> Void
  var body: some View {
    VStack(spacing: 14) {
      Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
      Button("重試", action: retry).buttonStyle(.borderedProminent)
    }.padding(32).frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

/// 一格一格的書，捲到底載下一頁
struct AidokuBooks: View {
  let id: String
  let fetch: (Int) async throws -> ([Book], Bool)
  @State private var books: [Book] = []
  @State private var page = 1
  @State private var more = true
  @State private var busy = false
  @State private var error: String?

  var body: some View {
    ScrollView {
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 100, maximum: 150), spacing: 14)], spacing: 16) {
        ForEach(books) { b in
          NavigationLink(value: b) { BookTile(book: b) }.buttonStyle(.plain).onAppear { if b.id == books.last?.id { Task { await next() } } }
        }
      }.padding(16)
      if busy { ProgressView().padding() }
      if let error { Failure(message: error) { Task { await next() } } } else if !busy, books.isEmpty, !more { Text("沒有結果").foregroundStyle(.secondary).padding(40) }
    }
    .task(id: id) {
      books = []
      page = 1
      more = true
      busy = false
      await next()
    }
  }

  private func next() async {
    if busy || !more { return }
    busy = true
    error = nil
    let now = id
    do {
      let (l, m) = try await fetch(page)
      if now != id || Task.isCancelled { return }
      var seen = Set(books.map(\.id))
      let fresh = l.filter { seen.insert($0.id).inserted }
      books += fresh
      page += 1
      more = m && !fresh.isEmpty
    } catch { if now == id, !Task.isCancelled { self.error = error.localizedDescription } }
    busy = false
  }
}

struct BookTile: View {
  let book: Book
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      CoverView(book: book)
      Text(book.name).font(.footnote).lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
    }
  }
}

/// 書源自己排的首頁
private struct AidokuHome: View {
  let source: AidokuSource
  @State private var sections: [AHomeSection] = []
  @State private var busy = true
  @State private var error: String?

  var body: some View {
    if let error, sections.allSatisfy(\.isEmpty) { Failure(message: error) { Task { await load() } } } else {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 20) {
          ForEach(Array(sections.enumerated()), id: \.offset) { _, s in if !s.isEmpty { section(s) } }
          if busy { ProgressView().frame(maxWidth: .infinity).padding() }
        }.padding(.vertical, 10)
      }
      .refreshable { await load() }
      .task { if sections.isEmpty { await load() } }
    }
  }

  private func load() async {
    busy = true
    error = nil
    do {
      sections = try await Aidoku.runtime(source.id).home { p in Task { @MainActor in if busy { sections = p } } }
    } catch { self.error = error.localizedDescription }
    busy = false
  }

  private func book(_ l: ALink) -> Book? {
    guard case .manga(let m)? = l.target else { return nil }
    var b = Aidoku.book(source, m)
    if b.name.isEmpty { b.name = l.title }
    if b.coverUrl.isEmpty { b.coverUrl = l.image ?? "" }
    return b
  }
  private func cover(_ l: ALink) -> Book {
    var b = Book()
    b.origin = source.origin
    b.bookUrl = l.image ?? l.title
    b.name = l.title
    b.coverUrl = l.image ?? ""
    return b
  }

  @ViewBuilder private func open<V: View>(_ l: ALink, @ViewBuilder _ v: () -> V) -> some View {
    switch l.target {
    case .manga: NavigationLink(value: book(l)!, label: v).buttonStyle(.plain)
    case .listing(let x): NavigationLink(value: AidokuPlace(source: source, listing: x), label: v).buttonStyle(.plain)
    case .url(let u): Button { host.openBrowser(u, l.title, nil) } label: { v() }.buttonStyle(.plain)
    case nil: v()
    }
  }

  @ViewBuilder private func section(_ s: AHomeSection) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      if let t = s.title, !t.isEmpty {
        HStack(alignment: .firstTextBaseline) {
          Text(t).font(.title3.bold())
          Spacer()
          if let l = s.listing { NavigationLink("更多", value: AidokuPlace(source: source, listing: l)).font(.footnote) }
        }.padding(.horizontal, 16)
      }
      switch s.kind {
      case 0, 2: row(s.links, wide: s.kind == 0)
      case 1: mangas(s.mangas)
      case 3:
        VStack(spacing: 0) {
          ForEach(Array(s.links.enumerated()), id: \.offset) { i, l in
            open(l) {
              HStack(spacing: 12) {
                if s.ranking { Text("\(i + 1)").font(.headline.monospacedDigit()).foregroundStyle(i < 3 ? Color.accentColor : .secondary).frame(width: 26) }
                CoverView(book: book(l) ?? cover(l)).frame(width: 44)
                VStack(alignment: .leading, spacing: 3) {
                  Text(l.title).lineLimit(1)
                  if let t = l.subtitle, !t.isEmpty { Text(t).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer()
              }.padding(.horizontal, 16).padding(.vertical, 6).contentShape(Rectangle())
            }
          }
        }
      case 4:
        VStack(spacing: 0) {
          ForEach(Array(s.latest.enumerated()), id: \.offset) { _, x in
            let b = Aidoku.book(source, x.0)
            NavigationLink(value: b) {
              HStack(spacing: 12) {
                CoverView(book: b).frame(width: 44)
                VStack(alignment: .leading, spacing: 3) {
                  Text(b.name).lineLimit(1)
                  Text(x.1.displayTitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
              }.padding(.horizontal, 16).padding(.vertical, 6).contentShape(Rectangle())
            }.buttonStyle(.plain)
          }
        }
      case 5:
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 80), spacing: 8)], spacing: 8) {
          ForEach(s.filters, id: \.self) { f in
            NavigationLink(value: AidokuPlace(source: source, title: f.title, filters: f.values ?? [])) { chip(f.title) }.buttonStyle(.plain)
          }
        }.padding(.horizontal, 16)
      default:
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], spacing: 8) {
          ForEach(s.links, id: \.self) { l in open(l) { chip(l.title) } }
        }.padding(.horizontal, 16)
      }
    }
  }

  private func chip(_ t: String) -> some View {
    Text(t).font(.footnote).lineLimit(1).frame(maxWidth: .infinity).padding(.vertical, 9).padding(.horizontal, 6)
      .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 10))
  }
  private func row(_ l: [ALink], wide: Bool) -> some View {
    ScrollView(.horizontal, showsIndicators: false) {
      LazyHStack(alignment: .top, spacing: 12) {
        ForEach(l, id: \.self) { x in open(x) { BookTile(book: book(x) ?? cover(x)).frame(width: wide ? 150 : 104) } }
      }.padding(.horizontal, 16)
    }
  }
  private func mangas(_ l: [AManga]) -> some View {
    ScrollView(.horizontal, showsIndicators: false) {
      LazyHStack(alignment: .top, spacing: 12) {
        ForEach(l, id: \.self) { m in
          let b = Aidoku.book(source, m)
          NavigationLink(value: b) { BookTile(book: b).frame(width: 150) }.buttonStyle(.plain)
        }
      }.padding(.horizontal, 16)
    }
  }
}

/// 首頁的「更多」和分類標籤點進去的清單
struct AidokuPlace: Hashable {
  let source: AidokuSource
  var title = ""
  var listing: AListing?
  var filters: [AFilter] = []

  init(source: AidokuSource, listing: AListing) {
    self.source = source
    self.listing = listing
    title = listing.name
  }
  init(source: AidokuSource, title: String, filters: [AFilter]) {
    self.source = source
    self.title = title
    self.filters = filters
  }
}

struct AidokuPlaceView: View {
  let place: AidokuPlace
  var body: some View {
    AidokuBooks(id: place.title) { p in
      if let l = place.listing { return try await Aidoku.list(place.source, l, page: p) }
      return try await Aidoku.search(place.source, "", page: p, filters: place.filters)
    }
    .navigationTitle(place.title).navigationBarTitleDisplayMode(.inline)
  }
}

private struct FilterSheet: View {
  let list: [AidokuFilter]
  @Binding var picked: [String: AFilter]
  @Environment(\.dismiss) private var dismiss
  @State private var draft: [String: AFilter] = [:]

  var body: some View {
    NavigationStack {
      Form {
        ForEach(list) { f in
          switch f.type {
          case "select":
            Picker(f.title, selection: select(f)) { ForEach(f.options.indices, id: \.self) { Text(f.options[$0]).tag($0) } }
          case "sort":
            Section(f.title) {
              Picker("排序", selection: Binding(get: { sort(f).0 }, set: { draft[f.id] = .sort(f.id, $0, sort(f).1) })) { ForEach(f.options.indices, id: \.self) { Text(f.options[$0]).tag($0) } }
              Toggle("由小到大", isOn: Binding(get: { sort(f).1 }, set: { draft[f.id] = .sort(f.id, sort(f).0, $0) }))
            }
          case "check":
            Toggle(f.title, isOn: Binding(get: { draft[f.id] != nil }, set: { draft[f.id] = $0 ? .check(f.id, 1) : nil }))
          case "multi-select":
            DisclosureGroup(f.title) {
              ForEach(f.options.indices, id: \.self) { i in Toggle(f.options[i], isOn: multi(f, f.value(i))) }
            }
          default:
            TextField(f.title, text: Binding(get: { if case .text(_, let v)? = draft[f.id] { return v } else { return "" } }, set: { draft[f.id] = $0.isEmpty ? nil : .text(f.id, $0) }))
          }
        }
      }
      .navigationTitle("篩選").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("清除") { draft = [:] } }
        ToolbarItem(placement: .confirmationAction) {
          Button("完成") {
            picked = draft
            dismiss()
          }
        }
      }
    }.onAppear { draft = picked }
  }

  private func select(_ f: AidokuFilter) -> Binding<Int> {
    Binding(
      get: {
        guard case .select(_, let v)? = draft[f.id] else { return f.defaultIndex }
        return f.options.indices.first { f.value($0) == v } ?? f.defaultIndex
      }, set: { draft[f.id] = $0 == f.defaultIndex ? nil : .select(f.id, f.value($0)) })
  }
  private func sort(_ f: AidokuFilter) -> (Int, Bool) {
    if case .sort(_, let i, let a)? = draft[f.id] { return (i, a) }
    return (f.defaultIndex, f.ascending)
  }
  private func multi(_ f: AidokuFilter, _ v: String) -> Binding<Bool> {
    var on: [String] { if case .multi(_, let l, _)? = draft[f.id] { return l } else { return [] } }
    return Binding(get: { on.contains(v) }, set: { x in
      let l = x ? on + [v] : on.filter { $0 != v }
      draft[f.id] = l.isEmpty ? nil : .multi(f.id, l, [])
    })
  }
}

// MARK: - 書源清單

struct AidokuRepoView: View {
  let url: String
  @EnvironmentObject var app: AppState
  @State private var repo: AidokuRepo?
  @State private var error: String?
  @State private var busy: Set<String> = []
  @State private var key = ""
  @State private var language = ""

  private var languages: [String] { Set(repo?.items.flatMap(\.languages) ?? []).sorted() }
  private var items: [AidokuRepoItem] {
    (repo?.items ?? []).filter { (language.isEmpty || $0.languages.contains(language)) && (key.trimmed.isEmpty || $0.name.localizedCaseInsensitiveContains(key.trimmed)) }
  }

  var body: some View {
    Group {
      if let error { Failure(message: error) { Task { await load() } } } else if repo == nil { ProgressView() } else {
        List(items) { i in
          HStack(spacing: 12) {
            AsyncImage(url: URL(string: i.icon)) { $0.resizable() } placeholder: { Color(.secondarySystemFill) }.frame(width: 38, height: 38).clipShape(RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 2) {
              Text(i.name).lineLimit(1)
              Text((i.languages + ["v\(i.version)"] + (i.contentRating == 2 ? ["18+"] : [])).joined(separator: "・")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            action(i)
          }
        }
        .listStyle(.plain)
        .searchable(text: $key, prompt: "書源名稱")
      }
    }
    .navigationTitle(repo?.name ?? "書源清單").navigationBarTitleDisplayMode(.inline)
    .toolbar {
      Menu {
        Picker("語言", selection: $language) {
          Text("全部語言").tag("")
          ForEach(languages, id: \.self) { Text(Locale.current.localizedString(forIdentifier: $0) ?? $0).tag($0) }
        }
      } label: { Image(systemName: language.isEmpty ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill") }
    }
    .task { if repo == nil { await load() } }
  }

  @ViewBuilder private func action(_ i: AidokuRepoItem) -> some View {
    let cur = app.aidoku.first { $0.id == i.id }
    if busy.contains(i.id) { ProgressView() } else if let cur, cur.version >= i.version {
      Text("已安裝").font(.caption).foregroundStyle(.secondary)
    } else {
      Button(cur == nil ? "安裝" : "更新") {
        busy.insert(i.id)
        Task {
          do { try await Aidoku.install(from: i.download) } catch { app.show(error.localizedDescription) }
          app.aidoku = Aidoku.installed
          busy.remove(i.id)
        }
      }.buttonStyle(.bordered).font(.caption)
    }
  }

  private func load() async {
    error = nil
    do {
      let r = try await Aidoku.repo(url)
      repo = r
      if language.isEmpty, r.items.contains(where: { $0.languages.contains("zh") }) { language = "zh" }
    } catch { self.error = error.localizedDescription }
  }
}

// MARK: - 書源設定

struct AidokuSettingsView: View {
  let source: AidokuSource
  @EnvironmentObject var app: AppState
  @Environment(\.dismiss) private var dismiss
  @State private var items: [[String: Any]] = []
  @State private var version = 0
  @State private var login: Int?
  @State private var user = ""
  @State private var pass = ""
  @State private var adding: Int?
  @State private var word = ""
  @State private var confirm: Int?
  @State private var busy = false

  private var set: AidokuSettings { AidokuSettings(source.id) }

  var body: some View {
    Form {
      ForEach(items.indices, id: \.self) { i in row(i, items[i]).disabled(!allowed(items[i])) }
      if let u = source.urls.first, u.hasPrefix("http") {
        Button("通過網站的真人驗證") {
          let ua = VerifiedHosts.ua(u) ?? HTTP.userAgent
          Task { if await host.solveChallenge(u, ua) { VerifiedHosts.set(u, ua) } }
        }
      }
    }
    .id(version)
    .disabled(busy)
    .overlay { if busy { ProgressView() } }
    .navigationTitle(source.name).navigationBarTitleDisplayMode(.inline)
    .toolbar { Button("完成") { dismiss() } }
    .onAppear { items = Aidoku.settings(source) }
    .alert(login.map { title(items[$0]) } ?? "登入", isPresented: shown($login), presenting: login) { i in
      TextField((items[i]["useEmail"] as? Bool) == true ? "電子郵件" : "帳號", text: $user).textInputAutocapitalization(.never).autocorrectionDisabled()
      SecureField("密碼", text: $pass)
      Button("登入") { work("登入成功", "登入失敗：帳號或密碼不對") { try await Aidoku.basicLogin(source, items[i], user.trimmed, pass) } }
      Button("取消", role: .cancel) {}
    } message: { _ in Text("帳號只存在這台裝置。") }
    .alert("新增", isPresented: shown($adding), presenting: adding) { i in
      TextField(text(items[i], "placeholder"), text: $word)
      Button("新增") {
        let k = text(items[i], "key"), l = value(items[i]) as? [String] ?? []
        if !word.trimmed.isEmpty, !l.contains(word.trimmed) { put(items[i], l + [word.trimmed], k) }
      }
      Button("取消", role: .cancel) {}
    }
    .alert(confirm.map { let t = text(items[$0], "confirmTitle"); return t.isEmpty ? title(items[$0]) : t } ?? "", isPresented: shown($confirm), presenting: confirm) { i in
      Button("確定", role: .destructive) { press(items[i]) }
      Button("取消", role: .cancel) {}
    } message: { Text(text(items[$0], "confirmText")) }
  }

  private func shown(_ b: Binding<Int?>) -> Binding<Bool> { Binding(get: { b.wrappedValue != nil }, set: { if !$0 { b.wrappedValue = nil } }) }
  private func text(_ i: [String: Any], _ k: String) -> String { JSON.text(i[k]) }
  private func title(_ i: [String: Any]) -> String { text(i, "title").isEmpty ? text(i, "key") : text(i, "title") }
  private func strings(_ i: [String: Any], _ k: String) -> [String] { (i[k] as? [Any] ?? []).map { JSON.text($0) } }
  private func number(_ i: [String: Any], _ k: String) -> Double? { (i[k] as? NSNumber)?.doubleValue }

  /// 預設值寫在項目裡，不用等書源跑起來
  private func value(_ i: [String: Any]) -> Any? {
    let s = set
    s.register([i])
    if s.get(text(i, "key")) == nil, let v = strings(i, "values").first {
      return text(i, "type") == "multi-select" ? (i["default"] as? [Any])?.map { JSON.text($0) } ?? [String]() : v
    }
    return s.get(text(i, "key"))
  }
  private func put(_ i: [String: Any], _ v: Any?, _ k: String? = nil) {
    set.set(k ?? text(i, "key"), v)
    version += 1
    let n = text(i, "notification")
    if !n.isEmpty { Task { try? await Aidoku.runtime(source.id).notify(n) } }
  }
  /// 要先登入或先開某個開關才能用
  private func allowed(_ i: [String: Any]) -> Bool {
    let r = text(i, "requires")
    if r.isEmpty { return true }
    if let login = items.first(where: { text($0, "key") == r && text($0, "type") == "login" }) { return Aidoku.loginName(source, login) != nil }
    let v = items.first { text($0, "key") == r }.map { value($0) } ?? set.get(r)
    return (v as? Bool) == true || (v as? String)?.isEmpty == false
  }

  @ViewBuilder private func row(_ n: Int, _ i: [String: Any]) -> some View {
    let t = title(i)
    switch text(i, "type") {
    case "header": Text(t).font(.footnote.bold()).foregroundStyle(.secondary)
    case "footer": Text(t).font(.caption).foregroundStyle(.secondary)
    case "switch", "toggle": Toggle(t, isOn: Binding(get: { (value(i) as? Bool) ?? false }, set: { put(i, $0) }))
    case "select", "picker":
      let v = strings(i, "values"), names = strings(i, "titles")
      Picker(t, selection: Binding(get: { JSON.text(value(i)) }, set: { put(i, $0) })) { ForEach(v.indices, id: \.self) { Text(names.indices.contains($0) ? names[$0] : v[$0]).tag(v[$0]) } }
    case "segment":
      let o = strings(i, "options")
      Picker(t, selection: Binding(get: { (value(i) as? Int) ?? 0 }, set: { put(i, $0) })) { ForEach(o.indices, id: \.self) { Text(o[$0]).tag($0) } }
    case "multi-select":
      let v = strings(i, "values"), names = strings(i, "titles")
      DisclosureGroup(t) {
        ForEach(v.indices, id: \.self) { k in
          Toggle(names.indices.contains(k) ? names[k] : Locale.current.localizedString(forIdentifier: v[k]) ?? v[k], isOn: Binding(get: { (value(i) as? [String] ?? []).contains(v[k]) }, set: { on in
            let l = value(i) as? [String] ?? []
            put(i, on ? l + [v[k]] : l.filter { $0 != v[k] })
          }))
        }
      }
    case "editable-list":
      DisclosureGroup(t) {
        ForEach(value(i) as? [String] ?? [], id: \.self) { w in
          HStack {
            Text(w)
            Spacer()
            Button { put(i, (value(i) as? [String] ?? []).filter { $0 != w }) } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain)
          }
        }
        Button("新增") {
          word = ""
          adding = n
        }
      }
    case "text":
      let b = Binding(get: { JSON.text(value(i)) }, set: { set.set(text(i, "key"), $0) })
      if (i["secure"] as? Bool) == true { SecureField(t, text: b) } else {
        LabeledContent(t) { TextField(text(i, "placeholder"), text: b).multilineTextAlignment(.trailing).textInputAutocapitalization(.never).autocorrectionDisabled() }
      }
    case "stepper":
      let v = (value(i) as? Double) ?? (value(i) as? Int).map(Double.init) ?? number(i, "minimumValue") ?? 0
      Stepper("\(t)：\(v == v.rounded() ? "\(Int(v))" : "\(v)")", value: Binding(get: { v }, set: { put(i, $0) }), in: (number(i, "minimumValue") ?? -1e6)...(number(i, "maximumValue") ?? 1e6), step: number(i, "stepValue") ?? 1)
    case "button":
      Button(t, role: (i["destructive"] as? Bool) == true ? .destructive : nil) { i["confirmTitle"] != nil || i["confirmText"] != nil ? confirm = n : press(i) }
    case "link": Button(t) { host.openBrowser(text(i, "url"), t, nil) }
    case "login":
      if let name = Aidoku.loginName(source, i) {
        Button(name.isEmpty ? "登出" : "登出（\(name)）", role: .destructive) { work("已登出", "") { try await Aidoku.logout(source, i); return true } }
      } else {
        Button(t) { signIn(n, i) }
      }
    default: Text(t).foregroundStyle(.secondary)
    }
  }

  private func press(_ i: [String: Any]) {
    let n = text(i, "notification")
    work("已執行", "") { try await Aidoku.runtime(source.id).notify(n.isEmpty ? text(i, "key") : n); return true }
  }

  private func signIn(_ n: Int, _ i: [String: Any]) {
    switch text(i, "method") {
    case "", "basic":
      user = ""
      pass = ""
      login = n
    case "oauth": work("已登入", "還沒登入") { try await Aidoku.oauth(source, i, open: OAuth.open) }
    default:
      var u = text(i, "url")
      if let v = set.get(text(i, "urlKey")) as? String, v.hasPrefix("http") { u = v }
      if u.isEmpty { u = source.urls.first ?? "" }
      if u.isEmpty { return }
      let keys = strings(i, "localStorageKeys"), url = u
      work("登入成功", "還沒登入成功，請再試一次") {
        guard let local = await BrowserRequest.login(url, title(i), keys) else { return false }
        return try await Aidoku.webLogin(source, i, CookieStore.parse(CookieStore.shared.get(url)), local)
      }
    }
  }

  private func work(_ ok: String, _ bad: String, _ f: @escaping () async throws -> Bool) {
    busy = true
    Task {
      do { app.show(try await f() ? ok : bad) } catch { app.show(error.localizedDescription) }
      busy = false
      version += 1
    }
  }
}

/// 系統的網頁登入視窗，會自己攔下導回 App 的網址
private final class OAuth: NSObject, ASWebAuthenticationPresentationContextProviding {
  private static var current: (ASWebAuthenticationSession, OAuth)?

  @MainActor
  static func open(_ url: URL, _ scheme: String) async throws -> URL? {
    try await withCheckedThrowingContinuation { c in
      let o = OAuth()
      let s = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { u, e in
        current = nil
        if let e, (e as? ASWebAuthenticationSessionError)?.code != .canceledLogin { c.resume(throwing: e) } else { c.resume(returning: u) }
      }
      s.presentationContextProvider = o
      current = (s, o)
      s.start()
    }
  }
  func presentationAnchor(for s: ASWebAuthenticationSession) -> ASPresentationAnchor {
    MainActor.assumeIsolated { Overlay.top?.view.window ?? ASPresentationAnchor() }
  }
}
