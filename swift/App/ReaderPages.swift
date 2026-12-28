import SwiftUI
import UIKit

/// 畫排好的字；翻頁和上下捲動共用。一塊畫布可以有兩欄（iPad 橫放）
class TextCanvas: UIView {
  weak var model: ReaderModel?
  var chapter = 0
  /// 這塊畫布上的頁與各自的左上角
  var parts: [(page: LaidPage, origin: CGPoint)] { [] }
  private let mask1 = CAShapeLayer()

  override init(frame: CGRect) {
    super.init(frame: frame)
    contentMode = .redraw
    layer.addSublayer(mask1)
    mask1.actions = ["path": NSNull(), "fillColor": NSNull()]
  }
  required init?(coder: NSCoder) { fatalError() }

  func paint(_ ctx: CGContext) {
    guard let m = model else { return }
    let fg = m.theme.fg, kind = SpeakStyle.kind
    let hot = chapter == m.current.chapter && kind != "off" ? m.spoken.map(rects) ?? [] : []
    let accent = SpeakStyle.color(CS(.current, dark: m.dark))
    if kind == "box", !hot.isEmpty {
      ctx.setFillColor(accent.alpha(0.28).cg)
      ctx.fill(hot)
    }
    for (p, o) in parts {
      if kind == "text", !hot.isEmpty {
        // 正在唸的字換個顏色：其餘部分照畫，這幾塊另外用重點色畫
        ctx.saveGState()
        ctx.addRect(bounds)
        for r in hot { ctx.addRect(r) }
        ctx.clip(using: .evenOdd)
        p.draw(ctx, origin: o, color: fg.cg) { m.image($0) }
        ctx.restoreGState()
        ctx.saveGState()
        ctx.clip(to: hot)
        p.draw(ctx, origin: o, color: accent.cg) { _ in nil }
        ctx.restoreGState()
      } else { p.draw(ctx, origin: o, color: fg.cg) { m.image($0) } }
      for (r, a) in p.items {
        let q = r.offsetBy(dx: o.x, dy: o.y)
        switch a.kind {
        case .badge(let c): Self.badge(ctx, q, c, m.style.fontSize, fg)
        case .card(let c): Self.card(ctx, q, c, fg)
        case .image(let n): if m.image(n) == nil { Self.icon("image_not_supported_outlined", 24, fg.alpha(0.4), CGPoint(x: q.midX - 12, y: q.midY - 12)) }
        }
      }
    }
  }

  private static func icon(_ n: String, _ s: CGFloat, _ c: RGB, _ p: CGPoint) {
    guard let u = iconMap[n].flatMap(UnicodeScalar.init), let f = UIFont(name: "YDIcons", size: s) else { return }
    (String(u) as NSString).draw(at: p, withAttributes: [.font: f, .foregroundColor: c.ui])
  }
  private static func text(_ s: String, _ size: CGFloat, _ w: UIFont.Weight, _ c: RGB, _ r: CGRect) {
    (s as NSString).draw(with: r, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: [.font: UIFont.systemFont(ofSize: size, weight: w), .foregroundColor: c.ui], context: nil)
  }
  private static func box(_ ctx: CGContext, _ r: CGRect, _ radius: CGFloat, _ fill: RGB, _ line: RGB) {
    let p = UIBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), cornerRadius: radius)
    fill.ui.setFill()
    p.fill()
    line.ui.setStroke()
    p.lineWidth = 0.9
    p.stroke()
  }
  private static func badge(_ ctx: CGContext, _ r: CGRect, _ c: ParaComment, _ size: CGFloat, _ fg: RGB) {
    box(ctx, r, r.height / 2, fg.alpha(0.08), fg.alpha(0.28))
    let fs = min(max(size * 0.58, 10), 15), f = UIFont.systemFont(ofSize: fs, weight: .semibold)
    let w = (c.shown as NSString).size(withAttributes: [.font: f]).width, x = r.midX - (w + fs + 3) / 2
    icon("chat_bubble_outline_rounded", fs, fg.alpha(0.72), CGPoint(x: x, y: r.midY - fs / 2))
    (c.shown as NSString).draw(at: CGPoint(x: x + fs + 3, y: r.midY - f.lineHeight / 2), withAttributes: [.font: f, .foregroundColor: fg.alpha(0.8).ui])
  }
  private static func card(_ ctx: CGContext, _ r: CGRect, _ c: CommentCard, _ fg: RGB) {
    box(ctx, r, 14, fg.alpha(0.07), fg.alpha(0.2))
    icon(c.chapter ? "forum_outlined" : "auto_awesome_outlined", 19, fg.alpha(0.78), CGPoint(x: r.minX + 14, y: r.midY - 9.5))
    icon("chevron_right", 18, fg.alpha(0.55), CGPoint(x: r.maxX - 32, y: r.midY - 9))
    let x = r.minX + 43, w = r.width - 43 - 36
    if c.subtitle.isEmpty { text(c.label, 14, .semibold, fg.alpha(0.88), CGRect(x: x, y: r.midY - 9, width: w, height: 18)) } else {
      text(c.label, 14, .semibold, fg.alpha(0.88), CGRect(x: x, y: r.midY - 18, width: w, height: 18))
      text(c.subtitle, 12, .regular, fg.alpha(0.62), CGRect(x: x, y: r.midY + 2, width: w, height: 16))
    }
  }

  /// 選取的底色
  func select(_ r: NSRange?) {
    guard let r, r.length > 0, let m = model else { return mask1.path = nil }
    let p = UIBezierPath()
    for b in rects(r) { p.append(UIBezierPath(rect: b)) }
    mask1.fillColor = CS(.current, dark: m.dark).accent.alpha(0.28).cg
    mask1.path = p.cgPath
  }
  func rects(_ r: NSRange) -> [CGRect] { parts.flatMap { p in p.page.rects(r).map { $0.offsetBy(dx: p.origin.x, dy: p.origin.y) } } }
  func index(at p: CGPoint) -> Int? {
    guard let part = parts.last(where: { $0.origin.x <= p.x + 12 }) ?? parts.first else { return nil }
    return part.page.index(at: CGPoint(x: p.x - part.origin.x, y: p.y - part.origin.y))
  }
  func item(at p: CGPoint) -> Attachment? {
    for (page, o) in parts { if let i = page.items.first(where: { $0.0.offsetBy(dx: o.x, dy: o.y).insetBy(dx: -4, dy: -4).contains(p) }) { return i.1 } }
    return nil
  }
}

