import SwiftUI
import UniformTypeIdentifiers

// MARK: - 多選與拖曳

/// 長按書本放開就進入多選；書架和資料夾共用
@MainActor
final class ShelfSelect: ObservableObject {
  static let shared = ShelfSelect()
  @Published private(set) var ids: Set<String>?
  var active: Bool { ids != nil }
  var count: Int { ids?.count ?? 0 }
  func has(_ b: Book) -> Bool { ids?.contains(b.id) ?? false }
  func hasAll(_ l: [Book]) -> Bool { !l.isEmpty && l.allSatisfy(has) }
  var books: [Book] { AppState.shared.books.filter(has) }
  func start(_ b: Book) {
    UISelectionFeedbackGenerator().selectionChanged()
    ids = [b.id]
  }
  func toggle(_ b: Book) { if ids != nil { if ids!.remove(b.id) == nil { ids!.insert(b.id) } } }
  func toggleAll(_ l: [Book]) {
    let s = Set(l.map(\.id))
    ids = hasAll(l) ? ids?.subtracting(s) : ids?.union(s)
  }
  func end() { if ids != nil { ids = nil } }
}

/// 長按拖曳：放到資料夾＝放進去、放到另一本書＝合成新資料夾、原地放開＝多選
@MainActor
final class ShelfDrag: ObservableObject {
  static let shared = ShelfDrag()
  @Published var book: Book?
  /// 拖的是資料夾：碰到別的資料夾就換位置
  @Published var folder: String?
  @Published var at = CGPoint.zero
  @Published var over: String?
  /// 剛拖完，手指放開不算點擊
  var justEnded = false
  var busy: Bool { book != nil || folder != nil || justEnded }
  private var from = CGPoint.zero

  final class Marker: UIView {}
  private struct Weak { weak var v: Marker? }
  private var markers: [String: Weak] = [:]
  func register(_ id: String, _ v: Marker) { markers[id] = Weak(v: v) }

  private func hit(_ p: CGPoint) -> String? {
    markers.first { _, w in
      guard let v = w.v, v.window != nil else { return false }
      return v.convert(v.bounds, to: nil).contains(p)
    }?.key
  }
  func began(_ p: CGPoint) {
    guard !ShelfSelect.shared.active, let id = hit(p) else { return }
    if id.hasPrefix("folder|") {
      UIImpactFeedbackGenerator(style: .medium).impactOccurred()
      from = p
      at = p
      folder = String(id.dropFirst(7))
      return
    }
    guard let b = AppState.shared.books.first(where: { $0.id == id }) else { return }
    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    from = p
    at = p
    book = b
  }
  func moved(_ p: CGPoint) {
    if let f = folder {
      at = p
      if let h = hit(p), h.hasPrefix("folder|"), h != "folder|" + f {
        UISelectionFeedbackGenerator().selectionChanged()
        withAnimation(.easeOut(duration: 0.2)) { AppState.shared.placeFolder(f, at: String(h.dropFirst(7))) }
      }
      return
    }
    guard let b = book else { return }
    at = p
    let h = hit(p)
    let ok = h != nil && h != b.id && (h!.hasPrefix("folder|") ? h != "folder|" + b.group : AppState.shared.books.first { $0.id == h }?.group.isEmpty == true)
    if over != (ok ? h : nil) { over = ok ? h : nil }
  }
  func ended(_ p: CGPoint) {
    if let f = folder {
      folder = nil
      justEnded = true
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { self.justEnded = false }
      if hypot(p.x - from.x, p.y - from.y) < 24 { folderMenu(f) }
      return
    }
    guard let b = book else { return }
    let target = over
    book = nil
    over = nil
    justEnded = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { self.justEnded = false }
    if let t = target {
      if t.hasPrefix("folder|") { AppState.shared.move([b.id], to: t.dropPrefix(7)) } else { Dialog.prompt("資料夾名稱", "新資料夾") { AppState.shared.move([b.id, t], to: $0) } }
    } else if hypot(p.x - from.x, p.y - from.y) < 24 { ShelfSelect.shared.start(b) }
  }
}

private struct DropMark: UIViewRepresentable {
  let id: String
  func makeUIView(context: Context) -> ShelfDrag.Marker {
    let v = ShelfDrag.Marker()
    v.isUserInteractionEnabled = false
    return v
  }
  func updateUIView(_ v: ShelfDrag.Marker, context: Context) { ShelfDrag.shared.register(id, v) }
}

