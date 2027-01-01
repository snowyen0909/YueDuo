import Photos
import SwiftUI
import WebKit

/// 匯入番茄小說書架：在官網登入 → 列出書 → 到自己的書源找同一本。
/// 資料由網頁自己去拿，App 不讀密碼，也不存 Cookie。
@MainActor
final class FanqieModel: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
  enum Phase { case web, loading, list, running, done }
  enum Status: Equatable {
    case waiting, finding, missing
    case added(Book, sure: Bool, note: String)
  }
  /// 測試時換成假網站
  static var site = Fanqie.site
  static weak var last: FanqieModel?

  let web = WKWebView()
  @Published var phase = Phase.web
  @Published var note = ""
  @Published var books: [FanqieBook] = []
  @Published var picked: Set<String> = []
  @Published var status: [String: Status] = [:]
  @Published var use: Set<String> = []
  /// 匯入後放哪：照番茄的資料夾、全部放一個、不放
  enum Folder: Int, CaseIterable { case same, one, none }
  @Published var folder = Folder.none
  /// 番茄那邊的資料夾，照書架上出現的順序
  var groups: [String] { books.reduce(into: [String]()) { l, b in if b.onShelf, !b.group.isEmpty, !l.contains(b.group) { l.append(b.group) } } }
  /// 只要哪幾個資料夾；空的是全部。「」是沒放資料夾的
  @Published private(set) var chosen: Set<String> = []
  /// 登入頁的 QR 碼出來了
  @Published var qr = false
  /// 登入成功後回過書架頁的那次登入
  private var sent = ""
  private var tried = "", job: Task<Void, Never>?, watch: Task<Void, Never>?, added: Set<String> = []

  func open() {
    if watch != nil { return }
    Self.last = self
    web.navigationDelegate = self
    web.uiDelegate = self
    // 手機版網頁只會叫人下載 App，沒有登入
    web.customUserAgent = desktopUA
    web.configuration.userContentController.addUserScript(WKUserScript(source: Fanqie.loginJS, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    let l = sources
    for t in 0...2 { use.formUnion(l.filter { $0.type == t }.prefix(4).map(\.url)) }
    watch = Task { [weak self] in
      // 登入過就直接去書架
      let c = await self?.session() ?? ""
      self?.sent = c
      self?.go(c.isEmpty ? Fanqie.loginPath : "/bookshelf")
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        guard let self, !Task.isCancelled else { return }
        if self.phase != .web || self.web.isLoading { continue }
        let has = !(await self.qrData()).isEmpty
        if has != self.qr { self.qr = has }
        let c = await self.session()
        if c.isEmpty || c == self.tried { continue }
        // 登入好了，先回書架頁再讀
        if c != self.sent {
          self.sent = c
          self.go("/bookshelf")
          continue
        }
        self.tried = c
        await self.read(auto: true)
      }
    }
  }
  private func go(_ path: String) {
    qr = false
    if let u = URL(string: Self.site + path) { web.load(URLRequest(url: u)) }
  }
  /// 只看登入了沒
  private func session() async -> String {
    let host = URL(string: Self.site)?.host ?? "", all = await web.configuration.websiteDataStore.httpCookieStore.allCookies()
    return all.first { $0.name == "sessionid" && !$0.value.isEmpty && $0.domain.hasSuffix(host) }?.value ?? ""
  }
  private func qrData() async -> String { (try? await web.evaluateJavaScript(Fanqie.qrJS)) as? String ?? "" }
  /// 放大並留白邊，從相簿掃才認得出來
  func qrImage() async -> Data? {
    guard let d = (await qrData()).split(separator: ",").last.flatMap({ Data(base64Encoded: String($0)) }), let i = UIImage(data: d)?.cgImage else { return nil }
    let n = 1024.0, edge = 96.0, f = UIGraphicsImageRendererFormat()
    f.scale = 1
    f.opaque = true
    let all = CGRect(x: 0, y: 0, width: n + edge * 2, height: n + edge * 2)
    return UIGraphicsImageRenderer(bounds: all, format: f).pngData { c in
      UIColor.white.setFill()
      c.fill(all)
      c.cgContext.interpolationQuality = .none
      UIImage(cgImage: i).draw(in: all.insetBy(dx: edge, dy: edge))
    }
  }
  @discardableResult func saveQR() async -> Bool {
    guard let d = await qrImage() else {
      AppState.shared.show("QR 碼還沒出現")
      return false
    }
    do {
      let ok = try await Self.keep(d)
      AppState.shared.show(ok ? "已存到相簿，用番茄小說從相簿掃描" : "請到系統設定允許「閱多」加入照片")
      return ok
    } catch {
      AppState.shared.show(error.localizedDescription)
      return false
    }
  }
  private nonisolated static func keep(_ d: Data) async throws -> Bool {
    let s = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
    guard s == .authorized || s == .limited else { return false }
    try await PHPhotoLibrary.shared().performChanges { @Sendable in PHAssetCreationRequest.forAsset().addResource(with: .photo, data: d, options: nil) }
    return true
  }
  deinit { watch?.cancel() }

  private func call(_ path: String, _ body: String? = nil) async throws -> String {
    guard let h = web.url?.host, let site = URL(string: Self.site)?.host, h == site || h.hasSuffix("." + site) else { throw AppError("請先回到番茄小說的網頁") }
    let js = """
      const o = { credentials: 'same-origin' };
      if (window.AbortSignal && AbortSignal.timeout) o.signal = AbortSignal.timeout(25000);
      if (body) { o.method = 'POST'; o.headers = { 'Content-Type': 'application/json' }; o.body = body; }
      return await (await fetch(url, o)).text();
      """
    // 和網頁自己的腳本分開，不會互相影響
    let v = try await web.callAsyncJavaScript(js, arguments: ["url": path, "body": body ?? ""], in: nil, contentWorld: .defaultClient)
    return v as? String ?? ""
  }

  func read(auto: Bool = false) async {
    if phase == .loading { return }
    phase = .loading
    note = tr("讀取書架")
    do {
      let shelf = try Fanqie.shelf(try await call(Fanqie.shelfPath))
      // 這兩項拿不到還是可以匯入書
      var progress: [String: Fanqie.Progress] = [:], old: [Fanqie.Item] = []
      do { progress = try Fanqie.progress(try await call(Fanqie.progressPath)) } catch { Log.add("番茄進度：\(error.localizedDescription)") }
      var from: Int? = 0, pages = 0
      while let f = from, pages < 4 {
        note = tr("讀取閱讀紀錄")
        pages += 1
        do {
          let (l, n) = try Fanqie.history(try await call(Fanqie.historyPath(f)), from: f)
          old += l
          from = n
        } catch {
          Log.add("番茄閱讀紀錄：\(error.localizedDescription)")
          from = nil
        }
      }
      let on = Set(shelf.map(\.id)), all = shelf + old.filter { !on.contains($0.id) }
      var details: [String: [String: Any]] = [:], failed: Error?
      let asks = Fanqie.ask(all, progress)
      for (i, a) in asks.enumerated() {
        note = tr("讀取書名與進度") + " \(i + 1)/\(asks.count)"
        do { details.merge(try Fanqie.details(try await call(Fanqie.detailPath, a))) { $1 } } catch { failed = error }
      }
      if details.isEmpty, let failed { throw failed }
      let l = Fanqie.merge(shelf: shelf, history: old, progress: progress, details: details)
      if l.isEmpty { throw AppError("番茄書架和閱讀紀錄都是空的") }
      Log.add("番茄：書架 \(shelf.count)、紀錄 \(old.count)、進度 \(progress.count)、詳情 \(details.count)")
      books = l
      folder = groups.isEmpty ? .none : .same
      Log.add("番茄資料夾：\(groups.count) 個")
      choose([])
      phase = .list
    } catch {
      phase = .web
      if error is Fanqie.NeedLogin, web.url?.path != Fanqie.loginPath { go(Fanqie.loginPath) }
      if !(auto && error is Fanqie.NeedLogin) { AppState.shared.show(error.localizedDescription) }
    }
  }
  /// 換資料夾時重新勾選：只勾選中的資料夾裡、自己書架上還沒有的
  func choose(_ l: Set<String>) {
    chosen = l
    let shelf = books.filter(\.onShelf), new = Set(shelf.filter { inside($0) && mine($0) == nil }.map(\.id))
    picked = picked.subtracting(shelf.map(\.id)).union(new)
  }
  func inside(_ b: FanqieBook) -> Bool { chosen.isEmpty || chosen.contains(b.group) }
  func logout() async {
    let store = web.configuration.websiteDataStore, host = URL(string: Self.site)?.host ?? "", types = WKWebsiteDataStore.allWebsiteDataTypes()
    await store.removeData(ofTypes: types, for: await store.dataRecords(ofTypes: types).filter { host.hasSuffix($0.displayName) })
    tried = ""
    sent = ""
    books = []
    picked = []
    status = [:]
    phase = .web
    go(Fanqie.loginPath)
  }

  // MARK: 配對

  var sources: [BookSource] {
    let app = AppState.shared
    let l = app.sources.filter { $0.enabled && !$0.searchUrl.isEmpty && $0.type <= 2 } + app.aidoku.filter(\.enabled).map(Discover.wrap)
    return Fanqie.order(l, used: Dictionary(app.books.map { ($0.origin, 1) }, uniquingKeysWith: +))
  }
  /// 已經在自己書架上的那本
  func mine(_ f: FanqieBook) -> Book? {
    let q = f.book
    return AppState.shared.books.first { !added.contains($0.id) && $0.shelfKind == q.shelfKind && ChangeSource.score(q, $0) == 2 }
  }

  func start() {
    let l = books.filter { picked.contains($0.id) }
    if l.isEmpty { return }
    if use.isEmpty { return AppState.shared.show("先選要用哪些書源") }
    phase = .running
    for b in l { status[b.id] = .waiting }
    UIApplication.shared.isIdleTimerDisabled = true
    let src = sources.filter { use.contains($0.url) }
    job = Task {
      await withTaskGroup(of: Void.self) { g in
        var rest = l.makeIterator()
        func next() { if !Task.isCancelled, let b = rest.next() { g.addTask { await self.one(b, src) } } }
        for _ in 0..<3 { next() }
        for await _ in g { next() }
      }
      finish()
    }
  }
  func stop() {
    if phase != .running { return }
    job?.cancel()
    finish()
  }
  private func finish() {
    if phase != .running { return }
    UIApplication.shared.isIdleTimerDisabled = false
    for (k, v) in status where v == .waiting || v == .finding { status[k] = nil }
    phase = .done
    AppState.shared.show("番茄書架匯入完成")
  }

  private func one(_ f: FanqieBook, _ src: [BookSource]) async {
    status[f.id] = .finding
    let q = f.book
    if let own = mine(f) { return await update(own, f) }
    var spare: Book?
    for (i, s) in src.enumerated() where s.type == f.type {
      if Task.isCancelled { return }
      let l = (try? await Discover.limited(15) { try await Discover.search(s, q.name, i) }) ?? []
      // 番茄不一定給作者；有給的話比過作者的優先
      guard let c = l.first(where: { ChangeSource.score(q, $0) == 2 }) else { continue }
      if !f.known { return put(plain(c, f), f, sure: true, note: f.readAt > 0 ? "番茄沒給進度" : "") }
      if await attach(c, f) { return }
      spare = spare ?? c
    }
    if Task.isCancelled { return }
    if let spare { put(plain(spare, f), f, sure: false, note: "目錄抓不到，進度沒帶過來") } else { status[f.id] = .missing }
  }
  private func plain(_ c: Book, _ f: FanqieBook) -> Book {
    var b = c
    b.lastReadTime = f.readAt
    if b.kind.isEmpty { b.kind = f.kind }
    if b.intro.isEmpty { b.intro = f.intro }
    return b
  }
  private func attach(_ c: Book, _ f: FanqieBook) async -> Bool {
    let src = AppState.shared.source(c.origin), q = f.book
    guard let (n, toc) = try? await Discover.limited(40, { try await AidokuRuntime.$quiet.withValue(true) { try await ChangeSource.move(q, to: c, src) } }), toc.indices.contains(n.durChapterIndex) else { return false }
    if Task.isCancelled { return true }
    var b = n
    b.durChapterTitle = toc[b.durChapterIndex].title
    put(b, f, sure: Fanqie.sure(f, b.durChapterTitle, total: toc.count), note: "")
    return true
  }
  private func put(_ b: Book, _ f: FanqieBook, sure: Bool, note: String) {
    var b = b
    b.group = folder == .same ? f.group : folder == .one ? "番茄小說" : ""
    AppState.shared.importBook(b, among: added)
    added.insert(b.id)
    status[f.id] = .added(b, sure: sure, note: note)
  }
  /// 已經有這本：番茄讀得比較前面才更新
  private func update(_ own: Book, _ f: FanqieBook) async {
    if own.isLocal || !f.known { return status[f.id] = .added(own, sure: true, note: "本來就在書架上") }
    let src = AppState.shared.source(own.origin)
    guard let (n, raw) = try? await Discover.limited(40, { try await AidokuRuntime.$quiet.withValue(true) { try await BookLoader.update(own, src, on: .reader) } }), !raw.isEmpty, !Task.isCancelled else {
      if !Task.isCancelled { status[f.id] = .added(own, sure: false, note: "目錄抓不到，進度沒更新") }
      return
    }
    let toc = ChapterPatches.toc(n, raw), at = ChangeSource.match(f.chapterTitle, f.book.durChapterIndex, toc)
    let t = toc[at].title, sure = Fanqie.sure(f, t, total: toc.count)
    if !sure || at <= own.durChapterIndex { return status[f.id] = .added(own, sure: true, note: "本來就在書架上") }
    var b = own
    (b.durChapterIndex, b.durChapterTitle, b.durChapterPos, b.totalChapters) = (at, t, 0, toc.count)
    b.lastReadTime = max(own.lastReadTime, f.readAt)
    AppState.shared.updateBook(b)
    status[f.id] = .added(b, sure: true, note: "進度已更新")
  }
  /// 自動找不到的，自己從換源清單挑
  func manual(_ f: FanqieBook) {
    ChangeSourceView.show(f.book) { c in
      self.status[f.id] = .finding
      Task {
        if f.known, await self.attach(c, f) { return }
        self.put(self.plain(c, f), f, sure: !f.known, note: f.known ? "目錄抓不到，進度沒帶過來" : "")
      }
    }
  }

  /// 登入用的新視窗直接在同一頁開
  func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures f: WKWindowFeatures) -> WKWebView? {
    if a.targetFrame == nil { w.load(a.request) }
    return nil
  }
  func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler d: @escaping (WKNavigationActionPolicy) -> Void) {
    d(["http", "https", "about", "data", "blob"].contains(a.request.url?.scheme ?? "") ? .allow : .cancel)
  }
}

