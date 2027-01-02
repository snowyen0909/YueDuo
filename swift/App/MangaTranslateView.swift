import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 現在這本漫畫的翻譯開關；圖片元件直接看這裡
@MainActor
enum MangaTr {
  static var on = false, shown = true
  static func go(_ r: ImageRef, _ b: Book, force: Bool = false) { Task { _ = try? await MangaTranslator.shared.page(b.bookUrl, r.url, force: force) { try await PictureCache.whole(r, b) } } }
}

// MARK: - 蓋在圖上的譯文

/// 一個對話框：只塗氣泡裡面，譯文照氣泡的形狀排；氣泡外的字擦掉後加描邊
private final class BubbleBox: UIView {
  let r: MangaRegion, at: Int
  private let patch: UIImage?
  init(_ r: MangaRegion, _ i: Int) {
    self.r = r
    at = i
    patch = r.patch.flatMap(UIImage.init(data:))
    super.init(frame: .zero)
    backgroundColor = .clear
    contentMode = .redraw
    isUserInteractionEnabled = false
  }
  required init?(coder: NSCoder) { fatalError() }

  /// 佔整頁的範圍
  lazy var whole: CGRect = {
    func rect(_ b: MangaBox) -> CGRect { CGRect(x: b.x, y: b.y, width: b.w, height: b.h) }
    var a = rect(r.zone).union(rect(r.box))
    if let p = r.patchBox { a = a.union(rect(p)) }
    for i in stride(from: 0, to: r.shape.count - 1, by: 2) { a = a.union(CGRect(x: r.shape[i], y: r.shape[i + 1], width: 0, height: 0)) }
    return a
  }()
  private var page = CGSize.zero
  func place(_ s: CGSize) {
    page = s
    frame = CGRect(x: whole.minX * s.width, y: whole.minY * s.height, width: whole.width * s.width, height: whole.height * s.height).insetBy(dx: -4, dy: -4)
  }
  private func here(_ b: MangaBox) -> CGRect { CGRect(x: b.x * page.width - frame.minX, y: b.y * page.height - frame.minY, width: b.w * page.width, height: b.h * page.height) }

  override func draw(_ all: CGRect) {
    let zone = here(r.zone), bg = RGB(r.bg).ui
    guard min(zone.width, zone.height) >= 8 else { return }
    let line = stride(from: 0, to: r.shape.count - 1, by: 2).map { CGPoint(x: r.shape[$0] * page.width - frame.minX, y: r.shape[$0 + 1] * page.height - frame.minY) }
    if let patch, let b = r.patchBox { patch.draw(in: here(b)) } else {
      bg.setFill()
      if line.count > 5 { Self.smooth(line).fill() } else { UIBezierPath(roundedRect: zone, cornerRadius: min(zone.width, zone.height) * 0.24).fill() }
    }
    let up = r.box.vertical && zone.height > zone.width * 1.05
    write(zone, line.count > 5 ? line : [], up)
  }
  /// 輪廓是從小圖描出來的，走每段的中點才不會有稜角
  private static func smooth(_ l: [CGPoint]) -> UIBezierPath {
    func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
    let p = UIBezierPath()
    p.move(to: mid(l[l.count - 1], l[0]))
    for i in l.indices { p.addQuadCurve(to: mid(l[i], l[(i + 1) % l.count]), controlPoint: l[i]) }
    p.close()
    return p
  }

  // MARK: 排字

