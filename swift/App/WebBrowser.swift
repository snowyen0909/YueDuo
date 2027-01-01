import Combine
import SwiftUI
import UIKit
import WebKit

let desktopUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
var browserIncognito: Bool { Prefs.shared.bool("browserIncognito") }
var browserDesktop: Bool { Prefs.shared.bool("browserDesktop") }

/// 用網域第一個字做的圖示，不另外連網抓
struct Favicon: View {
  let url: String
  var size: CGFloat = 32
  var body: some View {
    let h = WebData.host(url).removing("^(www|m|wap)\\."), k = h.utf8.reduce(5381) { ($0 &* 33 &+ Int($1)) & 0xFFFFFF }
    Text(h.prefix(1).uppercased().isEmpty ? "?" : h.prefix(1).uppercased()).fs(size * 0.45, .heavy).fg(.white).frame(width: size, height: size)
      .background(RGB.hsl(Double(k % 360), 0.45, 0.55).color, in: RoundedRectangle(cornerRadius: size * 0.28))
  }
}

// MARK: - 首頁

/// 導覽列的「瀏覽」分頁
struct BrowserTab: View {
  @Environment(\.cs) private var cs
  var body: some View { BrowserHome(search: true) { u in Nav.push { WebBrowserView(url: u) } }.background(cs.bg.color.ignoresSafeArea()) }
}

