import AVFoundation
import CoreText
import Network
import WebKit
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

  func testDynamicRequestHeaders() async throws {
    let site = "https://headers.test"
    let source = BookSource(["bookSourceUrl": site, "header": """
      @js:
      var state = JSON.parse(source.getVariable());
      JSON.stringify({"Authorization": "Bearer " + state.value, "X-Page": String(page), "user-agent": "ReaderTest"});
      """])
    try await w.run { worker in
      let js = worker.context(source)
      _ = js.eval(#"source.setVariable('{"value":"one"}')"#)
      let first = AnalyzedURL(site, page: 2, source: source, script: worker)
      XCTAssertEqual(first.headers["Authorization"], "Bearer one")
      XCTAssertEqual(first.headers["X-Page"], "2")
      XCTAssertEqual(first.headers["user-agent"], "ReaderTest")
      XCTAssertNil(first.headers["User-Agent"])
      _ = js.eval(#"source.setVariable('{"value":"two"}')"#)
      XCTAssertEqual(AnalyzedURL(site, source: source, script: worker).headers["Authorization"], "Bearer two")
      let custom = AnalyzedURL(site + #",{"headers":{"authorization":"explicit"}}"#, source: source, script: worker)
      XCTAssertEqual(custom.headers["authorization"], "explicit")
      XCTAssertNil(custom.headers["Authorization"])
      XCTAssertNil(AnalyzedURL("https://other.test/", source: source, script: worker).headers["Authorization"])
    }
    Stub.handler = { r in (200, [:], Data((r.value(forHTTPHeaderField: "X-Rule") ?? "").utf8)) }
    let response = try await w.run { worker in
      JSON.text(worker.context(source).eval(#"java.ajax('https://headers.test/next', '{"X-Rule":"override"}')"#))
    }
    XCTAssertEqual(response, "override")
  }

  func testRetryChapterNotice() async throws {
    let site = "https://notice.test"
    let source = BookSource(["bookSourceUrl": site, "ruleContent": ["content": "@js:result"]])
    let b = Book(["bookUrl": site + "/b", "origin": site])
    let ch = BookChapter(title: "第一章", url: site + "/1", index: 0)
    let file = ChapterStore.bookDir(b).appendingPathComponent(ch.url.md5 + ".txt")
    let notice = "❌ 正文获取失败：請稍後再試"
    XCTAssertNil(ChapterStore.chapterNotice(notice + "\n第二段是正文"))
    let store = ChapterStore()
    Stub.handler = { _ in (200, [:], Data(notice.utf8)) }
    do {
      _ = try await store.content(b, source, [ch], 0, on: w)
      XCTFail("不應把錯誤存為正文")
    } catch { XCTAssertEqual(error.localizedDescription, notice) }
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    try notice.write(to: file, atomically: true, encoding: .utf8)
    Stub.handler = { _ in (200, [:], Data("已恢復閱讀".utf8)) }
    let text = try await store.content(b, source, [ch], 0, on: w)
    XCTAssertEqual(text, [.text("已恢復閱讀")])
    XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "已恢復閱讀")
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
    let books = try await web.search("書名")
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
    XCTAssertEqual(l.title, "標題")
    for (i, p) in l.pages.enumerated() {
      XCTAssertEqual(l.page(at: p.start), i)
      XCTAssertEqual(l.page(at: p.start + p.length - 1), i)
    }
    let tops = [5, 10, 10, 20]
    for y in [-1, 5, 9, 10, 15, 20, 50] {
      XCTAssertEqual(ChapterLayout.upperBound(tops.count, y) { tops[$0] }, tops.filter { $0 <= y }.count)
    }
  }

  // MARK: 備份

  static let flutterBackup: [String: Any] = [
    "app": "legado_flutter", "version": 3, "time": 1,
    "sources": [["bookSourceUrl": "https://s", "bookSourceName": "源", "bookSourceComment": "留著"]],
    "shelf": [
      ["name": "甲", "author": "A", "bookUrl": "https://s/1", "origin": "https://s", "group": "資料夾", "durChapterIndex": 3, "durChapterPos": 50, "lastReadTime": 1_700_000_000_000, "未來欄位": 5],
      ["name": "乙", "bookUrl": "local://abc/乙.epub", "origin": "local", "coverUrl": "localfile:custom_cover_1.jpg"],
    ],
    "settings": ["webdavUrl": "https://dav.test/dav", "webdavUser": "u", "webdavPass": "p", "fontSize": 19.5],
    "cookies": ["s.com": ["a": "1"]],
    "kv": ["data": ["loginInfo_https://s": "{}", "aidoku.installed": "[1]", "old": "x"], "expire": ["old": 1000]],
    "replaceRules": [["id": 1, "pattern": "廣告(\\d)", "replacement": "[$1]", "isRegex": true, "isEnabled": true], ["id": 2, "pattern": "停用", "isEnabled": false]],
    "bookmarks": [["id": 9, "b": "u", "n": "書", "c": 2, "ct": "章", "p": 3, "t": "字", "at": 5]], "aidoku": ["repos": ["https://r.test/index.min.json"], "installed": [Any](), "files": [String: Any](), "settings": ["aidoku.a.k": "3"]], "readingStats": ["days": ["2026-01-02": ["s": 90, "c": 1, "p": 2, "b": ["u": 90]]], "names": ["u": ["書", "", "", ""]], "last": ["u": 7]],
  ]

  func testBackupRoundTrip() throws {
    let files = ["custom_covers/\("local://abc/乙.epub".md5)/custom_cover_1.jpg": Self.png, "chapter_patches/x/1.json": Data("p".utf8)]
    let zip = try Backup.write(Backup.Content(json: Self.flutterBackup, files: files))
    let c = try Backup.read(zip)
    XCTAssertEqual(c.sources.map(\.name), ["源"])
    XCTAssertEqual(c.books.map(\.name), ["甲", "乙"])
    XCTAssertEqual(c.books[0].group, "資料夾")
    XCTAssertEqual(c.files.count, 2)
    Backup.apply(c)
    XCTAssertEqual(KvStore.shared.get("loginInfo_https://s"), "{}")
    XCTAssertTrue(Aidoku.installed.isEmpty, "書源要連同檔案一起還原，不能只有名單")
    XCTAssertEqual(KvStore.shared.get("aidoku.a.k"), "3")
    XCTAssertNil(KvStore.shared.get("old"), "過期的不還原")
    XCTAssertEqual(CookieStore.shared.get("https://www.s.com/"), "a=1")
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(Backup.customCover(c.books[1]))), Self.png)
    XCTAssertEqual(WebDAV.saved?.url, "https://dav.test/dav/")

    var b = c.books
    b[0].durChapterIndex = 8
    let out = try Backup.read(try Backup.write(Backup.content(sources: c.sources, books: b)))
    let shelf = out.json["shelf"] as! [[String: Any]]
    XCTAssertEqual(shelf[0]["durChapterIndex"] as? Int, 8)
    XCTAssertEqual(shelf[0]["未來欄位"] as? Int, 5, "不認得的欄位要留著")
    XCTAssertEqual(shelf[0]["lastReadTime"] as? Int, 1_700_000_000_000)
    XCTAssertEqual(out.sources[0].str("bookSourceComment"), "留著")
    for k in ["bookmarks", "replaceRules"] { XCTAssertEqual(out.json[k] as? NSObject, Self.flutterBackup[k] as? NSObject, k) }
    XCTAssertEqual((out.json["settings"] as? [String: Any])?["fontSize"] as? Double, 19.5)
    XCTAssertEqual(ReadingStats.shared.history().first?.seconds, 90)
    XCTAssertEqual(ReadingStats.shared.longest, 1)
    let a = out.json["aidoku"] as? [String: Any]
    XCTAssertEqual(a?["repos"] as? [String], ["https://r.test/index.min.json"])
    XCTAssertEqual((a?["settings"] as? [String: String])?["aidoku.a.k"], "3")
    XCTAssertEqual(out.files, files)

    XCTAssertEqual(try Backup.read(Data(JSON.string(Self.flutterBackup).utf8)).books.count, 2, "舊版 .json")
    XCTAssertThrowsError(try Backup.read(Data("{}".utf8)))
  }

  func testChineseConvert() {
    let c = ChineseConvert.shared
    XCTAssertEqual(c.convert("头发和发现，鼠标里面", "s2tw"), "頭髮和發現，滑鼠裡面")
    XCTAssertEqual(c.convert("頭髮與資料夾", "t2s"), "头发与资料夹")
    XCTAssertEqual(c.convert("不變😀", ""), "不變😀")
  }

  func testExportAndChangeSource() throws {
    var b = Book(["name": "甲/乙", "author": "A", "bookUrl": "x"])
    let l = [BookExport.Item(title: "第1章", paras: ["一 & 二"])]
    XCTAssertEqual(BookExport.fileName(b, "epub"), "甲乙.epub")
    XCTAssertTrue(String(decoding: BookExport.txt(b, l), as: UTF8.self).contains("第1章\n\n　　一 & 二"))
    let u = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).epub")
    try BookExport.epub(b, l).write(to: u)
    let i = try EPUBFile(u).index()
    XCTAssertEqual(i.title, "甲/乙")
    XCTAssertEqual(i.chapters.map(\.title), ["第1章"])
    b.type = 2
    XCTAssertEqual(ChangeSource.score(b, Book(["name": "甲/乙（全彩）"])), 1)
    XCTAssertEqual(ChangeSource.score(Book(["name": "斩神", "author": "三九"]), Book(["name": "斬神", "author": "三九音域"])), 2)
    let toc = ["序", "第1章 起", "第二章 承", "第3章 轉"].enumerated().map { BookChapter(title: $1, url: "\($0)", index: $0) }
    XCTAssertEqual(ChangeSource.match("第二章　承！", 9, toc), 2)
    XCTAssertEqual(ChangeSource.match("第3章 別名", 0, toc), 3)
    XCTAssertEqual(ChangeSource.match("", 9, toc), 3)
  }

  func testMergeKeepsNewerProgress() {
    func b(_ u: String, _ i: Int, _ t: Double) -> Book { Book(["bookUrl": u, "durChapterIndex": i, "lastReadTime": t]) }
    let m = Backup.merge([b("1", 5, 2e12), b("2", 1, 1e12)], [b("1", 3, 1e12), b("2", 9, 2e12), b("3", 0, 0)])
    XCTAssertEqual(m.map(\.durChapterIndex), [5, 9, 0])
  }

  func testReplaceRules() {
    Backup.apply(Backup.Content(json: Self.flutterBackup))
    var b = Book()
    b.name = "甲"
    XCTAssertEqual(ReplaceRules.content(b, [.text("看廣告1停用"), .image("i"), .text("廣告2")]), [.text("看[1]停用"), .image("i"), .text("[2]")])
  }

  /// 位置要能在兩種算法之間來回換算
  func testFlutterPosition() {
    let texts = (0..<40).map { "第\($0)段一些文字內容要夠長才會換行，這樣才測得到段落中間的位置。" }
    let flutter = texts.map { "　　" + $0 }.joined(separator: "\n").ns
    let l = Typesetter.layout(title: "標題", blocks: texts.map { .text($0) }, style: PageStyle(fontSize: 20, width: 300, height: 400)) { _ in nil }
    for p in l.pages { XCTAssertEqual(l.pos(ofExt: l.ext(of: p.start)), p.start) }
    let at = flutter.range(of: "第20段一些").location
    XCTAssertEqual(l.pos(ofExt: at) , l.pos(ofExt: at - 2))
    let page = l.pages[l.page(at: l.pos(ofExt: at))]
    let r = CTFrameGetVisibleStringRange(page.frame)
    let full = ("標題\n" + texts.joined(separator: "\n") + "\n").ns
    XCTAssertTrue(NSLocationInRange(full.range(of: "第20段一些").location, NSRange(location: r.location, length: r.length)))
  }

  func testWebDAV() async throws {
    let store = Locked<[String: Data]>([:])
    Stub.handler = { r in
      XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Basic dTpw")
      let p = r.url!.path
      switch r.httpMethod {
      case "MKCOL": return (405, [:], Data())
      case "PROPFIND": return (207, [:], Data())
      case "PUT":
        var d = r.httpBody ?? Data()
        if let s = r.httpBodyStream {
          s.open()
          var buf = [UInt8](repeating: 0, count: 65536)
          while true {
            let n = s.read(&buf, maxLength: buf.count)
            if n <= 0 { break }
            d.append(contentsOf: buf[0..<n])
          }
        }
        store.with { $0[p] = d }
        return (201, [:], Data())
      default: return store.with { $0[p] }.map { (200, [:], $0) } ?? (404, [:], Data())
      }
    }
    let w = try XCTUnwrap(WebDAV(url: "https://dav.test/dav", user: "u", pass: "p"))
    try await w.check()
    var b = Book(["name": "甲", "author": "A", "bookUrl": "x", "durChapterIndex": 7, "durChapterPos": 12, "lastReadTime": 2e12])
    try await w.push(b)
    XCTAssertEqual(store.with { Array($0.keys) }, ["/dav/legado_flutter/progress/\("甲|A".md5).json"])
    let same = try await w.pull(b)
    XCTAssertNil(same)
    b.lastReadTime = 1e12
    b.durChapterIndex = 0
    let newer = try await w.pull(b)
    XCTAssertEqual(newer?.durChapterIndex, 7)
    XCTAssertEqual(newer?.durChapterPos, 12)
    let zip = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Data([1, 2]).write(to: zip)
    try await w.backup(zip)
    XCTAssertNil(store.with { $0["/dav/legado_flutter/backup.zip"] }, "不能蓋掉正式版的備份")
    let own = try Data(contentsOf: try await w.download())
    XCTAssertEqual(own, Data([1, 2]))
  }

  /// 段評、神評論：各種書源寫法都轉成標記，不影響進度位置
  func testParaComments() throws {
    let svg = Data("<svg><text x='1'>神評</text><text>12 則</text></svg>".utf8).base64EncodedString()
    let h = """
      <p>第一段文字。<comment count="1200" onPress="java.showReadingBrowser('https://c.test/a?book=1&para_index=2','番茄段评')"></p>
      <p>第二段。<comment ident="https://c.test/b" count="3" /></p>
      <img onPress="java.showReadingBrowser('https://c.test/get_review?x=1','')" src="data:image/svg+xml;base64,\(svg)">
      <p>第三段。</p><img src="https://c.test/pic.jpg">
      """
    let l = HTMLText.format(h, images: "https://c.test/").components(separatedBy: "\n")
    XCTAssertEqual(l.count, 5)
    let (t, c) = ParaComments.split(l[0])
    XCTAssertEqual(t, "第一段文字。")
    XCTAssertEqual(c?.url, "https://c.test/a?book=1&para_index=2")
    XCTAssertEqual(c?.shown, "999+")
    XCTAssertEqual(ParaComments.split(l[1]).1?.url, "https://c.test/b")
    let card = try XCTUnwrap(ParaComments.card(l[2]))
    XCTAssertEqual(card.title, "本章說")
    XCTAssertEqual(card.subtitle, "神評 · 12 則")
    XCTAssertEqual(l[4], "<img src=\"https://c.test/pic.jpg\">")
    let y = Typesetter.layout(title: "標題", blocks: ChapterStore.blocks(l.joined(separator: "\n")), style: PageStyle(fontSize: 20, width: 300, height: 600)) { _ in nil }
    XCTAssertEqual(y.pages[0].items.count, 3)
    for (r, _) in y.pages[0].items {
      XCTAssertGreaterThanOrEqual(r.minX, -0.5)
      XCTAssertLessThanOrEqual(r.maxX, 300.5)
    }
    XCTAssertFalse(y.string(NSRange(location: 0, length: y.length)).contains("⟦"))
    // 第三段在正式版正文裡的位置
    let flutter = l.prefix(3).map { $0.utf16.count + 3 }.reduce(0, +)
    XCTAssertEqual(y.pos(ofExt: flutter), y.text.range(of: "第三段").location)
  }

  // MARK: 本機書

  func testLocalTXT() async throws {
    let t = "前面的簡介有一點長，長到超過三十個字，所以要自成一章，不能直接丟掉不管它。\r\n第一章 起點\r\n　　第一段。\r\n\r\n無縮排的第二段。\r\n第二章 旅程\r\n　　內容。\r\n第三章 終局\r\n　　結束。\r\n"
    var b = try LocalBook.import(Data(t.utf8), "《測試》作者：某人.txt")
    XCTAssertEqual(b.name, "測試")
    XCTAssertEqual(b.author, "某人")
    let toc = try XCTUnwrap(ChapterStore.loadToc(b))
    XCTAssertEqual(toc.map(\.title), ["前言", "第一章 起點", "第二章 旅程", "第三章 終局"])
    let c = try await ChapterStore.shared.content(b, nil, toc, 1, on: .reader)
    XCTAssertEqual(c, [.text("第一段。"), .text(""), .text("無縮排的第二段。")])
    let l = Typesetter.layout(title: "", blocks: c, style: PageStyle(width: 300, height: 400), raw: true) { _ in nil }
    XCTAssertEqual(l.pos(ofExt: 6), l.text.range(of: "無縮排").location)
    XCTAssertFalse(ChapterStore.missingFile(b))
    XCTAssertEqual(ChapterStore.localTextToc(b), toc)
    // GBK
    let g = try LocalBook.import("第一章 甲\n内容一\n第二章 乙\n内容二".data(using: Charset.gb18030)!, "國標.txt")
    XCTAssertEqual(ChapterStore.loadToc(g)?.count, 2)
    // 換規則重拆
    let n = try LocalBook.resplit(&b, TxtTocRule(name: "只認第二章", rule: "^第二章.*$"))
    XCTAssertEqual(n.map(\.title), ["前言", "第二章 旅程"])
  }

  /// 最小的 MOBI：PalmDOC 壓縮、兩章
  func testMobi() async throws {
    let html = Array("<html><body><h1>第一章</h1><p>甲乙丙</p><mbp:pagebreak/><h1>第二章</h1><p>丁戊己</p></body></html>".utf8)
    var packed: [UInt8] = []
    for i in stride(from: 0, to: html.count, by: 8) {
      let s = html[i..<min(i + 8, html.count)]
      packed.append(UInt8(s.count))
      packed += s
    }
    func be(_ v: Int, _ n: Int) -> [UInt8] {
      var o: [UInt8] = []
      for k in (0..<n).reversed() { o.append(UInt8((v >> (k * 8)) & 255)) }
      return o
    }
    func join(_ l: [[UInt8]]) -> [UInt8] { l.reduce(into: []) { $0 += $1 } }
    let title = Array("小書".utf8), magic = Array("MOBI".utf8)
    var r0: [UInt8] = join([be(2, 2), be(0, 2), be(html.count, 4), be(1, 2), be(4096, 2), be(0, 4)])
    r0 += join([magic, be(232, 4), be(2, 4), be(65001, 4), be(0, 4), be(6, 4)])
    r0 += [UInt8](repeating: 0, count: 300 - r0.count)
    r0.replaceSubrange(84..<92, with: be(280, 4) + be(title.count, 4))
    r0.replaceSubrange(108..<112, with: be(0xFFFF_FFFF, 4))
    r0.replaceSubrange(280..<(280 + title.count), with: title)
    var f: [UInt8] = [UInt8](repeating: 0, count: 76)
    f += be(2, 2)
    let start = 78 + 16
    f += join([be(start, 4), be(0, 4), be(start + r0.count, 4), be(0, 4), r0, packed])
    let b = try LocalBook.import(Data(f), "x.mobi")
    XCTAssertEqual(b.name, "小書")
    let toc = try XCTUnwrap(ChapterStore.loadToc(b))
    XCTAssertEqual(toc.map(\.title), ["第一章", "第二章"])
    let c = try await ChapterStore.shared.content(b, nil, toc, 1, on: .reader)
    XCTAssertTrue(c.contains(.text("丁戊己")))
  }

  func testChapterPatches() async throws {
    var b = Book()
    b.bookUrl = "https://p.test/\(UUID())"
    b.origin = "s"
    let raw = ["第一章 甲", "第二章 乙", "第四章 丁"].enumerated().map { BookChapter(title: $1, url: "u\($0)", index: $0) }
    let docs = [("第二章 未刪減.txt", "第二章的完整正文，字數要多一點才像真的。"), ("第三章 補回.txt", "第三章的正文。"), ("番外 小故事.txt", "番外的正文。")].flatMap { ChapterDoc.read($0.0, Data($0.1.utf8)) }
    XCTAssertEqual(docs.map(\.num), [2, 3, nil])
    let plan = ChapterPatches.plan(docs, raw)
    XCTAssertEqual(plan.map(\.replaces), [true, false, false])
    let (r, i) = try ChapterPatches.apply(b, plan, raw)
    XCTAssertEqual([r, i], [1, 2])
    let toc = ChapterPatches.toc(b, raw)
    XCTAssertEqual(toc.map(\.title), ["第一章 甲", "第二章 乙", "第三章 補回", "第四章 丁", "番外 小故事"])
    XCTAssertEqual(ChapterPatches.toc(b, toc), toc, "重複合併不會多插")
    let c = try await ChapterStore.shared.content(b, nil, toc, 2, on: .reader)
    XCTAssertEqual(c, [.text("第三章的正文。")])
    // 換源後網址不同，仍用章號對上
    XCTAssertNotNil(ChapterPatches.replacement(b, BookChapter(title: "第二章 另一站的標題", url: "zz", index: 1)))
    XCTAssertEqual(ChapterDoc.number("第一百十三章"), 113)
    XCTAssertEqual(ChapterDoc.range("第214-216章")?.1, 216)
    ChapterPatches.clear(b)
    XCTAssertEqual(ChapterPatches.toc(b, toc).count, 3)
  }

  /// 行高、段距固定，字找得到、選得到
  func testLineMetrics() throws {
    let s = PageStyle(fontSize: 20, lineHeight: 1.8, paraSpacing: 0.6, width: 300, height: 600)
    let y = Typesetter.layout(title: "", blocks: [.text("甲乙丙丁"), .text("戊己庚辛")], style: s) { _ in nil }
    let a = try XCTUnwrap(y.pages[0].rects(NSRange(location: 1, length: 1)).first), b = try XCTUnwrap(y.pages[0].rects(NSRange(location: 6, length: 1)).first)
    XCTAssertEqual(b.midY - a.midY, 36 + 12, accuracy: 0.6)
    XCTAssertEqual(a.midY, 18, accuracy: 3)
    XCTAssertEqual(y.pages[0].index(at: CGPoint(x: a.midX, y: a.midY)), 1)
    XCTAssertEqual(y.pages[0].used, 36 * 2 + 24, accuracy: 1)
    var z = s
    z.scroll = true
    let long = Typesetter.layout(title: "", blocks: (0..<200).map { .text("第\($0)段文字") }, style: z) { _ in nil }
    XCTAssertEqual(long.pages.reduce(0) { $0 + $1.used }, 200 * 48, accuracy: 20)
  }

  /// 插圖不能超出版面，後面的字要跟著主題色
  func testImageDrawing() throws {
    let s = PageStyle(fontSize: 20, width: 200, height: 400)
    let l = Typesetter.layout(title: "", blocks: [.image("i"), .text("測試文字測試文字")], style: s) { _ in Self.png }
    let r = try XCTUnwrap(l.pages[0].images.first?.0)
    XCTAssertLessThanOrEqual(r.maxX, 200.5)
    XCTAssertGreaterThanOrEqual(r.minX, -0.5)
    XCTAssertEqual(r.width, r.height, accuracy: 1)
    let c = try XCTUnwrap(
      CGContext(data: nil, width: 200, height: 400, bitsPerComponent: 8, bytesPerRow: 800, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    c.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    c.fill(CGRect(x: 0, y: 0, width: 200, height: 400))
    l.pages[0].draw(c, origin: .zero, color: CGColor(red: 1, green: 0, blue: 0, alpha: 1)) { _ in nil }
    let p = try XCTUnwrap(c.data).assumingMemoryBound(to: UInt8.self)
    var ink = 0, dark = 0
    for i in 0..<(200 * 400) where p[i * 4 + 1] < 100 {
      ink += 1
      if p[i * 4] < 150 { dark += 1 }
    }
    XCTAssertGreaterThan(ink, 50, "有畫出字")
    XCTAssertEqual(dark, 0, "字要是指定的紅色，不能變黑")
  }

  // MARK: 朗讀

  func testEdgeToken() {
    XCTAssertEqual(EdgeDrm.token(1_700_000_000), "2CD23A2CA0B2595A-F3C846C370E05F9CC83ACC5F995C5F5D87A4D0F14CE8936A0F902E64099E38A2")
    XCTAssertEqual(EdgeDrm.token(1_700_000_399), "0919602B5750900A-EC9DD394F23CB5635CF62A0E8E24136DCD32B26D10C543B10082E482D7516397")
    XCTAssertEqual(EdgeDrm.token(1_765_800_000), "B9B5447115B4FD1A-6BB36279F5B3D1B53F84F786AF05C81A86909ABE30E695496BBE88FFAE2E3E83")
  }
  func testEdgeText() throws {
    XCTAssertEqual(try EdgeTTS.fullName("zh-CN-liaoning-XiaobeiNeural"), "Microsoft Server Speech Text to Speech Voice (zh-CN-liaoning, XiaobeiNeural)")
    XCTAssertThrowsError(try EdgeTTS.fullName("bad_voice"))
    XCTAssertEqual(EdgeTTS.chunks("中文字", max: 4), ["中", "文", "字"])
    XCTAssertEqual(EdgeTTS.chunks("ab&cd", max: 5), ["ab", "&amp;", "cd"])
    XCTAssertEqual(EdgeTTS.chunks("hello world", max: 7), ["hello", "world"])
    XCTAssertEqual(EdgeTTS.builtin.first { $0.id == "zh-TW-YunJheNeural" }?.gender, .male)
  }

  func testSentences() {
    XCTAssertEqual(Sentences.ranges("天色漸暗，街燈亮起來，他翻開書。").map(\.text), ["天色漸暗，", "街燈亮起來，", "他翻開書。"])
    XCTAssertEqual(Sentences.ranges("嗯，好吧，我們走。\n喔，").map(\.text), ["嗯，好吧，我們走。", "喔，"])
    let c = "　　第一段第一句。第二句！\n\n　　他說：「好。」然後" + String(repeating: "很長很長很長，", count: 30) + "結束。"
    let l = Sentences.ranges(c, max: 60)
    XCTAssertEqual(l[0], Sentence(start: 2, text: "第一段第一句。"))
    for s in l { XCTAssertEqual(c.ns.substring(with: NSRange(location: s.start, length: s.text.utf16.count)), s.text) }
    XCTAssertTrue(l.allSatisfy { $0.text.utf16.count <= 60 })
    XCTAssertEqual(Sentences.parts("他說：「你好。」然後走了！"), ["他說：「你好。」然後走了！"])
    XCTAssertEqual(Sentences.parts("……"), [])
    XCTAssertEqual(Pronunciation.apply("長老去重慶", [("長老", "掌老"), ("重慶", "蟲慶")]), "掌老去蟲慶")
  }
  /// 朗讀文字的位置要和進度算法一致，高亮才對得上
  func testSpokenPositions() {
    let blocks: [Block] = [.text("第一段。"), .image("a.jpg"), .text("第二段「你好。」結束。")]
    let l = Typesetter.layout(title: "章名", blocks: blocks, style: PageStyle(), extBase: 5, imageData: { _ in nil }), t = Typesetter.spoken(blocks, extBase: 5)
    for s in Sentences.ranges(t, comma: false) {
      let a = l.pos(ofExt: s.start), b = l.pos(ofExt: s.end)
      XCTAssertEqual(l.string(NSRange(location: a, length: b - a)), s.text)
    }
  }

  func who(_ t: String, _ q: String) -> String? {
    let i = t.ns.range(of: q).location
    return DialogueScript.attributions(t).first { $0.start <= i && i < $0.end }?.speaker
  }
  func testSpeakers() {
    XCTAssertEqual(who("張若塵道：「走吧。」", "走吧"), "張若塵")
    XCTAssertEqual(who("池瑤冷冷地說：「不必了。」", "不必了"), "池瑤")
    XCTAssertEqual(who("「你來了。」張若塵笑道。", "你來了"), "張若塵")
    XCTAssertEqual(who("「好。」池瑤冷冷地說。", "好"), "池瑤")
    let beat = "「甲，」齊源老道面露無奈，「乙。」"
    XCTAssertEqual(who(beat, "甲"), "齊源老道")
    XCTAssertEqual(who(beat, "乙"), "齊源老道")
    let two = "「甲。」張三道。「乙。」李四道。"
    XCTAssertEqual(who(two, "甲"), "張三")
    XCTAssertEqual(who(two, "乙"), "李四")
    XCTAssertNil(who("他說：「好。」", "好"))
    XCTAssertNil(who("她小聲道：「嗯。」", "嗯"))
    XCTAssertNil(who("「有人嗎？」屋裡沒有人回答。", "有人嗎"))
    XCTAssertNil(who("「走。」齊源老道面露無奈。", "走"))
    let t = "他抬頭。「你好，」張三說，「再見。」然後走了。"
    let l = DialogueScript.split(t, [Sentence(start: 0, text: t)])
    XCTAssertTrue(l.map(\.text).contains("「你好，」") && l.map(\.text).contains("「再見。」"))
    for s in l { XCTAssertEqual(t.ns.substring(with: NSRange(location: s.start, length: s.text.utf16.count)), s.text) }
    let g = "張三道：「一。」她笑了。\n「二。」張三說。他點頭。\n小美說：「三。」\n小美轉身，她走了。小美回頭，她笑了。小美說：「四。」\n小美問：「五？」"
    XCTAssertEqual(DialogueScript.characters(g).first?.name, "小美")
    XCTAssertEqual(DialogueScript.guessGender(g, "小美"), .female)
  }

  private let castText = "張若塵冷冷道：「你找死？」\n池瑤輕笑道：「塵哥何必動怒。」\n他嘆道：「走吧。」"
  private let castJSON = """
    ```json
    {"lines":{"q1":["塵哥","angry",3,"冷峻低沉"],"q2":["池瑤","playful",2,"輕笑挑釁"],"q3":["路人甲不存在","sad",1,""]},
    "characters":[["張若塵","male","young","沉穩清冽"],["池瑤","female","young","清冷威嚴"],["他","male","adult",""]]}
    ```
    """
  func testCastParse() throws {
    let q = AICast.quotes(castText), w = AICast.windows(castText, q)
    XCTAssertEqual(q.count, 3)
    XCTAssertEqual(w.count, 1)
    for i in 1...3 { XCTAssertTrue(w[0].body.contains("【q\(i)】")) }
    var c = CastCharacter(name: "張若塵", gender: .male, age: .young)
    c.aliases = ["塵哥"]
    let r = try AICast.parse(castJSON, text: castText, known: [c])
    XCTAssertEqual(r.lines["q1"]?.speaker, "張若塵")
    XCTAssertEqual(r.lines["q1"]?.delivery?.emotion, .angry)
    XCTAssertEqual(r.lines["q1"]?.delivery?.intensity, 3)
    XCTAssertEqual(r.lines["q2"]?.speaker, "池瑤")
    XCTAssertNil(r.lines["q3"]?.speaker ?? nil)
    XCTAssertFalse(r.characters.contains { $0.name == "他" })
  }
  /// 整章分析、快取、自動配音：自訂克隆聲音優先
  func testCastService() async throws {
    let old = Prefs.shared.all
    defer { for k in ["ttsVoice", "ttsRoleMode", "ttsAiDialogue", "ttsAiProviderId", "ttsAiBaseUrl", "ttsAiModel", "openaiTtsClonedProfiles"] { Prefs.shared.set(k, old[k]) } }
    Prefs.shared.merge(["ttsVoice": "openai:alloy", "ttsRoleMode": true, "ttsAiDialogue": true, "ttsAutoCast": true, "ttsAiProviderId": "_custom", "ttsAiBaseUrl": "https://llm.example/v1", "ttsAiModel": "m"])
    CloudTTS.saveCloned([ClonedVoiceProfile(json: ["id": "hero", "gender": "male", "age": "young"]), ClonedVoiceProfile(json: ["id": "heroine", "gender": "female", "age": "young"])])
    let body = JSON.string(["choices": [["message": ["content": castJSON]]]])
    Stub.handler = { r in (r.url?.path == "/v1/chat/completions" ? 200 : 404, [:], Data(body.utf8)) }
    let d = try await AICast.analyze("book1", chapter: 0, castText)
    XCTAssertEqual(d.lines.count, 3)
    XCTAssertEqual(AICast.cached("book1", castText)?.lines.count, 3)
    XCTAssertEqual(RoleCast.load("book1")["池瑤"], "openai:heroine")
    let q = AICast.quotes(castText)[1]
    let g = RoleCast.resolve("book1", castText, Sentence(start: q.start, text: castText.ns.substring(with: NSRange(location: q.start, length: q.end - q.start))))
    XCTAssertEqual(g.voice, "openai:heroine")
    XCTAssertEqual(g.delivery?.emotion, .playful)
  }

  func testCloudVoices() async throws {
    let s = AzureTTS.ssml("你<好", "zh-CN-YunxiNeural|Boy", speed: 1.2, pitch: 1, delivery: Delivery(emotion: .angry, intensity: 3), supported: ["angry"])
    XCTAssertTrue(s.contains("role='Boy'") && s.contains("style='angry'") && s.contains("styledegree='1.5'") && s.contains("rate='+20%'") && s.contains("你&lt;好"))
    XCTAssertTrue(AzureTTS.ssml("好", "zh-TW-HsiaoChenNeural", speed: 1, pitch: 1, delivery: Delivery(emotion: .shout), supported: []).contains("volume='+25%'"))
    let l = HttpTTS.parse("[{\"id\":7,\"name\":\"甲\",\"url\":\"https://t.com/say,{\\\"method\\\":\\\"POST\\\",\\\"body\\\":\\\"text={{speakText}}&spd={{speakSpeed}}\\\"}\"}]")
    XCTAssertEqual(l.first?.id, "7")
    let seen = Locked("")
    Stub.handler = { r in
      var b = r.httpBody ?? Data()
      if let i = r.httpBodyStream {
        i.open()
        var buf = [UInt8](repeating: 0, count: 4096)
        while i.hasBytesAvailable {
          let n = i.read(&buf, maxLength: 4096)
          if n <= 0 { break }
          b.append(contentsOf: buf[..<n])
        }
      }
      seen.with { $0 = String(decoding: b, as: UTF8.self) }
      return (200, ["Content-Type": "audio/mpeg"], Data("ID3".utf8) + Data(count: 50))
    }
    let (d, e) = try await HttpTTS.synthesize(l[0], "你好", 1.5)
    XCTAssertEqual(e, "mp3")
    XCTAssertEqual(d.count, 53)
    XCTAssertTrue(seen.with { $0 }.contains("spd=15"))
    XCTAssertTrue(seen.with { $0 }.contains(URLText.encodeComponent("你好")) || seen.with { $0 }.contains("你好"))
  }

  // MARK: 網頁閱讀、訂閱、影音

  func testWebTocReadingOrder() async throws {
    let site = "https://webtoc.test"
    let rows = (1...569).reversed().map { "<li><a href='/c/\($0)'>第\($0)章 \($0)：標題</a></li>" }.joined()
    let page = "<h1>某書</h1><ul>" + rows + "</ul>"
    Stub.handler = { _ in (200, [:], Data(page.utf8)) }
    let (b, l, i) = try await WebReader.book(site + "/c/1", "<h1>第1章 1：標題</h1><a href='/toc'>目錄</a>")
    XCTAssertEqual(WebReader.displayTitle("第11章 11：標題"), "第11章 標題")
    XCTAssertEqual(WebReader.displayTitle("第1章 12：00"), "第1章 12：00")
    XCTAssertEqual(l.count, 569)
    XCTAssertEqual(i, 0)
    XCTAssertEqual(l.first?.title, "第1章 1：標題")
    XCTAssertEqual(l.dropFirst().first?.url, site + "/c/2")
    XCTAssertEqual(l.last?.index, 568)
    XCTAssertEqual(b.lastChapter, "第569章 569：標題")
    XCTAssertEqual(WebReader.readingOrder(l), l)
    let old = l.reversed().enumerated().map { BookChapter(title: $1.title, url: $1.url, index: $0) }
    ChapterStore.saveToc(b, old)
    let cached = try XCTUnwrap(ChapterStore.loadToc(b))
    XCTAssertEqual(cached, l)
    XCTAssertEqual(WebReader.index(568, title: "第1章 1：標題", in: cached), 0)
    XCTAssertEqual(WebReader.index(300, title: "未命名", in: cached), 300)
    let marks = Bookmarks.shared
    let mark = marks.add(b, chapter: 567, title: "第2章 2：標題", pos: 47, text: "測試")
    defer { marks.remove(mark.id) }
    marks.alignWebChapters(b.bookUrl, cached)
    XCTAssertEqual(marks.inRange(b.bookUrl, 1, 46..<50)?.id, mark.id)
    func toc(_ titles: [String]) -> [BookChapter] {
      titles.enumerated().map { BookChapter(title: $1, url: "/\($0)", index: $0) }
    }
    let titles = ["尾聲", "第四章", "第三章", "番外", "第二章", "第一章", "序章"]
    XCTAssertEqual(WebReader.readingOrder(toc(titles)).map(\.title), Array(titles.reversed()))
    let mixed = toc(["第四章", "第三章", "第一章", "第二章", "第三章", "第四章"])
    XCTAssertEqual(WebReader.readingOrder(mixed), mixed)
    XCTAssertEqual(WebReader.index(0, title: "第三章", in: mixed), 0)
  }

  func testAutomaticChapterRequest() throws {
    let page = try XCTUnwrap(URL(string: "https://alicesw5.homes/read/12"))
    let hint = "❌ 正文获取失败：请通过浏览器正常访问阅读页面。"
    XCTAssertTrue(WebReader.shouldOpenChapter(page, notice: hint))
    XCTAssertTrue(WebReader.shouldOpenChapter(page, notice: "請通過瀏覽器正常訪問閱讀頁面"))
    XCTAssertFalse(WebReader.shouldOpenChapter(page, notice: "❌ 正文获取失败：请先登录"))
    XCTAssertFalse(WebReader.shouldOpenChapter(page, notice: "🔒 本章为付费章节"))
    for url in ["https://alicesw5.homes.example.org/read/12", "http://alicesw5.homes/read/12", "https://alicesw5.homes/books/12"] {
      XCTAssertFalse(WebReader.shouldOpenChapter(try XCTUnwrap(URL(string: url)), notice: hint))
    }
  }

  func testReadingPageHandoff() async throws {
    let site = "https://pages.test"
    let b = Book(["bookUrl": site + "/api/v1/books/11", "origin": site])
    var ch = BookChapter(title: "章名", url: site + "/api/v1/chapters/832?test=1", index: 0)
    XCTAssertEqual(WebReader.readingURL(b, ch)?.absoluteString, site + "/read/832")
    let para = String(repeating: "他走到湖邊，眼前一片開闊。", count: 12)
    let text = try XCTUnwrap(WebReader.displayedChapter("章名\n" + para, title: ch.title))
    XCTAssertEqual(text, para)
    XCTAssertNil(WebReader.displayedChapter("請先登入\n" + para, title: ch.title))
    XCTAssertNil(WebReader.displayedChapter("載入中", title: ch.title))
    let store = ChapterStore()
    await store.rememberDisplayed(b, ch, text)
    let restored = try await store.content(b, nil, [ch], 0, on: w)
    XCTAssertEqual(restored, [.text(para)])
    XCTAssertFalse(ChapterStore.isCached(b, ch))
    ch.url = "https://another.test/api/v1/chapters/832"
    XCTAssertNil(WebReader.readingURL(b, ch))
    ch.url = site + "/api/v1/chapters/not-an-id"
    XCTAssertNil(WebReader.readingURL(b, ch))
  }

  func testWebReader() async throws {
    let para = String(repeating: "他推開門，看見院子裡落滿了雪。", count: 20)
    let page = """
      <html><head><title>第2章 風雪_某書_某站</title><meta property="og:novel:author" content="某人"></head><body><nav>首頁</nav><h1>第2章 風雪</h1>
      <div><a href="/b/1.html">上一章</a><a href="/b/">目錄</a><a href="/b/3.html">下一章</a></div>
      <div id="content">第2章 風雪<br>\(para)<br>加入書籤<p>第二段\(para)</p><div class="ad">廣告文字</div></div></body></html>
      """
    let p = WebReader.analyze(page, "https://w.com/b/2.html", block: [".ad"])
    XCTAssertEqual(p.next, "https://w.com/b/3.html")
    XCTAssertEqual(p.toc, "https://w.com/b/")
    XCTAssertFalse(p.nextIsPage)
    XCTAssertEqual(p.author, "某人")
    XCTAssertEqual(p.text.components(separatedBy: "\n").count, 2)
    XCTAssertFalse(p.text.contains("廣告") || p.text.contains("書籤"))
    let list = "<h1>某書</h1><a href='/x'>登入</a><ul>" + (1...8).map { "<li><a href='/b/\($0).html'>第\($0)章 標題</a></li>" }.joined() + "</ul>"
    Stub.handler = { r in r.url?.path == "/b/" || r.url?.path == "/b" ? (200, [:], Data(list.utf8)) : (404, [:], Data()) }
    let (b, l, i) = try await WebReader.book("https://w.com/b/2.html", page)
    XCTAssertEqual(b.name, "某書")
    XCTAssertEqual(l.count, 8)
    XCTAssertEqual(i, 1)
    XCTAssertEqual(WebData.resolve("a.com/x"), "https://a.com/x")
    XCTAssertTrue(WebData.resolve("斗破 蒼穹").contains("search?q="))
  }

  func testRss() async throws {
    let xml = """
      <?xml version="1.0"?><rss><channel><title>站</title><item><title>甲 &amp; 乙</title><link>https://r.com/1</link><pubDate>今天</pubDate>
      <description><![CDATA[<img src="https://r.com/a.jpg"><p>內容</p>]]></description></item></channel></rss>
      """
    let l = RssEngine.feed(xml, "https://r.com/feed")
    XCTAssertEqual(l.count, 1)
    XCTAssertEqual(l[0].title, "甲 & 乙")
    XCTAssertEqual(l[0].link, "https://r.com/1")
    XCTAssertEqual(l[0].image, "https://r.com/a.jpg")
    XCTAssertEqual(l[0].text, "內容")
    let atom = "<feed><entry><title>丙</title><link rel='alternate' href='/2'/><updated>x</updated><summary>s</summary></entry></feed>"
    XCTAssertEqual(RssEngine.feed(atom, "https://r.com/feed").first?.link, "https://r.com/2")
    let s = RssSource.parse("[{\"sourceUrl\":\"https://r.com\",\"sourceName\":\"站\",\"sortUrl\":\"新::https://r.com/n\\n舊::https://r.com/o\",\"ruleArticles\":\"class.a\",\"ruleTitle\":\"tag.b@text\",\"ruleLink\":\"tag.a@href\"}]")
    XCTAssertEqual(s.count, 1)
    let e = RssEngine(s: s[0]), sorts = try await e.sorts()
    XCTAssertEqual(sorts.map(\.name), ["新", "舊"])
    Stub.handler = { _ in (200, [:], Data("<div class='a'><b>題</b><a href='/z'>x</a></div>".utf8)) }
    let (a, n) = try await e.articles(sorts[0].url, page: 1)
    XCTAssertEqual(a.first?.title, "題")
    XCTAssertEqual(a.first?.link, "https://r.com/z")
    XCTAssertNil(n)
  }

  func testMediaURL() throws {
    let a = try MediaURL.resolve("https://a.com/x.mp3,{\"headers\":{\"Referer\":\"https://b.com\"}}", "")
    XCTAssertEqual(a.url, "https://a.com/x.mp3")
    XCTAssertEqual(a.headers["Referer"], "https://b.com")
    XCTAssertEqual(try MediaURL.resolve("/v/1.m3u8", "https://a.com/p").url, "https://a.com/v/1.m3u8")
    XCTAssertEqual(try MediaURL.resolve("<source src=\"https://a.com/x?a=1&amp;b=2\">", "").url, "https://a.com/x?a=1&b=2")
    XCTAssertThrowsError(try MediaURL.resolve("沒有", "https://a.com"))
  }

  // MARK: 漫畫翻譯

  /// 照氣泡分字、句子拆兩格、按詞換行
  func testMangaBubbles() {
    func b(_ t: String, _ x: Double, _ y: Double, _ w: Double, _ h: Double) -> MangaBox { MangaBox(text: t, x: x, y: y, w: w, h: h) }
    // 兩個氣泡貼在一起，光看距離會併成一格
    let lines = [b("明日の朝", 0.60, 0.10, 0.04, 0.2), b("早くから", 0.55, 0.10, 0.04, 0.2), b("みんなで", 0.49, 0.10, 0.04, 0.2), b("海へ行こう", 0.44, 0.10, 0.04, 0.2), b("ドン", 0.1, 0.8, 0.1, 0.05), b("別の", 0.1, 0.5, 0.1, 0.03)]
    let finds = [MangaFind(.bubble, b("", 0.535, 0.05, 0.13, 0.3), 0.9), MangaFind(.bubble, b("", 0.42, 0.05, 0.12, 0.3), 0.9), MangaFind(.text, b("", 0.545, 0.09, 0.1, 0.22), 0.9), MangaFind(.text, b("", 0.435, 0.09, 0.1, 0.22), 0.9), MangaFind(.free, b("", 0.09, 0.79, 0.12, 0.07), 0.8), MangaFind(.free, b("", 0.44, 0.09, 0.1, 0.22), 0.5)]
    let l = MangaGroup.items(lines, finds, source: "ja", aspect: 1.5)
    XCTAssertEqual(l.map(\.box.text), ["明日の朝早くから", "みんなで海へ行こう", "別の", "ドン"])
    XCTAssertEqual(l.map(\.free), [false, false, false, true])
    XCTAssertEqual(l[0].bubble?.x, 0.535)
    XCTAssertEqual(MangaTrans.merge(lines, source: "ja", aspect: 1.5).count, 3, "沒有氣泡資料時照舊")
    XCTAssertEqual(MangaGroup.pairs(l), [[0, 1], [2], [3]])
    XCTAssertFalse(MangaGroup.unfinished("行こう！"))
    XCTAssertEqual(MangaGroup.join("明日の朝早くから…", "…みんなで"), "明日の朝早くから…みんなで")
    XCTAssertEqual(MangaGroup.join("I want to", "go home"), "I want to go home")
    let s = MangaGroup.split("明天一大早，大家一起去海邊吧", 8, 9)
    XCTAssertEqual(s.0, "明天一大早，")
    XCTAssertEqual(s.1, "大家一起去海邊吧")
    let t = MangaGroup.split("明天一大早大家一起去海邊吧", 8, 9)
    XCTAssertEqual(t.0 + t.1, "明天一大早大家一起去海邊吧")
    let u = MangaGroup.split("明天一早我們都去海灘吧", 8, 9)
    XCTAssertFalse(u.0.hasSuffix("我"), "詞不能切開：\(u)")

    let p = MangaLayout.pieces("你願意和我一起去海灘嗎？「好啊！」OK now")
    XCTAssertEqual(p.joined(), "你願意和我一起去海灘嗎？「好啊！」OK now")
    XCTAssertTrue(p.contains { $0.hasPrefix("海灘") }, "\(p)")
    XCTAssertFalse(p.contains { "？！」".contains($0.first!) || $0.hasSuffix("「") }, "標點不能自己一段：\(p)")
    XCTAssertEqual(MangaLayout.letters(["海灘", "嗎？"]), ["海", "灘", "嗎？"])
    XCTAssertEqual(MangaLayout.fill(["一起", "去", "海灘", "嗎？"], rows: 2, width: { CGFloat($0.count) }, room: { [4, 5][$0] }), ["一起去", "海灘嗎？"])
    XCTAssertNil(MangaLayout.fill(["一起", "去", "海灘", "嗎？"], rows: 1, width: { CGFloat($0.count) }, room: { _ in 4 }))
    let box = [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 20), CGPoint(x: 0, y: 20)]
    XCTAssertEqual(MangaLayout.half(box, 5, 8, center: 4), 4)
    XCTAssertEqual(MangaLayout.half(box, 5, 8, center: 12, flip: true), 8)
    XCTAssertEqual(MangaLayout.half(box, 5, 8, center: 12), 0)
  }

  private func canvas(_ w: Int, _ h: Int, _ f: (CGContext) -> Void) -> CGImage {
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.setFillColor(gray: 1, alpha: 1)
    c.fill(CGRect(x: 0, y: 0, width: w, height: h))
    // 左上角是原點
    c.translateBy(x: 0, y: CGFloat(h))
    c.scaleBy(x: 1, y: -1)
    f(c)
    return c.makeImage()!
  }
  private func letter(_ c: CGContext, _ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat) {
    let a = NSAttributedString(string: s, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("HiraMinProN-W6" as CFString, size, nil)])
    c.saveGState()
    c.textMatrix = .identity
    c.translateBy(x: x, y: y + size * 0.88)
    c.scaleBy(x: 1, y: -1)
    c.textPosition = .zero
    CTLineDraw(CTLineCreateWithAttributedString(a), c)
    c.restoreGState()
  }

  func testShelfOrder() {
    func b(_ n: String, _ g: String = "", add: Double = 0, up: Double = 0) -> Book { Book(["name": n, "bookUrl": n, "origin": "x", "group": g, "addTime": add, "updateTime": up]) }
    let l = [b("乙", "B", add: 1, up: 5), b("第10集", "A"), b("第2集", "C", add: 9), b("丁", "A", up: 7)]
    XCTAssertEqual(ShelfOrder.sort(l, "recent").map(\.name), l.map(\.name))
    XCTAssertEqual(ShelfOrder.sort(l, "added").map(\.name), ["第2集", "乙", "第10集", "丁"])
    XCTAssertEqual(ShelfOrder.sort(l, "update").map(\.name), ["丁", "乙", "第10集", "第2集"])
    let n = ShelfOrder.sort(l, "name").map(\.name)
    XCTAssertLessThan(n.firstIndex(of: "第2集")!, n.firstIndex(of: "第10集")!)
    // 沒排過照書架；排過就不跟著書跑，新的放後面，沒書的不出現
    XCTAssertEqual(ShelfOrder.folders(l, []), ["B", "A", "C"])
    XCTAssertEqual(ShelfOrder.folders(l.reversed(), ["B", "沒了", "A"]), ["B", "A", "C"])
    XCTAssertEqual(ShelfOrder.place(["B", "A", "C"], "B", at: "C"), ["A", "C", "B"])
    XCTAssertEqual(ShelfOrder.place(["B", "A", "C"], "C", at: "B"), ["C", "B", "A"])
    let d = Book(l[0].dict)
    XCTAssertEqual([d.addTime, d.updateTime], [1, 5])
  }

  /// 只塗氣泡裡面，框線留著；氣泡外只蓋掉字；直排轉成橫的讀得到
  func testMangaPaint() throws {
    let i = canvas(600, 600) { c in
      c.setFillColor(gray: 0.7, alpha: 1)
      c.fill(CGRect(x: 0, y: 0, width: 600, height: 600))
      c.setFillColor(gray: 1, alpha: 1)
      c.setStrokeColor(gray: 0, alpha: 1)
      c.setLineWidth(5)
      c.fillEllipse(in: CGRect(x: 300, y: 40, width: 240, height: 400))
      c.strokeEllipse(in: CGRect(x: 300, y: 40, width: 240, height: 400))
      for (k, t) in ["明日の朝", "早くから"].enumerated() { for (n, ch) in t.enumerated() { letter(c, String(ch), 430 - CGFloat(k) * 54, 140 + CGFloat(n) * 46, 42) } }
      for (n, ch) in "夜だった".enumerated() { letter(c, String(ch), 80, 200 + CGFloat(n) * 56, 50) }
    }
    let p = MangaTrans.Pixels(i)
    func b(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> MangaBox { MangaBox(text: "", x: x / 600, y: y / 600, w: w / 600, h: h / 600) }
    let text = b(372, 136, 104, 190), s = try XCTUnwrap(MangaPaint.shape(p, text, b(297, 37, 246, 406)))
    XCTAssertEqual(s.bg, 0xFFFF_FFFF)
    let pts = stride(from: 0, to: s.points.count, by: 2).map { CGPoint(x: s.points[$0] * 600, y: s.points[$0 + 1] * 600) }
    XCTAssertGreaterThan(pts.count, 12)
    for q in pts {
      let u = (q.x - 420) / 120, v = (q.y - 240) / 200, r = (u * u + v * v).squareRoot()
      XCTAssertTrue((0.9...0.995).contains(r), "輪廓要貼著框線裡面：\(q) \(r)")
    }
    let w = try XCTUnwrap(MangaPaint.shape(p, text, nil))
    XCTAssertGreaterThan(w.points.count, 8, "沒有偵測到氣泡也找得到輪廓")

    let e = try XCTUnwrap(MangaPaint.erase(p, b(78, 198, 56, 224)))
    XCTAssertTrue(e.dark)
    let png = try XCTUnwrap(CGImageSourceCreateWithData(e.png as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
    var small = MangaTrans.Pixels(data: [UInt8](repeating: 0, count: png.width * png.height * 4), width: png.width, height: png.height)
    small.data.withUnsafeMutableBytes { d in
      CGContext(data: d.baseAddress, width: png.width, height: png.height, bitsPerComponent: 8, bytesPerRow: png.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.draw(png, in: CGRect(x: 0, y: 0, width: png.width, height: png.height))
    }
    // 補上去的顏色要接近旁邊的灰
    let gray = Int(p.data[(20 * 600 + 20) * 4])
    var far = 0, solid = 0, sum = 0
    for k in stride(from: 0, to: small.data.count, by: 4) where small.data[k + 3] == 255 {
      solid += 1
      sum += Int(small.data[k])
      if abs(Int(small.data[k]) - gray) > 25 { far += 1 }
    }
    XCTAssertGreaterThan(solid, 200)
    XCTAssertLessThan(Double(far) / Double(max(solid, 1)), 0.05, "底 \(gray)，補成 \(sum / max(solid, 1))")

    let sheet = try XCTUnwrap(MangaUpright.sheet(p, [text, b(78, 198, 56, 224)]))
    XCTAssertEqual(sheet.rows.map(\.box), [0, 0, 1])
    let got = MangaUpright.texts(sheet, try MangaTrans.vision(sheet.image, "ja"), 2)
    XCTAssertEqual(got, ["明日の朝早くから", "夜だった"])
  }

  func testMangaTranslate() throws {
    func b(_ t: String, _ x: Double, _ y: Double, _ w: Double, _ h: Double) -> MangaBox { MangaBox(text: t, x: x, y: y, w: w, h: h) }
    let v = MangaTrans.merge([b("行こう", 0.60, 0.1, 0.03, 0.12), b("さあ", 0.64, 0.1, 0.03, 0.10), b("別の泡", 0.1, 0.6, 0.03, 0.12)], source: "ja")
    XCTAssertEqual(v.map(\.text), ["さあ行こう", "別の泡"])
    XCTAssertTrue(v[0].vertical)
    let h = MangaTrans.merge([b("WORLD", 0.1, 0.13, 0.2, 0.02), b("HELLO", 0.1, 0.1, 0.2, 0.02)])
    XCTAssertEqual(h.map(\.text), ["HELLO WORLD"])
    // 條漫：高度是寬的 15 倍，上下兩個對話框不能黏在一起
    let t = MangaTrans.merge([b("上面", 0.3, 0.100, 0.2, 0.003), b("下面", 0.3, 0.115, 0.2, 0.003)], aspect: 15)
    XCTAssertEqual(t.map(\.text), ["上面", "下面"])
    XCTAssertEqual(t[0].y, 0.1, accuracy: 0.0001)
    XCTAssertEqual(MangaTrans.googleReply("[\"甲\",\"乙\"]", 2), ["甲", "乙"])
    XCTAssertEqual(MangaTrans.googleReply("[[\"甲\",\"ja\"]]", 1), ["甲"])
    XCTAssertNil(MangaTrans.googleReply("[\"甲\"]", 2))
    let r = MangaTrans.parse("<think>x</think>```json\n{\"lines\":[{\"id\":1,\"text\":\"乙\"},{\"id\":0,\"text\":\"甲\"}],\"names\":{\"太郎\":\"太郎君\",\"12\":\"x\"}}\n```", 2)
    XCTAssertEqual(r?.texts, ["甲", "乙"])
    XCTAssertEqual(r?.names, ["太郎": "太郎君"])
    XCTAssertEqual(MangaTrans.parse("1. 甲\n2. 乙", 2)?.texts, ["甲", "乙"])
    let g = MangaTrans.regions("[{\"box\":[100,200,300,250],\"text\":\"嗨\"}]")
    XCTAssertEqual(g.first?.x, 0.2)
    XCTAssertEqual(g.first?.vertical, true)
    let px = MangaTrans.Pixels(data: [UInt8](repeating: 250, count: 400), width: 10, height: 10)
    XCTAssertEqual(MangaTrans.colors(px, b("", 0.2, 0.2, 0.5, 0.5)).0, 0xFFFC_FCFC)
    XCTAssertTrue(MangaTrans.defaultPrompt("$target").contains("「$target」"))
  }

  func testOfflineVoiceFiles() throws {
    // tar：一般檔、長檔名、零長度，分成很小的塊餵
    func block(_ name: String, _ body: String, _ kind: Character = "0") -> Data {
      var h = [UInt8](repeating: 0, count: 512)
      for (i, b) in name.utf8.prefix(100).enumerated() { h[i] = b }
      for (i, b) in String(format: "%011o", body.utf8.count).utf8.enumerated() { h[124 + i] = b }
      h[156] = kind.asciiValue!
      let d = Data(body.utf8)
      return Data(h) + d + Data(count: (512 - d.count % 512) % 512)
    }
    let long = "m/" + String(repeating: "a", count: 120) + ".fst"
    let tar = block("m/tokens.txt", "abc") + block("m/big.onnx", String(repeating: "x", count: 700)) + block("././@LongLink", long + "\0", "L") + block(long, "z") + block("m/lexicon.txt", "") + block("../evil", "no") + Data(count: 1024)
    let to = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), w = TarWriter(to)
    for a in stride(from: 0, to: tar.count, by: 77) { try w.feed(tar.subdata(in: a..<min(a + 77, tar.count))) }
    XCTAssertEqual(try Data(contentsOf: to.appendingPathComponent("m/big.onnx")).count, 700)
    XCTAssertFalse(FileManager.default.fileExists(atPath: to.deletingLastPathComponent().appendingPathComponent("evil").path))
    let v = try OfflineVoice.detect(to, id: "v")
    XCTAssertEqual(v.kind, "vits")
    XCTAssertEqual(v.files["model"], "m/big.onnx")
    XCTAssertEqual(v.files["lexicon"], "m/lexicon.txt")
    XCTAssertEqual(v.files["ruleFsts"], long)
    XCTAssertEqual(WAV.make([0, 1, -1], 24000).count, 50)
    // 對話框去重、解碼、清理
    let f: [Float] = [50, 50, 40, 40, 0.9, 1, 0, 52, 50, 40, 40, 0.8, 1, 0, 90, 90, 10, 10, 0.2, 1, 0]
    XCTAssertEqual(LocalTrans.boxes(f, cols: 7, w: 100, h: 100).count, 1)
    XCTAssertEqual(LocalTrans.decode([2, 5, 6, 3], ["", "", "", "", "", "天", "##気"]), "天気")
    XCTAssertEqual(LocalTrans.clean("<think>\n\n</think>\n譯文：「你好」"), "你好")
  }

  /// 聚合書源：搜尋結果的 tab、目錄規則裡的 book.type 都要換成對應的類型
  func testAggregatorTypes() async throws {
    let s = BookSource([
      "bookSourceUrl": "聚合類型", "bookSourceName": "聚合", "searchUrl": "https://t.test/s",
      "ruleSearch": ["bookList": "$.data", "name": "$.n", "bookUrl": "<js>`data:;base64,${java.base64Encode(JSON.stringify({tab:result.tab}))},{\"type\":\"d\"}`</js>"],
      "ruleBookInfo": ["tocUrl": "<js>'https://t.test/toc'</js>"],
      "ruleToc": ["chapterList": "<js>const t=JSON.parse(java.hexDecodeToString(book.bookUrl.indexOf('data:')===0?'7b7d':'7b7d'));book.type=java.getAppVariant?(2*2):8;result</js>$", "chapterName": "$.t", "chapterUrl": "$.u"],
    ])
    Stub.handler = { r in
      r.url!.path == "/s" ? (200, [:], Data(#"{"data":[{"n":"甲","tab":"听书"},{"n":"乙","tab":"漫画"},{"n":"丙","tab":"小说"},{"n":"丁","tab":"短剧"}]}"#.utf8)) : (200, [:], Data(#"[{"t":"一","u":"https://t.test/1"}]"#.utf8))
    }
    let web = WebBook(s, on: .reader), l = try await web.search("x")
    XCTAssertEqual(l.map(\.type), [1, 2, 0, 4])
    XCTAssertEqual(l.map(\.guessed), [1, 2, 0, 4])
    let (b, c) = try await web.full(try await web.info(l[2]).0)
    XCTAssertEqual(c.count, 1)
    XCTAssertEqual(b.type, 4, Log.all.suffix(5).joined(separator: "\n"))
    var mine = l[2]
    mine.customFields = ["type"]
    let kept = try await web.full(mine).0.type
    XCTAssertEqual(kept, 0)
    XCTAssertEqual([0, 1, 2, 3, 4, 8, 32, 64, 256 + 8, 256 + 32].map(Book.kind(script:)), [0, 1, 2, 4, 4, 0, 1, 2, 0, 1])
  }

  /// loginCheckJs 可以換掉回應；播放網址不會抓到網頁裡的樣式表
  func testLoginCheckAndMedia() async throws {
    let s = BookSource([
      "bookSourceUrl": "https://c.test", "bookSourceName": "檢查", "bookSourceType": 1, "searchUrl": "/s?w={{key}}",
      "loginCheckJs": "if (result.body().includes('跳轉')) {\n\ta = \torg.jsoup.Jsoup.parse(result.body())\n\turl = source.key+a.select('.go a').attr('href')\n\tresult = java.connect(url)\n}\nif (result.body().includes('空')) { java.getStrResponse() } else result",
      "ruleSearch": ["bookList": "$.data[*]", "name": "$.n", "bookUrl": "$.u"],
      "ruleContent": ["content": "<js>java.startBrowser('https://c.test/x','');result</js>"],
    ])
    let n = Locked(0)
    Stub.handler = { r in
      switch r.url!.path {
      case "/s": return (200, [:], Data("<div class='go'><a href='/real'>跳轉</a></div>".utf8))
      case "/real": return (200, [:], Data(#"{"data":[{"n":"有聲書","u":"/b"}]}"#.utf8))
      default:
        n.with { $0 += 1 }
        return (200, [:], Data("<html><head><link href='https://c.test/a.css'></head><script>var u='//cdn.test/1.mp3?k=1&amp;t=2';</script></html>".utf8))
      }
    }
    let web = WebBook(s, on: .reader), l = try await web.search("x")
    XCTAssertEqual(l.map(\.name), ["有聲書"], Log.all.suffix(5).joined(separator: "\n"))
    let opened = Locked(false), old = host.openBrowser
    host.openBrowser = { _, _, _ in opened.with { $0 = true } }
    defer { host.openBrowser = old }
    let raw = try await web.raw(BookChapter(title: "一", url: "https://c.test/1", index: 0), book: l[0])
    XCTAssertFalse(opened.with { $0 })
    XCTAssertEqual(try MediaURL.resolve(raw, "").url, "https://cdn.test/1.mp3?k=1&t=2")
    XCTAssertThrowsError(try MediaURL.resolve("<html><link href='https://c.test/a.css'></html>", ""))
    XCTAssertEqual(try MediaURL.resolve(#"{"url":"https:\/\/a.com\/1.m4a"}"#, "").url, "https://a.com/1.m4a")
    XCTAssertEqual(try MediaURL.resolve("【提示】\n播放直链：\nhttps://a.com/v?id=1", "").url, "https://a.com/v?id=1")
    let t: String = try await ScriptWorker.reader.run { w in JSON.text(w.context(s).eval("java.t2s('體驗')+java.toNumChapter('第一百二十三章 x')+java.toNumChapter('第十章')")) }
    XCTAssertEqual(t, "体验第123章 x第10章")
  }

  func testHTTPReply() throws {
    let plain = Data("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello多餘".utf8)
    let chunk = Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n6;x=1\r\n world\r\n0\r\n\r\n".utf8)
    for (d, want) in [(plain, "hello"), (chunk, "hello world")] {
      for step in [1, 7, 500] {
        var r = HTTPReply(), out = Data(), i = 0
        while i < d.count, !r.done {
          out += try r.feed(d.subdata(in: i..<min(i + step, d.count)))
          i += step
        }
        XCTAssertEqual(String(decoding: out, as: UTF8.self), want)
        XCTAssertTrue(r.done)
        XCTAssertEqual(r.code, 200)
      }
    }
  }

  func testKindAndFont() throws {
    let audio = BookSource(["bookSourceUrl": "a", "bookSourceName": "a", "bookSourceType": 1])
    var b = Book(["bookUrl": "https://a.test/1", "name": "x"])
    XCTAssertEqual(b.kind(in: audio), 1)
    XCTAssertEqual(b.kind(in: nil), 0)
    b.customFields = ["type"]
    XCTAssertEqual(b.kind(in: audio), 0)
    b.type = 4
    XCTAssertEqual(b.kind(in: audio), 4)

    let u = URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Arial Unicode.ttf")
    try XCTSkipUnless(FileManager.default.fileExists(atPath: u.path))
    XCTAssertTrue(FontFiles.add("t1", u))
    var s = PageStyle(width: 300, height: 500)
    s.font = "t1"
    func name(_ s: PageStyle) -> String {
      let l = Typesetter.layout(title: "", blocks: [.text("春眠不覺曉處處聞啼鳥")], style: s, imageData: { _ in nil })
      let lines = CTFrameGetLines(l.pages[0].frame) as! [CTLine]
      let runs = CTLineGetGlyphRuns(lines[lines.count - 1]) as! [CTRun]
      let f = (CTRunGetAttributes(runs[0]) as NSDictionary)[kCTFontAttributeName as String] as! CTFont
      return CTFontCopyPostScriptName(f) as String
    }
    XCTAssertEqual(name(s), "ArialUnicodeMS")
    s.font = "不存在"
    XCTAssertNotEqual(name(s), "ArialUnicodeMS")
    XCTAssertFalse(FontFiles.add("bad", URL(fileURLWithPath: "/etc/hosts")))
  }

  /// POST 的選項有換行、簽名標頭時要照樣送出
  func testPostWithOptions() async throws {
    let got = Locked<[String: String]>([:])
    Stub.handler = { r in
      got.with { $0 = r.allHTTPHeaderFields ?? [:]; $0["m"] = r.httpMethod }
      return (200, [:], Data(#"{"url":"https://c.test/1.mp3"}"#.utf8))
    }
    let s = BookSource(["bookSourceUrl": "https://p.test", "bookSourceName": "p", "bookSourceType": 1, "header": #"{"Referer":"https://p.test"}"#])
    let t: String = try await ScriptWorker.reader.run { w in
      JSON.text(w.context(s).eval("var u='https://p.test/play,'+JSON.stringify({body:'nid=a&cid=b&sort=read',headers:{sc:'1_2',sp:'x-_'},method:'POST'},null,2);JSON.parse(java.ajax(u)).url"))
    }
    XCTAssertEqual(t, "https://c.test/1.mp3")
    let h = got.with { $0 }
    XCTAssertEqual(h["m"], "POST")
    XCTAssertEqual(h["sc"] ?? h["Sc"], "1_2")
    XCTAssertEqual(h["Referer"], "https://p.test")
    XCTAssertEqual(h["Content-Type"], "application/x-www-form-urlencoded")
    XCTAssertTrue(Log.all.last?.contains("HTTP 200") == true)
  }

  /// 只走 IPv4 的下載：轉址、標頭、內容都要對
  func testIPv4Download() async throws {
    let l = try NWListener(using: .tcp), q = DispatchQueue(label: "srv"), body = Data((0..<300_000).map { UInt8($0 % 251) }), seen = Locked("")
    let up = expectation(description: "listen")
    l.stateUpdateHandler = { if case .ready = $0 { up.fulfill() } }
    l.newConnectionHandler = { c in
      c.start(queue: q)
      c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { d, _, _, _ in
        let r = String(decoding: d ?? Data(), as: UTF8.self)
        seen.with { $0 += r }
        let out: Data
        if r.hasPrefix("GET /go") { out = Data("HTTP/1.1 302 Found\r\nLocation: /a%7Cb?x=1%3D\r\nContent-Length: 0\r\n\r\n".utf8) }
        else if r.hasPrefix("GET /none") { out = Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n".utf8) }
        else { out = Data("HTTP/1.1 200 OK\r\nContent-Length: \(body.count)\r\n\r\n".utf8) + body }
        c.send(content: out, isComplete: true, completion: .contentProcessed { _ in })
      }
    }
    l.start(queue: q)
    await fulfillment(of: [up], timeout: 5)
    defer { l.cancel() }
    let u = "http://127.0.0.1:\(l.port!.rawValue)", f = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let c = try await IPv4.download(u + "/go", ["Referer": "https://r.test"], to: f)
    XCTAssertEqual(c, 200)
    XCTAssertEqual(try Data(contentsOf: f), body)
    XCTAssertTrue(seen.with { $0 }.contains("GET /a%7Cb?x=1%3D HTTP/1.1"))
    XCTAssertTrue(seen.with { $0 }.contains("Referer: https://r.test"))
    let e = try await IPv4.download(u + "/none", [:], to: f)
    XCTAssertEqual(e, 404)
  }

  func testSplash() throws {
    Prefs.shared.merge(["splashOff": [], "splashOn": true, "splashLast": ""])
    XCTAssertEqual(SplashStore.chosen, ["splash1", "splash2"])
    XCTAssertNotEqual(SplashStore.next(), SplashStore.next(), "兩張輪流")
    try SplashStore.add(Self.png)
    let mine = try XCTUnwrap(SplashStore.custom.first)
    XCTAssertTrue(SplashStore.chosen.contains(mine), "新加的自動選中")
    XCTAssertTrue(UserFiles.imported([]).contains { $0.path == "files/splash/" + mine })
    for x in SplashStore.builtin { SplashStore.toggle(x) }
    XCTAssertEqual(SplashStore.next(), mine)
    SplashStore.remove("splash1")
    SplashStore.remove(mine)
    XCTAssertNil(SplashStore.next())
    SplashStore.toggle("splash2")
    XCTAssertEqual(SplashStore.next(), "splash2")
    Prefs.shared.set("splashOn", false)
    XCTAssertNil(SplashStore.next())
    Prefs.shared.merge(["splashOff": [], "splashOn": true])
  }

  /// 本機書、字體、模型要能備份到檔案再完整放回去；已有的檔案不動，怪路徑不寫
  func testBackupUserFiles() throws {
    let fm = FileManager.default, tag = UUID().uuidString
    let b = try LocalBook.import(Data("第1章 起\n內容一\n\n第2章 承\n內容二".utf8), "備份\(tag).txt")
    let font = Paths.dir("fonts").appendingPathComponent(tag + ".ttf"), big = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    try big.write(to: font)
    let voice = OfflineVoice.root.appendingPathComponent(tag + "/dict/中文.onnx")
    try fm.createDirectory(at: voice.deletingLastPathComponent(), withIntermediateDirectories: true)
    try big.write(to: voice)
    defer { try? fm.removeItem(at: OfflineVoice.root.appendingPathComponent(tag)) }
    OfflineVoice.all = [OfflineVoice(id: tag, name: "測試", kind: "vits", files: ["tokens": "tokens.txt"])]
    Prefs.shared.set("customFonts", [["family": "f" + tag, "name": "甲", "file": tag + ".ttf"]])

    let u = fm.temporaryDirectory.appendingPathComponent(tag + ".zip"), items = UserFiles.imported([b]) + [UserFiles.Item(path: "files/tts_voices/\(tag)/dict/中文.onnx", file: voice, bytes: big.count)]
    defer { try? fm.removeItem(at: u) }
    let last = Locked(0.0)
    try Backup.write(Backup.content(sources: [], books: [b]), items, to: u) { p in last.with { $0 = p } }
    XCTAssertEqual(last.with { $0 }, 1, accuracy: 0.001)

    // 換一支手機：檔案都不在，另外匯入過一個字體
    try fm.removeItem(at: font)
    try fm.removeItem(at: OfflineVoice.root.appendingPathComponent(tag))
    try fm.removeItem(at: ChapterStore.bookDir(b))
    XCTAssertTrue(ChapterStore.missingFile(b))
    OfflineVoice.all = []
    Prefs.shared.set("customFonts", [["family": "other", "name": "乙", "file": "x.ttf"]])

    let c = try Backup.read(file: u)
    XCTAssertEqual(c.books.first?.bookUrl, b.bookUrl)
    XCTAssertFalse(c.files.keys.contains { $0.hasPrefix("files/") }, "大檔案不讀進記憶體")
    XCTAssertGreaterThanOrEqual(try UserFiles.install(u) { _ in }, 4)
    Backup.apply(c)
    XCTAssertEqual(try Data(contentsOf: font), big)
    XCTAssertEqual(try Data(contentsOf: voice), big)
    XCTAssertFalse(ChapterStore.missingFile(b))
    XCTAssertEqual(ChapterStore.localTextToc(b)?.count, 2)
    XCTAssertEqual(OfflineVoice.all.map(\.id), [tag])
    XCTAssertEqual((Prefs.shared.list("customFonts") ?? []).compactMap { ($0 as? [String: Any])?["name"] as? String }, ["甲", "乙"])

    try Data("自己的".utf8).write(to: font)
    XCTAssertEqual(try UserFiles.install(u) { _ in }, 0)
    XCTAssertEqual(try Data(contentsOf: font), Data("自己的".utf8))
    for p in ["files/fonts/../x", "files/other/x", "files/fonts", "files/fonts//x", "x/fonts/y"] { XCTAssertNil(UserFiles.place(p), p) }

    // 沒帶模型的備份：不列出不能用的聲音
    try fm.removeItem(at: OfflineVoice.root.appendingPathComponent(tag))
    Backup.apply(c)
    XCTAssertTrue(OfflineVoice.all.isEmpty)
    Prefs.shared.set("customFonts", [])
    try fm.removeItem(at: font)
  }

  func testSearchRank() {
    func level(_ key: String, _ name: String, author: String = "", kind: String = "", intro: String = "") -> Int {
      SearchRank(key).hit(Book(["name": name, "author": author, "kind": kind, "intro": intro, "bookUrl": "u"])).level
    }
    XCTAssertEqual(level("鬥羅", "斗罗"), 0)
    XCTAssertEqual(level("斗罗大陆", "鬥羅大陸(全本)"), 0)
    XCTAssertEqual(level("原神", "原神：旅人的故事"), 1)
    XCTAssertEqual(level("唐家三少", "神印王座", author: "唐家三少"), 1)
    XCTAssertEqual(level("原神", "穿越原神當店長"), 2)
    XCTAssertEqual(level("原神 貓娘", "貓娘在原神"), 2)
    XCTAssertEqual(level("貓娘", "日常", kind: "猫娘,校園"), 3)
    XCTAssertEqual(level("星見亞", "絕區零：星見雅"), 3)
    XCTAssertEqual(level("崩壞", "旅途", intro: "從崩坏世界開始"), 4)
    XCTAssertEqual(level("原神", "元神出竅", intro: "修仙"), SearchRank.unrelated, "兩個字的同音不算")
    XCTAssertEqual(level("鳴潮", "無敵贅婿", intro: "熱門"), SearchRank.unrelated)
    XCTAssertEqual(SearchRank("原神").hit(Book(["name": "原神", "bookUrl": "u"])).title, .same)
    XCTAssertTrue(SearchRank.related("崩坏").contains("星穹鐵道"))
  }

  /// 簡體 GBK 站：繁體要先轉、POST 用 GBK 編碼、搜尋太頻繁要說清楚
  func testSearchGBKAndCooldown() async throws {
    let id = "https://gb-\(UUID().uuidString).test"
    let s = BookSource(["bookSourceUrl": id, "bookSourceName": "g", "searchUrl": "/e/search/index.php,{\"charset\":\"gb2312\",\"method\":\"POST\",\"body\":\"keyboard={{key}}&show=title&classid=0\"}",
      "ruleSearch": ["bookList": ".bk", "name": "h3@text##\\((全本|完结|\\d+[-~]\\d+)\\)$", "author": ".booknews@textNodes##作者[:：]\\s*|\\s+$", "intro": "p@text", "bookUrl": "h3 a@href##([^,]+)$##$1,{\"charset\":\"gbk\"}"]])
    let paths = Locked<[String]>([]), slow = Locked(false)
    Stub.handler = { r in
      var body = ""
      if let i = r.httpBodyStream {
        i.open()
        var b = [UInt8](repeating: 0, count: 4096)
        let n = max(i.read(&b, maxLength: 4096), 0)
        body = String(decoding: b.prefix(n), as: UTF8.self)
      }
      paths.with { $0.append("\(r.httpMethod ?? "") \(r.url!.path) \(body)") }
      if r.httpMethod == "POST" { return (302, ["Location": "result/?searchid=7"], Data()) }
      if slow.with({ $0 }) { return (200, [:], Charset.encode("<p>系统限制的搜索时间间隔为&nbsp;60&nbsp;秒</p>", "gbk")) }
      return (200, [:], Charset.encode("<div class=bk><h3><a href='/tongren/1.html'>斗罗之旅(全本)</a></h3><div class=booknews>作者：某人 <label class=date>1</label></div><p>简介</p></div>", "gbk"))
    }
    let l = try await WebBook(s, on: w).search("鬥羅")
    XCTAssertEqual(paths.with { $0.first }, "POST /e/search/index.php keyboard=%B6%B7%C2%DE&show=title&classid=0")
    XCTAssertEqual(paths.with { $0.count }, 2)
    XCTAssertEqual(l.first?.name, "斗罗之旅")
    XCTAssertEqual(l.first?.author, "某人")
    XCTAssertEqual(l.first?.bookUrl, id + "/tongren/1.html,{\"charset\":\"gbk\"}")

    slow.with { $0 = true }
    func wait() async -> Int? { do { _ = try await WebBook(s, on: w).search("原神"); return nil } catch { return (error as? SearchWait)?.seconds } }
    let first = await wait(), n = paths.with { $0.count }, second = await wait()
    XCTAssertEqual(first, 60)
    XCTAssertNotNil(second)
    XCTAssertEqual(paths.with { $0.count }, n, "冷卻中不再打擾網站")
  }

  /// 一般書源：先用原樣，沒有相關的再換另一種，並記住
  func testSearchForms() async throws {
    let id = UUID().uuidString, asked = Locked<[String]>([])
    func go(_ k: String) async throws -> [Book] {
      try await SearchForms.run(k, charset: "", id: id) { q in
        asked.with { $0.append(q) }
        return [Book(["name": q == "斗罗" ? "斗罗大陆" : "熱門書", "bookUrl": q])]
      }
    }
    let l = try await go("鬥羅")
    XCTAssertEqual(l.first?.name, "斗罗大陆")
    _ = try await go("鬥羅")
    XCTAssertEqual(asked.with { $0 }, ["鬥羅", "斗罗", "斗罗"])

    Stub.handler = { _ in (403, ["cf-mitigated": "challenge"], Data()) }
    let s = BookSource(["bookSourceUrl": "https://cf.test", "bookSourceName": "c", "searchUrl": "/s?k={{key}}", "header": #"{"User-Agent":"UA1"}"#, "ruleSearch": ["bookList": ".bk"]])
    do {
      _ = try await WebBook(s, on: w).search("x")
      XCTFail("要回報需要驗證")
    } catch {
      XCTAssertEqual((error as? SiteCheck)?.url, "https://cf.test/")
      XCTAssertEqual((error as? SiteCheck)?.userAgent, "UA1")
    }
    let t = Date()
    do { _ = try await withLimit(0.2) { self.blockingSleep() } ; XCTFail("要逾時") } catch { XCTAssertLessThan(Date().timeIntervalSince(t), 1) }
  }
  private func blockingSleep() { Thread.sleep(forTimeInterval: 1.5) }

  /// 搜尋結果第一個連結是分類、不是書頁時，要自己找到真正的書
  func testSearchLinkFallback() async throws {
    let h = "https://link.test", shelf = "<h1>同人小說</h1><a href='/tongren/9.html'>別本</a>"
    Stub.handler = { r in
      switch r.url!.path {
      case "/s": return (200, [:], Data("<div class=bk><a href='/tongren/'>分類</a><h3><a href='/tongren/7.html'>崩坏指北(全本)</a></h3></div><div class=bk><a>沒連結</a><h3>乙<a href='/tongren/8.html'>乙</a></h3></div>".utf8))
      case "/tongren": return (200, [:], Data(shelf.utf8))
      case "/tongren/7.html", "/tongren/8.html": return (200, [:], Data("<h1>書</h1><div class=book_list><a href='/tongren/7/1.html'>第1节</a></div>".utf8))
      case "/list": return (200, [:], Data("<title>搜尋</title><a href='/tongren/7.html'>崩坏指北</a>".utf8))
      default: return (200, [:], Data("<title>空頁</title>".utf8))
      }
    }
    let s = BookSource(["bookSourceUrl": h, "bookSourceName": "l", "searchUrl": "/s?k={{key}}", "ruleSearch": ["bookList": ".bk", "name": "h3@text", "bookUrl": "tag.a.0@href"], "ruleBookInfo": ["kind": "h2@text"],
      "ruleToc": ["chapterList": ".book_list a", "chapterName": "text", "chapterUrl": "href"]])
    let l = try await WebBook(s, on: w).search("崩坏")
    XCTAssertEqual(l.first?.bookUrl, h + "/tongren/", "書源的規則先照用")
    XCTAssertEqual(l.last?.bookUrl, h + "/tongren/8.html", "規則拿不到連結時用書名的")
    let (b, c) = try await BookLoader.update(l[0], s, on: w)
    XCTAssertEqual(b.bookUrl, h + "/tongren/7.html")
    XCTAssertEqual(c.map(\.url), [h + "/tongren/7/1.html"])
    // 重開 App 後不記得其他連結，也能從那一頁找；手機版網域換回書源的
    let again = try await BookLoader.update(Book(["name": "崩坏指北", "bookUrl": h + "/list", "origin": h]), s, on: w)
    XCTAssertEqual(again.0.bookUrl, h + "/tongren/7.html")
    XCTAssertEqual(BookLinks.others(Book(["name": "x", "bookUrl": "http://m.link.test/tongren/7.html", "origin": h]), page: nil, home: h), [h + "/tongren/7.html"])
    do {
      _ = try await BookLoader.update(Book(["name": "丙", "bookUrl": h + "/none", "origin": h]), s, on: w)
      XCTFail("應該說明目錄是空的")
    } catch { XCTAssertTrue(error.localizedDescription.contains("空頁")) }
  }

  func testSearchWords() {
    func d(_ n: String, _ k: String = "", _ i: String = "") -> SearchWords.Doc { SearchWords.Doc(Book(["name": n, "kind": k, "intro": i, "bookUrl": n])) }
    let good = [
      d("崩壞：星穹鐵道的旅人", "同人,星際", "三月七登上列車，前往仙舟羅浮，尋找景元將軍"), d("從崩壞開始的開拓者", "同人", "穿越星穹鐵道，遇見三月七與丹恆"),
      d("崩坏星穹铁道：无名客", "同人", "景元站在仙舟罗浮，等候三月七归队"), d("崩壞之律者降臨", "", "琪亞娜醒來，天命總部陷落"),
      d("崩壞學園日記", "", "琪亞娜跟芽衣吃飯"), d("我在崩壞當艦長", "", "艦長帶領琪亞娜作戰，偶爾玩星穹鐵道"),
    ]
    let l = SearchWords.mine("崩壞", good, [d("無敵贅婿", "都市", "戰神歸來")]).map(SearchRank.norm)
    for w in ["星穹铁道", "三月七", "琪亚娜"] { XCTAssertTrue(l.contains(w), "\(w)：\(l)") }
    for w in ["星穹", "穹铁道", "月七", "同人", "崩坏"] { XCTAssertFalse(l.contains(w), "\(w)：\(l)") }
    XCTAssertEqual(SearchWords.mine("崩壞", Array(good.prefix(2)), []), [])

    // 習慣：接著搜兩次、或點過之後又搜，才算
    SearchWords.forget()
    let t = Date()
    SearchWords.searched("測詞甲", now: t)
    SearchWords.searched("測詞乙", now: t + 20)
    XCTAssertEqual(SearchWords.all("測詞甲", []), [])
    SearchWords.searched("測詞甲", now: t + 1000)
    SearchWords.searched("測詞乙", now: t + 1030)
    XCTAssertEqual(SearchWords.all("测词甲", ["丙丙", "測詞乙"]), ["測詞乙", "丙丙"], "習慣排前面、不重複")
    SearchWords.hide("丙丙")
    XCTAssertEqual(SearchWords.all("測詞甲", ["丙丙"]), ["測詞乙"])
    SearchWords.forget()
    XCTAssertEqual(SearchWords.all("測詞甲", []), [])
    XCTAssertTrue(SearchWords.all("崩壞", []).contains("星穹鐵道"), "不夠時用內建的")
  }

  /// 書頁沒有章節、只有 TXT 下載時要講清楚；有章節連結就不是這種情況
  func testNoChapters() async throws {
    let nav = "<a href='/'>首页</a><a href='/tongren/'>同人小说</a><h1>書(1-1377)</h1><a href='/txt/2-7.html'>txt下载</a>"
    XCTAssertEqual(NoChapters.find(StrResponse(url: "https://n.test/tongren/7.html", body: nav))?.txt, "https://n.test/txt/2-7.html")
    XCTAssertNil(NoChapters.find(StrResponse(url: "https://n.test/tongren/7.html", body: nav + "<a href='/7/1.html'>第1节</a>")))
    XCTAssertNil(NoChapters.find(StrResponse(url: "https://n.test/", body: "<a href='/'>首页</a>")))
    Stub.handler = { _ in (200, [:], Data(nav.utf8)) }
    let s = BookSource(["bookSourceUrl": "https://n.test", "bookSourceName": "n", "ruleToc": ["chapterList": ".book_list a", "chapterName": "text", "chapterUrl": "href"]])
    do {
      _ = try await BookLoader.update(Book(["name": "書", "bookUrl": "https://n.test/tongren/7.html", "origin": "https://n.test"]), s, on: w)
      XCTFail("要說明沒有線上章節")
    } catch { XCTAssertTrue(error is NoChapters, "\(error)") }

    let gbk = String(data: Charset.encode("崩坏.txt", "gbk"), encoding: .isoLatin1)!
    XCTAssertEqual(LocalBook.fileName(gbk), "崩坏.txt")
    // iOS 用 Windows-1252 解：下載測試.txt
    XCTAssertEqual(LocalBook.fileName("\u{CF}\u{C2}\u{DD}d\u{153}y\u{D4}\u{2021}.txt"), "下載測試.txt")
    XCTAssertEqual(LocalBook.fileName("I\u{308}A\u{302}\u{DD}d\u{153}yO\u{302}\u{2021}.txt"), "下載測試.txt")
    XCTAssertEqual(LocalBook.fileName("café.txt"), "café.txt")
    XCTAssertEqual(LocalBook.fileName("%E6%9B%B8.txt"), "書.txt")
    XCTAssertEqual(LocalBook.fileName("a/b.txt"), "a_b.txt")
  }

  /// 內建規則要能轉換、系統也要接受
  func testAdRules() async throws {
    let l = AdList.builtin[0], t = try XCTUnwrap(l.text)
    try AdRules.check(t, l.id)
    let t0 = Date(), r = AdRules.convert(t), t1 = Date()
    XCTAssertGreaterThan(r.count, 40000)
    let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: d) }
    let store = await MainActor.run { WKContentRuleListStore(url: d) }
    let list = try await XCTUnwrap(store).compileContentRuleList(forIdentifier: "a", encodedContentRuleList: r.json)
    XCTAssertNotNil(list)
    print("ADBLOCK \(r.count) 條 dropped \(r.dropped) json \(r.json.utf8.count) convert \(t1.timeIntervalSince(t0)) compile \(Date().timeIntervalSince(t1))")

    XCTAssertEqual(AdRules.lines("A.com,b.com##.Ad\n!x\n##.B"), ["a.com,b.com##.Ad", "##.B"])
    // 混進壞規則時只丟掉壞的
    func rule(_ d: String) -> [String: Any] { ["trigger": ["url-filter": ".*", "if-domain": [d]], "action": ["type": "block"]] }
    let mixed = JSON.string((0..<20).map { rule("s\($0).test") } + [rule("BAD.test")] + (20..<30).map { rule("s\($0).test") })
    let kept = await AdRules.salvage(mixed) { j in (try? await store?.compileContentRuleList(forIdentifier: "t", encodedContentRuleList: j)) != nil }
    XCTAssertEqual((kept.flatMap(JSON.parse) as? [Any])?.count, 30)
    XCTAssertFalse(kept?.contains("BAD") ?? true)

    XCTAssertThrowsError(try AdRules.check("<!DOCTYPE html><html>404</html>", "c-1"))
    XCTAssertThrowsError(try AdRules.check("||a.test^\n", "auto"), "綜合規則不會只有一條")
    XCTAssertNoThrow(try AdRules.check("! Title: 甲\n||a.test^\n", "c-1"))
    XCTAssertEqual(AdList.title("[Adblock Plus 2.0]\n! Title: 甲 \n||a.test^"), "甲")
  }

  func testAdListsAndSites() throws {
    Prefs.shared.set("adLists", [])
    XCTAssertEqual(AdList.all.filter(\.on).map(\.id), ["auto"])
    let x = try AdList.add(" https://rules.test/a.txt ")
    XCTAssertThrowsError(try AdList.add("https://rules.test/a.txt"))
    XCTAssertThrowsError(try AdList.add("rules"))
    AdList.change(x.id) { $0.name = "自訂"; $0.count = 9 }
    AdList.change("auto") { $0.on = false }
    XCTAssertEqual(AdList.all.last?.name, "自訂")
    XCTAssertEqual(AdList.all.filter(\.on).map(\.id), [x.id])
    AdList.remove(x.id)
    XCTAssertEqual(AdList.all.count, AdList.builtin.count)
    Prefs.shared.set("adLists", [])

    WebData.setAds("https://www.ad-site.test/1", allowed: true)
    XCTAssertTrue(WebData.allowsAds("https://m.ad-site.test/2"))
    XCTAssertFalse(WebData.allowsAds("https://bad-site.test/2"))
    XCTAssertFalse(WebData.allowsAds("https://notad-site.test"))
    WebData.setAds("https://m.ad-site.test/2", allowed: false)
    XCTAssertFalse(WebData.allowsAds("https://www.ad-site.test/1"))
  }

  /// 綜合發現：欄目分類、同名合併、書單輪流去重、完結判斷
  func testDiscover() {
    XCTAssertEqual(Discover.sections("🔥熱門榜"), [.rank])
    XCTAssertEqual(Discover.sections("完結小說"), [.done])
    XCTAssertEqual(Discover.sections("完本榜"), [.done, .rank])
    XCTAssertEqual(Discover.sections("最新入库"), [.fresh])
    XCTAssertEqual(Discover.sections("編輯推薦"), [.pick])
    XCTAssertEqual(Discover.sections("玄幻"), [.category])
    XCTAssertEqual(Discover.label("── 🔥男頻 ──"), "男頻")
    let a = BookSource(["bookSourceUrl": "a"]), b = BookSource(["bookSourceUrl": "b"])
    func k(_ t: String, _ u: String = "/x?page={{page}}") -> ExploreKind { ExploreKind(title: t, url: u) }
    let x = Discover.feeds(a, [k("男頻", ""), k("玄幻", "/1"), k("女頻", ""), k("玄幻", "/2"), k("言情")]), y = Discover.feeds(b, [k("玄幻小说"), k("都市")])
    XCTAssertEqual(x.map(\.title), ["玄幻・男頻", "玄幻・女頻", "言情"])
    let g = Discover.grouped(x + y)
    XCTAssertEqual(g.map(\.name), ["玄幻", "言情", "都市"])
    XCTAssertEqual(g[0].feeds.count, 3)
    func book(_ n: String, _ au: String = "某", _ kind: String = "") -> Book {
      var b = Book()
      b.name = n
      b.author = au
      b.kind = kind
      return b
    }
    let m = Discover.merge([[book("甲"), book("共同的書"), book("丙")], [book("共同的书"), book("丁")], []])
    XCTAssertEqual(m.map(\.name), ["甲", "共同的书", "丁", "丙"])
    XCTAssertEqual(Discover.merge([[book("甲"), book("戊")]], skip: Set(m.map(Discover.key))).map(\.name), ["戊"])
    XCTAssertEqual(Discover.finished(book("a", "b", "玄幻,已完結")), true)
    XCTAssertEqual(Discover.finished(book("a", "b", "玄幻,連載中")), false)
    XCTAssertNil(Discover.finished(book("a", "b", "玄幻")))
  }

  func testDiscoverMany() {
    func src(_ i: Int) -> BookSource { BookSource(["bookSourceUrl": "s\(i)", "bookSourceName": "源\(i)"]) }
    func b(_ o: String) -> Book { Book(["name": o, "origin": o]) }
    let all = (0..<40).map(src)
    // 書架用過的在前面，其他每天換一批，跳過的不在裡面
    let x = Discover.order(all, [b("s9"), b("s3"), b("s3")], day: 1, skip: { $0 == "s7" }).map(\.url), y = Discover.order(all, [b("s9"), b("s3"), b("s3")], day: 2, skip: { _ in false }).map(\.url)
    XCTAssertEqual(Array(x.prefix(3)), ["s3", "s9", "s6"])
    XCTAssertEqual(x.count, 39)
    XCTAssertEqual(Set(y).count, 40)
    XCTAssertNotEqual(x[2], y[2])

    let c = DiscoverCache("discover-test-\(UUID().uuidString).json"), t = Date()
    func at(_ m: Double) -> Date { t.addingTimeInterval(m * 60) }
    // 沒有別的書源連得上（沒網路）不算
    for i in 0..<5 { c.fail("a", now: at(Double(i) * 20)) }
    XCTAssertNil(c.until("a", now: at(100)))
    for i in 0..<3 {
      c.ok("z", now: at(Double(i) * 20))
      c.fail("a", now: at(Double(i) * 20))
      c.fail("a", now: at(Double(i) * 20 + 0.1))
      XCTAssertEqual(c.until("a", now: at(Double(i) * 20)) != nil, i == 2)
    }
    XCTAssertNil(c.until("a", now: at(3 * 1440 + 60)))
    c.revive(["a"])
    XCTAssertNil(c.until("a", now: at(41)))

    let f = Discover.feeds(src(1), [ExploreKind(title: "推薦", url: "/1"), ExploreKind(title: "熱門榜", url: "/2"), ExploreKind(title: "玄幻", url: "/3")])
    XCTAssertNil(c.feeds(src(1), "h"))
    c.put(src(1), "h", f, now: t)
    XCTAssertEqual(c.feeds(src(1), "h", now: at(1))?.map(\.id), f.map(\.id))
    XCTAssertEqual(c.feeds(src(1), "h", now: at(1))?.map(\.sections), f.map(\.sections))
    XCTAssertNil(c.feeds(src(1), "改過", now: at(1)))
    XCTAssertNil(c.feeds(src(1), "h", now: at(8 * 1440)))
    let g = Discover.feeds(src(2), [ExploreKind(title: "玄幻小說", url: "/1"), ExploreKind(title: "人氣榜", url: "/2")]), d = Discover.Board(type: 0, version: 1, [f, g])
    XCTAssertEqual(d.lead.map(\.title), ["推薦", "人氣榜"])
    XCTAssertEqual(d.ranks.map(\.origin), ["s1", "s2"])
    XCTAssertEqual(d.cats.map { $0.feeds.count }, [2])
    XCTAssertEqual(d.pool.map(\.title), ["玄幻", "玄幻小說", "推薦", "人氣榜", "熱門榜"])
  }

  /// 依書架推薦：常看的題材和作者排前面，沒看的影響小，書架上有的不推，同書源不會擠在一起
  func testRecommend() {
    func book(_ n: String, _ au: String, _ kind: String = "", _ origin: String = "a", intro: String = "", read: Double = 0, at: Int = 0) -> Book {
      var b = Book()
      b.name = n
      b.author = au
      b.kind = kind
      b.origin = origin
      b.intro = intro
      b.lastReadTime = read
      b.durChapterIndex = at
      b.bookUrl = n
      return b
    }
    let now = Date(), ms = now.timeIntervalSince1970 * 1000
    let shelf = [book("常看的", "老作者", "玄幻,連載", read: ms, at: 300), book("沒翻過", "別人", "都市")], taste = Discover.Taste(shelf, now: now)
    XCTAssertEqual(taste.top.first, "玄幻")
    let l = [book("普通", "甲", "歷史"), book("都市書", "乙", "都市"), book("玄幻書", "丙", "玄幻小說,完結"), book("新書", "老作者"), book("常看的", "老作者"), book("沒標題材", "丁", intro: "一個玄幻世界的故事，玄幻迷別錯過")]
    let r = Discover.recommend(l, taste: taste)
    XCTAssertEqual(r[0].book.name, "新書", "同作者最優先")
    XCTAssertFalse(r.contains { $0.book.name == "常看的" })
    func at(_ n: String) -> Int { r.firstIndex { $0.book.name == n }! }
    XCTAssertLessThan(at("玄幻書"), at("都市書"))
    XCTAssertLessThan(at("沒標題材"), at("都市書"), "簡介看得出題材也算")
    XCTAssertEqual(at("普通"), r.count - 1)
    XCTAssertEqual(r[at("玄幻書")].why, "常看的")
    XCTAssertEqual(Discover.recommend(l, taste: Discover.Taste([])).map(\.book.name), l.map(\.name), "書架是空的就照原順序")
    let many = (0..<6).map { book("一\($0)", "x\($0)", "玄幻", "a") } + [book("二", "y", "玄幻", "b")]
    XCTAssertLessThan(Discover.recommend(many, taste: taste).firstIndex { $0.book.origin == "b" }!, 3)
    let picks = (0..<20).map { Discover.Pick(book: book("\($0)", "z")) }
    XCTAssertEqual(Discover.today(picks, day: 1).map(\.book.name), ["5", "6", "7", "8", "9"])
    XCTAssertEqual(Discover.today(picks, day: 3).map(\.book.name), ["0", "1", "2", "3", "4"])
  }

  /// 實際踩到的：輕小說簡介寫到「大明星」，就一直推明朝歷史書
  func testRecommendPrecise() {
    for (s, w, yes) in [("她是当红大明星", "大明", false), ("中原神话传说", "原神", false), ("百合花开", "百合", false),
                        ("穿越大明当皇帝", "大明", true), ("大明永乐年间", "大明", true), ("回到大明做王爷", "大明", true), ("穿越成修仙者", "修仙", true), ("末世文女主", "末世", true),
                        ("我在原神当厨子", "原神", true), ("人在木叶", "木叶", true), ("综漫里的病娇妹妹", "病娇", true), ("成为大反派之后", "反派", true), ("无限流恐怖游戏", "无限流", true), ("她在豪门当保姆", "豪门", true)] {
      XCTAssertEqual(Words.count(s, [w])[w] != nil, yes, "\(s) 切成 \(Words.cuts(s).sorted())")
    }
    XCTAssertEqual(Words.count("他的力量如此强大，明天就要出发", ["大明"]), [:])
    XCTAssertEqual(Words.count("豪门千金，嫁入豪门", ["豪门"]), ["豪门": 2])

    let ms = Date().timeIntervalSince1970 * 1000
    func b(_ n: String, _ kind: String, _ intro: String, _ at: Int = 0) -> Book {
      var b = Book(["name": n, "author": "作者" + n, "kind": kind, "intro": intro + "。這是一段夠長的簡介，用來避免被當成資料不齊的書扣分。", "coverUrl": "c", "bookUrl": n, "origin": n])
      (b.lastReadTime, b.durChapterIndex) = (at > 0 ? ms : 0, at)
      return b
    }
    XCTAssertEqual(Discover.clues(b("大明馬弓手", "歷史,連載", "建文四年")), ["历史": 1, "大明": 0.8])
    XCTAssertEqual(Discover.clues(b("甲", "", "她在豪門當保姆"))["豪门"] ?? 0, 0.35, accuracy: 0.001)
    let taste = Discover.Taste([b("甲", "校園,後宮", "大明永樂年間", 200), b("乙", "後宮,百合", "日常", 150), b("丙", "後宮", "日常", 100), b("丁", "靈異", "日常", 90)])
    XCTAssertEqual(taste.top.first, "后宫")
    let r = Discover.recommend([b("大明馬弓手", "", "建文四年，大明邊軍"), b("百合後宮", "後宮,百合", "日常"), b("只有豪門", "豪門", "日常"), b("後宮書", "後宮", "日常")], taste: taste)
    XCTAssertEqual(r[0].book.name, "百合後宮")
    XCTAssertEqual(r[0].same, ["后宫", "百合"])
    XCTAssertTrue(r[0].sure)
    XCTAssertTrue(r.first { $0.book.name == "後宮書" }!.sure, "三本書都有的題材，一個就夠")
    XCTAssertFalse(r.first { $0.book.name == "大明馬弓手" }!.sure, "只有一本簡介提過的題材不能上今日精選")
  }

  /// 實際踩到的：只有「穿越」相同不算同類；評分高、有封面的要在前面
  func testRecommendQuality() {
    func book(_ n: String, _ kind: String = "", _ intro: String = "", cover: Bool = true, read: Double = 0) -> Book {
      var b = Book()
      b.name = n
      b.author = "作者" + n
      b.kind = kind
      b.intro = intro + "這是一段夠長的簡介，用來避免被當成資料不齊的書扣分。"
      b.coverUrl = cover ? "c" : ""
      b.bookUrl = n
      b.origin = n
      b.lastReadTime = read
      return b
    }
    let ms = Date().timeIntervalSince1970 * 1000
    let taste = Discover.Taste([book("黑塔女士，什麼叫我也待開發？", "", "穿越到星穹鐵道", read: ms), book("人在木葉，開局簽到", "", "穿越火影", read: ms)])
    let r = Discover.recommend([book("大明：寒門輔臣", "連載中,9.8,歷史", "穿越為大明書生"), book("流螢今天也想退役", "連載中,7.1"), book("知更鳥的經紀人", "連載中,9.5"), book("宇智波的日常", "連載中,9.5", cover: false)], taste: taste)
    XCTAssertEqual(r.last?.book.name, "大明：寒門輔臣")
    XCTAssertEqual(r.last?.why, "")
    XCTAssertEqual(r[0].book.name, "知更鳥的經紀人")
    XCTAssertEqual(r[0].why, "黑塔女士，什麼叫我也待開發？")
    let no = Discover.Taste([book("黑塔", read: ms)], dislike: [book("知更鳥的經紀人")])
    XCTAssertFalse(Discover.recommend([book("知更鳥的經紀人")], taste: no).contains { $0.book.name == "知更鳥的經紀人" })
  }

  private func shelfBook(_ n: String, _ kind: String, read: Double = 0, at: Int = 0, total: Int = 0) -> Book {
    var b = Book()
    (b.name, b.author, b.kind, b.bookUrl, b.origin) = (n, "作者" + n, kind, n, n)
    (b.lastReadTime, b.durChapterIndex, b.totalChapters) = (read, at, total)
    return b
  }

  /// 看得久的比章數多的重要；翻幾章就放著的不算喜歡；少數口味也有名額；看過好幾天的退場
  func testRecommendHabits() {
    let now = Date(), ms = now.timeIntervalSince1970 * 1000, old = ms - 30 * 86400_000
    let long = Discover.Taste([shelfBook("A", "歷史", read: ms, at: 50), shelfBook("B", "科幻", read: ms, at: 60)], seconds: ["A": 36000], now: now)
    XCTAssertEqual(long.top, ["历史", "科幻"])
    XCTAssertTrue(Discover.dropped(shelfBook("C", "", read: old, at: 3, total: 500), 300, now))
    XCTAssertFalse(Discover.dropped(shelfBook("C", "", read: old, at: 3, total: 12), 300, now), "短篇")
    XCTAssertFalse(Discover.dropped(shelfBook("C", "", read: old, at: 3, total: 500), 7200, now), "看很久")
    XCTAssertFalse(Discover.dropped(shelfBook("C", "", read: ms, at: 3, total: 500), 60, now), "剛開始看")
    XCTAssertEqual(Discover.Taste([shelfBook("A", "歷史", read: ms), shelfBook("C", "靈異", read: old, at: 2, total: 900)], now: now).top, ["历史"])
    let past = Discover.Taste([], past: [shelfBook("D", "軍事", read: ms), shelfBook("E", "體育", read: ms)], seconds: ["D": 9000, "E": 900], now: now)
    XCTAssertEqual(past.top, ["军事"], "移出書架但看很久的也算")
    let two = Discover.Taste((0..<8).map { shelfBook("歷\($0)", "歷史", read: ms, at: 200) } + (0..<2).map { shelfBook("靈\($0)", "靈異", read: ms, at: 200) }, now: now)
    XCTAssertEqual(two.groups["灵异"] ?? 0, 0.2, accuracy: 0.01)
    let l = (0..<30).map { shelfBook("史\($0)", "歷史") } + (0..<30).map { shelfBook("鬼\($0)", "靈異") }
    let n = Discover.recommend(l, taste: two).prefix(16).filter { $0.book.kind == "靈異" }.count
    XCTAssertTrue((2...7).contains(n), "少數口味要有幾本，但不能反客為主：\(n)")
    var s = Discover.Seen()
    XCTAssertEqual(s.fade(100), 1)
    s.show(100)
    s.show(100)
    XCTAssertEqual(s.fade(100), 1, "同一天不變")
    XCTAssertEqual(s.fade(101), 0.75)
    s.show(101)
    s.show(102)
    XCTAssertEqual(s.fade(103), 0, "三天都沒點")
    XCTAssertEqual(s.fade(140), 1)
    let k = Discover.key(l[0])
    XCTAssertFalse(Discover.recommend(l, fades: [k: 0], taste: two).contains { Discover.key($0.book) == k })
  }

  func testDiscoverPicks() {
    let s = BookSource(["bookSourceUrl": "a", "bookSourceName": "甲"]), k = { ExploreKind(title: $0, url: "/" + $0) }
    let f = Discover.feeds(s, ["編輯推薦", "個性推薦(番茄)", "猜你喜歡", "熱門榜", "歷史", "靈異"].map(k))
    XCTAssertEqual(Discover.picks(f).map(\.title), ["個性推薦(番茄)", "猜你喜歡"])
    let ms = Date().timeIntervalSince1970 * 1000, t = Discover.Taste([shelfBook("A", "靈異", read: ms, at: 90)])
    XCTAssertEqual(Discover.favorites(f, t).map(\.title), ["個性推薦(番茄)", "猜你喜歡", "靈異", "熱門榜"])
    let me = shelfBook("我", "靈異,懸疑"), l = [shelfBook("我", "靈異"), shelfBook("無關", "體育"), shelfBook("一樣", "靈異,懸疑"), shelfBook("有點像", "靈異,都市"), shelfBook("在書架", "靈異")]
    XCTAssertEqual(Discover.similar(me, l, have: [Discover.key(l[4])]).map(\.name), ["一樣", "有點像"])
  }

  /// 書源把狀態、評分、字數、時間混在標籤裡
  func testBookInfo() {
    let now = DateComponents(calendar: .current, year: 2026, month: 12, day: 30).date!
    let i = Discover.info(shelfBook("a", "連載中,9.2,玄幻 熱血,162.5 万字,2026-11-20 10:11:12"), now: now)
    XCTAssertEqual(i, Discover.Info(state: "連載中", words: "162 萬", updated: "11/20", rating: 9.2, tags: ["玄幻", "熱血"]))
    let j = Discover.info(shelfBook("a", "已完結|0分|1.62 万字|都市|都市|2025年3月2日|3天前"), now: now)
    XCTAssertEqual([j.state, j.words, j.updated], ["完結", "1.6 萬", "2025/3/2"])
    XCTAssertNil(j.rating)
    XCTAssertEqual(j.tags.first, "都市")
    XCTAssertEqual(Discover.info(shelfBook("a", "")), Discover.Info())
  }

  /// 番茄書架：編號很長不能失真、沒讀過的不能當成第一章、短劇不要
  func testFanqie() throws {
    let shelf = try Fanqie.shelf(#"{"code":0,"data":{"book_shelf_info":[{"book_id":7143038691944959011,"book_type":0,"group_name":"玄幻"},{"book_id":"2","book_type":"1"},{"book_id":3,"book_type":2},{"book_id":0},{"book_id":5}]}}"#)
    XCTAssertEqual(shelf.map(\.id), ["7143038691944959011", "2", "5"])
    XCTAssertEqual(shelf[1].type, 1)
    XCTAssertThrowsError(try Fanqie.shelf(#"{"code":-1,"message":"请先登录"}"#)) { XCTAssertTrue($0 is Fanqie.NeedLogin) }
    XCTAssertThrowsError(try Fanqie.shelf("<html>")) { XCTAssertFalse($0 is Fanqie.NeedLogin) }
    let (h, next) = try Fanqie.history(#"{"code":0,"data":{"has_more":true,"next_offset":500,"data_list":[{"book_id":9,"book_id_str":"9","read_timestamp_ms":3000},{"book_id":5,"read_timestamp_ms":"9000"},{"book_id":6,"is_delete":true}]}}"#)
    XCTAssertEqual(h.map(\.id), ["9", "5"])
    XCTAssertEqual(next, 500)
    let p = try Fanqie.progress(#"{"code":0,"data":[{"book_id":7143038691944959011,"index":0,"item_id":43,"read_timestamp":7},{"book_id":5,"item_id":"0"}]}"#)
    XCTAssertEqual(p["7143038691944959011"], Fanqie.Progress(item: "43", at: 7000))
    let ask = Fanqie.ask(shelf + (100..<160).map { Fanqie.Item(id: "\($0)") }, p)
    XCTAssertEqual(ask.count, 2)
    XCTAssertTrue(ask[0].contains(#""7143038691944959011""#) && ask[0].contains(#""43""#))
    let d = try Fanqie.details(#"{"code":0,"data":{"detail_list":[{"book_id":7143038691944959011,"book_name":"甲","item_show_title":"第43章 新章","real_chapter_order":"43","serial_count":"120"},{"book_id":5,"book_name":"乙","item_show_title":"第1章","real_chapter_order":1},{"book_id":2,"book_name":"丙"},{"book_id":9,"book_name":"短劇","genre":205}]}}"#)
    let l = Fanqie.merge(shelf: shelf, history: h, progress: p, details: d)
    XCTAssertEqual(l.map(\.name), ["乙", "甲", "丙"], "最近看的在前面")
    XCTAssertEqual([l[1].chapter, l[1].total], [43, 120])
    XCTAssertEqual(l.map(\.group), ["", "玄幻", ""])
    XCTAssertFalse(l[0].known, "沒有進度不能當成讀到第一章")
    XCTAssertEqual(l[1].book.durChapterIndex, 42)
    XCTAssertTrue(Fanqie.sure(l[1], "第四十三章 新章" , total: 500) == false && Fanqie.sure(l[1], "第43章　新章！", total: 500) && Fanqie.sure(l[1], "第43章 改名了", total: 500))
    XCTAssertFalse(Fanqie.sure(l[1], "第44章", total: 120))
    let s = ["甲", "乙", "番茄小說"].map { BookSource(["bookSourceUrl": $0, "bookSourceName": $0]) }
    XCTAssertEqual(Fanqie.order(s, used: ["乙": 3]).map(\.name), ["番茄小說", "乙", "甲"])
  }

  /// 書源沒給標籤時借別家的
  func testBorrowTags() {
    let b = shelfBook("無名", "連載")
    XCTAssertTrue(Discover.vague(b))
    var c = shelfBook("無名", "靈異,懸疑"), d = shelfBook("別本", "體育")
    (c.author, d.author) = (b.author, b.author)
    let r = Discover.borrow(b, [d, c])
    XCTAssertFalse(Discover.vague(r))
    XCTAssertFalse(r.kind.contains("體育"))
    let s = ["甲", "乙"].map { BookSource(["bookSourceUrl": $0]) }
    var x = Book()
    x.origin = "乙"
    XCTAssertEqual(Discover.usual(s, [x]).map(\.url), ["乙", "甲"])
  }

  /// 放大：小聲的照倍數放大，大聲的壓在上限內
  func testLoudness() throws {
    let rate = 24000.0, n = 24000
    var x = (0..<n).map { i in Float(sin(Double(i) * 0.1)) * (i < n / 2 ? 0.1 : 0.8) }
    let old = x
    x.withUnsafeMutableBufferPointer { Loudness.boost([$0.baseAddress!], n, 3, rate: rate) }
    XCTAssertLessThanOrEqual(x.map(abs).max()!, 0.98)
    XCTAssertEqual(x[1000], old[1000] * 3, accuracy: 0.001)
    XCTAssertGreaterThan(x[(n * 3 / 4)...].map(abs).max()!, 0.9)
    // 真的寫成檔案再讀回來
    let f = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!, b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 4800)!
    b.frameLength = 4800
    for i in 0..<4800 { b.floatChannelData![0][i] = 0.2 }
    let u = FileManager.default.temporaryDirectory.appendingPathComponent("loud-\(UUID().uuidString).wav")
    do { try AVAudioFile(forWriting: u, settings: f.settings).write(from: b) }
    let out = try XCTUnwrap(Loudness.file(u, 2)), r = try AVAudioFile(forReading: out)
    XCTAssertEqual(r.length, 4800)
    let c = AVAudioPCMBuffer(pcmFormat: r.processingFormat, frameCapacity: 4800)!
    try r.read(into: c)
    XCTAssertEqual(c.floatChannelData![0][2400], 0.4, accuracy: 0.01)
    XCTAssertNil(Loudness.file(u, 1))
  }

  func testCompanion() {
    XCTAssertEqual(Companion.blocks(8, 18), [5..<10, 10..<15, 15..<18])
    XCTAssertEqual(Companion.blocks(0, 0), [])
    XCTAssertEqual(Companion.pieces("一二三\n四五\n六七八九十", max: 4), ["一二三", "四五", "六七八九", "十"])
    let l = [Companion.Passage(chapter: 0, title: "第1章", text: "林動走進青陽鎮。"), .init(chapter: 1, title: "第2章", text: "蕭炎拿出玄重尺。"), .init(chapter: 2, title: "第3章", text: "今天天氣很好。"), .init(chapter: 3, title: "第4章", text: "林動和林青檀回家。")]
    XCTAssertEqual(Companion.search("林动是谁？", l).map(\.chapter), [0, 3], "簡繁都找得到，照故事順序")
    XCTAssertEqual(Companion.search("什麼？", l), [])
    let a = Companion.cite("他是林家的人〔4〕，到過鎮上[1, 4]。亂編〔9〕", l)
    XCTAssertEqual(a.text, "他是林家的人〔1〕，到過鎮上〔2〕〔1〕。亂編")
    XCTAssertEqual(a.sources.map(\.chapter), [3, 0])
    XCTAssertEqual(AIChat.clean("<think>想\n想</think>\n好"), "好")
    XCTAssertEqual(AIChat.url("https://a/v1/"), "https://a/v1/chat/completions")
    let b = shelfBook("甲", "")
    XCTAssertTrue(Companion.askPrompt(b).contains("不要說出"))
  }

  /// 邊播邊放大：分段送進來也一樣，不超過上限
  func testLoudnessLive() {
    let f = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
    var live = Loudness.Live(), last: Float = 0, top: Float = 0
    for n in 0..<60 {
      let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 1024)!
      b.frameLength = 1024
      let v: Float = n < 40 ? 0.1 : 0.8
      for c in 0..<2 { for i in 0..<1024 { b.floatChannelData![c][i] = v } }
      live.run(UnsafeMutableAudioBufferListPointer(b.mutableAudioBufferList), 3, rate: 44100)
      if n == 39 { last = b.floatChannelData![1][1000] }
      for i in 0..<1024 { top = max(top, b.floatChannelData![0][i]) }
    }
    XCTAssertEqual(last, 0.3, accuracy: 0.01)
    XCTAssertLessThanOrEqual(top, 0.991)
  }

  func testWebZoom() {
    let u = "https://zoom.example.com/a"
    XCTAssertEqual(WebData.zoom(u), 100)
    WebData.setZoom(u, 150)
    XCTAssertEqual(WebData.zoom("https://zoom.example.com/b"), 150)
    XCTAssertEqual(WebData.zoom("https://other.example.com"), 100)
    WebData.setZoom(u, 100)
    XCTAssertEqual(WebData.zoom(u), 100)
  }

  @MainActor
  func testVolumeTurner() {
    // 假手機：調音量要過一下才生效，還會漏掉；按一下走一格
    final class Phone { var v: Float = 0.5, now = 0.0, jobs: [(Double, Int, @MainActor () -> Void)] = [], n = 0, lose = 0, pages: [Bool] = [] }
    func make(_ v: Float) -> (Phone, VolumeTurner) {
      let p = Phone(), t = VolumeTurner()
      p.v = v
      t.read = { p.v }
      t.later = { d, f in
        p.n += 1
        p.jobs.append((p.now + d, p.n, f))
      }
      t.write = { x in
        if p.lose > 0 { return p.lose -= 1 }
        t.later(0.03) {
          p.v = x
          t.changed(x)
        }
      }
      t.turn = { p.pages.append($0) }
      return (p, t)
    }
    func wait(_ p: Phone, _ s: Double) {
      let end = p.now + s
      while let i = p.jobs.indices.filter({ p.jobs[$0].0 <= end }).min(by: { (p.jobs[$0].0, p.jobs[$0].1) < (p.jobs[$1].0, p.jobs[$1].1) }) {
        let j = p.jobs.remove(at: i)
        p.now = j.0
        j.2()
      }
      p.now = end
    }
    func press(_ p: Phone, _ t: VolumeTurner, _ up: Bool) {
      p.v = min(max(p.v + (up ? 0.0625 : -0.0625), 0), 1)
      t.changed(p.v)
    }
    for v: Float in [0.5, 0, 1] {
      let (p, t) = make(v)
      t.start()
      wait(p, 1)
      for up in [false, false, true, false] {
        press(p, t, up)
        wait(p, 0.4)
      }
      XCTAssertEqual(p.pages, [true, true, false, true], "\(v)")
      XCTAssertEqual(p.v, t.base)
      t.stop()
      wait(p, 1)
      XCTAssertEqual(p.v, v, "離開後要還原")
    }
    // 連按，加上系統漏掉兩次
    let (p, t) = make(0.5)
    t.start()
    wait(p, 1)
    p.lose = 2
    for _ in 0..<6 {
      press(p, t, false)
      wait(p, 0.06)
    }
    wait(p, 1)
    XCTAssertEqual(p.v, 0.5)
    XCTAssertTrue(!p.pages.isEmpty && !p.pages.contains(false), "不能翻反")
    let c = p.pages.count
    press(p, t, true)
    XCTAssertEqual(p.pages.count, c + 1)
    wait(p, 1)
    // 有彈窗時照常調音量
    t.covered = { true }
    press(p, t, true)
    wait(p, 1)
    t.stop()
    wait(p, 1)
    XCTAssertEqual(p.v, 0.5625)
    XCTAssertEqual(p.pages.count, c + 1)
  }

  func testWebManga() async throws {
    let u = "https://m.test/c/12.html"
    let page = { (x: String) in "<title>第3話_某站</title><img src='/logo.png'><div class='list'>\(x)</div><a href='/c/13.html'>下一話</a><a href='/b/'>目錄</a>" }
    let lazy = page((1...6).map { "<div><img src='/img/loading.gif' data-original='//cdn.test/a/\($0).jpg'></div>" }.joined())
    XCTAssertEqual(WebManga.images(lazy, u), (1...6).map { "https://cdn.test/a/\($0).jpg" })
    let p = WebReader.analyze(lazy, u)
    XCTAssertEqual([p.next, p.toc], ["https://m.test/c/13.html", "https://m.test/b/"])
    XCTAssertTrue(!p.nextIsPage && WebManga.looks(lazy, p))
    let thumbs = page((1...9).map { "<a href='/b/\($0)'><img src='/t/\($0).jpg'></a>" }.joined())
    XCTAssertEqual(WebManga.images(thumbs, u), [], "縮圖列表不是漫畫")
    let script = "<body><script>var imgs=[\((1...5).map { "\"https:\\/\\/cdn.test\\/x\\/\($0).webp\"" }.joined(separator: ","))]</script></body>"
    XCTAssertEqual(WebManga.images(script, u).count, 5)
    let novel = "<div id='content'>" + String(repeating: "<p>窗外下著雨，遠處傳來一陣腳步聲，他停了下來。</p>", count: 60) + "<img src='/i/1.jpg'><img src='/i/2.jpg'><img src='/i/3.jpg'></div>"
    XCTAssertFalse(WebManga.looks(novel, WebReader.analyze(novel, u)), "有插圖的小說還是小說")
    XCTAssertTrue(WebManga.looks((1...5).map { BookChapter(title: "第\($0)話", url: "", index: 0) }))
    XCTAssertFalse(WebManga.looks((1...5).map { BookChapter(title: "第\($0)章 話說", url: "", index: 0) }))
  }

  func testWebVideo() throws {
    XCTAssertEqual(WebVideo.pick("blob:https://v.test/1", ["https://ads.test/ads/a.mp4", "https://c.test/index.m3u8?k=1", "https://c.test/720/index.m3u8"]), "https://c.test/index.m3u8?k=1")
    XCTAssertEqual(WebVideo.pick("https://c.test/a.mp4", ["https://c.test/b.m3u8"]), "https://c.test/a.mp4")
    XCTAssertNil(WebVideo.pick("blob:x", ["https://c.test/a.js"]))
    let (b, l) = WebVideo.book(.init(url: "https://c.test/index.m3u8?k=1", frame: "https://p.test/play?id=2"), page: "https://v.test/9", title: "片名", headers: ["User-Agent": "UA", "Cookie": "a=1; b=2"])
    let (u, h) = try MediaURL.resolve(l[0].url, b.bookUrl)
    XCTAssertEqual(u, "https://c.test/index.m3u8?k=1")
    XCTAssertEqual(h, ["User-Agent": "UA", "Cookie": "a=1; b=2", "Referer": "https://p.test/play?id=2", "Origin": "https://p.test"])
  }

  func testNovelTrans() {
    XCTAssertTrue(NovelTrans.foreign([String(repeating: "彼女は駅の前に立っていた。", count: 5)]))
    XCTAssertTrue(NovelTrans.foreign([String(repeating: "She stood in front of the station. ", count: 5)]))
    XCTAssertFalse(NovelTrans.foreign([String(repeating: "她站在車站前面，說了一聲 Hello。", count: 9)]))
    let l: [Block] = [.text("一"), .image("x"), .text(""), .text("二"), .text("三")]
    XCTAssertEqual(NovelTrans.source(l), ["一", "", "二", "三"])
    let s = NovelTrans.Saved(title: "", text: ["A", "", "B", ""], full: true)
    XCTAssertEqual(NovelTrans.apply(l, s, both: false, raw: false).0, [.text("A"), .image("x"), .text(""), .text("B"), .text("三")])
    let (b, old) = NovelTrans.apply(l, s, both: true, raw: false)
    XCTAssertEqual(b, [.text("一"), .text("A"), .image("x"), .text(""), .text("二"), .text("B"), .text("三")])
    XCTAssertEqual(old, [0, 4])
    XCTAssertEqual(NovelTrans.chunks(["aaa", "", "bbb", "ccc"], count: 9, chars: 6), [[0, 2], [3]])
  }

  func testAIPick() {
    let r = AIPick.parse("好的\n```json\n{\"reply\":\"來了\",\"books\":[{\"name\":\"《末日樂園》\",\"author\":\"甲\",\"type\":\"小說\",\"why\":\"w\"},{\"name\":\"末日乐园\"},{\"name\":\"某漫\",\"type\":\"漫畫\"}],\"words\":[\"末世\",\"\"]}\n```")
    XCTAssertEqual(r.text, "來了")
    XCTAssertEqual(r.ideas.map(\.name), ["末日樂園", "某漫"])
    XCTAssertEqual(r.ideas.map(\.kind), [0, 2])
    XCTAssertEqual(r.words, ["末世"])
    XCTAssertEqual(AIPick.parse("抱歉").text, "抱歉")
    func b(_ n: String, _ a: String) -> Book { Book(["name": n, "author": a, "bookUrl": n + a]) }
    let l = [b("末日乐园同人", "甲"), b("末日乐园", "乙"), b("末日乐园", "甲")]
    XCTAssertEqual(AIPick.match(r.ideas[0], l)?.author, "甲")
    XCTAssertNil(AIPick.match(r.ideas[0], [l[1]]), "同名不同作者")
    let t = Discover.Taste([shelfBook("A", "靈異", read: Date().timeIntervalSince1970 * 1000, at: 90)])
    XCTAssertTrue(AIPick.ask("q", taste: t).contains("《A》"))
    XCTAssertFalse(AIPick.ask("q", taste: nil).contains("《A》"))
  }

  func testTasteTuning() {
    let ms = Date().timeIntervalSince1970 * 1000
    var t = Discover.Taste([shelfBook("A", "靈異", read: ms, at: 90), shelfBook("B", "歷史", read: ms, at: 90)])
    t.adjust(["灵异": 0, "科幻": 2])
    XCTAssertEqual(Set(t.top), ["历史", "科幻"])
    XCTAssertEqual(t.rows.first { $0.tag == "历史" }?.books, ["B"])
    let l = (0..<12).map { shelfBook("史\($0)", "歷史") } + [shelfBook("鬼", "靈異"), shelfBook("科", "科幻")]
    let p = Discover.recommend(l, taste: t)
    XCTAssertFalse(p.contains { $0.book.name == "鬼" }, "不推的題材不能出現")
    XCTAssertTrue(p.contains { $0.book.name == "科" })
    let only = Discover.Taste([shelfBook("B", "歷史", read: ms, at: 90)])
    var new = shelfBook("新", "體育")
    new.coverUrl = "https://x/1.jpg"
    let m = Discover.mix(Discover.recommend(l.filter { $0.kind == "歷史" } + [new], taste: only), taste: only)
    XCTAssertEqual(m.firstIndex { $0.new == "体育" }, 7)
    XCTAssertEqual(m.count, 13)
    XCTAssertEqual(Discover.wishes(only, day: 0).map(\.word).last, "历史")
  }

  func testSourceCheck() {
    let a = BookSource(["bookSourceUrl": "a"]), b = BookSource(["bookSourceUrl": "b", "loginUrl": "https://x/login", "ruleSearch": ["checkKeyWord": "劍來"]])
    XCTAssertEqual(SourceCheck.words(a), ["我的", "重生"])
    XCTAssertEqual(SourceCheck.words(b), ["劍來", "我的"])
    XCTAssertEqual(SourceCheck.sort(SiteCheck(url: "u", userAgent: ""), a, "搜尋").state, .verify)
    XCTAssertEqual(SourceCheck.sort(AppError("HTTP 403  https://x"), a, "內文").state, .fail)
    XCTAssertEqual(SourceCheck.sort(AppError("HTTP 403  https://x"), b, "內文").state, .login)
    XCTAssertEqual(SourceCheck.sort(AppError("連線逾時"), b, "目錄").state, .fail)
    SourceCheck.set("a", .init(state: .ok, ms: 5))
    SourceCheck.set("b", .init(state: .fail))
    SourceCheck.save(keep: ["a"])
    XCTAssertEqual(SourceCheck.all.keys.sorted(), ["a"])
  }

  func testBubbleStyle() {
    let a = ParaComment(count: "3", url: "u", title: ""), b = ParaComment(count: "1200", url: "u", title: ""), d = BubbleStyle()
    XCTAssertEqual(d.size(a, 20).width, 40.8, accuracy: 0.01, "預設跟原本一樣大")
    XCTAssertEqual(d.size(a, 20).height, 21, accuracy: 0.01)
    XCTAssertLessThan(d.size(a, 20).width, d.size(b, 20).width)
    var s = BubbleStyle(["shape": "tail", "scale": 9, "color": 0xFF11_2233, "icon": false, "file": "../x"])
    XCTAssertEqual(s.scale, 1.4)
    XCTAssertEqual(s.file, "")
    XCTAssertEqual(BubbleStyle(s.dict), s)
    s.count = false
    XCTAssertTrue(s.showsIcon)
    var t = s
    t.color = nil
    XCTAssertEqual(s.metrics, t.metrics, "換顏色不用重排")
    s.shape = .image
    s.aspect = 2
    XCTAssertEqual(s.size(a, 20).width, s.size(b, 20).height * 2, accuracy: 0.01)
  }

  /// 沒有新書欄目時，靠章數、字數、完結標示判斷
  func testDiscoverFresh() {
    func book(_ last: String, _ kind: String = "", _ words: String = "", name: String = "書") -> Book {
      var b = Book()
      b.name = name
      b.lastChapter = last
      b.kind = kind
      b.wordCount = words
      return b
    }
    XCTAssertEqual(Discover.fresh(book("第35章 開始")), true)
    XCTAssertEqual(Discover.fresh(book("番茄 第14276章 大道境")), false)
    XCTAssertEqual(Discover.chapter(book("第一百零三章 夜")), 103)
    XCTAssertEqual(Discover.chapter(book("第十二回")), 12)
    XCTAssertEqual(Discover.fresh(book("第20章", "已完結")), false)
    XCTAssertEqual(Discover.fresh(book("序", "", "12.5万字")), true)
    XCTAssertEqual(Discover.fresh(book("序", "", "3200000")), false)
    XCTAssertNil(Discover.fresh(book("2026-12-20", "", "3.2M")))
    XCTAssertEqual(Discover.finished(book("", name: "伏天氏(全本)")), true)
    XCTAssertEqual(Discover.rating(book("", "連載中,9.4,玄幻")), 9.4)
    XCTAssertNil(Discover.rating(book("", "連載中,2026,玄幻")))
    let s = BookSource(["bookSourceUrl": "a"])
    XCTAssertEqual(Discover.feeds(s, [ExploreKind(title: "歷史閱讀", url: "/1"), ExploreKind(title: "番茄書架", url: "/2"), ExploreKind(title: "歷史", url: "/3")]).map(\.title), ["歷史"])
    XCTAssertEqual(Discover.sections("黑馬榜"), [.fresh, .rank])
  }

  /// Aidoku 書源的清單、篩選變成綜合發現的欄目
  func testDiscoverAidoku() throws {
    let s = AidokuSource(json: ["id": "zh.x", "name": "漫畫站"])
    func f(_ type: String, _ title: String, _ o: [String], _ ids: [String] = []) -> AidokuFilter {
      var f = AidokuFilter(id: title, type: type, title: title)
      f.options = o
      f.ids = ids
      return f
    }
    let l = Discover.feeds(s, listings: [AListing(id: "hot", name: "排行榜"), AListing(id: "day", name: "每日更新"), AListing(id: "x", name: "站長的話")],
      filters: [f("select", "狀態", ["全部", "連載中", "已完結"], ["all", "a", "b"]), f("multi-select", "Genre", ["Action", "戀愛"], ["1", "2"]), f("select", "字母", ["A", "B"]), f("sort", "排序", ["人氣"])], home: [])
    XCTAssertEqual(l.map(\.title), ["排行榜", "每日更新", "站長的話", "已完結", "Action", "戀愛"])
    XCTAssertEqual(l.map(\.sections), [[.rank], [.fresh], [.pick], [.done], [.category], [.category]])
    XCTAssertEqual(l[4].key, "动作")
    XCTAssertEqual(try Discover.filters(l[3].url), [.select("狀態", "b")])
    XCTAssertEqual(try Discover.filters(l[5].url), [.multi("Genre", ["2"], [])])
    XCTAssertTrue(l.allSatisfy { $0.url.contains("page") }, "要能往下捲載入下一頁")
    XCTAssertEqual(Discover.feeds(s, listings: [], filters: [f("select", "類型", ["全部", "戀愛"])], home: []).map(\.title), ["戀愛", "全部"])
    let w = Discover.wrap(s)
    XCTAssertEqual([w.url, w.name, "\(Discover.type(w))"], ["aidoku:zh.x", "漫畫站", "2"])
  }

  func testDiscoverTimeout() async {
    let t = Date()
    do {
      _ = try await Discover.limited(0.3) { try await Task.sleep(nanoseconds: 3_000_000_000) }
      XCTFail("要逾時")
    } catch { XCTAssertLessThan(Date().timeIntervalSince(t), 2) }
  }
}