  private static var widths: [Character: CGFloat] = [:]
  private static func width(_ s: String) -> CGFloat {
    s.reduce(0) { n, c in
      if let w = widths[c] { return n + w }
      let w = (String(c) as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 20, weight: .semibold)]).width / 20
      widths[c] = w
      return n + w
    }
  }
  private static let turn: [Character: Character] = ["—": "｜", "-": "｜", "─": "｜", "ー": "｜", "～": "≀", "…": "⋮", "（": "︵", "(": "︵", "）": "︶", ")": "︶", "「": "﹁", "」": "﹂", "『": "﹃", "』": "﹄"]

  /// 放得下的最大字級。[up] 是直排：行變成欄，由右到左
  private func write(_ z: CGRect, _ shape: [CGPoint], _ up: Bool) {
    let text = up ? String(r.text.filter { !$0.isWhitespace }) : r.text.trimmed, words = MangaLayout.pieces(text)
    if words.isEmpty { return }
    let lead: CGFloat = up ? 1.16 : 1.2, step: CGFloat = 1.06, mid = up ? z.midX : z.midY, side = up ? z.midY : z.midX
    let long = up ? z.width : z.height, wide = (up ? z.height : z.width) / 2
    // 氣泡中心不在輪廓裡（形狀很怪）就當成方的
    let use = !shape.isEmpty && MangaLayout.half(shape, mid, mid + 1, center: side, flip: up) > wide * 0.35
    func rows(_ s: CGFloat, _ p: [String]) -> [String]? {
      let most = Int(long * 0.96 / (s * lead))
      if most < 1 { return nil }
      for n in 1...most {
        let from = mid - CGFloat(n) * s * lead / 2
        var room = (0..<n).map { i -> CGFloat in
          let a = from + CGFloat(i) * s * lead, h = use ? MangaLayout.half(shape, a, a + s * lead, center: side, flip: up) : wide
          return max(min(h, wide) * 2 - s * (up ? 0.3 : 0.45), 0)
        }
        // 直排每一欄從同一個高度開始
        if up { room = room.map { _ in room.min()! } }
        let order = up ? Array(room.reversed()) : room
        func size(_ t: String) -> CGFloat { up ? CGFloat(t.count) * s * step : Self.width(t) * s }
        if let l = MangaLayout.fill(p, rows: n, width: size, room: { order.indices.contains($0) ? order[$0] : 0 }) { return l }
      }
      return nil
    }
    func best(_ p: [String]) -> (s: CGFloat, l: [String])? {
      var a: CGFloat = 7, b: CGFloat = up ? 25 : 27, got: (CGFloat, [String])?
      guard let l = rows(a, p) else { return nil }
      got = (a, l)
      for _ in 0..<7 {
        let m = (a + b) / 2
        if let l = rows(m, p) { (got, a) = ((m, l), m) } else { b = m }
      }
      return got
    }
    // 不拆開詞；字會因此小很多才拆
    let w = best(words), c = best(MangaLayout.letters(words))
    var g: (s: CGFloat, l: [String]) = (7, [text])
    let small: CGFloat = c?.s ?? 0
    func tiny(_ t: String) -> CGFloat { up ? CGFloat(t.count) * 7 : Self.width(t) * 7 }
    if let w, w.s >= small * 0.82 { g = w } else if let c { g = c } else if let l = MangaLayout.fill(MangaLayout.letters(words), rows: .max, width: tiny, room: { _ in max(wide * 2, 14) }) { g.l = l }
    let font = UIFont.systemFont(ofSize: g.s, weight: .semibold), fg = RGB(r.fg).ui, thick = g.s * lead
    func put(_ s: String, _ p: CGPoint) {
      if patch != nil { (s as NSString).draw(at: p, withAttributes: [.font: font, .foregroundColor: RGB(r.bg).ui, .strokeColor: RGB(r.bg).ui, .strokeWidth: 26]) }
      (s as NSString).draw(at: p, withAttributes: [.font: font, .foregroundColor: fg])
    }
    if up {
      let cell = g.s * step, most = g.l.map(\.count).max() ?? 1, top = z.midY - CGFloat(most) * cell / 2, right = mid + CGFloat(g.l.count) * thick / 2
      for (i, l) in g.l.enumerated() {
        for (n, c) in l.enumerated() {
          let t = String(Self.turn[c] ?? c), k = (t as NSString).size(withAttributes: [.font: font]), stop = "，。、".contains(c)
          // 標點靠右上
          let px: CGFloat = right - CGFloat(i + 1) * thick + (thick - k.width) / 2, py: CGFloat = top + CGFloat(n) * cell + (cell - k.height) / 2, off: CGFloat = stop ? g.s * 0.5 : 0
          put(t, CGPoint(x: px + off, y: py - off))
        }
      }
    } else {
      let top = mid - CGFloat(g.l.count) * thick / 2
      for (i, l) in g.l.enumerated() {
        let k = (l as NSString).size(withAttributes: [.font: font])
        put(l, CGPoint(x: side - k.width / 2, y: top + CGFloat(i) * thick + (thick - k.height) / 2))
      }
    }
  }
}