/// 掛在捲動區上的長按手勢，不影響捲動
private struct LongPressDrag: UIViewRepresentable {
  final class Finder: UIView, UIGestureRecognizerDelegate {
    // SwiftUI 的按鈕手勢會搶走長按，要允許同時辨識
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith o: UIGestureRecognizer) -> Bool { true }
    private var added = false
    override func didMoveToWindow() {
      super.didMoveToWindow()
      guard window != nil, !added else { return }
      DispatchQueue.main.async { [self] in
        var s = superview
        while let x = s, !(x is UIScrollView) { s = x.superview }
        guard let s, !added else { return }
        added = true
        let g = UILongPressGestureRecognizer(target: self, action: #selector(press))
        g.minimumPressDuration = 0.4
        g.delegate = self
        g.cancelsTouchesInView = true
        s.addGestureRecognizer(g)
      }
    }
    @objc private func press(_ g: UILongPressGestureRecognizer) {
      let p = g.location(in: nil)
      switch g.state {
      case .began:
        // 開始拖曳就停住捲動
        if let pan = (g.view as? UIScrollView)?.panGestureRecognizer, pan.isEnabled {
          pan.isEnabled = false
          pan.isEnabled = true
        }
        ShelfDrag.shared.began(p)
      case .changed: ShelfDrag.shared.moved(p)
      default: ShelfDrag.shared.ended(p)
      }
    }
  }
  func makeUIView(context: Context) -> Finder { Finder() }
  func updateUIView(_ v: Finder, context: Context) {}
}

private struct DragLayer: View {
  @ObservedObject private var drag = ShelfDrag.shared
  var body: some View {
    if let b = drag.book {
      GeometryReader { g in
        let o = g.frame(in: .global).origin
        BookCover(book: b, width: 80).opacity(0.9).position(x: drag.at.x - o.x, y: drag.at.y - o.y - 20)
      }.allowsHitTesting(false)
    } else if let f = drag.folder {
      GeometryReader { g in
        let o = g.frame(in: .global).origin
        FolderChip(name: f).position(x: drag.at.x - o.x, y: drag.at.y - o.y - 40)
      }.allowsHitTesting(false)
    }
  }
}
private struct FolderChip: View {
  @Environment(\.cs) private var cs
  let name: String
  var body: some View {
    HStack(spacing: 6) {
      Icon("folder_outlined", 18)
      Text(name).fs(14, .bold).lineLimit(1)
    }.fg(cs.bg).padding(.horizontal, 14).frame(height: 40).background(cs.ink.color, in: Capsule()).shadow(color: .black.opacity(0.25), radius: 6, y: 3)
  }
}

// MARK: - 書架

struct ShelfView: View {
  @Environment(\.cs) private var cs
  @EnvironmentObject var app: AppState
  @ObservedObject private var select = ShelfSelect.shared
  /// 上次看的那一類；那類沒有書了就看全部
  private var kind: Book.Kind? { kinds.count > 1 ? Book.Kind(rawValue: Prefs.shared.string("shelfKind")).flatMap { kinds.contains($0) ? $0 : nil } : nil }

  private var kinds: [Book.Kind] {
    let have = Set(app.books.map(\.shelfKind))
    return Book.Kind.allCases.filter(have.contains)
  }
  private var greeting: String {
    switch Calendar.current.component(.hour, from: Date()) {
    case ..<5: return "夜深了，再讀一章就睡"
    case ..<11: return "早安，今天讀點什麼？"
    case ..<14: return "午安，休息一下"
    case ..<18: return "午後，適合讀書"
    case ..<22: return "晚上好，翻開一本書"
    default: return "夜深了，再讀一章就睡"
    }
  }
  private var date: String {
    let c = Calendar.current.dateComponents([.month, .day, .weekday], from: Date())
    return "\(c.month!) 月 \(c.day!) 日　星期\(["日", "一", "二", "三", "四", "五", "六"][c.weekday! - 1])"
  }

