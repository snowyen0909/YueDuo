import SwiftUI
import UIKit

struct ReaderTarget: Identifiable {
  let id = UUID()
  let book: Book
  /// 使用者指定了章節：直接算新進度，不被其他裝置的進度帶走
  var chosen = false
  let tapped = Date()
}

/// page == .last 代表那一章的最後一頁（往回翻、還不知道有幾頁時）
struct PageRef: Equatable {
  static let last = Int.max
  var chapter: Int
  var page: Int
}

struct ReaderTheme: Identifiable, Equatable {
  let id: String
  let name: String
  let bg: UIColor, fg: UIColor
  var dark: Bool { id == "night" }

  static let all = [
    ReaderTheme(id: "paper", name: "米白", bg: UIColor(red: 0.98, green: 0.96, blue: 0.91, alpha: 1), fg: UIColor(red: 0.2, green: 0.17, blue: 0.13, alpha: 1)),
    ReaderTheme(id: "white", name: "白", bg: .white, fg: UIColor(white: 0.13, alpha: 1)),
    ReaderTheme(id: "green", name: "淺綠", bg: UIColor(red: 0.87, green: 0.93, blue: 0.86, alpha: 1), fg: UIColor(red: 0.13, green: 0.2, blue: 0.14, alpha: 1)),
    ReaderTheme(id: "night", name: "夜間", bg: UIColor(white: 0.07, alpha: 1), fg: UIColor(white: 0.68, alpha: 1)),
  ]
}

@MainActor
final class ReaderModel: ObservableObject {
  enum Turn: String, CaseIterable, Identifiable {
    case curl = "仿真", slide = "滑動", none = "無動畫"
    var id: String { rawValue }
  }

  @Published private(set) var book: Book
  @Published private(set) var chapters: [BookChapter] = []
  @Published private(set) var current: PageRef
  @Published private(set) var fatal: String?
  @Published var menu = false
  @Published var theme: ReaderTheme { didSet { UserDefaults.standard.set(theme.id, forKey: "r.theme"); onStyle?(false) } }
  @Published var turn: Turn { didSet { UserDefaults.standard.set(turn.rawValue, forKey: "r.turn"); onStyle?(true) } }
  @Published private(set) var style: PageStyle

  let source: BookSource?
  private(set) var layouts: [Int: ChapterLayout] = [:]
  private(set) var errors: [Int: String] = [:]
  private var loading: Set<Int> = []
  private var generation = 0
  private var opened: Date?
  private var waitingSince: Date?
  /// 等這章排好後要回到的位置（Flutter 版算法）
  private var pendingPos: Int?
  private var saveTask: Task<Void, Never>?
  private var moved = false
  private var images: [String: CGImage] = [:]

  /// 某章排好（或失敗）了
  var onReady: ((Int) -> Void)?
  /// 外觀變了；true 表示翻頁方式也變了
  var onStyle: ((Bool) -> Void)?
  /// 要求跳到某頁
  var onJump: ((PageRef) -> Void)?

  init(_ t: ReaderTarget) {
    book = t.book
    source = AppState.shared.source(t.book.origin)
    opened = t.tapped
    moved = t.chosen
    current = PageRef(chapter: t.book.durChapterIndex, page: 0)
    pendingPos = t.book.durChapterPos
    let d = UserDefaults.standard
    theme = ReaderTheme.all.first { $0.id == d.string(forKey: "r.theme") } ?? ReaderTheme.all[0]
    turn = Turn(rawValue: d.string(forKey: "r.turn") ?? "") ?? .curl
    style = PageStyle(
      fontSize: d.object(forKey: "r.size") as? CGFloat ?? 20, lineHeight: d.object(forKey: "r.line") as? CGFloat ?? 1.7,
      paraSpacing: d.object(forKey: "r.para") as? CGFloat ?? 0.6)
    UIApplication.shared.isIdleTimerDisabled = true
    Task { await start() }
  }

  private func start() async {
    let b = book
    ReadingStats.shared.start(b)
    var list = await Task.detached(priority: .userInitiated) { ChapterStore.loadToc(b) }.value
    if list == nil, !b.isLocal {
      do {
        let (i, l) = try await BookLoader.update(b, source, on: .reader)
        book.tocUrl = i.tocUrl
        await Task.detached { ChapterStore.saveToc(b, l) }.value
        list = l
      } catch { fatal = error.localizedDescription }
    }
    guard let list, !list.isEmpty else {
      if fatal == nil { fatal = "沒有目錄" }
      return
    }
    chapters = list
    book.totalChapters = list.count
    current.chapter = min(max(current.chapter, 0), list.count - 1)
    load(current.chapter)
    await pull()
  }

