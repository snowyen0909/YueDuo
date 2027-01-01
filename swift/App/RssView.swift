import SwiftUI
import UIKit

struct RssIcon: View {
  @Environment(\.cs) private var cs
  let s: RssSource, size: CGFloat
  var body: some View {
    let word = Text(String(s.name.prefix(1))).fs(size * 0.42, .bold).fg(cs.accent).frame(width: size, height: size).background(cs.tint.color)
    Group { if s.icon.hasPrefix("http") { AsyncImage(url: URL(string: s.icon)) { $0.resizable().scaledToFill() } placeholder: { word } } else { word } }.frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: size * 0.28))
  }
}

struct RssView: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  @Environment(\.tabBack) private var hosted
  @State private var list = RssSource.all
  var body: some View {
    let l = list.filter(\.enabled)
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        TabBack()
        Text(tr("訂閱")).serif(30).tracking(1).padding(.leading, hosted ? 4 : 16)
        Spacer()
        IconButton("add", "匯入訂閱源") { importRss() }
        IconButton("tune", "管理訂閱源") { Nav.push { RssManage() } }
      }.padding(.horizontal, 6).frame(height: 64)
      if l.isEmpty { EmptyHint(icon: "rss_feed", title: list.isEmpty ? "還沒有訂閱源" : "訂閱源都停用了", message: "按右上角＋加入訂閱源") } else {
        ScrollView {
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 78, maximum: 96), spacing: 8, alignment: .top)], spacing: 12) {
            ForEach(l) { s in
              Button { open(s) } label: {
                VStack(spacing: 6) {
                  RssIcon(s: s, size: 52)
                  Text(s.name).fs(12).lineLimit(2).multilineTextAlignment(.center)
                }.padding(.top, 6).frame(maxWidth: .infinity).contentShape(Rectangle())
              }.buttonStyle(.plain).contextMenu {
                Button(tr("停用")) { edit { l in if let i = l.firstIndex(where: { $0.url == s.url }) { l[i].enabled = false } } }
                Button(tr("刪除"), role: .destructive) { edit { $0.removeAll { $0.url == s.url } } }
              }
            }
          }.padding(EdgeInsets(top: 8, leading: 16, bottom: 120, trailing: 16))
        }
      }
    }.background(cs.bg.color.ignoresSafeArea()).onAppear { list = RssSource.all }.onReceive(app.objectWillChange) { _ in DispatchQueue.main.async {
      let n = RssSource.all
      if n.map({ $0.url + "\($0.enabled)" }) != list.map({ $0.url + "\($0.enabled)" }) { list = n }
    } }
  }
  private func edit(_ f: (inout [RssSource]) -> Void) {
    var l = RssSource.all
    f(&l)
    RssSource.save(l)
    list = l
  }
  private func open(_ s: RssSource) {
    if s.single { Overlay.present(BrowserView(request: BrowserRequest(url: s.url, title: s.name, html: nil, done: nil))) } else { Nav.push { RssArticles(s: s) } }
  }
}

@MainActor
func importRss() {
  let c = UIPasteboard.general.hasStrings ? (UIPasteboard.general.string ?? "").trimmed : ""
  Dialog.prompt("匯入訂閱源", c.hasPrefix("http") || c.hasPrefix("[") || c.hasPrefix("{") ? c : "", hint: "訂閱源網址，或貼上 JSON", ok: "匯入") { t in
    Task {
      do {
        var s = t
        if s.hasPrefix("http") { s = Charset.decode(try await HTTP.data(s, headers: ["User-Agent": HTTP.userAgent], timeout: 30).0, nil) }
        let l = RssSource.parse(s)
        if l.isEmpty { throw AppError("沒有找到訂閱源（需要閱讀的訂閱源 JSON）") }
        let (a, u) = RssSource.add(l)
        AppState.shared.poke()
        Overlay.toast(tr("已匯入 \(l.count) 個訂閱源（新增 \(a)、更新 \(u)）"))
      } catch { Overlay.toast(tr("匯入失敗：") + error.localizedDescription) }
    }
  }
}