/// 一個畫面：上方章名、內容、下方時間與頁碼。直接用 CoreText 畫
final class PageView: TextCanvas {
  var ref = PageRef(chapter: 0, page: 0) { didSet { chapter = ref.chapter } }
  /// 仿真雙頁時一張紙只有半邊：0 左 1 右
  var half: Int?
  private let spinner = UIActivityIndicatorView(style: .medium)

  override init(frame: CGRect) {
    super.init(frame: frame)
    isOpaque = true
    addSubview(spinner)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func layoutSubviews() {
    super.layoutSubviews()
    spinner.center = CGPoint(x: bounds.midX, y: bounds.midY)
  }

  /// 文字區四周留白
  static func insets(_ safe: UIEdgeInsets, _ pad: CGFloat) -> UIEdgeInsets { UIEdgeInsets(top: safe.top + 34, left: pad + safe.left, bottom: safe.bottom + 30, right: pad + safe.right) }

  private var layout: ChapterLayout? { model?.layouts[ref.chapter] }
  private var safe: UIEdgeInsets { window?.safeAreaInsets ?? SafeArea.insets }

  override var parts: [(page: LaidPage, origin: CGPoint)] {
    guard let m = model, let l = layout else { return [] }
    let i = Self.insets(safe, m.pad), p = min(ref.page, m.lastPage(l))
    func at(_ k: Int, _ x: CGFloat) -> [(LaidPage, CGPoint)] { p + k < l.pages.count ? [(l.pages[p + k], CGPoint(x: x, y: i.top))] : [] }
    if let half { return at(half, half == 0 ? i.left : m.pad) }
    return (0..<m.spread).flatMap { at($0, i.left + CGFloat($0) * (m.style.width + m.pad * 2)) }
  }

  func refresh() {
    guard let m = model else { return }
    if let l = layout, ref.page > m.lastPage(l) { ref.page = m.lastPage(l) }
    backgroundColor = m.theme.bg.ui
    spinner.color = m.theme.fg.ui
    layout != nil || m.errors[ref.chapter] != nil ? spinner.stopAnimating() : spinner.startAnimating()
    select(nil)
    setNeedsDisplay()
  }

  override func draw(_ rect: CGRect) {
    guard let m = model, let ctx = UIGraphicsGetCurrentContext() else { return }
    ctx.setFillColor(m.theme.bg.cg)
    ctx.fill(bounds)
    // 仿真雙頁時一張紙只有半邊，圖片要橫跨兩張
    if let k = m.theme.look { Backdrop.image(k, CGSize(width: bounds.width * (half == nil ? 1 : 2), height: bounds.height))?.draw(at: CGPoint(x: half == 1 ? -bounds.width : 0, y: 0)) }
    guard let l = layout else { return }
    paint(ctx)

    let i = Self.insets(safe, m.pad), left = half == 1 ? m.pad : i.left, right = half == 0 ? m.pad : i.right
    let small: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 11.5), .foregroundColor: m.theme.fg.alpha(0.45).ui]
    if half != 1 { (l.title as NSString).draw(with: CGRect(x: left, y: i.top - 25, width: bounds.width - left - right, height: 15), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: small, context: nil) }
    let y = bounds.height - i.bottom + 6, n = l.pages.count, a = min(ref.page, m.lastPage(l)), b = min(a + m.spread, n)
    if half != 1 { (Self.clock.string(from: Date()) as NSString).draw(at: CGPoint(x: left, y: y), withAttributes: small) }
    if half != 0 {
      let pct = (Double(ref.chapter) + Double(b) / Double(n)) / Double(max(m.chapters.count, 1)) * 100
      let foot = "\(b == a + 1 ? "\(b)" : "\(a + 1)-\(b)")/\(n)    \(String(format: "%.1f", pct))%" as NSString
      foot.draw(at: CGPoint(x: bounds.width - right - foot.size(withAttributes: small).width, y: y), withAttributes: small)
    }
    if m.spread == 2, half != 0 {
      ctx.setFillColor(m.theme.fg.alpha(0.12).cg)
      ctx.fill(CGRect(x: half == 1 ? 0 : i.left + m.style.width + m.pad - 0.5, y: i.top + 12, width: 1, height: m.style.height - 24))
    }
    m.drewText()
  }
  private static let clock: DateFormatter = {
    let f = DateFormatter()
    f.timeStyle = .short
    f.dateStyle = .none
    return f
  }()
}

// MARK: - 翻頁方式

@MainActor
protocol ReaderPager: UIViewController {
  func show(_ r: PageRef)
  func ready(_ i: Int)
  func turn(_ forward: Bool)
  /// 目前看得到、可以選字的畫布
  var canvases: [TextCanvas] { get }
  /// 選字時停掉
  var enabled: Bool { get set }
  var pans: [UIGestureRecognizer] { get }
}

