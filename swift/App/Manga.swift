import Combine
import SwiftUI
import UIKit

/// 小說和漫畫共用的入口：漫畫書源送來文字時自動換成小說閱讀器
@MainActor
func closeReader(_ b: Book) {
  Nav.pop()
  DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { askAddToShelf(b) }
}

struct BookScreen: View {
  let target: ReaderTarget
  @State private var novel: Bool
  /// PDF 用文件模式
  @State private var pdf: Bool
  init(target: ReaderTarget) {
    self.target = target
    let p = LocalBook.isPDF(target.book)
    _pdf = State(initialValue: p && !PDFScreen.isManga(target.book))
    _novel = State(initialValue: !p && target.book.type != 2)
  }
  var body: some View {
    if target.book.type == 1 { AudioScreen(target: target) } else if target.book.type == 4 { VideoScreen(target: target) } else if pdf { PDFScreen(book: target.book) { pdf = false } } else if novel { ReaderScreen(target: target) } else {
      MangaScreen(target: target) { b in
        var n = b
        n.type = 0
        AppState.shared.updateType(n)
        novel = true
      } toPDF: { pdf = true }
    }
  }
}

/// 解碼好的圖：記憶體快取，同一張同時只解一次
@MainActor
enum PictureCache {
  private static let cache: NSCache<NSString, Picture> = {
    let c = NSCache<NSString, Picture>()
    c.totalCostLimit = 220 << 20
    return c
  }()
  private static var running: [String: Task<Picture, Error>] = [:]
  /// 解過一次就記得比例，捲動時不用再等
  static var aspects: [String: CGFloat] = [:]

  static func key(_ r: ImageRef, _ b: Book) -> String { !r.url.hasPrefix("http") ? b.id + r.url : r.url + (r.process ?? "") }
  static func cached(_ r: ImageRef, _ b: Book) -> Picture? { cache.object(forKey: key(r, b) as NSString) }

  static func load(_ r: ImageRef, _ b: Book) async throws -> Picture {
    let k = key(r, b)
    if let p = cache.object(forKey: k as NSString) { return p }
    if let t = running[k] { return try await t.value }
    let w = UIScreen.main.bounds.width * UIScreen.main.scale * 1.5
    let t = Task.detached(priority: .userInitiated) { () throws -> Picture in
      let d = try await Pictures.shared.data(r, b)
      let t0 = Date()
      guard let p = Pictures.decode(d, maxWidth: w) else { throw AppError("這張圖的格式打不開") }
      Perf.add("漫畫圖片解碼", t0)
      return p
    }
    running[k] = t
    defer { running[k] = nil }
    let p = try await t.value
    aspects[k] = p.aspect
    cache.setObject(p, forKey: k as NSString, cost: p.cost)
    return p
  }
  /// 辨識文字用的整張圖
  static func whole(_ r: ImageRef, _ b: Book) async throws -> CGImage {
    let p = try await load(r, b)
    if p.slices.count == 1 { return p.slices[0] }
    guard let c = CGContext(data: nil, width: p.width, height: p.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw AppError("圖片太大") }
    var y = p.height
    for s in p.slices {
      y -= s.height
      c.draw(s, in: CGRect(x: 0, y: y, width: p.width, height: s.height))
    }
    guard let i = c.makeImage() else { throw AppError("圖片太大") }
    return i
  }
}

@MainActor
final class MangaModel: ObservableObject {
  enum Mode: String, CaseIterable, Identifiable {
    case scroll, ltr, rtl, curl, curl_rtl
    var id: String { rawValue }
    var name: String {
      switch self {
      case .scroll: return "上下捲動"
      case .ltr: return "滑動（左→右）"
      case .rtl: return "滑動（右→左）"
      case .curl: return "仿真（左→右）"
      case .curl_rtl: return "仿真（右→左）"
      }
    }
    static func make(_ style: String, _ rtl: Bool) -> Mode { style == "scroll" ? .scroll : style == "curl" ? (rtl ? .curl_rtl : .curl) : rtl ? .rtl : .ltr }
    var style: String { self == .scroll ? "scroll" : curls ? "curl" : "slide" }
    var curls: Bool { self == .curl || self == .curl_rtl }
    var reversed: Bool { self == .rtl || self == .curl_rtl }
  }

  @Published private(set) var book: Book
  @Published private(set) var chapters: [BookChapter] = []
  @Published private(set) var current: PageRef
  @Published private(set) var fatal: String?
  @Published private(set) var isNovel = false
  @Published var menu = false
  @Published private(set) var mode: Mode
  @Published private(set) var locked: Bool
  /// iPad 橫放
  @Published var wide = false
  @Published var auto = false { didSet { if auto != oldValue { onAuto?(auto) } } }
  @Published private(set) var busy = false
  /// 即時翻譯；看譯文還是原文
  @Published private(set) var translate = false
  @Published private(set) var translated = true

  private(set) var pages: [Int: [ImageRef]] = [:]
  private(set) var errors: [Int: String] = [:]
  private var loading: Set<Int> = []
  private var source: BookSource?
  private var saveTask: Task<Void, Never>?
  private var moved: Bool
  private var opened: Date?

  var onReady: ((Int) -> Void)?
  var onMode: (() -> Void)?
  var onJump: ((PageRef) -> Void)?
  var onAuto: ((Bool) -> Void)?
  var isPDF: Bool { LocalBook.isPDF(book) }
  static var autoNext: Bool { Prefs.shared.string("mangaChapterMode") != "manual" }
  static var spreadOn: Bool { Prefs.shared.value("mangaSpread") as? Bool ?? true }
  static var speed: Double { (Prefs.shared.value("mangaAutoSpeed") as? NSNumber)?.doubleValue ?? 80 }
  /// 一個畫面幾張圖
  var step: Int { mode != .scroll && wide && Self.spreadOn ? 2 : 1 }

  init(_ t: ReaderTarget) {
    book = t.book
    moved = t.chosen
    opened = t.tapped
    source = AppState.shared.source(t.book.origin)
    current = PageRef(chapter: t.book.durChapterIndex, page: t.book.durChapterPos)
    let own = (Backup.value("mangaBookModes") as? [String: Any]).flatMap { Mode(rawValue: JSON.text($0[t.book.bookUrl])) }
    locked = own != nil
    mode = own ?? Mode(rawValue: Backup.setting("mangaMode")) ?? .scroll
    UIApplication.shared.isIdleTimerDisabled = true
    Task { await start() }
  }

