import Foundation

/// 搜尋 → 詳情 → 目錄 → 正文。下載不佔用腳本執行緒，只有解析在 worker 上跑。
struct WebBook: Sendable {
  let source: BookSource
  let worker: ScriptWorker

  init(_ s: BookSource, on w: ScriptWorker) {
    source = s
    worker = w
  }

  private func fetch(_ url: String, key: String = "", page: Int = 1, throwOnError: Bool = true, sourceRegex: String? = nil, book: Book? = nil, chapter: BookChapter? = nil) async throws
    -> StrResponse
  {
    let s = source
    let req = try await worker.run { AnalyzedURL(url, baseUrl: s.url, key: key, page: page, source: s, script: $0, book: book, chapter: chapter) }
    let check = s.str("loginCheckJs").trimmed.removing("^(<js>|@js:)").removing("</js>$")
    if check.isEmpty || req.url.hasPrefix("data:") { return try await req.send(throwOnError: throwOnError, sourceRegex: sourceRegex) }
    // 登入檢查：書源看過回應，可以換成重新取得的
    let r = try await req.send(throwOnError: false, sourceRegex: sourceRegex)
    let out: StrResponse = try await worker.run { w in
      let j = JSON.string(["body": r.body, "url": r.url, "code": r.code, "headers": r.headers] as [String: Any])
      let code = """
        result=__legado.resp(\(j));java.getStrResponse=function(){return __legado.resp(__legado.call('connect',[\(JSON.literal(url))]));};
        var __o=eval(\(JSON.literal(ScriptContext.rhino(check))));
        __o&&typeof __o.body==='function'?{body:String(__o.body()),url:String(__o.url()),code:__o.code()}:null
        """
      guard let m = w.context(s).eval(code, baseUrl: r.url, key: key, page: page) as? [String: Any] else { return r }
      return StrResponse(url: filled(m["url"]) ?? r.url, body: JSON.text(m["body"]), code: (m["code"] as? NSNumber)?.intValue ?? r.code, headers: r.headers)
    }
    if out.code >= 400, throwOnError { throw AppError("HTTP \(out.code)  \(out.url.prefix(160))") }
    return out
  }

  private func rule(_ w: ScriptWorker, _ r: StrResponse, _ book: Book? = nil, _ ch: BookChapter? = nil) -> AnalyzeRule {
    let a = AnalyzeRule(r.body, baseUrl: r.url, source: source, script: w)
    a.book = book
    a.chapter = ch
    return a
  }

  // MARK: 搜尋與發現

  func search(_ key: String, page: Int = 1) async throws -> [Book] {
    if source.searchUrl.isEmpty { return [] }
    return try await SearchForms.run(key, charset: SearchForms.charset(source), id: source.url, page: page) { k in
      let r = try await fetch(source.searchUrl, key: k, page: page), l = try await bookList(r, source.rule("ruleSearch"), k)
      if l.isEmpty, let w = SearchWait.find(r.body) { throw w }
      return l
    }
  }

  func explore(_ url: String, page: Int) async throws -> [Book] {
    try await bookList(try await fetch(url, page: page), source.ruleExplore, nil)
  }

  private func bookList(_ res: StrResponse, _ r: [String: String], _ key: String?) async throws -> [Book] {
    let s = source
    return try await worker.run { w in
      let a = rule(w, res)
      a.key = key
      return a.getElements(r["bookList"] ?? "").compactMap { e in
        let c = a.child(e)
        func g(_ k: String) -> String { c.getString(r[k] ?? "") }
        var b = Book()
        b.name = Self.clean(g("name"))
        if b.name.isEmpty { return nil }
        b.author = Self.author(g("author"))
        b.bookUrl = c.getString(r["bookUrl"] ?? "", isUrl: true)
        let links = BookLinks.inside(e, name: b.name, base: res.url)
        if b.bookUrl.isEmpty { b.bookUrl = links.first ?? res.url }
        b.coverUrl = c.getString(r["coverUrl"] ?? "", isUrl: true)
        b.intro = HTMLText.format(g("intro"))
        b.kind = g("kind").replacingOccurrences(of: "\n", with: ",")
        b.lastChapter = g("lastChapter")
        b.wordCount = g("wordCount")
        b.origin = s.url
        b.originName = s.name
        b.type = s.type
        // 聚合書源：一個書源裡有小說、聽書、漫畫
        if s.type == 0 { b.type = ((e as? [String: Any]).flatMap { Book.kind(of: JSON.text($0["tab"])) } ?? b.guessed) ?? 0 }
        BookLinks.remember(b, links)
        return b
      }
    }
  }

