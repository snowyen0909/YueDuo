import SwiftUI
import UIKit

/// 書源編輯：欄位與 Legado 3.x 相同；也可以直接改整份 JSON，並實際跑一次搜尋 → 詳情 → 目錄 → 正文
struct SourceEditor: View {
  struct F: Identifiable {
    var k: String, name: String, hint: String
    var id: String { k }
  }
  private static let tabs: [(String, [F])] = [
    ("基本", [
      F(k: "bookSourceUrl", name: "書源網址", hint: "必填，用來辨識書源"),
      F(k: "bookSourceName", name: "書源名稱", hint: "必填"),
      F(k: "bookSourceGroup", name: "分組", hint: "多個分組用逗號分隔"),
      F(k: "bookSourceComment", name: "註解", hint: ""),
      F(k: "header", name: "請求標頭", hint: "JSON，例如 {\"User-Agent\":\"…\"}"),
      F(k: "loginUrl", name: "登入網址／JS", hint: ""),
      F(k: "loginUi", name: "登入介面", hint: "JSON 陣列（表單登入）"),
      F(k: "loginCheckJs", name: "登入檢查 JS", hint: ""),
      F(k: "jsLib", name: "jsLib", hint: "共用 JS 函式"),
      F(k: "bookUrlPattern", name: "書籍網址正則", hint: ""),
      F(k: "concurrentRate", name: "並發率", hint: "例如 1000 或 3/1000"),
      F(k: "coverDecodeJs", name: "封面解密 JS", hint: ""),
    ]),
    ("搜尋", [
      F(k: "searchUrl", name: "搜尋網址", hint: "{{key}} 關鍵字、{{page}} 頁數"),
      F(k: "ruleSearch.checkKeyWord", name: "校驗關鍵字", hint: ""),
      F(k: "ruleSearch.bookList", name: "書籍列表", hint: ""),
      F(k: "ruleSearch.name", name: "書名", hint: ""),
      F(k: "ruleSearch.author", name: "作者", hint: ""),
      F(k: "ruleSearch.kind", name: "分類", hint: ""),
      F(k: "ruleSearch.wordCount", name: "字數", hint: ""),
      F(k: "ruleSearch.lastChapter", name: "最新章節", hint: ""),
      F(k: "ruleSearch.intro", name: "簡介", hint: ""),
      F(k: "ruleSearch.coverUrl", name: "封面", hint: ""),
      F(k: "ruleSearch.bookUrl", name: "詳情頁網址", hint: ""),
    ]),
    ("發現", [
      F(k: "exploreUrl", name: "發現網址", hint: "「名稱::網址」一行一個，或 JSON／@js"),
      F(k: "ruleExplore.bookList", name: "書籍列表", hint: "留空就沿用搜尋規則"),
      F(k: "ruleExplore.name", name: "書名", hint: ""),
      F(k: "ruleExplore.author", name: "作者", hint: ""),
      F(k: "ruleExplore.kind", name: "分類", hint: ""),
      F(k: "ruleExplore.wordCount", name: "字數", hint: ""),
      F(k: "ruleExplore.lastChapter", name: "最新章節", hint: ""),
      F(k: "ruleExplore.intro", name: "簡介", hint: ""),
      F(k: "ruleExplore.coverUrl", name: "封面", hint: ""),
      F(k: "ruleExplore.bookUrl", name: "詳情頁網址", hint: ""),
    ]),
    ("詳情", [
      F(k: "ruleBookInfo.init", name: "預處理", hint: ""),
      F(k: "ruleBookInfo.name", name: "書名", hint: ""),
      F(k: "ruleBookInfo.author", name: "作者", hint: ""),
      F(k: "ruleBookInfo.kind", name: "分類", hint: ""),
      F(k: "ruleBookInfo.wordCount", name: "字數", hint: ""),
      F(k: "ruleBookInfo.lastChapter", name: "最新章節", hint: ""),
      F(k: "ruleBookInfo.intro", name: "簡介", hint: ""),
      F(k: "ruleBookInfo.coverUrl", name: "封面", hint: ""),
      F(k: "ruleBookInfo.tocUrl", name: "目錄網址", hint: ""),
      F(k: "ruleBookInfo.canReName", name: "允許修改書名作者", hint: ""),
      F(k: "ruleBookInfo.downloadUrls", name: "下載網址", hint: ""),
    ]),
    ("目錄", [
      F(k: "ruleToc.preUpdateJs", name: "更新前 JS", hint: ""),
      F(k: "ruleToc.chapterList", name: "章節列表", hint: "前面加 - 代表反轉順序"),
      F(k: "ruleToc.chapterName", name: "章節名稱", hint: ""),
      F(k: "ruleToc.chapterUrl", name: "章節網址", hint: ""),
      F(k: "ruleToc.formatJs", name: "格式化 JS", hint: ""),
      F(k: "ruleToc.isVolume", name: "是否為卷名", hint: ""),
      F(k: "ruleToc.isVip", name: "是否 VIP", hint: ""),
      F(k: "ruleToc.isPay", name: "是否已購買", hint: ""),
      F(k: "ruleToc.updateTime", name: "更新時間", hint: ""),
      F(k: "ruleToc.nextTocUrl", name: "目錄下一頁", hint: ""),
    ]),
    ("正文", [
      F(k: "ruleContent.content", name: "正文", hint: ""),
      F(k: "ruleContent.title", name: "章節標題", hint: ""),
      F(k: "ruleContent.nextContentUrl", name: "正文下一頁", hint: ""),
      F(k: "ruleContent.webJs", name: "WebView JS", hint: ""),
      F(k: "ruleContent.sourceRegex", name: "資源正則", hint: ""),
      F(k: "ruleContent.replaceRegex", name: "替換規則", hint: ""),
      F(k: "ruleContent.imageStyle", name: "圖片樣式", hint: "FULL／TEXT"),
      F(k: "ruleContent.imageDecode", name: "圖片解密", hint: ""),
      F(k: "ruleContent.payAction", name: "購買動作", hint: ""),
    ]),
  ]
  private static let rules = ["ruleSearch", "ruleExplore", "ruleBookInfo", "ruleToc", "ruleContent"]

  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  let old: String?
  let saved: (BookSource) -> Void
  @State private var raw: [String: Any]
  @State private var tab = 0
  @State private var json = ""
  @State private var bad: String?
  @State private var dirty = false

