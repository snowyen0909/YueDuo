import SwiftUI

/// 發現：選書源 → 工具列與分類 → 書單
struct ExploreView: View {
  @Environment(\.cs) private var cs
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
  @State private var open = true
  @State private var error: String?
  @State private var loadedFor: String?
  @State private var aidokuSearch = 0

  private var list: [BookSource] { app.exploreSources }
  private var aidokuList: [AidokuSource] { app.aidoku.filter(\.enabled) }
  private var aidoku: AidokuSource? { aidokuList.first { $0.origin == sourceUrl } ?? (list.isEmpty ? aidokuList.first : nil) }
  private var source: BookSource? { aidoku == nil ? list.first { $0.url == sourceUrl } ?? list.first : nil }

  var body: some View {
    if list.isEmpty, aidokuList.isEmpty {
      EmptyHint(icon: "explore_off_outlined", title: "沒有可用的發現頁", message: "匯入有「發現」的書源後，這裡會出現書單。").background(cs.bg.color.ignoresSafeArea())
    } else {
      Page("發現", back: false, big: true) { if !list.isEmpty, !aidokuList.isEmpty { modes } } content: {
        if let aidoku {
          VStack(spacing: 0) {
            picker
            AidokuExplore(source: aidoku, askSearch: aidokuSearch).id(aidoku.id)
          }
        } else { legado }
      }
    }
  }

  /// 一般書源／Aidoku 切換，各自回到上次看的
  private var modes: some View {
    HStack(spacing: 0) {
      ForEach([false, true], id: \.self) { v in
        let on = (aidoku != nil) == v
        Button { if !on { choose(v ? KvStore.shared.get("exploreAidoku").flatMap { id in aidokuList.first { $0.id == id }?.origin } ?? aidokuList[0].origin : KvStore.shared.get("exploreLegado") ?? list[0].url) } } label: {
          Text(v ? "Aidoku" : tr("一般書源")).fs(13, on ? .bold : .regular).fg(on ? cs.ink : cs.soft).padding(.horizontal, 14).frame(height: 34).background { if on { Capsule().fill(cs.card.color).shadow(color: .black.opacity(0.1), radius: 1.5, y: 1) } }
        }.buttonStyle(.plain)
      }
    }.padding(3).background(cs.deep.color, in: Capsule()).padding(.trailing, 10)
  }
  private func choose(_ u: String) {
    if Aidoku.isAidoku(u) { KvStore.shared.put("exploreAidoku", u.dropPrefix(7)) } else { KvStore.shared.put("exploreLegado", u) }
    sourceUrl = u
  }

  private var picker: some View {
    let name = aidoku?.name ?? source?.name ?? "選擇書源"
    let kind = aidoku.map { $0.novel ? "小說" : "漫畫" } ?? source?.group.splitting("[,，]").first ?? ""
    let layout = Prefs.shared.string("exploreLayout") == "list"
    return HStack(spacing: 8) {
      Button { SourcePicker.show(aidoku == nil ? list : [], aidoku == nil ? [] : aidokuList, aidoku?.origin ?? source?.url ?? "", choose) } label: {
        HStack(spacing: 10) {
          Text(String(name.prefix(1))).fs(13, .semibold).foregroundStyle(.white).frame(width: 26, height: 26).background(RGB.hsl(Double(name.utf16.reduce(0) { ($0 * 31 + Int($1)) % 360 }), 0.32, 0.36).color, in: RoundedRectangle(cornerRadius: 7))
          Text(name).fs(14.5, .semibold).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
          if loadingKinds { Spinner(size: 16, width: 2) }
          Text(tr(kind)).fs(11.5).fg(cs.soft).lineLimit(1)
          Icon("expand_more", 20).fg(cs.soft).padding(.leading, -8)
        }.padding(.horizontal, 12).frame(height: 48).background(cs.card.color, in: RoundedRectangle(cornerRadius: 14))
      }.buttonStyle(.plain)
      if aidoku == nil { RoundButton(icon: layout ? "grid_view_outlined" : "view_agenda_outlined", label: "切換版面", size: 48, border: false) { Prefs.shared.set("exploreLayout", layout ? "grid" : "list") } }
      RoundButton(icon: "search", label: "搜尋", size: 48, border: false) { if aidoku != nil { aidokuSearch += 1 } else { Nav.push { SearchView() } } }
    }.padding(EdgeInsets(top: 0, leading: 16, bottom: 10, trailing: 16))
  }