struct FanqieView: View {
  @Environment(\.cs) private var cs
  @EnvironmentObject private var app: AppState
  @StateObject private var m = FanqieModel()
  @State private var history = false

  private func pickFolderMode() {
    let l = FanqieModel.Folder.allCases.filter { $0 != .same || !m.groups.isEmpty }, now = m.folder
    Sheet.pick(l.map { ($0 == now ? "radio_button_checked" : "radio_button_unchecked", Self.folders[$0.rawValue]) }) { m.folder = l[$0] }
  }
  private func pickFolders() { Sheet.show(0.7) { FanqieFolders(m: m) } }
  private static let folders = ["照番茄的資料夾", "都放「番茄小說」", "不放資料夾"]
  private var shown: [FanqieBook] {
    if m.phase == .running || m.phase == .done { return m.books.filter { m.status[$0.id] != nil } }
    return m.books.filter { $0.onShelf != history && (history || m.inside($0)) }
  }
  var body: some View {
    Page("匯入番茄書架", actions: {
      if m.phase == .web { Button(tr("讀取書架")) { Task { await m.read() } }.buttonStyle(FilledStyle(height: 38)).padding(.trailing, 6) }
      if m.phase == .list || m.phase == .done { Button(tr("登出番茄")) { Task { await m.logout() } }.buttonStyle(FilledStyle(kind: .text, height: 38)) }
    }) {
      ZStack {
        VStack(spacing: 0) {
          HStack(spacing: 10) {
            Text(tr("用番茄小說掃描登入，之後會自動讀取。登入資訊只留在這個網頁裡。")).fs(12.5).fg(cs.soft).frame(maxWidth: .infinity, alignment: .leading)
            if m.qr { Button(tr("存 QR 碼")) { Task { await m.saveQR() } }.buttonStyle(FilledStyle(kind: .neutral, height: 36)) }
          }.padding(.horizontal, 20).padding(.vertical, 8)
          WebContainer(web: m.web).ignoresSafeArea(edges: .bottom)
        }.opacity(m.phase == .web ? 1 : 0).allowsHitTesting(m.phase == .web)
        if m.phase == .loading {
          VStack(spacing: 14) {
            Spinner()
            Text(m.note).fs(14).fg(cs.soft)
          }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if m.phase != .web { list }
      }
    }
    // 離開這頁也會把剩下的配對完
    .onAppear { m.open() }
    .onChange(of: m.phase) { p in if p == .list, !m.groups.isEmpty { pickFolders() } }
  }

  private var list: some View {
    let l = shown, picking = m.phase == .list
    return VStack(spacing: 0) {
      if picking {
        VStack(alignment: .leading, spacing: 10) {
          HStack(spacing: 8) {
            Chip(text: "書架 \(m.books.filter(\.onShelf).count)", on: !history) { history = false }
            Chip(text: "只看過 \(m.books.filter { !$0.onShelf }.count)", on: history) { history = true }
            Spacer()
            let ids = Set(l.map(\.id)), all = !ids.isEmpty && ids.isSubset(of: m.picked)
            Button(tr(all ? "取消全選" : "全選")) { if all { m.picked.subtract(ids) } else { m.picked.formUnion(ids) } }.buttonStyle(FilledStyle(kind: .text, height: 34))
          }
          ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 8) {
            if !history, !m.groups.isEmpty { Button { pickFolders() } label: { IconLabel("checklist", m.chosen.isEmpty ? tr("全部資料夾") : m.chosen.count == 1 ? filled(m.chosen.first) ?? tr("未分類") : "\(m.chosen.count)" + tr(" 個資料夾")) }.buttonStyle(FilledStyle(kind: .neutral, height: 36)) }
            Button { Sheet.show(0.7) { FanqieSources(m: m) } } label: { IconLabel("source_outlined", tr("用 ") + "\(m.use.count)" + tr(" 個書源配對")) }.buttonStyle(FilledStyle(kind: .neutral, height: 36))
            Button { pickFolderMode() } label: {
              IconLabel("folder_outlined", Self.folders[m.folder.rawValue])
            }.buttonStyle(FilledStyle(kind: .neutral, height: 36))
          } }
        }.padding(EdgeInsets(top: 8, leading: 20, bottom: 10, trailing: 12))
      } else {
        let done = l.filter { if case .added = m.status[$0.id] { return true } else { return m.status[$0.id] == .missing } }.count, bad = l.filter { m.status[$0.id] == .missing }.count
        VStack(alignment: .leading, spacing: 8) {
          Text(m.phase == .running ? tr("配對中") + " \(done)/\(l.count)" : tr("匯入 ") + "\(done - bad)" + tr(" 本") + (bad > 0 ? tr("，找不到 ") + "\(bad)" + tr(" 本") : "")).fs(15, .bold)
          ThinProgress(value: Double(done) / Double(max(l.count, 1)), height: 3)
        }.padding(EdgeInsets(top: 8, leading: 20, bottom: 12, trailing: 20))
      }
      Line()
      ScrollView { LazyVStack(spacing: 0) { ForEach(l) { b in row(b, picking); Line(indent: 74) } }.padding(.bottom, 20) }
      if m.phase != .done {
        Group {
          if picking { Button(tr("匯入 ") + "\(m.picked.count)" + tr(" 本")) { m.start() }.buttonStyle(FilledStyle(wide: true)).disabled(m.picked.isEmpty) } else { Button(tr("停止")) { m.stop() }.buttonStyle(FilledStyle(kind: .outline, wide: true)) }
        }.padding(.horizontal, 20).padding(.vertical, 10)
      }
    }.background(cs.bg.color)
  }

  private func row(_ b: FanqieBook, _ picking: Bool) -> some View {
    let st = m.status[b.id]
    return Button { tap(b, picking) } label: {
      HStack(spacing: 12) {
        BookCover(book: cover(b), width: 42, radius: 4)
        VStack(alignment: .leading, spacing: 3) {
          Text(b.name).fs(15, .semibold).lineLimit(1)
          Text(line(b, picking, st)).fs(12).fg(warn(st) ? cs.accent : cs.soft).lineLimit(1)
        }.frame(maxWidth: .infinity, alignment: .leading)
        if picking {
          if m.mine(b) != nil { Tag("已在書架") }
          Icon(m.picked.contains(b.id) ? "check_circle" : "radio_button_unchecked", 22).fg(m.picked.contains(b.id) ? cs.accent : cs.soft)
        } else {
          switch st {
          case .finding: Spinner(size: 18, width: 2)
          case .missing: Text(tr("手動找")).fs(13, .bold).fg(cs.accent)
          case .added: Icon("chevron_right", 20).fg(cs.soft)
          default: EmptyView()
          }
        }
      }.padding(.horizontal, 20).padding(.vertical, 9).contentShape(Rectangle())
    }.buttonStyle(Press())
  }
  private func cover(_ f: FanqieBook) -> Book {
    var b = f.book
    (b.origin, b.bookUrl, b.coverUrl) = ("fanqie", f.id, f.cover)
    return b
  }
  private func warn(_ s: FanqieModel.Status?) -> Bool {
    if case .added(_, let sure, _) = s { return !sure }
    return s == .missing
  }
  private func line(_ b: FanqieBook, _ picking: Bool, _ s: FanqieModel.Status?) -> String {
    if picking {
      if b.known { return (b.chapterTitle.isEmpty ? "第 \(b.chapter) 章" : b.chapterTitle) + (b.total > 0 && b.chapter > 0 ? " · \(b.chapter)/\(b.total)" : "") }
      return tr(b.readAt > 0 ? "番茄沒給進度" : "還沒開始讀")
    }
    switch s {
    case .added(let k, let sure, let note):
      let at = k.durChapterTitle.isEmpty ? "" : k.durChapterTitle
      return [k.originName, note.isEmpty ? (sure || at.isEmpty ? at : tr("進度請確認：") + at) : tr(note)].filter { !$0.isEmpty }.joined(separator: " · ")
    case .missing: return tr("選的書源裡沒有這本")
    case .finding: return tr("尋找中")
    default: return tr("等待中")
    }
  }
  private func tap(_ b: FanqieBook, _ picking: Bool) {
    if picking {
      if m.picked.remove(b.id) == nil { m.picked.insert(b.id) }
      return
    }
    switch m.status[b.id] {
    case .added(let k, _, _): Nav.push { DetailView(book: k) }
    case .missing: m.manual(b)
    default: break
    }
  }
}

