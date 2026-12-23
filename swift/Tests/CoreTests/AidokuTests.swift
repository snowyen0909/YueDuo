import CoreGraphics
import XCTest

@testable import YueduoCore

final class AidokuTests: XCTestCase {
  static let fixtures = (0..<4).reduce(URL(fileURLWithPath: #filePath)) { u, _ in u.deletingLastPathComponent() }.appendingPathComponent("test/fixtures/aidoku")
  static let requests = Locked<[URLRequest]>([])

  override class func setUp() {
    Paths.root = FileManager.default.temporaryDirectory.appendingPathComponent("yueduo-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: Paths.root, withIntermediateDirectories: true)
    Pictures.cacheDir = Paths.dir("cache")
    HTTP.session = HTTP.make(protocols: [Stub.self])
  }

  func aix(_ n: String) throws -> Data { try Data(contentsOf: Self.fixtures.appendingPathComponent(n)) }
  static func last() -> String { requests.with { $0.last?.url?.absoluteString ?? "" } }

  /// 包子漫畫的假網站
  func baozi() {
    let base = "https://www.webmota.com"
    let search = (1...3).map {
      """
      <div class="comics-card"><a class="comics-card__poster" href="/comic/manga\($0)">
      <amp-img noloading src="https://static.baozimh.com/cover/m\($0).jpg?w=285"></amp-img></a>
      <a class="comics-card__info" href="/comic/manga\($0)"><div class="comics-card__title"><h3>漫畫 \($0) 號</h3></div></a></div>
      """
    }.joined()
    let toc = (1...5).map { "<div><a class=\"comics-chapters__item\" href=\"/user/page_direct?comic_id=manga1&section_slot=0&chapter_slot=\($0 - 1)\"><span>第\($0)話 標題\($0)</span></a></div>" }.joined()
    let manga = """
      <html><head><meta name="og:image" content="https://static.baozimh.com/cover/m1.jpg?x=1"><meta name="og:novel:book_name" content="測試漫畫">
      <meta name="og:novel:author" content="作者甲,作者甲, 作者乙"><meta name="og:description" content="《測試漫畫》全集，這是一部測試用的漫畫。">
      <meta name="og:novel:status" content="連載中"></head><body>
      <div class="tag-list"><span class="tag">連載中</span><span class="tag">日本</span><span class="tag">熱血</span></div>
      <div class="section-title">最新章節</div><div><div class="section-title">章節目錄</div><div class="pure-g" id="chapter-items">\(toc)</div></div></body></html>
      """
    let pages = (1...4).map { "<amp-img class=\"comic-contain__item\" data-src=\"https://s1.bzcdn.net/scomic/manga1/0/\($0).jpg\"></amp-img>" }.joined()
    _ = base
    Stub.handler = { r in
      Self.requests.with { $0.append(r) }
      let p = r.url!.path, h = ["Content-Type": "text/html; charset=utf-8"]
      if p == "/search" { return (200, h, Data(search.utf8)) }
      if p.hasPrefix("/api/bzmhq/amp_comic_list") {
        return (200, [:], Data(#"{"items":[{"comic_id":"a1","topic_img":"a1.jpg","name":"熱門一"},{"comic_id":"a2","topic_img":"a2.jpg","name":"熱門二"}],"next":"more"}"#.utf8))
      }
      if p.hasPrefix("/comic/") { return (200, h, Data(manga.utf8)) }
      if p == "/user/page_direct" { return (200, h, Data(pages.utf8)) }
      return (404, [:], Data())
    }
  }

  func testMangaSource() async throws {
    baozi()
    let s = try Aidoku.install(try aix("zh.baozimanhua-v7.aix"))
    XCTAssertEqual(s.name, "包子漫畫")
    let (l, _) = try await Aidoku.search(s, "海賊")
    XCTAssertTrue(Self.last().hasPrefix("https://www.webmota.com/search?q="), Self.last())
    XCTAssertEqual(l.map(\.name), ["漫畫 1 號", "漫畫 2 號", "漫畫 3 號"])
    XCTAssertEqual(l[0].coverUrl, "https://static.baozimh.com/cover/m1.jpg")
    XCTAssertEqual(l[0].type, 2)
    XCTAssertEqual(Aidoku.key(l[0]), "manga1")

    let (b, toc) = try await Aidoku.toc(l[0])
    XCTAssertEqual(b.name, "測試漫畫")
    XCTAssertEqual(b.author, "作者甲, 作者乙")
    XCTAssertEqual(b.kind, "連載中,日本,熱血")
    XCTAssertEqual(b.intro, "這是一部測試用的漫畫。")
    XCTAssertEqual(toc.map(\.title).first, "第1話 標題1")
    XCTAssertEqual(toc.count, 5)
    XCTAssertEqual(Aidoku.manga(b).viewer, 2)
    guard case .images(let p) = try await ChapterStore.shared.manga(b, nil, toc, 0, on: .reader) else { return XCTFail("應該是圖片") }
    XCTAssertEqual(p.count, 4)
    XCTAssertEqual(p[0].url, "https://s1.baozimh.com/scomic/manga1/0/1.jpg")
    XCTAssertEqual(p[0].headers["Referer"], "https://www.webmota.com")
    XCTAssertEqual(ImageRef(line: p[0].line), p[0])

    // 不打字就是全部，可以加篩選
    let (all, more) = try await Aidoku.search(s, "")
    XCTAssertEqual(all.map(\.name), ["熱門一", "熱門二"])
    XCTAssertTrue(more)
    let f = Aidoku.filters(s)
    XCTAssertEqual(f.map(\.title), ["地區", "狀態", "類型", "字母"])
    _ = try await Aidoku.search(s, "", filters: [.select(f[0].id, f[0].value(2))])
    XCTAssertTrue(Self.last().contains("region=jp"), Self.last())

    // 網址設定
    let set = AidokuSettings(s.id)
    set.set("url", "https://tw.baozimh.com")
    _ = try await Aidoku.search(s, "x")
    XCTAssertTrue(Self.last().hasPrefix("https://tw.baozimh.com/search"), Self.last())
    set.set("url", nil)

    // 備份與還原
    set.set("n", 3)
    set.set("d", 1.0)
    set.set("b", true)
    set.set("l", ["甲"])
    set.set("x", Data([1, 2]))
    Aidoku.repos = ["https://example.com/index.min.json"]
    let bak = try XCTUnwrap(JSON.parse(JSON.string(Aidoku.backup())) as? [String: Any])
    Aidoku.uninstall(s)
    Aidoku.repos = []
    for k in ["n", "d", "b", "l", "x"] { set.set(k, nil) }
    XCTAssertTrue(Aidoku.installed.isEmpty)
    XCTAssertEqual(Aidoku.restore(bak), 1)
    XCTAssertEqual(Aidoku.installed.first?.id, "zh.baozimanhua")
    XCTAssertEqual(Aidoku.repos.count, 1)
    XCTAssertEqual(set.get("n") as? Int, 3)
    XCTAssertEqual(set.get("d") as? Double, 1)
    XCTAssertEqual(set.get("b") as? Bool, true)
    XCTAssertEqual(set.get("l") as? [String], ["甲"])
    XCTAssertEqual(set.get("x") as? Data, Data([1, 2]))
    Aidoku.uninstall(s)
    Aidoku.repos = []
  }

  static func gunzip(_ d: Data) throws -> Data {
    var i = 10
    if d[3] & 8 != 0 { while d[i] != 0 { i += 1 }; i += 1 }
    return try (d.subdata(in: i..<(d.count - 8)) as NSData).decompressed(using: .zlib) as Data
  }

  func testNovelSourceHomeAndChallenge() async throws {
    let site = try XCTUnwrap(JSON.parse(String(decoding: try Self.gunzip(try aix("suduguu_site.json.gz")), as: UTF8.self)) as? [String: [String: Any]])
    let blocked = Locked(false), uas = Locked<[String]>([])
    Stub.handler = { r in
      uas.with { $0.append(r.value(forHTTPHeaderField: "User-Agent") ?? "") }
      if blocked.with({ $0 }) { return (403, ["cf-mitigated": "challenge", "Content-Type": "text/html"], Data("<title>Just a moment...</title>".utf8)) }
      let u = r.url!.absoluteString
      guard let h = site[u] ?? site[URLText.decode(u)] else { return (404, [:], Data()) }
      return ((h["status"] as? NSNumber)?.intValue ?? 200, ["Content-Type": h["type"] as? String ?? "text/html; charset=utf-8"], Data((h["body"] as? String ?? "").utf8))
    }
    let s = try Aidoku.install(try aix("zh.suduguu-v1.aix"))
    XCTAssertTrue(s.novel)
    let partials = Locked(0)
    let home = try await Aidoku.runtime(s.id).home { _ in partials.with { $0 += 1 } }
    XCTAssertGreaterThan(partials.with { $0 }, 0)
    XCTAssertEqual(home.map(\.title), ["排行榜", "完结小说", "最新更新"])
    XCTAssertTrue(home.allSatisfy { $0.kind == 2 && $0.links.count == 10 && $0.listing != nil })
    let ls = try await Aidoku.listings(s)
    XCTAssertEqual(ls.count, 3)

    let (l, _) = try await Aidoku.search(s, "斩神")
    XCTAssertEqual(l.count, 4)
    XCTAssertEqual(l.first?.type, 0)
    let (b, toc) = try await Aidoku.toc(try XCTUnwrap(l.first))
    XCTAssertGreaterThan(toc.count, 2000)
    XCTAssertTrue(toc[0].title.contains("第1章"))
    let c = try await ChapterStore.shared.content(b, nil, toc, 0, on: .reader)
    XCTAssertEqual(c.first, .text("測試段落 168564.html-1，這是示範文字。"))
    XCTAssertTrue(c.contains { if case .text(let t) = $0 { return t.hasPrefix("測試段落 168564-4.html") } else { return false } }, "分頁的章節要接起來")
    // 用漫畫閱讀器打開時認得出是小說
    guard case .text = try await ChapterStore.shared.manga(b, nil, toc, 0, on: .reader) else { return XCTFail("應該是文字") }

    // 真人驗證：使用者通過後自動重送，之後沿用同一個 UA
    blocked.with { $0 = true }
    let asked = Locked(0)
    host.solveChallenge = { _, _ in
      asked.with { $0 += 1 }
      blocked.with { $0 = false }
      return true
    }
    let again = try await Aidoku.search(s, "斩神")
    XCTAssertEqual(again.0.count, 4)
    XCTAssertEqual(asked.with { $0 }, 1)
    XCTAssertNotNil(VerifiedHosts.ua("https://www.suduguu.com/x"))
    // 沒通過只問一次；背景工作不問
    blocked.with { $0 = true }
    host.solveChallenge = { _, _ in
      asked.with { $0 += 1 }
      return false
    }
    do {
      _ = try await Aidoku.search(s, "斩神")
      XCTFail("應該要丟出驗證")
    } catch { XCTAssertTrue(error is AidokuChallenge, "\(error)") }
    XCTAssertEqual(asked.with { $0 }, 2)
    do {
      _ = try await AidokuRuntime.$quiet.withValue(true) { try await Aidoku.search(s, "斩神") }
      XCTFail("應該要丟出驗證")
    } catch { XCTAssertTrue(error is AidokuChallenge) }
    XCTAssertEqual(asked.with { $0 }, 2)

    // 登入狀態
    blocked.with { $0 = false }
    let basic: [String: Any] = ["method": "basic", "key": "login"], web: [String: Any] = ["method": "web", "key": "web", "localStorageKeys": ["auth"]]
    let ok = try await Aidoku.basicLogin(s, basic, "reader", "pw")
    XCTAssertTrue(ok)
    XCTAssertEqual(Aidoku.loginName(s, basic), "reader")
    try await Aidoku.logout(s, basic)
    XCTAssertNil(Aidoku.loginName(s, basic))
    let ok2 = try await Aidoku.webLogin(s, web, ["sid": "abc"], ["auth": "t"])
    XCTAssertTrue(ok2)
    XCTAssertEqual(Aidoku.loginName(s, web), "")
    XCTAssertEqual(AidokuSettings(s.id).get("web.values") as? [String], ["abc"])
    Aidoku.uninstall(s)
  }

  static func image(_ w: Int, _ h: Int, _ f: (CGContext) -> Void) -> CGImage {
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.translateBy(x: 0, y: CGFloat(h))
    c.scaleBy(x: 1, y: -1)
    f(c)
    return c.makeImage()!
  }
  static func red(_ i: CGImage, _ x: Int, _ y: Int) -> Int {
    var p = [UInt8](repeating: 0, count: 4)
    let c = CGContext(data: &p, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.draw(i, in: CGRect(x: -x, y: y - i.height + 1, width: i.width, height: i.height))
    return Int(p[0])
  }

  /// 少年 Jump+：4×4 切片打亂，書源用 canvas 重組
  func testDescramble() async throws {
    let s = try Aidoku.install(try aix("ja.shonenjumpplus-v2.aix"))
    let src = Self.image(64, 64) { c in
      for e in 0..<16 {
        c.setFillColor(CGColor(srgbRed: CGFloat(e * 15) / 255, green: 0, blue: 0, alpha: 1))
        c.fill(CGRect(x: e % 4 * 16, y: e / 4 * 16, width: 16, height: 16))
      }
    }
    XCTAssertEqual(Self.red(src, 24, 8), 15, accuracy: 1)
    let png = try XCTUnwrap(AidokuRuntime.encode(src, "public.png"))
    let rt = try await Aidoku.runtime(s.id)
    let o = try await rt.process(png, code: 200, headers: [:], url: "https://cdn-ak-img.shonenjumpplus.com/public/page/1.jpg", request: [:], context: ["width": "64", "height": "64"])
    XCTAssertEqual([o.width, o.height], [64, 64])
    for e in 0..<16 {
      let d = e % 4 * 4 + e / 4
      XCTAssertEqual(Self.red(o, d % 4 * 16 + 8, d / 4 * 16 + 8), e * 15, accuracy: 6, "第 \(e) 格")
    }
    XCTAssertEqual(Aidoku.settings(s).map { JSON.text($0["type"]) }, ["header", "switch", "header", "login"])
    Aidoku.uninstall(s)
  }

  func testLongPictureSlices() throws {
    let i = Self.image(300, 9000) { c in
      c.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
      c.fill(CGRect(x: 0, y: 8000, width: 300, height: 1000))
    }
    let p = try XCTUnwrap(Pictures.decode(try XCTUnwrap(AidokuRuntime.encode(i, "public.png")), maxWidth: 1000))
    XCTAssertEqual(p.height, 9000)
    XCTAssertEqual(p.slices.count, 5)
    XCTAssertEqual(Self.red(p.slices[0], 5, 5), 0)
    XCTAssertGreaterThan(Self.red(p.slices[4], 5, 500), 250)
  }

  func testLegadoMangaImages() {
    let h = #"<img src="x.gif" data-src="/a/1.jpg"><img src="https://b.com/2.jpg,{"headers":{"Referer":"https://c.com"}}"><img src='3.jpg'>"#
    let l = WebBook.images(h, "https://a.com/x/", ["Referer": "https://a.com"])
    XCTAssertEqual(l.map(\.url), ["https://a.com/a/1.jpg", "https://b.com/2.jpg", "https://a.com/x/3.jpg"])
    XCTAssertEqual(l.map { $0.headers["Referer"] }, ["https://a.com", "https://c.com", "https://a.com"])
    XCTAssertEqual(WebBook.images("https://a.com/1.jpg\nhttps://a.com/2.jpg,https://a.com/3.jpg", "https://a.com", [:]).count, 3)
    // 小說插圖留著，段評圖示不留
    let t = HTMLText.format(#"<p>一</p><img src="/i.jpg"><p>二<img src="https://a.com/c.png,{"style":"text","js":"x"}"></p>"#, images: "https://a.com/x")
    XCTAssertEqual(ChapterStore.blocks(t), [.text("一"), .image("https://a.com/i.jpg"), .text("二")])
  }

  func testMarkdown() {
    let t = Aidoku.markdown("# 第一章\n\n他說：**你好**，*再見*。\n\n![插圖](https://img.example/a.jpg)\n\n[連結](https://x)與\\*星號\\*<br>下一行\n\n---\n\n&lt;完&gt;")
    XCTAssertEqual(t.components(separatedBy: "\n"), ["第一章", "他說：你好，再見。", "<img src=\"https://img.example/a.jpg\">", "連結與*星號*", "下一行", "<完>"])
  }

  func testRepoList() throws {
    let r = Aidoku.parseRepo(try aix("index.min.json"), "https://x.com/r/index.min.json")
    XCTAssertGreaterThan(r?.items.count ?? 0, 0)
    XCTAssertTrue(r?.items.allSatisfy { $0.download.hasPrefix("https://x.com/r/") } ?? false)
  }
}
