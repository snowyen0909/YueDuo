import CoreGraphics
import Foundation
import ZIPFoundation

/// 已安裝的 Aidoku 書源；欄位與 Flutter 版相同
struct AidokuSource: Identifiable, Hashable, Sendable {
  var id: String, name: String
  var version = 0
  var languages: [String] = []
  var urls: [String] = []
  /// 0 一般 1 含暗示 2 成人
  var contentRating = 0
  var enabled = true
  /// 章節是文字
  var novel = false

  var origin: String { Aidoku.prefix + id }
  var dir: URL { Paths.dir("aidoku/\(id)") }
  var icon: URL { dir.appendingPathComponent("icon.png") }

  init(json j: [String: Any]) {
    func l(_ k: String) -> [String] { (j[k] as? [Any])?.map { JSON.text($0) } ?? [] }
    id = JSON.text(j["id"])
    name = JSON.text(j["name"])
    if name.isEmpty { name = id }
    version = (j["version"] as? NSNumber)?.intValue ?? 0
    languages = l("languages")
    if languages.isEmpty, let x = j["lang"] { languages = [JSON.text(x)] }
    urls = (j["url"].map { [JSON.text($0)] } ?? []) + l("urls")
    contentRating = (j["contentRating"] as? NSNumber)?.intValue ?? 0
    enabled = (j["enabled"] as? Bool) ?? true
    let s = "\(id) \(name)".lowercased()
    novel = (j["novel"] as? Bool) ?? ["novel", "ranobe", "wenku", "suduguu", "小说", "小說"].contains(where: s.contains)
  }
  var json: [String: Any] {
    ["id": id, "name": name, "version": version, "languages": languages, "urls": urls, "contentRating": contentRating, "enabled": enabled, "novel": novel]
  }
}

/// 書源清單裡的一個書源
struct AidokuRepoItem: Identifiable, Hashable, Sendable {
  var id: String, name: String, version: Int, languages: [String], contentRating: Int, icon: String, download: String
}
struct AidokuRepo: Sendable {
  var url: String, name: String, items: [AidokuRepoItem]
}

/// 搜尋的篩選項目（filters.json）
struct AidokuFilter: Identifiable, Sendable {
  var id: String, type: String, title: String
  var options: [String] = [], ids: [String] = []
  var defaultIndex = 0, ascending = false

  func value(_ i: Int) -> String { ids.indices.contains(i) ? ids[i] : options[i] }
}

/// Aidoku 書源的安裝、設定，以及轉成 App 的書與章節
enum Aidoku {
  static let prefix = "aidoku:"
  static func isAidoku(_ origin: String) -> Bool { origin.hasPrefix(prefix) }

  private static let parts = ["main.wasm", "source.json", "filters.json", "settings.json", "icon.png"]
  private static let runtimes = Locked<[String: Task<AidokuRuntime, Error>]>([:])
  private static let list = Locked<[AidokuSource]?>(nil)

  // MARK: 清單

  static var installed: [AidokuSource] {
    list.with { l in
      if l == nil {
        l = (KvStore.shared.get("aidoku.installed").flatMap { JSON.parse($0) as? [Any] } ?? []).compactMap { $0 as? [String: Any] }.map(AidokuSource.init(json:))
      }
      return l!
    }
  }
  private static func change(_ f: (inout [AidokuSource]) -> Void) {
    var l = installed
    f(&l)
    let n = l
    list.with { $0 = n }
    KvStore.shared.put("aidoku.installed", JSON.string(n.map(\.json)))
  }
  static func source(_ origin: String) -> AidokuSource? { isAidoku(origin) ? installed.first { $0.origin == origin } : nil }
  static func set(_ id: String, _ f: (inout AidokuSource) -> Void) { change { l in if let i = l.firstIndex(where: { $0.id == id }) { f(&l[i]) } } }

  /// 沒有預設清單，由使用者自己加
  static var repos: [String] {
    get { (KvStore.shared.get("aidoku.repos").flatMap { JSON.parse($0) as? [Any] } ?? []).map { JSON.text($0) } }
    set { KvStore.shared.put("aidoku.repos", JSON.string(newValue)) }
  }

