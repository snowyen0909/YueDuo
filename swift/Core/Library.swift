import Foundation

/// 章節內容：記憶體 → 磁碟 → 網路；同一章同時只抓一次
actor ChapterStore {
  static let shared = ChapterStore()
  private var memory: [String: [Block]] = [:]
  private var order: [String] = []
  private var running: [String: Task<[Block], Error>] = [:]
  private var epubs: [String: EPUBFile] = [:]

  static func bookDir(_ b: Book) -> URL { Paths.dir("books/\(b.id.md5)") }
  static func epubURL(_ b: Book) -> URL { Paths.dir("epub").appendingPathComponent(b.bookUrl) }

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
      guard let source else { throw AppError("找不到這本書的書源") }
      let t0 = Date()
      let t = try await WebBook(source, on: worker).content(ch, book: book, nextUrl: next)
      Perf.add("下載一章", t0)
      if t.trimmed.isEmpty { throw AppError("這一章沒有內容") }
      try? t.write(to: file, atomically: true, encoding: .utf8)
      return Self.blocks(t)
    }
    running[key] = task
    defer { running[key] = nil }
    let v = try await task.value
    remember(key, v)
    return v
  }

  func forget(_ book: Book, _ ch: BookChapter) {
    memory["\(book.id)|\(ch.url)"] = nil
    if !book.isLocal { try? FileManager.default.removeItem(at: Self.bookDir(book).appendingPathComponent(ch.url.md5 + ".txt")) }
  }

  static func blocks(_ t: String) -> [Block] { t.components(separatedBy: "\n").filter { !$0.isEmpty }.map { .text($0) } }

  // MARK: 目錄

  static func loadToc(_ b: Book) -> [BookChapter]? {
    (try? Data(contentsOf: bookDir(b).appendingPathComponent("toc.json"))).flatMap { try? JSONDecoder().decode([BookChapter].self, from: $0) }
  }
  static func saveToc(_ b: Book, _ c: [BookChapter]) {
    if let d = try? JSONEncoder().encode(c) { try? d.write(to: bookDir(b).appendingPathComponent("toc.json"), options: .atomic) }
  }
}
