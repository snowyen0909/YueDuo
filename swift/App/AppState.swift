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
  @Published var searchKey = ""
  @Published var exploreRefresh = 0
  /// 檢查更新後多了幾章
  @Published var newChapters: [String: Int] = [:]
  @Published var checking = false
  private var syncTask: Task<Void, Never>?

  private let shelfIds = Locked<Set<String>>([])

  private init() {
    if let t = try? String(contentsOf: Self.sourcesURL, encoding: .utf8) { sources = BookSource.parseList(t) }
    if let d = try? Data(contentsOf: Self.booksURL), let l = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] { books = l.map(Book.init) }
    shelfIds.with { $0 = Set(books.map(\.bookUrl)) }

    let ids = shelfIds
    host.toast = { m in Task { @MainActor in AppState.shared.show(m) } }
    host.refreshExplore = { _ in Task { @MainActor in AppState.shared.exploreRefresh += 1 } }
    host.searchBook = { k in
      Task { @MainActor in
        AppState.shared.searchKey = k
        AppState.shared.tab = 2
      }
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
    host.webView = { u, h, js, rx in await HiddenWebView.load(u, headers: h, js: js, sourceRegex: rx) }
    Task.detached(priority: .utility) {
      let n = Backup.installPendingAidoku()
      if n > 0 { await MainActor.run { AppState.shared.aidoku = Aidoku.installed } }
      Pictures.trim()
    }
  }

  private static var sourcesURL: URL { Paths.root.appendingPathComponent("sources.json") }
  private static var booksURL: URL { Paths.root.appendingPathComponent("books.json") }

  func show(_ m: String) { Overlay.toast(m) }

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
      importSources(Charset.decode(d, nil))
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

  func importSources(_ text: String) {
    let l = BookSource.parseList(text)
    if l.isEmpty { return show("沒有認出書源") }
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
    books.insert(b, at: 0)
    saveBooks()
  }

  func removeBook(_ b: Book) {
    books.removeAll { $0.id == b.id }
    saveBooks()
    let dir = ChapterStore.bookDir(b)
    let epub = b.isLocal ? ChapterStore.epubURL(b) : nil
    DispatchQueue.global(qos: .utility).async {
      try? FileManager.default.removeItem(at: dir)
      if let epub { try? FileManager.default.removeItem(at: epub) }
    }
  }

  func updateBook(_ b: Book) {
    guard let i = books.firstIndex(where: { $0.id == b.id }) else { return }
    books[i] = b
    saveBooks()
  }

  /// 讀了才知道是小說
  func updateType(_ b: Book) {
    aidoku = Aidoku.installed
    guard let i = books.firstIndex(where: { $0.id == b.id }) else { return }
    books[i].type = b.type
    saveBooks()
  }

  /// 記錄閱讀進度，並移到書架最前面
  func saveProgress(_ b: Book) {
    guard let i = books.firstIndex(where: { $0.id == b.id }) else { return }
    var n = books[i]
    n.durChapterIndex = b.durChapterIndex
    n.durChapterTitle = b.durChapterTitle
    n.durChapterPos = b.durChapterPos
    n.lastReadTime = b.lastReadTime
    n.totalChapters = b.totalChapters
    newChapters[b.id] = nil
    if i == 0 { books[0] = n } else {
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

  /// 依書架順序
  var folders: [String] {
    var seen = Set<String>()
    return books.map(\.group).filter { !$0.isEmpty && seen.insert($0).inserted }
  }
  func move(_ ids: Set<String>, to folder: String) {
    for i in books.indices where ids.contains(books[i].id) { books[i].group = folder }
    saveBooks()
  }
  func renameFolder(_ f: String, to n: String) { move(Set(books.filter { $0.group == f }.map(\.id)), to: n) }
  func moveToTop(_ b: Book) {
    guard let i = books.firstIndex(where: { $0.id == b.id }) else { return }
    books.insert(books.remove(at: i), at: 0)
    saveBooks()
  }

  // MARK: 檢查更新

  func checkUpdates() async {
    if checking { return }
    checking = true
    defer { checking = false }
    let list = books.filter { !$0.isLocal && (source($0.origin) != nil || Aidoku.source($0.origin) != nil) }.map { ($0, source($0.origin)) }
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
          if more > 0 { newChapters[i.id, default: 0] += more }
          books[k].totalChapters = c.count
          books[k].lastChapter = c.last?.title ?? ""
          books[k].tocUrl = i.tocUrl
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
    aidoku = Aidoku.installed
    sources = Backup.merge(sources, c.sources)
    books = Backup.merge(books, c.books)
    saveSources()
    saveBooks()
    let local = c.books.filter(\.isLocal).count
    return "已還原 \(c.sources.count) 個書源、\(c.books.count) 本書" + (n > 0 ? "、\(n) 個 Aidoku 書源" : "") + (local > 0 ? "\n其中 \(local) 本是本機書，要重新匯入檔案" : "")
  }

  func backupData() async throws -> Data {
    let s = sources, b = books
    return try await Task.detached(priority: .userInitiated) { try Backup.write(Backup.content(sources: s, books: b)) }.value
  }

  private func saveBooks() {
    let b = books
    shelfIds.with { $0 = Set(b.map(\.bookUrl)) }
    DispatchQueue.global(qos: .utility).async {
      if let d = try? JSONSerialization.data(withJSONObject: b.map(\.dict)) { try? d.write(to: Self.booksURL, options: .atomic) }
    }
  }

  /// 匯入 EPUB。書架上已有同一本但檔案不在（從備份還原的）就接回去，保留進度。
  @discardableResult
  func importEPUB(_ url: URL) async -> Book? {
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
      show(linked ? "已接回「\(b.name)」" : "已匯入「\(b.name)」")
      return b
    } catch {
      show("匯入失敗：\(error.localizedDescription)")
      return nil
    }
  }
}

/// 書源腳本隨時可能跳提示或網頁（包括閱讀頁開著時），一律疊在最上層
@MainActor
enum Overlay {
  private static var window: UIWindow? {
    let ws = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
    return ws.first(where: \.isKeyWindow) ?? ws.first
  }
  static var top: UIViewController? {
    var t = window?.rootViewController
    while let p = t?.presentedViewController, !p.isBeingDismissed { t = p }
    return t
  }

  @discardableResult
  static func present<V: View>(_ v: V) -> Bool {
    guard let top else { return false }
    top.present(UIHostingController(rootView: v), animated: true)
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
    l.font = .preferredFont(forTextStyle: .callout)
    l.textColor = .white
    l.backgroundColor = UIColor(white: 0.12, alpha: 0.92)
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
    let data: Data?
    if book.coverUrl == "cover:local" || book.coverUrl.hasPrefix("localfile:") {
      let f = Backup.customCover(book) ?? ChapterStore.bookDir(book).appendingPathComponent("cover")
      data = await Task.detached { try? Data(contentsOf: f) }.value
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

struct CoverView: View {
  let book: Book
  @State private var image: UIImage?

  var body: some View {
    RoundedRectangle(cornerRadius: 8).fill(Color(.secondarySystemFill))
      .overlay {
        if let i = image ?? CoverLoader.cached(book.id + book.coverUrl) {
          Image(uiImage: i).resizable().scaledToFill()
        } else {
          Text(book.name).font(.caption).multilineTextAlignment(.center).padding(6).foregroundStyle(.secondary)
        }
      }
      .aspectRatio(0.72, contentMode: .fit)
      .clipShape(RoundedRectangle(cornerRadius: 8))
      .task(id: book.id + book.coverUrl) { image = await CoverLoader.load(book) }
  }
}