  /// 其他裝置讀得比較後面就跳過去；已經開始翻頁就不打擾
  private func pull() async {
    guard AppState.syncOn, !book.isLocal, AppState.shared.books.contains(where: { $0.id == book.id }), let dav = WebDAV.saved else { return }
    let at = current
    guard let n = try? await dav.pull(book), current.chapter == at.chapter, !moved, chapters.indices.contains(n.durChapterIndex) else { return }
    if n.durChapterIndex == book.durChapterIndex, n.durChapterPos == book.durChapterPos { return }
    book = n
    pendingPos = n.durChapterPos
    current = PageRef(chapter: n.durChapterIndex, page: 0)
    if layouts[current.chapter] != nil { ready(current.chapter) } else {
      onJump?(current)
      load(current.chapter)
    }
    AppState.shared.show("已跳到其他裝置的進度")
  }

  // MARK: 載入與排版

  func load(_ i: Int, preload: Bool = false) {
    guard chapters.indices.contains(i), layouts[i] == nil, !loading.contains(i), style.width > 0 else { return }
    loading.insert(i)
    errors[i] = nil
    if i == current.chapter, waitingSince == nil { waitingSince = Date() }
    let g = generation, s = style, b = book, list = chapters, src = source
    Task {
      do {
        let blocks = try await ChapterStore.shared.content(b, src, list, i, on: preload ? .preload : .reader)
        let epub = b.isLocal ? try await ChapterStore.shared.epub(b) : nil
        let pics = epub == nil ? await Self.download(blocks, b) : [:]
        let find: @Sendable (String) -> Data? = { epub?.data($0) ?? pics[$0] }
        let l = await Task.detached(priority: preload ? .utility : .userInitiated) {
          let title = ReplaceRules.title(b, list[i].title)
          let (body, skipped) = Self.withoutTitle(ReplaceRules.content(b, blocks), title)
          return Typesetter.layout(title: title, blocks: body, style: s, extBase: skipped, imageData: find)
        }.value
        guard g == generation else { return }
        layouts[i] = l
        await decodeImages(l, find)
      } catch {
        guard g == generation else { return }
        errors[i] = error.localizedDescription
      }
      loading.remove(i)
      ready(i)
    }
  }

  /// 正文第一段就是章節標題時不重複顯示
  nonisolated private static func withoutTitle(_ b: [Block], _ t: String) -> ([Block], Int) {
    if case .text(let f)? = b.first, f.removing("\\s") == t.removing("\\s") { return (Array(b.dropFirst()), f.utf16.count + 3) }
    return (b, 0)
  }

  /// 網路小說的插圖：一起下載，抓不到的就略過
  nonisolated private static func download(_ l: [Block], _ b: Book) async -> [String: Data] {
    await withTaskGroup(of: (String, Data?).self) { g in
      for case .image(let n) in Set(l) {
        guard var r = ImageRef(line: n) else { continue }
        if r.headers.isEmpty, let u = Aidoku.source(b.origin)?.urls.first ?? (b.origin.hasPrefix("http") ? b.origin : nil) { r.headers = ["Referer": u] }
        let ref = r
        g.addTask { (n, try? await Pictures.shared.data(ref, b)) }
      }
      var out: [String: Data] = [:]
      for await (n, d) in g { out[n] = d }
      return out
    }
  }

