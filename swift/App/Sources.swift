import SwiftUI
import UniformTypeIdentifiers

/// 書源管理
struct SourcesView: View {
  @Environment(\.cs) private var cs
  @EnvironmentObject var app: AppState
  @Environment(\.tabBack) private var hosted
  @State private var q = ""
  @State private var group = ""
  @State private var showHidden = false
  /// nil 不在多選
  @State private var sel: Set<String>?

  private var list: [BookSource] {
    let h = app.hiddenSources, k = q.trimmed
    return app.sources.filter { s in
      if !showHidden, h.contains(s.url) { return false }
      if group == "__off" { return !s.enabled }
      if !group.isEmpty, !s.group.contains(group) { return false }
      return k.isEmpty || [s.name, s.url, s.group].contains { $0.localizedCaseInsensitiveContains(k) }
    }
  }

  var body: some View {
    let l = list
    VStack(spacing: 0) {
      if let sel { selectBar(sel, l) } else { bar(l) }
      if app.sources.isEmpty {
        EmptyHint(icon: "hub_outlined", title: "還沒有書源", message: "書源決定能從哪些網站找書。") { Button { importMenu() } label: { IconLabel("add", "匯入書源") }.buttonStyle(FilledStyle()) }
      } else {
        InputBox(icon: "search") { TextField(tr("搜尋 \(app.sources.count) 個書源（啟用 \(app.sources.filter(\.enabled).count)）"), text: $q).autocorrectionDisabled().textInputAutocapitalization(.never) }.padding(EdgeInsets(top: 0, leading: 16, bottom: 8, trailing: 16))
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 8) { ForEach([""] + app.groups + ["__off"], id: \.self) { g in Chip(text: g.isEmpty ? "全部" : g == "__off" ? "已停用" : g, on: group == g) { group = g } } }.padding(.horizontal, 16).padding(.vertical, 1)
        }
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(l.indices, id: \.self) { i in
              row(l[i]).background(cs.card.color)
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: i == 0 ? 20 : 0, bottomLeadingRadius: i == l.count - 1 ? 20 : 0, bottomTrailingRadius: i == l.count - 1 ? 20 : 0, topTrailingRadius: i == 0 ? 20 : 0))
              if i < l.count - 1 { Line(indent: 56).background(cs.card.color) }
            }
          }.padding(EdgeInsets(top: 8, leading: 16, bottom: 160, trailing: 16))
        }
      }
    }
    .background(cs.bg.color.ignoresSafeArea())
    .overlay(alignment: .bottomTrailing) {
      if sel == nil, !app.sources.isEmpty {
        Button { importMenu() } label: { IconLabel("add", "匯入書源").fs(14, .bold).fg(cs.bg).padding(.horizontal, 18).frame(height: 56).background(cs.ink.color, in: RoundedRectangle(cornerRadius: 16)).shadow(color: .black.opacity(0.2), radius: 6, y: 3) }
          .buttonStyle(.plain).padding(.trailing, 16).padding(.bottom, hosted ? 20 : 90)
      }
    }
  }

  private func bar(_ l: [BookSource]) -> some View {
    HStack(spacing: 0) {
      TabBack()
      Text(tr("書源")).fs(24, .heavy).padding(.leading, hosted ? 4 : 16)
      Spacer()
      IconButton("extension_outlined", "Aidoku 漫畫源") { Nav.push { AidokuSourcesView() } }
      IconButton("speed", "檢測書源") { check(l) }.disabled(l.isEmpty)
      IconButton("checklist", "多選整理") { sel = [] }.disabled(app.sources.isEmpty)
      More {
        if !app.hiddenSources.isEmpty { Button(tr(showHidden ? "不顯示隱藏的書源" : "顯示隱藏的書源（\(app.hiddenSources.count)）")) { showHidden.toggle() } }
        Button(tr("啟用目前清單")) { app.editSources(Set(l.map(\.url))) { $0.enabled = true } }
        Button(tr("停用目前清單")) { app.editSources(Set(l.map(\.url))) { $0.enabled = false } }
        Button(tr("匯出目前清單成檔案")) { save(l) }
        Divider()
        Button(tr("刪除所有停用的書源")) { let d = app.sources.filter { !$0.enabled }; Dialog.confirm("刪除 \(d.count) 個書源？", ok: "刪除") { app.deleteSources(Set(d.map(\.url))) } }
        Button(tr("清空所有書源")) { Dialog.confirm("刪除 \(app.sources.count) 個書源？", ok: "刪除") { app.deleteSources(Set(app.sources.map(\.url))) } }
      }
    }.padding(.horizontal, 6).frame(height: 64)
  }
  private func selectBar(_ s: Set<String>, _ l: [BookSource]) -> some View {
    let urls = Set(l.map(\.url)), chosen = app.sources.filter { s.contains($0.url) }
    func act(_ f: @escaping ([BookSource]) -> Void) { if chosen.isEmpty { app.show("還沒有選書源") } else { f(chosen) } }
    return HStack(spacing: 0) {
      IconButton("close", "取消") { sel = nil }
      Text(tr("已選 \(s.count)")).fs(20, .heavy)
      Spacer()
      IconButton("select_all", "全選／取消全選") { sel = urls.isSubset(of: s) ? s.subtracting(urls) : s.union(urls) }
      IconButton("delete_outline", "刪除", color: cs.error) { act { c in Dialog.confirm("刪除 \(c.count) 個書源？", "刪除後無法復原（可以重新匯入）。", ok: "刪除", danger: true) { app.deleteSources(s); sel = [] } } }
      More {
        Button(tr("啟用")) { act { c in app.editSources(s) { $0.enabled = true }; app.show("已處理 \(c.count) 個書源") } }
        Button(tr("停用")) { act { c in app.editSources(s) { $0.enabled = false }; app.show("已處理 \(c.count) 個書源") } }
        Button(tr("設定分組")) { act { c in Dialog.prompt("設定 \(c.count) 個書源的分組", c[0].group, hint: "多個分組用逗號分隔，留空＝不分組", allowEmpty: true) { g in app.editSources(s) { $0.raw["bookSourceGroup"] = g } } } }
        Button(tr("隱藏")) { act { c in app.hide(s, true); app.show("已隱藏 \(c.count) 個書源（仍可搜尋、閱讀）"); sel = nil } }
        Button(tr("取消隱藏")) { act { c in app.hide(s, false); app.show("已取消隱藏 \(c.count) 個書源"); sel = nil } }
        Button(tr("檢測")) { act(check) }
        Button(tr("匯出成檔案")) { act(save) }
        Button(tr("複製 JSON")) { act { c in UIPasteboard.general.string = pretty(c); app.show("已複製 \(c.count) 個書源的 JSON") } }
      }
    }.padding(.horizontal, 6).frame(height: 64)
  }

  private func row(_ s: BookSource) -> some View {
    let on = sel?.contains(s.url) ?? false, g = s.group.splitting("[,;，；]").map(\.trimmed).filter { !$0.isEmpty }
    return HStack(spacing: 12) {
      if sel != nil { Icon(on ? "check_box_rounded" : "check_box_outline_blank_rounded").fg(on ? cs.accent : cs.soft) }
      VStack(alignment: .leading, spacing: 6) {
        Text(s.name.isEmpty ? s.url : s.name).fs(16, .semibold).lineLimit(1)
        Wrap(spacing: 4, run: 4) {
          if showHidden, app.hiddenSources.contains(s.url) { Tag("已隱藏", cs.tertiary) }
          if !g.isEmpty { Tag(g.prefix(2).joined(separator: "、") + (g.count > 2 ? " +\(g.count - 2)" : "")) }
          if s.type == 1, !s.group.contains("有聲") { Tag("有聲") }
          if s.type == 2, !s.group.contains("漫畫") { Tag("漫畫") }
          if s.type == 3 { Tag("檔案（不支援）") }
          if !s.exploreUrl.isEmpty { Tag("發現") }
          if !s.loginUrl.isEmpty || !s.loginUi.isEmpty { Tag("需登入", cs.tint) }
        }
      }.frame(maxWidth: .infinity, alignment: .leading)
      if sel == nil { YDSwitch(on: Binding(get: { s.enabled }, set: { v in app.editSources([s.url]) { $0.enabled = v } })) }
    }
    .padding(EdgeInsets(top: 10, leading: 18, bottom: 10, trailing: 12)).contentShape(Rectangle())
    .onTapGesture { if sel != nil { toggle(s) } else { menu(s) } }
    .onLongPressGesture { if sel == nil { sel = [s.url] } }
  }
  private func toggle(_ s: BookSource) { if sel!.remove(s.url) == nil { sel!.insert(s.url) } }

  private func check(_ l: [BookSource]) { Nav.push { SourceCheckView(sources: l) } }

  private func pretty(_ l: [BookSource]) -> String {
    let r = l.map(\.raw)
    return (try? JSONSerialization.data(withJSONObject: r.count == 1 ? r[0] as Any : r, options: [.prettyPrinted, .withoutEscapingSlashes])).map { String(decoding: $0, as: UTF8.self) } ?? ""
  }
  private func save(_ l: [BookSource]) {
    if l.isEmpty { return }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyyMMdd"
    let d = (try? JSONSerialization.data(withJSONObject: l.map(\.raw), options: [.prettyPrinted, .withoutEscapingSlashes])) ?? Data()
    Files.save("書源_\(l.count)個_\(f.string(from: Date())).json", d) { app.show("已匯出 \(l.count) 個書源") }
  }

  private func menu(_ s: BookSource) {
    Sheet.show {
      VStack(spacing: 0) {
        ListRow(title: s.name, subtitle: [s.url, s.str("bookSourceComment")].filter { !$0.isEmpty }.joined(separator: "\n"), lines: 3)
        Line()
        if !s.loginUrl.isEmpty || !s.loginUi.isEmpty { ListRow(icon: "login", title: "登入") { Nav.close { openLogin(s) } } }
        ListRow(icon: "edit_outlined", title: "編輯與除錯") { Nav.close { Nav.push(swipeBack: false) { SourceEditor(s) } } }
        ListRow(icon: "cookie_outlined", title: "編輯 Cookie") { Nav.close { editCookie(s.url) } }
        if !s.exploreUrl.isEmpty { ExploreSwitch(url: s.url) }
        ListRow(icon: "copy", title: "複製書源 JSON") { Nav.close { UIPasteboard.general.string = pretty([s]); app.show("已複製") } }
        DangerRow(icon: "delete_outline", title: "刪除") { Nav.close { app.deleteSources([s.url]) } }
      }.padding(.bottom, 8)
    }
  }
  private struct ExploreSwitch: View {
    @EnvironmentObject var app: AppState
    let url: String
    var body: some View { SwitchRow(icon: "explore_outlined", title: "顯示在發現頁", on: Binding(get: { app.source(url)?.enabledExplore ?? true }, set: { v in app.editSources([url]) { $0.raw["enabledExplore"] = v } })) }
  }
}

