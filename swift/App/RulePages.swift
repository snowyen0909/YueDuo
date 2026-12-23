import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 規則檔的匯入來源：檔案、網址、剪貼簿
@MainActor
enum RuleImport {
  static func file(_ f: @escaping (String) -> Void) { Files.pick([.json, .plainText]) { l in if let d = l.first.flatMap({ try? Data(contentsOf: $0) }) { f(Charset.decode(d, nil)) } } }
  static func clip(_ f: (String) -> Void) {
    let t = UIPasteboard.general.string?.trimmed ?? ""
    t.isEmpty ? Overlay.toast(tr("剪貼簿是空的")) : f(t)
  }
  static func url(_ f: @escaping (String) -> Void) {
    Dialog.prompt("從網址匯入", hint: "https://…", ok: "匯入") { u in
      Task {
        do { f(Charset.decode(try await HTTP.data(u, headers: ["User-Agent": HTTP.userAgent], timeout: 60).0, nil)) } catch { Overlay.toast(tr("匯入失敗：") + error.localizedDescription) }
      }
    }
  }
}

// MARK: - 淨化規則

struct ReplaceRulesView: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  @State private var rules = ReplaceRules.all
  @State private var group = ""
  @State private var sel: Set<Int>?

  var body: some View {
    let list = rules.filter { group.isEmpty || $0.groups.contains(group) }, groups = ReplaceRules.groups
    Page(title: sel.map { "已選 \($0.count) 條" } ?? "淨化規則", actions: { actions(list) }) {
      if rules.isEmpty { EmptyHint(icon: "cleaning_services_outlined", title: "還沒有淨化規則", message: "把正文的廣告、亂碼換掉或刪掉。\n閱讀時長按選字選「淨化」就能新增。") } else {
        VStack(spacing: 0) {
          if !groups.isEmpty { ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 6) { ForEach([""] + groups, id: \.self) { g in Chip(text: g.isEmpty ? "全部" : g, on: g == group) { group = g } } }.padding(.horizontal, 12) }.frame(height: 48) }
          ListPage(bottom: 96) { LazyVStack(spacing: 0) { ForEach(list) { row($0) } } }
        }
      }
    }
    .overlay(alignment: .bottomTrailing) { if sel == nil { Fab(icon: "add", text: "新增規則") { edit(nil) }.padding(16) } }
    .onAppear { rules = ReplaceRules.all }
  }

  private func save(_ f: (inout [ReplaceRule]) -> Void) {
    var l = ReplaceRules.all
    f(&l)
    ReplaceRules.save(l)
    rules = ReplaceRules.all
  }
  private func edit(_ r: ReplaceRule?) { Nav.push { RuleEditor(rule: r) } }

  private func row(_ r: ReplaceRule) -> some View {
    let scope = r.kind == .global ? "全局" : r.kind == .source ? "書源" : r.scopes.joined(separator: "、")
    let info = [r.isRegex ? "正則" : "文本", r.title && r.content ? "標題與正文" : r.title ? "標題" : "正文", scope, r.group].filter { !$0.isEmpty }.map { tr($0) }.joined(separator: " · ")
    func pick() { if sel?.remove(r.id) == nil { sel?.insert(r.id) } }
    return HStack(spacing: 0) {
      if let sel { Icon(sel.contains(r.id) ? "check_box_rounded" : "check_box_outline_blank_rounded").fg(sel.contains(r.id) ? cs.accent : cs.soft).padding(.leading, 16) }
      ListRow(title: r.name.isEmpty ? r.pattern : r.name, subtitle: info, lines: 1, trailing: {
        if sel == nil { YDSwitch(on: Binding(get: { r.enabled }, set: { v in save { l in if let i = l.firstIndex(where: { $0.id == r.id }) { l[i].enabled = v } } })) }
      }) { sel == nil ? edit(r) : pick() }
    }.simultaneousGesture(LongPressGesture().onEnded { _ in if sel == nil { sel = [r.id] } })
  }

  @ViewBuilder private func actions(_ list: [ReplaceRule]) -> some View {
    if let s = sel {
      IconButton("select_all", "全選") { sel = s.count == list.count ? [] : Set(list.map(\.id)) }
      IconButton("delete_outline", "刪除", color: cs.error) {
        ReplaceRules.remove(s)
        rules = ReplaceRules.all
        sel = nil
      }.disabled(s.isEmpty)
      More {
        Button(tr("啟用")) { save { l in for i in l.indices where s.contains(l[i].id) { l[i].enabled = true } } }
        Button(tr("停用")) { save { l in for i in l.indices where s.contains(l[i].id) { l[i].enabled = false } } }
        Button(tr("匯出成檔案")) { Files.save("淨化規則.json", ReplaceRules.export(rules.filter { s.contains($0.id) })) }
      }
      IconButton("close", "取消選取") { sel = nil }
    } else {
      IconButton("checklist", "多選") { sel = [] }.disabled(rules.isEmpty)
      More {
        Button(tr("從檔案匯入")) { RuleImport.file(add) }
        Button(tr("從網址匯入")) { RuleImport.url(add) }
        Button(tr("從剪貼簿匯入")) { RuleImport.clip(add) }
        Divider()
        Button(tr("匯出成檔案")) { Files.save("淨化規則.json", ReplaceRules.export(list)) }
        Button(tr("複製 JSON")) {
          UIPasteboard.general.string = String(decoding: ReplaceRules.export(list), as: UTF8.self)
          app.show("已複製 \(list.count) 條規則的 JSON")
        }
        Divider()
        Button(tr("刪除所有停用的規則"), role: .destructive) { save { $0.removeAll { !$0.enabled } } }
      }
    }
  }
  private func add(_ t: String) {
    let n = ReplaceRules.add(t)
    rules = ReplaceRules.all
    app.show(n > 0 ? "匯入 \(n) 條淨化規則" : "匯入失敗：不是淨化規則的 JSON")
  }
}

