import Combine
import SwiftUI
import UIKit

struct ReaderTarget: Identifiable {
  let id = UUID()
  var book: Book
  /// 使用者指定了章節：直接算新進度，不被其他裝置的進度帶走
  var chosen = false
  let tapped = Date()
  var localToc: [BookChapter]?
}

/// page == .last 代表那一章的最後一頁（往回翻、還不知道有幾頁時）
struct PageRef: Equatable {
  static let last = Int.max
  var chapter: Int
  var page: Int
}

/// 閱讀配色；編號與正式版相同：0…3 日間、4…7 夜間、100／101 自訂
struct ReaderTheme: Identifiable, Equatable {
  let id: Int
  let name: String
  let bg: RGB, fg: RGB
  /// 圖片背景
  var look: Backdrop.Look?

  static let day = [0, 1, 2, 3], night = [5, 4, 6, 7]
  static let customDay = 100, customNight = 101, imageDay = 102, imageNight = 103
  private static let list: [(String, UInt32, UInt32)] = [
    ("宣紙", 0xFFF2_EBDD, 0xFF2E_2620), ("素白", 0xFFFA_F8F4, 0xFF26_231F), ("竹青", 0xFFDD_E6D5, 0xFF22_3024), ("月白", 0xFFE1_E8EE, 0xFF1E_2A35),
    ("檀褐", 0xFF3A_322A, 0xFFD9_CDBA), ("夜墨", 0xFF11_1110, 0xFF8F_8A82), ("墨綠", 0xFF16_211B, 0xFFB5_C7BA), ("深藍", 0xFF13_1B26, 0xFFB8_C7DB),
  ]
  static func of(_ i: Int) -> ReaderTheme {
    let p = Prefs.shared
    if i == customDay { return ReaderTheme(id: i, name: "日間自訂", bg: RGB(any: p.value("readerCustomBg")) ?? RGB(0xFFF2_EBDD), fg: RGB(any: p.value("readerCustomFg")) ?? RGB(0xFF2E_2620)) }
    if i == customNight { return ReaderTheme(id: i, name: "夜間自訂", bg: RGB(any: p.value("readerNightCustomBg")) ?? RGB(0xFF15_171A), fg: RGB(any: p.value("readerNightCustomFg")) ?? RGB(0xFFD0_CEC8)) }
    if i == imageDay || i == imageNight {
      guard let l = Backdrop.look(i == imageNight) else { return of(i == imageNight ? night[0] : day[0]) }
      return ReaderTheme(id: i, name: "圖片背景", bg: Backdrop.average(l), fg: Backdrop.ink(l), look: l)
    }
    let t = list[min(max(i, 0), list.count - 1)]
    return ReaderTheme(id: i, name: t.0, bg: RGB(t.1), fg: RGB(t.2))
  }

  private static func saved(_ k: String) -> Int? { (Prefs.shared.value(k) as? NSNumber)?.intValue }
  /// 日間、夜間各記各的
  static var dayId: Int {
    func ok(_ i: Int) -> Bool { day.contains(i) || i == customDay || i == imageDay }
    if let d = saved("readerDayTheme"), ok(d) { return d }
    let old = saved("lastDayTheme") ?? Prefs.shared.int("readerTheme")
    return ok(old) ? old : day[0]
  }
  static var nightId: Int {
    if let n = saved("readerNightTheme"), night.contains(n) || n == customNight || n == imageNight { return n }
    let old = Prefs.shared.int("readerTheme")
    return night.contains(old) ? old : night[0]
  }
  static func isDark(app: Bool) -> Bool {
    let p = Prefs.shared
    if p.bool("readerFollowApp") { return app }
    if let v = p.value("readerNightMode") as? Bool { return v }
    let i = p.int("readerTheme")
    if i == imageDay { return false }
    return i == customNight || night.contains(i) || of(i).bg.luminance < 0.2
  }
  static func pick(_ i: Int, night: Bool) {
    if night { Prefs.shared.set("readerNightTheme", i) } else { Prefs.shared.merge(["readerDayTheme": i, "readerTheme": i, "lastDayTheme": i]) }
  }
}

@MainActor
final class ReaderModel: ObservableObject {
  enum Mode: String { case slide, cover, curl, scroll, none }