final class BubbleView: UIView {
  enum State { case none, busy, failed }
  let pill = UIButton(configuration: .filled())
  private var boxes: [BubbleBox] = [], all: [MangaRegion] = []
  /// 按到第幾句；藏起來的也算，才找得回來
  func index(_ p: CGPoint) -> Int? {
    if bounds.width < 1 || bounds.height < 1 { return nil }
    let x = p.x / bounds.width, y = p.y / bounds.height
    return all.indices.filter { all[$0].zone.union(all[$0].box).holds(x, y, 0.05) }.min { all[$0].zone.area < all[$1].zone.area }
  }
  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    pill.configuration?.cornerStyle = .capsule
    pill.configuration?.contentInsets = .init(top: 5, leading: 10, bottom: 5, trailing: 10)
    pill.configuration?.imagePadding = 6
    pill.isHidden = true
  }
  required init?(coder: NSCoder) { fatalError() }

  func reset() { show([], .none) }
  func show(_ l: [MangaRegion], _ s: State) {
    boxes.forEach { $0.removeFromSuperview() }
    all = l
    boxes = l.indices.filter { !l[$0].hidden && !l[$0].text.trimmed.isEmpty }.map { BubbleBox(l[$0], $0) }
    boxes.forEach(addSubview)
    setNeedsLayout()
    pill.isHidden = s == .none
    if s == .none { return }
    pill.isUserInteractionEnabled = s == .failed
    pill.configuration?.baseBackgroundColor = s == .busy ? UIColor.black.withAlphaComponent(0.65) : UIColor(red: 0.72, green: 0.11, blue: 0.11, alpha: 0.85)
    pill.configuration?.showsActivityIndicator = s == .busy
    pill.configuration?.attributedTitle = AttributedString(tr(s == .busy ? "翻譯中…" : "翻譯失敗，點此重試"), attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 11.5), .foregroundColor: UIColor.white]))
  }
  override func layoutSubviews() {
    super.layoutSubviews()
    for v in boxes { v.place(bounds.size) }
  }
}

// MARK: - 長按一句

/// 看原文、改譯文、重翻、藏起來
struct BubbleSheet: View {
  @Environment(\.cs) private var cs
  let book: String, url: String, at: Int
  @State private var source: String
  @State private var text: String
  @State private var busy = false
  private let hidden: Bool
  init(book: String, url: String, at: Int) {
    (self.book, self.url, self.at) = (book, url, at)
    let r = MangaTranslator.shared.peek(book, url).flatMap { $0.indices.contains(at) ? $0[at] : nil }
    _source = State(initialValue: r?.box.text ?? "")
    _text = State(initialValue: r?.text ?? "")
    hidden = r?.hidden ?? false
  }
  var body: some View {
    ScrollView {
      VStack(spacing: 12) {
        if !source.isEmpty { Labeled("原文（認錯字可以改）") { TextField("", text: $source, axis: .vertical).lineLimit(1...6).autocorrectionDisabled() } }
        Labeled("譯文") { TextField("", text: $text, axis: .vertical).lineLimit(1...6) }
        HStack(spacing: 8) {
          if !source.isEmpty { Button { again() } label: { if busy { Spinner(size: 18, width: 2) } else { IconLabel("refresh", "重翻") } }.buttonStyle(FilledStyle(kind: .neutral, wide: true)).disabled(busy) }
          Button { GlossaryView.add(book) } label: { IconLabel("menu_book_outlined", "譯名") }.buttonStyle(FilledStyle(kind: .neutral, wide: true))
          Button { Nav.close { MangaTranslator.shared.edit(book, url, at) { $0.hidden = !hidden } } } label: { IconLabel(hidden ? "visibility_outlined" : "visibility_off_outlined", hidden ? "顯示" : "隱藏") }.buttonStyle(FilledStyle(kind: .neutral, wide: true))
        }
        Button(tr("完成")) {
          let t = text.trimmed, s = source.trimmed
          Nav.close { MangaTranslator.shared.edit(book, url, at) { if !t.isEmpty { $0.text = t }; $0.box.text = s } }
        }.buttonStyle(FilledStyle(wide: true)).disabled(busy)
      }.padding(.horizontal, 20).padding(.bottom, 20)
    }.scrollDismissesKeyboard(.interactively)
  }
  private func again() {
    busy = true
    Task {
      defer { busy = false }
      do { text = try await MangaTranslator.shared.again(book, url, at, source.trimmed) } catch { Overlay.toast(error.localizedDescription) }
    }
  }
}