  var body: some View {
    let kind = kind, shown = ShelfOrder.sort(kind == nil ? app.books : app.books.filter { $0.shelfKind == kind }, Prefs.shared.string("shelfSort"))
    VStack(spacing: 0) {
      if select.active { SelectHeader(scope: shown, title: kind?.rawValue ?? "全部書籍") }
      ScrollView {
        VStack(spacing: 0) {
          if !select.active {
            HStack(alignment: .top, spacing: 10) {
              VStack(alignment: .leading, spacing: 6) {
                SectionLabel(date)
                Text(tr(greeting)).fs(24, .heavy).tracking(0.5)
              }.frame(maxWidth: .infinity, alignment: .leading)
              Menu {
                Button(tr("匯入本機書籍")) { importLocalBooks() }
                Button(tr("匯入番茄書架")) { Nav.push { FanqieView() } }
              } label: { Icon("note_add_outlined", 22).fg(cs.ink).frame(width: 44, height: 44).background(cs.card.color, in: Circle()).overlay { Circle().stroke(cs.line.color, lineWidth: 1) } }.accessibilityLabel(tr("匯入書籍"))
              RoundButton(icon: "search", label: "搜尋") { Nav.push { SearchView() } }
            }.padding(EdgeInsets(top: 18, leading: 22, bottom: 6, trailing: 14))
          }
          if app.books.isEmpty {
            EmptyHint(icon: "menu_book_outlined", title: "書架還是空的", message: "匯入書源後就能搜尋找書，\n也可以匯入 TXT／EPUB。") {
              Wrap(spacing: 10, run: 10) {
                Button { Nav.push { SearchView() } } label: { IconLabel("search", "搜尋書籍") }.buttonStyle(FilledStyle())
                Button { importLocalBooks() } label: { IconLabel("note_add_outlined", "匯入本機書籍") }.buttonStyle(FilledStyle(kind: .outline))
                Button { Nav.push { FanqieView() } } label: { IconLabel("library_add_outlined", "匯入番茄書架") }.buttonStyle(FilledStyle(kind: .outline))
              }
            }.padding(.top, 90)
          } else {
            if Prefs.shared.bool("showContinueCard"), !select.active { ContinueCard(book: app.books[0]) }
            if !select.active { filter }
            let used = Set(shown.map(\.group))
            BookGrid(folders: app.folders.filter(used.contains), books: shown.filter(\.group.isEmpty), kind: kind)
          }
        }
        .background(LongPressDrag())
        .padding(.bottom, 96)
        CapsuleSpace()
      }
      .refreshable { await app.checkUpdates() }
    }
    .overlay { DragLayer() }
    .background(cs.bg.color.ignoresSafeArea())
  }

  private var filter: some View {
    let grid = Prefs.shared.string("shelfLayout") == "grid"
    return HStack(spacing: 0) {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          chip("全部 \(app.books.count)", nil)
          if kinds.count > 1 { ForEach(kinds, id: \.self) { chip($0.rawValue, $0) } }
        }.padding(1)
      }
      ShelfMenu()
      IconButton(grid ? "view_agenda_outlined" : "grid_view_outlined", grid ? "改成清單" : "改成書封", size: 20, color: cs.soft) { Prefs.shared.set("shelfLayout", grid ? "list" : "grid") }
      if app.checking { Spinner(size: 18, width: 2).frame(width: 44, height: 44) } else { IconButton("sync", "檢查更新", size: 20, color: cs.soft) { Task { await app.checkUpdates() } } }
    }.padding(EdgeInsets(top: 16, leading: 20, bottom: 12, trailing: 8))
  }
  private func chip(_ t: String, _ k: Book.Kind?) -> some View {
    let on = kind == k
    return Button { Prefs.shared.set("shelfKind", k?.rawValue ?? "") } label: {
      Text(tr(t)).fs(13, on ? .bold : .medium).fg(on ? cs.bg : cs.ink).padding(.horizontal, 16).frame(height: 36).background((on ? cs.ink : cs.card).color, in: Capsule()).overlay { Capsule().stroke((on ? cs.ink : cs.line).color) }
    }.buttonStyle(.plain)
  }
}

private let bookTypes: [UTType] = [.epub, .plainText, .pdf] + ["mobi", "azw", "azw3", "prc", "umd"].compactMap { UTType(filenameExtension: $0) }

/// 從「檔案」選書匯入
@MainActor
func importLocalBooks() {
  Files.pick(bookTypes, multiple: true) { l in Task { await AppState.shared.importBooks(l) } }
}

func readPercent(_ b: Book) -> Double { b.totalChapters > 0 ? min(Double(b.durChapterIndex + 1) / Double(b.totalChapters), 1) : 0 }
private func percentText(_ p: Double) -> String { p > 0 && p < 0.1 ? String(format: "%.1f%%", p * 100) : "\(Int((p * 100).rounded()))%" }

