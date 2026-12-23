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

/// 一個對話框：底色蓋掉原文，字級自動縮到放得下；直排由右到左
private final class BubbleBox: UIView {
  let r: MangaRegion
  init(_ r: MangaRegion) {
    self.r = r
    super.init(frame: .zero)
    backgroundColor = .clear
    contentMode = .redraw
    isUserInteractionEnabled = false
  }
  required init?(coder: NSCoder) { fatalError() }

  override func draw(_ all: CGRect) {
    let box = bounds.insetBy(dx: 4, dy: 4), side = min(box.width, box.height), bg = RGB(r.bg).ui, fg = RGB(r.fg).ui
    guard side >= 10, let c = UIGraphicsGetCurrentContext() else { return }
    c.saveGState()
    c.setShadow(offset: .zero, blur: 3, color: bg.withAlphaComponent(0.8).cgColor)
    bg.setFill()
    UIBezierPath(roundedRect: box, cornerRadius: side * 0.24).fill()
    c.restoreGState()
    let i = box.insetBy(dx: side * 0.07, dy: side * 0.07)
    if i.width < 6 || i.height < 6 { return }
    c.clip(to: i.insetBy(dx: -2, dy: -2))
    r.box.vertical && i.height > i.width * 1.25 ? vertical(i, fg) : horizontal(i, fg)
  }
  /// 放得下的最大字級
  private func fit(_ hi: CGFloat, _ ok: (CGFloat) -> Bool) -> CGFloat {
    var a: CGFloat = 8, b = max(hi, 8), best = a
    for _ in 0..<8 {
      let m = (a + b) / 2
      if ok(m) {
        best = m
        a = m
      } else { b = m }
    }
    return best
  }
  private func horizontal(_ b: CGRect, _ fg: UIColor) {
    let p = NSMutableParagraphStyle()
    p.alignment = .center
    func text(_ s: CGFloat) -> NSAttributedString { NSAttributedString(string: r.text, attributes: [.font: UIFont.systemFont(ofSize: s, weight: .semibold), .foregroundColor: fg, .paragraphStyle: p]) }
    func size(_ s: CGFloat) -> CGSize { text(s).boundingRect(with: CGSize(width: b.width, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin, context: nil).size }
    let s = fit(min(26, b.height * 0.85)) {
      let z = size($0)
      return z.height <= b.height && z.width <= b.width + 1
    }
    let h = size(s).height
    text(s).draw(with: CGRect(x: b.minX, y: b.midY - h / 2, width: b.width, height: h), options: .usesLineFragmentOrigin, context: nil)
  }
  private static let turn: [Character: Character] = ["—": "｜", "-": "｜", "─": "｜", "…": "⋮", "（": "︵", "(": "︵", "）": "︶", ")": "︶", "「": "﹁", "」": "﹂", "『": "﹃", "』": "﹄"]
  private func vertical(_ b: CGRect, _ fg: UIColor) {
    let l = r.text.filter { !$0.isWhitespace }.map { Self.turn[$0] ?? $0 }
    if l.isEmpty { return }
    func rows(_ s: CGFloat) -> Int { max(1, Int(b.height / (s * 1.12))) }
    func cols(_ s: CGFloat) -> Int { (l.count + rows(s) - 1) / rows(s) }
    let s = fit(min(24, b.width * 0.85)) { CGFloat(cols($0)) * $0 * 1.18 <= b.width + 1 }
    let n = rows(s), ch = s * 1.12, cw = s * 1.18, right = b.midX + CGFloat(cols(s)) * cw / 2 - cw
    let a: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: s, weight: .semibold), .foregroundColor: fg]
    for (i, c) in l.enumerated() {
      let k = i / n, len = min(n, l.count - k * n), z = (String(c) as NSString).size(withAttributes: a)
      let x = right - CGFloat(k) * cw + (cw - z.width) / 2, y = b.midY - CGFloat(len) * ch / 2 + CGFloat(i % n) * ch + (ch - z.height) / 2
      (String(c) as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: a)
    }
  }
}

final class BubbleView: UIView {
  enum State { case none, busy, failed }
  let pill = UIButton(configuration: .filled())
  private var boxes: [BubbleBox] = []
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
    boxes = l.filter { !$0.text.trimmed.isEmpty }.map(BubbleBox.init)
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
    for v in boxes {
      let b = v.r.box, px = max(b.w * 0.08, 0.006), py = max(b.h * 0.08, 0.005)
      let x0 = max(b.x - px, 0), y0 = max(b.y - py, 0), x1 = min(b.right + px, 1), y1 = min(b.bottom + py, 1)
      v.frame = CGRect(x: x0 * bounds.width, y: y0 * bounds.height, width: (x1 - x0) * bounds.width, height: (y1 - y0) * bounds.height).insetBy(dx: -4, dy: -4)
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
    Page("本書名詞表", actions: { IconButton("add", "新增") { add() } }) {
      if m.isEmpty {
        EmptyHint(icon: "menu_book_outlined", title: "尚無名詞對照") { Button { add() } label: { IconLabel("add", "新增名詞對照") }.buttonStyle(FilledStyle()) }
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
  private func add() {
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
