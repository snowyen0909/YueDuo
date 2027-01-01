import Foundation
import JavaScriptCore
import SwiftSoup

/// 一條專用的背景執行緒，跑書源 JS 與規則解析。
///
/// java.ajax 在 Legado 是同步的；這裡直接停下這條執行緒等網路，不必像 Flutter 版那樣「下載後重跑整段」。
/// 不同用途各用自己的 worker，發現頁卡在網路時不會擋到開書。
final class ScriptWorker: @unchecked Sendable {
  static let reader = ScriptWorker("reader")
  static let preload = ScriptWorker("preload")
  static let explore = ScriptWorker("explore")
  /// 詳情與目錄：章節多時解析很久，不能擋到閱讀器抓正文
  static let detail = ScriptWorker("detail")
  static let search = (0..<4).map { ScriptWorker("search\($0)") }

  private var jobs: [() -> Void] = []
  private let cond = NSCondition()
  private var contexts: [String: ScriptContext] = [:]
  private var order: [String] = []

  /// 背景檢測用：不跳提示、不開網頁
  let silent: Bool

  init(_ name: String, silent: Bool = false) {
    self.silent = silent
    let t = Thread { [self] in
      while true {
        cond.lock()
        while jobs.isEmpty { cond.wait() }
        let j = jobs.removeFirst()
        cond.unlock()
        autoreleasepool { j() }
      }
    }
    t.name = "yueduo.script.\(name)"
    t.stackSize = 16 << 20  // 大型 jsLib 遞迴很深，預設堆疊不夠
    t.qualityOfService = .userInitiated
    t.start()
  }

  func run<T>(_ f: @escaping (ScriptWorker) throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { c in
      cond.lock()
      jobs.append { c.resume(with: Result { try f(self) }) }
      cond.signal()
      cond.unlock()
    }
  }

  /// 書源各有自己的 JS 環境（jsLib 只載入一次）；只能在這條執行緒上用
  func context(_ s: BookSource?) -> ScriptContext {
    let key = s.map { "\($0.url)#\($0.jsLib.hashValue)" } ?? ""
    if let c = contexts[key] {
      c.source = s
      return c
    }
    let c = ScriptContext(s, self)
    contexts[key] = c
    order.append(key)
    if order.count > 4 { contexts[order.removeFirst()] = nil }
    return c
  }
}

final class ScriptContext {
  var source: BookSource?
  private unowned let worker: ScriptWorker
  private let js: JSContext

  private struct Frame {
    var rule: AnalyzeRule?
    var baseUrl: String
    var bind: () -> Void
  }
  private var stack: [Frame] = []
  private var nodes: [Int: Node] = [:]
  private var nodeSeq = 0
  /// java.put／get：同一個書源在不同 worker 之間共用
  private static let vars = Locked<[String: String]>([:])

  init(_ s: BookSource?, _ w: ScriptWorker) {
    source = s
    worker = w
    js = JSContext(virtualMachine: JSVirtualMachine())
    js.exceptionHandler = { _, e in Log.add("JS：\(e?.toString() ?? "")") }
    let handler: @convention(block) (String, String) -> String = { [weak self] _, msg in self?.handle(msg) ?? "N" }
    js.setObject(handler, forKeyedSubscript: "sendMessage" as NSString)
    js.evaluateScript(Prelude.js)
    if let lib = s?.jsLib, !lib.trimmed.isEmpty {
      let t = Date()
      js.evaluateScript(Self.rhino(lib.replacingOccurrences(of: "\u{FEFF}", with: "")))
      Perf.add("載入 jsLib", t)
    }
  }

  /// Rhino 接受、標準 JS 不接受的寫法：箭頭函式的解構參數沒加括號
  static func rhino(_ code: String) -> String {
    guard code.contains("=>") else { return code }
    return code.replacing("(^|[(,=:?&|!;\\s])(\\[[^\\[\\]()=;]*\\]|\\{[^{}()=;]*\\})(\\s*)=>", .anchorsMatchLines) {
      "\($0[1] ?? "")(\($0[2] ?? ""))\($0[3] ?? "")=>"
    }
  }

