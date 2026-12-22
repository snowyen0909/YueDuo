import CoreText
import XCTest
import ZIPFoundation

@testable import YueduoCore

/// 假伺服器
final class Stub: URLProtocol {
  static var handler: (URLRequest) -> (Int, [String: String], Data) = { _ in (200, [:], Data()) }
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for r: URLRequest) -> URLRequest { r }
  override func startLoading() {
    let (c, h, d) = Self.handler(request)
    let resp = HTTPURLResponse(url: request.url!, statusCode: c, httpVersion: nil, headerFields: h)!
    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: d)
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}

final class CoreTests: XCTestCase {
  let w = ScriptWorker("test")

  override class func setUp() {
    Paths.root = FileManager.default.temporaryDirectory.appendingPathComponent("yueduo-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: Paths.root, withIntermediateDirectories: true)
    HTTP.session = HTTP.make(protocols: [Stub.self])
  }

  func rule(_ c: String, _ f: @escaping (AnalyzeRule) -> Void) async throws {
    try await w.run { f(AnalyzeRule(c, baseUrl: "https://a.com/x/", source: nil, script: $0)) }
  }

  func testHTMLRules() async throws {
    let html = """
      <div class="list"><p class="b"><a href="/1.html">甲</a><i>一</i></p><p class="b c"><a href="2.html">乙</a></p><p class="b">丙</p></div>
      <meta property="og:title" content="標題">
      """
    try await rule(html) { r in
      XCTAssertEqual(r.getStringList("class.b@tag.a@text"), ["甲", "乙"])
      XCTAssertEqual(r.getString("class.b.1@tag.a@href", isUrl: true), "https://a.com/x/2.html")
      XCTAssertEqual(r.getString("class.b.0@tag.a@href", isUrl: true), "https://a.com/1.html")
      XCTAssertEqual(r.getString("class.b.-1@text"), "丙")
      XCTAssertEqual(r.getElements("class.b!0").count, 2)
      XCTAssertEqual(r.getElements("class.b[0,2]").count, 2)
      XCTAssertEqual(r.getElements("-class.b").count, 3)
      XCTAssertEqual(r.getString("@css:p.c a@text"), "乙")
      XCTAssertEqual(r.getString("[property=og:title]@content"), "標題")
      XCTAssertEqual(r.getString("class.zz@text||class.c@text"), "乙")
      XCTAssertEqual(r.getString("class.b.0@text##[甲]##X"), "X一")
      XCTAssertEqual(r.getString("//p[@class='b c']/a/text()"), "乙")
      XCTAssertEqual(r.getString("//p[1]/a/@href"), "/1.html")
      XCTAssertEqual(r.getString("class.b.0@tag.a@text@js:result+'!'"), "甲!")
      XCTAssertEqual(r.getString("名：{{@@class.b.0@tag.i@text}}{{1+1}}").hasSuffix("2"), true)
    }
  }

  func testJSONRules() async throws {
    try await rule(#"{"data":{"list":[{"n":"甲","id":1,"ok":true},{"n":"乙","id":2,"ok":false}]},"t":null}"#) { r in
      XCTAssertEqual(r.getElements("$.data.list").count, 2)
      XCTAssertEqual(r.getStringList("$.data.list[*].n"), ["甲", "乙"])
      XCTAssertEqual(r.getStringList("$..n"), ["甲", "乙"])
      XCTAssertEqual(r.getString("$.data.list[-1].n"), "乙")
      XCTAssertEqual(r.getString("$.data.list[?(@.id == 2)].n"), "乙")
      XCTAssertEqual(r.getString("$.data.list[0].ok"), "true")
      XCTAssertEqual(r.getString("/b/{$.data.list[0].id}.html"), "/b/1.html")
      XCTAssertEqual(r.getString("{{$.data.list[0].n}},{{$.data.list[1].id}}"), "甲,2")
      XCTAssertEqual(r.getString("$.t"), "")
    }
  }

  func testURLOptions() async throws {
    try await w.run { w in
      let a = AnalyzedURL("https://a.com/s?q={{key}}&p={{page}},{'method':'POST',body:'k={{key}}',charset:'gbk'}", key: "書", page: 2, script: w)
      XCTAssertEqual(a.url, "https://a.com/s?q=%95%F8&p=2")
      XCTAssertEqual(a.method, "POST")
      XCTAssertEqual(a.body, "k=%95%F8")
      XCTAssertEqual(AnalyzedURL("https://a.com/<1,b>/x", page: 2, script: w).url, "https://a.com/b/x")
      XCTAssertEqual(AnalyzedURL("https://a.com/{{(page-1)*20}}", page: 3, script: w).url, "https://a.com/40")
      let d = AnalyzedURL(#"data:;base64,eyJhIjoxfQ==,{"type":"x"}"#, script: w)
      XCTAssertEqual(d.url, "data:;base64,eyJhIjoxfQ==")
    }
    XCTAssertEqual(URLText.encodeFull("https://a.com/中/%E4"), "https://a.com/%E4%B8%AD/%E4")
  }

  /// 聚合書源的寫法：jsLib 裡的函式同步呼叫 java.ajax，資料用 data: 網址傳遞
  func testAggregatorSource() async throws {
    let hits = Locked(0)
    Stub.handler = { r in
      hits.with { $0 += 1 }
      let u = r.url!.absoluteString
      if u.contains("/search") {
        return (200, [:], Data(#"{"data":[{"name":"書名","id":7,"author":"作者：某人"}]}"#.utf8))
      }
      if u.contains("/toc") { return (200, [:], Data(#"[{"t":"第一章","i":1},{"t":"第二章","i":2}]"#.utf8)) }
      return (200, [:], Data(#"{"c":"<p>一段</p><p>二段&amp;</p>"}"#.utf8))
    }
    let s = BookSource([
      "bookSourceUrl": "聚合", "bookSourceName": "測試",
      "jsLib": "const HOST='https://api.test'; let n=0; function request(p){ n++; return java.ajax(HOST+p); }",
      "searchUrl": "<js>`data:;base64,${java.base64Encode(JSON.stringify({key:key}))},{\"type\":\"s\"}`</js>",
      "ruleSearch": [
        "bookList": "<js>const q=JSON.parse(java.hexDecodeToString(result)); request('/search?k='+q.key)</js>\n$.data", "name": "$.name", "author": "$.author",
        "bookUrl": "<js>`data:;base64,${java.base64Encode(JSON.stringify({id:result.id}))},{\"type\":\"d\"}`</js>",
      ],
      "ruleBookInfo": ["name": "", "tocUrl": ""],
      "ruleToc": [
        "chapterList": "<js>const r=JSON.parse(java.hexDecodeToString(result)); request('/toc?id='+r.id)</js>$[*]", "chapterName": "$.t",
        "chapterUrl": "https://api.test/c?i={{$.i}}",
      ],
      "ruleContent": ["content": "<js>JSON.parse(result).c</js>"],
    ])
    let web = WebBook(s, on: w)
    let books = try await web.search("關鍵字")
    XCTAssertEqual(books.map(\.name), ["書名"], Log.all.joined(separator: "\n"))
    XCTAssertEqual(books.first?.author, "某人")
    let (b, res) = try await web.info(books[0])
    let toc = try await web.toc(b, preloaded: res)
    XCTAssertEqual(toc.map(\.title), ["第一章", "第二章"], Log.all.joined(separator: "\n"))
    let text = try await web.content(toc[0], book: b, nextUrl: toc[1].url)
    XCTAssertEqual(text, "一段\n二段&")
    XCTAssertEqual(hits.with { $0 }, 3, "每個網址只抓一次，不重跑腳本")
  }

  func testScriptHelpers() async throws {
    let cases: [(String, String)] = [
      ("java.md5Encode('a')", "0cc175b9c0f1b6a831c399e269772661"),
      ("java.base64Decode(java.base64Encode('中文'))", "中文"),
      ("java.aesBase64DecodeToString(java.aesEncodeToBase64String('你好','1234567890123456','AES/CBC/PKCS5Padding','1234567890123456'),'1234567890123456','AES/CBC/PKCS5Padding','1234567890123456')", "你好"),
      ("java.HMacHex('data','HmacSHA256','key')", "5031fe3d989c6d1537a013fa6e739da23463fdaec3b70137d828e36ace221bd0"),
      ("java.put('k','v'); java.get('k')", "v"),
      ("org.jsoup.Jsoup.parse('<p>a</p><p class=x>b</p>').select('p.x').text()", "b"),
      ("[[1,2]].map([a,b]=>a+b)[0]", "3"),
      ("source.setVariable('z'); source.getVariable()", "z"),
      ("var m=new java.util.HashMap(); m.put('a',1); m.get('a')", "1"),
      ("'a1b2'.replaceAll('[0-9]','')", "ab"),
      ("java.encodeURI('書','gbk')", "%95%F8"),
    ]
    try await w.run { w in
      let s = BookSource(["bookSourceUrl": "https://t", "bookSourceName": "t"])
      for (c, e) in cases { XCTAssertEqual(JSON.text(w.context(s).eval(c)), e, c) }
      XCTAssertNil(w.context(s).eval("throw new Error('x')"))
      XCTAssertEqual(w.context(s).lastError, "x")
    }
  }

  func testBlockedWorkerDoesNotBlockOthers() async throws {
    Stub.handler = { _ in
      Thread.sleep(forTimeInterval: 1.5)
      return (200, [:], Data("slow".utf8))
    }
    let slow = Task { try await w.run { JSON.text($0.context(nil).eval("java.ajax('https://slow.test/')")) } }
    try await Task.sleep(nanoseconds: 100_000_000)
    let t = Date()
    let other = ScriptWorker("other")
    let v = try await other.run { JSON.text($0.context(nil).eval("1+1")) }
    XCTAssertEqual(v, "2")
    XCTAssertLessThan(Date().timeIntervalSince(t), 1)
    let r = try await slow.value
    XCTAssertEqual(r, "slow")
  }

  func testRedirectKeepsCookies() async throws {
    Stub.handler = { r in
      if r.url!.path == "/a" { return (302, ["Location": "/b", "Set-Cookie": "sid=9; Path=/"], Data()) }
      return (200, [:], Data((r.value(forHTTPHeaderField: "Cookie") ?? "").utf8))
    }
    let (d, _, _, u) = try await HTTP.data("https://ck.test/a")
    XCTAssertEqual(u, "https://ck.test/b")
    XCTAssertEqual(String(decoding: d, as: UTF8.self), "sid=9")
  }

  static let png = Data(looseBase64: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")

  func testEPUB() throws {
    let url = Paths.root.appendingPathComponent("t.epub")
    let z = try Archive(url: url, accessMode: .create)
    func add(_ p: String, _ d: Data) throws {
      try z.addEntry(with: p, type: .file, uncompressedSize: Int64(d.count), provider: { pos, n in d.subdata(in: Int(pos)..<(Int(pos) + n)) })
    }
    try add("META-INF/container.xml", Data(#"<container><rootfiles><rootfile full-path="OEBPS/c.opf"/></rootfiles></container>"#.utf8))
    try add("OEBPS/c.opf", Data("""
      <package xmlns:opf="x"><metadata><dc:title>測試書</dc:title><dc:creator>某人</dc:creator><meta name="cover" content="封"/></metadata>
      <manifest><item id="封" href="Images/封面.png" media-type="image/png"/><item id="a" href="Text/%E7%94%B2.xhtml" media-type="application/xhtml+xml"/>
      <item id="b" href="Text/乙.xhtml" media-type="application/xhtml+xml"/><item id="n" href="toc.ncx" media-type="application/x-dtbncx+xml"/></manifest>
      <spine><itemref idref="a"/><itemref idref="b"/></spine></package>
      """.utf8))
    try add("OEBPS/toc.ncx", Data(#"<ncx><navMap><navPoint><navLabel><text>第一章</text></navLabel><content src="Text/甲.xhtml"/></navPoint></navMap></ncx>"#.utf8))
    try add("OEBPS/Images/封面.png", Self.png)
    try add("OEBPS/Text/甲.xhtml", Data(#"<html><head><title>x</title></head><body><p>看<ruby>漢字<rt>かんじ</rt></ruby>。</p><p><img src="../Images/封面.png"/></p></body></html>"#.utf8))
    try add("OEBPS/Text/乙.xhtml", Data("<html><body><h2>第二章 續</h2><p>內容<br/>下一行</p></body></html>".utf8))
    let e = try EPUBFile(url)
    let i = try e.index()
    XCTAssertEqual(i.title, "測試書")
    XCTAssertEqual(i.chapters.map(\.title), ["第一章", "第二章 續"])
    XCTAssertNotNil(i.cover)
    XCTAssertEqual(e.content(i.chapters[0].url).0, [.text("看漢字。"), .image("OEBPS/Images/封面.png")])
    XCTAssertEqual(e.content(i.chapters[1].url).0.count, 3)
  }

  func testLayout() {
    let blocks = (0..<300).map { Block.text("這是第\($0)段測試文字，用來確認分頁之後每個字都還在，沒有遺漏也沒有重複。") }
    let s = PageStyle(fontSize: 20, width: 340, height: 640)
    let t = Date()
    let l = Typesetter.layout(title: "標題", blocks: blocks + [.image("i")], style: s) { _ in Self.png }
    print("LAYOUT_MS", Date().timeIntervalSince(t) * 1000, "pages", l.pages.count)
    XCTAssertGreaterThan(l.pages.count, 10)
    var pos = 0
    for p in l.pages {
      let r = CTFrameGetVisibleStringRange(p.frame)
      XCTAssertEqual(r.location, pos)
      pos += r.length
    }
    XCTAssertEqual(pos, l.length)
    XCTAssertEqual(l.page(at: l.pages[3].start), 3)
    XCTAssertEqual(l.page(at: l.pages[3].start + 1), 3)
    XCTAssertEqual(l.pages.last?.images.count, 1)
  }
}