@MainActor
func importMenu() {
  let app = AppState.shared
  Sheet.show {
    VStack(spacing: 0) {
      ListRow(icon: "folder_open_outlined", title: "本機檔案", subtitle: "選擇 .json / .txt 書源檔（可多選）") {
        Nav.close { Files.pick([.json, .plainText, .data], multiple: true) { l in Task { for u in l { if let d = try? Data(contentsOf: u) { await app.importAny(d) } } } } }
      }
      ListRow(icon: "link", title: "網址", subtitle: "書源訂閱網址或 legado:// 匯入連結") { Nav.close { Dialog.prompt("從網址匯入", hint: "https://… 或 legado://import/…", ok: "下一步") { t in Task { await app.importText(t) } } } }
      ListRow(icon: "content_paste", title: "剪貼簿", subtitle: "已複製的書源 JSON 或網址") {
        Nav.close {
          let t = UIPasteboard.general.string ?? ""
          if t.trimmed.isEmpty { app.show("剪貼簿是空的") } else { Task { await app.importText(t) } }
        }
      }
      ListRow(icon: "add_circle_outline", title: "新建書源", subtitle: "自己寫規則") { Nav.close { Nav.push(swipeBack: false) { SourceEditor() } } }
      ListRow(icon: "extension_outlined", title: "Aidoku 漫畫源", subtitle: "安裝 Aidoku 社群書源（.aix）") { Nav.close { Nav.push { AidokuSourcesView() } } }
    }.padding(.bottom, 8)
  }
}

