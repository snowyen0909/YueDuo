import SwiftUI
import UIKit

/// 一頁：直接用 CoreText 畫，沒有子視圖
final class PageView: UIView {
  weak var model: ReaderModel?
  var ref = PageRef(chapter: 0, page: 0)

  override init(frame: CGRect) {
    super.init(frame: frame)
    contentMode = .redraw
    isOpaque = true
  }
  required init?(coder: NSCoder) { fatalError() }

  /// 文字區四周留白
  static func insets(_ safe: UIEdgeInsets) -> UIEdgeInsets {
    UIEdgeInsets(top: max(safe.top, 20) + 26, left: 22 + safe.left, bottom: max(safe.bottom, 12) + 24, right: 22 + safe.right)
  }

  override func draw(_ rect: CGRect) {
    guard let m = model, let ctx = UIGraphicsGetCurrentContext() else { return }
    let th = m.theme
    ctx.setFillColor(th.bg.cgColor)
    ctx.fill(bounds)
    guard let l = m.layouts[ref.chapter], m.chapters.indices.contains(ref.chapter) else { return }
    let p = min(ref.page, l.pages.count - 1)
    let i = Self.insets(window?.safeAreaInsets ?? safeAreaInsets)
    l.pages[p].draw(ctx, origin: CGPoint(x: i.left, y: i.top), height: m.style.height, color: th.fg.cgColor) { m.image($0) }

    let small: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 11), .foregroundColor: th.fg.withAlphaComponent(0.5)]
    let w = bounds.width - i.left - i.right
    if p > 0 { (m.chapters[ref.chapter].title as NSString).draw(with: CGRect(x: i.left, y: i.top - 22, width: w, height: 14), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: small, context: nil) }
    let pct = (Double(ref.chapter) + Double(p + 1) / Double(l.pages.count)) / Double(max(m.chapters.count, 1)) * 100
    let foot = "\(p + 1)/\(l.pages.count)    \(String(format: "%.1f", pct))%" as NSString
    foot.draw(at: CGPoint(x: bounds.width - i.right - foot.size(withAttributes: small).width, y: bounds.height - i.bottom + 6), withAttributes: small)
    m.drewText()
  }
}

final class PageController: UIViewController {
  let page = PageView()
  private let model: ReaderModel
  private let spinner = UIActivityIndicatorView(style: .medium)
  private lazy var retry: UIButton = {
    let b = UIButton(type: .system)
    b.titleLabel?.numberOfLines = 0
    b.titleLabel?.textAlignment = .center
    b.addAction(UIAction { [weak self] _ in
      guard let self else { return }
      model.retry(ref.chapter)
      refresh()
    }, for: .touchUpInside)
    return b
  }()

  var ref: PageRef {
    get { page.ref }
    set { page.ref = newValue }
  }

  init(_ m: ReaderModel, _ r: PageRef) {
    model = m
    super.init(nibName: nil, bundle: nil)
    page.model = m
    page.ref = r
  }
  required init?(coder: NSCoder) { fatalError() }

  override func loadView() { view = page }

  override func viewDidLoad() {
    super.viewDidLoad()
    for v in [spinner, retry] as [UIView] {
      v.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(v)
      NSLayoutConstraint.activate([
        v.centerXAnchor.constraint(equalTo: view.centerXAnchor), v.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        v.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -60),
      ])
    }
    refresh()
  }

  func refresh() {
    if let l = model.layouts[ref.chapter], ref.page >= l.pages.count { ref.page = l.pages.count - 1 }
    page.backgroundColor = model.theme.bg
    let has = model.layouts[ref.chapter] != nil
    let err = model.errors[ref.chapter]
    spinner.color = model.theme.fg
    has || err != nil ? spinner.stopAnimating() : spinner.startAnimating()
    retry.isHidden = has || err == nil
    if let err { retry.setTitle(err + "\n\n點這裡重試", for: .normal) }
    page.setNeedsDisplay()
  }
}

final class ReaderController: UIViewController, UIPageViewControllerDataSource, UIPageViewControllerDelegate, UIGestureRecognizerDelegate {
  private let model: ReaderModel
  private var pager: UIPageViewController!
  private var animating = false