  private var legado: some View {
    ScrollView {
      LazyVStack(spacing: 0) {
        picker
        if !list.isEmpty { together }
        panel
        shelf
      }.padding(.bottom, 96)
    }
    .refreshable { await loadKinds(refresh: true) }
    .task(id: source?.url) { if loadedFor != source?.url || kinds.isEmpty { await loadKinds(refresh: false) } }
    .onChange(of: app.exploreRefresh) { _ in Task { await loadKinds(refresh: true) } }
  }

  /// 多個書源合在一起看
  private var together: some View {
    Button { Nav.push { DiscoverView() } } label: {
      HStack(spacing: 12) {
        Icon("auto_awesome_outlined", 20).fg(cs.accent)
        Text(tr("綜合發現")).fs(15, .bold)
        Text(tr("推薦・榜單・分類")).fs(12).fg(cs.soft).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        Icon("chevron_right").fg(cs.soft)
      }.padding(.horizontal, 14).frame(height: 48).background(cs.tint.color, in: RoundedRectangle(cornerRadius: 14)).contentShape(Rectangle())
    }.buttonStyle(.plain).padding(EdgeInsets(top: 0, leading: 16, bottom: 6, trailing: 16))
  }

  // MARK: 分類

  private func isCategory(_ k: ExploreKind) -> Bool { k.isLink && !k.url.trimmed.isEmpty && !k.isScriptLink }

  @ViewBuilder private var panel: some View {
    let items = kinds.filter { !$0.title.trimmed.isEmpty && $0.title.trimmed != "--" }
    if !items.isEmpty {
      if open {
        FlowKinds(gap: 10) {
          ForEach(items) { k in cell(k).layoutValue(key: FlowKinds.Columns.self, value: columns(k)) }
        }.padding(EdgeInsets(top: 6, leading: 16, bottom: 4, trailing: 16))
        if selected != nil { Button { open = false } label: { IconLabel("expand_less", "收起分類") }.buttonStyle(FilledStyle(kind: .text)) }
      } else {
        Button { open = true } label: {
          HStack(spacing: 10) {
            Icon("category_outlined", 18).fg(cs.soft)
            Text(selected?.title ?? tr("選擇分類")).fs(14, .bold).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            Text(tr("全部分類")).fs(13).fg(cs.soft)
            Icon("expand_more").fg(cs.soft).padding(.leading, -10)
          }.padding(EdgeInsets(top: 12, leading: 18, bottom: 12, trailing: 14)).background(cs.deep.color, in: RoundedRectangle(cornerRadius: 22))
        }.buttonStyle(.plain).padding(EdgeInsets(top: 6, leading: 16, bottom: 2, trailing: 16))
      }
    }
  }
  /// 0 依文字寬度，其餘是一行幾欄（書源可以指定比例，同 Legado）
  private func columns(_ k: ExploreKind) -> Int {
    if k.basis >= 1 { return 1 }
    if k.basis > 0 { return min(max(Int(1 / k.basis), 1), 5) }
    if ["select", "text"].contains(k.type) { return 1 }
    if ["button", "toggle"].contains(k.type) || k.isScriptLink { return 2 }
    return isCategory(k) ? 0 : 1
  }