/// 滑動、覆蓋、無動畫：三張紙輪流用，前後頁事先畫好
final class SlidePager: UIViewController, ReaderPager, UIGestureRecognizerDelegate {
  private let model: ReaderModel
  private var behind = PageView(), cur = PageView(), ahead = PageView()
  private var hasPrev = false, hasNext = false
  private var dx: CGFloat = 0
  private var anim: UIViewPropertyAnimator?
  private var target = 0
  private lazy var pan = UIPanGestureRecognizer(target: self, action: #selector(panned))
  private var cover: Bool { model.mode == .cover }

  init(_ m: ReaderModel) {
    model = m
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { fatalError() }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.clipsToBounds = true
    for v in [behind, cur, ahead] {
      v.model = model
      v.layer.shadowColor = UIColor.black.cgColor
      v.layer.shadowRadius = 8
      v.layer.shadowOffset = CGSize(width: -4, height: 0)
      view.addSubview(v)
    }
    pan.delegate = self
    pan.isEnabled = model.mode != .none
    view.addGestureRecognizer(pan)
  }
  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    if cur.bounds.size != view.bounds.size {
      for v in [behind, cur, ahead] { v.bounds = CGRect(origin: .zero, size: view.bounds.size) }
      place(0)
    }
  }

  var canvases: [TextCanvas] { [cur] }
  var pans: [UIGestureRecognizer] { [pan] }
  var enabled = true { didSet { pan.isEnabled = enabled && model.mode != .none } }

  func show(_ r: PageRef) {
    settle()
    cur.ref = r
    cur.refresh()
    sides()
    place(0)
  }
  func ready(_ i: Int) {
    if anim != nil { return }
    if i == model.current.chapter, cur.ref != model.current { return show(model.current) }
    if cur.ref.chapter == i {
      cur.refresh()
      sides()
    } else {
      // 預抓完成時，只需刷新跨章的那張紙。
      for v in [behind, ahead] where !v.isHidden && v.ref.chapter == i { v.refresh() }
    }
  }
  /// 前後頁換成正確的，提早畫好
  private func sides() {
    func set(_ v: PageView, _ r: PageRef?) -> Bool {
      v.isHidden = r == nil
      if let r {
        v.ref = r
        v.refresh()
      }
      return r != nil
    }
    hasPrev = set(behind, model.before(cur.ref))
    hasNext = set(ahead, model.after(cur.ref))
  }

  private func place(_ x: CGFloat) {
    dx = x
    let w = view.bounds.width, mid = CGPoint(x: w / 2, y: view.bounds.height / 2)
    func at(_ v: UIView, _ o: CGFloat) { v.center = CGPoint(x: mid.x + o, y: mid.y) }
    if cover {
      view.sendSubviewToBack(behind)
      view.bringSubviewToFront(ahead)
      at(behind, 0)
      at(cur, max(x, 0))
      at(ahead, w + min(x, 0))
      cur.layer.shadowOpacity = x > 0 ? Float(0.25 * (1 - x / max(w, 1))) : 0
      ahead.layer.shadowOpacity = x < 0 ? 0.25 : 0
    } else {
      at(behind, x - w)
      at(cur, x)
      at(ahead, x + w)
    }
  }

  /// 動畫跑到一半又翻：先直接到位
  private func settle() {
    guard let a = anim else { return }
    a.stopAnimation(true)
    anim = nil
    finish()
  }
  private func finish() {
    let t = target
    target = 0
    if t > 0 { (behind, cur, ahead) = (cur, ahead, behind) } else if t < 0 { (behind, cur, ahead) = (ahead, behind, cur) }
    place(0)
    if t != 0 {
      model.commit(cur.ref)
      sides()
    }
  }
  private func go(_ t: Int, _ time: TimeInterval) {
    target = t
    let w = view.bounds.width
    let a = UIViewPropertyAnimator(duration: time, controlPoint1: CGPoint(x: 0.215, y: 0.61), controlPoint2: CGPoint(x: 0.355, y: 1)) { self.place(-CGFloat(t) * w) }
    a.addCompletion { [weak self] _ in
      guard let self, self.anim === a else { return }
      self.anim = nil
      self.finish()
    }
    anim = a
    a.startAnimation()
  }

  func turn(_ f: Bool) {
    settle()
    guard f ? hasNext : hasPrev else { return model.atEdge(f) }
    if model.mode == .none {
      target = f ? 1 : -1
      finish()
    } else { go(f ? 1 : -1, 0.28) }
  }

  @objc private func panned(_ g: UIPanGestureRecognizer) {
    let x = g.translation(in: view).x, w = view.bounds.width
    switch g.state {
    case .began: settle()
    case .changed:
      let ok = x < 0 ? hasNext : hasPrev
      place(ok ? min(max(x, -w), w) : cover ? 0 : x * 0.25)
    case .ended, .cancelled:
      let v = g.velocity(in: view).x, d = x < 0 ? 1 : -1
      if !(d > 0 ? hasNext : hasPrev) {
        if abs(x) > 40 { model.atEdge(d > 0) }
        return go(0, 0.2)
      }
      let ok = g.state == .ended && (abs(x) > w * 0.35 || (abs(v) > 300 && (v < 0) == (x < 0)))
      go(ok ? d : 0, ok ? min(max(Double((w - abs(x)) / max(abs(v), 900)), 0.16), 0.3) : 0.2)
    default: break
    }
  }
  func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
    guard g === pan else { return true }
    let v = pan.velocity(in: view)
    return abs(v.x) > abs(v.y)
  }
}