/// 打開書：檔案不在的本機書先請使用者重選
@MainActor
func openBook(_ b: Book) {
  if ShelfDrag.shared.justEnded { return }
  let target = ReaderTarget(book: b)
  func pickAgain() {
    Overlay.toast(tr("重新選這本書的檔案，會接回原本的進度"))
    Files.pick(bookTypes) { l in Task { await AppState.shared.importBooks(l) } }
  }
  if b.isLocal, b.type == 0, !LocalBook.isEPUB(b), !LocalBook.isPDF(b) {
    let origin = Overlay.top, screen = (Overlay.top as? UINavigationController)?.topViewController
    Task {
      let toc = await Task.detached(priority: .userInitiated) { ChapterStore.localTextToc(b) }.value
      guard let origin, Overlay.top === origin, (origin as? UINavigationController)?.topViewController === screen, origin.transitionCoordinator == nil else { return }
      guard let toc else { return pickAgain() }
      var ready = target
      ready.localToc = toc
      read(ready, fromShelf: true)
    }
    return
  }
  if ChapterStore.missingFile(b) { return pickAgain() }
  read(target, fromShelf: true)
}
@MainActor
func read(_ t: ReaderTarget, fromShelf: Bool = false) {
  var t = t
  // 聚合書源的聽書、漫畫、短劇，以前可能被存成小說
  let k = t.book.kind(in: AppState.shared.source(t.book.origin))
  if k != t.book.type {
    t.book.type = k
    AppState.shared.updateType(t.book)
  }
  Nav.push(opening: fromShelf ? BookOpen.prepare(t.book) : nil) { [t] in BookScreen(target: t) }
}

/// 讀完不在書架上的書，退出時問要不要加入
@MainActor
func askAddToShelf(_ b: Book) {
  let app = AppState.shared
  if app.removedInReader.remove(b.id) != nil { return }
  if b.isLocal || b.origin == WebVideo.origin || !Prefs.shared.bool("askAddToShelf") || app.books.contains(where: { $0.id == b.id }) { return }
  final class Box: ObservableObject { @Published var never = false }
  struct Never: View {
    @ObservedObject var box: Box
    let name: String
    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        Text("《\(name)》還不在書架上。").fs(14)
        Button { box.never.toggle() } label: {
          HStack(spacing: 8) {
            Icon(box.never ? "check_box_rounded" : "check_box_outline_blank_rounded", 22)
            Text(tr("以後不要再問")).fs(14)
          }
        }.buttonStyle(.plain)
      }
    }
  }
  let box = Box()
  func never() { if box.never { Prefs.shared.set("askAddToShelf", false) } }
  Dialog.show(
    "加入書架？",
    actions: [
      .init(title: "不用", run: never),
      .init(title: "加入書架", filled: true) {
        never()
        var n = b
        n.lastReadTime = Date().timeIntervalSince1970 * 1000
        app.addBook(n)
        Overlay.toast("已加入書架《\(b.name)》")
      },
    ]) { Never(box: box, name: b.name) }
}

private struct ContinueCard: View {
  @Environment(\.cs) private var cs
  let book: Book
  var body: some View {
    let p = readPercent(book)
    Button { openBook(book) } label: {
      HStack(alignment: .bottom, spacing: 18) {
        BookCover(book: book, width: 84)
        VStack(alignment: .leading, spacing: 0) {
          Text(tr("繼續閱讀")).fs(12, .bold).tracking(2.4).fg(legible)
          Text(book.name).fs(21, .heavy).fg(cs.heroFg).lineLimit(2).multilineTextAlignment(.leading).padding(.top, 8)
          Text(book.durChapterTitle.isEmpty ? (book.author.isEmpty ? tr("尚未開始") : book.author) : book.durChapterTitle).fs(13).fg(cs.heroFg.alpha(0.65)).lineLimit(1).padding(.top, 4)
          HStack(spacing: 10) {
            ThinProgress(value: p, track: cs.heroFg.alpha(0.15))
            Text(percentText(p)).fs(12, .bold).fg(cs.heroFg.alpha(0.8))
          }.padding(.top, 16)
        }.frame(maxWidth: .infinity, alignment: .leading)
        Icon(book.type == 1 ? "headphones" : "play_arrow_rounded", 26).foregroundStyle(.white).frame(width: 46, height: 46).background(cs.accent.color, in: Circle()).padding(.leading, -4)
      }.padding(18).background(cs.heroBg.color, in: RoundedRectangle(cornerRadius: 26))
    }.buttonStyle(.plain).padding(EdgeInsets(top: 14, leading: 16, bottom: 0, trailing: 16))
  }
  /// 主色放在深色卡片上太暗時調亮
  private var legible: RGB {
    let a = cs.accent.luminance, b = cs.heroBg.luminance
    return (max(a, b) + 0.05) / (min(a, b) + 0.05) >= 3 ? cs.accent : .lerp(cs.accent, .white, 0.5)
  }
}