  @ViewBuilder private func cell(_ k: ExploreKind) -> some View {
    switch k.type {
    case "select":
      let v = info[k.title] ?? k.defaultValue
      Menu {
        ForEach(k.chars, id: \.self) { c in Button(c) { info[k.title] = c; run(k.action) } }
      } label: {
        HStack {
          VStack(alignment: .leading, spacing: 2) {
            Text(k.title).fs(11).fg(cs.soft)
            Text(v.isEmpty ? k.label : v).fs(16).fg(cs.ink).lineLimit(1)
          }
          Spacer()
          Icon("arrow_drop_down").fg(cs.soft)
        }.padding(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 8)).background(cs.deep.color, in: RoundedRectangle(cornerRadius: 12))
      }
    case "text":
      InputBox(icon: "edit_outlined") { TextField(k.label, text: Binding(get: { info[k.title] ?? k.defaultValue }, set: { info[k.title] = $0 })).submitLabel(.done).onSubmit { run(k.action) } }
    case "button", "toggle":
      Button(k.label) { run(k.action) }.buttonStyle(FilledStyle(kind: .neutral, height: 42, wide: true))
    default:
      if k.isScriptLink { Button { run(k.url) } label: { IconLabel("open_in_new", k.title) }.buttonStyle(FilledStyle(kind: .outline, height: 42, wide: true)) } else {
        let head = !isCategory(k), on = !head && selected?.title == k.title && selected?.url == k.url
        Button {
          Task { await pick(k) }
          open = false
        } label: {
          Text(k.title).fs(15, head ? .bold : .medium).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).fg(on ? .white : head ? cs.soft : cs.ink).padding(.horizontal, 16).padding(.vertical, 8).frame(minHeight: 42).frame(maxWidth: .infinity)
            .background((on ? cs.accent : cs.highest.alpha(head ? 0.75 : 1)).color, in: RoundedRectangle(cornerRadius: 22))
        }.buttonStyle(.plain).disabled(head)
      }
    }
  }

  // MARK: 書單

  @ViewBuilder private var shelf: some View {
    if let error, books.isEmpty {
      EmptyHint(icon: "cloud_off", title: "載入失敗", message: error) {
        Button(tr("重試")) { Task { if let s = selected { await pick(s) } else { await loadKinds(refresh: false) } } }.buttonStyle(FilledStyle(kind: .outline))
      }.padding(.top, 60)
    } else if books.isEmpty {
      if loadingBooks || loadingKinds { Busy().padding(.top, 100) } else {
        EmptyHint(icon: "inbox_outlined", title: selected == nil ? "選一個分類開始" : "這個分類沒有內容", message: selected == nil && !kinds.isEmpty ? "有些書源要先登入或設定才有書單。" : nil).padding(.top, 60)
      }
    } else {
      if let selected { Text(selected.title).fs(16, .bold).frame(maxWidth: .infinity, alignment: .leading).padding(EdgeInsets(top: 12, leading: 20, bottom: 4, trailing: 20)) }
      if Prefs.shared.string("exploreLayout") == "list" {
        ForEach(books) { b in BookCard(book: b).padding(EdgeInsets(top: 8, leading: 16, bottom: 2, trailing: 16)).onAppear { near(b) } }
      } else {
        BookTiles(books: books, near: near)
      }
      if !ended { Spinner(size: 24, width: 2).padding(24) }
    }
  }
  private func near(_ b: Book) { if let i = books.lastIndex(where: { $0.id == b.id }), i >= books.count - 9 { Task { await more() } } }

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
      open = true
    }
    info = (KvStore.shared.get("exploreInfo_\(s.url)").flatMap { JSON.parse($0) as? [String: Any] })?.mapValues { JSON.text($0) } ?? [:]
    do {
      let t0 = Date()
      let k = try await WebBook(s, on: .explore).exploreKinds(refresh: refresh)
      if source?.url != s.url { return }
      Perf.add("發現分類", t0)
      kinds = k
      for x in k where (x.type == "select" || x.type == "text") && info[x.title] == nil { info[x.title] = x.defaultValue }
      loadingKinds = false
      let links = k.filter(isCategory)
      if let f = links.first(where: { $0.title == old }) ?? links.first { await pick(f) } else { books = [] }
    } catch is CancellationError {} catch { self.error = error.localizedDescription }
    loadingKinds = false
  }

  private func run(_ action: String) {
    guard let s = source, !action.trimmed.isEmpty else { return }
    KvStore.shared.put("exploreInfo_\(s.url)", JSON.string(info))
    let i = info
    Task { do { try await WebBook(s, on: .explore).action(action, info: i) } catch { app.show("執行失敗：\(error.localizedDescription)") } }
  }

  private func pick(_ k: ExploreKind) async {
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
      ended = fresh.isEmpty || !k.url.contains("page")
    } catch {
      if selected?.id == k.id {
        self.error = error.localizedDescription
        ended = true
      }
    }
  }
}

