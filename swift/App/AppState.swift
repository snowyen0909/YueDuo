import SwiftUI
import UIKit
import WebKit

@MainActor
final class AppState: ObservableObject {
  static let shared = AppState()

  @Published var sources: [BookSource] = []
  @Published var books: [Book] = []
  @Published var toast: String?
  @Published var browser: BrowserRequest?
  @Published var captcha: CaptchaRequest?
  @Published var tab = 0
  @Published var searchKey = ""
  @Published var exploreRefresh = 0

  private let shelfIds = Locked<Set<String>>([])
  private var toastTask: Task<Void, Never>?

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
    host.openBrowser = { u, t, h in Task { @MainActor in AppState.shared.browser = BrowserRequest(url: u, title: t, html: h, done: nil) } }
    host.browserAwait = { u, t, h in
      await withCheckedContinuation { c in
        Task { @MainActor in AppState.shared.browser = BrowserRequest(url: u, title: t, html: h) { c.resume(returning: $0) } }
      }
    }
    host.verificationCode = { u in
      await withCheckedContinuation { c in
        Task { @MainActor in AppState.shared.captcha = CaptchaRequest(image: u) { c.resume(returning: $0) } }
      }
    }
    host.webView = { u, h, js, rx in await HiddenWebView.load(u, headers: h, js: js, sourceRegex: rx) }
  }

  private static var sourcesURL: URL { Paths.root.appendingPathComponent("sources.json") }
  private static var booksURL: URL { Paths.root.appendingPathComponent("books.json") }

  func show(_ m: String) {
    toast = m
    toastTask?.cancel()
    toastTask = Task {
      try? await Task.sleep(nanoseconds: 2_500_000_000)
      if !Task.isCancelled { toast = nil }
    }
  }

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