private struct UpdateBadge: View {
  @Environment(\.cs) private var cs
  let n: Int
  var body: some View {
    Text("\(n)").fs(11, .heavy).foregroundStyle(.white).padding(.horizontal, 6).frame(minWidth: 22, minHeight: 22).background(CS.update.color, in: Capsule()).overlay { Capsule().stroke(cs.bg.color, lineWidth: 1.5) }
  }
}
private struct SelectMark: View {
  @Environment(\.cs) private var cs
  let on: Bool
  var body: some View {
    Circle().fill(on ? cs.accent.color : .black.opacity(0.28)).frame(width: 24, height: 24).overlay { Circle().stroke(.white, lineWidth: 1.6) }.overlay { if on { Icon("check", 15).foregroundStyle(.white) } }
  }
}

/// 書架上的書本大小；iPhone 直放依序是一排 2、3、4、5 本
enum ShelfSize {
  static let names = ["大", "標準", "小", "最小"]
  static var now: Int { min(max((Prefs.shared.value("shelfSize") as? NSNumber)?.intValue ?? 1, 0), names.count - 1) }
  static var tile: (min: CGFloat, max: CGFloat, gap: CGFloat, name: CGFloat, note: CGFloat) { [(150, 220, 16, 15, 12), (100, 124, 14, 13.5, 11), (72, 98, 12, 12, 10), (54, 71, 10, 11, 9)][now] }
  static var row: CGFloat { [80, 56, 46, 38][now] }
}

/// 排序與書本大小
private struct ShelfMenu: View {
  @Environment(\.cs) private var cs
  var body: some View {
    let sort = Binding(get: { Prefs.shared.string("shelfSort") }, set: { Prefs.shared.set("shelfSort", $0) })
    let size = Binding(get: { ShelfSize.now }, set: { Prefs.shared.set("shelfSize", $0) })
    Menu {
      Section(tr("排序")) { Picker(tr("排序"), selection: sort) { ForEach(ShelfOrder.keys.indices, id: \.self) { Text(tr(ShelfOrder.names[$0])).tag(ShelfOrder.keys[$0]) } } }
      Section(tr("書本大小")) { Picker(tr("書本大小"), selection: size) { ForEach(ShelfSize.names.indices, id: \.self) { Text(tr(ShelfSize.names[$0])).tag($0) } } }
    } label: { Icon("tune", 20).fg(cs.soft).frame(width: 44, height: 44).contentShape(Rectangle()) }.accessibilityLabel(tr("排序與大小"))
  }
}

/// 左下角有膠囊時，捲到底要能把最後一排推到它上面
struct CapsuleSpace: View {
  @ObservedObject private var aloud = ReadAloud.shared
  @ObservedObject private var hub = AudioHub.shared
  var body: some View { Color.clear.frame(height: aloud.active || hub.model != nil ? 64 : 0) }
}

/// 書架與資料夾共用的書籍排列
struct BookGrid: View {
  @Environment(\.cs) private var cs
  @EnvironmentObject var app: AppState
  @ObservedObject private var select = ShelfSelect.shared
  @ObservedObject private var drag = ShelfDrag.shared
  let folders: [String]
  let books: [Book]
  /// 只看某一類時，資料夾裡也只算那一類
  var kind: Book.Kind?
  private func inside(_ f: String) -> [Book] { ShelfOrder.sort(app.books.filter { $0.group == f && (kind == nil || $0.shelfKind == kind) }, Prefs.shared.string("shelfSort")) }

  var body: some View {
    if Prefs.shared.string("shelfLayout") == "grid" {
      LazyVGrid(columns: [GridItem(.adaptive(minimum: ShelfSize.tile.min, maximum: ShelfSize.tile.max), spacing: ShelfSize.tile.gap, alignment: .top)], spacing: 18) {
        ForEach(folders, id: \.self) { f in folderTap(f) { folderTile(f) } }
        ForEach(books) { b in bookTap(b) { tile(b) } }
      }.padding(EdgeInsets(top: 4, leading: 20, bottom: 0, trailing: 20))
    } else {
      LazyVStack(spacing: 10) {
        ForEach(folders, id: \.self) { f in folderTap(f) { folderRow(f) } }
        ForEach(books) { b in bookTap(b) { row(b) } }
      }.padding(.horizontal, 16)
    }
  }

