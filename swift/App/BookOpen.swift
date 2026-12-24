import SwiftUI
import UIKit

/// 記住最後按在哪裡，用來找出被點的是哪一張封面
final class TouchWindow: UIWindow {
  static var last = CGPoint.zero
  override func sendEvent(_ e: UIEvent) {
    if let t = e.allTouches?.first, t.phase == .began { Self.last = t.location(in: self) }
    super.sendEvent(e)
  }
}

/// 開書動畫：封面放大成整頁，像書皮一樣往左翻開；返回時反向合上
@MainActor
enum BookOpen {
  final class Anchor: UIView { var bookID = "" }
  private struct Weak { weak var v: Anchor? }
  private static var anchors: [String: [Weak]] = [:]
  static var enabled: Bool { Prefs.shared.bool("bookOpenAnim") && !UIAccessibility.isReduceMotionEnabled }

  final class Info {
    let id: String
    var rect: CGRect
    let cover: UIView
    init(_ i: String, _ r: CGRect, _ c: UIView) {
      id = i
      rect = r
      cover = c
    }
  }

  static func register(_ id: String, _ v: Anchor) {
    if v.bookID == id { return }
    if !v.bookID.isEmpty {
      anchors[v.bookID]?.removeAll { $0.v == nil || $0.v === v }
      if anchors[v.bookID]?.isEmpty == true { anchors[v.bookID] = nil }
    }
    v.bookID = id
    var l = (anchors[id] ?? []).filter { $0.v != nil && $0.v !== v }
    l.append(Weak(v: v))
    anchors[id] = l
  }
  private static func find(_ id: String, near p: CGPoint) -> UIView? {
    let l = (anchors[id] ?? []).compactMap(\.v).filter { v in
      guard let w = v.window else { return false }
      return w.bounds.intersects(v.convert(v.bounds, to: nil)) && v.bounds.width > 20
    }
    func d(_ v: UIView) -> CGFloat {
      let r = v.convert(v.bounds, to: nil)
      return hypot(max(r.minX - p.x, 0, p.x - r.maxX), max(r.minY - p.y, 0, p.y - r.maxY))
    }
    return l.min { d($0) < d($1) }
  }

  static func prepare(_ b: Book) -> Info? {
    guard enabled, b.type != 1, b.type != 4, let v = find(b.id, near: TouchWindow.last), let w = v.window else { return nil }
    let r = v.convert(v.bounds, to: w)
    // 封面已在背景解碼。無圖的線裝書才需要截取一小塊畫面。
    if let image = CoverLoader.cached(b.id + b.coverUrl) {
      let cover = UIImageView(image: image)
      cover.contentMode = .scaleAspectFill
      return Info(b.id, r, cover)
    }
    guard w.bounds.contains(r), let cover = w.resizableSnapshotView(from: r, afterScreenUpdates: false, withCapInsets: .zero) else { return nil }
    return Info(b.id, r, cover)
  }
  static func refresh(_ i: Info) { if let v = find(i.id, near: CGPoint(x: i.rect.midX, y: i.rect.midY)) { i.rect = v.convert(v.bounds, to: nil) } }
}

struct CoverAnchor: UIViewRepresentable {
  let id: String
  func makeUIView(context: Context) -> BookOpen.Anchor {
    let v = BookOpen.Anchor()
    v.isUserInteractionEnabled = false
    return v
  }
  func updateUIView(_ v: BookOpen.Anchor, context: Context) { BookOpen.register(id, v) }
}

final class BookOpenAnimator: NSObject, UIViewControllerAnimatedTransitioning {
  private let info: BookOpen.Info, open: Bool
  init(_ i: BookOpen.Info, open o: Bool) {
    info = i
    open = o
  }
  private var time: Double { open ? 0.42 : 0.36 }
  func transitionDuration(using c: UIViewControllerContextTransitioning?) -> TimeInterval { time }

  func animateTransition(using c: UIViewControllerContextTransitioning) {
    guard let from = c.viewController(forKey: .from), let to = c.viewController(forKey: .to) else { return c.completeTransition(false) }
    let box = c.containerView, page: UIView = open ? to.view : from.view
    to.view.frame = c.finalFrame(for: to)
    if open { box.addSubview(to.view) } else {
      box.insertSubview(to.view, at: 0)
      to.view.layoutIfNeeded()
      BookOpen.refresh(info)
    }
    page.layoutIfNeeded()
    // 只在開始時佈局一次。閱讀器保持最終尺寸，縮放和沿書脊旋轉交由 Core Animation。
    let full = box.bounds, src = box.convert(info.rect, from: nil)
    let small = CGAffineTransform(a: src.width / full.width, b: 0, c: 0, d: src.height / full.height,
                                  tx: src.midX - full.midX, ty: src.midY - full.midY)
    let hinge = UIView(frame: full)
    hinge.isUserInteractionEnabled = false
    let cover = info.cover
    cover.layer.anchorPoint = CGPoint(x: 0, y: 0.5)
    cover.bounds = hinge.bounds
    cover.layer.position = CGPoint(x: 0, y: full.height / 2)
    cover.layer.isDoubleSided = false
    cover.clipsToBounds = true
    let shade = UIView(frame: cover.bounds)
    shade.backgroundColor = .black
    cover.addSubview(shade)
    hinge.addSubview(cover)
    box.addSubview(hinge)
    let clips = page.clipsToBounds, radius = page.layer.cornerRadius
    page.clipsToBounds = true
    var perspective = CATransform3DIdentity
    perspective.m34 = -0.5 / max(full.width, 1)
    let turned = CATransform3DRotate(perspective, -.pi * 0.53, 0, 1, 0)
    func pose(_ expanded: Bool) {
      page.transform = expanded ? .identity : small
      hinge.transform = page.transform
      page.layer.cornerRadius = expanded ? radius : 6 / max(small.a, 0.05)
      cover.layer.cornerRadius = page.layer.cornerRadius
      cover.layer.transform = expanded ? turned : perspective
      shade.alpha = expanded ? 0.28 : 0
    }
    UIView.performWithoutAnimation { pose(!open) }
    UIView.animate(withDuration: time, delay: 0, options: .curveEaseInOut) {
      pose(self.open)
    } completion: { _ in
      page.transform = .identity
      page.layer.cornerRadius = radius
      page.clipsToBounds = clips
      shade.removeFromSuperview()
      cover.removeFromSuperview()
      hinge.removeFromSuperview()
      c.completeTransition(!c.transitionWasCancelled)
    }
  }
}