  init(_ s: BookSource? = nil, saved f: @escaping (BookSource) -> Void = { _ in }) {
    old = s?.url
    saved = f
    _raw = State(initialValue: Self.normal(s?.raw ?? ["bookSourceUrl": "", "bookSourceName": "", "bookSourceType": 0, "enabled": true, "enabledExplore": true]))
  }
  /// 規則可能是 JSON 字串，統一成物件
  private static func normal(_ m: [String: Any]) -> [String: Any] {
    var m = m
    for k in rules { if let t = m[k] as? String, let j = JSON.parse(t) as? [String: Any] { m[k] = j } }
    return m
  }
  private var clean: [String: Any] { raw.filter { !(Self.rules.contains($0.key) && ($0.value as? [String: Any])?.isEmpty == true) } }
  private static func pretty(_ m: [String: Any]) -> String { (try? JSONSerialization.data(withJSONObject: m, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])).map { String(decoding: $0, as: UTF8.self) } ?? "" }

  private func get(_ k: String) -> String {
    let p = k.components(separatedBy: ".")
    return JSON.text(p.count == 1 ? raw[k] : (raw[p[0]] as? [String: Any])?[p[1]])
  }
  private func put(_ k: String, _ v: String) {
    dirty = true
    let p = k.components(separatedBy: "."), x: Any? = v.isEmpty ? nil : v
    if p.count == 1 { raw[k] = x } else {
      var m = raw[p[0]] as? [String: Any] ?? [:]
      m[p[1]] = x
      raw[p[0]] = m
    }
  }
  private var last: Int { Self.tabs.count }
  /// 從 JSON 分頁套回欄位
  private func apply() -> Bool {
    if tab != last { return true }
    guard let m = JSON.parse(json) as? [String: Any] else {
      bad = tr("格式有誤：最外層要是 { … } 物件")
      return false
    }
    bad = nil
    raw = Self.normal(m)
    return true
  }
  private func go(_ i: Int) {
    if i == tab || !apply() { return }
    if i == last { json = Self.pretty(clean) }
    tab = i
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        IconButton("arrow_back_ios_new", "返回", size: 20) { leave() }
        Text(tr(old == nil ? "新建書源" : "編輯書源")).fs(20, .heavy).padding(.leading, 4)
        Spacer()
        IconButton("bug_report_outlined", "除錯") { debug() }
        IconButton("copy", "複製 JSON") {
          if !apply() { return }
          UIPasteboard.general.string = Self.pretty(clean)
          app.show("已複製")
        }
        Button(tr("儲存")) { save() }.buttonStyle(FilledStyle(height: 38)).padding(.trailing, 8)
      }.padding(.horizontal, 6).frame(height: 56)
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 0) {
          ForEach(0...last, id: \.self) { i in
            Button { go(i) } label: { Text(i == last ? "JSON" : tr(Self.tabs[i].0)).fs(14, .bold).fg(tab == i ? cs.accent : cs.soft).padding(.horizontal, 14).frame(height: 44).overlay(alignment: .bottom) { if tab == i { Capsule().fill(cs.accent.color).frame(height: 3).padding(.horizontal, 10) } }.contentShape(Rectangle()) }.buttonStyle(.plain)
          }
        }
      }
      Line()
      if tab == last { jsonPage } else { page(tab) }
    }.background(cs.bg.color.ignoresSafeArea())
  }

  private var jsonPage: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let bad { Text(bad).fs(12).fg(cs.error) }
      TextEditor(text: Binding(get: { json }, set: {
        json = $0
        dirty = true
      })).font(.system(size: 12.5, design: .monospaced)).scrollContentBackground(.hidden).autocorrectionDisabled().textInputAutocapitalization(.never).padding(8).background(cs.card.color, in: RoundedRectangle(cornerRadius: 14))
    }.padding(12)
  }
  private func page(_ i: Int) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        if i == 0 { basic.padding(.horizontal, -16) }
        ForEach(Self.tabs[i].1) { f in
          VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
              Text(tr(f.name)).fs(13.5, .bold)
              Text(f.k.components(separatedBy: ".").last ?? "").font(.system(size: 11, design: .monospaced)).fg(cs.soft)
            }.padding(.leading, 4)
            TextField(tr(f.hint), text: Binding(get: { get(f.k) }, set: { put(f.k, $0) }), axis: .vertical).lineLimit(1...8).font(.system(size: 13.5, design: .monospaced)).autocorrectionDisabled().textInputAutocapitalization(.never)
              .padding(.horizontal, 14).padding(.vertical, 12).background(cs.deep.color, in: RoundedRectangle(cornerRadius: 12))
          }
        }
      }.padding(EdgeInsets(top: 12, leading: 16, bottom: 40, trailing: 16))
    }.scrollDismissesKeyboard(.interactively).id(i)
  }
  private static let types = ["文字", "有聲", "圖片／漫畫", "檔案", "影片"]
  private var basic: some View {
    let t = min(max((raw["bookSourceType"] as? NSNumber)?.intValue ?? 0, 0), 4)
    return GroupCard {
      ListRow(title: "書源類型", trailing: {
        Menu { ForEach(0..<5, id: \.self) { i in Button(tr(Self.types[i])) {
          raw["bookSourceType"] = i
          dirty = true
        } } } label: {
          HStack(spacing: 4) {
            Text(tr(Self.types[t])).fs(14)
            Icon("expand_more", 18)
          }.fg(cs.ink)
        }
      })
      ForEach([("enabled", "啟用"), ("enabledExplore", "顯示在發現頁"), ("enabledCookieJar", "自動保存 Cookie")], id: \.0) { x in
        SwitchRow(title: x.1, on: Binding(get: { raw[x.0] as? Bool ?? (x.0 != "enabledCookieJar") }, set: {
          raw[x.0] = $0
          dirty = true
        }))
      }
    }
  }

  // MARK: 動作

  private func leave() { dirty ? Dialog.confirm("還沒儲存", "要放棄這次的修改嗎？", ok: "放棄") { Nav.pop() } : Nav.pop() }
  private func debug() {
    if !apply() { return }
    let s = BookSource(clean)
    if s.url.isEmpty { return app.show("先填書源網址") }
    Sheet.show(0.85) { SourceDebug(source: s) }
  }
  private func save() {
    if !apply() { return app.show("JSON 格式有誤，請先修正") }
    let s = BookSource(clean)
    if s.url.trimmed.isEmpty || s.name.trimmed.isEmpty {
      app.show("書源網址和名稱是必填的")
      return go(0)
    }
    func write() {
      var l = app.sources
      if let old, old != s.url { l.removeAll { $0.url == s.url } }
      if let i = l.firstIndex(where: { $0.url == old ?? s.url }) { l[i] = s } else { l.insert(s, at: 0) }
      app.sources = l
      app.saveSources()
      dirty = false
      app.show("已儲存")
      saved(s)
      Nav.pop()
    }
    if old == nil, let e = app.source(s.url) { Dialog.confirm("覆蓋現有書源？", "已經有網址相同的書源「\(e.name)」。", ok: "覆蓋", write) } else { write() }
  }
}

