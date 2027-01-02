import AVFoundation
#if DEBUG
  import SwiftUI
  import WebKit

  /// 只在除錯版存在：CI 用模擬器自動跑一遍流程並截圖（YD_SMOKE=explore|reader|menu）
  enum Smoke {
    static let turn = Notification.Name("smoke.turn")
    /// 0 收起、1 選單、2 設定面板、3 更多設定、4 翻頁設定
    static var ran = false
    static let menu = Notification.Name("smoke.menu")
    static var mode: String? { ProcessInfo.processInfo.environment["YD_SMOKE"] }
    static func note(_ s: String) {
      let u = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("smoke.txt")
      let old = (try? String(contentsOf: u, encoding: .utf8)) ?? ""
      try? (old + s + "\n").write(to: u, atomically: true, encoding: .utf8)
    }
    static func report() {
      for r in Perf.summary { note("PERF \(r.name)：\(r.count) 次，一般 \(Int(r.median))，最久 \(Int(r.worst))") }
      for l in Log.all { note("LOG \(l)") }
    }
  }

  /// 存好的網頁，代替真的網站
  final class FakeSite: URLProtocol {
    static var pages: [String: [String: Any]] = [:]
    override class func canInit(with r: URLRequest) -> Bool { r.url?.host?.contains("suduguu") == true }
    override class func canonicalRequest(for r: URLRequest) -> URLRequest { r }
    override func startLoading() {
      let p = Self.pages[request.url!.absoluteString]
      client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: p == nil ? 404 : 200, httpVersion: nil, headerFields: ["Content-Type": "text/html; charset=utf-8"])!, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: Data((p?["body"] as? String ?? "").utf8))
      client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
  }

  struct SmokeView: View {
    let mode: String
    @EnvironmentObject var app: AppState
    @State private var target: ReaderTarget?
    @State private var detail: Book?
    @State private var page: AnyView?

    var body: some View {
      Group {
        if let v = page { v } else if ["discover", "discovertap", "mixaidoku", "explore", "shelf", "list", "sources", "aidoku", "me", "folder", "select"].contains(mode) || (mode == "aidokuhome" && target == nil) {
          HomeView()
        } else if let target {
          BookScreen(target: target)
        } else if let detail {
          DetailView(book: detail)
        } else {
          ProgressView()
        }
      }
      .task { await run() }
    }

    private func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }

    private func file(_ n: String) async throws -> URL {
      let u = FileManager.default.temporaryDirectory.appendingPathComponent(n)
      try await HTTP.data("http://127.0.0.1:8765/" + URLText.encodeFull(n)).0.write(to: u)
      return u
    }

    /// 真的下載模型來跑：離線語音、聲音複刻、日漫辨識、本機翻譯
    private func engines() async {
      func step(_ n: String, _ f: () async throws -> String) async {
        let t = Date()
        do { Smoke.note("ENGINE \(n)：\(try await f())（\(Int(Date().timeIntervalSince(t))) 秒）") } catch { Smoke.note("FAIL \(n)：\(error.localizedDescription)") }
      }
      page = AnyView(MoreVoicesView())
      let v = OfflineVoices.shared
      var wav: URL?, secs = 0.0
      let line = "今天早上下了一場小雨，我們沿著河邊慢慢走回家。"
      await step("離線語音") {
        let x = try await v.download(RecommendedVoice.all[0])
        let (s, r) = try await Sherpa.shared.speak(x, line, sid: 10)
        secs = Double(s.count) / Double(r)
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("ref.wav")
        try WAV.make(s, r).write(to: u)
        wav = u
        if secs < 2 { throw AppError("聲音太短 \(secs)") }
        return "\(x.speakers) 種聲音，\(r) Hz，唸了 \(String(format: "%.1f", secs)) 秒"
      }
      await step("聲音複刻") {
        guard let wav else { throw AppError("沒有參考錄音") }
        try await v.downloadCloner()
        let (u, ms) = try await CloneRecorder.convert(wav), c = try v.addClone("測試", u, line, ms: ms, .female, .young)
        let (d, _) = try await OfflineVoices.clip(c.voice, "翻開書頁，就像踏進另一個世界。", speed: 1, pitch: 1, delivery: nil)
        let n = Double(d.count) / 48000
        if n < 1.2 { throw AppError("聲音太短 \(n)") }
        return "樣本 \(ms) 毫秒，合成 \(String(format: "%.1f", n)) 秒"
      }
      await step("日漫辨識") {
        try await LocalModels.shared.download(.ocr)
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        let i = UIGraphicsImageRenderer(size: CGSize(width: 1000, height: 1400), format: f).image { c in
          UIColor.white.setFill()
          c.fill(CGRect(x: 0, y: 0, width: 1000, height: 1400))
          let a: [NSAttributedString.Key: Any] = [.font: UIFont(name: "HiraMinProN-W6", size: 46) ?? .boldSystemFont(ofSize: 46), .foregroundColor: UIColor.black]
          for (k, s) in ["今日はいい", "天気ですね"].enumerated() { for (n, ch) in s.enumerated() { (String(ch) as NSString).draw(at: CGPoint(x: 700 - k * 60, y: 200 + n * 54), withAttributes: a) } }
          UIColor.black.setStroke()
          UIBezierPath(ovalIn: CGRect(x: 560, y: 120, width: 260, height: 430)).stroke()
        }
        let l = try await MangaOCR.shared.run(MangaTrans.Pixels(i.cgImage!))
        if !l.contains(where: { $0.text.contains("天気") }) { throw AppError("認出來的是 \(l.map(\.text))") }
        return l.map(\.text).joined(separator: "／")
      }
      await step("本機翻譯") {
        MangaOCR.shared.unload()
        try await LocalModels.shared.download(LocalModel.llms[0])
        LocalModels.shared.use(LocalModel.llms[0])
        let l = try await LocalLLM.shared.run(["今日はいい天気ですね。"], "zh_Hant", [:])
        if !MangaTrans.isCJK(l[0]) || l[0].contains("すね") { throw AppError("翻出來的是 \(l)") }
        return l[0]
      }
      Smoke.report()
      Smoke.note("DONE engines")
    }

    private func fakeStats() {
      var days: [String: Any] = [:]
      for i in 0..<60 where i % 7 != 3 {
        let d: [String: Any] = ["s": 900 + i * 371 % 5000, "c": 3 + i % 9, "p": 40, "b": ["x": 1]]
        days[ReadingStats.key(Date(timeIntervalSinceNow: -86400 * Double(i)))] = d
      }
      ReadingStats.shared.merge(["days": days])
    }

    private func run() async {
      ReadingStats.shared.clearStats()
      do {
        if mode == "sourceLayout" {
          app.aidoku = [AidokuSource(json: ["id": "test.installed", "name": "已裝範例"])]
          let item = AidokuRepoItem(id: "test.available", name: "可裝範例", version: 1, languages: ["zh"], contentRating: 0, icon: "", download: "")
          let repo = AidokuRepo(url: "", name: "測試", items: [item])
          page = AnyView(VStack(spacing: 0) {
            FlowKinds(gap: 10) {
              Button {} label: {
                Text("📁 分類名稱測試").fs(15).padding(.horizontal, 16).frame(maxWidth: .infinity)
              }.buttonStyle(.plain).layoutValue(key: FlowKinds.Columns.self, value: 4)
            }.frame(width: 340)
            AidokuSourcesView(repo: repo)
          })
          return
        }
        if mode == "shelf" { Prefs.shared.set("shelfSize", 1) }
        if ["shelf", "list", "backup", "splash", "epub", "me", "look", "stats", "select"].contains(mode) {
          Prefs.shared.set("shelfLayout", mode == "list" ? "list" : "grid")
          let m = try await app.restore(try Data(contentsOf: try await file("backup.zip")))
          Smoke.note("RESTORE \(m.replacingOccurrences(of: "\n", with: " ")) 書架 \(app.books.count) 資料夾 \(app.folders)")
          if mode == "epub" {
            guard let lost = app.books.first(where: ChapterStore.missingFile) else { return Smoke.note("FAIL 沒有缺檔案的書") }
            guard let b = await app.importEPUB(try await file("插圖測試.epub")) else { return Smoke.note("FAIL 匯入") }
            Smoke.note("RELINK 同一本=\(b.id == lost.id) 章 \(b.durChapterIndex) 共 \(b.totalChapters) 書架 \(app.books.count)")
            target = ReaderTarget(book: b)
          } else if mode == "me" {
            fakeStats()
            app.tab = 5
          } else if mode == "stats" {
            fakeStats()
            page = AnyView(StatsView())
          } else if mode == "look" { page = AnyView(PaletteEditor()) } else if mode == "splash" {
            // 加一張自己的，備份後刪掉再還原
            let d = try Data(contentsOf: SplashStore.url("splash1")!)
            try SplashImage.add(d)
            guard let mine = SplashStore.custom.first else { return Smoke.note("FAIL 沒加入開屏圖片") }
            let u = try await app.backupFile()
            SplashStore.remove(mine)
            _ = try await app.restore(file: u)
            if SplashStore.custom != [mine] { Smoke.note("FAIL 開屏圖片沒有還原") }
            if let w = Overlay.window { SplashView.show(on: w, "splash1", seconds: 5) }
            page = AnyView(SplashSettings())
            await sleep(8)
            if let w = Overlay.window { SplashView.show(on: w, "splash2", seconds: 3) }
            await sleep(5)
            SplashStore.remove(mine)
            Prefs.shared.set("splashSec", 5.0)
          } else if mode == "backup" {
            // 本機書備份後刪掉檔案，再從備份放回來
            let txt = FileManager.default.temporaryDirectory.appendingPathComponent("備份測試.txt")
            try Data("第1章 起\n內容一\n\n第2章 承\n內容二".utf8).write(to: txt)
            await app.importBooks([txt])
            let u = try await app.backupFile()
            Smoke.note("EXPORTFILE \(try Backup.read(file: u).json["bookmarks"] != nil)")
            guard let b = app.books.first(where: { $0.name.contains("備份測試") }) else { return Smoke.note("FAIL 沒匯入備份測試") }
            try FileManager.default.removeItem(at: ChapterStore.bookDir(b))
            Smoke.note("RESTORE \(try await app.restore(file: u))")
            if ChapterStore.missingFile(b) { Smoke.note("FAIL 本機書沒有還原") }
            app.removeBook(b)
            page = AnyView(BackupView())
          } else if mode == "select" {
            ShelfSelect.shared.start(app.books[1])
          } else if mode == "shelf" {
            await app.checkUpdates()
            Smoke.note("UPDATE \(app.newChapters.values.sorted())")
            let d = try await app.backupData()
            Smoke.note("EXPORT \(try Backup.read(d).json["bookmarks"] != nil)")
          }
          await sleep(3)
          Smoke.report()
          return Smoke.note("DONE \(mode)")
        }
        if mode == "batch" {
          // 返回時這一頁會重新出現，不要再跑一次
          if Smoke.ran { return }
          Smoke.ran = true
          Task { @MainActor in
            let H = "http://127.0.0.1:8765"
            /// run.sh 看到 SHOT 就截圖
            @MainActor func snap(_ n: String, _ s: Double = 3) async {
              await sleep(s)
              Smoke.note("SHOT \(n)")
              await sleep(4)
            }
            @MainActor func back() async {
              Nav.pop()
              await sleep(1)
            }
            @MainActor func load(_ f: String) async throws { app.importSources(String(decoding: try await HTTP.data("\(H)/\(f).json").0, as: UTF8.self)) }
            do {
              Prefs.shared.merge(["ttsAiProviderId": "_custom", "ttsAiBaseUrl": H + "/v1", "ttsAiModel": "mock", "aiPickShelf": "yes", "novelTransEngine": "ai", "novelTransMode": "both"])
              // 訂閱源
              let rss = RssSource.all
              RssSource.save(RssSource.parse("[{\"sourceUrl\":\"\(H)/feed\",\"sourceName\":\"測試影視\",\"sourceGroup\":\"影視\",\"sortUrl\":\"電影::\(H)/feed\\n電視劇::\(H)/feed\\n綜藝::\(H)/feed\"},{\"sourceUrl\":\"\(H)/feed2\",\"sourceName\":\"另一個\",\"enabled\":false}]"))
              Nav.push { RssArticles(s: RssSource.all[0]) }
              await snap("n-rss", 4)
              await back()
              Nav.push { RssManage() }
              await snap("n-rssmanage")
              await back()
              RssSource.save(rss)
              // 收起來的書源頁
              try await load("source")
              Nav.push { SourcesView().environment(\.tabBack, true) }
              await snap("n-hidden")
              await back()
              for h in [AnyView(NovelTransSettings())].enumerated() {
                Nav.push { h.element }
                await snap("n-hub\(h.offset)", 2)
                await back()
              }
              // 口味
              let old = app.books
              for (i, k) in ["末世,囤貨", "末世,喪屍", "歷史,權謀", "靈異,懸疑"].enumerated() {
                var b = Book(["name": "口味書 \(i)", "author": "作者\(i)", "kind": k, "bookUrl": "taste\(i)", "origin": "假書源"])
                b.lastReadTime = Date().timeIntervalSince1970 * 1000
                b.durChapterIndex = 60
                app.addBook(b)
              }
              Discover.tune("历史", 0.4)
              Nav.push { TasteView(type: 0) }
              await snap("n-taste")
              await back()
              Discover.tune("历史", 1)
              // AI 推書
              AIPickModel.shared.clear()
              Nav.push { AIPickView() }
              await snap("n-aipick0", 2)
              AIPickModel.shared.ask("想看輕鬆的末世文")
              for _ in 0..<40 where AIPickModel.shared.busy { await sleep(1) }
              let r = AIPickModel.shared.rounds.last
              Smoke.note("AIPICK \(r?.books.map { "\($0.book.name)\($0.loose ? "~" : "")" } ?? []) 沒有 \(r?.missing ?? []) \(r?.text ?? "")")
              if r?.books.prefix(2).map(\.book.name) != ["測試小說 110", "測試小說 111"] || r?.missing != ["不存在的書"] { Smoke.note("FAIL AI 推書") }
              await snap("n-aipick", 1)
              await back()
              for b in app.books where !old.contains(where: { $0.id == b.id }) { app.removeBook(b) }
              // 網頁漫畫
              let hm = String(decoding: try await HTTP.data(H + "/wm/2.html").0, as: UTF8.self), (wb, wl, wi) = try await WebReader.book(H + "/wm/2.html", hm)
              let wt = try await WebManga.chapter(wl[wi])
              Smoke.note("WEBMANGA 類型 \(wb.type) \(wl.count) 話 第 \(wi) 圖 \(wt.components(separatedBy: "\n").count)")
              if wb.type != 2 || wl.count != 8 || wi != 1 || wt.components(separatedBy: "\n").count != 5 { Smoke.note("FAIL 網頁漫畫") }
              ChapterStore.saveToc(wb, wl)
              YueduoSwift.read(ReaderTarget(book: wb, chosen: true))
              await snap("n-webmanga", 4)
              await back()
              // 網頁影片
              Nav.push { WebBrowserView(url: H + "/vid") }
              for _ in 0..<30 where WebTab.last?.video == nil { await sleep(1) }
              Smoke.note("WEBVIDEO \(WebTab.last?.video?.url ?? "沒抓到")")
              await snap("n-webvideo", 1)
              if let v = WebTab.last?.video {
                let (b, l) = WebVideo.book(v, page: H + "/vid", title: "測試影片頁", headers: ["User-Agent": "x"])
                WebTab.last?.stopVideo()
                var t = ReaderTarget(book: b)
                t.localToc = l
                YueduoSwift.read(t)
                for _ in 0..<20 where (MediaModel.latest?.position ?? 0) < 1 { await sleep(1) }
                if (MediaModel.latest?.position ?? 0) < 1 { Smoke.note("FAIL 網頁影片沒有播 \(MediaModel.latest?.error ?? "")") }
                await snap("n-webplayer", 1)
                MediaModel.latest?.close()
                if WebVideo.position(H + "/vid") < 500 { Smoke.note("FAIL 網頁影片沒記住進度") }
                await back()
              } else { Smoke.note("FAIL 網頁影片沒抓到") }
              await back()
              // 短劇
              try await load("short")
              guard let s = app.sources.first(where: { $0.name == "測試短劇" }), let b = try await WebBook(s, on: .reader).search("測").first else { throw AppError("短劇書源") }
              KvStore.shared.put("short_" + b.id.md5, nil)
              YueduoSwift.read(ReaderTarget(book: b))
              for _ in 0..<30 where (MediaModel.latest?.position ?? 0) < 1 || MediaModel.latest?.ahead?.item.status != .readyToPlay { await sleep(1) }
              let m = MediaModel.latest
              Smoke.note("SHORT 直式 \(m?.portrait ?? false) 短劇 \(m?.short ?? false) 下一集準備好 \(m?.ahead?.item.status == .readyToPlay) 位置 \(m?.position ?? -1)")
              if m?.short != true || m?.ahead?.index != 1 { Smoke.note("FAIL 短劇模式 \(m?.error ?? "")") }
              await snap("n-short", 1)
              m?.play(1)
              await sleep(1.5)
              Smoke.note("SHORT 第 \(m?.index ?? -1) 集 位置 \(m?.position ?? -1)")
              if m?.index != 1 || (m?.position ?? 0) < 0.5 || m?.detail.contains("接上") != true { Smoke.note("FAIL 短劇換集") }
              NotificationCenter.default.post(name: Smoke.menu, object: 8)
              await snap("n-shortlist", 1)
              m?.close()
              await back()
              // 小說翻譯
              let hj = String(decoding: try await HTTP.data(H + "/jp/2.html").0, as: UTF8.self), (jb, jl, ji) = try await WebReader.book(H + "/jp/2.html", hj)
              ChapterStore.saveToc(jb, jl)
              NovelTrans.clear(jb)
              NovelTrans.set(jb, true)
              YueduoSwift.read(ReaderTarget(book: jb, chosen: true))
              await sleep(8)
              let said = try await ChapterText.spoken(jb, nil, jl, ji)
              Smoke.note("TRANS \(jb.type) 第 \(ji) 朗讀有譯文 \(said.contains("譯文")) 有原文 \(said.contains("美咲は"))")
              if !said.contains("第 30 段的譯文") || said.contains("美咲は") { Smoke.note("FAIL 小說翻譯") }
              await snap("n-trans", 1)
              NotificationCenter.default.post(name: Smoke.menu, object: 1)
              await snap("n-transmenu", 1)
              await back()
            } catch { Smoke.note("FAIL 新功能：\(error.localizedDescription)") }
            Prefs.shared.merge(["ttsAiProviderId": "", "ttsAiBaseUrl": "", "ttsAiModel": "", "aiPickShelf": "", "novelTransEngine": "google", "novelTransMode": "only"])
            Smoke.report()
            Smoke.note("DONE batch")
          }
          return
        }
        if mode == "srccheck" {
          Task { @MainActor in
            do {
              let old = app.sources
              app.sources = []
              for f in ["source", "manga", "search", "discover"] { app.importSources(String(decoding: try await HTTP.data("http://127.0.0.1:8765/\(f).json").0, as: UTF8.self)) }
              app.importSources(#"[{"bookSourceUrl":"http://127.0.0.1:9","bookSourceName":"關站的","searchUrl":"/s?q={{key}}","ruleSearch":{"bookList":"$"}}]"#)
              Nav.push { SourceCheckView(sources: app.sources) }
              await sleep(1)
              let m = SourceCheckModel.shared
              m.start(m.list)
              for _ in 0..<60 where m.running { await sleep(1) }
              @MainActor func r(_ n: String) -> SourceCheck.Result? { app.sources.first { $0.name == n }.flatMap { m.results[$0.url] } }
              for s in app.sources { Smoke.note("CHECK \(s.name) \(r(s.name).map { "\($0.state) \($0.stage) \($0.message)" } ?? "沒測")") }
              if m.running || r("測試聚合源")?.state != .ok || r("漫畫測試源")?.state != .ok || r("要驗證站")?.state != .verify || r("關站的")?.state != .fail || r("甲源")?.state != .fail { Smoke.note("FAIL 書源檢測") }
              await sleep(4)
              app.sources = old
              app.editSources([]) { _ in }
              Nav.push { CompanionSettings() }
              await sleep(5)
            } catch { Smoke.note("FAIL 書源檢測：\(error)") }
            Smoke.note("DONE srccheck")
          }
          return
        }
        if mode == "webzoom" {
          let u = "http://127.0.0.1:8765/w/3.html"
          Task { @MainActor in
            await sleep(1)
            Nav.push { WebBrowserView(url: u) }
            await sleep(2)
            guard let tab = WebTab.last else { return Smoke.note("FAIL 沒有瀏覽器") }
            @MainActor func size(_ n: String) async -> Double {
              for _ in 0..<20 where tab.web.isLoading || tab.web.scrollView.contentSize.height < 10 { await sleep(1) }
              await sleep(1.5)
              let w = (try? await tab.web.evaluateJavaScript("document.documentElement.clientWidth") as? Double) ?? 0, h = Double(tab.web.scrollView.contentSize.height)
              Smoke.note("ZOOM \(n) 版面寬 \(w) 高 \(h) 畫面 \(tab.web.scrollView.zoomScale)")
              return h
            }
            let a = await size("100%")
            await sleep(3)
            WebData.setZoom(u, 150)
            tab.applyZoom()
            let b = await size("150%")
            await sleep(3)
            tab.open("http://127.0.0.1:8765/w/2.html")
            await sleep(1)
            let c = await size("換頁後")
            await sleep(3)
            WebData.setZoom(u, 100)
            tab.applyZoom()
            let d = await size("還原")
            // 至少跟著變高；每段行數沒變時是 1.5 倍
            if a < 100 || b < a * 1.35 || c < a * 1.35 || abs(d - a) > a * 0.1 { Smoke.note("FAIL 網頁縮放") }
            NotificationCenter.default.post(name: Smoke.menu, object: 7)
            await sleep(4)
            WebData.setZoom(u, 100)
            Smoke.note("DONE webzoom")
          }
          return
        }
        if mode == "audio" || mode == "video" {
          app.importSources(String(decoding: try await HTTP.data("http://127.0.0.1:8765/media.json").0, as: UTF8.self))
          guard let s = app.sources.first(where: { $0.type == (mode == "audio" ? 1 : 4) }), let b = try await WebBook(s, on: .reader).search("測").first else { return Smoke.note("FAIL 影音書源") }
          app.addBook(b)
          if mode == "audio" { Prefs.shared.set("mediaBoost", 2.0) }
          target = ReaderTarget(book: b)
          await sleep(9)
          if mode == "audio" {
            Prefs.shared.set("mediaBoost", 1.0)
            let n = MediaModel.latest?.loud.runs ?? 0
            Smoke.note(n > 0 ? "BOOST 有聲書放大處理了 \(n) 段" : "FAIL 有聲書放大沒有作用")
          }
          let m = MediaModel.latest
          Smoke.note("MEDIA \(mode) 播放=\(m?.playing ?? false) 位置 \(m?.position ?? -1)/\(m?.duration ?? -1) 錯=\(m?.error ?? "無")")
          if (m?.position ?? 0) < 1 { Smoke.note("FAIL \(mode) 沒有播放") }
          await sleep(4)
          if mode == "audio", let m {
            // 離開播放頁：繼續播、左下角有膠囊；看別的書不換位置；回來還是同一個
            let hub = AudioHub.shared, at = m.position
            app.addBook(Book(["name": "正在看的小說", "bookUrl": "bgread", "origin": "x"]))
            hub.leave(m)
            page = AnyView(HomeView())
            await sleep(5)
            if hub.model !== m || !m.playing || m.position <= at { Smoke.note("FAIL 退出後沒有繼續播 \(m.playing) \(at)→\(m.position)") }
            if app.books.first?.bookUrl != "bgread" { Smoke.note("FAIL 背景播放搶了書架第一個") }
            m.pause()
            await sleep(1)
            if hub.model !== m || VolumeKeys.paused { Smoke.note("FAIL 暫停後 \(hub.model == nil) 音量鍵 \(VolumeKeys.paused)") }
            if hub.open(ReaderTarget(book: m.book)) !== m { Smoke.note("FAIL 回播放頁重新載入了") }
            page = AnyView(AudioScreen(target: ReaderTarget(book: m.book)))
            m.toggle()
            m.sleep(minutes: nil, atEnd: true)
            await sleep(2)
            let i = m.index
            m.smokeEnd()
            await sleep(1)
            if m.playing || m.sleepAtEnd || m.index != i { Smoke.note("FAIL 播完這集沒有停") }
            if m.chapters.count > i + 1, app.books.first(where: { $0.id == m.book.id })?.durChapterIndex != i + 1 { Smoke.note("FAIL 沒記成下一集") }
            m.sleep(minutes: 15)
            await sleep(9)
            hub.stop()
            await sleep(1)
            if m.playing || hub.model != nil { Smoke.note("FAIL 按關閉沒有停") }
            Smoke.note("CAPSULE 集數 \(m.chapters.count) 起 \(at)")
            app.removeBook(Book(["bookUrl": "bgread", "origin": "x"]))
          }
          Smoke.report()
          return Smoke.note("DONE \(mode)")
        }
        if ["rss", "web", "webread", "editor", "transset", "voices2", "clone"].contains(mode) {
          switch mode {
          case "rss":
            _ = RssSource.add(RssSource.parse("[{\"sourceUrl\":\"http://127.0.0.1:8765/feed\",\"sourceName\":\"測試訂閱\"},{\"sourceUrl\":\"http://127.0.0.1:8765/feed2\",\"sourceName\":\"另一個\"}]"))
            app.tab = 2
            page = AnyView(HomeView())
            await sleep(5)
            Nav.push { RssArticles(s: RssSource.all[0]) }
          case "web":
            app.tab = 6
            page = AnyView(BrowserTab())
          case "webread":
            let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
            let para = String(repeating: "窗外下著雨，遠處傳來一陣腳步聲。", count: 8)
            web.loadHTMLString("<main><div class='reader-loading'>等待</div><article><p>\(para)</p><p>第二段</p><p hidden>不應帶回</p></article><aside><p>側欄</p></aside></main>", baseURL: nil)
            var displayed = ""
            for _ in 0..<30 {
              await sleep(0.1)
              displayed = (try? await web.evaluateJavaScript(BrowserRequest.paragraphs) as? String) ?? ""
              if !displayed.isEmpty { break }
            }
            if displayed != para + "\n第二段" { Smoke.note("FAIL 網頁正文辨識") }
            else { Smoke.note("WEB 可見段落辨識通過") }
            let pageURL = URL(string: "http://127.0.0.1:8765/chapter-ready")!
            web.load(URLRequest(url: pageURL))
            let result = await BrowserRequest.stableChapter(web, page: pageURL, title: "第一章")
            if result != String(repeating: "雨聲從遠處傳來。", count: 20) { Smoke.note("FAIL 網頁延遲載入") }
            else { Smoke.note("WEB 自動帶回延遲正文通過") }
            if BrowserRequest.onChapter(web, pageURL.appendingPathComponent("2")) { Smoke.note("FAIL 網頁章節核對") }
            _ = try await web.evaluateJavaScript("document.body.insertAdjacentHTML('beforeend', '<div>請先登入</div>'); true")
            if try await web.evaluateJavaScript(BrowserRequest.automaticParagraphs) is String { Smoke.note("FAIL 網頁登入提示應停留") }
            else { Smoke.note("WEB 登入提示停留通過") }
            let d = String(decoding: try await HTTP.data("http://127.0.0.1:8765/w/3.html").0, as: UTF8.self)
            let (b, l, i) = try await WebReader.book("http://127.0.0.1:8765/w/3.html", d)
            Smoke.note("WEB \(b.name) \(l.count) 章 第 \(i)")
            if l.count < 20 || i != 2 { Smoke.note("FAIL 網頁目錄") }
            var n = b
            n.durChapterIndex = i
            ChapterStore.saveToc(n, l)
            app.addBook(n)
            target = ReaderTarget(book: n)
          case "editor":
            app.importSources(String(decoding: try await HTTP.data("http://127.0.0.1:8765/source.json").0, as: UTF8.self))
            page = AnyView(SourceEditor(app.sources.first))
          case "transset": page = AnyView(MangaTranslateView())
          case "clone":
            page = AnyView(VoicesView())
            await sleep(2)
            VoiceCloneView.show { _ in }
          default: page = AnyView(MoreVoicesView())
          }
          await sleep(9)
          Smoke.report()
          return Smoke.note("DONE \(mode)")
        }
        if ["mangatr", "mangapad", "mangareal"].contains(mode) {
          let f = UIGraphicsImageRendererFormat()
          f.scale = 1
          // 上格：網點底，兩個直排氣泡貼在一起，一句話拆成兩格；下格：斜線底，氣泡外的直排字，一個橫排氣泡
          let i = UIGraphicsImageRenderer(size: CGSize(width: 900, height: 1300), format: f).image { c in
            let g = c.cgContext, serif = { (s: CGFloat) in UIFont(name: "HiraMinProN-W6", size: s) ?? .boldSystemFont(ofSize: s) }
            UIColor.white.setFill()
            c.fill(CGRect(x: 0, y: 0, width: 900, height: 1300))
            func frame(_ r: CGRect, _ v: CGFloat) {
              UIColor(white: v, alpha: 1).setFill()
              c.fill(r)
              UIColor.black.setStroke()
              g.setLineWidth(5)
              g.stroke(r)
            }
            frame(CGRect(x: 20, y: 20, width: 860, height: 620), 0.75)
            UIColor(white: 0.6, alpha: 1).setFill()
            for y in stride(from: 26, to: 634, by: 8) { for x in stride(from: 26, to: 874, by: 8) { g.fillEllipse(in: CGRect(x: x, y: y, width: 3, height: 3)) } }
            frame(CGRect(x: 20, y: 670, width: 860, height: 610), 0.88)
            g.saveGState()
            g.clip(to: CGRect(x: 23, y: 673, width: 854, height: 604))
            UIColor(white: 0.5, alpha: 1).setStroke()
            g.setLineWidth(3)
            for k in stride(from: -600, to: 900, by: 14) { g.strokeLineSegments(between: [CGPoint(x: k, y: 1278), CGPoint(x: k + 620, y: 672)]) }
            g.restoreGState()
            func bubble(_ r: CGRect) {
              let p = UIBezierPath(ovalIn: r)
              p.lineWidth = 5
              UIColor.white.setFill()
              UIColor.black.setStroke()
              p.fill()
              p.stroke()
            }
            func down(_ x: CGFloat, _ y: CGFloat, _ l: [String], _ s: CGFloat, line: Bool = false) {
              for (k, t) in l.enumerated() {
                for (n, ch) in t.enumerated() {
                  let p = CGPoint(x: x - CGFloat(k) * (s + 12), y: y + CGFloat(n) * (s + 4))
                  if line { (String(ch) as NSString).draw(at: p, withAttributes: [.font: serif(s), .strokeColor: UIColor.white, .strokeWidth: 26]) }
                  (String(ch) as NSString).draw(at: p, withAttributes: [.font: serif(s), .foregroundColor: UIColor.black])
                }
              }
            }
            bubble(CGRect(x: 600, y: 50, width: 250, height: 390))
            bubble(CGRect(x: 370, y: 90, width: 236, height: 340))
            down(740, 110, ["明日の朝", "早くから"], 40)
            down(505, 150, ["みんなで", "海へ行こう"], 40)
            down(770, 720, ["静かな夜だった"], 54, line: true)
            bubble(CGRect(x: 70, y: 860, width: 490, height: 280))
            ("一緒に海へ\n行きませんか？" as NSString).draw(at: CGPoint(x: 130, y: 930), withAttributes: [.font: serif(50), .foregroundColor: UIColor.black])
          }
          app.importSources(String(decoding: try await HTTP.data("http://127.0.0.1:8765/manga.json").0, as: UTF8.self))
          guard let s = app.sources.first(where: { $0.type == 2 }), let b = try await WebBook(s, on: .reader).search("漫").first else { return Smoke.note("FAIL 漫畫源") }
          for n in 1...4 where mode != "mangapad" || n == 1 { try i.pngData()!.write(to: Pictures.cacheDir.appendingPathComponent("http://127.0.0.1:8765/p/0/\(n).png|".md5)) }
          if mode == "mangareal" {
            // 真的漫畫：Pepper&Carrot by David Revoy（CC BY 4.0），只在測試時下載
            for (n, f) in ["ep01_Potion-of-Flight/low-res/ja_Pepper-and-Carrot_by-David-Revoy_E01P01.jpg", "ep06_The-Potion-Contest/low-res/ja_Pepper-and-Carrot_by-David-Revoy_E06P02.jpg", "ep06_The-Potion-Contest/low-res/en_Pepper-and-Carrot_by-David-Revoy_E06P02.jpg"].enumerated() {
              if let d = try? await HTTP.data("https://www.peppercarrot.com/0_sources/" + f).0, UIImage(data: d) != nil { try d.write(to: Pictures.cacheDir.appendingPathComponent("http://127.0.0.1:8765/p/0/\(n + 1).png|".md5)) } else { Smoke.note("FAIL 漫畫下載 \(f)") }
            }
          }
          app.addBook(b)
          MangaTrans.setActive(MangaTrans.google)
          Backup.set("mangaMode", mode != "mangapad" ? "ltr" : "curl_rtl")
          target = ReaderTarget(book: b)
          if mode == "mangapad" {
            await sleep(9)
            for k in 0..<4 {
              NotificationCenter.default.post(name: Smoke.turn, object: true)
              await sleep(3)
              Smoke.note("PAD \(k) 話 \(app.books[0].durChapterIndex) 頁 \(app.books[0].durChapterPos)")
            }
            if app.books[0].durChapterIndex == 0 { Smoke.note("FAIL 雙頁沒有接到下一話") }
          } else if mode == "mangareal" {
            await sleep(3)
            NotificationCenter.default.post(name: Smoke.menu, object: 9)
            for n in 1...3 {
              let u = "http://127.0.0.1:8765/p/0/\(n).png", t = MangaTranslator.shared
              for _ in 0..<60 where t.peek(b.bookUrl, u) == nil && t.error(b.bookUrl, u) == nil { await sleep(1) }
              Smoke.note("REAL \(n) \((t.peek(b.bookUrl, u) ?? []).map { "\($0.box.text)→\($0.text)（\($0.shape.count / 2) 點\($0.patch == nil ? "" : "、擦字")）" }) \(t.error(b.bookUrl, u) ?? "")")
              await sleep(8)
              NotificationCenter.default.post(name: Smoke.turn, object: true)
            }
          } else {
            await sleep(3)
            NotificationCenter.default.post(name: Smoke.menu, object: 9)
            let u = "http://127.0.0.1:8765/p/0/1.png", t = MangaTranslator.shared
            func wait(_ n: String) async -> Bool {
              let a = Date()
              for _ in 0..<90 where t.peek(b.bookUrl, u) == nil && t.error(b.bookUrl, u) == nil { await sleep(1) }
              let l = t.peek(b.bookUrl, u) ?? []
              Smoke.note("OCR \(n) \(Int(Date().timeIntervalSince(a))) 秒 \(l.map { "\($0.box.text)→\($0.text)" }) \(t.error(b.bookUrl, u) ?? "")")
              Smoke.note("OCR 形狀 \(l.map { "\($0.shape.count / 2) 點\($0.patch == nil ? "" : "、擦字")" })")
              return l.count == 4 && l.filter { $0.shape.count > 20 }.count == 3 && l.filter { $0.patch != nil }.count == 1
            }
            if await !wait("內建") {
              Prefs.shared.set("mangaOcrEngine", "manga_ocr")
              NotificationCenter.default.post(name: MangaTranslator.changed, object: nil)
              if await !wait("離線") { Smoke.note("FAIL 漫畫翻譯沒有結果") }
            }
            await sleep(1)
            Smoke.note("TRANS")
            await sleep(10)
            Sheet.show(0.5) { BubbleSheet(book: b.bookUrl, url: u, at: 0) }
            await sleep(6)
          }
          Smoke.report()
          return Smoke.note("DONE \(mode)")
        }
        if mode == "sniff" {
          let s = BookSource(["bookSourceUrl": "http://127.0.0.1:8765", "bookSourceName": "網頁聽書", "bookSourceType": 1, "ruleContent": ["content": "<js>result</js>", "sourceRegex": ".*\\.(mp3|m4a).*"]])
          app.sources = [s]
          var b = Book()
          b.name = "網頁聽書"
          b.bookUrl = "http://127.0.0.1:8765/xb"
          b.origin = s.url
          b.type = 1
          ChapterStore.saveToc(b, [BookChapter(title: "第一集", url: "http://127.0.0.1:8765/player,{webView:“true”}", index: 0)])
          app.addBook(b)
          target = ReaderTarget(book: b)
          for _ in 0..<20 where (MediaModel.latest?.position ?? 0) < 1 { await sleep(1) }
          let m = MediaModel.latest
          Smoke.note("SNIFF 位置 \(m?.position ?? -1) 錯=\(m?.error ?? "無")")
          if (m?.position ?? 0) < 1 { Smoke.note("FAIL 網頁聽書沒有播放") }
          Smoke.report()
          return Smoke.note("DONE sniff")
        }
        if mode == "engines" { return await engines() }
        if mode == "local" {
          let dir = FileManager.default.temporaryDirectory
          let txt = dir.appendingPathComponent("《本機測試》作者：某人.txt"), pdf = dir.appendingPathComponent("測試文件.pdf")
          let body = (1...3).map { n in "第\(n)章 測試\n" + (1...12).map { "　　這是第\($0)段，本機檔案的文字，縮排要照原樣。\n" }.joined() }.joined()
          try body.write(to: txt, atomically: true, encoding: .utf8)
          let page = CGRect(x: 0, y: 0, width: 400, height: 560)
          try UIGraphicsPDFRenderer(bounds: page).pdfData { c in
            for i in 1...3 {
              c.beginPage()
              ("PDF 第 \(i) 頁" as NSString).draw(at: CGPoint(x: 60, y: 80), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 40)])
            }
          }.write(to: pdf)
          await app.importBooks([txt, pdf])
          guard let a = app.books.first(where: { $0.name == "本機測試" }), let b = app.books.first(where: { LocalBook.isPDF($0) }) else { return Smoke.note("FAIL 匯入本機書") }
          if a.totalChapters != 3 { Smoke.note("FAIL TXT 拆章 \(a.totalChapters)") }
          Smoke.note("LOCAL \(a.author) \(a.totalChapters) 章")
          Prefs.shared.set("pageMode", "slide")
          target = ReaderTarget(book: a)
          await sleep(6)
          PDFScreen.setManga(b, false)
          target = nil
          await sleep(0.5)
          target = ReaderTarget(book: b)
          await sleep(6)
          Smoke.report()
          return Smoke.note("DONE local")
        }
        if mode == "aidokuhome" {
          app.tab = 1
          let site = JSON.parse(String(decoding: try await HTTP.data("http://127.0.0.1:8765/site.json").0, as: UTF8.self)) as? [String: [String: Any]] ?? [:]
          FakeSite.pages = site
          HTTP.session = HTTP.make(protocols: [FakeSite.self])
          let s = try Aidoku.install(try Data(contentsOf: try await file("sudu.aix")))
          UserDefaults.standard.set(s.origin, forKey: "exploreSource")
          app.aidoku = Aidoku.installed
          await sleep(8)
          let (l, _) = try await Aidoku.search(s, "斩神")
          app.addBook(l[0])
          target = ReaderTarget(book: l[0])
          // 這個書源有自己的請求頻率上限，可能要等一下
          for _ in 0..<40 where !Perf.entries.contains(where: { $0.name == "開書到看到字" }) { await sleep(0.6) }
          await sleep(2)
          if !Perf.entries.contains(where: { $0.name == "開書到看到字" }) { Smoke.note("FAIL Aidoku 小說沒有顯示") }
          Smoke.report()
          return Smoke.note("DONE \(mode)")
        }
        if mode.hasPrefix("aidoku") || mode == "sources" {
          app.tab = mode == "sources" ? 3 : 1
          let s = try Aidoku.install(try Data(contentsOf: try await file("bao.aix")))
          AidokuSettings(s.id).set("url", "http://127.0.0.1:8765")
          app.aidoku = Aidoku.installed
          if mode == "aidokuset" { page = AnyView(AidokuSettingsView(source: s)) }
          if mode == "sources" { app.importSources(String(decoding: try await HTTP.data("http://127.0.0.1:8765/source.json").0, as: UTF8.self)) }
          UserDefaults.standard.set(s.origin, forKey: "exploreSource")
          if mode == "aidokuread" {
            let (l, _) = try await Aidoku.search(s, "漫畫")
            Smoke.note("AIDOKU 搜尋 \(l.map(\.name))")
            app.addBook(l[0])
            Backup.set("mangaMode", "ltr")
            target = ReaderTarget(book: l[0])
            await sleep(5)
            NotificationCenter.default.post(name: Smoke.turn, object: true)
            await sleep(2)
            Smoke.note("AIDOKU 章 \(app.books[0].durChapterIndex) 頁 \(app.books[0].durChapterPos) 共 \(app.books[0].totalChapters)")
          } else { await sleep(6) }
          Smoke.report()
          return Smoke.note("DONE \(mode)")
        }
        if mode.hasPrefix("manga") {
          app.importSources(String(decoding: try await HTTP.data("http://127.0.0.1:8765/manga.json").0, as: UTF8.self))
          guard let s = app.sources.first(where: { $0.type == 2 }), let b = try await WebBook(s, on: .reader).search("漫").first else { return Smoke.note("FAIL 漫畫源") }
          app.books = []
          app.addBook(b)
          Backup.set("mangaMode", mode == "manga" ? "scroll" : "curl_rtl")
          target = ReaderTarget(book: b)
          await sleep(4)
          for i in 0..<12 {
            NotificationCenter.default.post(name: Smoke.turn, object: true)
            await sleep(1.1)
            let k = app.books[0]
            Smoke.note("MANGA \(i) 話 \(k.durChapterIndex) 頁 \(k.durChapterPos)")
          }
          if app.books[0].durChapterIndex == 0 { Smoke.note("FAIL 漫畫沒有接到下一話") }
          if mode == "manga" { NotificationCenter.default.post(name: Smoke.menu, object: 9) }
          NotificationCenter.default.post(name: Smoke.menu, object: 1)
          await sleep(6)
          Smoke.report()
          return Smoke.note("DONE \(mode)")
        }
        if mode == "mixaidoku" {
          app.tab = 1
          let before = app.sources
          app.sources = []
          let s = try Aidoku.install(try Data(contentsOf: try await file("bao.aix"))), w = Discover.wrap(s)
          AidokuSettings(s.id).set("url", "http://127.0.0.1:8765")
          app.aidoku = Aidoku.installed
          await Task { @MainActor in
            do {
              let f = try await Discover.kinds(w, refresh: true)
              Smoke.note("MIX \(f.count) \(f.prefix(8).map { "\($0.title)\($0.sections.map(\.rawValue))" })")
              guard let c = f.first(where: { $0.title == "戀愛" }), f.contains(where: { $0.sections.contains(.done) }) else { return Smoke.note("FAIL Aidoku 沒有分類或完結") }
              let l = try await Discover.books(c, page: 1)
              if l.isEmpty || l[0].origin != s.origin { Smoke.note("FAIL Aidoku 分類沒有書") }
            } catch { Smoke.note("FAIL 綜合發現 Aidoku：\(error.localizedDescription)") }
            for t in [DiscoverView.Tab.home, .category] {
              Nav.push { Page("綜合發現") { DiscoverView(start: t, type: 2) } }
              try? await Task.sleep(nanoseconds: 8_000_000_000)
            }
          }.value
          app.removeAidoku(s)
          app.sources = before
          Smoke.report()
          return Smoke.note("DONE mixaidoku")
        }
        if mode == "many" {
          // 書源很多時綜合發現不能卡
          // 從別頁返回時這個 task 會再跑一次
          if app.sources.contains(where: { $0.url == "源001" }) { return }
          let before = app.sources, had = app.books, t0 = Date()
          app.sources = []
          app.importSources(String(decoding: try await HTTP.data("http://127.0.0.1:8765/many.json").0, as: UTF8.self))
          var liked = Book(["name": "常看的書", "author": "某人", "kind": "玄幻", "bookUrl": "liked", "origin": "源007"])
          liked.lastReadTime = Date().timeIntervalSince1970 * 1000
          app.books = [liked]
          Smoke.note("MANY 書源 \(app.discoverSources.count)，匯入 \(Int(-t0.timeIntervalSinceNow * 1000)) 毫秒")
          await Task { @MainActor in
            var from = Date()
            @MainActor func stuck(_ n: String) {
              let l = Perf.entries.filter { $0.name == "畫面停住" && $0.at > from }.map(\.ms), all = -from.timeIntervalSinceNow * 1000
              Smoke.note("MANY \(n)：\(Int(all / 1000)) 秒裡停住 \(l.count) 次，共 \(Int(l.reduce(0, +))) 毫秒，最久 \(Int(l.max() ?? 0))，載入 \(DiscoverStore.shared.feeds.count) 個、失敗 \(DiscoverStore.shared.failed.count) 個")
              from = Date()
            }
            await sleep(3)
            from = Date()
            for (i, t) in DiscoverView.Tab.allCases.enumerated() {
              Nav.push { Page("綜合發現") { DiscoverView(start: t) } }
              await sleep(i == 0 ? 10 : 12)
              stuck(t.rawValue)
              if i == 0 { for k in 1...3 { await sleep(10); stuck("推薦之後 \(k)") } }
              Nav.pop()
              await sleep(1)
              from = Date()
            }
          }.value
          app.books = had
          app.sources = before
          app.saveSources()
          Smoke.report()
          return Smoke.note("DONE many")
        }
        if mode == "similar" {
          let before = app.sources
          app.sources = []
          app.importSources(String(decoding: try await HTTP.data("http://127.0.0.1:8765/discover.json").0, as: UTF8.self))
          let l = Discover.chosen(app.discoverSources, type: 0).filter { $0.url != "壞源" }, st = DiscoverStore.shared
          await st.load(l)
          guard let f = st.feeds["甲源"]?.first(where: { $0.title.hasPrefix("玄幻") }), var b = try? await st.books(f, page: 1).first else {
            app.sources = before
            app.saveSources()
            return Smoke.note("FAIL 甲源沒有書")
          }
          b.kind = "連載中,9.2,玄幻 熱血,162.5 万字,2026-11-20 10:11:12"
          detail = b
          await sleep(9)
          Smoke.note("SIMILAR \(Discover.info(b))")
          app.sources = before
          app.saveSources()
          Smoke.report()
          return Smoke.note("DONE similar")
        }
        if mode == "fanqie" {
          // 推入新頁後這個 task 會被取消，等待要放在外面
          Task { @MainActor in
          do {
          FanqieModel.site = "http://127.0.0.1:8765"
          let n = app.books
          let src = app.sources
          app.importSources(String(decoding: try await HTTP.data("http://127.0.0.1:8765/source.json").0, as: UTF8.self))
          Nav.push { FanqieView() }
          // 網頁元件第一次啟動很慢
          for _ in 0..<60 where FanqieModel.last?.qr != true { await sleep(0.5) }
          let qr = await FanqieModel.last?.qrImage()
          Smoke.note("FANQIE QR \(UIImage(data: qr ?? Data())?.size.width ?? 0)")
          if UIImage(data: qr ?? Data())?.size.width != 1216 { Smoke.note("FAIL 番茄 QR 碼拿不到") }
          if await FanqieModel.last?.saveQR() != true { Smoke.note("FAIL 番茄 QR 碼存不進相簿") }
          for _ in 0..<30 where FanqieModel.last?.phase != .list { await sleep(1) }
          guard let m = FanqieModel.last, m.phase == .list else { return Smoke.note("FAIL 番茄沒有列出書 \(String(describing: FanqieModel.last?.phase))") }
          Smoke.note("FANQIE \(m.books.count) 本，選了 \(m.picked.count)，\(m.books.first.map { "\($0.name) \($0.chapterTitle) \($0.id)" } ?? "")")
          await sleep(3)
          if m.web.url?.path != "/bookshelf" { Smoke.note("FAIL 番茄登入後沒回書架頁 \(String(describing: m.web.url))") }
          m.choose(["假資料夾"])
          await sleep(1.5)
          if m.picked.count != m.books.filter({ $0.group == "假資料夾" }).count { Smoke.note("FAIL 番茄資料夾 \(m.picked)") }
          Nav.close()
          await sleep(1.5)
          m.picked.formUnion(m.books.filter(\.onShelf).map(\.id))
          m.start()
          for _ in 0..<40 where m.phase != .done { await sleep(1) }
          let new = app.books.filter { b in !n.contains { $0.id == b.id } }
          Smoke.note("FANQIE 匯入 \(new.map { "\($0.name)@\($0.durChapterIndex)\($0.durChapterTitle)" })")
          if m.phase != .done || !m.status.values.contains(.missing) || !m.status.values.contains(where: { if case .added(_, true, _) = $0 { return true } else { return false } }) { Smoke.note("FAIL 番茄配對 \(m.status)") }
          await sleep(5)
          app.books = n
          app.sources = src
          await m.logout()
          Smoke.report()
          return Smoke.note("DONE fanqie")
          } catch { Smoke.note("FAIL 番茄 \(error)") }
          }
          return
        }
        if mode == "cover" {
          let before = app.sources
          app.sources = []
          app.importSources(String(decoding: try await HTTP.data("http://127.0.0.1:8765/discover.json").0, as: UTF8.self))
          var b = Book()
          (b.name, b.author, b.bookUrl, b.origin, b.originName) = ("沒標籤的書", "孤單作者", "http://127.0.0.1:8765/b?id=x", "甲源", "甲源")
          detail = b
          await sleep(10)
          CoverFinder.engines[0].url = "http://127.0.0.1:8765/imgs?q="
          var got = 0
          BookEditor.show(b) { _, _ in }
          await sleep(3)
          CoverFinder.show(b) { got = $0.count }
          await sleep(6)
          Nav.close()
          await sleep(2)
          CoverFinder.show(b, web: true) { got = $0.count }
          await sleep(5)
          await CoverFinder.press?()
          await sleep(4)
          if got < 1000 { Smoke.note("FAIL 長按圖片沒有存成封面 \(got)") }
          app.sources = before
          app.saveSources()
          Smoke.report()
          return Smoke.note("DONE cover")
        }
        if mode.hasPrefix("discover") {
          // 從別頁返回時這個 task 會再跑一次，不能把畫面重設
          if app.sources.contains(where: { $0.url == "甲源" }), app.tab == 1 { return }
          app.sources = []
          if mode == "discovertap" { app.aidoku = [] }
          app.importSources(String(decoding: try await HTTP.data("http://127.0.0.1:8765/discover.json").0, as: UTF8.self))
          UserDefaults.standard.set("甲源", forKey: "exploreSource")
          UserDefaults.standard.set(false, forKey: "exploreMixed")
          Discover.block(Discover.blocked, false)
          app.tab = 1
          await sleep(4)
          if mode == "discovertap" { return }
          let l = Discover.chosen(app.exploreSources, type: 0), st = DiscoverStore.shared, before = app.books
          var liked = Book()
          liked.name = "常看的書"
          liked.author = "某人"
          liked.kind = "玄幻"
          liked.bookUrl = "liked"
          liked.lastReadTime = Date().timeIntervalSince1970 * 1000
          app.books = [liked]
          // 蓋上新頁面後這個 task 會被取消，等待要放在自己的 Task 裡
          await Task { @MainActor in for t in DiscoverView.Tab.allCases {
            Nav.push { Page("綜合發現") { DiscoverView(start: t) } }
            try? await Task.sleep(nanoseconds: 7_000_000_000)
            if t == .home {
              Smoke.note("DISCOVER \(l.map { "\($0.name) \(st.feeds[$0.url]?.count ?? -1)" }) 失敗=\(st.failed)")
              if l.count != 3 || (st.feeds["甲源"]?.count ?? 0) < 8 || st.feeds["乙源"] == nil || st.failed["壞源"] == nil { Smoke.note("FAIL 綜合發現載入不對") }
            }
          }
          Discover.block(["乙源"], true)
          if Discover.chosen(app.exploreSources, type: 0).count != 2 { Smoke.note("FAIL 關掉的書源還在") }
          Nav.push { DiscoverSettings() }
          try? await Task.sleep(nanoseconds: 7_000_000_000)
          Discover.block(["乙源"], false)
          }.value
          app.books = before
          app.sources = []
          app.saveSources()
          await Task { try? await Task.sleep(nanoseconds: 500_000_000) }.value
          Smoke.report()
          return Smoke.note("DONE discover")
        }
        let d = try await HTTP.data("http://127.0.0.1:8765/source.json").0
        app.importSources(String(decoding: d, as: UTF8.self))
        guard let s = app.sources.first else { return Smoke.note("FAIL 沒有書源") }
        if mode.hasPrefix("photo") {
          let f = UIGraphicsImageRendererFormat()
          f.scale = 1
          let pic = UIGraphicsImageRenderer(size: CGSize(width: 900, height: 1600), format: f).pngData { c in
            for i in 0..<16 { for j in 0..<9 {
              UIColor(hue: CGFloat(i) / 20 + 0.05, saturation: 0.55, brightness: (i + j) % 2 == 0 ? 0.85 : 0.6, alpha: 1).setFill()
              c.fill(CGRect(x: j * 100, y: i * 100, width: 100, height: 100))
            } }
          }
          let night = mode == "photoscroll"
          Prefs.shared.merge(["pageMode": night ? "scroll" : "curl", "readerFollowApp": false, "readerNightMode": night])
          try Backdrop.add(pic, night)
          var k = Backdrop.look(night) ?? Backdrop.Look()
          k.mask = 0.5
          if night { k.blur = 12 }
          Backdrop.save(k, night)
          ReaderTheme.pick(night ? ReaderTheme.imageNight : ReaderTheme.imageDay, night: night)
          guard let b = try await WebBook(s, on: .reader).search("測試").first else { return Smoke.note("FAIL 搜尋") }
          app.addBook(b)
          target = ReaderTarget(book: b)
          await sleep(6)
          NotificationCenter.default.post(name: Smoke.turn, object: true)
          await sleep(3)
          let t = ReaderTheme.of(night ? ReaderTheme.nightId : ReaderTheme.dayId)
          Smoke.note("PHOTO \(mode) \(t.name) 底 \(t.bg.hex) 字 \(t.fg.hex)")
          if t.look != k { Smoke.note("FAIL 圖片背景沒有套用") }
          ReaderColors.show(night)
          await sleep(6)
          Backdrop.remove(night)
          if Backdrop.look(night) != nil || ReaderTheme.of(night ? ReaderTheme.nightId : ReaderTheme.dayId).look != nil { Smoke.note("FAIL 圖片背景移不掉") }
          ReaderTheme.pick(night ? ReaderTheme.night[0] : ReaderTheme.day[0], night: night)
          Smoke.report()
          return Smoke.note("DONE \(mode)")
        }
        if mode == "companion" {
          Prefs.shared.merge(["pageMode": "slide", "readerFollowApp": false, "readerNightMode": false, "ttsAiProviderId": "_custom", "ttsAiBaseUrl": "http://127.0.0.1:8765/v1", "ttsAiModel": "mock", "companionOK": false])
          guard var b = try await WebBook(s, on: .reader).search("測試").first else { return Smoke.note("FAIL 搜尋") }
          b.durChapterIndex = 18
          Companion.clear(b)
          Task { @MainActor in
            await sleep(9)
            NotificationCenter.default.post(name: Smoke.menu, object: 1)
            await sleep(3)
            NotificationCenter.default.post(name: Smoke.menu, object: 6)
            await sleep(4)
            Prefs.shared.set("companionOK", true)
            guard let m = CompanionModel.current else { return Smoke.note("FAIL 多閱沒有開") }
            Smoke.note("DUOYUE 第 \(m.span.chapter + 1) 章 看過 \(m.span.partial.count) 字 從 \(m.from) 要問 \(Companion.cost(m.span, from: m.from)) 次")
            m.make()
            for _ in 0..<40 where m.step != nil { await sleep(1) }
            if !m.recap.hasPrefix("【一句話】") { Smoke.note("FAIL 前情提要 \(m.recap) \(m.error ?? "")") }
            if Companion.cost(m.span, from: m.from) > 2 { Smoke.note("FAIL 筆記沒有存下來") }
            await sleep(4)
            Nav.close()
            await sleep(1)
            m.ask("那個護衛是誰？")
            CompanionView.show(m.span, ask: true)
            for _ in 0..<30 where m.thinking { await sleep(1) }
            if m.turns.last?.sources.count != 2 || m.turns.last?.text.contains("think") != false { Smoke.note("FAIL 問多閱 \(m.turns.last?.text ?? "") \(m.turns.last?.sources.count ?? 0)") }
            await sleep(5)
            Prefs.shared.merge(["ttsAiProviderId": "", "ttsAiBaseUrl": "", "ttsAiModel": ""])
            Smoke.report()
            Smoke.note("DONE companion")
          }
          target = ReaderTarget(book: b)
          return
        }
        if mode == "bubble" {
          Prefs.shared.merge(["pageMode": "slide", "readerFollowApp": false, "readerNightMode": false, BubbleStyle.key: ["shape": "tail", "fill": 0.9, "color": 0xFFE07A5F] as [String: Any]])
          guard var b = try await WebBook(s, on: .reader).search("測試").first else { return Smoke.note("FAIL 搜尋") }
          b.durChapterIndex = 39
          target = ReaderTarget(book: b)
          await sleep(8)
          let png = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300)).pngData { c in
            UIColor(red: 0.55, green: 0.75, blue: 0.95, alpha: 1).setFill()
            c.cgContext.fillEllipse(in: CGRect(x: 0, y: 0, width: 400, height: 300))
          }
          var k = BubbleStyle.saved
          if k.shape != .tail { Smoke.note("FAIL 氣泡設定沒有存") }
          try BubbleArt.add(png, &k)
          k.color = nil
          Prefs.shared.set(BubbleStyle.key, k.dict)
          if BubbleStyle.saved.shape != .image || abs(k.aspect - 4 / 3) > 0.02 { Smoke.note("FAIL 自訂氣泡圖片 \(k.dict)") }
          await sleep(3)
          BubbleEditor.show(ReaderTheme.of(0))
          await sleep(5)
          try? FileManager.default.removeItem(at: k.url)
          if BubbleStyle.saved.shape != .pill { Smoke.note("FAIL 圖不見了要還原成膠囊") }
          Prefs.shared.set(BubbleStyle.key, nil)
          Smoke.report()
          return Smoke.note("DONE bubble")
        }
        if mode == "explore" {
          UserDefaults.standard.set(s.url, forKey: "exploreSource")
          app.tab = 1
          await sleep(6)
          return Smoke.report()
        }
        if mode.hasPrefix("speak") { Prefs.shared.merge(["pageMode": "slide", "ttsRoleMode": true, "ttsVoice": ""]) }
        if mode.hasPrefix("read-") {
          let p = mode.dropFirst(5).split(separator: "-").map(String.init)
          Prefs.shared.merge(["pageMode": p[0], "readerFollowApp": false, "readerNightMode": p.contains("dark")])
        }
        let l = try await WebBook(s, on: .reader).search("測試")
        Smoke.note("SEARCH \(l.count) \(l.first?.name ?? "")")
        guard let b = l.first else { return Smoke.report() }
        if mode == "detail" {
          detail = b
          await sleep(4)
          return Smoke.report()
        }
        app.addBook(b)
        target = ReaderTarget(book: b)
        await sleep(4)
        if mode.hasPrefix("speak") {
          let a = ReadAloud.shared
          NotificationCenter.default.post(name: Smoke.menu, object: 5)
          await sleep(4)
          Smoke.note("SPEAK \(a.active) 停=\(a.paused) 句 \(a.index)/\(a.lines.count) 錯=\(a.error ?? "無")")
          if !a.active || a.lines.isEmpty { Smoke.note("FAIL 朗讀沒有開始") }
          if mode != "speak" {
            if mode.hasSuffix("cast") { Nav.push { RoleCastView() } } else {
              ListenPage.open(fromReader: true)
              await sleep(1.5)
              Smoke.note("SPEAK 頁面句子 \(a.sentence)")
              if mode.hasSuffix("sheet") {
                Prefs.shared.set("ttsBoost", 2.0)
                a.applyBoost()
                ListenSheet.show(inPage: true)
                let f = FileManager.default.temporaryDirectory.appendingPathComponent("boost.caf"), u = AVSpeechUtterance(string: "測試放大音量。")
                do {
                  try await SystemClip.render(u, to: f)
                  Smoke.note("BOOST 系統語音可放大 \(Loudness.file(f, 2) != nil)")
                } catch { Smoke.note("BOOST 這台不能錄：\(error.localizedDescription)") }
                await sleep(3)
                Smoke.note("BOOST 朗讀 \(a.active) 句 \(a.index) 錯=\(a.error ?? "無")")
                Prefs.shared.set("ttsBoost", 1.0)
              }
              if mode.hasSuffix("pick") { VoicePicker.show() }
            }
            await sleep(9)
            return Smoke.note("DONE \(mode)")
          }
          let n = a.index
          for _ in 0..<6 {
            a.smokeNext()
            await sleep(0.2)
          }
          if a.index < n + 6 { Smoke.note("FAIL 朗讀沒有往下 \(a.index)") }
          let ch = a.chapter
          a.jump(ch + 1)
          await sleep(3)
          Smoke.note("SPEAK 章 \(a.chapter) 句 \(a.index)/\(a.lines.count)")
          if a.chapter != ch + 1 || a.lines.isEmpty { Smoke.note("FAIL 朗讀換章") }
          await sleep(2)
          a.stop()
          await sleep(1)
          Nav.push { VoicesView() }
          await sleep(3)
          do { Smoke.note("EDGE \(try await EdgeTTS.synthesize("測試一下聲音。", "zh-TW-HsiaoChenNeural").count) 位元組") } catch { Smoke.note("EDGE 沒成功：\(error.localizedDescription)") }
          Smoke.report()
          return Smoke.note("DONE speak")
        }
        if mode.hasPrefix("read-") {
          for i in 0..<4 {
            NotificationCenter.default.post(name: Smoke.turn, object: true)
            await sleep(0.8)
            Smoke.note("TURN \(mode) \(i) 章 \(app.books[0].durChapterIndex) 位置 \(app.books[0].durChapterPos)")
          }
          // 模擬器很慢時，連續翻頁的位置要等動畫停了才會記下
          for _ in 0..<10 where app.books[0].durChapterIndex == 0 && app.books[0].durChapterPos == 0 { await sleep(0.3) }
          if app.books[0].durChapterIndex == 0, app.books[0].durChapterPos == 0 { Smoke.note("FAIL \(mode) 沒有翻動") }
          let n = mode.contains("cover") ? 3 : mode.contains("none") ? 4 : mode.contains("scroll") ? 1 : 2
          NotificationCenter.default.post(name: Smoke.menu, object: n)
          await sleep(6)
          Smoke.report()
          return Smoke.note("DONE \(mode)")
        }
        if mode == "ads" {
          await Task { @MainActor in
            let t0 = Date(), ads = AdBlocker.shared, tab = WebTab(), page = "http://127.0.0.1:8765/ads.html"
            @MainActor func wait(_ s: Double, _ f: () -> Bool) async { for _ in 0..<Int(s * 5) where !f() { try? await Task.sleep(nanoseconds: 200_000_000) } }
            @MainActor func look() async -> String {
              tab.open(page)
              try? await Task.sleep(nanoseconds: 2_500_000_000)
              return (try? await tab.web.evaluateJavaScript("['ok','box','mine'].map(function(x){return getComputedStyle(document.getElementById(x)).display}).join()+','+window.adjs") as? String) ?? "?"
            }
            Overlay.window?.insertSubview(tab.web, at: 0)
            tab.web.frame = CGRect(x: 0, y: 0, width: 300, height: 500)
            await wait(60) { !ads.rules.isEmpty }
            Smoke.note(String(format: "ADS 內建 %d 條，%.1f 秒", AdList.all[0].count, Date().timeIntervalSince(t0)))
            let a = await look()
            if let x = try? AdList.add("http://127.0.0.1:8765/ads.txt") { ads.update([x.id]) }
            await wait(20) { ads.rules.count == 2 }
            let b = await look()
            WebData.setAds(page, allowed: true)
            let c = await look()
            WebData.setAds(page, allowed: false)
            Smoke.note("ADS \(a) | \(b) | \(c)")
            if a != "block,none,block,undefined" || b != "block,none,none,undefined" || c != "block,block,block,1" { Smoke.note("FAIL 去廣告結果不對") }
            tab.web.removeFromSuperview()
            Nav.push { BrowserSettings() }
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if let x = AdList.all.first(where: \.custom) { ads.remove(x.id) }
          }.value
          return Smoke.note("DONE ads")
        }
        if mode == "txtdl" {
          Nav.push { WebBrowserView(url: "http://127.0.0.1:8765/dl.txt") }
          // 開新頁面會取消這個工作，等待要放在外面的 Task
          await Task { @MainActor in
            for _ in 0..<15 where !AppState.shared.books.contains(where: { $0.name.contains("下載測試") }) { try? await Task.sleep(nanoseconds: 1_000_000_000) }
          }.value
          guard let b = app.books.first(where: { $0.name.contains("下載測試") }) else { return Smoke.note("FAIL 網頁下載沒有匯入") }
          Smoke.note("TXTDL \(b.name) \(b.totalChapters)")
          app.removeBook(b)
          return Smoke.note("DONE txtdl")
        }
        if mode.hasPrefix("search") {
          app.importSources(String(decoding: try await HTTP.data("http://127.0.0.1:8765/search.json").0, as: UTF8.self))
          Nav.push { SearchView(initial: "鬥羅") }
          await sleep(12)
          return Smoke.note("DONE search")
        }
        if mode == "font" {
          Prefs.shared.set("customFonts", [["family": "userfont_1", "name": "備份來的字體", "file": "1.ttf"]])
          // 模擬器讀得到電腦上的檔案；這個字體 iOS 沒有
          let f = try CustomFonts.add(URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Arial Unicode.ttf"))
          Prefs.shared.set("readerFont", f.family)
          await sleep(2)
          if CustomFonts.usable("userfont_1") != nil || CustomFonts.usable(f.family) == nil { Smoke.note("FAIL 字體狀態不對") }
          await sleep(3)
          Prefs.shared.set("appFont", f.family)
          Nav.push { FontView() }
          await sleep(4)
          let s = BookSource(["bookSourceUrl": "http://a.test", "bookSourceName": "聽", "bookSourceType": 1])
          app.sources.append(s)
          let now = Int(Date().timeIntervalSince1970 * 1000)
          ReadingStats.shared.merge(["names": ["http://a.test/1": ["舊紀錄的聽書", "某人", "", "http://a.test"], "http://a.test/2": ["新紀錄的漫畫", "某人", "", "http://b.test", "2"]], "last": ["http://a.test/1": now, "http://a.test/2": now]])
          Nav.push { HistoryView() }
          let to = FileManager.default.temporaryDirectory.appendingPathComponent("v4.mp3")
          let c = try await Task.detached { try await IPv4.download("http://127.0.0.1:8765/a.mp3", [:], to: to) }.value, n = (try? Data(contentsOf: to).count) ?? 0
          Smoke.note("IPV4 \(c) \(n)")
          if c != 200 || n < 1000 { Smoke.note("FAIL IPv4 下載") }
          await sleep(5)
          Prefs.shared.merge(["appFont": "", "readerFont": ""])
          return Smoke.note("DONE font")
        }
        if mode == "curltap" { return Prefs.shared.merge(["pageMode": "curl"]) }
        if mode == "curlback" {
          Prefs.shared.merge(["pageMode": "curl", "readerFollowApp": false, "readerNightMode": true])
          await sleep(2)
          for i in 0..<4 {
            Overlay.window?.layer.speed = i == 1 ? 0.08 : 1
            NotificationCenter.default.post(name: Smoke.turn, object: i != 3)
            await sleep(i == 1 ? 8 : 1.6)
            Smoke.note("CURL \(i) 位置 \(app.books[0].durChapterPos)")
          }
          return Smoke.note("DONE curlback")
        }
        for i in 0..<14 {
          NotificationCenter.default.post(name: Smoke.turn, object: i < 10)
          await sleep(1.1)
          let k = app.books.first
          Smoke.note("TURN \(i) 章 \(k?.durChapterIndex ?? -1) 位置 \(k?.durChapterPos ?? -1)")
        }
        Smoke.report()
        Smoke.note("DONE")
      } catch { Smoke.note("FAIL \(error)") }
    }
  }
#endif