  private func start() async {
    let b = book
    ReadingStats.shared.start(b)
    var list = await Task.detached(priority: .userInitiated) { ChapterStore.loadToc(b) }.value
    if list == nil {
      do {
        let (n, l) = try await BookLoader.update(b, source, on: .reader)
        book.tocUrl = n.tocUrl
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
    // 其他裝置讀得比較後面就跳過去；已經開始翻就不打擾
    guard AppState.syncOn, AppState.shared.books.contains(where: { $0.id == b.id }), let dav = WebDAV.saved,
      let n = try? await dav.pull(book), !moved, list.indices.contains(n.durChapterIndex)
    else { return }
    let r = PageRef(chapter: n.durChapterIndex, page: n.durChapterPos)
    if r == current { return }
    book = n
    current = r
    load(r.chapter)
    onJump?(r)
    AppState.shared.show("已跳到其他裝置的進度")
  }

  func load(_ i: Int) {
    guard chapters.indices.contains(i), pages[i] == nil, !loading.contains(i) else { return }
    loading.insert(i)
    errors[i] = nil
    let b = book, list = chapters, s = source
    let w: ScriptWorker = i == current.chapter ? .reader : .preload
    Task {
      do {
        switch try await ChapterStore.shared.manga(b, s, list, i, on: w) {
        case .images(let l): pages[i] = l
        case .text:
          if i == current.chapter { isNovel = true }
          return
        }
      } catch { errors[i] = error.localizedDescription }
      loading.remove(i)
      if i == chapters.count - 1, pages[i] != nil, book.origin == WebReader.origin, book.tocUrl.isEmpty { extend() }
      if i == current.chapter, let l = pages[i] {
        current.page = min(max(current.page, 0), l.count - 1)
        prefetch()
      }
      onReady?(i)
    }
  }

  private var extending = false
  /// 沒有目錄的網頁漫畫：沿著「下一話」接下去
  private func extend() {
    if extending { return }
    extending = true
    let l = chapters, b = book
    Task {
      defer { extending = false }
      guard let c = await Task.detached(operation: { await WebManga.extend(l) }).value, chapters.count == l.count else { return }
      chapters.append(c)
      book.totalChapters = chapters.count
      book.lastChapter = c.title
      ChapterStore.saveToc(b, chapters)
      onReady?(l.count - 1)
    }
  }

  func retry(_ i: Int) {
    errors[i] = nil
    load(i)
  }
  func isLoading(_ i: Int) -> Bool { loading.contains(i) }

  func image(_ r: PageRef) -> ImageRef? { pages[r.chapter].flatMap { $0.indices.contains(r.page) ? $0[r.page] : nil } }

  func shown() {
    if let o = opened {
      Perf.add("漫畫開書到看到圖", o)
      opened = nil
    }
  }

  // MARK: 翻頁

  /// 一話排成幾格；雙頁時補成偶數
  func slots(_ c: Int) -> Int? { pages[c].map { step == 2 ? $0.count + $0.count % 2 : $0.count } }
  /// 手動換話或最後一話時，後面多一個結尾頁
  private func hasEnd(_ c: Int) -> Bool { !Self.autoNext || c + 1 >= chapters.count }

  /// 前後 [by] 格；[strict] 時隔壁話還沒載好就先不給翻
  func near(_ r: PageRef, _ forward: Bool, by: Int, strict: Bool = false) -> PageRef? {
    if forward {
      guard let n = slots(r.chapter), r.page != PageRef.last else { return nil }
      if r.page + by < n + (hasEnd(r.chapter) ? step : 0) { return PageRef(chapter: r.chapter, page: r.page + by) }
      if hasEnd(r.chapter) || (strict && pages[r.chapter + 1] == nil) { return nil }
      return PageRef(chapter: r.chapter + 1, page: 0)
    }
    if r.page == PageRef.last { return nil }
    if r.page >= by { return PageRef(chapter: r.chapter, page: r.page - by) }
    guard r.chapter > 0 else { return nil }
    if let n = slots(r.chapter - 1) { return PageRef(chapter: r.chapter - 1, page: max(n - by, 0)) }
    return strict ? nil : PageRef(chapter: r.chapter - 1, page: PageRef.last)
  }

  func commit(_ r: PageRef) {
    var r = r
    if let n = pages[r.chapter]?.count, r.page != PageRef.last { r.page = min(r.page, max(n - 1, 0)) }
    if r == current { return }
    moved = true
    if r.chapter != current.chapter { ReadingStats.shared.chapter() } else { ReadingStats.shared.page() }
    current = r
    load(r.chapter)
    prefetch()
    save()
    preTranslate()
  }

  /// 後面幾頁先抓好；快到底就先載下一話
  private func prefetch() {
    guard let l = pages[current.chapter], current.page != PageRef.last else { return }
    let b = book
    var next: [ImageRef] = []
    for k in 1...5 {
      if current.page + k < l.count { next.append(l[current.page + k]) } else if let n = pages[current.chapter + 1], n.indices.contains(current.page + k - l.count) { next.append(n[current.page + k - l.count]) }
    }
    if current.page + 6 >= l.count { load(current.chapter + 1) }
    if current.page < 2 { load(current.chapter - 1) }
    for (k, r) in next.enumerated() {
      Task(priority: .utility) {
        if k < 2 { _ = try? await PictureCache.load(r, b) } else { _ = try? await Pictures.shared.data(r, b) }
      }
    }
  }

  func jump(_ chapter: Int, page: Int = 0) {
    guard chapters.indices.contains(chapter) else { return }
    let r = PageRef(chapter: chapter, page: pages[chapter].map { min(page, $0.count - 1) } ?? page)
    commit(r)
    onJump?(r)
  }

  /// 固定只套用在這本書，其他書跟著共用設定
  func set(_ m: Mode, locked l: Bool) {
    var map = Backup.value("mangaBookModes") as? [String: Any] ?? [:]
    map[book.bookUrl] = l ? m.rawValue : nil
    if l || locked { Backup.set("mangaBookModes", map) }
    if !l { Backup.set("mangaMode", m.rawValue) }
    locked = l
    if m != mode {
      auto = false
      mode = m
      onMode?()
    }
  }
  func toggleLock() {
    if !locked {
      set(mode, locked: true)
      return AppState.shared.show("已為本書固定「\(mode.name)」")
    }
    var map = Backup.value("mangaBookModes") as? [String: Any] ?? [:]
    map[book.bookUrl] = nil
    Backup.set("mangaBookModes", map)
    set(Mode(rawValue: Backup.setting("mangaMode")) ?? .scroll, locked: false)
    AppState.shared.show("已取消固定，改為跟隨全域翻頁模式")
  }

  func changeSource(_ p: Book) {
    busy = true
    Task {
      defer { busy = false }
      do {
        let old = book, s = AppState.shared.source(p.origin)
        var o = old
        o.durChapterTitle = chapters.indices.contains(current.chapter) ? chapters[current.chapter].title : old.durChapterTitle
        o.durChapterIndex = current.chapter
        let (n, toc) = try await ChangeSource.move(o, to: p, s)
        saveTask?.cancel()
        AppState.shared.replaceBook(old, n)
        var map = Backup.value("mangaBookModes") as? [String: Any] ?? [:]
        if old.bookUrl != n.bookUrl, let v = map[old.bookUrl] {
          map[n.bookUrl] = v
          Backup.set("mangaBookModes", map)
        }
        book = n
        source = s
        chapters = toc
        pages = [:]
        errors = [:]
        loading = []
        current = PageRef(chapter: min(max(n.durChapterIndex, 0), toc.count - 1), page: n.durChapterPos)
        load(current.chapter)
        onJump?(current)
        AppState.shared.show("已換到「\(n.originName)」")
      } catch { AppState.shared.show("換源失敗：\(error.localizedDescription)") }
    }
  }

  // MARK: 翻譯

  func toggleTranslate() {
    translate.toggle()
    if translate {
      translated = true
      AppState.shared.show("已開啟即時翻譯（\(MangaTrans.summary)）")
    } else { MangaTranslator.shared.cancel() }
    push()
    preTranslate()
  }
  func toggleShown() {
    translated.toggle()
    push()
  }
  private func push() {
    MangaTr.on = translate
    MangaTr.shown = translated
    NotificationCenter.default.post(name: MangaTranslator.changed, object: nil)
  }
  private func preTranslate() {
    guard translate, MangaTrans.preload, let l = pages[current.chapter], current.page != PageRef.last else { return }
    for k in [current.page + 1, current.page + 2] where l.indices.contains(k) { MangaTr.go(l[k], book) }
  }
  func translateChapter() {
    let t = MangaTranslator.shared
    if t.progress != nil {
      t.cancel()
      return AppState.shared.show("已停止整話翻譯")
    }
    guard let l = pages[current.chapter] else { return }
    translated = true
    push()
    let b = book
    t.chapter(b.bookUrl, l.map { r in (r.url, { try await PictureCache.whole(r, b) }) })
  }

  private func save() {
    guard chapters.indices.contains(current.chapter), current.page != PageRef.last else { return }
    book.durChapterIndex = current.chapter
    book.durChapterPos = current.page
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
    auto = false
    MangaTr.on = false
    MangaTranslator.shared.cancel()
    LocalModels.shared.unload()
    UIApplication.shared.isIdleTimerDisabled = false
  }
}

// MARK: - 圖片元件

/// 背景跟著日夜：白天用配色底色，夜間全黑
enum MangaLook {
  static let bg = UIColor { $0.userInterfaceStyle == .dark ? .black : CS(.current, dark: false).bg.ui }
  static let fg = UIColor { $0.userInterfaceStyle == .dark ? .white : CS(.current, dark: false).ink.ui }
  static let dim = UIColor { ($0.userInterfaceStyle == .dark ? UIColor.white : CS(.current, dark: false).ink.ui).withAlphaComponent(0.5) }
  static let accent = UIColor { CS(.current, dark: $0.userInterfaceStyle == .dark).accent.ui }
}

/// 直接把切好的圖段貼在圖層上
final class PictureView: UIView {
  private var parts: [CALayer] = []
  var picture: Picture? {
    didSet {
      if picture === oldValue { return }
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      parts.forEach { $0.removeFromSuperlayer() }
      parts = (picture?.slices ?? []).enumerated().map { k, i in
        let l = CALayer()
        l.contents = i
        l.minificationFilter = .trilinear
        // 墊在最下面，譯文才不會被蓋住
        layer.insertSublayer(l, at: UInt32(k))
        return l
      }
      place()
      CATransaction.commit()
    }
  }
  private func place() {
    guard let p = picture else { return }
    var y: CGFloat = 0
    for (l, i) in zip(parts, p.slices) {
      let h = bounds.height * CGFloat(i.height) / CGFloat(p.height)
      l.frame = CGRect(x: 0, y: y, width: bounds.width, height: h)
      y += h
    }
  }
  override func layoutSubviews() {
    super.layoutSubviews()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    place()
    CATransaction.commit()
  }
}

/// 灰色的圈，下載多少填多少；網站沒給大小才轉
final class LoadRing: UIView {
  private let track = CAShapeLayer(), fill = CAShapeLayer()
  private var link: CADisplayLink?
  private var url = "", since = Date()
  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    isHidden = true
    for l in [track, fill] {
      l.fillColor = nil
      l.lineWidth = 3
      layer.addSublayer(l)
    }
    fill.lineCap = .round
    fill.strokeEnd = 0
  }
  required init?(coder: NSCoder) { fatalError() }
  override var intrinsicContentSize: CGSize { CGSize(width: 30, height: 30) }
  override func layoutSubviews() {
    super.layoutSubviews()
    let p = UIBezierPath(arcCenter: .zero, radius: 13, startAngle: -.pi / 2, endAngle: .pi * 1.5, clockwise: true).cgPath
    for l in [track, fill] {
      l.path = p
      l.position = CGPoint(x: bounds.midX, y: bounds.midY)
    }
  }
  func start(_ u: String) {
    track.strokeColor = UIColor.gray.withAlphaComponent(0.28).cgColor
    fill.strokeColor = MangaLook.accent.cgColor
    url = u
    since = Date()
    put(0, 0)
    isHidden = false
    if link == nil, window != nil { run() }
  }
  func stop() {
    isHidden = true
    link?.invalidate()
    link = nil
  }
  private func run() {
    final class Aim: NSObject {
      weak var v: LoadRing?
      @objc func tick() { v?.tick() }
    }
    let a = Aim()
    a.v = self
    link = CADisplayLink(target: a, selector: #selector(Aim.tick))
    link?.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 60, preferred: 30)
    link?.add(to: .main, forMode: .common)
  }
  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window == nil {
      link?.invalidate()
      link = nil
    } else if !isHidden, link == nil { run() }
  }
  private func put(_ v: CGFloat, _ angle: CGFloat) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    fill.strokeEnd = v
    fill.transform = CATransform3DMakeRotation(angle, 0, 0, 1)
    CATransaction.commit()
  }
  private func tick() {
    let t = Date().timeIntervalSince(since)
    if let v = PictureProgress.get(url), v > 0 {
      let now = fill.strokeEnd
      // 慢慢補上，不要一格一格跳
      put(now + (CGFloat(v) - now) * 0.35, 0)
    } else if t > 1.2 { put(0.22, CGFloat(t.truncatingRemainder(dividingBy: 1)) * 2 * .pi) }
  }
}