  private func decodeImages(_ l: ChapterLayout, _ find: @escaping @Sendable (String) -> Data?) async {
    for n in Set(l.pages.flatMap { $0.images.map(\.1) }) where images[n] == nil {
      images[n] = await Task.detached {
        find(n).flatMap { d -> CGImage? in
          let o: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 2200, kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
          ]
          return CGImageSourceCreateWithData(d as CFData, nil).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, o as CFDictionary) }
        }
      }.value
    }
  }
  func image(_ n: String) -> CGImage? { images[n] }

  private func ready(_ i: Int) {
    if i == current.chapter, let l = layouts[i] {
      if let p = pendingPos {
        current.page = l.page(at: l.pos(ofExt: p))
        pendingPos = nil
      } else if current.page >= l.pages.count {
        current.page = l.pages.count - 1
      }
    }
    onReady?(i)
    if i == current.chapter, layouts[i] != nil { around() }
  }

  /// 前後章先抓好、排好，翻到交界時就是真正的頁面
  private func around() {
    load(current.chapter + 1, preload: true)
    load(current.chapter - 1, preload: true)
    for k in layouts.keys where abs(k - current.chapter) > 2 { layouts[k] = nil }
    let keep = Set(layouts.values.flatMap { $0.pages.flatMap { $0.images.map(\.1) } })
    for k in images.keys where !keep.contains(k) { images[k] = nil }
  }

  func retry(_ i: Int) {
    errors[i] = nil
    load(i)
  }

  /// 第一次把字畫到螢幕上時呼叫
  func drewText() {
    let now = Date()
    if let o = opened {
      Perf.add("開書到看到字", ms: now.timeIntervalSince(o) * 1000)
      opened = nil
    } else if let w = waitingSince {
      Perf.add("換章等待", ms: now.timeIntervalSince(w) * 1000)
    }
    waitingSince = nil
  }

  // MARK: 翻頁

  func after(_ r: PageRef) -> PageRef? {
    if let l = layouts[r.chapter], r.page != PageRef.last, r.page + 1 < l.pages.count { return PageRef(chapter: r.chapter, page: r.page + 1) }
    if layouts[r.chapter] == nil, errors[r.chapter] == nil { return nil }
    return r.chapter + 1 < chapters.count ? PageRef(chapter: r.chapter + 1, page: 0) : nil
  }

  func before(_ r: PageRef) -> PageRef? {
    if r.page > 0, r.page != PageRef.last { return PageRef(chapter: r.chapter, page: r.page - 1) }
    if layouts[r.chapter] == nil, errors[r.chapter] == nil { return nil }
    guard r.chapter > 0 else { return nil }
    return PageRef(chapter: r.chapter - 1, page: layouts[r.chapter - 1].map { $0.pages.count - 1 } ?? PageRef.last)
  }

  func commit(_ r: PageRef) {
    let changed = r.chapter != current.chapter
    moved = true
    if changed { ReadingStats.shared.chapter() } else if r != current { ReadingStats.shared.page() }
    current = r
    if changed || layouts[r.chapter] == nil {
      pendingPos = nil
      load(r.chapter)
      if layouts[r.chapter] != nil { around() }
    }
    save()
  }

  func jump(_ chapter: Int, page: Int = 0) {
    guard chapters.indices.contains(chapter) else { return }
    let r = PageRef(chapter: chapter, page: page)
    commit(r)
    onJump?(r)
  }

  private var pos: Int? {
    guard let l = layouts[current.chapter] else { return nil }
    return l.ext(of: l.pages[min(current.page, l.pages.count - 1)].start)
  }

  private func save() {
    guard let p = pos, chapters.indices.contains(current.chapter) else { return }
    book.durChapterIndex = current.chapter
    book.durChapterPos = p
    book.durChapterTitle = chapters[current.chapter].title
    book.lastReadTime = Date().timeIntervalSince1970 * 1000
    saveTask?.cancel()
    saveTask = Task {
      try? await Task.sleep(nanoseconds: 800_000_000)
      if !Task.isCancelled { AppState.shared.saveProgress(book) }
    }
  }

  func close() {
    ReadingStats.shared.stop()
    saveTask?.cancel()
    if moved { AppState.shared.saveProgress(book) }
    UIApplication.shared.isIdleTimerDisabled = false
  }

  // MARK: 外觀

  func setSize(_ s: CGSize) {
    if style.width == s.width, style.height == s.height { return }
    restyle {
      $0.width = s.width
      $0.height = s.height
    }
  }

  func setFont(_ v: CGFloat) {
    UserDefaults.standard.set(v, forKey: "r.size")
    restyle { $0.fontSize = v }
  }
  func setLine(_ v: CGFloat) {
    UserDefaults.standard.set(v, forKey: "r.line")
    restyle { $0.lineHeight = v }
  }

  private func restyle(_ f: (inout PageStyle) -> Void) {
    pendingPos = pendingPos ?? pos
    f(&style)
    generation += 1
    layouts.removeAll()
    loading.removeAll()
    load(current.chapter)
  }

  func reloadChapter() {
    guard chapters.indices.contains(current.chapter) else { return }
    let i = current.chapter
    pendingPos = pos
    Task {
      await ChapterStore.shared.forget(book, chapters[i])
      layouts[i] = nil
      load(i)
      onStyle?(false)
    }
  }
}
