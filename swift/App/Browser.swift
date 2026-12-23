import Combine
import SwiftUI
import WebKit

final class BrowserRequest: Identifiable {
  let id = UUID()
  let url: String, title: String, html: String?
  private var done: ((String?) -> Void)?
  var waits: Bool { done != nil }
  var userAgent = HTTP.userAgent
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
        if request.waits, !request.challenge { Button { Task { await done() } } label: { IconLabel("check", "完成") }.buttonStyle(FilledStyle(height: 38)).padding(.trailing, 6) }
      }.padding(.horizontal, 4).frame(height: 54)
      if holder.progress < 1 { ThinProgress(value: holder.progress, height: 2) } else { Line() }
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
      while request.challenge, !Task.isCancelled {
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        if (try? await holder.web.evaluateJavaScript(Self.check)) as? String == "10" { return await done() }
      }
    }
  }

  private func done() async {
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

/// 背景載入需要跑網頁 JS 的頁面（網址選項 webView）
@MainActor
final class HiddenWebView: NSObject, WKNavigationDelegate {
  private let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
  private var finished: CheckedContinuation<Void, Never>?

  static func load(_ url: String, headers: [String: String], js: String?, sourceRegex: String?) async -> String? {
    guard let u = URL(string: url) else { return nil }
    let h = HiddenWebView()
    var r = URLRequest(url: u, timeoutInterval: 25)
    for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
    let ck = CookieStore.shared.get(url)
    if !ck.isEmpty { r.setValue(ck, forHTTPHeaderField: "Cookie") }
    h.web.customUserAgent = headers.first { $0.key.lowercased() == "user-agent" }?.value ?? HTTP.userAgent
    h.web.navigationDelegate = h
    await withCheckedContinuation { c in
      h.finished = c
      h.web.load(r)
      Task {
        try? await Task.sleep(nanoseconds: 25_000_000_000)
        h.end()
      }
    }
    try? await Task.sleep(nanoseconds: 800_000_000)
    await WebCookies.save(h.web, [url])
    if let sourceRegex, let rx = Rx.make(sourceRegex) {
      // 網頁載入過的資源清單裡找符合的
      let l = try? await h.web.evaluateJavaScript("performance.getEntriesByType('resource').map(e=>e.name).join('\\n')") as? String
      if let hit = (l ?? "").components(separatedBy: "\n").first(where: { rx.firstMatch(in: $0, range: $0.fullRange) != nil }) { return hit }
    }
    let v = try? await h.web.evaluateJavaScript(js ?? "document.documentElement.outerHTML")
    return v as? String ?? v.map { "\($0)" }
  }

  private func end() {
    finished?.resume()
    finished = nil
  }
  func webView(_ w: WKWebView, didFinish n: WKNavigation!) { end() }
  func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { end() }
  func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { end() }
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