struct RssManage: View {
  @Environment(\.cs) private var cs
  @EnvironmentObject private var app: AppState
  @State private var list = RssSource.all
  @State private var q = ""
  @State private var group = ""
  /// nil 不在多選
  @State private var sel: Set<String>?

  private static func groups(_ s: RssSource) -> [String] { s.group.splitting("[,;，；]").map(\.trimmed).filter { !$0.isEmpty } }
  private var shown: [RssSource] {
    let k = q.trimmed
    return list.filter { s in
      if group == "__off" { return !s.enabled }
      if !group.isEmpty, !Self.groups(s).contains(group) { return false }
      return k.isEmpty || [s.name, s.url, s.group].contains { $0.localizedCaseInsensitiveContains(k) }
    }
  }

  var body: some View {
    let l = shown
    VStack(spacing: 0) {
      if let sel { selectBar(sel, l) } else { bar(l) }
      if list.isEmpty { EmptyHint(icon: "rss_feed", title: "還沒有訂閱源") { Button { importRss() } label: { IconLabel("add", "匯入訂閱源") }.buttonStyle(FilledStyle()) } } else {
        InputBox(icon: "search") { TextField(tr("搜尋 \(list.count) 個訂閱源（啟用 \(list.filter(\.enabled).count)）"), text: $q).autocorrectionDisabled().textInputAutocapitalization(.never) }.padding(EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16))
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 8) { ForEach(chips, id: \.self) { g in Chip(text: g.isEmpty ? "全部" : g == "__off" ? "已停用" : g, on: group == g) { group = g } } }.padding(.horizontal, 16).padding(.vertical, 1)
        }
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(l) { s in
              row(s)
              if s.url != l.last?.url { Line(indent: 68) }
            }
          }.background(cs.card.color).clipShape(RoundedRectangle(cornerRadius: 20)).padding(EdgeInsets(top: 8, leading: 16, bottom: 60, trailing: 16))
        }
      }
    }.background(cs.bg.color.ignoresSafeArea()).onReceive(app.objectWillChange) { _ in DispatchQueue.main.async {
      let n = RssSource.all
      if n.map(\.url) != list.map(\.url) { list = n }
    } }
  }
  private var chips: [String] {
    var out = [""]
    for g in list.flatMap(Self.groups) where !out.contains(g) { out.append(g) }
    return out + ["__off"]
  }

  private func bar(_ l: [RssSource]) -> some View {
    HStack(spacing: 0) {
      IconButton("arrow_back_ios_new", "返回", size: 20) { Nav.pop() }
      Text(tr("管理訂閱源")).fs(20, .heavy).padding(.leading, 4)
      Spacer()
      IconButton("add", "匯入訂閱源") { importRss() }
      IconButton("checklist", "多選整理") { sel = [] }.disabled(list.isEmpty)
      More {
        Button(tr("啟用目前清單")) { edit(Set(l.map(\.url))) { $0.enabled = true } }
        Button(tr("停用目前清單")) { edit(Set(l.map(\.url))) { $0.enabled = false } }
        Button(tr("匯出目前清單成檔案")) { save(l) }
        Divider()
        Button(tr("刪除所有停用的訂閱源")) { remove(Set(list.filter { !$0.enabled }.map(\.url))) }
      }
    }.padding(.horizontal, 6).frame(height: 56)
  }
  private func selectBar(_ s: Set<String>, _ l: [RssSource]) -> some View {
    let urls = Set(l.map(\.url)), chosen = list.filter { s.contains($0.url) }
    func act(_ f: () -> Void) { if chosen.isEmpty { app.show("還沒有選訂閱源") } else { f() } }
    return HStack(spacing: 0) {
      IconButton("close", "取消") { sel = nil }
      Text(tr("已選 \(s.count)")).fs(20, .heavy)
      Spacer()
      IconButton("select_all", "全選／取消全選") { sel = urls.isSubset(of: s) ? s.subtracting(urls) : s.union(urls) }
      IconButton("delete_outline", "刪除", color: cs.error) { act { remove(s) } }
      More {
        Button(tr("啟用")) { act { edit(s) { $0.enabled = true } } }
        Button(tr("停用")) { act { edit(s) { $0.enabled = false } } }
        Button(tr("設定分組")) { act { Dialog.prompt("設定 \(chosen.count) 個訂閱源的分組", chosen[0].group, hint: "多個分組用逗號分隔，留空＝不分組", allowEmpty: true) { g in edit(s) { $0.raw["sourceGroup"] = g.trimmed } } } }
        Button(tr("移到最前面")) { act { set(chosen + list.filter { !s.contains($0.url) }) } }
        Button(tr("匯出成檔案")) { act { save(chosen) } }
      }
    }.padding(.horizontal, 6).frame(height: 56)
  }
  private func row(_ s: RssSource) -> some View {
    let on = sel?.contains(s.url) ?? false
    return HStack(spacing: 14) {
      if sel != nil { Icon(on ? "check_box_rounded" : "check_box_outline_blank_rounded").fg(on ? cs.accent : cs.soft) }
      RssIcon(s: s, size: 36)
      VStack(alignment: .leading, spacing: 3) {
        Text(s.name).fs(16, .semibold).lineLimit(1)
        Text([s.group, s.url].filter { !$0.isEmpty }.joined(separator: "・")).fs(12).fg(cs.soft).lineLimit(1)
      }.frame(maxWidth: .infinity, alignment: .leading)
      if sel == nil { YDSwitch(on: Binding(get: { s.enabled }, set: { v in edit([s.url]) { $0.enabled = v } })) }
    }.padding(.horizontal, 18).frame(height: 62).contentShape(Rectangle())
      .onTapGesture { if sel != nil { toggle(s.url) } else { menu(s) } }
      .onLongPressGesture { if sel == nil { sel = [s.url] } }
  }
  private func toggle(_ u: String) { if sel!.remove(u) == nil { sel!.insert(u) } }
  private func menu(_ s: RssSource) {
    Sheet.show {
      VStack(spacing: 0) {
        ListRow(title: s.name, subtitle: s.url, lines: 3)
        Line()
        ListRow(icon: "checklist", title: "多選") { Nav.close { sel = [s.url] } }
        ListRow(icon: "link", title: "複製網址") { Nav.close { UIPasteboard.general.string = s.url; app.show("已複製") } }
        ListRow(icon: "save_outlined", title: "匯出成檔案") { Nav.close { save([s]) } }
        DangerRow(icon: "delete_outline", title: "刪除") { Nav.close { remove([s.url]) } }
      }.padding(.bottom, 8)
    }
  }

  private func edit(_ u: Set<String>, _ f: (inout RssSource) -> Void) {
    set(list.map { x in
      var x = x
      if u.contains(x.url) { f(&x) }
      return x
    })
  }
  private func remove(_ u: Set<String>) {
    if u.isEmpty { return app.show("沒有停用的訂閱源") }
    Dialog.confirm("刪除 \(u.count) 個訂閱源？", "刪除後無法復原（可以重新匯入）。", ok: "刪除", danger: true) {
      set(list.filter { !u.contains($0.url) })
      sel = nil
    }
  }
  private func save(_ l: [RssSource]) {
    if l.isEmpty { return }
    let d = (try? JSONSerialization.data(withJSONObject: l.map(\.raw), options: [.prettyPrinted, .withoutEscapingSlashes])) ?? Data()
    Files.save("訂閱源_\(l.count)個.json", d) { app.show("已匯出 \(l.count) 個訂閱源") }
  }
  private func set(_ l: [RssSource]) {
    list = l
    RssSource.save(l)
    app.poke()
  }
}