// MARK: - 設定

struct MangaTranslateView: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  @ObservedObject private var models = LocalModels.shared
  var book: Book?
  @State private var bytes: Int?

  private static let ocrs = [("vision", "iOS Vision 離線 OCR"), ("manga_ocr", "日漫離線 OCR"), ("vlm", "VLM 看圖直譯")]
  private static let from = [("auto", "自動"), ("ja", "日文"), ("ko", "韓文"), ("en", "英文")], to = [("auto", "跟隨介面"), ("zh_Hant", "繁體中文"), ("zh_Hans", "简体中文")]

  var body: some View {
    let vlm = MangaTrans.ocr == "vlm", have = ([LocalModel.ocr] + LocalModel.llms).filter(models.has).count + (LocalModels.custom == nil ? 0 : 1)
    Page("漫畫翻譯") {
      ListPage(bottom: 40) {
        SectionTitle("引擎")
        GroupCard {
          pick("document_scanner_outlined", "辨識方式", Self.ocrs, MangaTrans.ocr, "mangaOcrEngine")
          row("translate", vlm ? "VLM 模型服務" : "翻譯服務", vlm ? filled(MangaTrans.model) ?? "未設定" : service) { Nav.push { TransServiceView(vlm: vlm) } }
          row("edit_note_outlined", "翻譯提示詞", MangaTrans.customPrompt.isEmpty ? "二次元預設" : "自訂") { Nav.push { TransPromptView() } }
          row("download_for_offline_outlined", "離線模型管理", have == 0 ? "未下載" : "已下載 \(have) 個") { Nav.push { LocalModelsView() } }
        }
        SectionTitle("語言")
        GroupCard {
          pick("record_voice_over_outlined", "來源語言", Self.from, MangaTrans.source, "mangaTransSrc")
          pick("language_outlined", "目標語言", Self.to, MangaTrans.targetPref, "mangaTransDst")
        }
        SectionTitle("閱讀與快取")
        GroupCard {
          if let book {
            let n = MangaTrans.glossary(book.bookUrl).count
            row("menu_book_outlined", "本書名詞表", n == 0 ? "未設定" : "\(n) 條") { Nav.push { GlossaryView(book: book.bookUrl) } }
          }
          SwitchRow(icon: "bolt_outlined", title: "自動預翻後面兩頁", on: Binding(get: { MangaTrans.preload }, set: { Prefs.shared.set("mangaTransPreload", $0) }))
          row("cleaning_services_outlined", "清除翻譯快取", bytes.map(sizeText) ?? "") {
            MangaTranslator.shared.clear()
            bytes = 0
            app.show("已清除")
          }
        }
      }
    }.task { bytes = await Task.detached { MangaTranslator.size() }.value }
  }
  private var service: String { MangaTrans.activeId == MangaTrans.local ? LocalModels.selectedName : MangaTrans.active.map { filled($0.name) ?? $0.model } ?? "Google 翻譯" }
  private func row(_ i: String, _ t: String, _ v: String, _ f: @escaping () -> Void) -> some View {
    ListRow(icon: i, title: t, trailing: {
      HStack(spacing: 4) {
        Text(tr(v)).fs(13.5).lineLimit(1).frame(maxWidth: 170, alignment: .trailing)
        Icon("chevron_right", 18)
      }.fg(cs.soft)
    }, tap: f)
  }
  private func pick(_ i: String, _ t: String, _ l: [(String, String)], _ now: String, _ k: String) -> some View {
    row(i, t, l.first { $0.0 == now }?.1 ?? "") { Sheet.pick(l.map { ($0.0 == now ? "radio_button_checked" : "radio_button_unchecked", $0.1) }) { Prefs.shared.set(k, l[$0].0) } }
  }
}

// MARK: 翻譯服務