/// 分類排版：指定欄數的平分整行，其餘依文字寬度接著排
struct FlowKinds: Layout {
  struct Columns: LayoutValueKey { static let defaultValue = 0 }
  let gap: CGFloat
  func sizeThatFits(proposal p: ProposedViewSize, subviews s: Subviews, cache: inout ()) -> CGSize {
    let w = p.width ?? 320
    return CGSize(width: w, height: place(w, s).map(\.maxY).max() ?? 0)
  }
  func placeSubviews(in b: CGRect, proposal p: ProposedViewSize, subviews s: Subviews, cache: inout ()) {
    for (v, r) in zip(s, place(b.width, s)) { v.place(at: CGPoint(x: b.minX + r.minX, y: b.minY + r.minY), proposal: ProposedViewSize(r.size)) }
  }
  private func place(_ full: CGFloat, _ s: Subviews) -> [CGRect] {
    var x: CGFloat = 0, y: CGFloat = 0, h: CGFloat = 0
    return s.map { v in
      // 書源指定的欄數是上限。含圖示的分類名稱若放不下，改用較寬的欄位。
      let ideal = min(ceil(v.sizeThatFits(.unspecified).width), full)
      var n = v[Columns.self]
      while n > 1, ideal * CGFloat(n) + gap * CGFloat(n - 1) > full { n -= 1 }
      let w = n == 0 ? ideal : ((full - gap * CGFloat(n - 1)) / CGFloat(n)).rounded(.down)
      let z = CGSize(width: w, height: v.sizeThatFits(ProposedViewSize(width: w, height: nil)).height)
      if x > 0, x + w > full + 0.5 {
        x = 0
        y += h + gap
        h = 0
      }
      defer {
        x += w + gap
        h = max(h, z.height)
      }
      return CGRect(origin: CGPoint(x: x, y: y), size: z)
    }
  }
}

/// 書封格狀清單
struct BookTiles: View {
  @Environment(\.cs) private var cs
  let books: [Book]
  var near: (Book) -> Void = { _ in }
  var body: some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 92, maximum: 116), spacing: 14, alignment: .top)], spacing: 18) {
      ForEach(books) { b in
        Button { Nav.push { DetailView(book: b) } } label: { BookTile(book: b) }.buttonStyle(.plain).onAppear { near(b) }
      }
    }.padding(EdgeInsets(top: 8, leading: 20, bottom: 24, trailing: 20))
  }
}
struct BookTile: View {
  @Environment(\.cs) private var cs
  let book: Book
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      FitCover(book: book)
      Text(book.name).fs(13, .semibold).lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading).padding(.top, 8)
      if !book.author.isEmpty { Text(book.author).fs(11).fg(cs.soft).lineLimit(1).padding(.top, 2) }
    }.contentShape(Rectangle())
  }
}
/// 清單卡片
struct BookCard: View {
  @Environment(\.cs) private var cs
  let book: Book
  var body: some View {
    let k = book.kind.splitting("[,，\\s]+").filter { !$0.isEmpty }.prefix(3)
    Button { Nav.push { DetailView(book: book) } } label: {
      HStack(alignment: .top, spacing: 14) {
        BookCover(book: book, width: 70)
        VStack(alignment: .leading, spacing: 0) {
          Text(book.name).fs(16, .bold).lineLimit(1)
          Text(book.author).fs(12.5, .semibold).fg(cs.accent).lineLimit(1).padding(.top, 3)
          if !k.isEmpty { Wrap(spacing: 4, run: 4) { ForEach(Array(k.enumerated()), id: \.offset) { Tag($1) } }.padding(.top, 6) }
          if !book.intro.isEmpty { Text(book.intro.replacing("\\s+") { _ in " " }).fs(12.5).fg(cs.soft).lineSpacing(3).lineLimit(2).multilineTextAlignment(.leading).padding(.top, 6) }
        }.frame(maxWidth: .infinity, alignment: .leading)
      }.padding(12).background(cs.card.color, in: RoundedRectangle(cornerRadius: 20))
    }.buttonStyle(.plain)
  }
}

