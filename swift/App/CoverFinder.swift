import SwiftUI
import WebKit

/// 其他書源裡同一本書的搜尋工作；換源和找封面共用
@MainActor
func sameBookJobs(_ b: Book) -> [(String) async throws -> [Book]] {
  let app = AppState.shared
  var jobs: [(String) async throws -> [Book]] = app.sources.filter { $0.enabled && !$0.searchUrl.isEmpty && $0.type == b.type }.enumerated().map { i, s in { try await WebBook(s, on: ScriptWorker.search[i % ScriptWorker.search.count]).search($0) } }
  if b.type == 0 || b.type == 2 { jobs += app.aidoku.filter { $0.enabled && $0.novel == (b.type == 0) }.map { s in { k in try await AidokuRuntime.$quiet.withValue(true) { try await Aidoku.find(s, k) } } } }
  return jobs
}

/// 找封面：先看各書源的同名書，再不行就網頁搜圖
struct CoverFinder: View {
  @Environment(\.cs) private var cs
  let book: Book
  let pick: (Data) -> Void
  @State private var list: [(book: Book, image: UIImage)] = []
  @State private var done = 0
  @State private var total = -1
  @State private var web = false
  @State private var engine = 0
  @State private var saving = false
  /// 測試時換成假網站
  static var engines: [(name: String, url: String)] = [("Google", "https://www.google.com/search?udm=2&q="), ("Bing", "https://www.bing.com/images/search?q=")]

  /// 測試用：在網頁裡模擬長按第一張圖
  static var press: (() async -> Void)?

  @MainActor static func show(_ b: Book, web: Bool = false, _ f: @escaping (Data) -> Void) { Sheet.show(0.9) { CoverFinder(book: b, pick: f, web: web) } }
  init(book: Book, pick: @escaping (Data) -> Void, web: Bool = false) {
    self.book = book
    self.pick = pick
    _web = State(initialValue: web)
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        Text(tr("找封面")).fs(20, .heavy)
        if !web, done < total { Spinner(size: 18, width: 2) }
        Spacer()
        if web { ForEach(Self.engines.indices, id: \.self) { i in Chip(text: Self.engines[i].name, on: engine == i) { engine = i } } }
      }.padding(EdgeInsets(top: 0, leading: 20, bottom: 10, trailing: 20))
      Segmented(items: [(false, "書源"), (true, "網頁")], value: $web).padding(.horizontal, 20).padding(.bottom, 10)
      Line()
      if web {
        Text(tr("長按圖片設為封面")).fs(12.5).fg(cs.soft).padding(.vertical, 8)
        CoverWeb(url: Self.engines[engine].url + URLText.encodeComponent("\(book.name) \(book.author) 小說 封面")) { s in Task { await take(s) } }
          .id(engine).ignoresSafeArea(edges: .bottom)
          .overlay { if saving { ZStack { Color.black.opacity(0.25); Spinner() } } }
      } else if list.isEmpty, total >= 0, done >= total {
        EmptyHint(icon: "image_not_supported_outlined", title: "書源裡沒有這本的封面") { Button { web = true } label: { IconLabel("travel_explore", "網頁搜圖") }.buttonStyle(FilledStyle()) }
      } else {
        ScrollView {
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 14)], spacing: 16) {
            ForEach(list, id: \.book.id) { x in
              Button { use(x.image) } label: {
                VStack(spacing: 6) {
                  Image(uiImage: x.image).resizable().scaledToFill().frame(width: 96, height: 132).clipShape(RoundedRectangle(cornerRadius: 6))
                  Text(x.book.originName).fs(11.5).fg(cs.soft).lineLimit(1)
                }.contentShape(Rectangle())
              }.buttonStyle(.plain)
            }
          }.padding(20)
        }
      }
    }.task { await run() }
  }

  private func run() async {
    if total >= 0 { return }
    let jobs = sameBookJobs(book), b = book, q = b.name.trimmed
    total = jobs.count
    await withTaskGroup(of: [(Book, UIImage)].self) { g in
      var next = 0
      func add() {
        guard next < jobs.count, !Task.isCancelled else { return }
        let f = jobs[next]
        next += 1
        g.addTask {
          let l = ((try? await Discover.limited(20) { try await f(q) }) ?? []).filter { !$0.coverUrl.isEmpty && ChangeSource.score(b, $0) > 0 }
          var out: [(Book, UIImage)] = []
          for x in l.prefix(3) { if let i = await CoverLoader.load(x), i.size.width > 60 { out.append((x, i)) } }
          return out
        }
      }
      for _ in 0..<8 { add() }
      for await l in g {
        done += 1
        // 很多書源用同一張圖
        for (x, i) in l where !list.contains(where: { $0.book.id == x.id || $0.book.coverUrl == x.coverUrl }) { list.append((x, i)) }
        add()
      }
    }
  }
  private func use(_ i: UIImage) {
    guard let d = i.jpegData(compressionQuality: 0.92) else { return }
    Nav.close { pick(d) }
  }
  /// 大圖抓不到就用畫面上那張
  private func take(_ l: [String]) async {
    if saving { return }
    saving = true
    defer { saving = false }
    for s in l where !s.isEmpty {
      var d: Data?
      if s.hasPrefix("data:") { d = Data(looseBase64: s.components(separatedBy: ",").last ?? "") } else if s.hasPrefix("http"), let r = try? await HTTP.data(s, headers: ["User-Agent": HTTP.userAgent], timeout: 15), r.1 < 400 { d = r.0 }
      if let d, let i = Self.shrink(d), i.size.width > 60 { return use(i) }
    }
    AppState.shared.show("這張圖存不下來，換一張試試")
  }
  static func shrink(_ d: Data) -> UIImage? {
    let o: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 900]
    guard let s = CGImageSourceCreateWithData(d as CFData, nil), let c = CGImageSourceCreateThumbnailAtIndex(s, 0, o as CFDictionary) else { return nil }
    return UIImage(cgImage: c)
  }
}

