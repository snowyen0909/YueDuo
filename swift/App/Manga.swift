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
      }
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
}

@MainActor
final class MangaModel: ObservableObject {
  enum Mode: String, CaseIterable, Identifiable {
    case scroll, ltr, rtl, curl, curl_rtl
    var id: String { rawValue }
    var name: String {
      switch self {
      case .scroll: return "上下捲動"
      case .ltr: return "左到右"
      case .rtl: return "右到左"
      case .curl: return "仿真（左到右）"
      case .curl_rtl: return "仿真（右到左）"
      }
    }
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

  private(set) var pages: [Int: [ImageRef]] = [:]
  private(set) var errors: [Int: String] = [:]
  private var loading: Set<Int> = []
  private let source: BookSource?
  private var saveTask: Task<Void, Never>?
  private var moved: Bool
  private var opened: Date?

  var onReady: ((Int) -> Void)?
  var onMode: (() -> Void)?
  var onJump: ((PageRef) -> Void)?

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
      if i == current.chapter, let l = pages[i] {
        current.page = min(max(current.page, 0), l.count - 1)
        prefetch()
      }
      onReady?(i)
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

  func after(_ r: PageRef) -> PageRef? {
    guard let l = pages[r.chapter] else { return nil }
    if r.page + 1 < l.count { return PageRef(chapter: r.chapter, page: r.page + 1) }
    return r.chapter + 1 < chapters.count ? PageRef(chapter: r.chapter + 1, page: 0) : nil
  }
  func before(_ r: PageRef) -> PageRef? {
    if r.page > 0, r.page != PageRef.last { return PageRef(chapter: r.chapter, page: r.page - 1) }
    guard r.chapter > 0 else { return nil }
    return PageRef(chapter: r.chapter - 1, page: pages[r.chapter - 1].map { $0.count - 1 } ?? PageRef.last)
  }