private struct TransServiceView: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  let vlm: Bool
  var body: some View {
    let on = MangaTrans.activeId, l = AIProvider.all
    Page(vlm ? "VLM 模型服務" : "翻譯服務", actions: { IconButton("add", "新增 AI 服務") { edit(nil) } }) {
      ListPage(bottom: 40) {
        if !vlm {
          SectionTitle("內建服務")
          GroupCard {
            row(MangaTrans.google, on, "Google 翻譯", nil) { EmptyView() }
            row(MangaTrans.local, on, "本機離線模型", LocalModels.selectedName) { IconButton("download_for_offline_outlined", "離線模型管理", size: 20) { Nav.push { LocalModelsView() } } }
          }
        }
        SectionTitle("AI 模型服務（OpenAI 相容）") { Button { edit(nil) } label: { IconLabel("add", "新增") }.buttonStyle(FilledStyle(kind: .text, height: 32)) }
        GroupCard {
          if l.isEmpty { ListRow(icon: "add_circle_outline", title: "新增 AI 服務（DeepSeek／Gemini／OpenAI／Ollama）") { edit(nil) } }
          ForEach(l) { a in row(a.id, on, filled(a.name) ?? a.model, filled(a.model) ?? a.base) { IconButton("edit_outlined", "編輯", size: 19) { edit(a) } } }
        }
      }
    }
  }
  private func edit(_ a: AIProvider?) { Nav.push { TransProviderEditor(a, vlm: vlm) } }
  private func row<V: View>(_ id: String, _ on: String, _ t: String, _ s: String?, @ViewBuilder _ v: @escaping () -> V) -> some View {
    ListRow(icon: id == on ? "radio_button_checked" : "radio_button_unchecked", iconColor: id == on ? cs.accent : nil, title: t, subtitle: s, lines: 1, trailing: v) { MangaTrans.setActive(id) }
  }
}

private struct TransProviderEditor: View {
  @Environment(\.cs) private var cs
  let old: AIProvider?, vlm: Bool
  @State private var a: AIProvider
  @State private var preset: String
  @State private var hide = true
  @State private var testing = false
  @State private var fetching = false

  init(_ o: AIProvider?, vlm: Bool) {
    old = o
    self.vlm = vlm
    let p = LlmPreset.all[0]
    _a = State(initialValue: o ?? AIProvider(id: "ai_\(Int(Date().timeIntervalSince1970 * 1000))", name: p.label, base: p.base, key: "", model: vlm ? p.vlm : p.model))
    _preset = State(initialValue: o == nil ? p.id : LlmPreset.all.first { !$0.base.isEmpty && o!.base.hasPrefix($0.base) }?.id ?? "custom")
  }
  var body: some View {
    Page(old == nil ? "新增 AI 服務" : "編輯 AI 服務", actions: {
      if let old {
        IconButton("delete_outline", "刪除") {
          MangaTrans.remove(old.id)
          Nav.pop()
        }
      }
      Button(tr("儲存")) { save() }.buttonStyle(FilledStyle(kind: .text))
    }) {
      ListPage(bottom: 40) {
        SectionTitle("快速範本")
        Wrap { ForEach(LlmPreset.all, id: \.id) { p in Chip(text: p.label, on: preset == p.id) { use(p) } } }.padding(.horizontal, 16)
        SectionTitle("連線參數")
        GroupCard {
          VStack(spacing: 12) {
            Labeled("顯示名稱") { TextField("DeepSeek", text: $a.name) }
            Labeled("API 網址（Base URL）") { TextField("https://api.deepseek.com/v1", text: $a.base).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled() }
            Labeled("API Key") {
              HStack(spacing: 0) {
                Group { if hide { SecureField("", text: $a.key) } else { TextField("", text: $a.key) } }.textInputAutocapitalization(.never).autocorrectionDisabled()
                IconButton(hide ? "visibility_outlined" : "visibility_off_outlined", "顯示", size: 20) { hide.toggle() }.frame(height: 24)
              }
            }
            Labeled("模型名稱") {
              HStack(spacing: 0) {
                TextField("deepseek-chat / gemini-2.5-flash", text: $a.model).textInputAutocapitalization(.never).autocorrectionDisabled()
                if fetching { Spinner(size: 16, width: 2).frame(width: 44) } else { IconButton("list_alt_outlined", "取得模型清單", size: 20) { fetch() }.frame(height: 24) }
              }
            }
            Button { test() } label: {
              HStack(spacing: 8) {
                if testing { Spinner(size: 16, width: 2) } else { Icon("bolt_outlined", 18) }
                Text(tr(testing ? "測試中…" : "測試連線"))
              }
            }.buttonStyle(FilledStyle(kind: .neutral, wide: true)).disabled(testing)
          }.padding(16)
        }
      }
    }
  }
  private func use(_ p: LlmPreset) {
    preset = p.id
    if p.id == "custom" { return }
    a.name = p.label
    a.base = p.base
    a.model = vlm ? p.vlm : p.model
  }
  private func fetch() {
    fetching = true
    Task {
      defer { fetching = false }
      do {
        let l = try await MangaTrans.models(base: a.base, key: a.key.trimmed)
        if l.isEmpty { return Overlay.toast("伺服器未回傳模型清單") }
        Sheet.show(0.7) { ScrollView { LazyVStack(spacing: 0) { ForEach(l, id: \.self) { m in ListRow(title: m) { Nav.close { a.model = m } } } } } }
      } catch { Overlay.toast(error.localizedDescription) }
    }
  }
  private func test() {
    testing = true
    Task {
      defer { testing = false }
      do {
        let r = try await MangaTrans.llm(["こんにちは"], target: MangaTrans.target, base: a.base.trimmed, key: a.key.trimmed, model: a.model.trimmed)
        Overlay.toast("連線成功（こんにちは → \(r.texts.first ?? "OK")）")
      } catch { Overlay.toast("連線失敗：\(error.localizedDescription)") }
    }
  }
  private func save() {
    var n = a
    n.base = a.base.trimmed
    n.model = a.model.trimmed
    n.key = a.key.trimmed
    n.name = filled(a.name) ?? n.model
    if n.base.isEmpty || n.model.isEmpty { return Overlay.toast("請填寫 API 網址與模型名稱") }
    MangaTrans.upsert(n)
    Nav.pop()
  }
}