  private func bookTap<V: View>(_ b: Book, @ViewBuilder _ v: () -> V) -> some View {
    let on = select.has(b)
    return Button {
      // 長按放手那一下不算點擊，不然剛選的又被取消
      if drag.busy { return }
      if select.active { select.toggle(b) } else { openBook(b) }
    } label: {
      v().opacity(select.active && !on ? 0.75 : drag.book?.id == b.id ? 0.25 : 1).contentShape(Rectangle())
    }.buttonStyle(.plain).background(DropMark(id: b.id)).scaleEffect(drag.over == b.id ? 1.06 : 1).animation(.easeOut(duration: 0.15), value: drag.over)
      .overlay(alignment: .topTrailing) { if select.active { SelectMark(on: on).padding(6).allowsHitTesting(false) } }
  }
  private func folderTap<V: View>(_ f: String, @ViewBuilder _ v: () -> V) -> some View {
    let l = inside(f)
    return Button {
      if drag.busy { return }
      if select.active { select.toggleAll(l) } else { Nav.push { FolderView(name: f, kind: kind) } }
    } label: { v().opacity(drag.folder == f ? 0.35 : 1).contentShape(Rectangle()) }.buttonStyle(.plain).background(DropMark(id: "folder|" + f))
      .overlay(alignment: .topTrailing) { if select.active { SelectMark(on: select.hasAll(l)).padding(6).allowsHitTesting(false) } }
  }

  private func status(_ b: Book, _ n: Int) -> String {
    let u = b.type == 2 ? "話" : "章"
    if n > 0 { return "\(n) \(u)更新" }
    if b.durChapterTitle.isEmpty { return "未開始" }
    return b.totalChapters > 0 ? "讀到 \(b.durChapterIndex + 1) / \(b.totalChapters) \(u)" : "讀到 \(percentText(readPercent(b)))"
  }

  private func tile(_ b: Book) -> some View {
    let n = app.newChapters[b.id] ?? 0
    return VStack(alignment: .leading, spacing: 0) {
      FitCover(book: b)
        .overlay(alignment: .bottomTrailing) { if b.type != 0 { Icon(b.type == 1 ? "headphones" : "photo_library_outlined", 13).foregroundStyle(.white).padding(4).background(.black.opacity(0.5), in: Circle()).padding(6) } }
        .overlay(alignment: .topTrailing) { if n > 0, !select.active { UpdateBadge(n: n).offset(x: 6, y: -6) } }
      Text(b.name).fs(ShelfSize.tile.name, .semibold).lineLimit(1).padding(.top, 8)
      Text(tr(status(b, n))).fs(ShelfSize.tile.note, n > 0 ? .bold : .regular).fg(n > 0 ? CS.update : cs.soft).lineLimit(1).padding(.top, 3)
    }
  }
  private func row(_ b: Book) -> some View {
    let n = app.newChapters[b.id] ?? 0
    return HStack(spacing: 16) {
      BookCover(book: b, width: ShelfSize.row)
      VStack(alignment: .leading, spacing: 0) {
        HStack {
          Text(b.name).fs(16, .bold).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
          if n > 0, !select.active { UpdateBadge(n: n) }
        }
        Text(b.author).fs(12.5).fg(cs.soft).lineLimit(1).padding(.top, 3)
        Text(b.durChapterTitle.isEmpty ? tr("尚未開始") : b.durChapterTitle).fs(12.5).lineLimit(1).padding(.top, 10)
        ThinProgress(value: readPercent(b)).padding(.top, 6)
      }
    }.padding(14).background(cs.card.color, in: RoundedRectangle(cornerRadius: 20))
  }
  private func folderTile(_ f: String) -> some View {
    let l = inside(f), over = drag.over == "folder|" + f
    return VStack(alignment: .leading, spacing: 0) {
      Color.clear.aspectRatio(1 / 1.38, contentMode: .fit).overlay {
        GeometryReader { g in
          let w = ((g.size.width - 22) / 2).rounded(.down)
          VStack(spacing: 6) {
            ForEach(0..<2) { r in
              HStack(spacing: 6) { ForEach(0..<2) { c in let i = r * 2 + c; if i < l.count { BookCover(book: l[i], width: w, radius: 4) } else { Color.clear.frame(width: w, height: w * 1.38) } } }
            }
          }.padding(8).frame(width: g.size.width, height: g.size.height, alignment: .top)
        }
      }
      .background((over ? cs.tint : cs.deep).color, in: RoundedRectangle(cornerRadius: 12)).overlay { if over { RoundedRectangle(cornerRadius: 12).stroke(cs.accent.color, lineWidth: 2) } }
      HStack(spacing: 4) {
        Icon("folder_outlined", 15).fg(cs.soft)
        Text(f).fs(ShelfSize.tile.name, .bold).lineLimit(1)
      }.padding(.top, 10)
      Text("\(l.count) 本").fs(ShelfSize.tile.note).fg(cs.soft).padding(.top, 4)
    }
  }
  private func folderRow(_ f: String) -> some View {
    let l = inside(f), top = Array(l.prefix(3))
    return HStack(spacing: 16) {
      ZStack(alignment: .topLeading) { ForEach(top.indices.reversed(), id: \.self) { i in BookCover(book: top[i], width: 52, radius: 4).offset(x: CGFloat(i) * 16, y: CGFloat(i) * 2) } }
        .frame(width: 56 + 16 * CGFloat(max(top.count - 1, 0)), height: 78, alignment: .topLeading)
      VStack(alignment: .leading, spacing: 4) {
        Text(f).fs(16, .bold).lineLimit(1)
        Text("\(l.count) 本書").fs(12.5).fg(cs.soft)
      }.frame(maxWidth: .infinity, alignment: .leading)
      Icon("chevron_right").fg(cs.soft)
    }.padding(14).background((drag.over == "folder|" + f ? cs.tint : cs.card).color, in: RoundedRectangle(cornerRadius: 20))
  }
}

