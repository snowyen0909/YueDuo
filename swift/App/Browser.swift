import SwiftUI
import WebKit

final class BrowserRequest: Identifiable {
  let id = UUID()
  let url: String, title: String, html: String?
  private var done: ((String?) -> Void)?
  var waits: Bool { done != nil }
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

  var body: some View {
    NavigationStack {
      WebContainer(web: holder.web)
        .ignoresSafeArea(edges: .bottom)
        .overlay(alignment: .top) { if holder.loading { ProgressView().padding(8) } }
        .navigationTitle(request.title.isEmpty ? "網頁" : request.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("關閉") { dismiss() } }
          ToolbarItem(placement: .confirmationAction) {
            Button("完成") {
              Task {
                await WebCookies.save(holder.web, [request.url])
                let h = try? await holder.web.evaluateJavaScript("document.documentElement.outerHTML")
                request.finish(h as? String ?? "")
                dismiss()
              }
            }
          }
        }
    }
    .onAppear { holder.open(request) }
    .onDisappear { request.finish(nil) }
  }
}

@MainActor
final class WebHolder: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
  let web = WKWebView()
  @Published var loading = false
  private var opened = false

  func open(_ r: BrowserRequest) {
    if opened { return }
    opened = true
    web.navigationDelegate = self
    web.uiDelegate = self
    web.customUserAgent = HTTP.userAgent
    if let h = r.html {
      web.loadHTMLString(h, baseURL: nil)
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

  private func ask(_ m: String, cancel: Bool, _ f: @escaping (Bool) -> Void) {
    let a = UIAlertController(title: nil, message: m, preferredStyle: .alert)
    a.addAction(UIAlertAction(title: "好", style: .default) { _ in f(true) })
    if cancel { a.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in f(false) }) }
    var top = web.window?.rootViewController
    while let p = top?.presentedViewController { top = p }
    guard let top else { return f(false) }
    top.present(a, animated: true)
  }
  func webView(
    _ w: WKWebView, runJavaScriptAlertPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo, completionHandler c: @escaping () -> Void
  ) { ask(m, cancel: false) { _ in c() } }
  func webView(
    _ w: WKWebView, runJavaScriptConfirmPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo, completionHandler c: @escaping (Bool) -> Void
  ) { ask(m, cancel: true, c) }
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
      if let image { Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 120) } else { ProgressView() }
      TextField("驗證碼", text: $code).textFieldStyle(.roundedBorder).autocorrectionDisabled().textInputAutocapitalization(.never)
      Button("送出") {
        sent = true
        request.done(code)
        dismiss()
      }.buttonStyle(.borderedProminent)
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