  init(_ m: ReaderModel) {
    model = m
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { fatalError() }

  override func viewDidLoad() {
    super.viewDidLoad()
    build()
    let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
    tap.delegate = self
    view.addGestureRecognizer(tap)
    model.onReady = { [weak self] i in self?.ready(i) }
    model.onStyle = { [weak self] rebuild in
      guard let self else { return }
      if rebuild { build() } else { show(model.current) }
    }
    model.onJump = { [weak self] in self?.show($0) }
    #if DEBUG
      NotificationCenter.default.addObserver(forName: Smoke.turn, object: nil, queue: .main) { [weak self] n in
        let f = n.object as? Bool ?? true
        Task { @MainActor in self?.turn(f) }
      }
    #endif
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    let i = PageView.insets(view.window?.safeAreaInsets ?? view.safeAreaInsets)
    if view.window != nil { model.setSize(CGSize(width: view.bounds.width - i.left - i.right, height: view.bounds.height - i.top - i.bottom)) }
  }

  private func build() {
    if let p = pager {
      p.willMove(toParent: nil)
      p.view.removeFromSuperview()
      p.removeFromParent()
    }
    animating = false
    pager = UIPageViewController(transitionStyle: model.turn == .curl ? .pageCurl : .scroll, navigationOrientation: .horizontal)
    pager.dataSource = self
    pager.delegate = self
    // 系統的邊緣點擊翻頁跟自己的點擊區會打架
    for g in pager.gestureRecognizers where g is UITapGestureRecognizer { g.isEnabled = false }
    addChild(pager)
    pager.view.frame = view.bounds
    pager.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.insertSubview(pager.view, at: 0)
    pager.didMove(toParent: self)
    show(model.current)
  }

  private func show(_ r: PageRef) {
    animating = false
    view.backgroundColor = model.theme.bg
    pager.setViewControllers([PageController(model, r)], direction: .forward, animated: false)
  }

  private var visible: PageController? { pager.viewControllers?.first as? PageController }

  private func ready(_ i: Int) {
    if i == model.current.chapter, !animating {
      // 換掉目前頁，順便讓系統忘掉之前快取的「沒有下一頁」
      show(model.current)
    } else {
      visible?.refresh()
      for c in pager.children { (c as? PageController)?.refresh() }
      // 滑動模式會先拿好前後頁；鄰章排好後重設一次才會換成正確的頁
      if model.turn != .curl, !animating, let v = visible, v.ref == model.current, abs(i - v.ref.chapter) == 1 { show(model.current) }
    }
  }

  // MARK: 翻頁

  func pageViewController(_ p: UIPageViewController, viewControllerBefore v: UIViewController) -> UIViewController? {
    (v as? PageController).flatMap { model.before($0.ref) }.map { PageController(model, $0) }
  }
  func pageViewController(_ p: UIPageViewController, viewControllerAfter v: UIViewController) -> UIViewController? {
    (v as? PageController).flatMap { model.after($0.ref) }.map { PageController(model, $0) }
  }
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

  private func turn(_ forward: Bool) {
    guard !animating, let v = visible, let r = forward ? model.after(v.ref) : model.before(v.ref) else { return }
    let c = PageController(model, r)
    if model.turn == .none {
      show(r)
      return settle()
    }
    animating = true
    pager.setViewControllers([c], direction: forward ? .forward : .reverse, animated: true) { [weak self] done in
      // 系統在動畫回呼裡還沒收尾，下一輪再處理
      DispatchQueue.main.async {
        guard let self else { return }
        self.animating = false
        self.settle()
      }
    }
  }

  @objc private func tapped(_ g: UITapGestureRecognizer) {
    if model.menu {
      model.menu = false
      return
    }
    let x = g.location(in: view).x / view.bounds.width
    if x > 0.32, x < 0.68 { model.menu = true } else { turn(x >= 0.5) }
  }

  func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive t: UITouch) -> Bool { !(t.view is UIControl) }
}

struct ReaderPages: UIViewControllerRepresentable {
  let model: ReaderModel
  func makeUIViewController(context: Context) -> ReaderController { ReaderController(model) }
  func updateUIViewController(_ c: ReaderController, context: Context) {}
}