/// 仿真翻頁：系統的捲頁效果；iPad 橫放時從中間翻
final class CurlPager: UIViewController, ReaderPager, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
  private final class Paper: UIViewController {
    let page = PageView()
    /// 紙的背面：同一頁反過來，淡淡透出來。系統自己畫的背面會洗白，深色模式很刺眼
    let back: Bool
    init(_ m: ReaderModel, _ r: PageRef, _ half: Int?, back b: Bool = false) {
      back = b
      super.init(nibName: nil, bundle: nil)
      page.model = m
      page.ref = r
      page.half = half
    }
    required init?(coder: NSCoder) { fatalError() }
    override func loadView() {
      if !back { return view = page }
      view = UIView()
      view.backgroundColor = page.model?.theme.bg.ui
      page.transform = CGAffineTransform(scaleX: -1, y: 1)
      page.alpha = 0.16
      view.addSubview(page)
    }
    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      if !back { return }
      page.bounds = view.bounds
      page.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
    }
    override func viewDidLoad() {
      super.viewDidLoad()
      page.refresh()
    }
  }

  private let model: ReaderModel
  private var pager: UIPageViewController!
  private var animating = false
  private var two = false

  init(_ m: ReaderModel) {
    model = m
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { fatalError() }

  override func viewDidLoad() {
    super.viewDidLoad()
    build()
  }
  private func build() {
    if let p = pager {
      p.willMove(toParent: nil)
      p.view.removeFromSuperview()
      p.removeFromParent()
    }
    two = model.spread == 2
    animating = false
    pager = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal, options: [.spineLocation: (two ? UIPageViewController.SpineLocation.mid : .min).rawValue])
    pager.isDoubleSided = true
    pager.dataSource = self
    pager.delegate = self
    // 系統的邊緣點擊翻頁跟自己的點擊區會打架
    for g in pager.gestureRecognizers where g is UITapGestureRecognizer { g.isEnabled = false }
    addChild(pager)
    pager.view.frame = view.bounds
    pager.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.addSubview(pager.view)
    pager.didMove(toParent: self)
  }

  /// 單頁時第二個是翻過去那張紙的背面
  private func papers(_ r: PageRef, back: PageRef? = nil) -> [UIViewController] { two ? [Paper(model, r, 0), Paper(model, r, 1)] : [Paper(model, r, nil), Paper(model, back ?? r, nil, back: true)] }
  private var fronts: [Paper] { (pager.viewControllers ?? []).compactMap { $0 as? Paper }.filter { !$0.back } }
  private var visible: Paper? { fronts.first }

  var canvases: [TextCanvas] { fronts.map(\.page) }
  var pans: [UIGestureRecognizer] { pager.gestureRecognizers.filter { $0 is UIPanGestureRecognizer } }
  var enabled = true { didSet { for g in pans { g.isEnabled = enabled } } }

  func show(_ r: PageRef) {
    if two != (model.spread == 2) { build() }
    animating = false
    // 沒有動畫時系統只收正面
    pager.setViewControllers(two ? papers(r) : [papers(r)[0]], direction: .forward, animated: false)
  }
  func ready(_ i: Int) {
    // 換掉目前頁，順便讓系統忘掉之前快取的「沒有下一頁」
    if i == model.current.chapter, !animating { return show(model.current) }
    for case let c as Paper in pager.children where c.page.ref.chapter == i { c.page.refresh() }
  }

  func pageViewController(_ p: UIPageViewController, viewControllerBefore v: UIViewController) -> UIViewController? {
    guard let q = v as? Paper else { return nil }
    let v = q.page
    if q.back { return Paper(model, v.ref, nil) }
    if !two { return model.before(v.ref).map { Paper(model, $0, nil, back: true) } }
    if v.half == 1 { return Paper(model, v.ref, 0) }
    return model.before(v.ref).map { Paper(model, $0, two ? 1 : nil) }
  }
  func pageViewController(_ p: UIPageViewController, viewControllerAfter v: UIViewController) -> UIViewController? {
    guard let q = v as? Paper else { return nil }
    let v = q.page
    if !two, !q.back { return model.after(v.ref) == nil ? nil : Paper(model, v.ref, nil, back: true) }
    if v.half == 0 { return Paper(model, v.ref, 1) }
    return model.after(v.ref).map { Paper(model, $0, two ? 0 : nil) }
  }
  func pageViewController(_ p: UIPageViewController, willTransitionTo l: [UIViewController]) {
    animating = true
    if model.menu { model.menu = false }
  }
  func pageViewController(_ p: UIPageViewController, didFinishAnimating finished: Bool, previousViewControllers: [UIViewController], transitionCompleted ok: Bool) {
    animating = false
    if ok { settle() }
  }
  private func settle() {
    guard let v = visible else { return }
    v.page.refresh()
    model.commit(v.page.ref)
  }

  func turn(_ f: Bool) {
    guard !animating, let v = visible else { return }
    guard let r = f ? model.after(v.page.ref) : model.before(v.page.ref) else { return model.atEdge(f) }
    animating = true
    pager.setViewControllers(papers(r, back: f ? v.page.ref : r), direction: f ? .forward : .reverse, animated: true) { [weak self] _ in
      // 系統在動畫回呼裡還沒收尾，下一輪再處理
      DispatchQueue.main.async {
        guard let self, self.animating else { return }
        self.animating = false
        self.settle()
      }
    }
  }
}

