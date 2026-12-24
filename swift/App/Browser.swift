import Combine
import SwiftUI
import WebKit

final class BrowserRequest: Identifiable {
  let id = UUID()
  let url: String, title: String, html: String?
  private var done: ((String?) -> Void)?
  var waits: Bool { done != nil }
  var userAgent = HTTP.userAgent
  var readingPage: URL?
  var automatic = false
  /// 真人驗證：過了就自動關
  var challenge = false
  /// 按完成時要讀的 localStorage
  var localKeys: [String] = []
  var local: [String: String] = [:]
  init(url: String, title: String, html: String?, done: ((String?) -> Void)?) {
    self.url = url
    self.title = title
    self.html = html
    self.done = done
  }
  /// 只會回覆一次；沒按完成就關掉算取消
  func finish(_ s: String?) {
    done?(s)
    done = nil
  }
}

extension BrowserRequest {
  /// 在可見的網站閱讀頁帶回本章，關閉視窗即取消。
  @MainActor
  static func readChapter(_ url: URL, title: String, automatic: Bool) async -> String? {
    await withCheckedContinuation { c in
      let r = BrowserRequest(url: url.absoluteString, title: title, html: nil) { c.resume(returning: $0) }
      r.readingPage = url
      r.automatic = automatic
      if !Overlay.present(BrowserView(request: r)) { r.finish(nil) }
    }
  }