/// 匯入前先看清單
@MainActor
func importPreview(_ l: [BookSource], _ f: @escaping () -> Void) {
  let app = AppState.shared, have = Set(app.sources.map(\.url)), n = l.filter { have.contains($0.url) }.count
  Sheet.show(l.count > 4 ? 0.7 : 0.45) {
    VStack(spacing: 0) {
      ListRow(title: "\(l.count) 個書源", subtitle: n == 0 ? "全部都是新的" : "其中 \(n) 個已經有了，會更新成這個版本")
      Line()
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(l.indices, id: \.self) { i in ListRow(icon: "hub_outlined", title: l[i].name, subtitle: l[i].group.isEmpty ? l[i].url : l[i].group, lines: 1, trailing: { Tag(have.contains(l[i].url) ? "更新" : "新增") }) }
        }
      }
      HStack(spacing: 12) {
        Button(tr("取消")) { Nav.close() }.buttonStyle(FilledStyle(kind: .outline, wide: true))
        Button(tr("導入")) { Nav.close(then: f) }.buttonStyle(FilledStyle(wide: true))
      }.padding(16)
    }
  }
}

// MARK: - Aidoku 書源

func langName(_ l: String) -> String {
  ["zh": "中文", "zh-hans": "簡體中文", "zh-hant": "繁體中文", "en": "英文", "ja": "日文", "ko": "韓文", "multi": "多語", "es": "西班牙文", "fr": "法文", "de": "德文", "pt": "葡萄牙文", "pt-br": "葡萄牙文", "ru": "俄文", "vi": "越南文", "id": "印尼文", "th": "泰文", "it": "義大利文", "ar": "阿拉伯文", "tr": "土耳其文", "pl": "波蘭文"][l.lowercased()] ?? l
}