/// 上下捲動：一章接成一長條，只畫看得到的附近幾塊
final class ScrollPager: UIViewController, ReaderPager, UIScrollViewDelegate {
  private final class Slice: TextCanvas {
    var page: LaidPage?
    override var parts: [(page: LaidPage, origin: CGPoint)] { page.map { [($0, .zero)] } ?? [] }
    override func draw(_ rect: CGRect) {
      guard let m = model, let ctx = UIGraphicsGetCurrentContext() else { return }
      paint(ctx)
      m.drewText()
    }
  }

  private let model: ReaderModel
  private let scroll = UIScrollView()
  private let spinner = UIActivityIndicatorView(style: .medium)
  private let back = UIButton(type: .system), forth = UIButton(type: .system)
  private var tops: [CGFloat] = []
  private var slices: [Int: Slice] = [:]
  private var chapter = -1
  private weak var shown: ChapterLayout?
  private var quiet = false

  init(_ m: ReaderModel) {
    model = m
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { fatalError() }

  override func viewDidLoad() {
    super.viewDidLoad()
    scroll.delegate = self
    scroll.contentInsetAdjustmentBehavior = .never
    scroll.showsVerticalScrollIndicator = false
    scroll.alwaysBounceVertical = true
    photo.frame = view.bounds
    photo.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    photo.contentMode = .scaleAspectFill
    photo.clipsToBounds = true
    view.addSubview(photo)
    scroll.backgroundColor = .clear
    scroll.frame = view.bounds
    scroll.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.addSubview(scroll)
    view.addSubview(spinner)
    for (b, t, d) in [(back, "上一章", -1), (forth, "下一章", 1)] {
      b.setTitle(tr(t), for: .normal)
      b.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
      b.addAction(UIAction { [weak self] _ in
        guard let self else { return }
        self.model.open(self.model.current.chapter + d)
      }, for: .touchUpInside)
      scroll.addSubview(b)
    }
  }
  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    spinner.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
    if let k = model.theme.look, photo.image?.size != view.bounds.size { photo.image = Backdrop.image(k, view.bounds.size) }
  }
  /// 圖片背景固定不動，只有字在捲
  private let photo = UIImageView()

  var canvases: [TextCanvas] { Array(slices.values) }
  var pans: [UIGestureRecognizer] { [] }
  var enabled: Bool {
    get { scroll.isScrollEnabled }
    set { scroll.isScrollEnabled = newValue }
  }

  private var insets: UIEdgeInsets { PageView.insets(view.window?.safeAreaInsets ?? SafeArea.insets, model.pad) }

  func show(_ r: PageRef) {
    quiet = true
    defer { quiet = false }
    scroll.setContentOffset(scroll.contentOffset, animated: false)
    for s in slices.values { s.removeFromSuperview() }
    slices = [:]
    tops = []
    chapter = r.chapter
    view.backgroundColor = model.theme.bg.ui
    photo.image = model.theme.look.flatMap { Backdrop.image($0, view.bounds.size) }
    spinner.color = model.theme.fg.ui
    let l = model.layouts[r.chapter]
    shown = l
    back.isHidden = l == nil
    forth.isHidden = l == nil
    guard let l else {
      scroll.contentSize = .zero
      if model.errors[r.chapter] == nil { spinner.startAnimating() }
      return
    }
    spinner.stopAnimating()
    let i = insets, accent = CS(.current, dark: model.dark).accent.ui
    var y = i.top
    for p in l.pages {
      tops.append(y)
      y += p.used
    }
    y += 24
    back.tintColor = accent
    forth.tintColor = accent
    back.isEnabled = r.chapter > 0
    forth.isEnabled = r.chapter + 1 < model.chapters.count
    back.frame = CGRect(x: i.left - 12, y: y, width: 80, height: 44)
    forth.frame = CGRect(x: view.bounds.width - i.right - 68, y: y, width: 80, height: 44)
    scroll.contentSize = CGSize(width: view.bounds.width, height: y + 44 + i.bottom + 40)
    let at = model.at ?? 0, k = l.page(at: at)
    var top: CGFloat = 0
    if at > 0, tops.indices.contains(k) { top = tops[k] + (l.pages[k].rects(NSRange(location: at, length: 1)).first?.minY ?? 0) - i.top }
    scroll.contentOffset.y = min(max(top, 0), limit)
    fill()
  }
  private var limit: CGFloat { max(scroll.contentSize.height - scroll.bounds.height, 0) }

  func ready(_ i: Int) { if i == model.current.chapter, model.layouts[i] !== shown || shown == nil { show(model.current) } }

  private func fill() {
    guard let l = shown else { return }
    let a = scroll.contentOffset.y - 900, b = scroll.contentOffset.y + scroll.bounds.height + 900, x = insets.left
    let start = max(0, ChapterLayout.upperBound(tops.count, a) { tops[$0] } - 1)
    let end = max(start, ChapterLayout.upperBound(tops.count, b) { tops[$0] })
    for k in Array(slices.keys) where k < start || k >= end {
      slices.removeValue(forKey: k)?.removeFromSuperview()
    }
    for k in start..<end where slices[k] == nil {
      let h = l.pages[k].used
      guard tops[k] + h > a, tops[k] < b else { continue }
      let s = Slice(frame: CGRect(x: x, y: tops[k], width: model.style.width, height: h + 8))
      s.backgroundColor = .clear
      s.isOpaque = false
      s.model = model
      s.chapter = chapter
      s.page = l.pages[k]
      scroll.insertSubview(s, at: 0)
      slices[k] = s
    }
  }