  /// 只看可見的閱讀區，不讀 script、表單、登入資訊或隱藏文字。
  static let paragraphs = #"""
    (() => {
      const skip = 'nav,aside,footer,header,form,dialog,button,[role="dialog"],[hidden],[aria-hidden="true"],[class*="comment"],[class*="cookie"],[class*="toolbar"],[class*="loading"]';
      function visible(e) {
        if (!e || e.closest(skip) || !e.getClientRects().length) return false;
        for (let p = e; p; p = p.parentElement) {
          const s = getComputedStyle(p);
          if (s.visibility !== 'visible' || s.opacity === '0' || s.filter !== 'none') return false;
        }
        return true;
      }
      const nodes = document.querySelectorAll('article,main,[class*="reader"],[class*="chapter"],.prose,#content');
      let best = '';
      for (const el of nodes) {
        if (!visible(el) || el.matches('p,span')) continue;
        const rows = [...el.querySelectorAll('p,[class*="paragraph"]')].filter(p =>
          visible(p) && !p.querySelector('p,[class*="paragraph"]') && !p.closest('a'));
        const lines = rows.map(p => p.innerText.trim()).filter(Boolean);
        if (!lines.length && el.matches('article,.prose,.reader-content,.chapter-content,#content,[class*="reader-body"],[class*="reader-text"]')
            && !el.querySelector(skip) && [...el.children].every(visible)) lines.push(el.innerText.trim());
        const t = lines.join('\n');
        if (t.length > best.length) best = t;
      }
      return best;
    })()
    """#

  /// 只自動帶回已顯示且穩定的正文。登入、驗證、付費或試讀頁留給讀者操作。
  static let automaticParagraphs = #"""
    (() => {
      if (!document.body || document.readyState !== 'complete') return '';
      const blockers = 'input[type=password],iframe[src*="captcha"],iframe[src*="challenges."],[class*="paywall"],[class*="captcha"]';
      if ([...document.querySelectorAll(blockers)].some(e => e.getClientRects().length)) return null;
      if (/[请請]先登[入录錄](?![^。\n]{0,8}[评評][论論])|登[入录錄][後后].{0,8}[阅閱讀读查]|登[入录錄][後后].{0,5}看|[试試][读讀]|[付收][费費]章|本章.{0,6}[付收][费費]|本章.{0,6}[购購][买買]|[订訂][阅閱]本章|[购購][买買]本章|解[锁鎖]本章|人[机機][验驗][证證]|真人驗證|安全[验驗][证證]|Just a moment/i.test(document.body.innerText)) return null;
      return \#(paragraphs);
    })()
    """#

  @MainActor
  static func onChapter(_ web: WKWebView, _ expected: URL) -> Bool {
    guard let u = web.url, !web.isLoading else { return false }
    return HTTP.sameOrigin(expected, u) && u.path == expected.path
  }

  /// 網頁本身載完時，站方可能還在載入段落。限時等到兩次結果相同才排版。
  @MainActor
  static func stableChapter(_ web: WKWebView, page: URL, title: String) async -> String? {
    var previous: String?
    for _ in 0..<50 {
      do { try await Task.sleep(nanoseconds: 300_000_000) } catch { return nil }
      guard UIApplication.shared.applicationState == .active else { return nil }
      guard onChapter(web, page) else {
        if web.url != nil, !web.isLoading { return nil }
        previous = nil
        continue
      }
      guard let result = try? await web.evaluateJavaScript(automaticParagraphs),
            let raw = result as? String, !Task.isCancelled, onChapter(web, page) else { return nil }
      if raw.utf8.count >= 100, raw == previous {
        let text = await Task.detached(priority: .userInitiated) { WebReader.displayedChapter(raw, title: title) }.value
        if let text, !Task.isCancelled, onChapter(web, page) { return text }
      }
      previous = raw
    }
    return nil
  }

  /// 網頁登入；回傳 localStorage，取消回傳 nil
  @MainActor
  static func login(_ url: String, _ title: String, _ keys: [String]) async -> [String: String]? {
    var req: BrowserRequest?
    let r = await withCheckedContinuation { c in
      let r = BrowserRequest(url: url, title: title, html: nil) { c.resume(returning: $0) }
      r.localKeys = keys
      req = r
      if !Overlay.present(BrowserView(request: r)) { r.finish(nil) }
    }
    return r == nil ? nil : req?.local ?? [:]
  }
}

/// 同一個網站同時只開一個驗證頁，其他請求等它的結果
@MainActor
enum ChallengeGate {
  private static var open: [String: Task<Bool, Never>] = [:]
  static func solve(_ url: String, _ ua: String) async -> Bool {
    let k = CookieStore.domain(url)
    if let t = open[k] { return await t.value }
    let t = Task { @MainActor () -> Bool in
      await withCheckedContinuation { c in
        let r = BrowserRequest(url: url, title: "請完成網站的驗證", html: nil) { c.resume(returning: $0 != nil) }
        r.userAgent = ua
        r.challenge = true
        if !Overlay.present(BrowserView(request: r)) { r.finish(nil) }
      }
    }
    open[k] = t
    defer { open[k] = nil }
    return await t.value
  }
}

@MainActor
enum WebCookies {
  static func save(_ web: WKWebView, _ urls: [String]) async {
    let all = await web.configuration.websiteDataStore.httpCookieStore.allCookies()
    for u in Set(urls + [web.url?.absoluteString ?? ""]) where u.hasPrefix("http") {
      let d = CookieStore.domain(u)
      let c = all.filter { CookieStore.domain($0.domain.hasPrefix(".") ? String($0.domain.dropFirst()) : $0.domain) == d }
      if !c.isEmpty { CookieStore.shared.set(u, c.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")) }
    }
  }
}

struct BrowserView: View {
  let request: BrowserRequest
  @Environment(\.dismiss) private var dismiss
  @StateObject private var holder = WebHolder()
  @State private var checkingChapter = false

  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs

  var body: some View {
    let desk = browserDesktop
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        IconButton("close", "關閉") { dismiss() }
        VStack(alignment: .leading, spacing: 1) {
          Text(request.title.isEmpty ? (holder.title.isEmpty ? tr("瀏覽器") : holder.title) : tr(request.title)).fs(16, .bold).lineLimit(1)
          if !holder.host.isEmpty { Text(holder.host).fs(11).fg(cs.soft).lineLimit(1) }
        }.frame(maxWidth: .infinity, alignment: .leading)
        if !request.challenge { IconButton(desk ? "desktop_windows_outlined" : "phone_iphone", desk ? "切換成手機版" : "切換成電腦版") {
          Prefs.shared.set("browserDesktop", !desk)
          holder.web.customUserAgent = desk ? request.userAgent : desktopUA
          holder.web.reload()
          app.show(desk ? "已切換成手機版網頁" : "已切換成電腦版網頁")
        } }
        IconButton("refresh", "重新整理") { holder.web.reload() }
        if request.waits, !request.challenge { Button { Task { await done() } } label: { IconLabel("check", request.readingPage == nil ? "完成" : "帶回正文") }.buttonStyle(FilledStyle(height: 38)).padding(.trailing, 6) }
      }.padding(.horizontal, 4).frame(height: 54)
      if holder.progress < 1 { ThinProgress(value: holder.progress, height: 2) } else { Line() }
      if request.readingPage != nil {
        Text(tr(checkingChapter ? "正文載入後會自動帶回，關閉可取消。" : "如需登入，請在網站登入。看到本章後可帶回正文。"))
          .fs(12).fg(cs.soft).padding(.vertical, 8).padding(.horizontal, 12)
      }
      if request.challenge {
        HStack(spacing: 10) {
          Icon("verified_user_outlined", 18)
          Text(tr("完成網站的真人驗證後會自動關閉")).fs(13)
          Spacer()
        }.padding(.horizontal, 16).padding(.vertical, 10).background(cs.tint.color)
      }
      WebContainer(web: holder.web).ignoresSafeArea(edges: .bottom)
    }
    .background(cs.bg.color.ignoresSafeArea())
    .onAppear { Task {
      if request.html == nil { await WebCookies.load(holder.web, request.url) }
      holder.open(request)
    } }
    .onDisappear { request.finish(nil) }
    .task {
      if request.automatic, let page = request.readingPage {
        checkingChapter = true
        let text = await BrowserRequest.stableChapter(holder.web, page: page, title: request.title)
        checkingChapter = false
        if let text, request.waits, !Task.isCancelled, UIApplication.shared.applicationState == .active {
          request.finish(text)
          dismiss()
        }
      }
      while request.challenge, !Task.isCancelled {
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        if (try? await holder.web.evaluateJavaScript(Self.check)) as? String == "10" { return await done() }
      }
    }
  }

  private func done() async {
    if let expected = request.readingPage {
      let web = holder.web
      guard request.waits, BrowserRequest.onChapter(web, expected) else { return app.show("請等本章載入完成，或回到原本的章節") }
      guard let raw = try? await web.evaluateJavaScript(BrowserRequest.paragraphs) as? String,
            request.waits, BrowserRequest.onChapter(web, expected), let text = WebReader.displayedChapter(raw, title: request.title) else {
        return app.show("還沒讀到本章正文，可留在網頁閱讀")
      }
      request.finish(text)
      dismiss()
      return
    }
    await WebCookies.save(holder.web, [request.url])
    for k in request.localKeys {
      if let v = try? await holder.web.evaluateJavaScript("localStorage.getItem(\(JSON.literal(k)))") as? String { request.local[k] = v }
    }
    let h = try? await holder.web.evaluateJavaScript("document.documentElement.outerHTML")
    request.finish(h as? String ?? "")
    dismiss()
  }

  /// 第一位：載入完成；第二位：還是驗證頁
  private static let check = """
    (function(){var t=document.title||'';
    var c=location.protocol=='about:'||!!document.querySelector('#challenge-error-title,#challenge-error-text,#challenge-stage,#challenge-running,#cf-challenge-running,form#challenge-form,#turnstile-wrapper')
    ||/Just a moment|Attention Required|請稍候|请稍候|DDoS-Guard|Checking your browser/i.test(t);
    return (document.readyState=='complete'?'1':'0')+(c?'1':'0');})()
    """
}

@MainActor
final class WebHolder: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
  let web = WKWebView()
  @Published var loading = false
  @Published var progress = 0.0
  @Published var title = ""
  @Published var host = ""
  private var opened = false
  private var watch: [AnyCancellable] = []

  func open(_ r: BrowserRequest) {
    if opened { return }
    opened = true
    web.navigationDelegate = self
    web.uiDelegate = self
    web.customUserAgent = browserDesktop && r.userAgent == HTTP.userAgent && !r.challenge ? desktopUA : r.userAgent
    web.publisher(for: \.estimatedProgress).sink { [weak self] p in self?.progress = p }.store(in: &watch)
    web.publisher(for: \.title).sink { [weak self] t in self?.title = t ?? "" }.store(in: &watch)
    web.publisher(for: \.url).sink { [weak self] u in self?.host = u?.host ?? "" }.store(in: &watch)
    if let h = r.html {
      web.loadHTMLString(h, baseURL: r.url.hasPrefix("http") ? URL(string: URLText.encodeFull(r.url)) : nil)
    } else if let u = URL(string: URLText.encodeFull(r.url)) {
      web.load(URLRequest(url: u))
    }
  }

  func webView(_ w: WKWebView, didStartProvisionalNavigation n: WKNavigation!) { loading = true }
  func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
    loading = false
    Task { await WebCookies.save(w, []) }
  }
  func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { loading = false }
  func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { loading = false }

  func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler d: @escaping (WKNavigationActionPolicy) -> Void) {
    guard let u = a.request.url, DeepLink.handles(u) else { return d(.allow) }
    d(.cancel)
    Nav.close { DeepLink.open(u) }
  }
  func webView(
    _ w: WKWebView, runJavaScriptAlertPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo, completionHandler c: @escaping () -> Void
  ) { webAlert(m, cancel: false) { _ in c() } }
  func webView(
    _ w: WKWebView, runJavaScriptConfirmPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo, completionHandler c: @escaping (Bool) -> Void
  ) { webAlert(m, cancel: true, c) }
}

struct WebContainer: UIViewRepresentable {
  let web: WKWebView
  func makeUIView(context: Context) -> WKWebView { web }
  func updateUIView(_ v: WKWebView, context: Context) {}
}

/// 背景載入需要跑網頁 JS 的頁面（網址選項 webView）；給了 sourceRegex 就等網頁要播的那個網址出現
@MainActor
final class HiddenWebView: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
  /// 影音不會出現在網頁的資源清單裡，所以在它們拿到網址的地方記下來；也不讓網頁自己出聲
  private static let sniff = """
    (function(){
      function tell(u){try{if(!u)return;u=new URL(String(u),location.href).href;webkit.messageHandlers.yd.postMessage(u);}catch(e){}}
      var M=HTMLMediaElement.prototype,d=Object.getOwnPropertyDescriptor(M,'src');
      if(d&&d.set)Object.defineProperty(M,'src',{configurable:true,enumerable:true,get:d.get,set:function(v){tell(v);d.set.call(this,v);}});
      M.play=function(){tell(this.currentSrc||this.src);return Promise.resolve();};
      var A=window.Audio;if(A){window.Audio=function(u){var a=new A();if(u)a.src=u;return a;};window.Audio.prototype=A.prototype;}
      var S=Element.prototype.setAttribute;Element.prototype.setAttribute=function(k,v){if(String(k).toLowerCase()==='src'&&/^(AUDIO|VIDEO|SOURCE)$/.test(this.tagName))tell(v);return S.apply(this,arguments);};
      var F=window.fetch;if(F)window.fetch=function(u){tell(u&&u.url||u);return F.apply(this,arguments);};
      var O=XMLHttpRequest.prototype.open;XMLHttpRequest.prototype.open=function(m,u){tell(u);return O.apply(this,arguments);};
      function scan(){var l=document.querySelectorAll('audio,video,source');for(var i=0;i<l.length;i++)tell(l[i].currentSrc||l[i].src);
        try{performance.getEntriesByType('resource').forEach(function(e){tell(e.name);});}catch(e){}}
      setInterval(scan,500);
    })();
    """
  private let web: WKWebView
  private let rx: NSRegularExpression?
  private var hit: String?, loaded = false

  private init(_ r: String?) {
    rx = r.flatMap { Rx.make($0) }
    let c = WKWebViewConfiguration()
    c.allowsInlineMediaPlayback = true
    if rx != nil { c.userContentController.addUserScript(WKUserScript(source: Self.sniff, injectionTime: .atDocumentStart, forMainFrameOnly: false)) }
    web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: c)
    super.init()
    if rx != nil { c.userContentController.add(self, name: "yd") }
    web.navigationDelegate = self
  }
  func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { if let u = m.body as? String { check(u) } }
  private func check(_ u: String) {
    guard hit == nil, u.hasPrefix("http"), let rx, let m = rx.firstMatch(in: u, range: u.fullRange), m.range.length > 0 else { return }
    hit = u
  }

  static func load(_ html: String?, _ url: String, headers: [String: String], js: String?, sourceRegex: String?) async -> String? {
    guard let u = URL(string: url) else { return nil }
    let h = HiddenWebView(sourceRegex), web = h.web
    web.customUserAgent = headers.first { $0.key.lowercased() == "user-agent" }?.value ?? HTTP.userAgent
    // 沒掛在畫面上的網頁，計時器會被系統放慢
    web.isUserInteractionEnabled = false
    Overlay.window?.insertSubview(web, at: 0)
    defer {
      web.stopLoading()
      web.configuration.userContentController.removeScriptMessageHandler(forName: "yd")
      web.removeFromSuperview()
    }
    if let html { web.loadHTMLString(html, baseURL: u) } else {
      await WebCookies.load(web, url)
      var r = URLRequest(url: u, timeoutInterval: 25)
      for (k, v) in headers where k.lowercased() != "user-agent" { r.setValue(v, forHTTPHeaderField: k) }
      let ck = CookieStore.shared.get(url)
      if !ck.isEmpty { r.setValue(ck, forHTTPHeaderField: "Cookie") }
      web.load(r)
    }
    let t0 = Date()
    var done: Date?, ran = false
    while h.hit == nil {
      try? await Task.sleep(nanoseconds: 120_000_000)
      if h.loaded, done == nil { done = Date() }
      if let d = done {
        let w = Date().timeIntervalSince(d)
        if h.rx == nil, w > 0.8 { break }
        // 有些播放器要書源的腳本去按
        if h.rx != nil, !ran, w > 0.8, let js {
          ran = true
          _ = try? await web.evaluateJavaScript(js)
        }
        if w > 14 { break }
      }
      if Date().timeIntervalSince(t0) > 28 { break }
    }
    if html == nil { await WebCookies.save(web, [url]) }
    if let x = h.hit { return x }
    if h.rx != nil { Log.add("網頁裡沒有等到符合的資源：\(url.prefix(160))") }
    let v = try? await web.evaluateJavaScript(js ?? "document.documentElement.outerHTML")
    return v as? String ?? v.map { "\($0)" }
  }

  func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler d: @escaping (WKNavigationActionPolicy) -> Void) {
    if let u = a.request.url?.absoluteString { check(u) }
    d(["http", "https", "about", "data", "blob"].contains(a.request.url?.scheme ?? "") ? .allow : .cancel)
  }
  func webView(_ w: WKWebView, didFinish n: WKNavigation!) { loaded = true }
  func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { loaded = true }
  func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { loaded = true }
}

struct CaptchaView: View {
  let request: CaptchaRequest
  @Environment(\.dismiss) private var dismiss
  @State private var image: UIImage?
  @State private var code = ""
  @State private var sent = false

  var body: some View {
    VStack(spacing: 20) {
      if let image { Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 120) } else { Spinner() }
      InputBox { TextField(tr("驗證碼"), text: $code).autocorrectionDisabled().textInputAutocapitalization(.never) }
      Button(tr("送出")) {
        sent = true
        request.done(code)
        dismiss()
      }.buttonStyle(FilledStyle(wide: true))
    }
    .padding(24)
    .presentationDetents([.medium])
    .task {
      if let d = request.image.hasPrefix("data:") ? Data(looseBase64: request.image.components(separatedBy: ",").last ?? "") : try? await HTTP.data(request.image).0 {
        image = UIImage(data: d)
      }
    }
    .onDisappear { if !sent { request.done(nil) } }
  }
}