struct AidokuSourcesView: View {
  @Environment(\.cs) private var cs
  @EnvironmentObject var app: AppState
  @State var tab: Int
  @State private var repos: [(url: String, repo: AidokuRepo?, error: String)]?
  @State private var q = ""
  @State private var lang = ""
  @State private var adult = false
  @State private var busy: Set<String> = []
  init(tab: Int = 0, repo: AidokuRepo? = nil) {
    _tab = State(initialValue: tab)
    if let repo { _repos = State(initialValue: [(url: repo.url, repo: repo, error: "")]) }
  }

  var body: some View {
    Page("Aidoku 漫畫源") {
      IconButton("file_open_outlined", "從檔案安裝 .aix") {
        Files.pick([.data]) { l in if let u = l.first, let d = try? Data(contentsOf: u) { Dialog.confirm("導入書源？", "確定要導入「\(u.lastPathComponent)」？", ok: "導入") { Task { await app.importAny(d) } } } }
      }
      IconButton("playlist_add", "書源清單") { editRepos() }
    } content: {
      // Page 會讓每個直接子項填滿可用高度。把分頁和內容包成一組，只讓清單伸展。
      VStack(spacing: 0) {
        tabs
        if tab == 0 { installed } else { available }
      }
    }.task { if repos == nil { await load() } }
  }