  func scrollViewDidScroll(_ s: UIScrollView) {
    if quiet { return }
    fill()
    if model.menu, s.isDragging { model.menu = false }
  }
  func scrollViewWillBeginDragging(_ s: UIScrollView) { model.detach() }
  /// 朗讀到畫面外時捲過去
  func follow(_ p: Int) {
    guard let l = shown, chapter == model.current.chapter, !scroll.isDragging else { return }
    let k = l.page(at: p)
    guard tops.indices.contains(k) else { return }
    let y = tops[k] + (l.pages[k].rects(NSRange(location: p, length: 1)).first?.minY ?? 0), h = scroll.bounds.height, o = scroll.contentOffset.y
    if y >= o + h * 0.08, y <= o + h * 0.75 { return }
    scroll.setContentOffset(CGPoint(x: 0, y: min(max(y - h * 0.15, 0), limit)), animated: true)
  }
  func scrollViewDidEndDecelerating(_ s: UIScrollView) { save() }
  func scrollViewDidEndScrollingAnimation(_ s: UIScrollView) { save() }
  func scrollViewDidEndDragging(_ s: UIScrollView, willDecelerate d: Bool) {
    if s.contentOffset.y > limit + 60, shown != nil {
      if model.current.chapter + 1 < model.chapters.count { model.open(model.current.chapter + 1) } else { model.atEdge(true) }
    } else if !d { save() }
  }

  /// 記下畫面最上面是哪個字
  private func save() {
    guard let l = shown, chapter == model.current.chapter else { return }
    let y = scroll.contentOffset.y + insets.top + 4
    let k = ChapterLayout.upperBound(tops.count, y) { tops[$0] } - 1
    guard scroll.contentOffset.y > 1, k >= 0 else { return model.commit(PageRef(chapter: chapter, page: 0), scroll: 0) }
    model.commit(PageRef(chapter: chapter, page: k), scroll: l.pages[k].index(at: CGPoint(x: 0, y: y - tops[k])) ?? l.pages[k].start)
  }

  func turn(_ f: Bool) {
    guard shown != nil else { return }
    let h = scroll.bounds.height - 100
    if f, scroll.contentOffset.y >= limit - 2 {
      model.current.chapter + 1 < model.chapters.count ? model.open(model.current.chapter + 1) : model.atEdge(true)
    } else if !f, scroll.contentOffset.y <= 0 {
      model.current.chapter > 0 ? model.open(model.current.chapter - 1) : model.atEdge(false)
    } else {
      scroll.setContentOffset(CGPoint(x: 0, y: min(max(scroll.contentOffset.y + (f ? h : -h), 0), limit)), animated: true)
    }
  }
  private var lastSave = Date()
  /// 自動捲動；到底了回傳 false
  func advance(_ d: CGFloat) -> Bool {
    if scroll.isDragging || scroll.isDecelerating { return true }
    if scroll.contentOffset.y >= limit - 1 { return false }
    scroll.contentOffset.y = min(scroll.contentOffset.y + d, limit)
    if Date().timeIntervalSince(lastSave) > 5 {
      lastSave = Date()
      save()
    }
    return true
  }
}

// MARK: - 閱讀畫面

