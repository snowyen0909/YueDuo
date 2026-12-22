import SwiftUI
import UIKit
import WebKit

@MainActor
final class AppState: ObservableObject {
  static let shared = AppState()

  @Published var sources: [BookSource] = []
  @Published var books: [Book] = []
  @Published var tab = 0
  @Published var searchKey = ""
  @Published var exploreRefresh = 0

  private let shelfIds = Locked<Set<String>>([])

  private init() {
    if let t = try? String(contentsOf: Self.sourcesURL, encoding: .utf8) { sources = BookSource.parseList(t) }
    if let d = try? Data(contentsOf: Self.booksURL), let b = try? JSONDecoder().decode([Book].self, from: d) { books = b }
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
    host.webView = { u, h, js, rx in await HiddenWebView.load(u, headers: h, js: js, sourceRegex: rx) }
  }

  private static var sourcesURL: URL { Paths.root.appendingPathComponent("sources.json") }
  private static var booksURL: URL { Paths.root.appendingPathComponent("books.json") }

  func show(_ m: String) { Overlay.toast(m) }

  func source(_ url: String) -> BookSource? { sources.first { $0.url == url } }

  // MARK: 書源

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

  private func saveBooks() {
    let b = books
    shelfIds.with { $0 = Set(b.map(\.bookUrl)) }
    DispatchQueue.global(qos: .utility).async {
      if let d = try? JSONEncoder().encode(b) { try? d.write(to: Self.booksURL, options: .atomic) }
    }
  }

  func importEPUB(_ url: URL) async {
    do {
      let b = try await Task.detached(priority: .userInitiated) { () throws -> Book in
        let t0 = Date()
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        var b = Book()
        b.origin = "local"
        b.originName = "本機"
        b.bookUrl = UUID().uuidString + ".epub"
        let dest = ChapterStore.epubURL(b)
        try FileManager.default.copyItem(at: url, to: dest)
        do {
          let i = try EPUBFile(dest).index()
          b.name = i.title.isEmpty ? url.deletingPathExtension().lastPathComponent : i.title
          b.author = i.author
          b.intro = i.intro
          b.totalChapters = i.chapters.count
          ChapterStore.saveToc(b, i.chapters)
          if let c = i.cover {
            let f = ChapterStore.bookDir(b).appendingPathComponent("cover")
            try c.write(to: f)
            b.coverUrl = "cover:local"
          }
        } catch {
          try? FileManager.default.removeItem(at: dest)
          throw error
        }
        Perf.add("匯入 EPUB", t0)
        return b
      }.value
      addBook(b)
      show("已匯入「\(b.name)」")
    } catch { show("匯入失敗：\(error.localizedDescription)") }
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
    if book.coverUrl == "cover:local" {
      let f = ChapterStore.bookDir(book).appendingPathComponent("cover")
      data = await Task.detached { try? Data(contentsOf: f) }.value
    } else if !book.coverUrl.isEmpty {
      data = try? await HTTP.data(book.coverUrl, headers: ["User-Agent": HTTP.userAgent, "Referer": book.origin.hasPrefix("http") ? book.origin : book.coverUrl]).0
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