  /// JS 產生的分類會存起來，下次直接用；refresh 才重跑
  func exploreKinds(refresh: Bool) async throws -> [ExploreKind] {
    var raw = source.exploreUrl.trimmed
    if raw.isEmpty { return [] }
    if let ps = RulePiece.split(raw) {
      let key = "exploreKinds_\(source.url)", hash = raw.md5
      let hit = refresh ? nil : KvStore.shared.get(key).flatMap { JSON.parse($0) as? [String: String] }
      if let hit, hit["h"] == hash, let v = hit["v"], !v.isEmpty {
        raw = v
      } else {
        let s = source
        raw = try await worker.run { w in
          var cur: Any? = ""
          let c = w.context(s)
          c.lastError = nil
          for p in ps { cur = p.isJs ? c.eval(p.text, result: cur, baseUrl: s.url) : p.text }
          if cur == nil, let e = c.lastError { throw AppError(e) }
          return JSON.text(cur).trimmed
        }
        if !raw.isEmpty { KvStore.shared.put(key, JSON.string(["h": hash, "v": raw])) }
      }
    }
    if raw.hasPrefix("["), let l = JSON.parse(raw) as? [Any] { return l.compactMap { ($0 as? [String: Any]).flatMap(ExploreKind.init) } }
    return raw.splitting("(&&|\\n)+").map(\.trimmed).filter { !$0.isEmpty }.map { l in
      guard let r = l.range(of: "::") else { return ExploreKind(title: l, url: "") }
      return ExploreKind(title: String(l[..<r.lowerBound]).trimmed, url: String(l[r.upperBound...]).trimmed)
    }
  }

  /// 發現頁按鈕、下拉選單的動作；登入頁按鈕也走這裡（[prefix] 放書源的登入函式）
  func action(_ code: String, info: [String: Any] = [:], prefix: String = "", result: Any? = nil) async throws {
    var c = code.trimmed
    if c.hasPrefix("{{"), c.hasSuffix("}}") { c = String(c.dropFirst(2).dropLast(2)) }
    if c.isEmpty { return }
    let s = source
    try await worker.run { w in
      let x = w.context(s)
      x.lastError = nil
      _ = x.eval(prefix + "\n" + c, result: result, baseUrl: s.url, infoMap: info)
      if let e = x.lastError { throw AppError(e) }
    }
  }

  // MARK: 詳情與目錄

  func info(_ b: Book) async throws -> (Book, StrResponse) {
    let res = try await fetch(b.bookUrl, book: b)
    let r = source.rule("ruleBookInfo")
    let out: Book = try await worker.run { w in
      let a = rule(w, res, b)
      if let i = r["init"], !i.isEmpty, let e = a.getElements(i).first { a.setContent(e) }
      var n = b
      func take(_ k: String, _ p: WritableKeyPath<Book, String>, _ f: (String) -> String = { $0 }) {
        if b.customFields.contains(k) { return }
        let v = f(a.getString(r[k] ?? ""))
        if !v.isEmpty { n[keyPath: p] = v }
      }
      take("name", \.name, Self.clean)
      take("author", \.author, Self.author)
      take("intro", \.intro, HTMLText.format)
      take("kind", \.kind) { $0.replacingOccurrences(of: "\n", with: ",") }
      take("lastChapter", \.lastChapter)
      let cover = a.getString(r["coverUrl"] ?? "", isUrl: true)
      if !cover.isEmpty, !b.customFields.contains("coverUrl") { n.coverUrl = cover }
      let toc = a.getString(r["tocUrl"] ?? "", isUrl: true)
      n.tocUrl = toc.isEmpty ? res.url : toc
      if let t = a.out.type, !b.customFields.contains("type") { n.type = t }
      return n
    }
    return (out, res)
  }