  func commit(_ r: PageRef) {
    if r == current { return }
    moved = true
    if r.chapter != current.chapter { ReadingStats.shared.chapter() } else { ReadingStats.shared.page() }
    current = r
    load(r.chapter)
    prefetch()
    save()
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

  func reloadChapter() {
    guard chapters.indices.contains(current.chapter) else { return }
    let i = current.chapter
    Task {
      await ChapterStore.shared.forget(book, chapters[i])
      pages[i] = nil
      onJump?(current)
      load(i)
    }
  }

  /// 固定只套用在這本書，其他書跟著共用設定
  func set(_ m: Mode, locked l: Bool) {
    var map = Backup.value("mangaBookModes") as? [String: Any] ?? [:]
    map[book.bookUrl] = l ? m.rawValue : nil
    if l || locked { Backup.set("mangaBookModes", map) }
    if !l { Backup.set("mangaMode", m.rawValue) }
    locked = l
    if m != mode {
      mode = m
      onMode?()
    }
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
    UIApplication.shared.isIdleTimerDisabled = false
  }
}

// MARK: - 圖片元件

/// 直接把切好的圖段貼在圖層上
final class PictureView: UIView {
  private var parts: [CALayer] = []
  var picture: Picture? {
    didSet {
      if picture === oldValue { return }
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      parts.forEach { $0.removeFromSuperlayer() }
      parts = (picture?.slices ?? []).map { i in
        let l = CALayer()
        l.contents = i
        l.minificationFilter = .trilinear
        layer.addSublayer(l)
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

/// 圖片加上載入中與重試；捲動和翻頁共用
class PictureHost: UIView {
  let image = PictureView()
  private let spinner = UIActivityIndicatorView(style: .medium)
  private let retry = UIButton(type: .system)
  private var task: Task<Void, Never>?
  private var action: (() -> Void)?
  var onLoad: ((Picture) -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(image)
    spinner.color = .gray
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

  func clear() {
    task?.cancel()
    task = nil
    image.picture = nil
    retry.isHidden = true
    spinner.stopAnimating()
  }
  func wait() {
    retry.isHidden = true
    spinner.startAnimating()
  }
  func fail(_ m: String, _ f: @escaping () -> Void) {
    spinner.stopAnimating()
    action = f
    retry.setTitle(m + "\n\n點這裡重試", for: .normal)
    retry.isHidden = false
  }

  func show(_ r: ImageRef, _ b: Book) {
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
    spinner.stopAnimating()
    retry.isHidden = true
    image.picture = p
    onLoad?(p)
  }
}

// MARK: - 翻頁

final class MangaPageController: UIViewController, UIScrollViewDelegate {
  private let model: MangaModel
  var ref: PageRef
  private let scroll = UIScrollView()
  private let host = PictureHost()
  private var size = CGSize.zero

  init(_ m: MangaModel, _ r: PageRef) {
    model = m
    ref = r
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { fatalError() }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .black
    scroll.frame = view.bounds
    scroll.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    scroll.delegate = self
    scroll.maximumZoomScale = 4
    scroll.showsVerticalScrollIndicator = false
    scroll.showsHorizontalScrollIndicator = false
    scroll.contentInsetAdjustmentBehavior = .never
    view.addSubview(scroll)
    scroll.addSubview(host)
    host.onLoad = { [weak self] _ in
      self?.fit()
      self?.model.shown()
    }
    refresh()
  }

  func refresh() {
    guard isViewLoaded else { return }
    if ref.page == PageRef.last, let l = model.pages[ref.chapter] { ref.page = l.count - 1 }
    if let r = model.image(ref) { host.show(r, model.book) } else if let e = model.errors[ref.chapter] {
      host.fail(e) { [weak self] in
        guard let self else { return }
        host.wait()
        model.retry(ref.chapter)
      }
    } else {
      host.wait()
      model.load(ref.chapter)
    }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    if size != view.bounds.size, scroll.zoomScale == 1 {
      size = view.bounds.size
      host.frame = view.bounds
      scroll.contentSize = view.bounds.size
      fit()
    }
  }

  private func fit() {
    guard let p = host.image.picture, scroll.zoomScale == 1 else { return }
    // 條漫塞進一頁會小到看不見：撐滿寬度，在頁內上下捲
    let tall = p.aspect > max(3, view.bounds.height / max(view.bounds.width, 1) * 1.4)
    host.frame = tall ? CGRect(x: 0, y: 0, width: view.bounds.width, height: view.bounds.width * p.aspect) : view.bounds
    scroll.contentSize = host.bounds.size
    let b = host.bounds
    let k = min(b.width / CGFloat(p.width), b.height / CGFloat(p.height))
    let s = CGSize(width: CGFloat(p.width) * k, height: CGFloat(p.height) * k)
    host.image.frame = CGRect(x: (b.width - s.width) / 2, y: (b.height - s.height) / 2, width: s.width, height: s.height)
  }

  func viewForZooming(in s: UIScrollView) -> UIView? { host }
  func zoom(_ g: UIGestureRecognizer) {
    if scroll.zoomScale > 1 { return scroll.setZoomScale(1, animated: true) }
    let p = g.location(in: host), z = CGSize(width: view.bounds.width / 2.2, height: view.bounds.height / 2.2)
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

  init(_ m: MangaModel) {
    model = m
    // 右到左時書背在右邊，系統的「上一頁」就是劇情的下一頁
    let o: [UIPageViewController.OptionsKey: Any]? = m.mode == .curl_rtl ? [.spineLocation: UIPageViewController.SpineLocation.max.rawValue] : nil
    pager = UIPageViewController(transitionStyle: m.mode.curls ? .pageCurl : .scroll, navigationOrientation: .horizontal, options: o)
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { fatalError() }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .black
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

  private var visible: MangaPageController? { pager.viewControllers?.first as? MangaPageController }

  func show(_ r: PageRef) {
    animating = false
    pager.setViewControllers([MangaPageController(model, r)], direction: .forward, animated: false)
  }
  func ready(_ i: Int) {
    if i == model.current.chapter, !animating, visible?.ref.chapter == i, visible?.ref.page == PageRef.last || model.errors[i] != nil || visible?.ref == model.current {
      return show(model.current)
    }
    for c in pager.children { (c as? MangaPageController).map { if $0.ref.chapter == i { $0.refresh() } } }
    if !model.mode.curls, !animating, abs(i - model.current.chapter) == 1, visible?.ref == model.current { show(model.current) }
  }

  private func make(_ v: UIViewController, _ forward: Bool) -> UIViewController? {
    guard let r = (v as? MangaPageController)?.ref, let n = forward ? model.after(r) : model.before(r) else { return nil }
    return MangaPageController(model, n)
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
    guard !animating, let v = visible, let c = make(v, forward) else { return }
    animating = true
    pager.setViewControllers([c], direction: forward != model.mode.reversed ? .forward : .reverse, animated: true) { [weak self] _ in
      DispatchQueue.main.async {
        guard let self else { return }
        self.animating = false
        self.settle()
      }
    }
  }
  func zoom(_ g: UIGestureRecognizer) { visible?.zoom(g) }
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
  let host = PictureHost()
  override init(frame: CGRect) {
    super.init(frame: frame)
    contentView.addSubview(host)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func layoutSubviews() {
    super.layoutSubviews()
    host.frame = contentView.bounds
    host.image.frame = host.bounds
  }
  override func prepareForReuse() {
    super.prepareForReuse()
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
  private let footer = UIButton(type: .system)
  private var items: [PageRef] = []
  private var width: CGFloat = 0

  init(_ m: MangaModel) {
    model = m
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { fatalError() }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .black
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
    list.backgroundColor = .black
    list.dataSource = self
    list.delegate = self
    list.alwaysBounceVertical = true
    list.showsVerticalScrollIndicator = false
    list.contentInsetAdjustmentBehavior = .never
    list.contentInset.bottom = 90
    list.register(StripCell.self, forCellWithReuseIdentifier: "c")
    zoomer.addSubview(list)
    footer.titleLabel?.font = .preferredFont(forTextStyle: .footnote)
    footer.tintColor = .lightGray
    footer.addAction(UIAction { [weak self] _ in
      guard let self, let l = items.last, model.errors[l.chapter + 1] != nil else { return }
      model.retry(l.chapter + 1)
      foot()
    }, for: .touchUpInside)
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
    let a = model.image(r).flatMap { PictureCache.aspects[PictureCache.key($0, model.book)] } ?? 1.4
    return (width * a).rounded(.up)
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
    if let n = model.pages[r.chapter + 1], !items.isEmpty { append(r.chapter + 1, n) }
    foot()
  }

  func ready(_ i: Int) {
    if items.isEmpty { if i == model.current.chapter { show(model.current) } } else if let l = items.last, i == l.chapter + 1, let n = model.pages[i] { append(i, n) }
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
    let n = l.chapter + 1
    footer.setTitle(n >= model.chapters.count ? "已經是最後一話" : model.errors[n] != nil ? "下一話載入失敗，點這裡重試" : "載入下一話…", for: .normal)
    footer.frame = CGRect(x: 0, y: (layout.tops.last ?? 0) + 14, width: width, height: 44)
  }

  func collectionView(_ c: UICollectionView, numberOfItemsInSection s: Int) -> Int { items.count }
  func collectionView(_ c: UICollectionView, cellForItemAt p: IndexPath) -> UICollectionViewCell {
    let cell = c.dequeueReusableCell(withReuseIdentifier: "c", for: p) as! StripCell
    let r = items[p.item]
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
    guard s === list, !items.isEmpty, s.isDragging || s.isDecelerating || turning else { return }
    let i = layout.index(at: s.contentOffset.y + s.bounds.height * 0.4)
    model.commit(items[i])
    if let l = items.last, i + 6 >= items.count { model.load(l.chapter + 1) }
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
    list.setContentOffset(CGPoint(x: 0, y: min(max(y, 0), max(list.contentSize.height + 90 - list.bounds.height, 0))), animated: true)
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
    view.backgroundColor = .black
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
    #if DEBUG
      NotificationCenter.default.addObserver(forName: Smoke.turn, object: nil, queue: .main) { [weak self] n in
        let f = n.object as? Bool ?? true
        Task { @MainActor in self?.content.turn(f) }
      }
    #endif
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
  let toNovel: (Book) -> Void
  @State private var toc = false
  @EnvironmentObject private var app: AppState
  /// 只有按返回才算離開；被別頁蓋住不收
  private func dismiss() {
    model.close()
    closeReader(model.book)
  }

  init(target: ReaderTarget, toNovel: @escaping (Book) -> Void) {
    _model = StateObject(wrappedValue: MangaModel(target))
    self.toNovel = toNovel
  }

  private var count: Int { model.pages[model.current.chapter]?.count ?? 0 }
  private var page: Int { min(model.current.page, max(count - 1, 0)) }

  var body: some View {
    ZStack {
      MangaPages(model: model).ignoresSafeArea()
      if let f = model.fatal {
        VStack(spacing: 16) {
          Text(f).multilineTextAlignment(.center)
          Button("返回") { dismiss() }.buttonStyle(.borderedProminent)
        }.padding(32).frame(maxWidth: .infinity, maxHeight: .infinity).background(.black)
      }
      if !model.menu, count > 0 {
        Text("\(page + 1)/\(count)").font(.caption2.monospacedDigit()).foregroundStyle(.white)
          .padding(.horizontal, 8).padding(.vertical, 3).background(.black.opacity(0.45), in: Capsule())
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(12).allowsHitTesting(false)
      }
      if model.menu {
        VStack(spacing: 0) {
          top
          Spacer().allowsHitTesting(false)
          bottom
        }.transition(.opacity)
      }
    }
    .background(.black)
    .animation(.easeOut(duration: 0.15), value: model.menu)
    .statusBarHidden(!model.menu)
    .persistentSystemOverlays(model.menu ? .automatic : .hidden)
    .preferredColorScheme(.dark)
    .onChange(of: model.isNovel) { on in
      if on {
        model.close()
        toNovel(model.book)
      }
    }
    .sheet(isPresented: $toc) {
      ChapterList(chapters: model.chapters, current: model.current.chapter) {
        model.jump($0)
        model.menu = false
      }
    }
  }

  private var top: some View {
    HStack(spacing: 16) {
      Button { dismiss() } label: { Image(systemName: "chevron.left").font(.title3) }
      VStack(alignment: .leading, spacing: 2) {
        Text(model.book.name).font(.headline).lineLimit(1)
        Text(model.chapters.indices.contains(model.current.chapter) ? model.chapters[model.current.chapter].title : "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
      Spacer()
      Button { model.reloadChapter() } label: { Image(systemName: "arrow.clockwise") }
    }
    .padding(.horizontal, 18).padding(.vertical, 10)
    .background(.regularMaterial, ignoresSafeAreaEdges: .top)
  }

  private var bottom: some View {
    VStack(spacing: 14) {
      HStack(spacing: 12) {
        Button("上一話") { model.jump(model.current.chapter - 1) }.disabled(model.current.chapter == 0)
        if count > 1 {
          Slider(value: Binding(get: { Double(page) }, set: { v in if Int(v) != page { model.jump(model.current.chapter, page: Int(v)) } }), in: 0...Double(count - 1), step: 1)
            .environment(\.layoutDirection, model.mode.reversed ? .rightToLeft : .leftToRight)
        } else {
          Spacer()
        }
        Button("下一話") { model.jump(model.current.chapter + 1) }.disabled(model.current.chapter + 1 >= model.chapters.count)
      }
      HStack {
        Button { toc = true } label: { Label("目錄", systemImage: "list.bullet") }
        Spacer()
        Text("\(page + 1)/\(max(count, 1))").monospacedDigit().foregroundStyle(.secondary)
        Spacer()
        Menu {
          Picker("翻頁方式", selection: Binding(get: { model.mode }, set: { model.set($0, locked: model.locked) })) { ForEach(MangaModel.Mode.allCases) { Text($0.name).tag($0) } }
          if model.mode != .scroll {
            Button("點擊翻閱區") {
              model.menu = false
              Nav.push(swipeBack: false) { TapZoneView(bg: RGB(0xFF11_1110), fg: RGB(0xFFD0_CEC8), key: TapZones.manga) }
            }
          }
          Toggle("音量鍵翻頁", isOn: Binding(get: { Prefs.shared.bool("volumeKeyTurn") }, set: { Prefs.shared.set("volumeKeyTurn", $0) }))
          Toggle("只套用在這本書", isOn: Binding(get: { model.locked }, set: { model.set(model.mode, locked: $0) }))
        } label: { Label(model.mode.name, systemImage: "book") }
      }
    }
    .font(.callout)
    .padding(18)
    .background(.regularMaterial, ignoresSafeAreaEdges: .bottom)
  }
}

struct ChapterList: View {
  let chapters: [BookChapter]
  let current: Int
  let pick: (Int) -> Void
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      ScrollViewReader { p in
        List(chapters, id: \.index) { c in
          Button {
            pick(c.index)
            dismiss()
          } label: {
            Text(c.title).lineLimit(1).foregroundStyle(c.index == current ? Color.accentColor : Color.primary)
          }.id(c.index)
        }
        .listStyle(.plain)
        .onAppear { p.scrollTo(current, anchor: .center) }
      }
      .navigationTitle("目錄").navigationBarTitleDisplayMode(.inline)
      .toolbar { Button("關閉") { dismiss() } }
    }
  }
}
