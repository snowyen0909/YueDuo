import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 一個 SwiftUI 畫面，外面包好配色
final class Host: UIHostingController<AnyView> {
  /// 閱讀器關掉，免得跟翻頁打架
  var swipeBack = true
  /// 用開書動畫進來的，返回時合上
  var opened: BookOpen.Info?
  /// 用滑的離開之後要做的事（存進度、詢問加入書架）
  var onSwipe: (() -> Void)?
  init<V: View>(clear: Bool = false, swipeBack s: Bool = true, @ViewBuilder _ v: @escaping () -> V) {
    super.init(rootView: AnyView(Themed(content: v)))
    swipeBack = s
    if clear { view.backgroundColor = .clear }
  }
  @MainActor required dynamic init?(coder: NSCoder) { fatalError() }
}

/// 沒有系統導覽列，但保留從左邊緣滑回上一頁
final class NavController: UINavigationController, UIGestureRecognizerDelegate, UINavigationControllerDelegate {
  override func viewDidLoad() {
    super.viewDidLoad()
    setNavigationBarHidden(true, animated: false)
    interactivePopGestureRecognizer?.delegate = self
    delegate = self
    #if compiler(>=6.2)
      // iOS 26 整頁都能滑返回，會跟翻頁、拉桿搶；只留左邊緣
      if #available(iOS 26, *) { interactiveContentPopGestureRecognizer?.isEnabled = false }
    #endif
  }
  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    if let w = view.window { SafeArea.insets = w.safeAreaInsets }
  }
  func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool { viewControllers.count > 1 && (topViewController as? Host)?.swipeBack != false && transitionCoordinator == nil }
  /// 從左邊緣開始的滑動，翻頁和捲動都要讓
  func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy o: UIGestureRecognizer) -> Bool { g === interactivePopGestureRecognizer && o is UIPanGestureRecognizer }
  private var swiping: Bool { [.began, .changed].contains(interactivePopGestureRecognizer?.state ?? .possible) }
  func navigationController(_ n: UINavigationController, willShow v: UIViewController, animated: Bool) {
    guard swiping, let c = n.transitionCoordinator, let h = c.viewController(forKey: .from) as? Host, h !== v else { return }
    c.animate(alongsideTransition: nil) { if !$0.isCancelled { h.onSwipe?() } }
  }
  func navigationController(_ n: UINavigationController, animationControllerFor o: UINavigationController.Operation, from f: UIViewController, to t: UIViewController) -> UIViewControllerAnimatedTransitioning? {
    if o == .push, let i = (t as? Host)?.opened { return BookOpenAnimator(i, open: true) }
    if o == .pop, !swiping, BookOpen.enabled, let i = (f as? Host)?.opened { return BookOpenAnimator(i, open: false) }
    return nil
  }
  override var childForStatusBarHidden: UIViewController? { topViewController }
  override var childForHomeIndicatorAutoHidden: UIViewController? { topViewController }
}

/// 開頁、彈窗；從任何地方都能叫，行為同 Flutter 的 Navigator
@MainActor
enum Nav {
  private static var nav: NavController? {
    var t = Overlay.top
    while let x = t {
      if let n = x as? NavController { return n }
      t = x.presentingViewController
    }
    return Overlay.window?.rootViewController as? NavController
  }
  static func push<V: View>(swipeBack: Bool = true, opening: BookOpen.Info? = nil, @ViewBuilder _ v: @escaping () -> V) {
    guard let n = nav else { return }
    // 彈窗開著時先收起來
    if let p = n.presentedViewController, !(p is NavController) { p.dismiss(animated: true) }
    let h = Host(swipeBack: swipeBack, v)
    h.opened = opening
    n.pushViewController(h, animated: true)
  }
  /// 目前這頁被滑走之後要做的事
  static func onSwipe(_ f: @escaping () -> Void) { (nav?.topViewController as? Host)?.onSwipe = f }
  static func pop() { nav?.popViewController(animated: true) }