private struct SelectHeader: View {
  @Environment(\.cs) private var cs
  @ObservedObject private var select = ShelfSelect.shared
  let scope: [Book], title: String
  var body: some View {
    HStack {
      Button(tr(select.hasAll(scope) ? "取消全選" : "全選")) { select.toggleAll(scope) }.buttonStyle(FilledStyle(kind: .text))
      VStack(spacing: 0) {
        Text(tr(title)).fs(16, .bold).lineLimit(1)
        Text(tr("已選擇 \(select.count) 本書")).fs(12).fg(cs.soft)
      }.frame(maxWidth: .infinity)
      Button(tr("完成")) { select.end() }.buttonStyle(FilledStyle(kind: .text))
    }.frame(height: 56)
  }
}

/// 多選時取代底部導覽列
struct ShelfActionBar: View {
  @Environment(\.cs) private var cs
  @EnvironmentObject var app: AppState
  @ObservedObject private var select = ShelfSelect.shared

  var body: some View {
    HStack(spacing: 0) {
      item("info_outline", "詳情", select.count == 1) { if let b = select.books.first { bookMenu(b) } }
      item("drive_file_move_outline", "移到資料夾") {
        let l = select.books
        pickFolder(app.folders, out: l.contains { !$0.group.isEmpty } ? "移出資料夾" : nil) { f in
          app.move(Set(l.map(\.id)), to: f)
          select.end()
          app.show(f.isEmpty ? "已移出資料夾" : "已移到「\(f)」")
        }
      }
      item("vertical_align_top", "置頂", Prefs.shared.string("shelfSort") == "recent") {
        app.moveToTop(select.books)
        select.end()
      }
      item("cleaning_services_outlined", "清快取") {
        let l = select.books.filter { !$0.isLocal }
        select.end()
        Task {
          for b in l { await ChapterStore.shared.clear(b) }
          app.show("已清除 \(l.count) 本書的離線快取")
        }
      }
      item("delete_outline", "移出書架", color: cs.error) {
        let l = select.books
        Dialog.confirm(l.count == 1 ? "把《\(l[0].name)》移出書架？" : "把 \(l.count) 本書移出書架？", "閱讀進度會一起刪除。", ok: "移出", danger: true) {
          l.forEach(app.removeBook)
          select.end()
        }
      }
    }.background(cs.card.color.ignoresSafeArea(edges: .bottom)).overlay(alignment: .top) { Line() }
  }
  private func item(_ i: String, _ t: String, _ on: Bool = true, color: RGB? = nil, _ f: @escaping () -> Void) -> some View {
    let ok = on && select.count > 0
    return Button(action: f) {
      VStack(spacing: 4) {
        Icon(i)
        Text(tr(t)).fs(12)
      }.fg(ok ? color ?? cs.ink : cs.ink.alpha(0.38)).frame(maxWidth: .infinity).padding(.vertical, 8).contentShape(Rectangle())
    }.buttonStyle(.plain).disabled(!ok)
  }
}

@MainActor
private func pickFolder(_ folders: [String], out: String? = nil, _ f: @escaping (String) -> Void) {
  Sheet.pick(folders.map { ("folder_outlined", $0) } + [("create_new_folder_outlined", "新資料夾")] + (out.map { [("outbox_outlined", $0)] } ?? [])) { i in
    if i < folders.count { f(folders[i]) } else if i == folders.count { Dialog.prompt("資料夾名稱", "新資料夾", f) } else { f("") }
  }
}