struct BrowserHome: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  let search: Bool
  let open: (String) -> Void
  @State private var q = ""
  @State private var links = WebData.list(.shortcuts)

  var body: some View {
    let hide = browserIncognito, e = WebData.engine
    ListPage(bottom: 120) {
      HStack(spacing: 10) {
        if search {
          TabBack().padding(.leading, -16)
          Text(tr("瀏覽")).serif(30).tracking(1)
        }
        Spacer()
        square(hide ? "visibility_off" : "visibility_off_outlined", hide ? "關閉無痕模式" : "無痕模式", hide) {
          Prefs.shared.set("browserIncognito", !hide)
          app.show(hide ? "已關閉無痕模式" : "無痕模式：不留紀錄")
        }
        square("history", "歷史紀錄") { Nav.push { WebLinksView(kind: .history, open: open) } }
        square("bookmark_border", "收藏") { Nav.push { WebLinksView(kind: .bookmarks, open: open) } }
      }.padding(EdgeInsets(top: search ? 16 : 12, leading: 22, bottom: 14, trailing: 16))
      HStack(spacing: 10) {
        Icon(hide ? "visibility_off_outlined" : "search").fg(cs.soft)
        TextField(tr(hide ? "無痕搜尋或輸入網址" : "搜尋或輸入網址"), text: $q).fs(16).keyboardType(.webSearch).submitLabel(.go).autocorrectionDisabled().textInputAutocapitalization(.never).onSubmit {
          let u = WebData.resolve(q)
          q = ""
          if !u.isEmpty { open(u) }
        }
        Menu { ForEach(WebData.engines, id: \.key) { x in Button(x.name) { Prefs.shared.set("searchEngine", x.key) } } } label: {
          HStack(spacing: 2) {
            Text(e.name).fs(12.5, .semibold)
            Icon("expand_more", 16)
          }.fg(cs.ink).padding(.horizontal, 10).frame(height: 32).background(cs.card.color, in: RoundedRectangle(cornerRadius: 12))
        }
      }.padding(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 8)).frame(height: 56).background(cs.deep.color, in: RoundedRectangle(cornerRadius: 18)).padding(.horizontal, 16)
      SectionTitle("導航")
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 78), spacing: 0)], spacing: 0) {
        ForEach(links) { l in
          Button { open(l.url) } label: { tile(l.title) { Favicon(url: l.url, size: 46) } }.buttonStyle(.plain).simultaneousGesture(LongPressGesture().onEnded { _ in menu(l) })
        }
        Button { add() } label: { tile("新增") { Icon("add").fg(cs.soft).frame(width: 46, height: 46).overlay { RoundedRectangle(cornerRadius: 13).stroke(cs.line.color, lineWidth: 1.4) } } }.buttonStyle(.plain)
      }.padding(.horizontal, 12)
    }.onAppear { reload() }.onReceive(app.objectWillChange) { _ in DispatchQueue.main.async { reload() } }
  }
  private func reload() {
    let l = WebData.list(.shortcuts)
    if l != links { links = l }
  }
  private func square(_ i: String, _ t: String, _ on: Bool = false, _ f: @escaping () -> Void) -> some View {
    Button(action: f) { Icon(i, 23).fg(on ? .white : cs.ink).frame(width: 46, height: 46).background((on ? cs.accent : cs.card).color, in: RoundedRectangle(cornerRadius: 14)).overlay { RoundedRectangle(cornerRadius: 14).stroke((on ? cs.accent : cs.line).color) } }.buttonStyle(.plain).accessibilityLabel(tr(t))
  }
  private func tile<V: View>(_ t: String, @ViewBuilder _ i: () -> V) -> some View {
    VStack(spacing: 6) {
      i()
      Text(tr(t)).fs(12).lineLimit(1)
    }.padding(.vertical, 10).frame(maxWidth: .infinity).contentShape(Rectangle())
  }
  private func set(_ f: (inout [WebData.Link]) -> Void) {
    var l = WebData.list(.shortcuts)
    f(&l)
    WebData.set(.shortcuts, l)
    links = l
  }
  private func menu(_ l: WebData.Link) {
    guard let i = links.firstIndex(of: l) else { return }
    let n = links.count
    func move(_ to: Int) { Nav.close { set { $0.insert($0.remove(at: i), at: to) } } }
    Sheet.show {
      VStack(spacing: 0) {
        HStack(spacing: 14) {
          Favicon(url: l.url)
          VStack(alignment: .leading) {
            Text(l.title).fs(16, .semibold).lineLimit(1)
            Text(l.url).fs(12).fg(cs.soft).lineLimit(1)
          }
          Spacer()
        }.padding(.horizontal, 18).padding(.bottom, 10)
        Line()
        if i > 0 {
          ListRow(icon: "first_page", title: "移到最前面") { move(0) }
          ListRow(icon: "chevron_left", title: "往前移") { move(i - 1) }
        }
        if i < n - 1 {
          ListRow(icon: "chevron_right", title: "往後移") { move(i + 1) }
          ListRow(icon: "last_page", title: "移到最後面") { move(n - 1) }
        }
        ListRow(icon: "edit_outlined", title: "改名稱") { Nav.close { Dialog.prompt("改名稱", l.title) { t in set { $0[i].title = t } } } }
        DangerRow(icon: "delete_outline", title: "刪除") { Nav.close { set { $0.remove(at: i) } } }
      }.padding(.bottom, 8)
    }
  }
  private func add() {
    final class Box: ObservableObject {
      @Published var n = ""
      @Published var u = ""
    }
    struct V: View {
      @ObservedObject var b: Box
      var body: some View {
        VStack(spacing: 10) {
          Labeled("名稱") { TextField("", text: $b.n) }
          Labeled("網址") { TextField("https://", text: $b.u).keyboardType(.URL).autocorrectionDisabled().textInputAutocapitalization(.never) }
        }
      }
    }
    let b = Box()
    Dialog.show("新增導航", actions: [.init(title: "取消"), .init(title: "新增", filled: true, enabled: { !b.u.trimmed.isEmpty }) {
      let u = WebData.resolve(b.u)
      WebData.addShortcut(filled(b.n) ?? WebData.host(u), u)
      reload()
    }]) { V(b: b) }
  }
}