/// 圖片加上載入中與重試；捲動和翻頁共用
class PictureHost: UIView, UIGestureRecognizerDelegate {
  let image = PictureView()
  private let spinner = LoadRing()
  private let retry = UIButton(type: .system)
  private var task: Task<Void, Never>?
  private var action: (() -> Void)?
  var onLoad: ((Picture) -> Void)?
  private let bubbles = BubbleView()
  private var ref: ImageRef?, book: Book?

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(image)
    bubbles.frame = image.bounds
    bubbles.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    image.addSubview(bubbles)
    bubbles.pill.addAction(UIAction { [weak self] _ in
      guard let self, let ref, let book else { return }
      AppState.shared.show(MangaTranslator.shared.error(book.bookUrl, ref.url) ?? "")
      MangaTr.go(ref, book, force: true)
    }, for: .touchUpInside)
    addSubview(bubbles.pill)
    let hold = UILongPressGestureRecognizer(target: self, action: #selector(held))
    hold.delegate = self
    addGestureRecognizer(hold)
    NotificationCenter.default.addObserver(forName: MangaTranslator.changed, object: nil, queue: .main) { [weak self] n in
      let u = n.object as? String
      MainActor.assumeIsolated {
        guard let self, u == nil || u == self.ref?.url else { return }
        self.overlay()
      }
    }
    retry.titleLabel?.numberOfLines = 0
    retry.titleLabel?.textAlignment = .center
    retry.isHidden = true
    retry.addAction(UIAction { [weak self] _ in self?.action?() }, for: .touchUpInside)
    for v in [spinner, retry] as [UIView] {
      v.translatesAutoresizingMaskIntoConstraints = false
      addSubview(v)
      NSLayoutConstraint.activate([
        v.centerXAnchor.constraint(equalTo: centerXAnchor), v.centerYAnchor.constraint(equalTo: centerYAnchor),
        v.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -60),
      ])
    }
  }
  required init?(coder: NSCoder) { fatalError() }

  /// 長按譯文：看原文、重翻、改、藏
  @objc private func held(_ g: UILongPressGestureRecognizer) {
    guard g.state == .began, let ref, let book, let i = bubbles.index(g.location(in: bubbles)) else { return }
    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    Sheet.show(0.6) { BubbleSheet(book: book.bookUrl, url: ref.url, at: i) }
  }
  override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
    g is UILongPressGestureRecognizer ? MangaTr.on && MangaTr.shown && bubbles.index(g.location(in: bubbles)) != nil : super.gestureRecognizerShouldBegin(g)
  }
  /// 譯文蓋在圖上
  private func overlay() {
    guard MangaTr.on, let ref, let book, image.picture != nil else { return bubbles.reset() }
    let t = MangaTranslator.shared, l = t.peek(book.bookUrl, ref.url), e = t.error(book.bookUrl, ref.url)
    if l == nil, e == nil, !t.busy(book.bookUrl, ref.url) { MangaTr.go(ref, book) }
    bubbles.show(MangaTr.shown ? l ?? [] : [], l == nil ? (e == nil ? .busy : .failed) : .none)
    setNeedsLayout()
  }
  override func layoutSubviews() {
    super.layoutSubviews()
    let z = bubbles.pill.intrinsicContentSize
    bubbles.pill.frame = CGRect(x: image.frame.maxX - z.width - 10, y: max(image.frame.minY, 0) + 10, width: z.width, height: z.height)
  }

  func clear() {
    ref = nil
    bubbles.reset()
    task?.cancel()
    task = nil
    image.picture = nil
    retry.isHidden = true
    spinner.stop()
  }
  func wait() {
    retry.isHidden = true
    spinner.start(ref?.url ?? "")
  }
  func fail(_ m: String, _ f: @escaping () -> Void) {
    spinner.stop()
    action = f
    retry.setTitle(m + "\n\n點這裡重試", for: .normal)
    retry.isHidden = false
  }

  func show(_ r: ImageRef, _ b: Book) {
    ref = r
    book = b
    task?.cancel()
    if let p = PictureCache.cached(r, b) { return set(p) }
    image.picture = nil
    wait()
    task = Task { [weak self] in
      do {
        let p = try await PictureCache.load(r, b)
        if !Task.isCancelled { self?.set(p) }
      } catch {
        if !Task.isCancelled { self?.fail(error.localizedDescription) { self?.show(r, b) } }
      }
    }
  }
  private func set(_ p: Picture) {
    spinner.stop()
    retry.isHidden = true
    image.picture = p
    onLoad?(p)
    overlay()
  }
}