// MARK: 提示詞、名詞表

private struct TransPromptView: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  @State private var text = filled(MangaTrans.customPrompt) ?? MangaTrans.defaultPrompt("$target")
  var body: some View {
    Page("翻譯提示詞", actions: {
      Button(tr("還原預設")) {
        text = MangaTrans.defaultPrompt("$target")
        Prefs.shared.set("mangaSystemPrompt", "")
        app.show("已還原預設提示詞")
      }.buttonStyle(FilledStyle(kind: .text))
      Button(tr("儲存")) {
        let t = text.trimmed
        Prefs.shared.set("mangaSystemPrompt", t == MangaTrans.defaultPrompt("$target").trimmed ? "" : t)
        app.show("已儲存提示詞")
      }.buttonStyle(FilledStyle(kind: .text))
    }) {
      ListPage(bottom: 40) {
        SectionTitle("跨頁一致")
        GroupCard { SwitchRow(icon: "auto_awesome_outlined", title: "自動收錄新專有名詞", on: Binding(get: { MangaTrans.autoGlossary }, set: { Prefs.shared.set("mangaAutoGlossary", $0) })) }
        SectionTitle("系統提示詞（支援 $target）")
        GroupCard { TextField("", text: $text, axis: .vertical).lineLimit(8...).fs(13.5).lineSpacing(5).autocorrectionDisabled().padding(14) }
      }
    }
  }
}

private struct GlossaryView: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  let book: String
  private final class Box: ObservableObject {
    @Published var a = ""
    @Published var b = ""
  }
  private struct Fields: View {
    @ObservedObject var x: Box
    var body: some View {
      VStack(spacing: 10) {
        Labeled("原文（角色名／專詞）") { TextField("", text: $x.a) }
        Labeled("固定譯名") { TextField("", text: $x.b) }
      }
    }
  }
  var body: some View {
    let m = MangaTrans.glossary(book)
    Page("本書名詞表", actions: { IconButton("add", "新增") { Self.add(book) } }) {
      if m.isEmpty {
        EmptyHint(icon: "menu_book_outlined", title: "尚無名詞對照") { Button { Self.add(book) } label: { IconLabel("add", "新增名詞對照") }.buttonStyle(FilledStyle()) }
      } else {
        ListPage {
          GroupCard {
            ForEach(m.keys.sorted(), id: \.self) { k in
              ListRow(title: "\(k)  →  \(m[k] ?? "")", trailing: {
                IconButton("close", "刪除", size: 18, color: cs.soft) {
                  var n = m
                  n[k] = nil
                  MangaTrans.setGlossary(book, n)
                }
              })
            }
          }.padding(.top, 8)
        }
      }
    }
  }
  static func add(_ book: String) {
    let x = Box()
    Dialog.show("新增名詞對照", actions: [.init(title: "取消"), .init(title: "加入", filled: true) {
      if x.a.trimmed.isEmpty || x.b.trimmed.isEmpty { return }
      MangaTrans.setGlossary(book, MangaTrans.glossary(book).merging([x.a.trimmed: x.b.trimmed]) { $1 })
    }]) { Fields(x: x) }
  }
}