struct WebLinksView: View {
  @Environment(\.cs) private var cs
  let kind: WebData.List
  let open: (String) -> Void
  @State private var l: [WebData.Link] = []
  var body: some View {
    let his = kind == .history
    Page(his ? "歷史紀錄" : "收藏", actions: {
      if his, !l.isEmpty { Button(tr("清除")) { Dialog.confirm("清除所有瀏覽紀錄？", ok: "清除") { set([]) } }.buttonStyle(FilledStyle(kind: .text)) }
    }) {
      if l.isEmpty { EmptyHint(icon: his ? "history" : "bookmark_border", title: his ? "沒有紀錄" : "還沒有收藏") } else {
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(l) { x in
              HStack(spacing: 14) {
                Favicon(url: x.url)
                VStack(alignment: .leading, spacing: 2) {
                  Text(x.title.isEmpty ? x.url : x.title).fs(14.5, .medium).lineLimit(1)
                  Text(WebData.host(x.url)).fs(12).fg(cs.soft).lineLimit(1)
                }.frame(maxWidth: .infinity, alignment: .leading)
                IconButton("close", "刪除", size: 18, color: cs.soft) { set(l.filter { $0 != x }) }
              }.padding(.leading, 18).frame(height: 58).contentShape(Rectangle()).onTapGesture {
                Nav.pop()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { open(x.url) }
              }
              Line(indent: 64)
            }
          }.background(cs.card.color, in: RoundedRectangle(cornerRadius: 20)).padding(EdgeInsets(top: 8, leading: 16, bottom: 40, trailing: 16))
        }
      }
    }.onAppear { l = WebData.list(kind) }
  }
  private func set(_ n: [WebData.Link]) {
    WebData.set(kind, n)
    l = n
  }
}

// MARK: - 瀏覽器

/// 網頁裡的 confirm／alert
@MainActor
func webAlert(_ m: String, cancel: Bool, _ f: @escaping (Bool) -> Void) {
  let a = UIAlertController(title: nil, message: m, preferredStyle: .alert)
  a.addAction(UIAlertAction(title: tr("好"), style: .default) { _ in f(true) })
  if cancel { a.addAction(UIAlertAction(title: tr("取消"), style: .cancel) { _ in f(false) }) }
  guard let t = Overlay.top else { return f(false) }
  t.present(a, animated: true)
}

@MainActor
final class WebTab: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler, WKDownloadDelegate {
  @Published private(set) var web: WKWebView
  @Published private(set) var url = ""
  @Published private(set) var title = ""
  @Published private(set) var progress = 1.0
  @Published private(set) var back = false
  @Published private(set) var forward = false
  @Published var blocking = false
  @Published var busy = false
  /// 這一頁正在播的影片
  @Published private(set) var video: WebVideo.Hit?
  var onPick: (String, String) -> Void = { _, _ in }
  private var hidden = false
  private var watch: [AnyCancellable] = []