  func eval(
    _ code: String, result: Any? = nil, baseUrl: String = "", rule: AnalyzeRule? = nil, key: String? = nil, page: Int? = nil,
    infoMap: [String: Any]? = nil
  ) -> Any? {
    let res = Self.plain(result)
    let book = rule?.book, chapter = rule?.chapter
    let vars =
      "baseUrl=\(JSON.literal(baseUrl));key=\(JSON.literal(key ?? rule?.key ?? ""));page=\(page ?? rule?.page ?? 1);"
      + "source=__mkSource(\(source.map(Self.sourceJSON) ?? "null"));book=__mkBook(\(book.map(Self.bookJSON) ?? "null"));"
      + "chapter=__mkChapter(\(chapter.map { JSON.string(["title": $0.title, "url": $0.url, "index": $0.index]) } ?? "null"));"
      + "title=\(JSON.literal(chapter?.title ?? ""));nextChapterUrl=\(JSON.literal(rule?.nextChapterUrl ?? ""));"
      + (infoMap.map { "infoMap=__mkInfo(\(JSON.string($0)));" } ?? "")
    let bind = { [js] in
      // 字串直接交給引擎，不必把整頁 HTML 變成程式碼再解析一次
      if let s = res as? String {
        js.setObject(s, forKeyedSubscript: "result" as NSString)
        js.setObject(s, forKeyedSubscript: "src" as NSString)
      } else {
        js.evaluateScript("result=__mapify(\(JSON.string(res)));src='';")
      }
      js.evaluateScript(vars)
    }
    stack.append(Frame(rule: rule, baseUrl: baseUrl, bind: bind))
    bind()
    defer {
      stack.removeLast()
      if let outer = stack.last { outer.bind() } else { nodes.removeAll() }
    }
    js.setObject(Self.rhino(code), forKeyedSubscript: "__code" as NSString)
    let out =
      js.evaluateScript(
        """
        (function(){var __r;try{__r=eval(__code);}catch(e){return 'E'+String((e&&e.message)||e)+((e&&e.stack)?'\\n'+e.stack:'');}
        if(__r===undefined||__r===null)return 'N';
        if(typeof __r==='object'){try{return 'J'+JSON.stringify(__r);}catch(e){return 'S'+String(__r);}}
        return 'S'+String(__r);})()
        """)?.toString() ?? "N"
    if let b = book, code.contains("book."), let t = js.evaluateScript("book&&typeof book.type==='number'?book.type:-1")?.toInt32(), t >= 0, Int(t) != b.type { rule?.out.type = Book.kind(script: Int(t)) }
    let body = String(out.dropFirst())
    switch out.first {
    case "S": return body
    case "J": return JSON.parse(body)
    case "E":
      Log.add("JS 錯誤（\(source?.name ?? "")）：\(body.prefix(400))\n程式碼：\(code.prefix(200))")
      lastError = String(body.prefix { $0 != "\n" })
      return nil
    default: return nil
    }
  }
  // header 也可能呼叫 java.ajax。內層請求不要遞迴執行同一段 header。
  private var evaluatingHeader = false
  func header(_ code: String, base: String, rule: AnalyzeRule?, key: String, page: Int) -> [String: String] {
    guard !evaluatingHeader else { return [:] }
    evaluatingHeader = true
    let previous = lastError
    defer {
      evaluatingHeader = false
      lastError = previous
    }
    let value = eval(code, baseUrl: base, rule: rule, key: key, page: page)
    let fields = (value as? [String: Any]) ?? (value as? String).flatMap { JSON.lenient($0) as? [String: Any] }
    return fields?.mapValues { JSON.text($0) } ?? [:]
  }

  var lastError: String?
  /// 取播放網址時不讓書源自己開網頁
  var quiet = false

  /// HTML 節點轉成字串，其餘照 JSON
  static func plain(_ v: Any?) -> Any? {
    switch v {
    case let n as Node: return (try? n.outerHtml()) ?? ""
    case let l as [Any]: return l.map { plain($0) ?? NSNull() }
    default: return v
    }
  }

  private static func sourceJSON(_ s: BookSource) -> String {
    JSON.string([
      "bookSourceUrl": s.url, "bookSourceName": s.name, "bookSourceGroup": s.str("bookSourceGroup"), "header": s.str("header"),
      "loginUrl": s.loginUrl,
    ])
  }
  private static func bookJSON(_ b: Book) -> String {
    var d = b.dict
    d["order"] = host.inShelf(b.bookUrl) ? 1 : 0
    return JSON.string(d)
  }

  // MARK: JS → Swift

  private func handle(_ msg: String) -> String {
    guard let m = JSON.parse(msg) as? [String: Any], let n = m["n"] as? String else { return "N" }
    do {
      let r = try dispatch(n, Args(m["a"] as? [Any] ?? []))
      switch r {
      case nil: return "N"
      case let s as String: return "S" + s
      default: return "J" + JSON.string(r)
      }
    } catch { return "E" + error.localizedDescription }
  }