  /// 全螢幕（閱讀器等），自己有一層導覽
  static func cover<V: View>(@ViewBuilder _ v: @escaping () -> V) {
    let n = NavController(rootViewController: Host(v))
    n.modalPresentationStyle = .fullScreen
    Overlay.top?.present(n, animated: true)
  }
  static func close(then f: (() -> Void)? = nil) { Overlay.top?.dismiss(animated: true, completion: f) }
}

/// 從下方拉出的面板
@MainActor
enum Sheet {
  private final class SheetHost: UIHostingController<AnyView>, UISheetPresentationControllerDelegate {
    var onClose: (() -> Void)?
    override func viewDidDisappear(_ a: Bool) {
      super.viewDidDisappear(a)
      if isBeingDismissed || presentingViewController == nil {
        onClose?()
        onClose = nil
      }
    }
  }

  /// [height] 是佔螢幕的比例；nil 依內容高度
  static func show<V: View>(_ height: CGFloat? = nil, onClose: (() -> Void)? = nil, @ViewBuilder _ v: @escaping () -> V) {
    guard let top = Overlay.top else { return }
    let full = UIScreen.main.bounds.height
    let h = SheetHost(rootView: AnyView(Themed { SheetFrame(fit: height == nil, content: v) }))
    h.onClose = onClose
    h.view.backgroundColor = .clear
    if let s = h.sheetPresentationController {
      let want = height.map { full * $0 } ?? min(h.sizeThatFits(in: CGSize(width: top.view.bounds.width, height: full * 0.88)).height, full * 0.88)
      s.detents = [.custom { min(want, $0.maximumDetentValue) }]
      s.preferredCornerRadius = 28
    }
    top.present(h, animated: true)
  }

  private struct SheetFrame<V: View>: View {
    @Environment(\.cs) private var cs
    let fit: Bool
    @ViewBuilder let content: () -> V
    var body: some View {
      VStack(spacing: 0) {
        Capsule().fill(cs.soft.alpha(0.6).color).frame(width: 32, height: 4).padding(.vertical, 14)
        if fit { content() } else { content().frame(maxHeight: .infinity, alignment: .top) }
      }
      .frame(maxWidth: .infinity)
      .background(cs.card.color.ignoresSafeArea())
    }
  }

  /// 選一項
  static func pick(_ items: [(icon: String, title: String)], _ f: @escaping (Int) -> Void) {
    show {
      VStack(spacing: 0) {
        ForEach(items.indices, id: \.self) { i in
          ListRow(icon: items[i].icon, title: items[i].title) { Nav.close { f(i) } }
        }
      }.padding(.bottom, 8)
    }
  }
}

/// 對話框，外觀同正式版（圓角卡片、右下按鈕）
@MainActor
enum Dialog {
  struct Action {
    var title: String, filled = false, danger = false
    var enabled: () -> Bool = { true }
    var run: () -> Void = {}
  }

  static func show<V: View>(_ title: String? = nil, dismissable: Bool = true, actions: [Action], onClose: (() -> Void)? = nil, @ViewBuilder _ v: @escaping () -> V) {
    guard let top = Overlay.top else { return }
    let h = Host(clear: true) { Frame(title: title, dismissable: dismissable, actions: actions, onClose: onClose, content: v) }
    h.modalPresentationStyle = .overFullScreen
    h.modalTransitionStyle = .crossDissolve
    top.present(h, animated: true)
  }

  private struct Frame<V: View>: View {
    @Environment(\.cs) private var cs
    let title: String?, dismissable: Bool
    let actions: [Action]
    let onClose: (() -> Void)?
    @ViewBuilder let content: () -> V
    /// 內容裡的狀態改變時按鈕可用與否也要更新
    @State private var tick = 0
    var body: some View {
      ZStack {
        Color.black.opacity(0.54).ignoresSafeArea().onTapGesture { if dismissable { Nav.close(then: onClose) } }
        VStack(alignment: .leading, spacing: 16) {
          if let title { Text(tr(title)).fs(22, .heavy) }
          ScrollView { content().frame(maxWidth: .infinity, alignment: .leading) }.scrollBounceBehavior(.basedOnSize).fixedSize(horizontal: false, vertical: true)
          Buttons(actions: actions, tick: tick)
        }
        .padding(24)
        .background(cs.card.color, in: RoundedRectangle(cornerRadius: 24))
        .frame(maxWidth: 420, maxHeight: 640).padding(.horizontal, 32)
        .onReceive(Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()) { _ in tick += 1 }
      }
    }
  }

