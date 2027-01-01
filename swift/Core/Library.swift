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
  static func missingFile(_ b: Book) -> Bool {
    if !b.isLocal { return false }
    let fm = FileManager.default
    if LocalBook.isEPUB(b) { return !fm.fileExists(atPath: epubURL(b).path) }
    if LocalBook.isPDF(b) { return !fm.fileExists(atPath: LocalBook.pdfURL(b).path) }
    return localTextToc(b) == nil
  }

  /// 檢查本機文字書並直接交給閱讀器使用，省去第二次解析整份目錄。
  static func localTextToc(_ b: Book) -> [BookChapter]? {
    guard let list = loadToc(b), let c = list.first(where: { !ChapterPatches.inserted($0) }), isCached(b, c) else { return nil }
    return list
  }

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

  /// 部分 JS 規則將 API 錯誤當成一小段正文傳回。只辨認明確的單行提示。
  static func chapterNotice(_ text: String) -> String? {
    guard text.utf8.count <= 2048 else { return nil }
    let line = text.trimmed
    guard !line.contains(where: { $0.isNewline }) else { return nil }
    let hints = ["❌ 正文获取失败", "❌ 正文獲取失敗", "❌ 本章内容为空", "❌ 被站点反爬校验拦截",
                 "🔒 本章需要登录", "🔒 本章为付费", "⚠ 登录续期时网络异常", "✅ 登录已续期"]
    return hints.contains(where: { line.hasPrefix($0) }) ? line : nil
  }

  /// [original] 略過使用者匯入的替換章節
  func content(_ book: Book, _ source: BookSource?, _ chapters: [BookChapter], _ i: Int, on worker: ScriptWorker, original: Bool = false) async throws -> [Block] {
    let ch = chapters[i]
    if !original || ChapterPatches.inserted(ch) {
      if let t = ChapterPatches.content(book, ch) { return Self.blocks(HTMLText.lines(t)) }
      if ChapterPatches.inserted(ch) { throw AppError("找不到已匯入的自訂章節內容") }
    }
    let key = "\(book.id)|\(ch.url)"
    if let m = memory[key] { return m }
    // 預先載入已經在抓同一章時，直接等它的結果
    if let r = running[key] { return try await r.value }
    let next = chapters[(i + 1)...].first { !ChapterPatches.inserted($0) }?.url
    let file = Self.bookDir(book).appendingPathComponent(ch.url.md5 + ".txt")
    let local = LocalBook.isEPUB(book) ? try epub(book) : nil
    let task = Task.detached(priority: worker === ScriptWorker.preload ? .utility : .userInitiated) { () throws -> [Block] in
      if let local { return local.content(ch.url).0 }
      if book.isLocal {
        guard let t = try? String(contentsOf: file, encoding: .utf8) else { throw AppError("本機書籍的這一章不見了，請重新匯入") }
        return Self.blocks(t, raw: true)
      }
      // 舊版已寫入的提示也要略過，重新載入成功才覆蓋。
      if let t = try? String(contentsOf: file, encoding: .utf8), !t.isEmpty, Self.chapterNotice(t) == nil { return Self.blocks(t) }
      let t0 = Date()
      let t: String
      if Aidoku.isAidoku(book.origin) { t = try await Aidoku.content(book, ch) } else if book.origin == WebReader.origin { t = try await WebReader.chapterText(ch) } else {
        guard let source else { throw AppError("找不到這本書的書源") }
        t = try await WebBook(source, on: worker).content(ch, book: book, nextUrl: next)
      }
      Perf.add("下載一章", t0)
      if let message = Self.chapterNotice(t) { throw AppError(message) }
      if t.trimmed.isEmpty { throw AppError("這一章沒有內容") }
      if !t.contains("\n"), !Aidoku.isAidoku(book.origin), t.matches("^(https?|data):\\S+$") { throw AppError("這是有聲或影片內容，請到書籍詳情把類型改成有聲或影片") }
      try? t.write(to: file, atomically: true, encoding: .utf8)
      return Self.blocks(t)
    }
    running[key] = task
    defer { running[key] = nil }
    let v = try await task.value
    remember(key, v)
    return v
  }

  /// 從瀏覽器帶回的本章只留在記憶體，不加入離線下載。
  func rememberDisplayed(_ book: Book, _ chapter: BookChapter, _ text: String) {
    remember("\(book.id)|\(chapter.url)", text.components(separatedBy: "\n").map { .text($0) })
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
    if book.isLocal { return }
    for k in memory.keys where k.hasPrefix(book.id + "|") { memory[k] = nil }
    let d = Self.bookDir(book)
    for f in (try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil)) ?? [] where f.pathExtension == "txt" || f.lastPathComponent.hasPrefix("img-") {
      try? FileManager.default.removeItem(at: f)
    }
  }

  /// 一行一段；`<img src="…">` 和漫畫圖片行是圖
  /// [raw]：本機檔保留空行與縮排，位置才對得上正式版
  static func blocks(_ t: String, raw: Bool = false) -> [Block] {
    t.components(separatedBy: "\n").filter { raw || !$0.isEmpty }.map { l in
      if raw, let i = LocalBook.imageOf(l) { return .image(i) }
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
    if LocalBook.isPDF(book) {
      let n = PDFPages.count(LocalBook.pdfURL(book))
      if n == 0 { throw AppError("這份 PDF 打不開") }
      return .images((0..<n).map { ImageRef(url: "pdfpage:\($0)") })
    }
    if LocalBook.isEPUB(book) {
      let l = try epub(book).content(ch.url).0.compactMap { if case .image(let p) = $0 { return ImageRef(url: "epubfile:" + p) } else { return nil } }
      return l.isEmpty ? .text : .images(l)
    }
    let task = Task.detached(priority: .userInitiated) { () throws -> MangaContent in
      func parse(_ t: String) -> MangaContent {
        let l = t.components(separatedBy: "\n").filter { !$0.trimmed.isEmpty }.map { $0.hasPrefix("localfile:") ? "bookfile:" + $0.dropPrefix(10) : $0 }
        let r = l.compactMap(ImageRef.init(line:))
        return r.isEmpty || r.count * 2 < l.count ? .text : .images(r)
      }
      if let t = try? String(contentsOf: file, encoding: .utf8), !t.isEmpty { return parse(t) }
      let t0 = Date()
      let t: String
      if Aidoku.isAidoku(book.origin) { t = try await Aidoku.content(book, ch) } else if book.origin == WebReader.origin { t = try await WebManga.chapter(ch) } else {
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
    guard let data = try? Data(contentsOf: bookDir(b).appendingPathComponent("toc.json")),
          let list = try? JSONDecoder().decode([BookChapter].self, from: data) else { return nil }
    let ordered = b.origin == WebReader.origin && !b.tocUrl.isEmpty ? WebReader.readingOrder(list) : list
    return ChapterPatches.toc(b, ordered)
  }
  static func saveToc(_ b: Book, _ c: [BookChapter]) {
    if let d = try? JSONEncoder().encode(c.filter { !ChapterPatches.inserted($0) }) { try? d.write(to: bookDir(b).appendingPathComponent("toc.json"), options: .atomic) }
  }
}