  private struct Args {
    let a: [Any]
    init(_ l: [Any]) { a = l }
    subscript(_ i: Int) -> Any? { i < a.count && !(a[i] is NSNull) ? a[i] : nil }
    func s(_ i: Int, _ d: String = "") -> String { self[i].map { JSON.text($0) } ?? d }
    func n(_ i: Int) -> Double { (self[i] as? NSNumber)?.doubleValue ?? 0 }
    func flag(_ i: Int) -> Bool { (self[i] as? NSNumber)?.boolValue ?? false }
    func bytes(_ i: Int) -> Data { Data((self[i] as? [Any] ?? []).map { UInt8(truncatingIfNeeded: ($0 as? NSNumber)?.intValue ?? 0) }) }
  }

  private func ints(_ d: Data) -> [Int] { d.map { Int($0) } }
  private var base: String { stack.last?.baseUrl ?? "" }

  private func ajax(_ spec: String) -> StrResponse {
    let r = AnalyzedURL(spec, baseUrl: base.isEmpty ? source?.url ?? "" : base, source: source, script: worker).sendSync()
    // 聽書、影片出錯時最需要知道伺服器回了什麼
    if quiet || source?.type == 1 || source?.type == 4 { Log.add("回應 HTTP \(r.code)，\(r.body.count) 字：\(r.body.prefix(200).replacingOccurrences(of: "\n", with: " "))") }
    return r
  }
  private func pack(_ r: StrResponse) -> [String: Any] { ["body": r.body, "url": r.url, "code": r.code, "headers": r.headers] }

  private func rule(_ content: Any?) -> AnalyzeRule? {
    let c = stack.last?.rule
    guard let content else { return c }
    return AnalyzeRule(content, baseUrl: c?.baseUrl ?? base, source: source, script: worker, parent: c)
  }

  private func keep(_ n: Node) -> Int {
    nodeSeq += 1
    nodes[nodeSeq] = n
    return nodeSeq
  }

  static func dataHTML(_ url: String) -> String? {
    url.trimmed.groups("^data:[^,]*?;base64,([^,]+)").map { String(decoding: Data(looseBase64: $0[1] ?? ""), as: UTF8.self) }
  }