/// 右下角的長條按鈕
struct Fab: View {
  @Environment(\.cs) private var cs
  let icon: String, text: String
  let tap: () -> Void
  var body: some View {
    Button(action: tap) { IconLabel(icon, text).fs(14, .bold).fg(cs.bg).padding(.horizontal, 20).frame(height: 56).background(cs.ink.color, in: RoundedRectangle(cornerRadius: 18)).shadow(color: .black.opacity(0.2), radius: 6, y: 3) }.buttonStyle(.plain)
  }
}

/// 編輯一條淨化規則；從閱讀頁選字進來時帶著書和那一段當預覽
struct RuleEditor: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  private let old: ReplaceRule?, book: Book?, sample: String
  private let done: (String) -> Void
  @State private var r: ReplaceRule
  @State private var kind: ReplaceRule.Kind
  @State private var order: String

  init(rule: ReplaceRule? = nil, pattern: String = "", book: Book? = nil, sample: String = "", done: @escaping (String) -> Void = { _ in }) {
    old = rule
    self.book = book
    self.sample = sample
    self.done = done
    var n = rule ?? ReplaceRule()
    if rule == nil {
      n.pattern = pattern
      n.scope = book?.name ?? ""
      if !pattern.isEmpty {
        let p = pattern.replacingOccurrences(of: "\n", with: " "), s = p.count > 16 ? p.prefix(16) + "…" : p
        n.name = book.map { "\($0.name)－\(s)" } ?? s
      }
    }
    _r = State(initialValue: n)
    _kind = State(initialValue: rule?.kind ?? (book == nil ? .global : .book))
    _order = State(initialValue: "\(n.order)")
  }

  var body: some View {
    let bad = r.isRegex && !r.pattern.isEmpty && !r.valid
    Page(old == nil ? "新增淨化規則" : "編輯淨化規則") {
      VStack(spacing: 0) {
        ListPage(bottom: 24) {
          VStack(spacing: 12) {
            card {
              field("規則名稱", $r.name, "不填就用替換規則當名稱", must: true)
              Line(indent: 16)
              field("分組", $r.group, "可選擇分組")
              if !ReplaceRules.groups.isEmpty { Wrap(spacing: 6, run: 6) { ForEach(ReplaceRules.groups, id: \.self) { g in Chip(text: g, on: r.group == g) { r.group = g } } }.frame(maxWidth: .infinity, alignment: .leading).padding(EdgeInsets(top: 0, leading: 108, bottom: 10, trailing: 16)) }
              Line(indent: 16)
              field("排序", $order, "0", pad: .numbersAndPunctuation)
            }
            card {
              seg("規則類型", [(false, "文本"), (true, "正則")], $r.isRegex, must: true)
              Line(indent: 16)
              field("替換規則", $r.pattern, r.isRegex ? "正規表示式" : "要替換的文字", must: true, lines: 6)
              if bad { Text(tr("正則寫法有誤")).fs(12.5).fg(cs.error).frame(maxWidth: .infinity, alignment: .leading).padding(EdgeInsets(top: 0, leading: 16, bottom: 10, trailing: 16)) }
            }
            card {
              seg("替換對象", [("all", "全部"), ("title", "標題"), ("content", "正文")], Binding(get: { r.title && r.content ? "all" : r.title ? "title" : "content" }, set: {
                r.title = $0 != "content"
                r.content = $0 != "title"
              }))
              Line(indent: 16)
              field("替換內容", $r.replacement, "留空就是刪除", lines: 3)
            }
            card {
              seg("作用範圍", [(.book, "書籍"), (.source, "書源"), (.global, "全局")], Binding(get: { kind }, set: setKind), must: true)
              if kind == .book {
                Line(indent: 16)
                field("書籍名稱", $r.scope, "多本用逗號分隔")
              }
              if kind == .source {
                Line(indent: 16)
                ListRow(title: "書源", trailing: { Text(r.scope.isEmpty ? tr("選擇書源") : app.sources.first { $0.url == r.scope }?.name ?? r.scope).fs(14).lineLimit(1).frame(maxWidth: 200, alignment: .trailing) }) { pickSource() }
              }
            }
            card { SwitchRow(title: "啟用", on: $r.enabled) }
            if !sample.isEmpty, !r.pattern.isEmpty {
              VStack(alignment: .leading, spacing: 6) {
                Text(tr("預覽")).fs(14, .bold)
                Text(r.apply(sample)).fs(14).fg(cs.soft).lineSpacing(6)
              }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20)
            }
          }.padding(.top, 8)
        }
        Button(tr("儲存"), action: save).buttonStyle(FilledStyle(height: 50, wide: true)).padding(EdgeInsets(top: 8, leading: 16, bottom: 12, trailing: 16))
      }
    }
  }

  private func setKind(_ k: ReplaceRule.Kind) {
    kind = k
    let url = r.scope.contains("://")
    if k == .book, url || r.scope.isEmpty { r.scope = book?.name ?? "" }
    if k == .source, !url { r.scope = book.map { $0.origin.contains("://") ? $0.origin : "" } ?? "" }
  }
  private func pickSource() {
    Sheet.show(0.6) { ScrollView { LazyVStack(spacing: 0) { ForEach(app.sources) { s in ListRow(title: s.name, subtitle: s.url, lines: 1) { Nav.close { r.scope = s.url } } } } } }
  }
  private func save() {
    var n = r
    if n.pattern.isEmpty { return app.show("替換規則不能是空的") }
    if !n.valid { return app.show("正則寫法有誤，請檢查") }
    n.scope = kind == .global ? "" : n.scope.trimmed
    if kind != .global, n.scope.isEmpty { return app.show(kind == .book ? "請填書籍名稱" : "請選擇書源") }
    n.name = n.name.trimmed
    n.group = n.group.trimmed
    n.order = Int(order.trimmed) ?? 0
    if n.name.isEmpty { n.name = n.pattern.count > 20 ? n.pattern.prefix(20) + "…" : n.pattern }
    ReplaceRules.put(n)
    Nav.pop()
    done(n.name)
  }

  private func card<V: View>(@ViewBuilder _ v: () -> V) -> some View { VStack(spacing: 0) { v() }.background(cs.card.color, in: RoundedRectangle(cornerRadius: 20)).padding(.horizontal, 16) }
  private func name(_ t: String, _ must: Bool) -> some View { (Text(tr(t)) + Text(must ? "*" : "").foregroundColor(cs.error.color)).fs(14) }
  private func field(_ t: String, _ b: Binding<String>, _ hint: String, must: Bool = false, lines: Int = 1, pad: UIKeyboardType = .default) -> some View {
    HStack(alignment: lines > 1 ? .top : .center, spacing: 0) {
      name(t, must).frame(width: 92, alignment: .leading)
      TextField(tr(hint), text: b, axis: lines > 1 ? .vertical : .horizontal).lineLimit(1...lines).fs(15).multilineTextAlignment(lines > 1 ? .leading : .trailing).keyboardType(pad).textInputAutocapitalization(.never).autocorrectionDisabled()
    }.padding(.horizontal, 16).padding(.vertical, 14)
  }
  private func seg<T: Hashable>(_ t: String, _ items: [(T, String)], _ b: Binding<T>, must: Bool = false) -> some View {
    HStack {
      name(t, must)
      Spacer()
      Segmented(items: items, value: b, height: 34).frame(width: CGFloat(items.count) * 62)
    }.padding(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 12))
  }
}