/// 一話的結尾：手動換話的按鈕、載入中、已經是最後一話
final class MangaEnd: UIView {
  private let label = UILabel(), button = UIButton(configuration: .filled()), stack = UIStackView()
  private var action: (() -> Void)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    label.font = .systemFont(ofSize: 14)
    label.textColor = MangaLook.dim
    label.textAlignment = .center
    label.numberOfLines = 0
    button.configuration?.cornerStyle = .capsule
    button.configuration?.contentInsets = .init(top: 12, leading: 24, bottom: 12, trailing: 24)
    button.configuration?.titleLineBreakMode = .byTruncatingTail
    button.tintColor = MangaLook.accent
    button.addAction(UIAction { [weak self] _ in self?.action?() }, for: .touchUpInside)
    stack.axis = .vertical
    stack.alignment = .center
    stack.spacing = 12
    stack.addArrangedSubview(label)
    stack.addArrangedSubview(button)
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.centerXAnchor.constraint(equalTo: centerXAnchor), stack.centerYAnchor.constraint(equalTo: centerYAnchor), stack.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -48),
    ])
  }
  required init?(coder: NSCoder) { fatalError() }

  func set(_ m: MangaModel, after c: Int) {
    let n = c + 1
    func put(_ t: String, _ b: String? = nil, _ f: @escaping () -> Void = {}) {
      label.text = tr(t)
      button.isHidden = b == nil
      button.configuration?.title = b.map(tr)
      action = f
    }
    if n >= m.chapters.count { put("已經是最後一話") } else if !MangaModel.autoNext {
      put("本話完", "下一話：" + m.chapters[n].title) { m.jump(n) }
    } else if let e = m.errors[n] { put(e, "重試") { m.retry(n) } } else { put("載入下一話…") }
  }
}

// MARK: - 翻頁

/// 一個畫面：一張圖，或並排兩張（一起縮放）；仿真雙頁時每側一個，圖靠向書縫
final class MangaPageController: UIViewController, UIScrollViewDelegate {
  private let model: MangaModel
  /// 第一格
  var ref: PageRef
  private let two: Bool, side: CGFloat
  /// 紙的背面：同一張圖反過來，淡淡透出來
  let back: Bool
  private let scroll = UIScrollView(), box = UIView(), end = MangaEnd()
  private var hosts: [PictureHost] = []
  private var size = CGSize.zero

  /// [side]：圖在格子裡靠左 0、置中 0.5、靠右 1
  init(_ m: MangaModel, _ r: PageRef, two: Bool = false, side: CGFloat = 0.5, back: Bool = false) {
    model = m
    ref = r
    self.two = two
    self.side = side
    self.back = back
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { fatalError() }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = MangaLook.bg
    scroll.frame = view.bounds
    scroll.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    scroll.delegate = self
    scroll.maximumZoomScale = 4
    scroll.showsVerticalScrollIndicator = false
    scroll.showsHorizontalScrollIndicator = false
    scroll.contentInsetAdjustmentBehavior = .never
    view.addSubview(scroll)
    if back {
      scroll.transform = CGAffineTransform(scaleX: -1, y: 1)
      scroll.alpha = 0.16
    }
    scroll.addSubview(box)
    for _ in 0..<(two ? 2 : 1) {
      let h = PictureHost()
      h.onLoad = { [weak self] _ in
        self?.fit()
        self?.model.shown()
      }
      box.addSubview(h)
      hosts.append(h)
    }
    box.addSubview(end)
    refresh()
  }

  func refresh() {
    guard isViewLoaded else { return }
    end.isHidden = true
    guard let l = model.pages[ref.chapter], let n = model.slots(ref.chapter) else {
      hosts.forEach { $0.clear() }
      if let e = model.errors[ref.chapter] {
        hosts[0].fail(e) { [weak self] in
          guard let self else { return }
          hosts[0].wait()
          model.retry(ref.chapter)
        }
      } else {
        hosts[0].wait()
        model.load(ref.chapter)
      }
      return
    }
    if ref.page == PageRef.last { ref.page = max(n - (two ? 2 : 1), 0) }
    for (k, h) in hosts.enumerated() {
      let p = ref.page + k
      if l.indices.contains(p) { h.show(l[p], model.book) } else { h.clear() }
    }
    if ref.page >= n, ref.page % model.step == 0 {
      end.isHidden = false
      end.set(model, after: ref.chapter)
    }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    if size != view.bounds.size, scroll.zoomScale == 1 {
      size = view.bounds.size
      fit()
    }
  }

  private func fit() {
    guard scroll.zoomScale == 1, view.bounds.width > 0 else { return }
    let v = view.bounds
    box.frame = v
    end.frame = v
    for (k, h) in hosts.enumerated() {
      // 右到左時第一張在右邊
      let w = v.width / CGFloat(hosts.count), right = two && (k == 0) == model.mode.reversed
      h.frame = CGRect(x: right ? w : 0, y: 0, width: w, height: v.height)
      guard let p = h.image.picture else { continue }
      // 條漫塞進一頁會小到看不見：撐滿寬度，在頁內上下捲
      if !two, side == 0.5, p.aspect > max(3, v.height / max(v.width, 1) * 1.4) {
        h.frame.size.height = v.width * p.aspect
        box.frame = h.frame
      }
      let b = h.bounds, f = min(b.width / CGFloat(p.width), b.height / CGFloat(p.height))
      let s = CGSize(width: CGFloat(p.width) * f, height: CGFloat(p.height) * f)
      h.image.frame = CGRect(x: (b.width - s.width) * (two ? (right ? 0 : 1) : side), y: (b.height - s.height) / 2, width: s.width, height: s.height)
    }
    scroll.contentSize = box.bounds.size
  }

  func viewForZooming(in s: UIScrollView) -> UIView? { box }
  func zoom(_ g: UIGestureRecognizer) {
    if scroll.zoomScale > 1 { return scroll.setZoomScale(1, animated: true) }
    let p = g.location(in: box), z = CGSize(width: view.bounds.width / 2.2, height: view.bounds.height / 2.2)
    scroll.zoom(to: CGRect(x: p.x - z.width / 2, y: p.y - z.height / 2, width: z.width, height: z.height), animated: true)
  }
}

@MainActor
protocol MangaBody: UIViewController {
  func ready(_ i: Int)
  func show(_ r: PageRef)
  func turn(_ forward: Bool)
  func zoom(_ g: UIGestureRecognizer)
}