private struct SourceDebug: View {
  @Environment(\.cs) private var cs
  let source: BookSource
  @State private var key = "我的"
  @State private var log: [(text: String, bad: Bool)] = []
  @State private var busy = false
  var body: some View {
    VStack(spacing: 12) {
      HStack(spacing: 10) {
        InputBox(icon: "search") { TextField(tr("關鍵字，或直接貼詳情頁網址"), text: $key).autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.search).onSubmit { run() } }
        Button { run() } label: { if busy { Spinner(size: 18, width: 2) } else { Text(tr("開始")) } }.buttonStyle(FilledStyle(height: 46)).disabled(busy)
      }
      if log.isEmpty { Text(tr("依序測試 搜尋 → 詳情 → 目錄 → 正文")).fs(14).fg(cs.soft).frame(maxHeight: .infinity) } else {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 8) {
            ForEach(log.indices, id: \.self) { i in
              let head = log[i].text.hasPrefix("▶")
              Text(log[i].text).font(head ? .system(size: 13, weight: .bold) : .system(size: 12.5, design: .monospaced)).fg(log[i].bad ? cs.error : cs.ink).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
          }.padding(.bottom, 24)
        }
      }
    }.padding(.horizontal, 16)
  }
  private func add(_ s: String, bad: Bool = false) { log.append((s, bad)) }
  private func brief(_ s: String, _ n: Int = 160) -> String {
    let t = s.replacing("\\s+") { _ in " " }.trimmed
    return t.count > n ? t.prefix(n) + "…" : t
  }
  private func run() {
    if busy { return }
    busy = true
    log = []
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    Task {
      let mark = Log.all.count, w = WebBook(source, on: .detail)
      do {
        let k = key.trimmed
        var b = Book()
        if k.hasPrefix("http") {
          b.bookUrl = k
          b.origin = source.url
          b.originName = source.name
          b.type = source.type
          add("▶ 直接用詳情頁網址")
        } else {
          add("▶ 搜尋「\(k)」")
          let l = try await w.search(k)
          add("搜尋到 \(l.count) 本")
          for x in l.prefix(3) { add("・\(x.name)／\(x.author)\n  \(x.bookUrl)") }
          guard let f = l.first else { throw AppError("搜尋結果是空的，檢查「搜尋網址」與「書籍列表」規則") }
          b = f
        }
        add("▶ 詳情：\(b.bookUrl)")
        let (i, res) = try await w.info(b)
        add("書名：\(i.name)　作者：\(i.author)\n最新章節：\(i.lastChapter)\n簡介：\(brief(i.intro, 80))")
        add("▶ 目錄")
        let t = try await w.toc(i, preloaded: res)
        add("共 \(t.count) 章")
        guard let c = t.first else { throw AppError("目錄是空的，檢查「章節列表」規則") }
        add("第一章：\(c.title)\n  \(c.url)\n最後一章：\(t.last!.title)")
        add("▶ 正文：\(c.title)")
        let next = t.count > 1 ? t[1].url : nil
        switch source.type {
        case 1, 4: add("播放網址：\(brief(try await w.raw(c, book: i), 400))")
        case 2:
          let l = try await w.images(c, book: i, nextUrl: next)
          add("\(l.count) 張圖\n\(l.first?.url ?? "")")
          if l.isEmpty { throw AppError("這一話沒有圖片") }
        default:
          let s = try await w.content(c, book: i, nextUrl: next)
          add("\(s.count) 字：\(brief(s))")
          if s.isEmpty { throw AppError("正文是空的") }
        }
        add("✓ 完成，書源可以正常使用")
      } catch { add("✗ \(error.localizedDescription)", bad: true) }
      let l = Log.all
      if l.count > mark { add("JS 日誌：\n" + l[mark...].prefix(30).joined(separator: "\n")) }
      busy = false
    }
  }
}