// MARK: 離線模型

struct LocalModelsView: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  @ObservedObject private var m = LocalModels.shared
  var body: some View {
    Page("離線模型管理") {
      ListPage(bottom: 40) {
        SectionTitle("辨識模型（日漫直排）")
        GroupCard { row(.ocr) }
        SectionTitle("翻譯模型（GGUF）")
        GroupCard {
          ForEach(LocalModel.llms) { row($0) }
          let c = LocalModels.custom, on = MangaTrans.localModel == "custom" && c != nil
          ListRow(icon: on ? "radio_button_checked" : "folder_open_outlined", iconColor: on ? cs.accent : cs.soft, title: c?.lastPathComponent ?? "匯入本機 .gguf 模型", trailing: {
            if c == nil { Icon("chevron_right", 18) } else { IconButton("close", "移除", size: 20) { m.removeCustom() } }
          }) { add() }
        }
        SectionTitle("下載來源")
        GroupCard { SwitchRow(icon: "public_outlined", title: "使用 HF 鏡像下載", on: Binding(get: { Prefs.shared.bool("mangaUseHfMirror") }, set: { Prefs.shared.set("mangaUseHfMirror", $0) })) }
      }
    }
  }
  private func add() {
    Files.pick([UTType(filenameExtension: "gguf") ?? .data, .data]) { l in
      guard let u = l.first else { return }
      if u.pathExtension.lowercased() != "gguf" { return app.show("請選擇 .gguf 模型檔") }
      do {
        try m.setCustom(u)
        app.show("已匯入本機模型")
      } catch { app.show("匯入失敗：\(error.localizedDescription)") }
    }
  }
  private func mb(_ n: Int) -> String { n >= 1024 ? String(format: "%.2f GB", Double(n) / 1024) : "\(n) MB" }

  private func row(_ x: LocalModel) -> some View {
    let has = m.has(x), p = m.progress[x.id], ocr = x.id == LocalModel.ocr.id
    let on = ocr ? has : MangaTrans.localModel == x.id
    return Button { if has { m.use(x) } else if p == nil { get(x) } } label: {
      HStack(spacing: 16) {
        Icon(ocr ? (has ? "check_circle" : "document_scanner_outlined") : on ? "radio_button_checked" : "radio_button_unchecked").fg(on ? cs.accent : cs.soft)
        VStack(alignment: .leading, spacing: 4) {
          Text(tr(x.name)).fs(16)
          if let p {
            ThinProgress(value: Double(p.got) / Double(max(p.total, 1)))
            Text("\(sizeText(p.got)) / \(sizeText(p.total))").fs(11.5).fg(cs.soft)
          } else { Text(mb(x.mb) + (has ? " · " + tr("已下載") : "")).fs(12).fg(cs.soft) }
        }.frame(maxWidth: .infinity, alignment: .leading)
        if p != nil { IconButton("close", "取消", size: 20) { m.cancel(x) } } else if has {
          IconButton("delete_outline", "刪除模型", size: 20) {
            m.delete(x)
            app.show("已刪除")
          }
        } else { Text(tr("下載")).fs(14, .semibold).fg(cs.accent) }
      }.padding(.horizontal, 16).padding(.vertical, 10).contentShape(Rectangle())
    }.buttonStyle(Press())
  }
  private func get(_ x: LocalModel) {
    Task {
      do {
        try await m.download(x)
        m.use(x)
        app.show("已下載 \(x.name)")
      } catch is CancellationError {} catch { app.show("下載失敗：\(error.localizedDescription)") }
    }
  }
}
