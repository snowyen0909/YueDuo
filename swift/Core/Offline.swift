import Foundation
import ZIPFoundation

/// 已下載章節的統計與清除
extension ChapterStore {
  /// 已存章節網址的 md5
  static func cached(_ b: Book) -> Set<String> {
    Set(((try? FileManager.default.contentsOfDirectory(atPath: bookDir(b).path)) ?? []).filter { $0.hasSuffix(".txt") }.map { String($0.dropLast(4)) })
  }
  static func isCached(_ b: Book, _ c: BookChapter) -> Bool { FileManager.default.fileExists(atPath: bookDir(b).appendingPathComponent(c.url.md5 + ".txt").path) }

  struct Stat: Sendable { var chapters: Int, total: Int, bytes: Int }
  static func stat(_ b: Book) -> Stat? {
    let l = (try? FileManager.default.contentsOfDirectory(at: bookDir(b), includingPropertiesForKeys: [.fileSizeKey])) ?? []
    let n = l.filter { $0.pathExtension == "txt" }.count
    if n == 0 { return nil }
    let bytes = l.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    return Stat(chapters: n, total: loadToc(b)?.count ?? n, bytes: bytes)
  }

  static func totalBytes() -> Int {
    var n = 0
    for d in [Paths.dir("books"), Pictures.cacheDir] {
      guard let e = FileManager.default.enumerator(at: d, includingPropertiesForKeys: [.fileSizeKey]) else { continue }
      for case let u as URL in e { n += (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
    }
    return n
  }

  /// 全部清掉；本機書的目錄與封面留著
  func clearAll(keep: [Book]) {
    let safe = Set(keep.filter(\.isLocal).map { Self.bookDir($0).lastPathComponent })
    for d in (try? FileManager.default.contentsOfDirectory(at: Paths.dir("books"), includingPropertiesForKeys: nil)) ?? [] where !safe.contains(d.lastPathComponent) {
      try? FileManager.default.removeItem(at: d)
    }
    for f in (try? FileManager.default.contentsOfDirectory(at: Pictures.cacheDir, includingPropertiesForKeys: nil)) ?? [] { try? FileManager.default.removeItem(at: f) }
    dropMemory()
  }
}

/// 背景下載章節，一本書同時抓 3 章
final class Downloader: @unchecked Sendable {
  static let shared = Downloader()
  struct Progress: Equatable, Sendable { var done = 0, total = 0 }
  private let state = Locked<[String: Progress]>([:])
  private let cancelled = Locked<Set<String>>([])
  var onChange: () -> Void = {}

  var progress: [String: Progress] { state.with { $0 } }
  func cancel(_ b: Book) { cancelled.with { _ = $0.insert(b.id) } }

  /// 回傳完成後要告訴使用者的話
  func run(_ b: Book, _ s: BookSource?, _ chapters: [BookChapter], from: Int = 0, count: Int? = nil) async -> (title: String, text: String)? {
    if progress[b.id] != nil { return nil }
    let end = min(count.map { from + $0 } ?? chapters.count, chapters.count)
    let have = ChapterStore.cached(b)
    let todo = (from..<max(end, from)).filter { !ChapterPatches.inserted(chapters[$0]) && !have.contains(chapters[$0].url.md5) }
    if todo.isEmpty { return ("《\(b.name)》", "選的章節都已經下載過了") }
    let failed = Locked(0), next = Locked(0)
    set(b, Progress(done: 0, total: todo.count))
    await withTaskGroup(of: Void.self) { g in
      for k in 0..<3 {
        g.addTask { [self] in
          while !cancelled.with({ $0.contains(b.id) }) {
            let n = next.with { v -> Int in
              v += 1
              return v - 1
            }
            guard n < todo.count else { return }
            do {
              if b.type == 2 { _ = try await ChapterStore.shared.manga(b, s, chapters, todo[n], on: ScriptWorker.search[k]) } else {
                _ = try await ChapterStore.shared.content(b, s, chapters, todo[n], on: ScriptWorker.search[k])
              }
            } catch { failed.with { $0 += 1 } }
            state.with { $0[b.id]?.done += 1 }
            onChange()
          }
        }
      }
    }
    let p = progress[b.id] ?? Progress(), bad = failed.with { $0 }
    let stop = cancelled.with { $0.remove(b.id) != nil }
    set(b, nil)
    if stop { return ("《\(b.name)》已停止下載", "完成 \(p.done - bad) 章") }
    return ("《\(b.name)》下載完成", bad == 0 ? "共 \(todo.count) 章" : "成功 \(p.done - bad) 章，失敗 \(bad) 章（可以再下載一次補上）")
  }
  private func set(_ b: Book, _ p: Progress?) {
    state.with { $0[b.id] = p }
    onChange()
  }
}

/// 把已下載的章節匯出成 TXT／EPUB（不上網）
enum BookExport {
  struct Item: Sendable { var title: String, paras: [String] }

  static func collect(_ b: Book, _ chapters: [BookChapter]) async -> (items: [Item], missing: Int) {
    var out: [Item] = []
    var missing = 0
    let epub = LocalBook.isEPUB(b) ? try? await ChapterStore.shared.epub(b) : nil
    for c in chapters {
      let blocks: [Block]?
      if let t = ChapterPatches.content(b, c) { blocks = ChapterStore.blocks(HTMLText.lines(t)) } else if let epub { blocks = epub.content(c.url).0 } else {
        blocks = (try? String(contentsOf: ChapterStore.bookDir(b).appendingPathComponent(c.url.md5 + ".txt"), encoding: .utf8)).map { ChapterStore.blocks($0) }
      }
      guard let blocks else {
        missing += 1
        continue
      }
      out.append(Item(title: c.title, paras: blocks.compactMap { if case .text(let t) = $0 { return t } else { return nil } }))
    }
    return (out, missing)
  }

  static func txt(_ b: Book, _ l: [Item]) -> Data {
    var s = b.name + "\n" + (b.author.isEmpty ? "" : "作者：\(b.author)") + "\n\n"
    for i in l { s += i.title + "\n\n" + i.paras.map { "　　\($0)\n" }.joined() + "\n" }
    return Data(s.utf8)
  }

  private static func esc(_ s: String) -> String {
    s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
  }

  static func epub(_ b: Book, _ l: [Item]) throws -> Data {
    let z = try Archive(data: Data(), accessMode: .create)
    func add(_ n: String, _ s: String, store: Bool = false) throws {
      let d = Data(s.utf8)
      try z.addEntry(with: n, type: .file, uncompressedSize: Int64(d.count), compressionMethod: store ? .none : .deflate) { p, c in d.subdata(in: Int(p)..<(Int(p) + c)) }
    }
    let id = "urn:yueduo:\(b.bookUrl.md5)", title = esc(b.name), n = l.indices.map { $0 + 1 }
    let xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
    // mimetype 必須是第一個檔案而且不壓縮
    try add("mimetype", "application/epub+zip", store: true)
    try add("META-INF/container.xml", xml + "<container version=\"1.0\" xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\"><rootfiles><rootfile full-path=\"OEBPS/content.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles></container>")
    try add("OEBPS/style.css", "body{line-height:1.8;margin:0 4%;}h2{text-align:center;margin:1.5em 0 1em;}p{text-indent:2em;margin:0 0 .6em;}")
    for (i, c) in l.enumerated() {
      try add("OEBPS/c\(i + 1).xhtml", xml + "<!DOCTYPE html>\n<html xmlns=\"http://www.w3.org/1999/xhtml\" lang=\"zh\"><head><meta charset=\"UTF-8\"/><title>\(esc(c.title))</title><link rel=\"stylesheet\" href=\"style.css\"/></head><body><h2>\(esc(c.title))</h2>\(c.paras.map { "<p>\(esc($0))</p>" }.joined())</body></html>")
    }
    try add("OEBPS/nav.xhtml", xml + "<!DOCTYPE html>\n<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\" lang=\"zh\"><head><meta charset=\"UTF-8\"/><title>目錄</title></head><body><nav epub:type=\"toc\" id=\"toc\"><h1>目錄</h1><ol>\(n.map { "<li><a href=\"c\($0).xhtml\">\(esc(l[$0 - 1].title))</a></li>" }.joined())</ol></nav></body></html>")
    try add("OEBPS/toc.ncx", xml + "<ncx xmlns=\"http://www.daisy.org/z3986/2005/ncx/\" version=\"2005-1\"><head><meta name=\"dtb:uid\" content=\"\(id)\"/></head><docTitle><text>\(title)</text></docTitle><navMap>\(n.map { "<navPoint id=\"n\($0)\" playOrder=\"\($0)\"><navLabel><text>\(esc(l[$0 - 1].title))</text></navLabel><content src=\"c\($0).xhtml\"/></navPoint>" }.joined())</navMap></ncx>")
    let f = ISO8601DateFormatter()
    try add("OEBPS/content.opf", xml + "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"bookid\" xml:lang=\"zh\"><metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\"><dc:identifier id=\"bookid\">\(id)</dc:identifier><dc:title>\(title)</dc:title><dc:creator>\(esc(b.author))</dc:creator><dc:language>zh</dc:language><meta property=\"dcterms:modified\">\(f.string(from: Date()))</meta></metadata><manifest><item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/><item id=\"ncx\" href=\"toc.ncx\" media-type=\"application/x-dtbncx+xml\"/><item id=\"css\" href=\"style.css\" media-type=\"text/css\"/>\(n.map { "<item id=\"c\($0)\" href=\"c\($0).xhtml\" media-type=\"application/xhtml+xml\"/>" }.joined())</manifest><spine toc=\"ncx\">\(n.map { "<itemref idref=\"c\($0)\"/>" }.joined())</spine></package>")
    guard let d = z.data else { throw AppError("匯出失敗") }
    return d
  }

  static func fileName(_ b: Book, _ ext: String) -> String {
    let n = b.name.removing("[\\\\/:*?\"<>|]").trimmed
    return (n.isEmpty ? "book" : n) + "." + ext
  }
}