  static func repo(_ url: String) async throws -> AidokuRepo {
    var u = url.trimmed
    if !u.hasSuffix(".json") { u += (u.hasSuffix("/") ? "" : "/") + "index.min.json" }
    let (d, c, _, _) = try await HTTP.data(u, headers: ["User-Agent": HTTP.userAgent])
    if c != 200 { throw AppError("讀取書源清單失敗（HTTP \(c)）") }
    guard let r = parseRepo(d, u) else { throw AppError("這不是新版 Aidoku 的書源清單") }
    return r
  }

  static func parseRepo(_ d: Data, _ u: String) -> AidokuRepo? {
    guard let j = JSON.parse(String(decoding: d, as: UTF8.self)) as? [String: Any], let l = j["sources"] as? [Any] else { return nil }
    let items = l.compactMap { $0 as? [String: Any] }.compactMap { m -> AidokuRepoItem? in
      let dl = JSON.text(m["downloadURL"])
      if dl.isEmpty { return nil }  // 舊版格式
      let icon = JSON.text(m["iconURL"])
      let s = AidokuSource(json: m)
      return AidokuRepoItem(
        id: s.id, name: s.name, version: s.version, languages: s.languages, contentRating: s.contentRating, icon: icon.isEmpty ? "" : URLText.absolute(u, icon),
        download: URLText.absolute(u, dl))
    }
    let n = JSON.text(j["name"])
    return AidokuRepo(url: u, name: n.isEmpty ? u : n, items: items)
  }

  // MARK: 安裝

  @discardableResult
  static func install(from url: String) async throws -> AidokuSource {
    let (d, c, _, _) = try await HTTP.data(url, headers: ["User-Agent": HTTP.userAgent], timeout: 60)
    if c != 200 { throw AppError("下載失敗（HTTP \(c)）") }
    return try await Task.detached { try install(d) }.value
  }

  /// .aix 是 zip，內含 Payload/main.wasm、source.json…
  @discardableResult
  static func install(_ aix: Data) throws -> AidokuSource {
    guard let z = try? Archive(data: aix, accessMode: .read) else { throw AppError("這不是 Aidoku 書源檔") }
    var files: [String: Data] = [:]
    for e in z where e.type == .file {
      for n in parts where e.path == "Payload/" + n || e.path.hasSuffix("/Payload/" + n) {
        var b = Data()
        _ = try z.extract(e) { b.append($0) }
        files[n] = b
      }
    }
    guard let wasm = files["main.wasm"], let info = files["source.json"].flatMap({ JSON.parse(String(decoding: $0, as: UTF8.self)) as? [String: Any] }) else {
      throw AppError("這不是 Aidoku 書源檔")
    }
    let m = try AidokuRuntime.parse(wasm)
    if m.imports.contains(where: { $0.module == "aidoku" }) || !m.exports.contains(where: { $0.name == "get_search_manga_list" }) {
      throw AppError("這是舊版（Aidoku 0.6 以前）的書源，只支援新版")
    }
    let s = AidokuSource(json: info["info"] as? [String: Any] ?? info)
    if s.id.isEmpty || s.id.contains("/") || s.id.contains("..") { throw AppError("書源 ID 不正確") }
    try? FileManager.default.removeItem(at: s.dir)
    let dir = s.dir
    for (n, d) in files { try d.write(to: dir.appendingPathComponent(n), options: .atomic) }
    runtimes.with { $0[s.id] = nil }
    change { l in
      if let i = l.firstIndex(where: { $0.id == s.id }) {
        var n = s
        n.enabled = l[i].enabled
        n.novel = n.novel || l[i].novel
        l[i] = n
      } else {
        l.append(s)
      }
    }
    return s
  }

  static func uninstall(_ s: AidokuSource) {
    change { $0.removeAll { $0.id == s.id } }
    runtimes.with { $0[s.id] = nil }
    try? FileManager.default.removeItem(at: s.dir)
  }

  // MARK: 備份