// MARK: - TXT 目錄規則

struct TxtTocRulesView: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  @State private var rules = TxtTocRules.all

  var body: some View {
    Page("TXT 目錄規則") {
      IconButton("add", "新增") { edit(nil) }
      IconButton("more_horiz", "更多") { menu() }
    } content: {
      VStack(spacing: 0) {
        Text(tr("匯入 TXT 時自動用找到最多標題的規則")).fs(12.5).fg(cs.soft).frame(maxWidth: .infinity, alignment: .leading).padding(EdgeInsets(top: 4, leading: 20, bottom: 8, trailing: 20))
        List {
          ForEach(rules) { r in
            HStack(spacing: 16) {
              Icon("drag_handle").fg(cs.soft)
              Button { edit(r) } label: {
                VStack(alignment: .leading, spacing: 3) {
                  Text(r.name.isEmpty ? tr("（未命名）") : r.name).fs(16, .semibold).lineLimit(1)
                  Text(r.bySize ? tr("按長度分段") : r.valid ? r.example.components(separatedBy: "\n")[0] : tr("正則語法錯誤")).fs(12).fg(r.valid ? cs.soft : cs.error).lineLimit(1)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
              }.buttonStyle(.plain)
              YDSwitch(on: Binding(get: { r.enabled }, set: { v in
                if let i = rules.firstIndex(where: { $0.id == r.id }) { rules[i].enabled = v }
                save()
              }))
            }.listRowBackground(cs.bg.color).listRowSeparator(.hidden)
          }
          .onMove { f, t in
            rules.move(fromOffsets: f, toOffset: t)
            save()
          }
          .onDelete {
            rules.remove(atOffsets: $0)
            save()
          }
        }.listStyle(.plain).scrollContentBackground(.hidden)
      }.frame(maxWidth: 720)
    }.onAppear { rules = TxtTocRules.all }
  }
  private func save() { TxtTocRules.save(rules) }
  private func edit(_ r: TxtTocRule?) {
    Nav.push {
      TxtTocRuleEditor(r) { n in
        if let i = rules.firstIndex(where: { $0.id == n.id }) { rules[i] = n } else { rules.append(n) }
        save()
      }
    }
  }
  private func add(_ t: String) {
    guard let (a, u) = TxtTocRules.add(t) else { return app.show("匯入失敗：不是 TXT 目錄規則") }
    rules = TxtTocRules.all
    app.show("新增 \(a) 條、更新 \(u) 條")
  }
  private func menu() {
    Sheet.pick([("file_open_outlined", "從檔案匯入"), ("link", "從網址匯入"), ("content_paste", "從剪貼簿匯入"), ("ios_share", "匯出"), ("restore", "恢復預設規則")]) { i in
      switch i {
      case 0: RuleImport.file(add)
      case 1: RuleImport.url(add)
      case 2: RuleImport.clip(add)
      case 3: Files.save("txtTocRules.json", TxtTocRules.export())
      default:
        Dialog.confirm("恢復預設規則？", "自己新增或修改的規則會被取代。", ok: "恢復") {
          rules = TxtTocRules.defaults
          save()
        }
      }
    }
  }
}