/// 換源：比對書名作者、對應章節
enum ChangeSource {
  private static func norm(_ s: String) -> String { ChineseConvert.shared.convert(s, "t2s").removing("[\\s\\p{P}\\p{S}]").lowercased() }

  /// 2 完全同名、1 書名前綴一致（漫畫常帶後綴）、0 不符
  static func score(_ t: Book, _ c: Book) -> Int {
    let a = norm(t.name), b = norm(c.name)
    if a.isEmpty || b.isEmpty { return 0 }
    let x = norm(t.author), y = norm(c.author)
    let ok = x.isEmpty || y.isEmpty || x.contains(y) || y.contains(x)
    if a == b { return t.type == 2 || ok ? 2 : 0 }
    if t.type == 2, a.count >= 2, b.count >= 2, b.hasPrefix(a) || a.hasPrefix(b) { return ok ? 1 : 0 }
    return 0
  }

  static func match(_ title: String, _ index: Int, _ toc: [BookChapter]) -> Int {
    func n(_ s: String) -> String { s.removing("[\\s\\p{P}]").lowercased() }
    let t = n(title)
    if !t.isEmpty {
      if let i = toc.firstIndex(where: { n($0.title) == t }) { return i }
      if let k = title.groups("第?[\\d零一二三四五六七八九十百千萬两]+[章节節回話话]")?[0], let i = toc.firstIndex(where: { $0.title.contains(k) }) { return i }
      if let d = title.groups("\\d+")?[0], let i = toc.firstIndex(where: { $0.title.groups("\\d+")?[0] == d }) { return i }
    }
    return min(max(index, 0), toc.count - 1)
  }