/// 選番茄的哪幾個資料夾要匯入
private struct FanqieFolders: View {
  @Environment(\.cs) private var cs
  @ObservedObject var m: FanqieModel
  private func row(_ t: String, _ n: Int, _ on: Bool, _ f: @escaping () -> Void) -> some View {
    ListRow(icon: on ? "check_box_rounded" : "check_box_outline_blank_rounded", iconColor: on ? cs.accent : nil, title: t, trailing: { Text("\(n)").fs(13).fg(cs.soft) }, tap: f)
  }
  private func flip(_ g: String) {
    var l = m.chosen
    if l.remove(g) == nil { l.insert(g) }
    m.choose(l)
  }
  var body: some View {
    let shelf = m.books.filter(\.onShelf), rest = shelf.filter(\.group.isEmpty).count
    return VStack(alignment: .leading, spacing: 0) {
      Text(tr("要匯入哪些資料夾")).fs(18, .heavy).padding(EdgeInsets(top: 0, leading: 20, bottom: 10, trailing: 20))
      Line()
      ScrollView {
        LazyVStack(spacing: 0) {
          row(tr("全部"), shelf.count, m.chosen.isEmpty) { m.choose([]) }
          ForEach(m.groups, id: \.self) { g in row(g, shelf.filter { $0.group == g }.count, m.chosen.contains(g)) { flip(g) } }
          if rest > 0 { row(tr("未分類"), rest, m.chosen.contains("")) { flip("") } }
        }
      }
      Button(tr("選好了")) { Nav.close() }.buttonStyle(FilledStyle(wide: true)).padding(.horizontal, 20).padding(.vertical, 10)
    }
  }
}

/// 選要拿哪些書源來配對，由上往下找
private struct FanqieSources: View {
  @Environment(\.cs) private var cs
  @ObservedObject var m: FanqieModel
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(tr("配對書源")).fs(18, .heavy).padding(.horizontal, 20)
      Text(tr("由上往下找，找到就停。選越多越慢。")).fs(12.5).fg(cs.soft).padding(EdgeInsets(top: 4, leading: 20, bottom: 10, trailing: 20))
      Line()
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(m.sources, id: \.url) { s in
            let on = m.use.contains(s.url)
            ListRow(icon: on ? "check_box_rounded" : "check_box_outline_blank_rounded", iconColor: on ? cs.accent : nil, title: s.name, subtitle: ["小說", "有聲", "漫畫"][min(max(s.type, 0), 2)], trailing: { EmptyView() }) {
              if on { m.use.remove(s.url) } else { m.use.insert(s.url) }
            }
          }
        }
      }
    }
  }
}