  private final class Weak: NSObject, WKScriptMessageHandler {
    weak var to: WebTab?
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { to?.userContentController(c, didReceive: m) }
  }
  #if DEBUG
    static weak var last: WebTab?
  #endif
  override init() {
    web = WKWebView()
    super.init()
    #if DEBUG
      Self.last = self
    #endif
    build()
    AdBlocker.shared.prepare()
    // 規則準備好時換上；已經開著的網頁下次載入才生效
    ads = AdBlocker.shared.$version.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
      if let self { AdBlocker.shared.apply(self.web.configuration.userContentController, self.url) }
    }
  }
  private var ads: AnyCancellable?
  private func build() {
    hidden = browserIncognito
    let c = WKWebViewConfiguration(), w = Weak()
    w.to = self
    if hidden { c.websiteDataStore = .nonPersistent() }
    c.allowsInlineMediaPlayback = true
    c.userContentController.add(w, name: "yd")
    c.userContentController.addUserScript(WKUserScript(source: WebVideo.script, injectionTime: .atDocumentStart, forMainFrameOnly: false))
    let v = WKWebView(frame: .zero, configuration: c)
    v.navigationDelegate = self
    v.uiDelegate = self
    v.allowsBackForwardNavigationGestures = true
    v.customUserAgent = browserDesktop ? desktopUA : HTTP.userAgent
    web = v
    watch = []
    v.publisher(for: \.estimatedProgress).sink { [weak self, weak v] p in self?.progress = v?.isLoading == true ? p : 1 }.store(in: &watch)
    v.publisher(for: \.isLoading).sink { [weak self] on in if !on { self?.progress = 1 } }.store(in: &watch)
    v.publisher(for: \.title).sink { [weak self] t in self?.title = t ?? "" }.store(in: &watch)
    v.publisher(for: \.url).sink { [weak self] u in if let u, u.scheme?.hasPrefix("http") == true { self?.url = u.absoluteString } }.store(in: &watch)
    v.publisher(for: \.canGoBack).sink { [weak self] b in self?.back = b }.store(in: &watch)
    v.publisher(for: \.canGoForward).sink { [weak self] b in self?.forward = b }.store(in: &watch)
  }

  private var files: [ObjectIdentifier: URL] = [:]

  func open(_ s: String) {
    let u = WebData.resolve(s)
    guard !u.isEmpty, let x = URL(string: URLText.encodeFull(u)) else { return }
    if hidden != browserIncognito { build() }
    url = u
    web.load(URLRequest(url: x))
  }
  func home() {
    if blocking { block(false) }
    web.stopLoading()
    url = ""
    title = ""
  }
  func toggleDesktop() {
    Prefs.shared.set("browserDesktop", !browserDesktop)
    web.customUserAgent = browserDesktop ? desktopUA : HTTP.userAgent
    web.reload()
  }
  func stopVideo() {
    web.pauseAllMediaPlayback()
    js("window.__ydvStop&&window.__ydvStop()")
  }
  func js(_ s: String) { web.evaluateJavaScript(s + ";0") }
  func html() async -> String { (try? await web.evaluateJavaScript("document.documentElement.outerHTML") as? String) ?? "" }

  // MARK: 遮蔽

  func applyBlocks() {
    let l = WebData.blocks(url)
    if l.isEmpty { return }
    js("(function(){var s=document.getElementById('__ydHide');if(!s){s=document.createElement('style');s.id='__ydHide';(document.head||document.documentElement).appendChild(s);}s.textContent=\(JSON.literal(l.joined(separator: ",\n") + "{display:none!important}"));})()")
  }
  func block(_ on: Bool) {
    blocking = on
    js(on ? Self.pick : "window.__ydStop&&window.__ydStop()")
  }
  private static let pick = """
    (function(){if(window.__ydOn)return;window.__ydOn=true;var cur=null;
    function sel(e){if(e.id&&!/^\\d/.test(e.id))return '#'+CSS.escape(e.id);var s=e.tagName.toLowerCase();
    var c=Array.prototype.filter.call(e.classList,function(x){return !/^\\d/.test(x);}).slice(0,2);
    if(c.length)s+='.'+c.map(function(x){return CSS.escape(x);}).join('.');var p=e.parentElement;
    if(document.querySelectorAll(s).length>3&&p&&p!==document.body&&p!==document.documentElement)return sel(p)+' > '+s;return s;}
    function off(){if(cur){cur.style.outline=cur.__o||'';cur.style.backgroundColor=cur.__b||'';}}
    function mark(e){off();cur=e;e.__o=e.style.outline;e.__b=e.style.backgroundColor;e.style.outline='3px solid rgba(230,40,40,.9)';e.style.backgroundColor='rgba(230,40,40,.15)';
    window.webkit.messageHandlers.yd.postMessage([sel(e),(e.innerText||'').replace(/\\s+/g,' ').slice(0,80)]);}
    window.__ydClick=function(ev){ev.preventDefault();ev.stopPropagation();mark(ev.target);};
    window.__ydParent=function(){if(cur&&cur.parentElement&&cur.parentElement!==document.body)mark(cur.parentElement);};
    window.__ydClear=function(){off();cur=null;};
    window.__ydStop=function(){document.removeEventListener('click',window.__ydClick,true);window.__ydClear();window.__ydOn=false;};
    document.addEventListener('click',window.__ydClick,true);})()
    """
  func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
    if let d = m.body as? [String: Any], d["ydv"] != nil {
      let heard = (d["h"] as? [Any] ?? []).map { JSON.text($0) }
      if let u = WebVideo.pick(JSON.text(d["u"]), heard) { video = WebVideo.Hit(url: u, frame: JSON.text(d["f"])) }
      return
    }
    if let l = m.body as? [String], l.count == 2, blocking { onPick(l[0], l[1]) }
  }

  // MARK: 網頁

  /// 用網頁樣式縮放，文字會重新排。WKWebView 的 pageZoom 遇到手機版網頁會再縮回去，等於沒放大
  func applyZoom() {
    let z = WebData.zoom(web.url?.absoluteString ?? url)
    js("(function(){var e=document.documentElement;if(!e)return;if(\(z)===100){if(e.__ydZoom){e.style.zoom='';e.__ydZoom=0;}}else{e.style.zoom='\(Double(z) / 100)';e.__ydZoom=1;}})()")
  }
  func webView(_ w: WKWebView, didCommit n: WKNavigation!) {
    video = nil
    applyZoom()
  }
  /// 影片網址、網頁和瀏覽器身分，用播放器開要一樣的
  func headers(for u: String) async -> [String: String] {
    var h = ["User-Agent": web.customUserAgent ?? HTTP.userAgent]
    let host = URL(string: u)?.host ?? ""
    let l = await web.configuration.websiteDataStore.httpCookieStore.allCookies().filter { c in
      let d = c.domain.hasPrefix(".") ? String(c.domain.dropFirst()) : c.domain
      return host == d || host.hasSuffix("." + d)
    }
    if !l.isEmpty { h["Cookie"] = l.map { "\($0.name)=\($0.value)" }.joined(separator: "; ") }
    return h
  }
  func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
    applyBlocks()
    applyZoom()
    if blocking { js(Self.pick) }
    if hidden { return }
    WebData.visit(title, url)
    Task { await WebCookies.save(w, []) }
  }
  func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, preferences p: WKWebpagePreferences, decisionHandler d: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
    p.preferredContentMode = browserDesktop ? .desktop : .mobile
    if let u = a.request.url, DeepLink.handles(u) {
      d(.cancel, p)
      return DeepLink.open(u)
    }
    if a.targetFrame?.isMainFrame ?? true, let u = a.request.url { AdBlocker.shared.apply(w.configuration.userContentController, u.absoluteString) }
    if a.shouldPerformDownload { return d(.download, p) }
    d(["http", "https", "about", "blob", "data"].contains(a.request.url?.scheme?.lowercased() ?? "") ? .allow : .cancel, p)
  }

  // MARK: 下載：書直接匯入書架，其他檔案讓使用者選地方存

  func webView(_ w: WKWebView, decidePolicyFor r: WKNavigationResponse, decisionHandler d: @escaping (WKNavigationResponsePolicy) -> Void) {
    let file = (r.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased().contains("attachment") == true
    d(r.isForMainFrame && (file || !r.canShowMIMEType) ? .download : .allow)
  }
  func webView(_ w: WKWebView, navigationAction a: WKNavigationAction, didBecome x: WKDownload) { x.delegate = self }
  func webView(_ w: WKWebView, navigationResponse r: WKNavigationResponse, didBecome x: WKDownload) { x.delegate = self }
  func download(_ x: WKDownload, decideDestinationUsing r: URLResponse, suggestedFilename n: String, completionHandler c: @escaping (URL?) -> Void) {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    let u = d.appendingPathComponent(LocalBook.fileName(n))
    files[ObjectIdentifier(x)] = u
    AppState.shared.show("開始下載「\(u.lastPathComponent)」")
    c(u)
  }
  func downloadDidFinish(_ x: WKDownload) {
    guard let u = files.removeValue(forKey: ObjectIdentifier(x)) else { return }
    if ["txt", "epub", "pdf"].contains(u.pathExtension.lowercased()) {
      Task {
        await AppState.shared.importBooks([u])
        try? FileManager.default.removeItem(at: u.deletingLastPathComponent())
      }
    } else { Files.save(file: u) }
  }
  func download(_ x: WKDownload, didFailWithError e: Error, resumeData: Data?) {
    files[ObjectIdentifier(x)] = nil
    AppState.shared.show("下載失敗：\(e.localizedDescription)")
  }

  func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures f: WKWindowFeatures) -> WKWebView? {
    if a.targetFrame == nil { w.load(a.request) }
    return nil
  }
  func webView(_ w: WKWebView, runJavaScriptAlertPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo, completionHandler c: @escaping () -> Void) { webAlert(m, cancel: false) { _ in c() } }
  func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo, completionHandler c: @escaping (Bool) -> Void) { webAlert(m, cancel: true, c) }
}

