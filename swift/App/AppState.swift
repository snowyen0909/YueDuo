import SwiftUI
import UIKit
import WebKit

@MainActor
final class AppState: ObservableObject {
  static let shared = AppState()

  @Published var sources: [BookSource] = []
  @Published var books: [Book] = []
  @Published var aidoku: [AidokuSource] = Aidoku.installed
  @Published var tab = 0
  @Published var exploreRefresh = 0
  /// 檢查更新後多了幾章
  @Published var newChapters: [String: Int] = [:]
  @Published var checking = false
  private var syncTask: Task<Void, Never>?
  private var backupTask: Task<Void, Never>?
  /// 在閱讀頁自己移出書架的，退出時不再問
  var removedInReader: Set<String> = []

  private let shelfIds = Locked<Set<String>>([])

  private init() {
    if let t = try? String(contentsOf: Self.sourcesURL, encoding: .utf8) { sources = BookSource.parseList(t) }
    if let d = try? Data(contentsOf: Self.booksURL), let l = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] { books = l.map(Book.init) }
    shelfIds.with { $0 = Set(books.map(\.bookUrl)) }

    let poke: () -> Void = { DispatchQueue.main.async { AppState.shared.poke() } }
    Prefs.shared.onChange = {
      DispatchQueue.main.async {
        AppState.shared.poke()
        (UIApplication.shared.connectedScenes.first?.delegate as? SceneDelegate)?.applyTheme()
      }
    }
    ReadingStats.shared.onChange = poke
    Bookmarks.shared.onChange = poke
    Downloader.shared.onChange = poke
    WebData.onChange = poke
    LocalModels.connect()
    let ids = shelfIds
    host.toast = { m in Task { @MainActor in AppState.shared.show(m) } }
    host.refreshExplore = { _ in Task { @MainActor in AppState.shared.exploreRefresh += 1 } }
    host.searchBook = { k in
      Task { @MainActor in Nav.push { SearchView(initial: k) } }
    }
    host.inShelf = { u in ids.with { $0.contains(u) } }
    host.openBrowser = { u, t, h in Task { @MainActor in Overlay.present(BrowserView(request: BrowserRequest(url: u, title: t, html: h, done: nil))) } }
    host.browserAwait = { u, t, h in
      await withCheckedContinuation { c in
        Task { @MainActor in
          let r = BrowserRequest(url: u, title: t, html: h) { c.resume(returning: $0) }
          if !Overlay.present(BrowserView(request: r)) { r.finish(nil) }
        }
      }
    }
    host.verificationCode = { u in
      await withCheckedContinuation { c in
        Task { @MainActor in
          if !Overlay.present(CaptchaView(request: CaptchaRequest(image: u) { c.resume(returning: $0) })) { c.resume(returning: nil) }
        }
      }
    }
    host.solveChallenge = { u, ua in await ChallengeGate.solve(u, ua) }
    host.webView = { t, u, h, js, rx in await HiddenWebView.load(t, u, headers: h, js: js, sourceRegex: rx) }
    Task.detached(priority: .utility) {
      let n = Backup.installPendingAidoku()
      if n > 0 { await MainActor.run { AppState.shared.aidoku = Aidoku.installed } }
      Pictures.trim()
    }
    keepFolders()
    if let b = books.first, b.type == 0 { prepareSource(source(b.origin)) }
  }

  private static var sourcesURL: URL { Paths.root.appendingPathComponent("sources.json") }
  private static var booksURL: URL { Paths.root.appendingPathComponent("books.json") }

  func show(_ m: String) { Overlay.toast(tr(m)) }

  /// 同一輪裡的多次通知合成一次重畫
  private var poked = false
  func poke() {
    if poked { return }
    poked = true
    DispatchQueue.main.async {
      self.poked = false
      self.objectWillChange.send()
    }
  }

  func source(_ url: String) -> BookSource? { sources.first { $0.url == url } }

  // MARK: 書源

  /// 書源 JSON、Aidoku 書源檔、Aidoku 清單都認得
  func importAny(_ d: Data, from url: String? = nil) async {
    if d.starts(with: [0x50, 0x4B]) {
      do {
        let s = try await Task.detached { try Aidoku.install(d) }.value
        aidoku = Aidoku.installed
        show("已安裝「\(s.name)」")
      } catch { show(error.localizedDescription) }
    } else if let url, Aidoku.parseRepo(d, url) != nil {
      if !Aidoku.repos.contains(url) { Aidoku.repos.append(url) }
      objectWillChange.send()
      show("已加入 Aidoku 清單")
    } else {
      importSources(Charset.decode(d, nil), ask: true)
    }
  }

  func setAidoku(_ s: AidokuSource, _ f: (inout AidokuSource) -> Void) {
    Aidoku.set(s.id, f)
    aidoku = Aidoku.installed
  }
  func removeAidoku(_ s: AidokuSource) {
    Aidoku.uninstall(s)
    aidoku = Aidoku.installed
  }

  var hiddenSources: Set<String> { Set(Prefs.shared.strings("hiddenSources")) }
  func hide(_ u: Set<String>, _ on: Bool) { Prefs.shared.set("hiddenSources", (on ? hiddenSources.union(u) : hiddenSources.subtracting(u)).sorted()) }
  var groups: [String] { Set(sources.flatMap { $0.group.splitting("[,;，；]").map(\.trimmed) }).filter { !$0.isEmpty }.sorted() }
  /// 綜合發現：一般書源加上 Aidoku
  var discoverSources: [BookSource] { exploreSources + aidoku.filter(\.enabled).map(Discover.wrap) }
  var exploreSources: [BookSource] {
    let h = hiddenSources
    return sources.filter { $0.enabled && $0.enabledExplore && !$0.exploreUrl.trimmed.isEmpty && !h.contains($0.url) }
  }
  func editSources(_ u: Set<String>, _ f: (inout BookSource) -> Void) {
    var l = sources
    for i in l.indices where u.contains(l[i].url) { f(&l[i]) }
    sources = l
    saveSources()
  }
  func deleteSources(_ u: Set<String>) {
    sources.removeAll { u.contains($0.url) }
    saveSources()
  }

  /// 貼上的文字：書源 JSON、網址或 legado:// 連結
  func importText(_ t: String) async {
    var s = t.trimmed
    if let u = URL(string: s), DeepLink.handles(u) { return DeepLink.open(u) }
    if s.matches("^(legado|yuedu|yueduo|aidoku)://", .caseInsensitive), let u = URLComponents(string: s)?.queryItems?.first(where: { ["src", "url"].contains($0.name) })?.value, !u.isEmpty { s = u }
    if s.hasPrefix("http") {
      do {
        let (d, c, _, _) = try await HTTP.data(s, headers: ["User-Agent": HTTP.userAgent], timeout: 60)
        if c >= 400 { throw AppError("HTTP \(c)") }
        await importAny(d, from: s)
      } catch { show("匯入失敗：\(error.localizedDescription)") }
    } else { await importAny(Data(s.utf8)) }
  }

  func importSources(_ text: String, ask: Bool = false) {
    let l = BookSource.parseList(text)
    if l.isEmpty { return show("沒有找到書源（需要 Legado 書源 JSON）") }
    if ask { return importPreview(l) { self.importSources(text) } }
    for s in l {
      if let i = sources.firstIndex(where: { $0.url == s.url }) { sources[i] = s } else { sources.append(s) }
    }
    saveSources()
    show("已匯入 \(l.count) 個書源")
  }

  func saveSources() {
    let raw = sources
    DispatchQueue.global(qos: .utility).async {
      if let d = try? JSONSerialization.data(withJSONObject: raw.map(\.raw)) { try? d.write(to: Self.sourcesURL, options: .atomic) }
    }
  }

  // MARK: 書架

  func addBook(_ b: Book) {
    if books.contains(where: { $0.id == b.id }) { return }
    books.insert(stamped(b), at: 0)
    saveBooks()
  }
  private func stamped(_ b: Book) -> Book {
    var b = b
    if b.addTime == 0 { b.addTime = Date().timeIntervalSince1970 * 1000 }
    return b
  }

  /// 一次匯入很多本時，彼此照最近閱讀排，都放在原本的書前面
  func importBook(_ b: Book, among ids: Set<String>) {
    if books.contains(where: { $0.id == b.id }) { return }
    books.insert(stamped(b), at: books.firstIndex { !ids.contains($0.id) || $0.lastReadTime < b.lastReadTime } ?? books.count)
    saveBooks()
  }

  func removeBook(_ b: Book) {
    books.removeAll { $0.id == b.id }
    saveBooks()
    let dir = ChapterStore.bookDir(b)
    let epub = LocalBook.isEPUB(b) ? ChapterStore.epubURL(b) : nil
    DispatchQueue.global(qos: .utility).async {
      try? FileManager.default.removeItem(at: dir)
      if let epub { try? FileManager.default.removeItem(at: epub) }
    }
  }

  func replaceBook(_ old: Book, _ n: Book) {
    guard let i = books.firstIndex(where: { $0.id == old.id }) else { return }
    books.removeAll { $0.id == n.id && $0.id != old.id }
    var n = n
    n.addTime = old.addTime
    n.updateTime = old.updateTime
    books[min(i, books.count - 1)] = n
    saveBooks()
  }

  func updateBook(_ b: Book) {
    guard let i = books.firstIndex(where: { $0.id == b.id }) else { return }
    books[i] = b
    saveBooks()
  }

  /// 修正舊的網頁目錄進度，不變更閱讀時間、段落位置或書架順序。
  func alignWebBook(_ book: Book, chapters: [BookChapter]) {
    guard book.origin == WebReader.origin, !book.tocUrl.isEmpty, !chapters.isEmpty else { return }
    Bookmarks.shared.alignWebChapters(book.bookUrl, chapters)
    guard var saved = books.first(where: { $0.id == book.id }) else { return }
    let i = WebReader.index(saved.durChapterIndex, title: saved.durChapterTitle, in: chapters)
    let last = chapters.last?.title ?? ""
    guard i != saved.durChapterIndex || last != saved.lastChapter || saved.totalChapters != chapters.count else { return }
    saved.durChapterIndex = i
    saved.lastChapter = last
    saved.totalChapters = chapters.count
    updateBook(saved)
  }

  /// 讀了才知道是小說
  func updateType(_ b: Book) {
    aidoku = Aidoku.installed
    guard let i = books.firstIndex(where: { $0.id == b.id }) else { return }
    books[i].type = b.type
    saveBooks()
  }

  /// 記錄閱讀進度，並移到書架最前面（在背景播的不搶位置）
  func saveProgress(_ b: Book, front: Bool = true) {
    guard let i = books.firstIndex(where: { $0.id == b.id }) else { return }
    var n = books[i]
    n.durChapterIndex = b.durChapterIndex
    n.durChapterTitle = b.durChapterTitle
    n.durChapterPos = b.durChapterPos
    n.lastReadTime = b.lastReadTime
    n.totalChapters = b.totalChapters
    newChapters[b.id] = nil
    if i == 0 || !front { books[i] = n } else {
      books.remove(at: i)
      books.insert(n, at: 0)
    }
    saveBooks()
    if Self.syncOn, !b.isLocal, let dav = WebDAV.saved {
      syncTask?.cancel()
      syncTask = Task {
        try? await Task.sleep(nanoseconds: 5_000_000_000)
        if Task.isCancelled { return }
        do { try await dav.push(n) } catch { Log.add("同步進度失敗：\(error.localizedDescription)") }
      }
    }
  }
  static var syncOn: Bool { Backup.setting("syncProgress") != "false" }

  // MARK: 資料夾

  var folders: [String] { ShelfOrder.folders(books, Prefs.shared.strings("shelfFolders")) }
  func move(_ ids: Set<String>, to folder: String) {
    for i in books.indices where ids.contains(books[i].id) { books[i].group = folder }
    saveBooks()
    keepFolders()
  }
  func renameFolder(_ f: String, to n: String) {
    let l = folders
    if !n.isEmpty, !l.contains(n) { Prefs.shared.set("shelfFolders", l.map { $0 == f ? n : $0 }) }
    move(Set(books.filter { $0.group == f }.map(\.id)), to: n)
  }
  func placeFolder(_ f: String, at t: String) { Prefs.shared.set("shelfFolders", ShelfOrder.place(folders, f, at: t)) }
  /// 記下現在的順序，之後看哪本書都不會讓資料夾換位置
  private func keepFolders() {
    let l = folders
    if l != Prefs.shared.strings("shelfFolders") { Prefs.shared.set("shelfFolders", l) }
  }
  func moveToTop(_ l: [Book]) {
    let s = Set(l.map(\.id))
    books = books.filter { s.contains($0.id) } + books.filter { !s.contains($0.id) }
    saveBooks()
  }

  // MARK: 檢查更新

  func checkUpdates() async {
    if checking { return }
    checking = true
    defer { checking = false }
    let list = books.filter { !$0.isLocal && (source($0.origin) != nil || Aidoku.source($0.origin) != nil || ($0.origin == WebReader.origin && !$0.tocUrl.isEmpty)) }.map { ($0, source($0.origin)) }
    await withTaskGroup(of: (Book, [BookChapter])?.self) { g in
      var next = 0
      func add() {
        guard next < list.count else { return }
        let (b, s) = list[next], w = ScriptWorker.search[next % ScriptWorker.search.count]
        next += 1
        g.addTask {
          guard let (i, c) = try? await AidokuRuntime.$quiet.withValue(true, operation: { try await BookLoader.update(b, s, on: w) }), !c.isEmpty else { return nil }
          ChapterStore.saveToc(b, c)
          return (i, c)
        }
      }
      for _ in 0..<4 { add() }
      for await r in g {
        if let (i, c) = r, let k = books.firstIndex(where: { $0.id == i.id }) {
          let more = books[k].totalChapters > 0 ? c.count - books[k].totalChapters : 0
          if more > 0 {
            newChapters[i.id, default: 0] += more
            books[k].updateTime = Date().timeIntervalSince1970 * 1000
          }
          books[k].totalChapters = c.count
          books[k].lastChapter = c.last?.title ?? ""
          books[k].tocUrl = i.tocUrl
          if i.origin == WebReader.origin { alignWebBook(i, chapters: ChapterPatches.toc(i, c)) }
        }
        add()
      }
    }
    saveBooks()
  }

  // MARK: 備份

  func restore(_ d: Data) async throws -> String {
    let (c, n) = try await Task.detached(priority: .userInitiated) { () throws -> (Backup.Content, Int) in
      let c = try Backup.read(d)
      return (c, Backup.apply(c))
    }.value
    return restored(c, n, 0)
  }

  /// 從檔案還原：先放回使用者檔案，再套用資料
  func restore(file u: URL, _ tell: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> String {
    let (c, n, f) = try await Task.detached(priority: .userInitiated) { () throws -> (Backup.Content, Int, Int) in
      defer { if u.path.contains("/tmp/") { try? FileManager.default.removeItem(at: u) } }
      let c = try Backup.read(file: u), zip = (try? FileHandle(forReadingFrom: u)).flatMap { try? $0.read(upToCount: 2) } == Data([0x50, 0x4B])
      let f = zip ? try UserFiles.install(u, tell) : 0
      return (c, Backup.apply(c), f)
    }.value
    CustomFonts.loadAll()
    LocalModels.shared.objectWillChange.send()
    Prefs.shared.onChange()
    return restored(c, n, f)
  }

  private func restored(_ c: Backup.Content, _ n: Int, _ files: Int) -> String {
    aidoku = Aidoku.installed
    sources = Backup.merge(sources, c.sources)
    books = Backup.merge(books, c.books)
    saveSources()
    saveBooks()
    keepFolders()
    let local = c.books.filter(ChapterStore.missingFile).count
    return "已還原 \(c.sources.count) 個書源、\(c.books.count) 本書" + (n > 0 ? "、\(n) 個 Aidoku 書源" : "") + (files > 0 ? "、\(files) 個檔案" : "") + (local > 0 ? "\n其中 \(local) 本是本機書，要重新匯入檔案" : "")
  }

  func backupData() async throws -> Data {
    let s = sources, b = books
    return try await Task.detached(priority: .userInitiated) { try Backup.write(Backup.content(sources: s, books: b)) }.value
  }

  /// 完整備份寫成暫存檔，依設定帶上匯入的檔案
  func backupFile(_ tell: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
    let s = sources, b = books, files = Prefs.shared.bool("backupFiles")
    return try await Task.detached(priority: .userInitiated) {
      let u = FileManager.default.temporaryDirectory.appendingPathComponent(Backup.fileName)
      try Backup.write(Backup.content(sources: s, books: b), files ? UserFiles.imported(b) : [], to: u, tell)
      return u
    }.value
  }

  /// 寫到「檔案」App 的閱多資料夾；短時間內的變動合成一次
  func autoBackup(now: Bool = false) {
    guard Prefs.shared.bool("autoBackup") else { return }
    backupTask?.cancel()
    backupTask = Task {
      if !now { try? await Task.sleep(nanoseconds: 12_000_000_000) }
      if Task.isCancelled { return }
      let u = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("閱多自動備份.zip")
      do {
        let d = try await backupData()
        await Task.detached { try? d.write(to: u, options: .atomic) }.value
      } catch { Log.add("自動備份失敗：\(error.localizedDescription)") }
    }
  }

  private func saveBooks() {
    autoBackup()
    let b = books
    shelfIds.with { $0 = Set(b.map(\.bookUrl)) }
    DispatchQueue.global(qos: .utility).async {
      if let d = try? JSONSerialization.data(withJSONObject: b.map(\.dict)) { try? d.write(to: Self.booksURL, options: .atomic) }
    }
  }

  /// 匯入各種本機書；一次好幾本時最後一起報結果
  func importBooks(_ l: [URL]) async {
    var ok: [String] = [], bad: [String] = []
    for u in l {
      if u.pathExtension.lowercased() == "epub" {
        if let b = await importEPUB(u, quiet: l.count > 1) { ok.append(b.name) } else { bad.append(u.lastPathComponent) }
        continue
      }
      do {
        let t0 = Date()
        var b = try await Task.detached(priority: .userInitiated) { try LocalBook.import(try Data(contentsOf: u), u.lastPathComponent) }.value
        Perf.add("匯入本機書", t0)
        await ChapterStore.shared.dropMemory()
        if let old = books.first(where: { $0.bookUrl == b.bookUrl }) {
          b.durChapterIndex = min(old.durChapterIndex, max(b.totalChapters - 1, 0))
          b.durChapterTitle = old.durChapterTitle
          b.durChapterPos = old.durChapterPos
          b.group = old.group
          b.addTime = old.addTime
          books.removeAll { $0.id == old.id }
        }
        b.lastReadTime = Date().timeIntervalSince1970 * 1000
        books.insert(stamped(b), at: 0)
        saveBooks()
        ok.append("\(b.name)（\(b.totalChapters) 章）")
      } catch { bad.append("\(u.lastPathComponent)：\(error.localizedDescription)") }
    }
    if l.count > 1 || l.first?.pathExtension.lowercased() != "epub" { show([ok.isEmpty ? "" : "已匯入 " + ok.joined(separator: "、"), bad.isEmpty ? "" : "失敗 " + bad.joined(separator: "、")].filter { !$0.isEmpty }.joined(separator: "\n")) }
  }

  /// 匯入 EPUB。書架上已有同一本但檔案不在（從備份還原的）就接回去，保留進度。
  @discardableResult
  func importEPUB(_ url: URL, quiet: Bool = false) async -> Book? {
    let lost = books.filter(ChapterStore.missingFile)
    do {
      let (b, linked) = try await Task.detached(priority: .userInitiated) { () throws -> (Book, Bool) in
        let t0 = Date()
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        let file = url.lastPathComponent
        let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        let tmp = Paths.dir("epub").appendingPathComponent(UUID().uuidString + ".tmp")
        try FileManager.default.copyItem(at: url, to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let i = try EPUBFile(tmp).index()
        var b = Book()
        b.origin = "local"
        b.originName = "本機 EPUB"
        b.name = i.title.isEmpty ? url.deletingPathExtension().lastPathComponent : i.title
        b.author = i.author
        b.intro = i.intro
        b.type = i.comic ? 2 : 0
        // 編號算法與 Flutter 版相同：同一個檔案在兩邊是同一本書
        b.bookUrl = "local://" + "\(file)|\(size)|\(b.name)".md5 + "/" + file
        var linked = false
        if let old = lost.first(where: { $0.bookUrl == b.bookUrl }) ?? lost.first(where: { $0.bookUrl.hasSuffix("/" + file) }) ?? lost.first(where: { $0.name == b.name }) {
          linked = true
          b = old
          // 兩版切章節的方式不一定相同，用章名找回位置
          if !old.durChapterTitle.isEmpty, !(i.chapters.indices.contains(old.durChapterIndex) && i.chapters[old.durChapterIndex].title == old.durChapterTitle),
            let k = i.chapters.filter({ $0.title == old.durChapterTitle }).min(by: { abs($0.index - old.durChapterIndex) < abs($1.index - old.durChapterIndex) })
          { b.durChapterIndex = k.index }
        }
        b.totalChapters = i.chapters.count
        b.lastChapter = i.chapters.last?.title ?? ""
        let dest = ChapterStore.epubURL(b)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
        ChapterStore.saveToc(b, i.chapters)
        if let c = i.cover {
          try c.write(to: ChapterStore.bookDir(b).appendingPathComponent("cover"))
          if !b.coverUrl.hasPrefix("localfile:custom_cover_") { b.coverUrl = "cover:local" }
        }
        Perf.add("匯入 EPUB", t0)
        return (b, linked)
      }.value
      if books.contains(where: { $0.id == b.id }) { updateBook(b) } else { addBook(b) }
      if !quiet { show(linked ? "已接回「\(b.name)」" : "已匯入「\(b.name)」") }
      return b
    } catch {
      if !quiet { show("匯入失敗：\(error.localizedDescription)") }
      return nil
    }
  }
}

/// 先建好書源的 JS 環境（jsLib 大的要一陣子）
func prepareSource(_ s: BookSource?) {
  guard let s else { return }
  Task.detached(priority: .utility) { try? await ScriptWorker.reader.run { _ = $0.context(s) } }
}

/// 書源腳本隨時可能跳提示或網頁（包括閱讀頁開著時），一律疊在最上層
@MainActor
enum Overlay {
  static var window: UIWindow? {
    let ws = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
    return ws.first(where: \.isKeyWindow) ?? ws.first
  }
  static var top: UIViewController? {
    var t = window?.rootViewController
    while let p = t?.presentedViewController, !p.isBeingDismissed { t = p }
    return t
  }

  /// 上面還蓋著別的畫面（不是真的離開這頁）
  static var covered: Bool { top !== window?.rootViewController }

  @discardableResult
  static func present<V: View>(_ v: V) -> Bool {
    guard let top else { return false }
    top.present(Host { v }, animated: true)
    return true
  }

  private final class Pill: UILabel {
    override func drawText(in r: CGRect) { super.drawText(in: r.insetBy(dx: 16, dy: 10)) }
    override func sizeThatFits(_ s: CGSize) -> CGSize {
      let f = super.sizeThatFits(CGSize(width: s.width - 32, height: s.height))
      return CGSize(width: f.width + 32, height: f.height + 20)
    }
  }
  private weak static var pill: UIView?

  static func toast(_ m: String) {
    guard let w = window else { return }
    pill?.removeFromSuperview()
    let l = Pill()
    l.text = m.trimmed
    l.numberOfLines = 8
    l.textAlignment = .center
    let cs = CS(.current, dark: w.traitCollection.userInterfaceStyle == .dark)
    l.font = .systemFont(ofSize: 14)
    l.textColor = cs.bg.ui
    l.backgroundColor = cs.ink.ui
    l.layer.cornerRadius = 14
    l.clipsToBounds = true
    let s = l.sizeThatFits(CGSize(width: w.bounds.width - 48, height: 400))
    l.frame = CGRect(x: (w.bounds.width - s.width) / 2, y: w.bounds.height - w.safeAreaInsets.bottom - 70 - s.height, width: s.width, height: s.height)
    w.addSubview(l)
    pill = l
    UIView.animate(withDuration: 0.3, delay: 2.5, options: [.allowUserInteraction]) { l.alpha = 0 } completion: { _ in l.removeFromSuperview() }
  }
}

struct CaptchaRequest: Identifiable {
  let id = UUID()
  let image: String
  let done: (String?) -> Void
}

// MARK: - 封面

/// 在背景縮圖並快取，捲動時主執行緒只負責貼圖
enum CoverLoader {
  private static let cache = NSCache<NSString, UIImage>()
  static func cached(_ k: String) -> UIImage? { cache.object(forKey: k as NSString) }

  static func load(_ book: Book) async -> UIImage? {
    let key = book.id + book.coverUrl
    if let i = cached(key) { return i }
    let disk = Paths.dir("covers").appendingPathComponent(book.coverUrl.md5)
    let data: Data?
    if book.coverUrl == "cover:local" || book.coverUrl.hasPrefix("localfile:") {
      let f = Backup.customCover(book) ?? ChapterStore.bookDir(book).appendingPathComponent("cover")
      data = await Task.detached { try? Data(contentsOf: f) }.value
    } else if !book.coverUrl.isEmpty, let d = await Task.detached(operation: { try? Data(contentsOf: disk) }).value {
      data = d
    } else if Aidoku.isAidoku(book.origin) {
      data = await Aidoku.cover(book)
    } else if !book.coverUrl.isEmpty {
      // 封面網址可能帶 `,{"headers":…}`
      let (u, _) = AnalyzedURL.splitOptions(book.coverUrl) ?? (book.coverUrl, "")
      data = try? await HTTP.data(URLText.encodeFull(u), headers: ["User-Agent": HTTP.userAgent, "Referer": book.origin.hasPrefix("http") ? book.origin : book.coverUrl]).0
    } else {
      return nil
    }
    guard let data else { return nil }
    if book.coverUrl.hasPrefix("http") { Task.detached(priority: .utility) { if Pictures.size(data) != nil, !FileManager.default.fileExists(atPath: disk.path) { try? data.write(to: disk) } } }
    let img = await Task.detached { () -> UIImage? in
      let o: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 420, kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true,
      ]
      guard let s = CGImageSourceCreateWithData(data as CFData, nil), let c = CGImageSourceCreateThumbnailAtIndex(s, 0, o as CFDictionary) else { return nil }
      return UIImage(cgImage: c)
    }.value
    if let img { cache.setObject(img, forKey: key as NSString) }
    return img
  }
}