  /// 只更新可不可按，不重建按鈕：重建的瞬間按下去會沒反應
  private struct Buttons: View {
    let actions: [Action]
    let tick: Int
    var body: some View {
      HStack(spacing: 8) {
        Spacer()
        ForEach(actions.indices, id: \.self) { i in
          let a = actions[i]
          Button { Nav.close(then: a.run) } label: { Text(tr(a.title)) }
            .buttonStyle(FilledStyle(kind: a.filled ? (a.danger ? .danger : .primary) : .text, height: 40)).disabled(!a.enabled())
        }
      }
    }
  }

  static func confirm(_ title: String, _ message: String? = nil, ok: String = "確定", danger: Bool = false, _ f: @escaping () -> Void) {
    show(title, actions: [Action(title: "取消"), Action(title: ok, filled: true, danger: danger, run: f)]) { if let message { Text(tr(message)).fs(14).lineSpacing(5) } }
  }
  static func message(_ title: String?, _ text: String) {
    show(title, actions: [Action(title: "好")]) { Text(text).fs(14).lineSpacing(5).textSelection(.enabled) }
  }

  private final class Box: ObservableObject {
    @Published var text: String
    init(_ s: String) { text = s }
  }
  static func prompt(_ title: String, _ initial: String = "", hint: String = "", ok: String = "確定", secure: Bool = false, allowEmpty: Bool = false, _ f: @escaping (String) -> Void) {
    let b = Box(initial)
    func done() { if allowEmpty || !b.text.trimmed.isEmpty { f(b.text.trimmed) } }
    show(title, actions: [Action(title: "取消"), Action(title: ok, filled: true, run: done)]) { PromptField(box: b, hint: hint, secure: secure) { Nav.close(then: done) } }
  }
  private struct PromptField: View {
    @ObservedObject var box: Box
    let hint: String, secure: Bool, submit: () -> Void
    @FocusState private var on: Bool
    var body: some View {
      InputBox { if secure { SecureField(tr(hint), text: $box.text) } else { TextField(tr(hint), text: $box.text) } }
        .focused($on).onSubmit(submit).onAppear { on = true }.textInputAutocapitalization(.never).autocorrectionDisabled()
    }
  }
}

/// 選檔與存檔
@MainActor
enum Files {
  private final class Delegate: NSObject, UIDocumentPickerDelegate {
    let done: ([URL]) -> Void
    var end: () -> Void = {}
    init(_ f: @escaping ([URL]) -> Void) { done = f }
    func documentPicker(_ c: UIDocumentPickerViewController, didPickDocumentsAt u: [URL]) {
      Files.current = nil
      done(u)
      end()
    }
    func documentPickerWasCancelled(_ c: UIDocumentPickerViewController) {
      Files.current = nil
      end()
    }
  }
  private static var current: Delegate?

  /// 選好的檔案已複製到暫存區，直接讀
  static func pick(_ types: [UTType], multiple: Bool = false, _ f: @escaping ([URL]) -> Void) {
    let p = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
    p.allowsMultipleSelection = multiple
    let d = Delegate(f)
    current = d
    p.delegate = d
    Overlay.top?.present(p, animated: true)
  }
  static func save(_ name: String, _ data: Data, _ f: @escaping () -> Void = {}) {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent(name)
    do { try data.write(to: u) } catch { return Overlay.toast(error.localizedDescription) }
    save(file: u, f)
  }
  /// 存出暫存檔，存完或取消就刪掉
  static func save(file u: URL, _ f: @escaping () -> Void = {}) {
    let p = UIDocumentPickerViewController(forExporting: [u], asCopy: true)
    let d = Delegate { _ in f() }
    d.end = { try? FileManager.default.removeItem(at: u) }
    current = d
    p.delegate = d
    Overlay.top?.present(p, animated: true)
  }
}