/// 閱讀瀏覽器：任何小說、漫畫網站都能用閱讀模式讀、加入書架、下載整本；影片用播放器開
struct WebBrowserView: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  @StateObject private var tab = WebTab()
  @FocusState private var typing: Bool
  @State private var addr = ""
  let url: String

  private var shown: String { WebData.host(tab.url).removing("^www\\.") }

  var body: some View {
    let home = tab.url.isEmpty
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        IconButton("close", "關閉") { Nav.pop() }
        HStack(spacing: 8) {
          Icon(browserIncognito ? "visibility_off_outlined" : tab.url.hasPrefix("https") ? "lock_outline" : "search", 18).fg(cs.soft)
          TextField(tr("搜尋或輸入網址"), text: $addr).fs(14.5).focused($typing).keyboardType(.webSearch).submitLabel(.go).autocorrectionDisabled().textInputAutocapitalization(.never)
            .multilineTextAlignment(typing || home ? .leading : .center).onSubmit { tab.open(addr) }
        }.padding(.horizontal, 14).frame(height: 42).background(cs.deep.color, in: Capsule())
        if !home { IconButton(tab.progress < 1 ? "close" : "refresh", tab.progress < 1 ? "停止" : "重新整理") { if tab.progress < 1 { tab.web.stopLoading() } else { tab.web.reload() } } } else { Color.clear.frame(width: 8) }
      }.padding(EdgeInsets(top: 6, leading: 4, bottom: 6, trailing: 4)).frame(height: 54)
      if tab.progress < 1, !home { ThinProgress(value: tab.progress, height: 2) }
      if tab.blocking {
        HStack(spacing: 12) {
          Icon("block", 20)
          Text(tr("遮蔽模式：點網頁上的廣告區塊")).fs(13.5)
          Spacer()
          Button(tr("完成")) { tab.block(false) }.buttonStyle(FilledStyle(kind: .text, height: 36))
        }.fg(cs.error).padding(.horizontal, 16).frame(height: 44).background(cs.error.alpha(0.12).color)
      }
      ZStack {
        WebContainer(web: tab.web).id(ObjectIdentifier(tab.web)).opacity(home ? 0 : 1)
        if home { BrowserHome(search: false) { tab.open($0) }.background(cs.bg.color) }
        if tab.busy {
          Color.black.opacity(0.26)
          Spinner()
        }
      }.overlay(alignment: .bottomTrailing) {
        if !home, let v = tab.video {
          Button { play(v) } label: {
            IconLabel("play_circle_outline", "用播放器開").fs(14, .bold).fg(cs.bg).padding(.horizontal, 16).frame(height: 44).background(cs.ink.color, in: Capsule())
          }.buttonStyle(.plain).padding(14)
        }
      }
      bar(home)
    }
    .background(cs.bg.color.ignoresSafeArea())
    .onAppear {
      if tab.url.isEmpty, !url.isEmpty { tab.open(url) }
      tab.onPick = { s, t in picked(s, t) }
    }
    .onChange(of: tab.url) { _ in if !typing { addr = shown } }
    #if DEBUG
      .onReceive(NotificationCenter.default.publisher(for: Smoke.menu)) { n in if n.object as? Int == 7 { menu(false) } }
    #endif
    .onChange(of: typing) { on in addr = on ? tab.url : shown }
  }

  private func bar(_ home: Bool) -> some View {
    let on = !home && !tab.busy
    return VStack(spacing: 0) {
      Line()
      HStack {
        IconButton("arrow_back_ios_new", "上一頁", size: 20) { tab.web.goBack() }.disabled(home || !tab.back).frame(maxWidth: .infinity)
        IconButton("arrow_forward_ios", "下一頁", size: 20) { tab.web.goForward() }.disabled(home || !tab.forward).frame(maxWidth: .infinity)
        Button { read() } label: {
          HStack(spacing: 6) {
            Icon("chrome_reader_mode_outlined", 18)
            Text(tr("閱讀模式")).fs(14, .semibold).lineLimit(1).fixedSize()
          }.fg(on ? .white : cs.soft).padding(.horizontal, 16).frame(height: 38).background((on ? cs.accent : cs.deep).color, in: Capsule())
        }.buttonStyle(.plain).disabled(!on)
        IconButton("library_add_outlined", "加入書架") { Task { await shelf() } }.disabled(!on).frame(maxWidth: .infinity)
        IconButton("more_horiz", "更多") { menu(home) }.frame(maxWidth: .infinity)
      }.frame(height: 54)
    }
  }

  private func play(_ v: WebVideo.Hit) {
    tab.stopVideo()
    Task {
      let (b, l) = WebVideo.book(v, page: tab.url, title: tab.title.trimmed, headers: await tab.headers(for: v.url))
      var t = ReaderTarget(book: b)
      t.localToc = l
      YueduoSwift.read(t)
    }
  }

  // MARK: 閱讀、書架、下載

  private func make() async -> (Book, [BookChapter], Int)? {
    if tab.busy || tab.url.isEmpty { return nil }
    tab.busy = true
    defer { tab.busy = false }
    let u = tab.url, h = await tab.html()
    do {
      var (b, l, i) = try await Task.detached(priority: .userInitiated) { try await WebReader.book(u, h) }.value
      app.alignWebBook(b, chapters: l)
      if let old = app.books.first(where: { $0.id == b.id }) {
        let kind = b.type
        b = old
        b.type = kind
        b.totalChapters = l.count
        b.lastChapter = l.last?.title ?? ""
      }
      let c = l[i], n = b
      await Task.detached {
        ChapterStore.saveToc(n, l)
        // 這頁已經載好，直接存起來
        if c.url == u, let t = n.type == 2 ? try? await WebManga.chapter(c, html: h) : try? await WebReader.chapterText(c, html: h) { try? t.write(to: ChapterStore.bookDir(n).appendingPathComponent(c.url.md5 + ".txt"), atomically: true, encoding: .utf8) }
      }.value
      return (b, l, i)
    } catch {
      app.show("這個網頁讀不出來：\(error.localizedDescription)")
      return nil
    }
  }
  private func read() {
    Task {
      guard var (b, l, i) = await make() else { return }
      if b.tocUrl == tab.url { return Nav.push { DetailView(book: b) } }
      b.durChapterIndex = i
      b.durChapterTitle = l[i].title
      b.durChapterPos = 0
      YueduoSwift.read(ReaderTarget(book: b, chosen: true))
    }
  }
  @discardableResult
  private func shelf(quiet: Bool = false) async -> (Book, [BookChapter])? {
    guard var (b, l, i) = await make() else { return nil }
    if app.books.contains(where: { $0.id == b.id }) {
      if !quiet { app.show("《\(b.name)》已經在書架上了") }
      return (b, l)
    }
    b.durChapterIndex = i
    b.durChapterTitle = l[i].title
    b.lastReadTime = Date().timeIntervalSince1970 * 1000
    app.addBook(b)
    if !quiet { app.show(b.tocUrl.isEmpty ? "已加入書架《\(b.name)》（沒有目錄，會沿下一\(b.type == 2 ? "話" : "章")讀）" : "已加入書架《\(b.name)》，共 \(l.count) 章") }
    return (b, l)
  }
  private func download() async {
    guard let (b, l) = await shelf(quiet: true) else { return }
    if b.tocUrl.isEmpty || l.count < 2 { return app.show("這個網站找不到目錄頁，沒辦法下載整本") }
    startDownload(b, l)
    app.show("開始下載《\(b.name)》共 \(l.count) 章，完成時會通知")
  }

  // MARK: 選單

  private func menu(_ home: Bool) {
    let u = tab.url, t = filled(tab.title) ?? WebData.host(u), marked = WebData.marked(u), n = WebData.blocks(u).count, desk = browserDesktop
    Sheet.show {
      VStack(spacing: 0) {
        if !home, AdBlocker.on {
          let off = WebData.allowsAds(u)
          ListRow(icon: off ? "visibility_off_outlined" : "verified_user_outlined", title: off ? "恢復去廣告" : "這個網站不擋廣告") { Nav.close {
            WebData.setAds(u, allowed: !off)
            tab.web.reload()
          } }
        }
        if !home { ZoomRow(tab: tab) }
        if !home {
          ListRow(icon: marked ? "star" : "star_border", title: marked ? "取消收藏" : "收藏這個網頁") { Nav.close {
            WebData.toggleMark(t, u)
            app.show(marked ? "已取消收藏" : "已收藏")
          } }
          ListRow(icon: "add_to_home_screen", title: "加到導航") { Nav.close {
            WebData.addShortcut(t, u)
            app.show("已加到瀏覽器首頁的導航")
          } }
          ListRow(icon: "download_outlined", title: "下載整本書", subtitle: "加入書架並下載所有章節") { Nav.close { Task { await download() } } }
          ListRow(icon: "block", title: tab.blocking ? "結束遮蔽模式" : "點選遮蔽廣告", subtitle: n > 0 ? "這個網站已遮蔽 \(n) 個區塊" : nil) { Nav.close { tab.block(!tab.blocking) } }
          if n > 0 { ListRow(icon: "restore", title: "清除這個網站的遮蔽") { Nav.close {
            WebData.setBlocks(u, [])
            tab.web.reload()
          } } }
          ListRow(icon: desk ? "phone_iphone" : "desktop_windows_outlined", title: desk ? "切換成手機版網頁" : "切換成電腦版網頁") { Nav.close { tab.toggleDesktop() } }
          ListRow(icon: "link", title: "複製網址") { Nav.close {
            UIPasteboard.general.string = u
            app.show("已複製網址")
          } }
        }
        ListRow(icon: "home_outlined", title: "瀏覽器首頁") { Nav.close { tab.home() } }
        ListRow(icon: "tune", title: "瀏覽器設定") { Nav.close { Nav.push { BrowserSettings() } } }
      }.padding(.bottom, 8)
    }
  }
  private func picked(_ s: String, _ t: String) {
    Dialog.show("遮蔽這個區塊？", dismissable: false, actions: [
      .init(title: "選大一點") { tab.js("window.__ydParent&&window.__ydParent()") }, .init(title: "取消") { tab.js("window.__ydClear&&window.__ydClear()") },
      .init(title: "遮蔽", filled: true) {
        WebData.setBlocks(tab.url, WebData.blocks(tab.url).filter { $0 != s } + [s])
        tab.js("window.__ydClear&&window.__ydClear()")
        tab.applyBlocks()
      },
    ]) {
      VStack(alignment: .leading, spacing: 4) {
        Text(t.isEmpty ? tr("（沒有文字的區塊，例如圖片廣告）") : t).fs(14).lineLimit(2)
        Text(s).fs(11).lineLimit(1).opacity(0.6)
      }
    }
  }
}

/// 選單裡的縮放：－ 100% ＋，點數字回到預設
private struct ZoomRow: View {
  @Environment(\.cs) private var cs
  let tab: WebTab
  @State private var n = 100
  var body: some View {
    HStack(spacing: 4) {
      Icon("text_fields").fg(cs.ink).frame(width: 24)
      Text(tr("網頁縮放")).fs(15.5).padding(.leading, 12)
      Spacer()
      IconButton("remove_circle_outline", "縮小") { set(n - 10) }.disabled(n <= 50)
      Button { set(Prefs.shared.int("browserZoom")) } label: { Text("\(n)%").fs(15, .semibold).monospacedDigit().frame(width: 58, height: 40).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel(tr("還原縮放"))
      IconButton("add_circle_outline", "放大") { set(n + 10) }.disabled(n >= 200)
    }.padding(.leading, 20).padding(.trailing, 10).frame(height: 56).onAppear { n = WebData.zoom(tab.url) }
  }
  private func set(_ v: Int) {
    n = min(max(v, 50), 200)
    WebData.setZoom(tab.url, n)
    tab.applyZoom()
  }
}