// MARK: - 選單

struct ReaderScreen: View {
  @StateObject private var model: ReaderModel
  @Environment(\.dismiss) private var dismiss
  @State private var toc = false

  init(target: ReaderTarget) { _model = StateObject(wrappedValue: ReaderModel(target)) }

  var body: some View {
    ZStack {
      ReaderPages(model: model).ignoresSafeArea()
      if let f = model.fatal {
        VStack(spacing: 16) {
          Text(f).multilineTextAlignment(.center)
          Button("返回") { dismiss() }.buttonStyle(.borderedProminent)
        }.padding(32)
      }
      if model.menu {
        VStack(spacing: 0) {
          top
          Spacer().allowsHitTesting(false)
          bottom
        }.transition(.opacity)
      }
    }
    .animation(.easeOut(duration: 0.15), value: model.menu)
    .statusBarHidden(!model.menu)
    .persistentSystemOverlays(model.menu ? .automatic : .hidden)
    .preferredColorScheme(model.theme.dark ? .dark : .light)
    .onDisappear { model.close() }
    .sheet(isPresented: $toc) { TocView(model: model) }
  }

  private var top: some View {
    HStack(spacing: 16) {
      Button { dismiss() } label: { Image(systemName: "chevron.left").font(.title3) }
      Text(model.book.name).font(.headline).lineLimit(1)
      Spacer()
      if !model.book.isLocal { Button { model.reloadChapter() } label: { Image(systemName: "arrow.clockwise") } }
    }
    .padding(.horizontal, 18).padding(.vertical, 12)
    .background(.regularMaterial, ignoresSafeAreaEdges: .top)
  }

  private var bottom: some View {
    VStack(spacing: 14) {
      HStack {
        Button("上一章") { model.jump(model.current.chapter - 1) }.disabled(model.current.chapter == 0)
        Spacer()
        Text(model.chapters.indices.contains(model.current.chapter) ? model.chapters[model.current.chapter].title : "").font(.footnote).lineLimit(1)
        Spacer()
        Button("下一章") { model.jump(model.current.chapter + 1) }.disabled(model.current.chapter + 1 >= model.chapters.count)
      }
      HStack(spacing: 18) {
        Button { toc = true } label: { Label("目錄", systemImage: "list.bullet") }
        Spacer()
        Stepper("字級 \(Int(model.style.fontSize))", value: Binding(get: { model.style.fontSize }, set: { model.setFont($0) }), in: 12...40, step: 1).fixedSize()
      }
      HStack(spacing: 12) {
        ForEach(ReaderTheme.all) { t in
          Button { model.theme = t } label: {
            Circle().fill(Color(t.bg)).frame(width: 32, height: 32)
              .overlay(Circle().stroke(model.theme == t ? Color.accentColor : Color.gray.opacity(0.4), lineWidth: model.theme == t ? 3 : 1))
          }.accessibilityLabel(t.name)
        }
        Spacer()
        Stepper("行距 \(String(format: "%.1f", model.style.lineHeight))", value: Binding(get: { model.style.lineHeight }, set: { model.setLine($0) }), in: 1.2...2.6, step: 0.1).fixedSize()
      }
      Picker("翻頁", selection: $model.turn) { ForEach(ReaderModel.Turn.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
    }
    .font(.callout)
    .padding(18)
    .background(.regularMaterial, ignoresSafeAreaEdges: .bottom)
  }
}

struct TocView: View {
  @ObservedObject var model: ReaderModel
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      ScrollViewReader { p in
        List(model.chapters, id: \.index) { c in
          Button {
            model.jump(c.index)
            model.menu = false
            dismiss()
          } label: {
            Text(c.title).lineLimit(1).foregroundStyle(c.index == model.current.chapter ? Color.accentColor : Color.primary)
          }.id(c.index)
        }
        .listStyle(.plain)
        .onAppear { p.scrollTo(model.current.chapter, anchor: .center) }
      }
      .navigationTitle("目錄").navigationBarTitleDisplayMode(.inline)
      .toolbar { Button("關閉") { dismiss() } }
    }
  }
}