  func toc(_ b: Book, preloaded: StrResponse? = nil) async throws -> [BookChapter] { try await full(b, preloaded: preloaded).1 }

  /// 目錄；規則改了書的類型時一起帶回來
  func full(_ b: Book, preloaded: StrResponse? = nil) async throws -> (Book, [BookChapter]) {
    var book = b
    let r = source.rule("ruleToc")
    var listRule = r["chapterList"] ?? ""
    let reverse = listRule.hasPrefix("-")
    if reverse { listRule.removeFirst() }
    let start = b.tocUrl.isEmpty ? b.bookUrl : b.tocUrl

    func parse(_ res: StrResponse) async throws -> ([BookChapter], [String], Int?) {
      let rl = listRule
      return try await worker.run { w in
        let a = rule(w, res, b)
        let list = a.getElements(rl).compactMap { e -> BookChapter? in
          let c = a.child(e)
          let t = c.getString(r["chapterName"] ?? "")
          if t.isEmpty { return nil }
          let u = c.getString(r["chapterUrl"] ?? "", isUrl: true)
          return BookChapter(title: t, url: u.isEmpty ? res.url : u, index: 0)
        }
        let nr = r["nextTocUrl"] ?? ""
        return (list, nr.isEmpty ? [] : a.getStringList(nr, isUrl: true), a.out.type)
      }
    }

    var res: StrResponse
    if let p = preloaded, p.url == start { res = p } else { res = try await fetch(start, book: b) }
    var all: [BookChapter] = []
    var seen: Set<String> = [], typed = false
    for _ in 0..<100 {
      seen.insert(res.url)
      let (l, n, t) = try await parse(res)
      all += l
      if let t {
        book.type = t
        typed = true
      }
      let next = n.filter { !seen.contains($0) }
      if next.isEmpty { break }
      if next.count > 1 {
        // 一次給出所有分頁：同時下載、照順序解析
        let pages = try await withThrowingTaskGroup(of: (Int, StrResponse).self) { g in
          for (i, u) in next.enumerated() { g.addTask { (i, try await fetch(u, book: b)) } }
          var m: [Int: StrResponse] = [:]
          for try await (i, p) in g { m[i] = p }
          return next.indices.compactMap { m[$0] }
        }
        for p in pages { all += try await parse(p).0 }
        break
      }
      res = try await fetch(next[0], book: b)
    }
    var dup: Set<String> = []
    var out: [BookChapter] = []
    for c in reverse ? all.reversed() : all where dup.insert("\(c.url)|\(c.title)").inserted {
      out.append(BookChapter(title: c.title, url: c.url, index: out.count))
    }
    if book.type == 0, !typed { book.type = b.kind(in: source) }
    if b.customFields.contains("type") { book.type = b.type }
    return (book, out)
  }

  // MARK: 正文

  func content(_ ch: BookChapter, book: Book, nextUrl: String?) async throws -> String {
    let r = source.rule("ruleContent")
    let cr = r["content"] ?? ""
    let isJs = RulePiece.split(cr) != nil
    let sr = (r["sourceRegex"] ?? "").trimmed
    var parts: [String] = []
    var seen: Set<String> = []
    var url = ch.url
    for _ in 0..<30 {
      seen.insert(url)
      let res = try await fetch(url, throwOnError: !isJs, sourceRegex: sr.isEmpty ? nil : sr, book: book, chapter: ch)
      let (t, n): (String, String) = try await worker.run { w in
        let a = rule(w, res, book, ch)
        a.nextChapterUrl = nextUrl
        let c = w.context(source)
        c.lastError = nil
        let t = a.getString(cr)
        if t.isEmpty, let e = c.lastError { throw AppError(e) }
        let nr = r["nextContentUrl"] ?? ""
        return (t.contains("<") ? HTMLText.format(t, images: res.url) : HTMLText.lines(t), nr.isEmpty ? "" : a.getString(nr, isUrl: true))
      }
      parts.append(t)
      if n.isEmpty || seen.contains(n) || n == nextUrl { break }
      url = n
    }
    var out = parts.joined(separator: "\n")
    if let rr = r["replaceRegex"], !rr.isEmpty {
      let text = out
      let u = ch.url
      out = try await worker.run { w in
        if RulePiece.split(rr) != nil { return rule(w, StrResponse(url: u, body: text), book, ch).getString(rr) }
        return HTMLText.lines(RegexPart(rr.hasPrefix("##") ? rr : "##" + rr).apply(text))
      }
    }
    return out
  }