  private func dispatch(_ name: String, _ a: Args) throws -> Any? {
    let kv = KvStore.shared, ck = CookieStore.shared
    switch name {
    case "ajax": return ajax(a.s(0)).body
    case "connect": return pack(ajax(a.s(0)))
    case "ajaxAll":
      // 網址先在這條執行緒上解析好（可能含 JS），再同時下載
      let b = base.isEmpty ? source?.url ?? "" : base
      let reqs = (a[0] as? [Any] ?? []).map { AnalyzedURL(JSON.text($0), baseUrl: b, source: source, script: worker) }
      let out: [StrResponse] = blocking {
        await withTaskGroup(of: (Int, StrResponse).self) { g in
          for (i, r) in reqs.enumerated() {
            g.addTask { (i, (try? await r.send(throwOnError: false)) ?? StrResponse(url: r.url, body: "", code: 0)) }
          }
          var res = [StrResponse](repeating: StrResponse(url: "", body: ""), count: reqs.count)
          for await (i, r) in g { res[i] = r }
          return res
        }
      }
      return out.map(pack)

    case "get": return Self.vars.with { $0["\(source?.url ?? "")|\(a.s(0))"] } ?? ""
    case "put":
      let v = a[1].map { JSON.text($0) }
      Self.vars.with { $0["\(source?.url ?? "")|\(a.s(0))"] = v }
      return nil

    case "getString": return rule(a[1])?.getString(a.s(0), isUrl: a.flag(2)) ?? ""
    case "getStringList": return rule(a[1])?.getStringList(a.s(0), isUrl: a.flag(2)) ?? []
    case "getElements":
      let els = rule(nil)?.getElements(a.s(0)) ?? []
      let ns = els.compactMap { $0 as? Node }
      if !els.isEmpty, ns.count == els.count { return ["__ids": ns.map(keep)] }
      return els.map { Self.plain($0) ?? NSNull() }
    case "setContent":
      stack.last?.rule?.setContent(a[0] ?? "")
      if a[1] != nil { stack.last?.rule?.baseUrl = a.s(1) }
      return nil

    case "base64Decode": return Charset.decode(Data(looseBase64: a.s(0)), a.s(1, "utf-8"))
    case "base64Encode": return Data(a.s(0).utf8).base64EncodedString()
    case "md5Encode": return a.s(0).md5
    case "md5Encode16": return a.s(0).md5.ns.substring(with: NSRange(location: 8, length: 16))
    case "digestHex": return Hash.digest(Data(a.s(0).utf8), a.s(1, "MD5")).hex
    case "encodeURI": return URLText.encodeComponent(a.s(0), a.s(1, "utf-8"))
    case "hexDecodeToString": return String(decoding: Data(hexString: a.s(0)), as: UTF8.self)
    case "hexEncodeToString": return Data(a.s(0).utf8).hex
    case "strToBytes": return ints(Charset.encode(a.s(0), a.s(1, "utf-8")))
    case "bytesToStr": return Charset.decode(a.bytes(0), a.s(1, "utf-8"))
    case "b64ToBytes": return ints(Data(looseBase64: a.s(0)))
    case "bytesToB64": return a.bytes(0).base64EncodedString()
    case "urlDecode":
      let s = a.s(0).replacingOccurrences(of: "+", with: " ")
      if Charset.encoding(a.s(1)) == .utf8 { return URLText.decode(s) }
      var out = Data()
      let b = [UInt8](Charset.encode(s, a.s(1)))
      var i = 0
      while i < b.count {
        if b[i] == 37, i + 2 < b.count {
          out += Data(hexString: String(decoding: b[(i + 1)...(i + 2)], as: UTF8.self))
          i += 3
        } else {
          out.append(b[i])
          i += 1
        }
      }
      return Charset.decode(out, a.s(1))
    case "hexToBytes": return ints(Data(hexString: a.s(0)))
    case "t2s": return ChineseConvert.shared.convert(a.s(0), "t2s")
    case "s2t": return ChineseConvert.shared.convert(a.s(0), "s2t")
    case "webView":
      // html、網址、js、要攔的資源
      let h = filled(a[0]), u = filled(a[1]) ?? (base.isEmpty ? source?.url ?? "" : base), j = filled(a[2]), rx = filled(a[3]), hs = source?.headers ?? [:]
      return blocking { await host.webView(h, u, hs, j, rx) } ?? ""
    case "htmlFormat": return HTMLText.format(a.s(0))
    case "timeFormat": return Self.time(a.n(0), "yyyy-MM-dd HH:mm:ss", .current)
    case "timeFormatUTC": return Self.time(a.n(0), a.s(1, "yyyy-MM-dd HH:mm:ss"), TimeZone(secondsFromGMT: Int(a.n(2)) * 3600) ?? .current)
    case "uuid": return UUID().uuidString.lowercased()
    case "ua": return HTTP.userAgent
    case "sleep":
      Thread.sleep(forTimeInterval: min(max(a.n(0), 0), 10_000) / 1000)
      return nil

    case "log":
      Log.add("[js] \(a.s(0).prefix(500))")
      return nil
    case "toast":
      let m = a.s(0).trimmed
      if !m.isEmpty, !worker.silent { host.toast(m) }
      return nil
    case "startBrowser":
      if quiet || worker.silent { return nil }
      host.openBrowser(a.s(0), a.s(1), Self.dataHTML(a.s(0)))
      return nil
    case "startBrowserAwait":
      if worker.silent { throw AppError(SourceCheck.needPage) }
      let u = a.s(0), t = a.s(1), h = Self.dataHTML(u)
      guard let body = blocking({ await host.browserAwait(u, t, h) }) else { throw AppError("使用者取消") }
      return pack(StrResponse(url: u, body: body))
    case "getVerificationCode":
      if worker.silent { throw AppError(SourceCheck.needPage) }
      let u = a.s(0)
      return blocking { await host.verificationCode(u) } ?? ""
    case "refreshExplore":
      if !worker.silent { host.refreshExplore(source?.url ?? "") }
      return nil
    case "searchBook":
      if !worker.silent { host.searchBook(a.s(0)) }
      return nil
    case "deviceId":
      if let id = kv.get("deviceId") { return id }
      let id = String(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(16))
      kv.put("deviceId", id)
      return id

    case "cookieGet": return ck.get(a.s(0))
    case "cookieKey": return ck.key(a.s(0), a.s(1))
    case "cookieSet":
      ck.set(a.s(0), a.s(1))
      return nil
    case "cookieReplace":
      ck.replace(a.s(0), a.s(1))
      return nil
    case "cookieRemove":
      ck.remove(a.s(0))
      return nil

    case "cacheGet": return kv.get("cache_\(a.s(0))")
    case "cachePut":
      kv.put("cache_\(a.s(0))", a[1].map { JSON.text($0) }, seconds: Int(a.n(2)))
      return nil
    case "srcVarGet": return kv.get("srcVar_\(a.s(0))") ?? ""
    case "srcVarSet":
      kv.put("srcVar_\(a.s(0))", a[1].map { JSON.text($0) })
      return nil
    case "srcGet": return kv.get("src_\(a.s(0))_\(a.s(1))") ?? ""
    case "srcPut":
      kv.put("src_\(a.s(0))_\(a.s(1))", a.s(2))
      return nil
    case "loginHeaderGet": return kv.get("loginHeader_\(a.s(0))")
    case "loginHeaderPut":
      kv.put("loginHeader_\(a.s(0))", a.s(1))
      return nil
    case "loginInfoGet": return kv.get("loginInfo_\(a.s(0))")
    case "loginInfoPut":
      kv.put("loginInfo_\(a.s(0))", a.s(1))
      return nil

    case "symDecrypt":
      let out = sym(a).decrypt(SymmetricCrypto.decodeInput(a[3]))
      return a.s(5) == "bytes" ? ints(out) : String(decoding: out, as: UTF8.self)
    case "symEncrypt":
      let out = sym(a).encrypt(a[3] is [Any] ? a.bytes(3) : Data(a.s(3).utf8))
      switch a.s(5) {
      case "hex": return out.hex
      case "bytes": return ints(out)
      case "raw": return String(data: out, encoding: .isoLatin1) ?? ""
      default: return out.base64EncodedString()
      }
    case "hmac":
      let out = Hash.hmac(a.s(1), key: Data(a.s(2).utf8), data: Data(a.s(0).utf8))
      return a.s(3) == "base64" ? out.base64EncodedString() : out.hex

    case "jsoupParse": return [keep(try HTMLText.parse(a.s(0)))]
    case "jsoupSelect":
      return try nodeList(a[0]).compactMap { $0 as? Element }.flatMap { try $0.select(a.s(1)).array() }.map { keep($0) }
    case "jsoupGet": return try jsoupGet(nodeList(a[0]), a.s(1), a.s(2))
    default: throw AppError("不支援的函式 java.\(name)")
    }
  }