struct RssArticles: View {
  @Environment(\.cs) private var cs
  let s: RssSource
  @State private var sorts: [(name: String, url: String)]?
  @State private var error: String?
  @State private var tab = 0
  var body: some View {
    Page(s.name) {
      if let l = sorts {
        if l.count > 1 {
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
              ForEach(l.indices, id: \.self) { i in
                Button { tab = i } label: { Text(l[i].name).fs(14, .bold).fg(tab == i ? cs.accent : cs.soft).padding(.horizontal, 14).frame(height: 46).overlay(alignment: .bottom) { if tab == i { Capsule().fill(cs.accent.color).frame(height: 3).padding(.horizontal, 10) } }.contentShape(Rectangle()) }.buttonStyle(.plain)
              }
            }
          }.overlay(alignment: .bottom) { Line() }
        }
        RssList(s: s, url: l[tab].url).id(tab)
      } else if let error { EmptyHint(icon: "cloud_off", title: "載入失敗", message: error) } else { Busy() }
    }.task { if sorts == nil { do { sorts = try await RssEngine(s: s).sorts() } catch { self.error = error.localizedDescription } } }
  }
}

private struct RssList: View {
  @Environment(\.cs) private var cs
  let s: RssSource, url: String
  @State private var items: [RssArticle] = []
  @State private var next: String?
  @State private var page = 1
  @State private var busy = false
  @State private var end = false
  @State private var error: String?
  @State private var opening = false