  /// 帶著進度、資料夾和自訂欄位換到新來源
  static func move(_ old: Book, to p: Book, _ s: BookSource?) async throws -> (Book, [BookChapter]) {
    var b = p
    b.group = old.group
    b.lastReadTime = old.lastReadTime
    b.customFields = old.customFields
    func keep(_ k: String, _ f: WritableKeyPath<Book, String>) { if old.customFields.contains(k) || b[keyPath: f].isEmpty { b[keyPath: f] = old[keyPath: f] } }
    for (k, f) in [("name", \Book.name), ("author", \.author), ("kind", \.kind), ("intro", \.intro), ("coverUrl", \.coverUrl)] as [(String, WritableKeyPath<Book, String>)] { keep(k, f) }
    if old.customFields.contains("type") { b.type = old.type }
    if let c = Backup.customCover(old), let d = Backup.customCover(b), c != d {
      try? FileManager.default.createDirectory(at: d.deletingLastPathComponent(), withIntermediateDirectories: true)
      try? FileManager.default.copyItem(at: c, to: d)
    }
    ChapterPatches.move(old, b)
    let (n, raw) = try await BookLoader.update(b, s, on: .reader)
    let toc = ChapterPatches.toc(n, raw)
    if toc.isEmpty { throw AppError("新書源的目錄是空的") }
    b = n
    let i = match(old.durChapterTitle, old.durChapterIndex, toc)
    b.durChapterPos = i == old.durChapterIndex ? old.durChapterPos : 0
    b.durChapterIndex = i
    b.durChapterTitle = old.durChapterTitle.isEmpty ? "" : toc[i].title
    b.totalChapters = toc.count
    b.lastChapter = toc.last?.title ?? ""
    ChapterStore.saveToc(b, toc)
    return (b, toc)
  }
}