final class MangaPager: UIViewController, MangaBody, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
  private let model: MangaModel
  private let pager: UIPageViewController
  private var animating = false

  /// 仿真雙頁：左右各一個控制器，書縫在中間
  private let book: Bool

  init(_ m: MangaModel) {
    model = m
    book = m.mode.curls && m.step == 2
    // 右到左時書背在右邊，系統的「上一頁」就是劇情的下一頁
    let spine: UIPageViewController.SpineLocation = book ? .mid : m.mode == .curl_rtl ? .max : .min
    pager = UIPageViewController(transitionStyle: m.mode.curls ? .pageCurl : .scroll, navigationOrientation: .horizontal, options: m.mode.curls ? [.spineLocation: spine.rawValue] : nil)
    pager.isDoubleSided = m.mode.curls
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { fatalError() }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = MangaLook.bg
    pager.dataSource = self
    pager.delegate = self
    for g in pager.gestureRecognizers where g is UITapGestureRecognizer { g.isEnabled = false }
    addChild(pager)
    pager.view.frame = view.bounds
    pager.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.addSubview(pager.view)
    pager.didMove(toParent: self)
    show(model.current)
  }

  /// 畫面上的第一格
  private var visible: MangaPageController? { (pager.viewControllers as? [MangaPageController])?.filter { !$0.back }.min { $0.ref.page < $1.ref.page } }
  private func base(_ r: PageRef) -> PageRef { r.page == PageRef.last ? r : PageRef(chapter: r.chapter, page: r.page - r.page % model.step) }

  /// 從第一格 [r] 開始的一個畫面
  private func screen(_ r: PageRef, back: PageRef? = nil) -> [UIViewController] {
    if !book {
      let p = MangaPageController(model, r, two: model.step == 2)
      return model.mode.curls ? [p, MangaPageController(model, back ?? r, back: true)] : [p]
    }
    let a = r.page == PageRef.last ? 0 : r.page, l = [half(PageRef(chapter: r.chapter, page: a)), half(PageRef(chapter: r.chapter, page: a + 1))]
    return model.mode.reversed ? l.reversed() : l
  }
  private func half(_ r: PageRef) -> MangaPageController { MangaPageController(model, r, side: (r.page % 2 == 0) == model.mode.reversed ? 0 : 1) }

  func show(_ r: PageRef) {
    animating = false
    // 沒有動畫時系統只收正面
    pager.setViewControllers(book ? screen(base(r)) : [screen(base(r))[0]], direction: .forward, animated: false)
  }
  func ready(_ i: Int) {
    let c = model.current, v = visible?.ref, n = model.pages[i]?.count ?? 0
    if i == c.chapter, !animating, v?.chapter == i, (v?.page ?? 0) < n || v?.page == PageRef.last || n == 0 { return show(c) }
    for p in pager.children { (p as? MangaPageController).map { if $0.ref.chapter == i || $0.ref.chapter == i - 1 { $0.refresh() } } }
    // 捲動式的翻頁器會記住旁邊是什麼，重新給一次
    if !model.mode.curls, !animating, abs(i - c.chapter) == 1, v == base(c) { show(c) }
  }

  private func make(_ v: UIViewController, _ forward: Bool) -> UIViewController? {
    guard let v = v as? MangaPageController else { return nil }
    let r = v.ref, sheet = model.mode.curls && !book
    // 正面 → 背面 → 下一張的正面
    if sheet, v.back, !forward { return MangaPageController(model, r) }
    guard let n = model.near(r, forward, by: book ? 1 : model.step, strict: book) else { return nil }
    if sheet, !v.back { return MangaPageController(model, forward ? r : n, back: true) }
    return book ? half(n) : MangaPageController(model, n, two: model.step == 2)
  }
  func pageViewController(_ p: UIPageViewController, viewControllerBefore v: UIViewController) -> UIViewController? { make(v, model.mode.reversed) }
  func pageViewController(_ p: UIPageViewController, viewControllerAfter v: UIViewController) -> UIViewController? { make(v, !model.mode.reversed) }
  func pageViewController(_ p: UIPageViewController, willTransitionTo l: [UIViewController]) {
    animating = true
    if model.menu { model.menu = false }
  }
  func pageViewController(
    _ p: UIPageViewController, didFinishAnimating finished: Bool, previousViewControllers: [UIViewController], transitionCompleted ok: Bool
  ) {
    animating = false
    if ok { settle() }
  }
  private func settle() {
    guard let v = visible else { return }
    v.refresh()
    model.commit(v.ref)
  }

  func turn(_ forward: Bool) {
    guard !animating, let v = visible, let n = model.near(v.ref, forward, by: model.step, strict: book) else { return }
    animating = true
    pager.setViewControllers(screen(n, back: forward ? v.ref : n), direction: forward != model.mode.reversed ? .forward : .reverse, animated: true) { [weak self] _ in
      DispatchQueue.main.async {
        guard let self else { return }
        self.animating = false
        self.settle()
      }
    }
  }
  func zoom(_ g: UIGestureRecognizer) {
    let l = pager.viewControllers as? [MangaPageController] ?? []
    (l.first { $0.view.bounds.contains(g.location(in: $0.view)) } ?? visible)?.zoom(g)
  }
}

// MARK: - 上下捲動

/// 高度一張一張知道；上方的圖載入後變高時，畫面停在原處
private final class StripLayout: UICollectionViewLayout {
  final class Context: UICollectionViewLayoutInvalidationContext {}
  override class var invalidationContextClass: AnyClass { Context.self }
  var heights: [CGFloat] = []
  private(set) var tops: [CGFloat] = [0]

  func rebuild() {
    tops = heights.reduce(into: [0]) { $0.append($0.last! + $1) }
  }
  override var collectionViewContentSize: CGSize { CGSize(width: collectionView?.bounds.width ?? 0, height: tops.last ?? 0) }
  func index(at y: CGFloat) -> Int {
    var a = 0, b = max(heights.count - 1, 0)
    while a < b {
      let m = (a + b + 1) / 2
      if tops[m] <= y { a = m } else { b = m - 1 }
    }
    return a
  }
  override func layoutAttributesForItem(at p: IndexPath) -> UICollectionViewLayoutAttributes? {
    guard heights.indices.contains(p.item) else { return nil }
    let a = UICollectionViewLayoutAttributes(forCellWith: p)
    a.frame = CGRect(x: 0, y: tops[p.item], width: collectionView?.bounds.width ?? 0, height: heights[p.item])
    return a
  }
  override func layoutAttributesForElements(in r: CGRect) -> [UICollectionViewLayoutAttributes]? {
    if heights.isEmpty { return [] }
    return (index(at: r.minY)...index(at: r.maxY)).compactMap { layoutAttributesForItem(at: IndexPath(item: $0, section: 0)) }
  }
}

private final class StripCell: UICollectionViewCell {
  let host = PictureHost(), title = UILabel()
  static let head: CGFloat = 44
  override init(frame: CGRect) {
    super.init(frame: frame)
    title.font = .systemFont(ofSize: 14)
    title.textColor = MangaLook.dim
    title.textAlignment = .center
    contentView.addSubview(title)
    contentView.addSubview(host)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func layoutSubviews() {
    super.layoutSubviews()
    let h = title.text == nil ? 0 : Self.head
    title.frame = CGRect(x: 16, y: 0, width: max(bounds.width - 32, 0), height: h)
    host.frame = CGRect(x: 0, y: h, width: bounds.width, height: max(bounds.height - h, 0))
    host.image.frame = host.bounds
  }
  override func prepareForReuse() {
    super.prepareForReuse()
    title.text = nil
    host.onLoad = nil
    host.clear()
  }
}

final class MangaStrip: UIViewController, MangaBody, UICollectionViewDataSource, UICollectionViewDelegate {
  private let model: MangaModel
  private let zoomer = UIScrollView()
  private let layout = StripLayout()
  private var list: UICollectionView!
  private let state = PictureHost()
  private let footer = MangaEnd()
  private var link: CADisplayLink?, last = 0.0
  private var items: [PageRef] = []
  private var width: CGFloat = 0