/// 挑書源：可打字、可依類型篩選
struct SourcePicker: View {
  @Environment(\.cs) private var cs
  let sources: [BookSource], aidoku: [AidokuSource], current: String
  let pick: (String) -> Void
  @State private var q = ""
  /// -1 全部、0 小說、1 聽書、2 漫畫、4 影片；記住上次選的
  @State private var type = Int(KvStore.shared.get("explorePickType") ?? "") ?? -1

  @MainActor static func show(_ s: [BookSource], _ a: [AidokuSource], _ c: String, _ f: @escaping (String) -> Void) { Sheet.show(0.75) { SourcePicker(sources: s, aidoku: a, current: c, pick: f) } }

  private func hit(_ l: [String]) -> Bool { q.trimmed.isEmpty || l.contains { $0.localizedCaseInsensitiveContains(q.trimmed) } }
  var body: some View {
    let have = Set(sources.map { $0.type == 3 ? 0 : $0.type } + aidoku.map { $0.novel ? 0 : 2 }), t = have.contains(type) ? type : -1
    let s = sources.filter { (t < 0 || ($0.type == 3 ? 0 : $0.type) == t) && hit([$0.name, $0.group, $0.url]) }
    let a = aidoku.filter { (t < 0 || ($0.novel ? 0 : 2) == t) && hit([$0.name, $0.id]) }
    VStack(spacing: 8) {
      InputBox(icon: "search") { TextField(tr("搜尋 \(sources.count + aidoku.count) 個書源"), text: $q).autocorrectionDisabled() }.padding(.horizontal, 16)
      if have.count > 1 {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 8) {
            ForEach([(-1, "全部"), (0, "小說"), (1, "聽書"), (2, "漫畫"), (4, "影片")].filter { $0.0 < 0 || have.contains($0.0) }, id: \.0) { k, n in
              Chip(text: n, on: t == k) {
                type = k
                KvStore.shared.put("explorePickType", "\(k)")
              }
            }
          }.padding(.horizontal, 16).padding(.vertical, 1)
        }
      }
      if s.isEmpty, a.isEmpty { Text(tr("沒有符合的書源")).fg(cs.soft).padding(40) }
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(s) { x in RadioRow(title: x.name, on: x.url == current, subtitle: x.group) { Nav.close { pick(x.url) } } }
          ForEach(a) { x in RadioRow(title: x.name, on: x.origin == current, subtitle: ([x.novel ? "小說" : "漫畫"] + x.languages).joined(separator: " · ")) { Nav.close { pick(x.origin) } } }
        }
      }
    }
  }
}

// MARK: - 登入

@MainActor
func openLogin(_ s: BookSource) {
  if s.loginUi.trimmed.isEmpty, !s.loginUrl.contains("function login"), RulePiece.split(s.loginUrl) == nil {
    let u = URLText.absolute(s.url, AnalyzedURL.splitOptions(s.loginUrl)?.0 ?? s.loginUrl)
    Task { if await BrowserRequest.login(u, "登入：\(s.name)", []) != nil { AppState.shared.show("已保存 Cookie") } }
  } else { Nav.push { LoginView(source: s) } }
}

/// 依書源的 loginUi 產生表單
struct LoginView: View {
  @Environment(\.cs) private var cs
  @EnvironmentObject var app: AppState
  let source: BookSource
  @State private var form: [String: String] = [:]
  @State private var busy = false
  @State private var note = false