  static func backup() -> [String: Any] {
    var files: [String: String] = [:]
    for s in installed {
      guard let z = try? Archive(data: Data(), accessMode: .create) else { continue }
      for n in parts {
        guard let d = try? Data(contentsOf: s.dir.appendingPathComponent(n)) else { continue }
        try? z.addEntry(with: "Payload/" + n, type: .file, uncompressedSize: Int64(d.count), compressionMethod: .deflate) { p, c in d.subdata(in: Int(p)..<(Int(p) + c)) }
      }
      files[s.id] = z.data?.base64EncodedString()
    }
    return ["repos": repos, "installed": installed.map(\.json), "files": files, "settings": KvStore.shared.all("aidoku.").filter { !["aidoku.installed", "aidoku.repos"].contains($0.key) }]
  }

  /// 補上沒有的清單和書源，版本較新的才覆蓋；設定只補這裡沒有的
  @discardableResult
  static func restore(_ j: [String: Any]) -> Int {
    let have = repos
    let more = (j["repos"] as? [Any] ?? []).map { JSON.text($0) }.filter { !have.contains($0) }
    if !more.isEmpty { repos = have + more }
    let meta = Dictionary((j["installed"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }.map { (JSON.text($0["id"]), AidokuSource(json: $0)) }) { a, _ in a }
    var n = 0
    for (id, v) in (j["files"] as? [String: Any] ?? [:]).sorted(by: { $0.key < $1.key }) {
      if let cur = installed.first(where: { $0.id == id }), cur.version >= meta[id]?.version ?? 0 { continue }
      do {
        try install(Data(looseBase64: JSON.text(v)))
        if let m = meta[id] {
          set(id) {
            $0.enabled = m.enabled
            $0.novel = m.novel
          }
        }
        n += 1
      } catch { Log.add("還原 Aidoku 書源 \(id) 失敗：\(error.localizedDescription)") }
    }
    for (k, v) in j["settings"] as? [String: Any] ?? [:] where k.hasPrefix("aidoku.") && KvStore.shared.get(k) == nil { KvStore.shared.put(k, JSON.text(v)) }
    return n
  }

  // MARK: 執行

  static func runtime(_ id: String) async throws -> AidokuRuntime {
    let t = runtimes.with { r -> Task<AidokuRuntime, Error> in
      if let t = r[id] { return t }
      let t = Task.detached { try await open(id) }
      r[id] = t
      return t
    }
    do { return try await t.value } catch {
      runtimes.with { $0[id] = nil }
      throw error
    }
  }

  private static func file(_ s: AidokuSource, _ n: String) -> Any? {
    (try? Data(contentsOf: s.dir.appendingPathComponent(n))).flatMap { JSON.parse(String(decoding: $0, as: UTF8.self)) }
  }
  private static func config(_ s: AidokuSource) -> [String: Any] { (file(s, "source.json") as? [String: Any])?["config"] as? [String: Any] ?? [:] }

  private static func open(_ id: String) async throws -> AidokuRuntime {
    guard let s = installed.first(where: { $0.id == id }) else { throw AppError("沒有安裝 Aidoku 書源 \(id)") }
    guard let wasm = try? Data(contentsOf: s.dir.appendingPathComponent("main.wasm")) else { throw AppError("「\(s.name)」的檔案不見了，請重新安裝") }
    let t0 = Date()
    let set = AidokuSettings(id), c = config(s)
    if s.languages.count > 1 {
      let mine = Set(Locale.preferredLanguages.map { $0.components(separatedBy: "-")[0] })
      let hit = s.languages.filter { mine.contains($0.components(separatedBy: "-")[0]) }
      if JSON.text(c["languageSelectType"]) == "single" { set.setDefault("language", hit.first ?? s.languages[0]) } else {
        set.setDefault("languages", hit.isEmpty ? [s.languages[0]] : hit)
      }
    }
    if (c["allowsBaseUrlSelect"] as? Bool) == true, s.urls.count > 1 { set.setDefault("url", s.urls[0]) }
    set.register(file(s, "settings.json") as? [Any] ?? [])
    let rt = try await AidokuRuntime(id, wasm, set)
    Perf.add("Aidoku 開啟書源", t0)
    return rt
  }

  /// 設定項目（攤平成一層，加上語言與網址）
  static func settings(_ s: AidokuSource) -> [[String: Any]] {
    var out: [[String: Any]] = []
    let c = config(s)
    if s.languages.count > 1 {
      let one = JSON.text(c["languageSelectType"]) == "single"
      out.append(["type": one ? "select" : "multi-select", "key": one ? "language" : "languages", "title": "語言", "values": s.languages])
    }
    if (c["allowsBaseUrlSelect"] as? Bool) == true, s.urls.count > 1 { out.append(["type": "select", "key": "url", "title": "網站網址", "values": s.urls]) }
    func add(_ l: [Any]) {
      for case let i as [String: Any] in l {
        if ["group", "page"].contains(JSON.text(i["type"])) {
          if !JSON.text(i["title"]).isEmpty { out.append(["type": "header", "title": JSON.text(i["title"])]) }
          add(i["items"] as? [Any] ?? [])
          if !JSON.text(i["footer"]).isEmpty { out.append(["type": "footer", "title": JSON.text(i["footer"])]) }
        } else {
          out.append(i)
        }
      }
    }
    add(file(s, "settings.json") as? [Any] ?? [])
    return out
  }

  static func filters(_ s: AidokuSource) -> [AidokuFilter] {
    (file(s, "filters.json") as? [Any] ?? []).compactMap { $0 as? [String: Any] }.compactMap { m in
      let t = JSON.text(m["type"]), title = JSON.text(m["title"] ?? m["name"]), id = JSON.text(m["id"])
      guard ["select", "sort", "check", "multi-select", "genre", "text"].contains(t), !(id + title).isEmpty else { return nil }
      var f = AidokuFilter(id: id.isEmpty ? title : id, type: t == "genre" ? "multi-select" : t, title: title.isEmpty ? id : title)
      f.options = (m["options"] as? [Any] ?? []).map { JSON.text($0) }
      f.ids = (m["ids"] as? [Any] ?? []).map { JSON.text($0) }
      if ["select", "sort", "multi-select"].contains(t), f.options.isEmpty { return nil }
      if t == "sort", let d = m["default"] as? [String: Any] {
        f.defaultIndex = (d["index"] as? NSNumber)?.intValue ?? 0
        f.ascending = (d["ascending"] as? Bool) ?? false
      } else if t == "select", let d = m["default"] {
        let v = JSON.text(d)
        f.defaultIndex = f.ids.firstIndex(of: v) ?? f.options.firstIndex(of: v) ?? 0
      }
      return f
    }
  }

  static func listings(_ s: AidokuSource) async throws -> [AListing] {
    var out = ((file(s, "source.json") as? [String: Any])?["listings"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }.map {
      AListing(id: JSON.text($0["id"]), name: JSON.text($0["name"] ?? $0["id"]), kind: ($0["kind"] as? NSNumber)?.intValue ?? 0)
    }
    let rt = try await runtime(s.id)
    if rt.has("get_listings"), let l = try? await rt.listings() {
      var ids = Set(out.map(\.id))
      out += l.filter { ids.insert($0.id).inserted }
    }
    return out
  }

  // MARK: 轉成 App 的書

  /// 編碼方式與 Flutter 版相同，兩邊才會是同一本書
  private static let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")
  static func bookUrl(_ id: String, _ key: String) -> String { "aidoku://\(id)/" + (key.addingPercentEncoding(withAllowedCharacters: safe) ?? key) }
  static func key(_ b: Book) -> String {
    let rest = b.bookUrl.dropPrefix(9)
    return URLText.decode(rest.firstIndex(of: "/").map { String(rest[rest.index(after: $0)...]) } ?? rest)
  }

  static func book(_ s: AidokuSource, _ m: AManga, into old: Book? = nil) -> Book {
    var b = old ?? Book()
    if old == nil {
      b.bookUrl = bookUrl(s.id, m.key)
      b.origin = s.origin
      b.originName = s.name
      b.type = s.novel ? 0 : 2
    }
    func set(_ k: String, _ p: WritableKeyPath<Book, String>, _ v: String) { if !v.isEmpty, !b.customFields.contains(k) { b[keyPath: p] = v } }
    set("name", \.name, m.title)
    var seen = Set<String>()
    set("author", \.author, ((m.authors ?? []) + (m.artists ?? [])).filter { !$0.trimmed.isEmpty && seen.insert($0).inserted }.joined(separator: "、"))
    set("coverUrl", \.coverUrl, m.cover ?? "")
    set("intro", \.intro, (m.description ?? "").trimmed)
    let st = [1: "連載中", 2: "已完結", 3: "已停止", 4: "休刊中"][m.status]
    set("kind", \.kind, ((st.map { [$0] } ?? []) + (m.tags ?? [])).joined(separator: ","))
    var c = m
    c.chapters = nil
    b.tocUrl = JSON.string(c.json)
    return b
  }

  /// 首頁一個區塊裡的書
  static func books(_ s: AidokuSource, _ h: AHomeSection) -> [Book] {
    h.mangas.map { book(s, $0) } + h.latest.map { m, c in
      var b = book(s, m)
      if let t = c.title, !t.isEmpty { b.lastChapter = t }
      return b
    } + h.links.compactMap { l in
      guard case .manga(let m)? = l.target else { return nil }
      var b = book(s, m)
      if b.name.isEmpty { b.name = l.title }
      if b.coverUrl.isEmpty { b.coverUrl = l.image ?? "" }
      return b
    }
  }

  static func manga(_ b: Book) -> AManga {
    if let j = JSON.parse(b.tocUrl) as? [String: Any] { return AManga(json: j) }
    var m = AManga(key: key(b), title: b.name)
    if !b.coverUrl.isEmpty { m.cover = b.coverUrl }
    return m
  }

  static func chapter(_ c: BookChapter) -> AChapter {
    if c.url.hasPrefix("aidoku-ch:"), let j = JSON.parse(c.url.dropPrefix(10)) as? [String: Any] { return AChapter(json: j) }
    return AChapter(key: c.url, title: c.title)
  }

  private static func need(_ b: Book) throws -> AidokuSource {
    guard let s = source(b.origin) else { throw AppError("沒有安裝這個 Aidoku 書源：\(b.originName)") }
    return s
  }

  /// 搜尋頁用：繁簡都試
  static func find(_ s: AidokuSource, _ q: String, page: Int = 1) async throws -> [Book] {
    try await SearchForms.run(q, charset: "", id: s.origin, page: page) { try await search(s, $0, page: page).0 }
  }
  static func search(_ s: AidokuSource, _ q: String, page: Int = 1, filters: [AFilter] = []) async throws -> ([Book], Bool) {
    let (l, more) = try await runtime(s.id).search(q, page: page, filters: filters)
    return (l.map { book(s, $0) }, more)
  }
  static func list(_ s: AidokuSource, _ l: AListing, page: Int) async throws -> ([Book], Bool) {
    let (r, more) = try await runtime(s.id).list(l, page: page)
    return (r.map { book(s, $0) }, more)
  }

  /// 更新詳情並取得目錄（Aidoku 新的在前，這裡反過來）
  static func toc(_ b: Book) async throws -> (Book, [BookChapter]) {
    let s = try need(b)
    let m = try await runtime(s.id).update(manga(b))
    var n = book(s, m, into: b)
    let l = (m.chapters ?? []).reversed().enumerated().map { BookChapter(title: $1.displayTitle, url: "aidoku-ch:" + JSON.string($1.json), index: $0) }
    n.totalChapters = l.count
    n.lastChapter = l.last?.title ?? n.lastChapter
    return (n, l)
  }

  /// 章節內容：漫畫是一行一張圖（ImageRef），小說是正文
  static func content(_ b: Book, _ c: BookChapter) async throws -> String {
    let s = try need(b)
    let rt = try await runtime(s.id)
    let pages = try await rt.pages(manga(b), chapter(c))
    let isText = pages.contains { if case .text = $0 { return true } else { return false } }
    let process = rt.has("process_page_image")
    var zips: [String: Archive] = [:]
    var out: [String] = []

    func save(_ d: Data) throws -> ImageRef {
      let n = "img-\(Hash.digest(d, "MD5").hex).jpg"
      try d.write(to: ChapterStore.bookDir(b).appendingPathComponent(n))
      return ImageRef(url: "bookfile:" + n)
    }
    for p in pages {
      var ref: ImageRef?
      switch p {
      case .text(let t):
        out.append(markdown(t))
        continue
      case .url(let u, let ctx):
        let (url, h) = try await rt.imageRequest(u, ctx)
        ref = ImageRef(url: url, headers: h, process: process ? ctx.map { JSON.string($0) } ?? "null" : nil)
      case .data(let d): ref = try save(d)
      case .image(let i): ref = try AidokuRuntime.encode(i, "public.jpeg").map(save)
      case .zip(let u, let path):
        if zips[u] == nil { zips[u] = try Archive(data: try await HTTP.data(u, headers: ["User-Agent": HTTP.userAgent], timeout: 60).0, accessMode: .read) }
        if let z = zips[u], let e = z[path] {
          var d = Data()
          _ = try z.extract(e) { d.append($0) }
          ref = try save(d)
        }
      }
      if let ref { out.append(isText ? "<img src=\"\(ref.line)\">" : ref.line) }
    }
    if out.isEmpty { throw AppError(pages.isEmpty ? "這一話是空的，可能要登入或付費" : "這一話沒有可顯示的內容") }
    if isText, !s.novel { set(s.id) { $0.novel = true } }
    return out.joined(separator: "\n")
  }

  /// 書源送來的 Markdown → 一段一行，圖片獨立一行
  static func markdown(_ md: String) -> String {
    let s = md.replacingOccurrences(of: "\r\n", with: "\n").replacing("<br\\s*/?>", .caseInsensitive) { _ in "\n" }
      .replacing("!\\[[^\\]]*\\]\\(\\s*<?([^)\\s>]+)>?(?:\\s+\"[^\"]*\")?\\s*\\)") { "\n<img src=\"\($0[1] ?? "")\">\n" }
      .replacing("<img[^>]*\\ssrc=\"([^\"]+)\"[^>]*>", .caseInsensitive) { "\n<img src=\"\($0[1] ?? "")\">\n" }
    var out: [String] = []
    for raw in s.components(separatedBy: "\n") {
      var l = raw.trimmed
      if l.isEmpty || l.matches("^([-*_]\\s*){3,}$") { continue }
      if l.hasPrefix("<img src=\"") {
        out.append(l)
        continue
      }
      // 跳脫字元先換成暫存符號，免得被當成粗體
      var esc: [String] = []
      l = l.replacing("\\\\([\\\\`*_{}\\[\\]()#+\\-.!>])") {
        esc.append($0[1] ?? "")
        return "\u{E000}\(esc.count - 1)\u{E001}"
      }
      l = l.removing("^#{1,6}\\s+").removing("^>\\s?").replacing("\\[([^\\]]*)\\]\\([^)]*\\)") { $0[1] ?? "" }
        .replacing("(\\*\\*|__)(.+?)\\1") { $0[2] ?? "" }.replacing("(?<![\\w*])\\*(?!\\s)(.+?)(?<!\\s)\\*(?![\\w*])") { $0[1] ?? "" }
        .removing("</?[a-zA-Z][^>]*>").replacing("\u{E000}(\\d+)\u{E001}") { Int($0[1] ?? "").map { esc[$0] } ?? "" }
      for (a, b) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&amp;", "&")] { l = l.replacingOccurrences(of: a, with: b) }
      if !l.trimmed.isEmpty { out.append(l.trimmed) }
    }
    return out.joined(separator: "\n")
  }

  /// 封面：先直接抓，不行再問書源要帶什麼標頭
  static func cover(_ b: Book) async -> Data? {
    guard let s = source(b.origin), !b.coverUrl.isEmpty else { return nil }
    func get(_ u: String, _ h: [String: String]) async -> Data? {
      let ua = ["User-Agent": VerifiedHosts.ua(u) ?? HTTP.userAgent]
      guard let (d, c, _, _) = try? await HTTP.data(URLText.encodeFull(u), headers: ua.merging(h) { $1 }), c < 400, Pictures.size(d) != nil else { return nil }
      return d
    }
    if let d = await get(b.coverUrl, s.urls.first.map { ["Referer": $0] } ?? [:]) { return d }
    guard let rt = try? await runtime(s.id), rt.has("get_image_request"), let (u, h) = try? await rt.imageRequest(b.coverUrl, nil) else { return nil }
    return await get(u, h)
  }

  // MARK: 登入

  static func loginName(_ s: AidokuSource, _ i: [String: Any]) -> String? {
    let set = AidokuSettings(s.id), k = JSON.text(i["key"])
    if JSON.text(i["method"]) == "basic" { return (set.get(k + ".username") as? String).flatMap { $0.isEmpty ? nil : $0 } }
    if let l = set.get(k + ".keys") as? [String], !l.isEmpty { return "" }
    let v = set.get(k)
    if (v as? Bool) == true || (v as? String)?.isEmpty == false { return "" }
    return (i["localStorageKeys"] as? [Any] ?? []).contains { set.get("\(k).ls.\(JSON.text($0))") != nil } ? "" : nil
  }

  static func basicLogin(_ s: AidokuSource, _ i: [String: Any], _ user: String, _ pass: String) async throws -> Bool {
    let rt = try await runtime(s.id), k = JSON.text(i["key"])
    if rt.has("handle_basic_login"), !(try await rt.basicLogin(k, user, pass)) { return false }
    rt.settings.set(k + ".username", user)
    rt.settings.set(k + ".password", pass)
    try await rt.notify(JSON.text(i["notification"]))
    return true
  }

  static func webLogin(_ s: AidokuSource, _ i: [String: Any], _ cookies: [String: String], _ local: [String: String]) async throws -> Bool {
    let rt = try await runtime(s.id), k = JSON.text(i["key"])
    let ok = rt.has("handle_web_login") ? try await rt.webLogin(k, cookies) : !cookies.isEmpty || !local.isEmpty
    if !ok { return false }
    let c = cookies.sorted { $0.key < $1.key }
    rt.settings.set(k + ".keys", c.map(\.key))
    rt.settings.set(k + ".values", c.map(\.value))
    for (n, v) in local { rt.settings.set("\(k).ls.\(n)", v) }
    rt.settings.set(k, true)
    try await rt.notify(JSON.text(i["notification"]))
    return true
  }

  /// 開登入網頁，等它導回 callbackScheme；有 PKCE 時用授權碼換 token
  static func oauth(_ s: AidokuSource, _ i: [String: Any], open: (URL, String) async throws -> URL?) async throws -> Bool {
    let rt = try await runtime(s.id), k = JSON.text(i["key"])
    var u = JSON.text(i["url"])
    if u.isEmpty { u = JSON.text(rt.settings.get(JSON.text(i["urlKey"]))) }
    guard var c = URLComponents(string: u) else { throw AppError("書源沒有提供登入網址") }
    var q = c.queryItems ?? []
    func arg(_ n: String) -> String? { q.first { $0.name == n }?.value }
    let client = arg("client_id"), redirect = arg("redirect_uri"), pkce = (i["pkce"] as? Bool) == true
    func b64(_ d: Data) -> String { d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
    let verifier = b64(Data((0..<32).map { _ in UInt8.random(in: 0...255) }))
    if pkce {
      rt.settings.set(k + ".codeVerifier", verifier)
      q.removeAll { ["code_challenge", "code_challenge_method", "response_type"].contains($0.name) }
      q += [URLQueryItem(name: "code_challenge", value: b64(Hash.digest(Data(verifier.utf8), "SHA-256"))), URLQueryItem(name: "code_challenge_method", value: "S256"), URLQueryItem(name: "response_type", value: "code")]
      c.queryItems = q
    }
    let scheme = JSON.text(i["callbackScheme"])
    guard let url = c.url, let back = try await open(url, scheme.isEmpty ? "aidoku" : scheme) else { return false }
    let token = JSON.text(i["tokenUrl"])
    if pkce, !token.isEmpty {
      guard let code = URLComponents(url: back, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "code" })?.value else { throw AppError("登入網頁沒有回傳授權碼") }
      var f = ["grant_type": "authorization_code", "code": code, "code_verifier": verifier]
      f["redirect_uri"] = redirect
      f["client_id"] = client
      let body = f.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: safe) ?? "")" }.joined(separator: "&")
      let (d, code2, _, _) = try await HTTP.data(token, method: "POST", body: body, headers: ["Content-Type": "application/x-www-form-urlencoded"])
      if code2 >= 400 { throw AppError("取得登入憑證失敗（HTTP \(code2)）") }
      rt.settings.set(k, String(decoding: d, as: UTF8.self))
    } else {
      rt.settings.set(k, back.absoluteString)
    }
    try await rt.notify(JSON.text(i["notification"]))
    return true
  }