  var body: some View {
    Group {
      if items.isEmpty {
        if busy || (!end && error == nil) { Busy() } else { EmptyHint(icon: error == nil ? "inbox_outlined" : "cloud_off", title: error == nil ? "沒有文章" : "載入失敗", message: error) { Button(tr("重試")) { Task { await load(true) } }.buttonStyle(FilledStyle(kind: .text)) } }
      } else {
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(items) { a in
              Button { open(a) } label: { row(a) }.buttonStyle(Press())
              Line(indent: 16)
            }
            Group { if busy { Spinner(size: 24, width: 2.5) } else { Text(error ?? (end ? tr("沒有更多了") : "")).fs(12).fg(cs.soft) } }.padding(16).onAppear { Task { await load() } }
          }.padding(.bottom, 32)
        }.refreshable { await load(true) }
      }
    }.overlay { if opening { Spinner() } }.task { if items.isEmpty { await load() } }
  }
  private func row(_ a: RssArticle) -> some View {
    HStack(alignment: .top, spacing: 12) {
      VStack(alignment: .leading, spacing: 4) {
        Text(a.title).fs(16, .semibold).lineLimit(2).lineSpacing(3)
        if !a.text.isEmpty { Text(a.text).fs(13).fg(cs.soft).lineLimit(2).lineSpacing(3) }
        if !a.date.isEmpty { Text(a.date).fs(11).fg(cs.soft) }
      }.multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
      if a.image.hasPrefix("http") { AsyncImage(url: URL(string: a.image)) { $0.resizable().scaledToFill() } placeholder: { Color.clear }.frame(width: 96, height: 72).clipShape(RoundedRectangle(cornerRadius: 8)) }
    }.padding(.horizontal, 16).padding(.vertical, 12).contentShape(Rectangle())
  }
  private func load(_ fresh: Bool = false) async {
    if busy || (end && !fresh) { return }
    busy = true
    error = nil
    defer { busy = false }
    let p = fresh ? 1 : page
    do {
      let (l, n) = try await RssEngine(s: s).articles(fresh ? url : next ?? url, page: p)
      var seen = Set(fresh ? [] : items.map(\.id))
      let new = l.filter { seen.insert($0.id).inserted }
      items = fresh ? new : items + new
      page = p + 1
      next = n
      end = n == nil || new.isEmpty
    } catch { self.error = error.localizedDescription }
  }
  private func open(_ a: RssArticle) {
    func show(_ h: String?) {
      let r = BrowserRequest(url: a.link, title: a.title, html: h, done: nil)
      Overlay.present(BrowserView(request: r))
    }
    if s.str("ruleContent").trimmed.isEmpty {
      if !a.link.isEmpty { show(nil) }
      return
    }
    opening = true
    Task {
      defer { opening = false }
      do {
        let h = try await RssEngine(s: s).content(a), t = a.title.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        show("<html><head><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><style>:root{color-scheme:light dark}body{font:17px/1.7 -apple-system,sans-serif;padding:16px;margin:0;word-break:break-word}img,video{max-width:100%;height:auto}h1{font-size:22px;line-height:1.4}</style></head><body><h1>\(t)</h1>\(h)</body></html>")
      } catch { Overlay.toast(tr("載入失敗：") + error.localizedDescription) }
    }
  }
}