  @Published private(set) var book: Book
  @Published private(set) var chapters: [BookChapter] = []
  @Published private(set) var current: PageRef
  @Published private(set) var fatal: String?
  /// 目前這章載入失敗的原因
  @Published private(set) var failure: String?
  @Published private(set) var busy = false
  @Published var menu = false { didSet { if !menu, panel { panel = false } } }
  @Published var panel = false
  @Published private(set) var auto = false
  @Published private(set) var theme: ReaderTheme
  @Published private(set) var dark: Bool
  @Published private(set) var mode: Mode
  @Published private(set) var style = PageStyle()
  private(set) var bubble = BubbleStyle.saved
  /// 目前這頁的書籤
  @Published private(set) var mark: Bookmark?
  /// 正在唸這本書
  @Published private(set) var speaking = false
  /// 朗讀中自己翻走了：不再自動跟頁
  @Published private(set) var detached = false
  /// 正在唸的那句在排版字串裡的範圍
  private(set) var spoken: NSRange?
  private var spokenAt: Range<Int>?
  private var spokenChapter = -1
  private var ear: AnyCancellable?
  private var leftAt: Date?

  private(set) var source: BookSource?
  private(set) var layouts: [Int: ChapterLayout] = [:]
  private(set) var errors: [Int: String] = [:]
  private var loading: Set<Int> = []
  private var generation = 0
  private var opened: Date?
  private var waitingSince: Date?
  /// 等這章排好後要回到的位置（正式版算法）
  private var pendingPos: Int?
  private var saveTask: Task<Void, Never>?
  private var preloadTask: Task<Void, Never>?
  private var autoTimer: Timer?
  private var watch: AnyCancellable?
  private var moved = false
  private var closed = false
  /// 本機檔的原文自己帶縮排：照原樣，只有打開段首縮排才補
  private var raw: Bool { book.isLocal && !LocalBook.isEPUB(book) }
  /// 對照書源原版（不用匯入的替換章節）
  @Published private(set) var original = false
  /// 這本書要翻譯
  @Published private(set) var translate = false
  /// 這一章不是中文，可以翻
  @Published private(set) var foreign = false
  /// 正在翻這一章（第幾塊, 共幾塊）
  @Published private(set) var transStep: (now: Int, total: Int)?
  private var transJobs: Set<Int> = []
  /// 已經排好、還沒翻的章節
  private var todo: [Int: [String]] = [:]
  private var titles: [Int: String] = [:]
  /// 換成譯文後要回到的位置（佔整章的幾成）
  private var pendingShare: Double?
  private var images: [String: CGImage] = [:]
  private var convert = ""
  /// App 現在是不是夜間
  private var appDark = false
  /// 一個畫面幾頁：iPad 橫放時兩頁並排
  private(set) var spread = 1
  /// 捲動模式目前最上面的字
  private var scrollAt: Int?

  /// 某章排好（或失敗）了
  var onReady: ((Int) -> Void)?
  /// 外觀變了；true 表示翻頁方式也變了
  var onStyle: ((Bool) -> Void)?
  /// 要求跳到某頁
  var onJump: ((PageRef) -> Void)?
  var onTurn: ((Bool) -> Void)?
  /// 捲動模式要捲多少
  var onScroll: ((CGFloat) -> Bool)?
  var onMark: (() -> Void)?
  /// 朗讀換句，要重畫高亮
  var onSpeak: (() -> Void)?
  /// 捲動模式：把這個位置捲到看得到的地方
  var onFollow: ((Int) -> Void)?