  static func logout(_ s: AidokuSource, _ i: [String: Any]) async throws {
    let set = AidokuSettings(s.id), k = JSON.text(i["key"])
    for x in [".username", ".password", ".keys", ".values", ".codeVerifier", ""] { set.set(k + x, nil) }
    for l in i["localStorageKeys"] as? [Any] ?? [] { set.set("\(k).ls.\(JSON.text(l))", nil) }
    if (i["clearCookiesOnLogOut"] as? Bool) == true, let u = s.urls.first { CookieStore.shared.remove(u) }
    try await runtime(s.id).notify(JSON.text(i["notification"]))
  }
}

/// 書本更新：Legado 與 Aidoku 共用的入口
enum BookLoader {
  private static let running = Locked<[String: Task<(Book, [BookChapter]), Error>]>([:])

  /// 同一本正在抓就等同一份結果（詳情頁還在載入就點開始閱讀）
  static func update(_ b: Book, _ s: BookSource?, on w: ScriptWorker) async throws -> (Book, [BookChapter]) {
    let k = b.id
    let t = running.with { r -> Task<(Book, [BookChapter]), Error> in
      if let t = r[k] { return t }
      let q = AidokuRuntime.quiet
      let t = Task.detached(priority: .userInitiated) {
        defer { running.with { $0[k] = nil } }
        return try await AidokuRuntime.$quiet.withValue(q) { try await fetch(b, s, on: w) }
      }
      r[k] = t
      return t
    }
    return try await t.value
  }

