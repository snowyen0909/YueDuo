import Foundation
import ZIPFoundation

/// 使用者自己放進來的檔案：本機書、字體、複刻聲音、開屏圖片。備份時放在 zip 的 files/ 底下。
/// 可能很大，一律邊讀邊寫。離線模型可以重新下載，不備份；2.0.1 測試版備份過的仍能還原。
enum UserFiles {
  struct Item: Sendable { var path: String, file: URL, bytes: Int }
  static let prefix = "files/"

  static var mangaModels: URL {
    let u = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("manga_models")
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
  }
  /// zip 裡的資料夾 → 這支手機上的位置。只認得這幾個，其他路徑不寫入
  private static func root(_ n: String) -> URL? {
    switch n {
    case "books", "epub", "fonts", "cloned_refs", "splash", "reader_bg", "bubble": return Paths.dir(n)
    case "cloned_voices": return LocalClone.root
    case "tts_voices": return OfflineVoice.root
    case "manga_models": return mangaModels
    default: return nil
    }
  }
  static func place(_ path: String) -> URL? {
    guard path.hasPrefix(prefix) else { return nil }
    let p = path.dropPrefix(prefix.count).components(separatedBy: "/")
    guard p.count > 1, !p.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." || $0.contains("\\") }), let r = root(p[0]) else { return nil }
    return p.dropFirst().reduce(r) { $0.appendingPathComponent($1) }
  }

  private static func scan(_ area: String, _ sub: String = "") -> [Item] {
    guard let r = root(area) else { return [] }
    let d = sub.isEmpty ? r : r.appendingPathComponent(sub), fm = FileManager.default
    guard let e = fm.enumerator(atPath: d.path) else { return [] }
    var out: [Item] = []
    for case let n as String in e {
      guard e.fileAttributes?[.type] as? FileAttributeType == .typeRegular, !n.hasSuffix(".part"), !n.hasSuffix(".tmp") else { continue }
      out.append(Item(path: prefix + area + "/" + (sub.isEmpty ? "" : sub + "/") + n, file: d.appendingPathComponent(n), bytes: (e.fileAttributes?[.size] as? NSNumber)?.intValue ?? 0))
    }
    return out
  }
  /// 匯入的書、字體、聲音、開屏圖片
  static func imported(_ books: [Book]) -> [Item] {
    var out = scan("fonts") + scan("cloned_refs") + scan("cloned_voices") + scan("splash") + scan("reader_bg") + scan("bubble")
    for b in books where b.isLocal {
      out += scan("books", ChapterStore.bookDir(b).lastPathComponent)
      let u = ChapterStore.epubURL(b)
      if LocalBook.isEPUB(b), let n = (try? FileManager.default.attributesOfItem(atPath: u.path))?[.size] as? NSNumber {
        out.append(Item(path: prefix + "epub/" + u.lastPathComponent, file: u, bytes: n.intValue))
      }
    }
    return out
  }
  static func size(_ l: [Item]) -> Int { l.reduce(0) { $0 + $1.bytes } }

  static func needSpace(_ n: Int) throws {
    let v = try? Paths.root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
    if let v, v > 0, Int64(n) + 50_000_000 > v {
      let f = ByteCountFormatter()
      throw AppError("空間不足：需要 \(f.string(fromByteCount: Int64(n)))，剩下 \(f.string(fromByteCount: v))")
    }
  }

  /// 已經壓縮過或壓不小的就原樣存，快很多
  private static func method(_ n: String) -> CompressionMethod {
    ["epub", "pdf", "gguf", "onnx", "bin", "zip", "jpg", "jpeg", "png", "webp", "gif", "mp3", "m4a"].contains((n as NSString).pathExtension.lowercased()) ? .none : .deflate
  }

  static func add(_ l: [Item], to z: Archive, _ tell: (Int) -> Void) throws {
    for i in l {
      let h = try FileHandle(forReadingFrom: i.file)
      defer { try? h.close() }
      try z.addEntry(with: i.path, type: .file, uncompressedSize: Int64(i.bytes), compressionMethod: method(i.path), bufferSize: 1 << 20) { p, s in
        try autoreleasepool {
          try h.seek(toOffset: UInt64(p))
          let d = try h.read(upToCount: s) ?? Data()
          guard d.count == s else { throw AppError("備份途中檔案變了：\(i.file.lastPathComponent)") }
          tell(s)
          return d
        }
      }
    }
  }

  /// 已經有的檔案不動；寫完才改成正式檔名，中斷不會留下半個檔案。回傳補回幾個檔案
  static func install(_ u: URL, _ tell: @escaping (Double) -> Void) throws -> Int {
    let fm = FileManager.default, z = try Archive(url: u, accessMode: .read)
    var todo: [(Entry, URL)] = []
    for e in z where e.type == .file {
      if let to = place(e.path), !fm.fileExists(atPath: to.path) { todo.append((e, to)) }
    }
    let total = todo.reduce(0) { $0 + Int($1.0.uncompressedSize) }
    try needSpace(total)
    var got = 0
    for (e, to) in todo {
      try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
      let part = to.appendingPathExtension("part")
      fm.createFile(atPath: part.path, contents: nil)
      do {
        let h = try FileHandle(forWritingTo: part)
        defer { try? h.close() }
        _ = try z.extract(e, bufferSize: 1 << 20) { d in
          try autoreleasepool { try h.write(contentsOf: d) }
          got += d.count
          if total > 0 { tell(Double(got) / Double(total)) }
        }
        try fm.moveItem(at: part, to: to)
      } catch {
        try? fm.removeItem(at: part)
        throw error
      }
    }
    return todo.count
  }
}