  private var tabs: some View {
    HStack(spacing: 0) {
      ForEach(0..<2) { i in
        Button { tab = i } label: {
          Text(tr(["已安裝", "可安裝"][i])).fs(14, .bold).fg(tab == i ? cs.accent : cs.soft).frame(maxWidth: .infinity).frame(height: 46).overlay(alignment: .bottom) { if tab == i { Capsule().fill(cs.accent.color).frame(width: 48, height: 3) } }.contentShape(Rectangle())
        }.buttonStyle(.plain)
      }
    }.frame(height: 46).overlay(alignment: .bottom) { Line() }
  }

  private func icon(_ i: UIImage?) -> some View {
    Group { if let i { Image(uiImage: i).resizable() } else { Icon("extension_outlined").fg(cs.soft) } }.frame(width: 40, height: 40).clipShape(RoundedRectangle(cornerRadius: 10))
  }

  @ViewBuilder private var installed: some View {
    if app.aidoku.isEmpty { EmptyHint(icon: "extension_outlined", title: "還沒有安裝 Aidoku 漫畫源", message: "到「可安裝」挑選書源，安裝後就能搜尋、看漫畫。") } else {
      ListPage(bottom: 40) {
        GroupCard {
          ForEach(app.aidoku) { s in
            HStack(spacing: 16) {
              icon(UIImage(contentsOfFile: s.icon.path))
              VStack(alignment: .leading, spacing: 3) {
                Text(s.name).fs(16, .semibold).lineLimit(1)
                Text("\(s.languages.map(langName).joined(separator: "、"))　v\(s.version)").fs(12).fg(cs.soft).lineLimit(1)
              }.frame(maxWidth: .infinity, alignment: .leading)
              YDSwitch(on: Binding(get: { s.enabled }, set: { v in app.setAidoku(s) { $0.enabled = v } }))
              More {
                Button(tr("書源設定")) { Nav.push { AidokuSettingsView(source: s) } }
                Button(tr("移除")) { app.removeAidoku(s) }
              }.padding(.leading, -12)
            }.padding(EdgeInsets(top: 8, leading: 18, bottom: 8, trailing: 4)).contentShape(Rectangle()).onTapGesture { Nav.push { AidokuBrowse(source: s) } }
          }
        }.padding(.top, 8)
      }
    }
  }