  private func nodeList(_ v: Any?) -> [Node] {
    ((v as? [Any]) ?? (v.map { [$0] } ?? [])).compactMap { ($0 as? NSNumber).flatMap { nodes[$0.intValue] } }
  }

  private func jsoupGet(_ ns: [Node], _ what: String, _ arg: String) throws -> Any? {
    let els = ns.compactMap { n -> Element? in (n as? Document).map { $0.body() ?? $0 } ?? (n as? Element) }
    switch what {
    case "text": return try els.map { try $0.text() }.joined(separator: " ")
    case "ownText": return els.map { $0.ownText() }.joined(separator: " ")
    case "html": return try els.map { try $0.html() }.joined(separator: "\n")
    case "outerHtml": return try els.map { try $0.outerHtml() }.joined(separator: "\n")
    case "attr": return try els.first { $0.hasAttr(arg) }?.attr(arg) ?? ""
    case "absUrl": return try els.first { $0.hasAttr(arg) }.map { URLText.absolute(base, try $0.attr(arg)) } ?? ""
    case "tagName": return els.first?.tagName() ?? ""
    case "children": return els.flatMap { $0.children().array() }.map { keep($0) }
    case "parent": return els.compactMap { $0.parent() }.map { keep($0) }
    case "eachText": return try els.map { try $0.text() }
    case "eachAttr": return try els.map { try $0.attr(arg) }
    case "hasClass": return els.contains { $0.hasClass(arg) } ? "true" : "false"
    default: return nil
    }
  }

  private func sym(_ a: Args) -> SymmetricCrypto {
    let enc = a.s(4, "utf8")
    func bytes(_ i: Int) -> Data? {
      guard let v = a[i] else { return nil }
      if v is [Any] { return a.bytes(i) }
      let s = JSON.text(v)
      return s.isEmpty ? nil : enc == "base64" ? Data(looseBase64: s) : enc == "hex" ? Data(hexString: s) : Data(s.utf8)
    }
    return SymmetricCrypto(a.s(0, "AES/ECB/PKCS5Padding"), key: bytes(1) ?? Data(), iv: bytes(2))
  }

  private static func time(_ ms: Double, _ f: String, _ z: TimeZone) -> String {
    let d = DateFormatter()
    d.locale = Locale(identifier: "en_US_POSIX")
    d.timeZone = z
    d.dateFormat = f
    return d.string(from: Date(timeIntervalSince1970: ms / 1000))
  }
}