  private static func fetch(_ b: Book, _ s: BookSource?, on w: ScriptWorker) async throws -> (Book, [BookChapter]) {
    if Aidoku.isAidoku(b.origin) { return try await Aidoku.toc(b) }
    if b.origin == WebReader.origin {
      if b.tocUrl.isEmpty { return (b, ChapterStore.loadToc(b) ?? []) }
      let l = try await WebReader.toc(b.tocUrl)
      if l.isEmpty { throw AppError("抓不到目錄") }
      return (b, l)
    }
    guard let s else { throw AppError("找不到這本書的書源") }
    let web = WebBook(s, on: w)
    var page: StrResponse?, failure: Error?
    do {
      let (i, res) = try await web.info(b)
      page = res
      let r = try await web.full(i, preloaded: res)
      if !r.1.isEmpty { return r }
    } catch is CancellationError { throw CancellationError() } catch { failure = error }
    // 書源給的連結不是書頁（搜尋頁常把分類、封面連結放前面）：換同一筆裡的其他連結
    for u in BookLinks.others(b, page: page, home: s.url) {
      try Task.checkCancellation()
      var c = b
      c.bookUrl = u
      c.tocUrl = ""
      guard let (i, res) = try? await web.info(c), let r = try? await web.full(i, preloaded: res), !r.1.isEmpty else { continue }
      Log.add("《\(b.name)》改用 \(u)，原本的 \(b.bookUrl.prefix(160)) 沒有目錄")
      return r
    }
    if let failure { throw failure }
    if let page, let e = NoChapters.find(page) { throw e }
    let t = (page?.body.groups("<title[^>]*>([^<]*)", .caseInsensitive)?[1] ?? "").trimmed.prefix(30)
    throw AppError("目錄是空的（\((page?.url ?? b.bookUrl).prefix(90))\(t.isEmpty ? "" : "「\(t)」")，\(page?.body.count ?? 0) 字）")
  }
}