  init(_ m: MangaModel) {
    model = m
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { fatalError() }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = MangaLook.bg
    zoomer.frame = view.bounds
    zoomer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    zoomer.maximumZoomScale = 3
    zoomer.delegate = self
    zoomer.bounces = false
    zoomer.showsVerticalScrollIndicator = false
    zoomer.showsHorizontalScrollIndicator = false
    zoomer.contentInsetAdjustmentBehavior = .never
    view.addSubview(zoomer)
    list = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
    list.backgroundColor = MangaLook.bg
    list.dataSource = self
    list.delegate = self
    list.alwaysBounceVertical = true
    list.showsVerticalScrollIndicator = false
    list.contentInsetAdjustmentBehavior = .never
    list.contentInset.bottom = 150
    list.register(StripCell.self, forCellWithReuseIdentifier: "c")
    zoomer.addSubview(list)
    list.addSubview(footer)
    state.frame = view.bounds
    state.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.addSubview(state)
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    if view.bounds.width == width { return }
    width = view.bounds.width
    zoomer.zoomScale = 1
    zoomer.contentSize = view.bounds.size
    list.frame = view.bounds
    show(model.current)
  }

  private func height(_ r: PageRef) -> CGFloat {
    let a = model.image(r).flatMap { PictureCache.aspects[PictureCache.key($0, model.book)] } ?? 1.42
    return (width * a).rounded(.up) + (r.page == 0 ? StripCell.head : 0)
  }

  func show(_ r: PageRef) {
    guard width > 0 else { return }
    items = []
    if let l = model.pages[r.chapter] {
      state.isHidden = true
      state.clear()
      items = l.indices.map { PageRef(chapter: r.chapter, page: $0) }
    } else {
      state.isHidden = false
      if let e = model.errors[r.chapter] {
        state.fail(e) { [weak self] in
          self?.state.wait()
          self?.model.retry(r.chapter)
        }
      } else {
        state.wait()
        model.load(r.chapter)
      }
    }
    layout.heights = items.map(height)
    layout.rebuild()
    list.reloadData()
    list.layoutIfNeeded()
    if !items.isEmpty { list.contentOffset = CGPoint(x: 0, y: layout.tops[min(r.page, items.count - 1)]) }
    if MangaModel.autoNext, let n = model.pages[r.chapter + 1], !items.isEmpty { append(r.chapter + 1, n) }
    foot()
  }

  func ready(_ i: Int) {
    if items.isEmpty { if i == model.current.chapter { show(model.current) } } else if MangaModel.autoNext, let l = items.last, i == l.chapter + 1, let n = model.pages[i] { append(i, n) }
    foot()
  }

  /// 接上下一話，畫面不動
  private func append(_ ch: Int, _ l: [ImageRef]) {
    let new = l.indices.map { PageRef(chapter: ch, page: $0) }
    let at = items.count..<(items.count + new.count)
    UIView.performWithoutAnimation {
      list.performBatchUpdates {
        items += new
        layout.heights += new.map(height)
        layout.rebuild()
        list.insertItems(at: at.map { IndexPath(item: $0, section: 0) })
      }
    }
  }

  private func foot() {
    guard let l = items.last else { return footer.isHidden = true }
    footer.isHidden = false
    footer.set(model, after: l.chapter)
    footer.frame = CGRect(x: 0, y: layout.tops.last ?? 0, width: width, height: 150)
  }

  // MARK: 自動捲動

  private final class Tick: NSObject {
    let f: (CADisplayLink) -> Void
    init(_ x: @escaping (CADisplayLink) -> Void) { f = x }
    @objc func run(_ l: CADisplayLink) { f(l) }
  }
  func auto(_ on: Bool) {
    link?.invalidate()
    link = nil
    if !on { return }
    last = 0
    let l = CADisplayLink(target: Tick { [weak self] in self?.step($0) }, selector: #selector(Tick.run))
    l.add(to: .main, forMode: .common)
    link = l
  }
  private func step(_ l: CADisplayLink) {
    let dt = last == 0 ? 0 : l.timestamp - last
    last = l.timestamp
    if dt <= 0 || dt > 0.5 || items.isEmpty || list.isDragging { return }
    let end = max(list.contentSize.height + 150 - list.bounds.height, 0), y = list.contentOffset.y + MangaModel.speed * dt
    if y >= end, !MangaModel.autoNext || (items.last?.chapter ?? 0) + 1 >= model.chapters.count { model.auto = false }
    list.contentOffset.y = min(y, end)
  }
  override func viewWillDisappear(_ a: Bool) {
    super.viewWillDisappear(a)
    model.auto = false
  }

  func collectionView(_ c: UICollectionView, numberOfItemsInSection s: Int) -> Int { items.count }
  func collectionView(_ c: UICollectionView, cellForItemAt p: IndexPath) -> UICollectionViewCell {
    let cell = c.dequeueReusableCell(withReuseIdentifier: "c", for: p) as! StripCell
    let r = items[p.item]
    if r.page == 0, model.chapters.indices.contains(r.chapter) { cell.title.text = model.chapters[r.chapter].title }
    guard let img = model.image(r) else { return cell }
    cell.host.onLoad = { [weak self] _ in
      self?.model.shown()
      self?.resize(r)
    }
    cell.host.show(img, model.book)
    return cell
  }

  private func resize(_ r: PageRef) {
    guard let i = items.firstIndex(of: r) else { return }
    let h = height(r), d = h - layout.heights[i]
    if abs(d) < 1 { return }
    // 在 cellForItemAt 裡就有快取時，等這輪排版結束再改
    DispatchQueue.main.async { [self] in
      guard layout.heights.indices.contains(i), items[i] == r, abs(layout.heights[i] - h) >= 1 else { return }
      let above = layout.tops[i + 1] <= list.contentOffset.y + 1
      layout.heights[i] = h
      layout.rebuild()
      let c = StripLayout.Context()
      if above { c.contentOffsetAdjustment = CGPoint(x: 0, y: d) }
      c.contentSizeAdjustment = CGSize(width: 0, height: d)
      UIView.performWithoutAnimation {
        layout.invalidateLayout(with: c)
        list.layoutIfNeeded()
      }
      foot()
    }
  }

  func scrollViewDidScroll(_ s: UIScrollView) {
    guard s === list, !items.isEmpty, s.isDragging || s.isDecelerating || turning || link != nil else { return }
    let i = layout.index(at: s.contentOffset.y + s.bounds.height * 0.4)
    model.commit(items[i])
    if MangaModel.autoNext, let l = items.last, i + 6 >= items.count { model.load(l.chapter + 1) }
  }
  private var turning = false
  func scrollViewDidEndScrollingAnimation(_ s: UIScrollView) { turning = false }
  func scrollViewWillBeginDragging(_ s: UIScrollView) { if s === list, model.menu { model.menu = false } }
  /// 在最上面往下拉，回上一話
  func scrollViewDidEndDragging(_ s: UIScrollView, willDecelerate d: Bool) {
    guard s === list, s.contentOffset.y < -80, let f = items.first, f.chapter > 0 else { return }
    model.jump(f.chapter - 1, page: PageRef.last)
  }

  func viewForZooming(in s: UIScrollView) -> UIView? { s === zoomer ? list : nil }
  func turn(_ forward: Bool) {
    if items.isEmpty { return }
    turning = true
    let y = list.contentOffset.y + (forward ? 0.85 : -0.85) * list.bounds.height
    list.setContentOffset(CGPoint(x: 0, y: min(max(y, 0), max(list.contentSize.height + 150 - list.bounds.height, 0))), animated: true)
  }
  func zoom(_ g: UIGestureRecognizer) {
    if zoomer.zoomScale > 1 { return zoomer.setZoomScale(1, animated: true) }
    let p = g.location(in: view), z = CGSize(width: width / 2, height: view.bounds.height / 2)
    zoomer.zoom(to: CGRect(x: p.x - z.width / 2, y: p.y - z.height / 2, width: z.width, height: z.height), animated: true)
  }
}

// MARK: - 容器與選單

final class MangaController: UIViewController, UIGestureRecognizerDelegate {
  private let model: MangaModel
  private var content: MangaBody!
  private let double = UITapGestureRecognizer()
  private lazy var volume = VolumeKeys { [weak self] in self?.content.turn($0) }
  private var watch: AnyCancellable?