  @ViewBuilder private var available: some View {
    if let repos {
      if repos.isEmpty {
        EmptyHint(icon: "playlist_add", title: "還沒有書源清單", message: "加入清單網址後，這裡會列出可安裝的書源。") { Button { editRepos() } label: { IconLabel("add", "加入清單") }.buttonStyle(FilledStyle()) }
      } else {
        let all = repos.flatMap { $0.repo?.items ?? [] }, order = ["zh", "zh-Hant", "zh-Hans", "en", "ja", "ko"]
        let langs = Set(all.flatMap(\.languages)).subtracting(["multi"]).sorted { (order.firstIndex(of: $0) ?? 99, $0) < (order.firstIndex(of: $1) ?? 99, $1) }
        let shown = all.filter { s in
          (adult || s.contentRating < 2) && (lang.isEmpty || s.languages.contains { $0 == lang || $0.hasPrefix(lang + "-") || $0 == "multi" }) && (q.trimmed.isEmpty || s.name.localizedCaseInsensitiveContains(q.trimmed) || s.id.contains(q.trimmed.lowercased()))
        }.sorted { $0.name < $1.name }
        InputBox(icon: "search") { TextField(tr("搜尋書源名稱"), text: $q).autocorrectionDisabled() }.fixedSize(horizontal: false, vertical: true).padding(EdgeInsets(top: 10, leading: 16, bottom: 8, trailing: 16))
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 8) {
            Chip(text: "18+", on: adult) { adult.toggle() }
            ForEach([""] + langs, id: \.self) { l in Chip(text: l.isEmpty ? "全部" : langName(l), on: lang == l) { lang = l } }
          }.padding(.horizontal, 16).padding(.vertical, 1)
        }.fixedSize(horizontal: false, vertical: true)
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(repos.filter { $0.repo == nil }, id: \.url) { r in Text("\(r.url)\n讀取失敗：\(r.error)").fs(13).fg(cs.error).padding(12) }
            ForEach(shown) { row($0) }
          }.padding(.top, 4).padding(.bottom, 40)
        }.scrollDismissesKeyboard(.interactively).refreshable { await load() }
      }
    } else { Busy() }
  }
  private func row(_ s: AidokuRepoItem) -> some View {
    let cur = app.aidoku.first { $0.id == s.id }, label = cur == nil ? "安裝" : cur!.version < s.version ? "更新" : "已安裝"
    return HStack(spacing: 16) {
      AsyncImage(url: URL(string: s.icon)) { $0.resizable() } placeholder: { Icon("extension_outlined").fg(cs.soft) }.frame(width: 40, height: 40).clipShape(RoundedRectangle(cornerRadius: 10))
      VStack(alignment: .leading, spacing: 4) {
        Text(s.name).fs(16, .semibold).lineLimit(1)
        Wrap(spacing: 4, run: 4) {
          Tag(s.languages.prefix(3).map(langName).joined(separator: "、") + (s.languages.count > 3 ? " 等 \(s.languages.count) 種" : ""))
          Tag("v\(s.version)")
          if s.contentRating >= 2 { Tag("18+", cs.error.alpha(0.2)) } else if s.contentRating == 1 { Tag("含暗示內容") }
        }
      }.frame(maxWidth: .infinity, alignment: .leading)
      if busy.contains(s.id) { Spinner(size: 24, width: 2.5) } else {
        Button(tr(label)) { Dialog.confirm("\(label)書源？", "確定要\(label)「\(s.name)」（v\(s.version)）？", ok: label) { install(s) } }.buttonStyle(FilledStyle(kind: .neutral, height: 38)).disabled(label == "已安裝")
      }
    }.padding(.horizontal, 18).padding(.vertical, 8)
  }
  private func install(_ s: AidokuRepoItem) {
    busy.insert(s.id)
    Task {
      do {
        let r = try await Aidoku.install(from: s.download)
        app.show("已安裝「\(r.name)」")
      } catch { app.show("安裝失敗：\(error.localizedDescription)") }
      app.aidoku = Aidoku.installed
      busy.remove(s.id)
    }
  }
  private func editRepos() {
    final class Box: ObservableObject { @Published var t = Aidoku.repos.joined(separator: "\n") }
    struct V: View {
      @ObservedObject var b: Box
      var body: some View {
        VStack(alignment: .leading, spacing: 10) {
          Text(tr("一行一個書源清單網址。")).fs(13)
          InputBox { TextField("https://…/index.min.json", text: $b.t, axis: .vertical).lineLimit(3...5).fs(13).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled() }
        }
      }
    }
    let b = Box()
    Dialog.show("書源清單網址", actions: [.init(title: "取消"), .init(title: "儲存", filled: true) {
      Aidoku.repos = b.t.components(separatedBy: "\n").map(\.trimmed).filter { !$0.isEmpty }
      Task { await load() }
    }]) { V(b: b) }
  }
  private func load() async {
    let urls = Aidoku.repos
    var out: [(url: String, repo: AidokuRepo?, error: String)] = []
    for u in urls { do { out.append((u, try await Aidoku.repo(u), "")) } catch { out.append((u, nil, error.localizedDescription)) } }
    repos = out
  }
}

/// 只看一個 Aidoku 書源
struct AidokuBrowse: View {
  let source: AidokuSource
  @State private var ask = 0
  var body: some View {
    Page(source.name) { IconButton("search", "在這個書源搜尋") { ask += 1 } } content: { AidokuExplore(source: source, askSearch: ask) }
  }
}