final class ReaderController: UIViewController, UIGestureRecognizerDelegate, UIEditMenuInteractionDelegate {
  private let model: ReaderModel
  private var pager: ReaderPager!
  private let stage = UIView()
  private let ribbon = Ribbon(), hint = UILabel()
  private lazy var tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
  private lazy var pull = UIPanGestureRecognizer(target: self, action: #selector(pulled))
  private lazy var press = UILongPressGestureRecognizer(target: self, action: #selector(pressed))
  private lazy var edit = UIEditMenuInteraction(delegate: self)
  private lazy var volume = VolumeKeys { [weak self] in self?.pager.turn($0) }

  init(_ m: ReaderModel) {
    model = m
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { fatalError() }

  override func viewDidLoad() {
    super.viewDidLoad()
    stage.frame = view.bounds
    stage.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    hint.font = .systemFont(ofSize: 13)
    hint.textAlignment = .center
    view.addSubview(hint)
    view.addSubview(stage)
    view.addSubview(ribbon)
    for h in handles {
      h.isHidden = true
      view.addSubview(h)
      h.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(dragged)))
    }
    build()
    tap.delegate = self
    pull.delegate = self
    press.minimumPressDuration = 0.4
    for g in [tap, pull, press] as [UIGestureRecognizer] { view.addGestureRecognizer(g) }
    view.addInteraction(edit)

    model.onReady = { [weak self] in
      self?.pager.ready($0)
      self?.mark()
    }
    model.onStyle = { [weak self] rebuild in
      guard let self else { return }
      self.clear()
      if rebuild { self.build() } else { self.pager.show(self.model.current) }
    }
    model.onJump = { [weak self] in
      self?.clear()
      self?.pager.show($0)
    }
    model.onTurn = { [weak self] in self?.pager.turn($0) }
    model.onScroll = { [weak self] in (self?.pager as? ScrollPager)?.advance($0) ?? true }
    model.onSize = { [weak self] in
      self?.view.setNeedsLayout()
      self?.volume.sync()
    }
    model.onMark = { [weak self] in self?.mark() }
    model.onSpeak = { [weak self] in for c in self?.pager.canvases ?? [] { c.setNeedsDisplay() } }
    model.onFollow = { [weak self] in (self?.pager as? ScrollPager)?.follow($0) }
    #if DEBUG
      NotificationCenter.default.addObserver(forName: Smoke.turn, object: nil, queue: .main) { [weak self] n in
        let f = n.object as? Bool ?? true
        Task { @MainActor in self?.pager.turn(f) }
      }
    #endif
  }
  override func viewDidAppear(_ a: Bool) {
    super.viewDidAppear(a)
    model.setAppDark(traitCollection.userInterfaceStyle == .dark)
    volume.visible = true
    view.setNeedsLayout()
  }
  override func viewWillDisappear(_ a: Bool) {
    super.viewWillDisappear(a)
    volume.visible = false
  }
  override func traitCollectionDidChange(_ p: UITraitCollection?) {
    super.traitCollectionDidChange(p)
    // 切到背景時系統會兩種外觀各拍一張，不算數
    if UIApplication.shared.applicationState != .background { model.setAppDark(traitCollection.userInterfaceStyle == .dark) }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    // 從漫畫頁原地換過來時，第一次排版還沒掛到視窗上
    guard view.bounds.width > 0 else { return }
    let i = PageView.insets(view.window?.safeAreaInsets ?? SafeArea.insets, model.pad), w = view.bounds.width, h = view.bounds.height
    let two = model.mode != .scroll && w >= 700 && w > h * 1.05
    let inner = w - i.left - i.right
    model.setSize(CGSize(width: two ? (inner - model.pad * 2) / 2 : inner, height: h - i.top - i.bottom), spread: two ? 2 : 1)
    mark()
  }

  private func build() {
    if let p = pager {
      p.willMove(toParent: nil)
      p.view.removeFromSuperview()
      p.removeFromParent()
    }
    pager = model.mode == .scroll ? ScrollPager(model) : model.mode == .curl ? CurlPager(model) : SlidePager(model)
    addChild(pager)
    pager.view.frame = stage.bounds
    pager.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    stage.addSubview(pager.view)
    pager.didMove(toParent: self)
    for g in pager.pans { g.require(toFail: pull) }
    pager.show(model.current)
    view.setNeedsLayout()
  }

  // MARK: 點擊

  @objc private func tapped(_ g: UITapGestureRecognizer) {
    if sel != nil { return clear() }
    if model.menu {
      model.menu = false
      return
    }
    for c in pager.canvases {
      guard let a = c.item(at: g.location(in: c)) else { continue }
      switch a.kind {
      case .badge(let c): return CommentSheet.show(c.url, c.title)
      case .card(let c): return CommentSheet.show(c.url, c.title)
      case .image: break
      }
    }
    switch TapZones.load().action(g.location(in: view), view.bounds.size) {
    case "prev": pager.turn(false)
    case "next": pager.turn(true)
    case "menu": model.menu = true
    default: break
    }
  }
  func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive t: UITouch) -> Bool { !(t.view is UIControl) && !(t.view is Handle) }
  func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
    guard g === pull else { return true }
    let v = pull.velocity(in: view)
    return model.mode != .scroll && !model.menu && sel == nil && v.y > 0 && v.y > abs(v.x) * 1.7
  }

  // MARK: 下拉書籤

  private static let trigger: CGFloat = 90
  @objc private func pulled(_ g: UIPanGestureRecognizer) {
    let d = min(max(g.translation(in: view).y, 0), 160), on = model.mark != nil, go = d >= Self.trigger
    switch g.state {
    case .began, .changed:
      hint.text = tr(go ? (on ? "放開移除書籤" : "放開加入書籤") : on ? "下拉移除書籤" : "下拉加入書籤")
      hint.textColor = model.theme.fg.alpha(0.7).ui
      hint.alpha = min(d / Self.trigger, 1)
      hint.frame = CGRect(x: 0, y: SafeArea.top + 4, width: view.bounds.width, height: 18)
      view.backgroundColor = model.theme.bg.ui
      stage.transform = CGAffineTransform(translationX: 0, y: d * 0.45)
      ribbon.transform = stage.transform
      ribbon.isHidden = !on && !go
    default:
      if g.state == .ended, go {
        UISelectionFeedbackGenerator().selectionChanged()
        model.toggleMark()
      }
      UIView.animate(withDuration: 0.18) {
        self.stage.transform = .identity
        self.ribbon.transform = .identity
        self.hint.alpha = 0
      }
      mark()
    }
  }
  private func mark() {
    ribbon.isHidden = model.mark == nil || model.mode == .scroll
    ribbon.color = CS(.current, dark: traitCollection.userInterfaceStyle == .dark).accent
    ribbon.frame = CGRect(x: view.bounds.width - SafeArea.insets.right - model.pad - 20, y: 0, width: 16, height: 30)
  }
  /// 緞帶，下緣有 V 形缺口
  private final class Ribbon: UIView {
    var color = RGB(0) { didSet { if color != oldValue { setNeedsDisplay() } } }
    override init(frame: CGRect) {
      super.init(frame: frame)
      isOpaque = false
      isUserInteractionEnabled = false
      isHidden = true
      contentMode = .redraw
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ rect: CGRect) {
      let w = bounds.width, h = bounds.height, p = UIBezierPath()
      p.move(to: .zero)
      for q in [CGPoint(x: w, y: 0), CGPoint(x: w, y: h), CGPoint(x: w / 2, y: h - w * 0.45), CGPoint(x: 0, y: h)] { p.addLine(to: q) }
      p.close()
      color.ui.setFill()
      p.fill()
    }
  }

  // MARK: 選字

  private final class Handle: UIView {
    override init(frame: CGRect) {
      super.init(frame: CGRect(x: 0, y: 0, width: 40, height: 40))
      let d = UIView(frame: CGRect(x: 14, y: 4, width: 12, height: 12))
      d.layer.cornerRadius = 6
      d.tag = 1
      addSubview(d)
    }
    required init?(coder: NSCoder) { fatalError() }
    var color: UIColor? { didSet { viewWithTag(1)?.backgroundColor = color } }
  }
  private let handles = [Handle(), Handle()]
  private var sel: NSRange?
  private var anchor = NSRange()

  private func hit(_ p: CGPoint) -> Int? {
    let l = pager.canvases
    let c = l.first { $0.convert($0.bounds, to: view).insetBy(dx: -40, dy: 0).contains(p) } ?? l.min { abs($0.convert($0.bounds, to: view).midY - p.y) < abs($1.convert($1.bounds, to: view).midY - p.y) }
    return c.flatMap { $0.index(at: view.convert(p, to: $0)) }
  }
  private var layout: ChapterLayout? { model.layouts[model.current.chapter] }

  /// 長按選一個詞，不放開可以繼續拉
  @objc private func pressed(_ g: UILongPressGestureRecognizer) {
    guard let l = layout, let i = hit(g.location(in: view)) else { return }
    switch g.state {
    case .began:
      if model.menu { return }
      anchor = word(l.text, i)
      if l.string(anchor).trimmed.isEmpty { return }
      UISelectionFeedbackGenerator().selectionChanged()
      pager.enabled = false
      model.stopAuto()
      select(anchor)
    case .changed: if sel != nil { select(NSUnionRange(anchor, NSRange(location: i, length: 1))) }
    case .ended, .cancelled: if sel != nil { popup() }
    default: break
    }
  }
  private func word(_ t: NSString, _ i: Int) -> NSRange {
    let p = t.paragraphRange(for: NSRange(location: i, length: 0)), s = t.substring(with: p) as CFString
    if let k = CFStringTokenizerCreate(nil, s, CFRange(location: 0, length: p.length), kCFStringTokenizerUnitWord, Locale(identifier: "zh-Hant") as CFLocale), !CFStringTokenizerGoToTokenAtIndex(k, i - p.location).isEmpty {
      let r = CFStringTokenizerGetCurrentTokenRange(k)
      if r.length > 0 { return NSRange(location: p.location + r.location, length: r.length) }
    }
    return t.rangeOfComposedCharacterSequence(at: i)
  }

  private func select(_ r: NSRange) {
    sel = r
    var boxes: [CGRect] = []
    for c in pager.canvases {
      c.select(r)
      boxes += c.rects(r).map { c.convert($0, to: view) }
    }
    let l = boxes.sorted { ($0.minX > view.bounds.midX && model.spread == 2 ? 1 : 0, $0.minY) < ($1.minX > view.bounds.midX && model.spread == 2 ? 1 : 0, $1.minY) }
    let color = CS(.current, dark: traitCollection.userInterfaceStyle == .dark).accent.ui
    for h in handles {
      h.color = color
      h.isHidden = l.isEmpty
    }
    if let a = l.first, let b = l.last {
      handles[0].center = CGPoint(x: a.minX - 4, y: a.maxY + 10)
      handles[1].center = CGPoint(x: b.maxX + 4, y: b.maxY + 10)
    }
  }
  @objc private func dragged(_ g: UIPanGestureRecognizer) {
    guard let s = sel, let h = g.view as? Handle else { return }
    if g.state == .began {
      edit.dismissMenu()
      anchor = h === handles[0] ? NSRange(location: NSMaxRange(s) - 1, length: 1) : NSRange(location: s.location, length: 1)
    }
    var p = g.location(in: view)
    p.y -= 28
    if let i = hit(p) { select(NSUnionRange(anchor, NSRange(location: i, length: 1))) }
    if g.state == .ended || g.state == .cancelled { popup() }
  }
  private func popup() { edit.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: CGPoint(x: view.bounds.midX, y: handles[0].center.y - 40))) }

  private func clear() {
    guard sel != nil else { return }
    sel = nil
    edit.dismissMenu()
    for c in pager.canvases { c.select(nil) }
    for h in handles { h.isHidden = true }
    pager.enabled = true
  }

  func editMenuInteraction(_ i: UIEditMenuInteraction, targetRectFor c: UIEditMenuConfiguration) -> CGRect {
    let l = pager.canvases.flatMap { c in sel.map { c.rects($0).map { c.convert($0, to: view) } } ?? [] }
    return l.dropFirst().reduce(l.first ?? .zero) { $0.union($1) }
  }
  func editMenuInteraction(_ i: UIEditMenuInteraction, menuFor c: UIEditMenuConfiguration, suggestedActions: [UIMenuElement]) -> UIMenu? {
    func item(_ t: String, _ f: @escaping (NSRange, String) -> Void) -> UIAction {
      UIAction(title: tr(t)) { [weak self] _ in
        guard let self, let r = self.sel, let l = self.layout else { return }
        let s = l.string(r)
        self.clear()
        f(r, s)
      }
    }
    return UIMenu(children: [
      item("複製") { _, s in
        UIPasteboard.general.string = s
        Overlay.toast(tr("已複製"))
      },
      item("從這裡讀") { [weak self] r, _ in self?.model.speak(from: r.location) },
      item("淨化") { [weak self] r, s in
        guard let self, let l = self.layout else { return }
        let b = self.model.book
        Nav.push { RuleEditor(pattern: s.trimmed, book: b, sample: l.string(l.paragraph(at: r.location)).trimmed) { [weak self] n in
          self?.model.reloadChapter(forget: false)
          Overlay.toast("已套用淨化規則「\(n)」")
        } }
      },
      item("書籤") { [weak self] r, s in self?.model.addMark(at: r.location, s) },
    ])
  }
}

struct ReaderPages: UIViewControllerRepresentable {
  let model: ReaderModel
  func makeUIViewController(context: Context) -> ReaderController { ReaderController(model) }
  func updateUIViewController(_ c: ReaderController, context: Context) {}
}