  init(_ t: ReaderTarget) {
    book = t.book
    source = AppState.shared.source(t.book.origin)
    opened = t.tapped
    moved = t.chosen
    current = PageRef(chapter: t.book.durChapterIndex, page: 0)
    pendingPos = t.book.durChapterPos
    appDark = Overlay.window?.traitCollection.userInterfaceStyle == .dark
    let d = ReaderTheme.isDark(app: appDark)
    dark = d
    theme = ReaderTheme.of(d ? ReaderTheme.nightId : ReaderTheme.dayId)
    mode = Mode(rawValue: Prefs.shared.string("pageMode")) ?? .slide
    convert = ChineseConvert.mode
    translate = NovelTrans.on(t.book)
    style = look(style)
    UIApplication.shared.isIdleTimerDisabled = true
    watch = AppState.shared.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.sync() }
    let aloud = ReadAloud.shared
    aloud.readers += 1
    if aloud.isBook(t.book), !t.chosen {
      moved = true
      current.chapter = aloud.chapter
      pendingPos = aloud.highlight?.lowerBound ?? 0
    }
    ear = aloud.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.hear() }
    hear()
    Task { await start(t.localToc) }
  }

  private func start(_ localToc: [BookChapter]?) async {
    guard !closed else { return }
    let b = book
    ReadingStats.shared.start(b)
    if speaking { ReadingStats.shared.setPlaying(!ReadAloud.shared.paused) }
    var list = localToc
    if list == nil { list = await Task.detached(priority: .userInitiated) { ChapterStore.loadToc(b) }.value }
    guard !closed else { return }
    if list == nil, !b.isLocal {
      do {
        let (i, l) = try await BookLoader.update(b, source, on: .reader)
        guard !closed else { return }
        book.tocUrl = i.tocUrl
        list = await Task.detached(priority: .userInitiated) {
          ChapterStore.saveToc(b, l)
          return ChapterPatches.toc(b, l)
        }.value
      } catch { fatal = error.localizedDescription }
    }
    guard !closed else { return }
    guard let list, !list.isEmpty else {
      if fatal == nil { fatal = "沒有目錄" }
      return
    }
    chapters = list
    if book.origin == WebReader.origin, !book.tocUrl.isEmpty {
      if !moved {
        current.chapter = WebReader.index(current.chapter, title: book.durChapterTitle, in: list)
        book.durChapterIndex = current.chapter
      }
      AppState.shared.alignWebBook(book, chapters: list)
    }
    book.totalChapters = list.count
    current.chapter = min(max(current.chapter, 0), list.count - 1)
    load(current.chapter)
    await pull()
  }

  /// 其他裝置讀得比較後面就跳過去；已經開始翻頁就不打擾
  private func pull() async {
    guard AppState.syncOn, !book.isLocal, AppState.shared.books.contains(where: { $0.id == book.id }), let dav = WebDAV.saved else { return }
    let at = current
    guard var n = try? await dav.pull(book), !closed, current.chapter == at.chapter, !moved else { return }
    if book.origin == WebReader.origin { n.durChapterIndex = WebReader.index(n.durChapterIndex, title: n.durChapterTitle, in: chapters) }
    guard chapters.indices.contains(n.durChapterIndex) else { return }
    if n.durChapterIndex == book.durChapterIndex, n.durChapterPos == book.durChapterPos { return }
    book = n
    open(n.durChapterIndex, ext: n.durChapterPos, count: false)
    AppState.shared.show("已跳到其他裝置的進度")
  }

  // MARK: 設定

  private func look(_ s: PageStyle) -> PageStyle {
    let p = Prefs.shared
    var n = s
    n.fontSize = p.num("fontSize")
    n.lineHeight = p.num("lineHeight")
    n.paraSpacing = p.num("paraSpacing")
    n.indent = !raw || paraIndent(book)
    n.font = CustomFonts.usable(p.string("readerFont")) ?? CustomFonts.usable(p.string("appFont"))
    n.scroll = mode == .scroll
    n.bubble = bubble.metrics
    return n
  }
  var pad: CGFloat { Prefs.shared.num("padding") }

  /// 設定、書籤、書架有變動時
  func sync() {
    if closed { return }
    let d = ReaderTheme.isDark(app: appDark), t = ReaderTheme.of(d ? ReaderTheme.nightId : ReaderTheme.dayId)
    if d != dark { dark = d }
    let b = BubbleStyle.saved, recolor = t != theme || b != bubble
    if t != theme { theme = t }
    bubble = b
    let c = ChineseConvert.mode, m = Mode(rawValue: Prefs.shared.string("pageMode")) ?? .slide
    let old = mode
    if m != old {
      stopAuto()
      mode = m
    }
    let n = look(style)
    if n != style || c != convert || m != old {
      convert = c
      restyle(n)
      if m != old { onStyle?(true) }
    } else if recolor { onStyle?(false) }
    onSize?()
    remark()
  }
  /// 邊距改了要重算文字區
  var onSize: (() -> Void)?
  func setAppDark(_ d: Bool) {
    if d == appDark { return }
    appDark = d
    sync()
  }

  func setSize(_ s: CGSize, spread k: Int) {
    if style.width == s.width, style.height == s.height, spread == k { return }
    spread = k
    var n = style
    n.width = s.width
    n.height = s.height
    restyle(n)
  }

  private func restyle(_ n: PageStyle) {
    pendingPos = pendingPos ?? pos
    style = n
    drop()
    load(current.chapter)
  }
  private func drop() {
    generation += 1
    preloadTask?.cancel()
    layouts.removeAll()
    loading.removeAll()
    errors.removeAll()
  }

  /// 夜間按鈕：跟隨 App 時切換整個 App
  func toggleNight() {
    if Prefs.shared.bool("readerFollowApp") { Prefs.shared.set("themeMode", dark ? "light" : "dark") } else { Prefs.shared.set("readerNightMode", !dark) }
  }

  // MARK: 載入與排版

  func title(_ i: Int) -> String {
    guard chapters.indices.contains(i) else { return "" }
    if let t = titles[i] { return t }
    let title = ReplaceRules.title(book, chapters[i].title)
    return ChineseConvert.shared.convert(book.origin == WebReader.origin ? WebReader.displayTitle(title) : title, convert)
  }

  func load(_ i: Int, preload: Bool = false) {
    guard !closed, chapters.indices.contains(i), layouts[i] == nil, !loading.contains(i), style.width > 0 else { return }
    loading.insert(i)
    errors[i] = nil
    if i == current.chapter {
      failure = nil
      if waitingSince == nil { waitingSince = Date() }
    }
    let g = generation, s = style, b = book, list = chapters, src = source, cv = convert, raw = raw, orig = original && i == current.chapter
    Task {
      do {
        let blocks = try await ChapterStore.shared.content(b, src, list, i, on: preload ? .preload : .reader, original: orig)
        guard g == generation else { return }
        let epub = LocalBook.isEPUB(b) ? try await ChapterStore.shared.epub(b) : nil
        let dir = b.isLocal ? ChapterStore.bookDir(b) : nil
        let text = await Task.detached(priority: preload ? .utility : .userInitiated) { ChapterText.ready(b, list[i], blocks, raw: raw, convert: cv, original: orig) }.value
        guard g == generation else { return }
        if i == current.chapter { foreign = text.foreign }
        titles[i] = text.translated ? text.title : nil
        func layout(_ pics: [String: Data]) async -> (ChapterLayout, @Sendable (String) -> Data?) {
          let find: @Sendable (String) -> Data? = { name in
            if let d = epub?.data(name) ?? pics[name] { return d }
            guard name.hasPrefix("localfile:"), let dir else { return nil }
            return try? Data(contentsOf: dir.appendingPathComponent(name.dropPrefix(10)))
          }
          let l = await Task.detached(priority: preload ? .utility : .userInitiated) {
            Typesetter.layout(title: text.title, blocks: text.blocks, style: s, extBase: text.skipped, raw: raw, imageData: find)
          }.value
          return (l, find)
        }
        var pics: [String: Data] = [:]
        if !b.isLocal, blocks.contains(where: { if case .image = $0 { return true } else { return false } }) {
          let done = Locked(false)
          let t = Task { () -> [String: Data] in
            defer { done.with { $0 = true } }
            return await Self.download(blocks, b)
          }
          // 圖要等一下的話先讓字出來，圖到了再補進去
          for _ in 0..<12 where !done.with({ $0 }) { try? await Task.sleep(nanoseconds: 20_000_000) }
          if !done.with({ $0 }), !preload {
            let l = await layout([:]).0
            guard g == generation else { return }
            layouts[i] = l
            ready(i)
          }
          pics = await t.value
          guard g == generation else { return }
          if i == current.chapter, layouts[i] != nil { pendingPos = pos }
        }
        let (l, find) = await layout(pics)
        guard g == generation else { return }
        layouts[i] = l
        await decodeImages(l, find, generation: g)
        guard g == generation else { return }
        todo[i] = text.todo.isEmpty ? nil : text.todo
        if !text.todo.isEmpty { translate(i, text.todo) }
      } catch {
        guard g == generation else { return }
        errors[i] = error.localizedDescription
        if i == current.chapter { failure = error.localizedDescription }
      }
      loading.remove(i)
      ready(i)
    }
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

  private func decodeImages(_ l: ChapterLayout, _ find: @escaping @Sendable (String) -> Data?, generation g: Int) async {
    for n in Set(l.pages.flatMap { $0.images.map(\.1) }) where images[n] == nil {
      let image = await Task.detached {
        find(n).flatMap { d -> CGImage? in
          let o: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 2200, kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
          ]
          return CGImageSourceCreateWithData(d as CFData, nil).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, o as CFDictionary) }
        }
      }.value
      guard g == generation else { return }
      images[n] = image
    }
  }
  func image(_ n: String) -> CGImage? { images[n] }

  private func ready(_ i: Int) {
    if i == current.chapter, let l = layouts[i] {
      if let p = pendingPos {
        let at = l.pos(ofExt: p)
        current.page = screen(l.page(at: at))
        scrollAt = at
        pendingPos = nil
      } else if let s = pendingShare {
        let at = min(Int(s * Double(l.length)), max(l.length - 1, 0))
        current.page = screen(l.page(at: at))
        scrollAt = at
      } else if current.page >= l.pages.count {
        current.page = lastPage(l)
      }
      failure = nil
      pendingShare = nil
    }
    if i == current.chapter { locate() }
    onReady?(i)
    if i == current.chapter, layouts[i] != nil {
      around()
      remark()
    }
  }

  /// 前後章先抓好、排好，翻到交界時就是真正的頁面；再照設定多抓幾章
  private func around() {
    let i = current.chapter
    for k in [i, i + 1] { if let t = todo[k], layouts[k] != nil { translate(k, t) } }
    if i == chapters.count - 1, book.origin == WebReader.origin, book.tocUrl.isEmpty { extend() }
    let n = min(max(Prefs.shared.int("preloadChapters"), 0), 50)
    if n > 0 {
      load(i + 1, preload: true)
      load(i - 1, preload: true)
    }
    for k in layouts.keys where abs(k - i) > 2 { layouts[k] = nil }
    let keep = Set(layouts.values.flatMap { $0.pages.flatMap { $0.images.map(\.1) } })
    for k in images.keys where !keep.contains(k) { images[k] = nil }

    preloadTask?.cancel()
    let b = book, list = chapters, src = source
    if n < 2 || b.isLocal { return }
    preloadTask = Task {
      for k in (i + 2)..<max(i + 2, min(i + n + 1, list.count)) {
        if Task.isCancelled { return }
        _ = try? await ChapterStore.shared.content(b, src, list, k, on: .preload)
      }
    }
  }

  private var extending = false
  /// 沒有目錄的網頁書：沿著「下一章」接下去
  private func extend() {
    if extending { return }
    extending = true
    let l = chapters, b = book
    Task {
      defer { extending = false }
      guard let c = await Task.detached(operation: { await WebReader.extend(l) }).value, chapters.count == l.count, !closed else { return }
      chapters.append(c)
      book.totalChapters = chapters.count
      book.lastChapter = c.title
      ChapterStore.saveToc(b, chapters)
      load(c.index, preload: true)
    }
  }

  var readingPage: URL? {
    let i = current.chapter
    guard chapters.indices.contains(i) else { return nil }
    return WebReader.readingURL(book, chapters[i])
  }

  private var readingOnSite = false
  func readOnSite(_ page: URL, automatic: Bool = false) async {
    guard !readingOnSite, !closed, readingPage == page else { return }
    readingOnSite = true
    defer { readingOnSite = false }
    let i = current.chapter, g = generation
    guard let text = await BrowserRequest.readChapter(page, title: chapters[i].title, automatic: automatic),
          !closed, g == generation, i == current.chapter, readingPage == page else { return }
    await ChapterStore.shared.rememberDisplayed(book, chapters[i], text)
    guard !closed, g == generation, i == current.chapter else { return }
    menu = false
    retry()
  }

  func retry() {
    errors[current.chapter] = nil
    failure = nil
    load(current.chapter)
    onReady?(current.chapter)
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

  func screen(_ p: Int) -> Int { p - p % spread }
  func lastPage(_ l: ChapterLayout) -> Int { screen(l.pages.count - 1) }

  func after(_ r: PageRef) -> PageRef? {
    if let l = layouts[r.chapter], r.page != PageRef.last, r.page + spread < l.pages.count { return PageRef(chapter: r.chapter, page: r.page + spread) }
    if layouts[r.chapter] == nil, errors[r.chapter] == nil { return nil }
    return r.chapter + 1 < chapters.count ? PageRef(chapter: r.chapter + 1, page: 0) : nil
  }

  func before(_ r: PageRef) -> PageRef? {
    if r.page > 0, r.page != PageRef.last { return PageRef(chapter: r.chapter, page: max(r.page - spread, 0)) }
    if layouts[r.chapter] == nil, errors[r.chapter] == nil { return nil }
    guard r.chapter > 0 else { return nil }
    return PageRef(chapter: r.chapter - 1, page: layouts[r.chapter - 1].map(lastPage) ?? PageRef.last)
  }

  /// 翻不動了：到書的頭或尾就說一聲
  func atEdge(_ forward: Bool) {
    guard layouts[current.chapter] != nil else { return }
    AppState.shared.show(forward ? "已經是最後一章" : "已經是第一章")
  }

  func commit(_ r: PageRef, scroll: Int? = nil) {
    let changed = r.chapter != current.chapter
    moved = true
    if speaking, r != current, mode != .scroll { detached = true }
    if changed, original {
      original = false
      layouts[current.chapter] = nil
    }
    if changed {
      if r.chapter == current.chapter + 1 { ReadingStats.shared.chapter() }
    } else if r != current, mode != .scroll { ReadingStats.shared.page() }
    current = r
    scrollAt = scroll
    if changed || layouts[r.chapter] == nil {
      pendingPos = nil
      failure = errors[r.chapter]
      load(r.chapter)
      if layouts[r.chapter] != nil { around() }
    }
    save()
    remark()
  }

  /// 換到某章；[ext] 是正式版算法的位置
  func open(_ chapter: Int, ext: Int = 0, last: Bool = false, count: Bool = true) {
    guard chapters.indices.contains(chapter) else { return }
    if count {
      moved = true
      if chapter == current.chapter + 1 { ReadingStats.shared.chapter() }
    }
    failure = nil
    if chapter != current.chapter, original {
      original = false
      layouts[current.chapter] = nil
    }
    if let l = layouts[chapter] {
      let at = last ? max(l.length - 1, 0) : l.pos(ofExt: ext)
      current = PageRef(chapter: chapter, page: screen(l.page(at: at)))
      scrollAt = at
      pendingPos = nil
      around()
    } else {
      current = PageRef(chapter: chapter, page: last ? PageRef.last : 0)
      scrollAt = nil
      pendingPos = last ? nil : ext
      load(chapter)
    }
    onJump?(current)
    if count { save() }
    remark()
  }
  func jump(_ chapter: Int) { open(chapter) }

  /// 目前位置在排版字串裡的起點
  var at: Int? {
    guard let l = layouts[current.chapter] else { return nil }
    if mode == .scroll, let s = scrollAt { return min(s, l.length) }
    return l.pages[min(current.page, l.pages.count - 1)].start
  }
  private var pos: Int? { at.flatMap { layouts[current.chapter]?.ext(of: $0) } }

  private func save() {
    guard chapters.indices.contains(current.chapter) else { return }
    guard let p = pos ?? pendingPos else { return }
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

  /// 切到背景前馬上存
  func flush() {
    if closed || !moved { return }
    saveTask?.cancel()
    AppState.shared.saveProgress(book)
  }

  func close() {
    if closed { return }
    closed = true
    generation += 1
    stopAuto()
    preloadTask?.cancel()
    watch = nil
    ear = nil
    let aloud = ReadAloud.shared
    aloud.readers -= 1
    if aloud.active, let b = aloud.book {
      // 離開後繼續唸：閱讀統計改由朗讀接手
      ReadingStats.shared.start(b)
      ReadingStats.shared.setPlaying(!aloud.paused)
      if aloud.isBook(book) { moved = false }
    } else { ReadingStats.shared.stop() }
    saveTask?.cancel()
    if moved { AppState.shared.saveProgress(book) }
    UIApplication.shared.isIdleTimerDisabled = false
  }

  /// 重抓這一章
  func reloadChapter(forget: Bool = true) {
    guard chapters.indices.contains(current.chapter) else { return }
    let i = current.chapter
    pendingPos = pos
    Task {
      if forget { await ChapterStore.shared.forget(book, chapters[i]) }
      drop()
      load(i)
      onStyle?(false)
    }
  }

  func changeSource(_ p: Book) {
    menu = false
    busy = true
    Task {
      defer { busy = false }
      do {
        let old = book
        var o = old
        o.durChapterTitle = chapters.indices.contains(current.chapter) ? chapters[current.chapter].title : old.durChapterTitle
        o.durChapterIndex = current.chapter
        let s = AppState.shared.source(p.origin)
        let (n, toc) = try await ChangeSource.move(o, to: p, s)
        saveTask?.cancel()
        AppState.shared.replaceBook(old, n)
        book = n
        source = s
        chapters = toc
        drop()
        open(n.durChapterIndex, ext: n.durChapterPos)
        AppState.shared.show("已換到「\(n.originName)」")
      } catch { AppState.shared.show("換源失敗：\(error.localizedDescription)") }
    }
  }

  // MARK: 替換章節

  func patched(_ i: Int) -> Bool { chapters.indices.contains(i) && ChapterPatches.replacement(book, chapters[i]) != nil }
  // MARK: 翻譯

  /// 先看原文，翻好再換上；下一章也先翻
  private func translate(_ i: Int, _ src: [String]) {
    let near = i == current.chapter || i == current.chapter + 1 && Prefs.shared.bool("novelTransPreload")
    guard translate, near, !closed, chapters.indices.contains(i), transJobs.insert(i).inserted else { return }
    let b = book, c = chapters[i], g = generation
    if i == current.chapter { transStep = (0, 1) }
    Task {
      var failed: Error?
      do { _ = try await NovelTrans.run(b, c, src) { n, all in Task { @MainActor in if self.current.chapter == i, self.transJobs.contains(i) { self.transStep = (n, all) } } } } catch { failed = error }
      transJobs.remove(i)
      if i == current.chapter || transJobs.isEmpty { transStep = nil }
      guard !closed, translate, g == generation else { return }
      if let failed {
        if i == current.chapter { AppState.shared.show("翻譯失敗：\(failed.localizedDescription)") }
        return
      }
      guard let old = layouts[i] else { return }
      if i == current.chapter { pendingShare = Double(at ?? 0) / Double(max(old.length, 1)) }
      layouts[i] = nil
      load(i, preload: i != current.chapter)
    }
  }
  func setTranslate(_ on: Bool) {
    translate = on
    NovelTrans.set(book, on)
    retranslate()
  }
  /// 換引擎、換顯示方式
  func retranslate() {
    guard chapters.indices.contains(current.chapter) else { return }
    if let l = layouts[current.chapter] { pendingShare = Double(at ?? 0) / Double(max(l.length, 1)) }
    transJobs = []
    transStep = nil
    titles = [:]
    todo = [:]
    drop()
    load(current.chapter)
    onStyle?(false)
  }

  func toggleOriginal() {
    original.toggle()
    drop()
    pendingPos = 0
    load(current.chapter)
    onStyle?(false)
    AppState.shared.show(original ? "已切回書源原版" : "已切回未刪減替換版")
  }
  /// 目錄變了（插入章節、重新拆章）：盡量回到同一章
  func retoc(_ l: [BookChapter]) {
    guard !l.isEmpty else { return }
    let c = chapters.indices.contains(current.chapter) ? chapters[current.chapter] : nil
    let i = l.firstIndex { $0.url == c?.url } ?? l.firstIndex { $0.title == c?.title } ?? min(current.chapter, l.count - 1)
    chapters = l
    book.totalChapters = l.count
    original = false
    drop()
    open(i)
  }
  func resplit() {
    TxtRulePicker.show { [self] r in
      var b = book
      Task {
        do {
          let toc = try await Task.detached { () throws -> ([BookChapter], Book) in
            let l = try LocalBook.resplit(&b, r)
            return (l, b)
          }.value
          await ChapterStore.shared.dropMemory()
          book.lastChapter = toc.1.lastChapter
          AppState.shared.show("已重新拆成 \(toc.0.count) 章")
          retoc(toc.0)
        } catch { AppState.shared.show("重新拆章失敗：\(error.localizedDescription)") }
      }
    }
  }

  // MARK: 書籤

  /// 目前畫面在正式版正文裡的範圍
  private var range: Range<Int>? {
    guard let l = layouts[current.chapter], let a = at else { return nil }
    let from = l.ext(of: a)
    if mode == .scroll { return from..<(from + 300) }
    let n = current.page + spread
    return from..<max(n < l.pages.count ? l.ext(of: l.pages[n].start) : Int.max, from + 1)
  }
  private func remark() {
    let m = range.flatMap { Bookmarks.shared.inRange(book.bookUrl, current.chapter, $0) }
    if m != mark { mark = m }
    onMark?()
  }
  func toggleMark() {
    if let m = mark {
      Bookmarks.shared.remove(m.id)
      AppState.shared.show("已移除書籤")
    } else {
      guard let l = layouts[current.chapter], let a = at, l.length > 0 else { return }
      let n = current.page + spread, b = mode == .scroll ? a + 300 : n < l.pages.count ? l.pages[n].start : l.length
      addMark(at: a, l.string(NSRange(location: a, length: max(b - a, 0))))
    }
    remark()
  }
  func addMark(at p: Int, _ text: String) {
    guard let l = layouts[current.chapter] else { return }
    let key = book.origin == WebReader.origin ? chapters[current.chapter].title : title(current.chapter)
    Bookmarks.shared.add(book, chapter: current.chapter, title: key, pos: l.ext(of: p), text: text)
    AppState.shared.show("已加書籤")
    remark()
  }

  /// 目前這章看到這一頁為止的字，後面的不算
  var readSoFar: String {
    guard let l = layouts[current.chapter], let a = at, l.length > 0 else { return "" }
    let n = current.page + spread, e = mode == .scroll ? a + 300 : n < l.pages.count ? l.pages[n].start : l.length
    return l.text.substring(to: min(max(e, 0), l.length)).replacingOccurrences(of: "\u{FFFC}", with: "")
  }

  // MARK: 朗讀

  /// 從目前這頁、或指定的字開始唸
  func speak(from p: Int? = nil) {
    guard let l = layouts[current.chapter] else { return }
    stopAuto()
    menu = false
    detached = false
    let a = ReadAloud.shared, e = l.ext(of: p ?? at ?? 0)
    if speaking, a.chapter == current.chapter, !a.loading { a.restart(at: e) } else { a.start(book, source, chapters, current.chapter, from: e) }
  }
  func detach() { if speaking, !detached { detached = true } }
  /// 回到朗讀處
  func reattach() {
    detached = false
    spokenAt = nil
    hear()
  }

  func left() { leftAt = Date() }
  /// 在背景時朗讀停住了就讓使用者能把紀錄傳出來
  func returned() {
    let a = ReadAloud.shared
    guard let l = leftAt else { return }
    leftAt = nil
    if !speaking || a.paused || -l.timeIntervalSinceNow < 25 || -a.progressAt.timeIntervalSinceNow < 40 { return }
    Dialog.show("朗讀在背景停住了", actions: [Dialog.Action(title: "關閉"), Dialog.Action(title: "複製紀錄", filled: true) {
      UIPasteboard.general.string = Log.all.joined(separator: "\n")
      Overlay.toast(tr("已複製朗讀紀錄"))
    }]) { Text(tr("剛才切到背景後朗讀沒有繼續。按「複製紀錄」後貼給開發者，就能找出原因。")).fs(14).lineSpacing(5) }
  }

  /// 朗讀狀態變了：跟著換章、翻頁、重畫高亮
  private func hear() {
    let a = ReadAloud.shared, on = a.isBook(book)
    if on != speaking {
      speaking = on
      detached = false
    }
    guard on else {
      if spoken != nil || spokenAt != nil {
        spoken = nil
        spokenAt = nil
        onSpeak?()
      }
      return
    }
    if a.loading { return }
    let h = a.highlight
    if h == spokenAt, a.chapter == spokenChapter { return }
    spokenAt = h
    spokenChapter = a.chapter
    if a.chapter != current.chapter, !detached, chapters.indices.contains(a.chapter) { open(a.chapter, ext: h?.lowerBound ?? 0, count: false) }
    locate()
    onSpeak?()
    if !detached, a.chapter == current.chapter, let s = spoken { follow(s.location) }
  }
  private func locate() {
    guard speaking, spokenChapter == current.chapter, let h = spokenAt, let l = layouts[current.chapter] else { return spoken = nil }
    let s = l.pos(ofExt: h.lowerBound), e = l.pos(ofExt: h.upperBound)
    spoken = e > s ? NSRange(location: s, length: e - s) : nil
  }
  private func follow(_ p: Int) {
    guard let l = layouts[current.chapter] else { return }
    if mode == .scroll {
      onFollow?(p)
      return
    }
    let k = screen(l.page(at: p))
    if k == current.page { return }
    current = PageRef(chapter: current.chapter, page: k)
    onJump?(current)
    save()
    remark()
  }

  // MARK: 自動閱讀

  func toggleAuto() { auto ? stopAuto() : startAuto() }
  func startAuto() {
    if speaking { return AppState.shared.show("朗讀中不能自動閱讀") }
    autoTimer?.invalidate()
    auto = true
    menu = false
    if mode == .scroll {
      var last = CACurrentMediaTime()
      autoTimer = .scheduledTimer(withTimeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self else { return }
          let now = CACurrentMediaTime(), dt = min(now - last, 0.1)
          last = now
          if self.menu || self.layouts[self.current.chapter] == nil || Overlay.covered { return }
          if self.onScroll?(Prefs.shared.num("autoScrollSpeed") * dt) == false {
            if self.current.chapter + 1 < self.chapters.count { self.open(self.current.chapter + 1) } else { self.stopAuto() }
          }
        }
      }
    } else {
      autoTimer = .scheduledTimer(withTimeInterval: min(max(Prefs.shared.num("autoReadSec").rounded(), 3), 60), repeats: true) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, !self.menu, self.layouts[self.current.chapter] != nil, !Overlay.covered else { return }
          if self.after(self.current) == nil { self.stopAuto() } else { self.onTurn?(true) }
        }
      }
    }
  }
  func stopAuto() {
    autoTimer?.invalidate()
    autoTimer = nil
    if auto { auto = false }
  }
}
