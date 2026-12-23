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
  final class Anchor: UIView {}
  private struct Weak { weak var v: Anchor? }
  private static var anchors: [String: [Weak]] = [:]
  /// 下一次推進來的頁面要用動畫
  static var pending: Info?

  final class Info {
    let id: String
    var rect: CGRect
    let cover: UIImage
    init(_ i: String, _ r: CGRect, _ c: UIImage) {
      id = i
      rect = r
      cover = c
    }
  }

  static func register(_ id: String, _ v: Anchor) {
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

  static func prepare(_ b: Book) {
    pending = nil
    guard Prefs.shared.bool("bookOpenAnim"), b.type != 1, b.type != 4, !UIAccessibility.isReduceMotionEnabled, let v = find(b.id, near: TouchWindow.last), let w = v.window else { return }
    let r = v.convert(v.bounds, to: nil)
    let img = UIGraphicsImageRenderer(bounds: CGRect(origin: .zero, size: r.size)).image { c in
      c.cgContext.translateBy(x: -r.minX, y: -r.minY)
      w.drawHierarchy(in: w.bounds, afterScreenUpdates: false)
    }
    pending = Info(b.id, r, img)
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
  private var link: CADisplayLink?
  private var step: (CGFloat) -> Void = { _ in }
  private var finish: () -> Void = {}
  private var began: CFTimeInterval = 0
  init(_ i: BookOpen.Info, open o: Bool) {
    info = i
    open = o
  }
  private var time: Double { open ? 0.52 : 0.46 }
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
    let full = box.bounds, src = info.rect
    // 封面綁在左邊轉
    let hinge = UIView(frame: src)
    hinge.isUserInteractionEnabled = false
    let cover = UIImageView(image: info.cover)
    cover.layer.anchorPoint = CGPoint(x: 0, y: 0.5)
    cover.layer.cornerRadius = 6
    cover.clipsToBounds = true
    cover.layer.isDoubleSided = false
    let shade = UIView()
    shade.backgroundColor = .black
    cover.addSubview(shade)
    hinge.addSubview(cover)
    box.addSubview(hinge)
    let clips = page.clipsToBounds, radius = page.layer.cornerRadius
    page.clipsToBounds = true
    step = { v in
      // 前後慢、中間快
      let t = v < 0.5 ? 4 * v * v * v : 1 - pow(-2 * v + 2, 3) / 2
      let r = CGRect(x: src.minX * (1 - t), y: src.minY * (1 - t), width: src.width + (full.width - src.width) * t, height: src.height + (full.height - src.height) * t)
      let sx = r.width / full.width, sy = r.height / full.height
      page.transform = CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: r.midX - full.midX, ty: r.midY - full.midY)
      page.layer.cornerRadius = 6 * (1 - t) / max(sx, 0.05)
      hinge.frame = r
      cover.bounds = CGRect(origin: .zero, size: r.size)
      cover.layer.position = CGPoint(x: 0, y: r.height / 2)
      shade.frame = cover.bounds
      let a = min(t / 0.88, 1) * .pi / 2
      var m = CATransform3DIdentity
      m.m34 = -0.5 / max(r.width, 1)
      cover.layer.transform = CATransform3DRotate(m, -a, 0, 1, 0)
      cover.isHidden = a > .pi / 2 - 0.01
      shade.alpha = 0.28 * a / (.pi / 2)
    }
    finish = {
      page.transform = .identity
      page.layer.cornerRadius = radius
      page.clipsToBounds = clips
      hinge.removeFromSuperview()
      c.completeTransition(!c.transitionWasCancelled)
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    step(open ? 0 : 1)
    CATransaction.commit()
    let l = CADisplayLink(target: self, selector: #selector(tick))
    l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
    l.add(to: .main, forMode: .common)
    link = l
  }
  @objc private func tick(_ l: CADisplayLink) {
    if began == 0 { began = l.timestamp }
    let v = min((l.targetTimestamp - began) / time, 1)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    step(CGFloat(open ? v : 1 - v))
    CATransaction.commit()
    if v >= 1 {
      l.invalidate()
      link = nil
      finish()
    }
  }
}