  /// 規則結果原樣回傳（有聲書、影片的播放網址）
  func raw(_ ch: BookChapter, book: Book) async throws -> String {
    let r = source.rule("ruleContent"), cr = r["content"] ?? "", sr = (r["sourceRegex"] ?? "").trimmed
    let res = try await fetch(ch.url, throwOnError: RulePiece.split(cr) == nil, sourceRegex: sr.isEmpty ? nil : sr, book: book, chapter: ch)
    if cr.trimmed.isEmpty { return res.body.count < 4000 ? res.body : ch.url }
    return try await worker.run { w in
      let c = w.context(source)
      c.lastError = nil
      c.quiet = true
      defer { c.quiet = false }
      let t = rule(w, res, book, ch).getString(cr)
      if t.isEmpty, let e = c.lastError { throw AppError(e) }
      return t
    }
  }

  /// 漫畫的一話：正文裡的 <img>，或一行一個網址
  func images(_ ch: BookChapter, book: Book, nextUrl: String?) async throws -> [ImageRef] {
    let r = source.rule("ruleContent")
    let cr = r["content"] ?? "", nr = r["nextContentUrl"] ?? "", sr = (r["sourceRegex"] ?? "").trimmed
    let isJs = RulePiece.split(cr) != nil
    var base = source.headers
    if ch.url.hasPrefix("http") { base["Referer"] = base["Referer"] ?? AnalyzedURL.splitOptions(ch.url)?.0 ?? ch.url }
    let headers = base
    var out: [ImageRef] = []
    var seen: Set<String> = []
    var url = ch.url
    for _ in 0..<50 {
      seen.insert(url)
      let res = try await fetch(url, throwOnError: !isJs, sourceRegex: sr.isEmpty ? nil : sr, book: book, chapter: ch)
      let (l, n): ([ImageRef], String) = try await worker.run { w in
        let a = rule(w, res, book, ch)
        a.nextChapterUrl = nextUrl
        let c = w.context(source)
        c.lastError = nil
        let t = a.getString(cr)
        if t.isEmpty, let e = c.lastError { throw AppError(e) }
        return (Self.images(t, res.url, headers), nr.isEmpty ? "" : a.getString(nr, isUrl: true))
      }
      out += l
      if n.isEmpty || seen.contains(n) || n == nextUrl { break }
      url = n
    }
    return out
  }

  static func images(_ t: String, _ base: String, _ headers: [String: String]) -> [ImageRef] {
    let l: [String]
    if t.contains("<img") {
      l = HTMLText.images(t).map(\.1)
    } else {
      l = t.components(separatedBy: "\n").flatMap { x in x.matches(",\\s*\\{") ? [x] : x.components(separatedBy: ",") }
    }
    return l.map(\.trimmed).filter { !$0.isEmpty && !$0.hasPrefix("data:") }.map { s in
      let (u, o) = AnalyzedURL.splitOptions(s) ?? (s, "")
      let h = (JSON.lenient(o) as? [String: Any])?["headers"]
      let m = (h as? [String: Any]) ?? (h as? String).flatMap { JSON.lenient($0) as? [String: Any] } ?? [:]
      return ImageRef(url: URLText.absolute(base, u), headers: headers.merging(m.mapValues { JSON.text($0) }) { $1 })
    }.filter { $0.url.hasPrefix("http") }
  }

  static func clean(_ s: String) -> String { s.replacing("\\s+") { _ in " " }.trimmed }
  static func author(_ s: String) -> String { clean(s).removing("^(作\\s*者|author)\\s*[:：]\\s*", .caseInsensitive) }
}