  init(_ m: MangaModel) {
    model = m
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { fatalError() }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = MangaLook.bg
    build()
    let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
    double.addTarget(self, action: #selector(doubled))
    double.numberOfTapsRequired = 2
    tap.delegate = self
    double.delegate = self
    tap.require(toFail: double)
    view.addGestureRecognizer(tap)
    view.addGestureRecognizer(double)
    // 在選單裡開關音量鍵要馬上生效
    watch = AppState.shared.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.volume.sync() }
    model.onReady = { [weak self] in self?.content.ready($0) }
    model.onJump = { [weak self] in self?.content.show($0) }
    model.onMode = { [weak self] in self?.build() }
    model.onAuto = { [weak self] in (self?.content as? MangaStrip)?.auto($0) }
    #if DEBUG
      NotificationCenter.default.addObserver(forName: Smoke.turn, object: nil, queue: .main) { [weak self] n in
        let f = n.object as? Bool ?? true
        Task { @MainActor in self?.content.turn(f) }
      }
    #endif
  }

  /// 轉橫轉直：雙頁要重建
  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    let z = view.bounds.size, w = z.width >= 700 && z.width > z.height * 1.05
    if w == model.wide { return }
    let old = model.step
    DispatchQueue.main.async { [self] in
      model.wide = w
      if model.step != old { build() }
    }
  }

  private func build() {
    if let c = content {
      c.willMove(toParent: nil)
      c.view.removeFromSuperview()
      c.removeFromParent()
    }
    content = model.mode == .scroll ? MangaStrip(model) : MangaPager(model)
    addChild(content)
    content.view.frame = view.bounds
    content.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.insertSubview(content.view, at: 0)
    content.didMove(toParent: self)
  }

  /// 捲動模式不分區，點一下就是選單；右到左時上一頁、下一頁對調
  private func action(_ p: CGPoint) -> String {
    if model.mode == .scroll { return "menu" }
    let a = TapZones.load(TapZones.manga).action(p, view.bounds.size)
    if !model.mode.reversed { return a }
    return a == "prev" ? "next" : a == "next" ? "prev" : a
  }
  @objc private func tapped(_ g: UITapGestureRecognizer) {
    if model.auto { return model.auto = false }
    if model.menu { return model.menu = false }
    switch action(g.location(in: view)) {
    case "menu": model.menu = true
    case "prev": content.turn(false)
    case "next": content.turn(true)
    default: break
    }
  }
  override func viewDidAppear(_ a: Bool) {
    super.viewDidAppear(a)
    volume.visible = true
  }
  override func viewWillDisappear(_ a: Bool) {
    super.viewWillDisappear(a)
    volume.visible = false
  }
  @objc private func doubled(_ g: UITapGestureRecognizer) { if !model.menu { content.zoom(g) } }

  func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive t: UITouch) -> Bool {
    if t.view is UIControl { return false }
    // 兩側點擊要立刻翻頁，不等雙擊
    return g !== double || ["menu", "none"].contains(action(t.location(in: view)))
  }
}

private struct MangaPages: UIViewControllerRepresentable {
  let model: MangaModel
  func makeUIViewController(context: Context) -> MangaController { MangaController(model) }
  func updateUIViewController(_ c: MangaController, context: Context) {}
}

struct MangaScreen: View {
  @StateObject private var model: MangaModel
  let toNovel: (Book) -> Void, toPDF: () -> Void
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  /// 拖拉桿時先顯示要去的話（PDF 是頁）
  @State private var seek: Int?
  @State private var tick = 0

  init(target: ReaderTarget, toNovel: @escaping (Book) -> Void, toPDF: @escaping () -> Void) {
    _model = StateObject(wrappedValue: MangaModel(target))
    self.toNovel = toNovel
    self.toPDF = toPDF
  }
  /// 只有按返回才算離開；被別頁蓋住不收
  private func leave() {
    model.close()
    closeReader(model.book)
  }
  private func swiped() {
    model.close()
    askAddToShelf(model.book)
  }

  private var chapter: Int { model.current.chapter }
  private var count: Int { model.pages[chapter]?.count ?? 0 }
  private var page: Int { min(model.current.page, max(count - 1, 0)) }
  private func title(_ i: Int) -> String { model.chapters.indices.contains(i) ? model.chapters[i].title : "" }

  var body: some View {
    let bg = cs.dark ? RGB.black : cs.bg, fg = cs.dark ? RGB.white : cs.ink
    ZStack {
      MangaPages(model: model).ignoresSafeArea()
      if let f = model.fatal {
        VStack(spacing: 16) {
          Text(f).fg(cs.soft).multilineTextAlignment(.center)
          Button(tr("返回")) { leave() }.buttonStyle(FilledStyle())
        }.padding(32).frame(maxWidth: .infinity, maxHeight: .infinity).background(bg.color)
      }
      if model.busy { Spinner().padding(24).background(cs.card.color, in: RoundedRectangle(cornerRadius: 18)) }
      if !model.menu {
        HStack(alignment: .bottom) {
          if count > 0 { Text("\(title(chapter))：\(page + 1)/\(count)").fs(13).fg(fg.alpha(0.85)).lineLimit(1).padding(.horizontal, 10).padding(.vertical, 4).background(bg.alpha(0.72).color, in: RoundedRectangle(cornerRadius: 10)).allowsHitTesting(false) }
          Spacer(minLength: 24)
          if model.translate {
            Button { model.toggleShown() } label: {
              Text(tr(model.translated ? "譯文" : "原文")).fs(11.5, .semibold).foregroundStyle(.white).padding(.horizontal, 10).padding(.vertical, 5).background((model.translated ? cs.accent : RGB.black).alpha(0.72).color, in: Capsule())
            }.buttonStyle(.plain)
          }
        }.padding(.horizontal, 14).padding(.bottom, 8).frame(maxHeight: .infinity, alignment: .bottom)
      }
      if model.menu {
        VStack(spacing: 0) {
          top
          Spacer().allowsHitTesting(false)
          bottom
        }.transition(.opacity)
      }
    }
    .background(bg.color.ignoresSafeArea())
    .animation(.easeOut(duration: 0.15), value: model.menu)
    .statusBarHidden(!model.menu)
    .persistentSystemOverlays(model.menu ? .automatic : .hidden)
    .onAppear { Nav.onSwipe(swiped) }
    .onReceive(NotificationCenter.default.publisher(for: MangaTranslator.changed).receive(on: DispatchQueue.main)) { _ in if model.menu { tick += 1 } }
    .onChange(of: model.isNovel) { on in
      if on {
        model.close()
        toNovel(model.book)
      }
    }
    #if DEBUG
      .onReceive(NotificationCenter.default.publisher(for: Smoke.menu)) { n in
        if n.object as? Int == 9 { model.toggleTranslate() } else { model.menu = n.object as? Int != 0 }
      }
    #endif
  }

  // MARK: 上方