  struct Field: Identifiable {
    let id: Int
    let name: String, type: String, action: String, basis: Double
    var button: Bool { type == "button" }
    var separator: Bool { button && action.isEmpty }
    var primary: Bool { button && name.matches("登[录錄入]|login", .caseInsensitive) && !name.contains("退") }
  }
  private let fields: [Field]

  init(source: BookSource) {
    self.source = source
    let l = (JSON.lenient(source.loginUi) as? [Any])?.compactMap { $0 as? [String: Any] }.enumerated().map { i, m in
      Field(id: i, name: JSON.text(m["name"]).trimmed, type: JSON.text(m["type"]), action: JSON.text(m["action"]).trimmed, basis: ((m["style"] as? [String: Any])?["layout_flexBasisPercent"] as? NSNumber)?.doubleValue ?? 0)
    }.filter { !$0.name.isEmpty }
    fields = l ?? [Field(id: 0, name: "帳號", type: "text", action: "", basis: 1), Field(id: 1, name: "密碼", type: "password", action: "", basis: 1)]
  }
  private var script: String { RulePiece.split(source.loginUrl).map { $0.filter(\.isJs).map(\.text).joined(separator: "\n") } ?? source.loginUrl }

  var body: some View {
    let comment = source.str("bookSourceComment").trimmed
    Page(source.name) {
      ListPage {
        VStack(spacing: 12) {
          if busy { ProgressView().progressViewStyle(.linear) }
          if !comment.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
              HStack(spacing: 8) {
                Icon("info_outline", 18).fg(cs.accent)
                Text(tr("書源說明")).fs(14, .bold)
                Spacer()
                Icon(note ? "expand_less" : "expand_more", 20)
              }.contentShape(Rectangle()).onTapGesture { note.toggle() }
              if note { Text(comment).fs(12).fg(cs.soft).lineSpacing(5).textSelection(.enabled) }
            }.padding(14).background(cs.card.color, in: RoundedRectangle(cornerRadius: 20))
          }
          FlowKinds(gap: 10) {
            ForEach(fields) { f in cell(f).layoutValue(key: FlowKinds.Columns.self, value: f.separator || !f.button ? 1 : min(max(Int(1 / (f.basis <= 0 ? 0.5 : f.basis)), 1), 4)) }
          }
          if !fields.contains(where: \.primary), script.contains("login") {
            Button(tr("登入")) { run("if (typeof login === 'function') { login.apply(this); } else { throw new Error('書源沒有定義 login()'); }") }.buttonStyle(FilledStyle(height: 50, wide: true)).padding(.top, 8)
          }
          Text(tr("帳號只存在這台裝置。")).fs(12).fg(cs.soft.alpha(0.6)).padding(.top, 8)
        }.padding(.horizontal, 16).padding(.top, 8)
      }.disabled(busy)
    }.onAppear { form = saved() }
  }

  @ViewBuilder private func cell(_ f: Field) -> some View {
    if f.separator {
      HStack(spacing: 10) {
        Line()
        Text(f.name.removing("^[=\\-\\s]+|[=\\-\\s]+$")).fs(12).fg(cs.soft).fixedSize()
        Line()
      }.padding(.top, 14)
    } else if f.button {
      Button(f.name) { if f.action.hasPrefix("http") { Task { _ = await BrowserRequest.login(f.action, f.name, []) } } else { run(f.action) } }.buttonStyle(FilledStyle(kind: f.primary ? .primary : .neutral, wide: true))
    } else {
      let b = Binding(get: { form[f.name] ?? "" }, set: { form[f.name] = $0 })
      Labeled(f.name) { if f.type == "password" { SecureField("", text: b) } else { TextField("", text: b).textInputAutocapitalization(.never).autocorrectionDisabled() } }
    }
  }

  private func saved() -> [String: String] { (KvStore.shared.get("loginInfo_\(source.url)").flatMap { JSON.parse($0) as? [String: Any] })?.mapValues { JSON.text($0) } ?? [:] }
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
