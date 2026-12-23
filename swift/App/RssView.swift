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
  @State private var list = RssSource.all
  var body: some View {
    let l = list.filter(\.enabled)
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        Text(tr("訂閱")).serif(30).tracking(1).padding(.leading, 16)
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
  var body: some View {
    Page("管理訂閱源") {
      if list.isEmpty { EmptyHint(icon: "rss_feed", title: "還沒有訂閱源") } else {
        ListPage {
          GroupCard {
            ForEach(list) { s in
              SwipeDelete(delete: { set(list.filter { $0.url != s.url }) }) {
                HStack(spacing: 14) {
                  RssIcon(s: s, size: 36)
                  VStack(alignment: .leading, spacing: 3) {
                    Text(s.name).fs(16, .semibold).lineLimit(1)
                    Text([s.group, s.url].filter { !$0.isEmpty }.joined(separator: "・")).fs(12).fg(cs.soft).lineLimit(1)
                  }.frame(maxWidth: .infinity, alignment: .leading)
                  YDSwitch(on: Binding(get: { s.enabled }, set: { v in set(list.map { x in
                    var x = x
                    if x.url == s.url { x.enabled = v }
                    return x
                  }) }))
                }.padding(.horizontal, 18).frame(height: 62)
              }
            }
          }.padding(.top, 8)
        }
      }
    }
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