@MainActor
private func bookMenu(_ b: Book) {
  let app = AppState.shared
  Sheet.show {
    VStack(spacing: 0) {
      HStack(spacing: 16) {
        BookCover(book: b, width: 36, radius: 4)
        VStack(alignment: .leading, spacing: 3) {
          Text(b.name).fs(16, .semibold).lineLimit(1)
          Text("\(b.author)  ·  \(b.originName)").fs(12).lineLimit(1)
        }
        Spacer()
      }.padding(.horizontal, 18).padding(.vertical, 8)
      Line()
      ListRow(icon: "info_outline", title: "書籍詳情") { Nav.close { ShelfSelect.shared.end(); Nav.push { DetailView(book: b) } } }
      ListRow(icon: "drive_file_move_outline", title: "移到資料夾…") { Nav.close { pickFolder(app.folders.filter { $0 != b.group }) { app.move([b.id], to: $0) } } }
      if !b.group.isEmpty { ListRow(icon: "outbox_outlined", title: "移出「\(b.group)」") { Nav.close { app.move([b.id], to: "") } } }
      if Prefs.shared.string("shelfSort") == "recent" { ListRow(icon: "vertical_align_top", title: "移到最前面") { Nav.close { app.moveToTop([b]) } } }
      if !b.isLocal { ListRow(icon: "cleaning_services_outlined", title: "清除離線快取") { Nav.close { Task { await ChapterStore.shared.clear(b); app.show("已清除《\(b.name)》的快取") } } } }
      DangerRow(icon: "delete_outline", title: "移出書架") { Nav.close { app.removeBook(b); ShelfSelect.shared.end() } }
    }.padding(.bottom, 8)
  }
}
struct DangerRow: View {
  @Environment(\.cs) private var cs
  let icon: String, title: String
  let tap: () -> Void
  var body: some View { ListRow(icon: icon, iconColor: cs.error, title: title, titleColor: cs.error, tap: tap) }
}

@MainActor
private func renameFolder(_ f: String, then: @escaping () -> Void = {}) {
  Dialog.prompt("資料夾名稱", f) { n in
    if n == f || n.trimmed.isEmpty { return }
    AppState.shared.renameFolder(f, to: n)
    then()
  }
}
/// 在資料夾上長按原地放開
@MainActor
private func folderMenu(_ f: String) {
  let app = AppState.shared
  Sheet.show {
    VStack(spacing: 0) {
      Text(f).fs(17, .bold).lineLimit(1).padding(.horizontal, 20).padding(.bottom, 8)
      if let t = app.folders.first, t != f { ListRow(icon: "vertical_align_top", title: "置頂") { Nav.close { app.placeFolder(f, at: t) } } }
      ListRow(icon: "edit_outlined", title: "重新命名") { Nav.close { renameFolder(f) } }
      ListRow(icon: "outbox_outlined", title: "解散資料夾（書回到書架）") { Nav.close { app.renameFolder(f, to: "") } }
    }.padding(.bottom, 8)
  }
}

struct FolderView: View {
  @Environment(\.cs) private var cs
  let name: String
  var kind: Book.Kind?
  @EnvironmentObject var app: AppState
  @ObservedObject private var select = ShelfSelect.shared

  var body: some View {
    let l = ShelfOrder.sort(app.books.filter { $0.group == name && (kind == nil || $0.shelfKind == kind) }, Prefs.shared.string("shelfSort"))
    VStack(spacing: 0) {
      if select.active { SelectHeader(scope: l, title: name) } else {
        HStack(spacing: 0) {
          IconButton("arrow_back_ios_new", "返回", size: 20) { Nav.pop() }
          Text(name).fs(20, .heavy).lineLimit(1).padding(.leading, 4)
          Spacer()
          ShelfMenu()
          More {
            Button(tr("重新命名")) { renameFolder(name) { Nav.pop() } }
            Button(tr("解散資料夾（書回到書架）")) {
              @MainActor func go() {
                app.renameFolder(name, to: "")
                Nav.pop()
              }
              // 從某一類點進來的，別類的書也會一起出來，先講一聲
              let n = app.books.filter { $0.group == name }.count
              if n > l.count { Dialog.confirm("解散「\(name)」？", "裡面別的分類還有 \(n - l.count) 本書，也會一起回到書架。", ok: "解散", go) } else { go() }
            }
          }
        }.padding(.horizontal, 6).frame(height: 56)
      }
      if l.isEmpty { EmptyHint(icon: "folder_open_outlined", title: "資料夾是空的") } else {
        ScrollView { BookGrid(folders: [], books: l).background(LongPressDrag()).padding(.bottom, 40) }
      }
      if select.active { ShelfActionBar() }
    }
    .overlay { DragLayer() }.background(cs.bg.color.ignoresSafeArea()).onDisappear { select.end() }
  }
}