/// 編輯規則；下方用測試文字即時看找到的標題
struct TxtTocRuleEditor: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  @State private var r: TxtTocRule
  private let done: (TxtTocRule) -> Void
  init(_ r: TxtTocRule?, _ f: @escaping (TxtTocRule) -> Void) {
    _r = State(initialValue: r ?? TxtTocRule())
    done = f
  }

  var body: some View {
    let found = r.titles(r.example).map(\.title)
    VStack(spacing: 0) {
      HStack {
        Button(tr("取消")) { Nav.pop() }.buttonStyle(FilledStyle(kind: .text))
        Spacer()
        Text(tr("TXT 目錄規則")).fs(18, .heavy)
        Spacer()
        Button(tr("儲存")) {
          if r.name.trimmed.isEmpty { return app.show("請輸入名稱") }
          if !r.valid { return app.show("正則語法錯誤") }
          done(r)
          Nav.pop()
        }.buttonStyle(FilledStyle(kind: .text))
      }.padding(.horizontal, 6).frame(height: 56)
      ListPage(bottom: 40) {
        GroupCard {
          line("名稱", $r.name, 1)
          line("目錄正則", $r.rule, 4, mono: true)
          line("標題改寫（可選，例如 第$1章）", $r.replacement, 1)
          line("標題處理 JavaScript（可選，result 是標題）", $r.titleJs, 4, mono: true)
          SwitchRow(title: "啟用", on: $r.enabled)
        }
        SectionTitle("測試文字")
        GroupCard {
          TextField(tr("貼上幾行內容試試看"), text: $r.example, axis: .vertical).lineLimit(5...8).fs(15).padding(16)
          Group {
            if !r.valid { Text(tr("正則語法錯誤")).fg(cs.error) } else if r.bySize { Text(tr("沒有正則：按長度分段")).fg(cs.soft) } else if found.isEmpty { Text(tr("沒有找到標題")).fg(cs.soft) } else {
              VStack(alignment: .leading, spacing: 6) {
                Text(tr("找到 \(found.count) 個標題")).fs(12.5).fg(cs.soft)
                ForEach(Array(found.prefix(50).enumerated()), id: \.offset) { Text($1).fs(14) }
              }
            }
          }.fs(14).frame(maxWidth: .infinity, alignment: .leading).padding(EdgeInsets(top: 10, leading: 16, bottom: 12, trailing: 16))
        }
      }
    }.background(cs.bg.color.ignoresSafeArea())
  }
  private func line(_ hint: String, _ b: Binding<String>, _ n: Int, mono: Bool = false) -> some View {
    TextField(tr(hint), text: b, axis: n > 1 ? .vertical : .horizontal).lineLimit(1...n).font(mono ? .system(size: 14, design: .monospaced) : .system(size: 16)).textInputAutocapitalization(.never).autocorrectionDisabled().padding(16)
  }
}