  private var top: some View {
    let b = model.book, on = app.books.contains { $0.id == b.id }
    return HStack(spacing: 0) {
      IconButton("arrow_back_ios_new", "返回", size: 20) { leave() }
      Button { toc() } label: { Text(model.isPDF ? b.name : "\(b.name) · \(title(seek ?? chapter))").fs(14).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()) }.buttonStyle(.plain)
      if !model.isPDF {
        small(on ? "library_add_check" : "library_add_outlined", on ? "移出書架" : "加入書架", on) { toggleShelf(b) }
        if !b.isLocal {
          if let p = Downloader.shared.progress[b.id] {
            Button { download() } label: { Spinner(size: 20, width: 2.5, value: p.total == 0 ? nil : Double(p.done) / Double(p.total)).frame(width: 40, height: 44).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel("下載中 \(p.done)/\(p.total)")
          } else { small("download_outlined", "下載章節") { download() } }
        }
      }
      small("translate", model.translate ? "關閉即時翻譯" : "即時翻譯", model.translate) { model.toggleTranslate() }
      if model.isPDF {
        small("picture_as_pdf_outlined", "切換為文件模式") {
          model.close()
          PDFScreen.setManga(b, false)
          toPDF()
        }
      } else if !b.isLocal {
        small("swap_horiz", "換源") {
          model.menu = false
          ChangeSourceView.show(b) { model.changeSource($0) }
        }
      }
    }.padding(.horizontal, 4).frame(height: 52).background(cs.card.color.ignoresSafeArea(edges: .top))
  }
  private func small(_ i: String, _ t: String, _ on: Bool = false, _ f: @escaping () -> Void) -> some View {
    Button(action: f) { Icon(i).fg(on ? cs.accent : cs.ink).frame(width: 40, height: 44).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel(tr(t))
  }
  private func download() { downloadSheet(model.book, model.chapters, from: chapter) {} }
  private func toc() {
    if model.isPDF || model.chapters.isEmpty { return }
    let m = model
    Sheet.show(0.75) {
      TocSheet(book: m.book, chapters: m.chapters, current: m.current.chapter, title: { m.chapters[$0].title }, extra: { EmptyView() }) { c, _ in
        m.menu = false
        m.jump(c)
      }
    }
  }

  // MARK: 下方

  private func pref(_ k: String, _ v: Any) {
    Prefs.shared.set(k, v)
    model.onMode?()
  }
  private func line<V: View>(_ t: String, @ViewBuilder _ v: () -> V) -> some View {
    HStack(spacing: 10) {
      Text(tr(t)).fs(14)
      v()
    }.padding(EdgeInsets(top: 8, leading: 14, bottom: 0, trailing: 8))
  }
  private func toggle(_ t: String, _ on: Binding<Bool>) -> some View {
    HStack(spacing: 4) {
      Text(tr(t)).fs(14).lineLimit(1)
      Spacer(minLength: 0)
      YDSwitch(on: on).scaleEffect(0.8)
    }.padding(.leading, 10)
  }

  private var bottom: some View {
    let mode = model.mode
    return VStack(spacing: 0) {
      line("翻譯") {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 8) {
            Chip(text: model.translate ? "已開啟" : "即時翻譯", on: model.translate) { model.toggleTranslate() }
            if model.translate {
              Chip(text: model.translated ? "看原文" : "看譯文") { model.toggleShown() }
              Chip(text: MangaTranslator.shared.progress.map { "\($0.done)/\($0.total)" } ?? "翻譯本話") { model.translateChapter() }.id(tick)
            }
          }.padding(1)
        }
        IconButton("tune", "漫畫翻譯設定", size: 20) {
          let b = model.book
          Nav.push { MangaTranslateView(book: b) }
        }
      }
      line("翻頁") {
        Segmented(items: [("scroll", "上下捲動"), ("slide", "滑動"), ("curl", "仿真")], value: Binding(get: { mode.style }, set: { model.set(.make($0, mode.reversed), locked: model.locked) }))
        IconButton(model.locked ? "lock" : "lock_open_outlined", model.locked ? "已固定本書翻頁模式（點一下取消）" : "固定本書翻頁模式", size: 20, color: model.locked ? cs.accent : cs.soft) { model.toggleLock() }
      }
      if mode != .scroll {
        line("方向") {
          Segmented(items: [(false, "左→右"), (true, "右→左（日漫）")], icons: ["arrow_forward", "arrow_back"], value: Binding(get: { mode.reversed }, set: { model.set(.make(mode.style, $0), locked: model.locked) })).padding(.trailing, 6)
        }
      }
      HStack(spacing: 0) {
        toggle("音量鍵翻頁", Binding(get: { Prefs.shared.bool("volumeKeyTurn") }, set: { Prefs.shared.set("volumeKeyTurn", $0) }))
        if model.wide, mode != .scroll { toggle("橫放雙頁", Binding(get: { MangaModel.spreadOn }, set: { pref("mangaSpread", $0) })) }
        if mode != .scroll {
          Button {
            model.menu = false
            Nav.push(swipeBack: false) { TapZoneView(bg: RGB(0xFF11_1110), fg: RGB(0xFFD0_CEC8), key: TapZones.manga) }
          } label: { IconLabel("touch_app_outlined", "點擊翻閱區") }.buttonStyle(FilledStyle(kind: .text, height: 40))
        }
      }.padding(EdgeInsets(top: 4, leading: 4, bottom: 0, trailing: 4))
      line("換話") {
        Segmented(items: [(true, "自動接續"), (false, "手動點下一話")], value: Binding(get: { MangaModel.autoNext }, set: { pref("mangaChapterMode", $0 ? "auto" : "manual") })).padding(.trailing, 6)
      }
      if mode == .scroll {
        HStack(spacing: 4) {
          Button {
            model.auto.toggle()
            if model.auto { model.menu = false }
          } label: { IconLabel(model.auto ? "pause" : "play_arrow", "自動捲動") }.buttonStyle(FilledStyle(kind: .text, height: 40))
          Icon("slow_motion_video", 18)
          YDSlider(value: Binding(get: { min(max(MangaModel.speed, 20), 400) }, set: { Prefs.shared.set("mangaAutoSpeed", $0) }), range: 20...400)
          Icon("speed", 18)
        }.padding(EdgeInsets(top: 4, leading: 4, bottom: 0, trailing: 14))
      }
      if model.isPDF { slide(page, count, "上一頁", "下一頁") { model.jump(chapter, page: $0) } } else { slide(chapter, model.chapters.count, "上一話", "下一話") { model.jump($0) } }
    }
    .frame(maxWidth: 620).frame(maxWidth: .infinity)
    .background(cs.card.color.ignoresSafeArea(edges: .bottom))
  }
  private func slide(_ i: Int, _ n: Int, _ a: String, _ b: String, _ go: @escaping (Int) -> Void) -> some View {
    HStack(spacing: 0) {
      Button(tr(a)) { go(i - 1) }.buttonStyle(FilledStyle(kind: .text, height: 44)).disabled(i <= 0)
      YDSlider(value: Binding(get: { Double(seek ?? i) }, set: { seek = Int($0) }), range: 0...Double(max(n - 1, 1)), step: 1) {
        if let s = seek, s != i, s < n { go(s) }
        seek = nil
      }
      Button(tr(b)) { go(i + 1) }.buttonStyle(FilledStyle(kind: .text, height: 44)).disabled(i + 1 >= n)
    }.padding(.vertical, 4)
  }
}

/// 閱讀頁右上角的加入／移出書架
@MainActor
func toggleShelf(_ b: Book) {
  let app = AppState.shared
  if !app.books.contains(where: { $0.id == b.id }) {
    app.removedInReader.remove(b.id)
    var n = b
    n.lastReadTime = Date().timeIntervalSince1970 * 1000
    app.addBook(n)
    return app.show("已加入書架")
  }
  func go() {
    app.removedInReader.insert(b.id)
    app.removeBook(b)
    app.show("已移出書架")
  }
  b.isLocal ? Dialog.confirm("移出書架？", "會一併刪除匯入的檔案。", ok: "移出", go) : go()
}
