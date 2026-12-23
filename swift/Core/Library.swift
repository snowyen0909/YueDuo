import Foundation

/// 一話漫畫；書源送來的其實是小說時是 text
enum MangaContent: Sendable {
  case images([ImageRef])
  case text
}

/// 章節內容：記憶體 → 磁碟 → 網路；同一章同時只抓一次
actor ChapterStore {
  static let shared = ChapterStore()
  private var memory: [String: [Block]] = [:]
  private var order: [String] = []
  private var running: [String: Task<[Block], Error>] = [:]
  private var pictures: [String: Task<MangaContent, Error>] = [:]
  private var epubs: [String: EPUBFile] = [:]

  static func bookDir(_ b: Book) -> URL { Paths.dir("books/\(b.id.md5)") }
  static func epubURL(_ b: Book) -> URL {
    Paths.dir("epub").appendingPathComponent(b.bookUrl.hasPrefix("local://") ? b.bookUrl.md5 + ".epub" : b.bookUrl)
  }
  /// 本機書的檔案不在備份裡，還原後要重新匯入
  static func missingFile(_ b: Book) -> Bool { b.isLocal && !FileManager.default.fileExists(atPath: epubURL(b).path) }

  private func remember(_ k: String, _ v: [Block]) {
    if memory[k] == nil { order.append(k) }
    memory[k] = v
    if order.count > 40 { memory[order.removeFirst()] = nil }
  }

  func epub(_ b: Book) throws -> EPUBFile {
    if let e = epubs[b.bookUrl] { return e }
    let e = try EPUBFile(Self.epubURL(b))
    epubs = [b.bookUrl: e]
    return e
  }

  func content(_ book: Book, _ source: BookSource?, _ chapters: [BookChapter], _ i: Int, on worker: ScriptWorker) async throws -> [Block] {
    let ch = chapters[i]
    let key = "\(book.id)|\(ch.url)"
    if let m = memory[key] { return m }
    // 預先載入已經在抓同一章時，直接等它的結果
    if let r = running[key] { return try await r.value }
    let next = i + 1 < chapters.count ? chapters[i + 1].url : nil
    let file = Self.bookDir(book).appendingPathComponent(ch.url.md5 + ".txt")
    let local = book.isLocal ? try epub(book) : nil
    let task = Task.detached(priority: .userInitiated) { () throws -> [Block] in
      if let local { return local.content(ch.url).0 }
      if let t = try? String(contentsOf: file, encoding: .utf8), !t.isEmpty { return Self.blocks(t) }
      let t0 = Date()
      let t: String
      if Aidoku.isAidoku(book.origin) { t = try await Aidoku.content(book, ch) } else {
        guard let source else { throw AppError("找不到這本書的書源") }
        t = try await WebBook(source, on: worker).content(ch, book: book, nextUrl: next)
      }
      Perf.add("下載一章", t0)
      if t.trimmed.isEmpty { throw AppError("這一章沒有內容") }
      if !t.contains("\n"), !Aidoku.isAidoku(book.origin), t.matches("^(https?|data):\\S+$") { throw AppError("這是有聲或影片內容，試驗版還不能開") }
      try? t.write(to: file, atomically: true, encoding: .utf8)
      return Self.blocks(t)
    }
    running[key] = task
    defer { running[key] = nil }
    let v = try await task.value
    remember(key, v)
    return v
  }

  func dropMemory() {
    memory = [:]
    order = []
  }

  func forget(_ book: Book, _ ch: BookChapter) {
    memory["\(book.id)|\(ch.url)"] = nil
    if !book.isLocal { try? FileManager.default.removeItem(at: Self.bookDir(book).appendingPathComponent(ch.url.md5 + ".txt")) }
  }

  /// 清掉下載的章節（目錄和封面留著）
  func clear(_ book: Book) {
    for k in memory.keys where k.hasPrefix(book.id + "|") { memory[k] = nil }
    let d = Self.bookDir(book)
    for f in (try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil)) ?? [] where f.pathExtension == "txt" || f.lastPathComponent.hasPrefix("img-") {
      try? FileManager.default.removeItem(at: f)
    }
  }

  /// 一行一段；`<img src="…">` 和漫畫圖片行是圖
  static func blocks(_ t: String) -> [Block] {
    t.components(separatedBy: "\n").filter { !$0.isEmpty }.map { l in
      if l.hasPrefix("<img src=\""), l.hasSuffix("\">") { return .image(String(l.dropFirst(10).dropLast(2))) }
      // 標成小說的書源偶爾有整章都是圖的
      if ImageRef(line: l) != nil, l.contains("\t{") || l.hasPrefix("bookfile:") || l.matches("^https?://\\S+\\.(jpe?g|png|webp|gif|avif)(\\?\\S*)?$", .caseInsensitive) { return .image(l) }
      return .text(l)
    }
  }

  // MARK: 漫畫

  func manga(_ book: Book, _ source: BookSource?, _ chapters: [BookChapter], _ i: Int, on worker: ScriptWorker) async throws -> MangaContent {
    let ch = chapters[i], key = "\(book.id)|\(ch.url)"
    if let r = pictures[key] { return try await r.value }
    let next = i + 1 < chapters.count ? chapters[i + 1].url : nil
    let file = Self.bookDir(book).appendingPathComponent(ch.url.md5 + ".txt")
    let task = Task.detached(priority: .userInitiated) { () throws -> MangaContent in
      func parse(_ t: String) -> MangaContent {
        let l = t.components(separatedBy: "\n").filter { !$0.trimmed.isEmpty }
        let r = l.compactMap(ImageRef.init(line:))
        return r.isEmpty || r.count * 2 < l.count ? .text : .images(r)
      }
      if let t = try? String(contentsOf: file, encoding: .utf8), !t.isEmpty { return parse(t) }
      let t0 = Date()
      let t: String
      if Aidoku.isAidoku(book.origin) { t = try await Aidoku.content(book, ch) } else {
        guard let source else { throw AppError("找不到這本書的書源") }
        t = try await WebBook(source, on: worker).images(ch, book: book, nextUrl: next).map(\.line).joined(separator: "\n")
        if t.isEmpty { throw AppError("這一話沒有圖片") }
      }
      Perf.add("漫畫一話的圖片清單", t0)
      try? t.write(to: file, atomically: true, encoding: .utf8)
      return parse(t)
    }
    pictures[key] = task
    defer { pictures[key] = nil }
    return try await task.value
  }

  // MARK: 目錄

  static func loadToc(_ b: Book) -> [BookChapter]? {
    (try? Data(contentsOf: bookDir(b).appendingPathComponent("toc.json"))).flatMap { try? JSONDecoder().decode([BookChapter].self, from: $0) }
  }
  static func saveToc(_ b: Book, _ c: [BookChapter]) {
    if let d = try? JSONEncoder().encode(c) { try? d.write(to: bookDir(b).appendingPathComponent("toc.json"), options: .atomic) }
  }
}