/// 圖片搜尋網頁，長按圖片回傳網址（大圖在前）
private struct CoverWeb: UIViewRepresentable {
  let url: String
  let pick: ([String]) -> Void
  final class Box: NSObject, WKScriptMessageHandler, WKUIDelegate, WKNavigationDelegate {
    var pick: ([String]) -> Void
    init(_ f: @escaping ([String]) -> Void) { pick = f }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
      guard let l = m.body as? [String] else { return }
      UIImpactFeedbackGenerator(style: .medium).impactOccurred()
      pick(l)
    }
    func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures f: WKWindowFeatures) -> WKWebView? {
      if a.targetFrame == nil { w.load(a.request) }
      return nil
    }
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler d: @escaping (WKNavigationActionPolicy) -> Void) {
      d(["http", "https", "about", "data", "blob"].contains(a.request.url?.scheme ?? "") ? .allow : .cancel)
    }
  }
  /// 長按時不要跳出系統選單；Bing 把原圖網址放在外層連結的 m 屬性
  static let script = """
    (function(){
      var t,x=0,y=0,hit=false;
      var st=document.createElement('style');st.textContent='img,a{-webkit-touch-callout:none!important;-webkit-user-select:none!important}';(document.head||document.documentElement).appendChild(st);
      function find(px,py){
        var l=document.elementsFromPoint(px,py);
        for(var i=0;i<l.length;i++)if(l[i].tagName==='IMG'&&l[i].clientWidth>40)return l[i];
        for(i=0;i<Math.min(l.length,3);i++){var g=l[i].querySelector&&l[i].querySelector('img');if(g&&g.clientWidth>40&&l[i].clientHeight<innerHeight*0.7)return g;}
      }
      function pick(){
        var g=find(x,y);if(!g)return;
        hit=true;
        var big='',a=g.closest('[m]');
        if(a)try{big=JSON.parse(a.getAttribute('m')).murl||'';}catch(e){}
        webkit.messageHandlers.cover.postMessage([big,g.currentSrc||g.src||'']);
      }
      document.addEventListener('touchstart',function(e){hit=false;clearTimeout(t);if(e.touches.length!==1)return;x=e.touches[0].clientX;y=e.touches[0].clientY;t=setTimeout(pick,480);},{capture:true,passive:true});
      document.addEventListener('touchmove',function(e){var p=e.touches[0];if(Math.abs(p.clientX-x)>10||Math.abs(p.clientY-y)>10)clearTimeout(t);},{capture:true,passive:true});
      ['touchend','touchcancel'].forEach(function(k){document.addEventListener(k,function(){clearTimeout(t);},true);});
      document.addEventListener('click',function(e){if(hit){hit=false;e.preventDefault();e.stopPropagation();}},true);
    })();
    """
  func makeCoordinator() -> Box { Box(pick) }
  func makeUIView(context: Context) -> WKWebView {
    let c = WKWebViewConfiguration()
    c.userContentController.addUserScript(WKUserScript(source: Self.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
    c.userContentController.add(context.coordinator, contentWorld: .defaultClient, name: "cover")
    let w = WKWebView(frame: .zero, configuration: c)
    w.customUserAgent = HTTP.userAgent
    w.allowsLinkPreview = false
    w.allowsBackForwardNavigationGestures = true
    w.uiDelegate = context.coordinator
    w.navigationDelegate = context.coordinator
    CoverFinder.press = { [weak w] in _ = try? await w?.evaluateJavaScript("(function(){var g=document.images[0],r=g.getBoundingClientRect(),e=new Event('touchstart',{bubbles:true});e.touches=[{clientX:r.left+20,clientY:r.top+20}];g.dispatchEvent(e);return 1})()", in: nil, contentWorld: .defaultClient) }
    if let u = URL(string: url) { w.load(URLRequest(url: u)) }
    return w
  }
  func updateUIView(_ v: WKWebView, context: Context) { context.coordinator.pick = pick }
  static func dismantleUIView(_ v: WKWebView, coordinator: Box) { v.configuration.userContentController.removeScriptMessageHandler(forName: "cover", contentWorld: .defaultClient) }
}
