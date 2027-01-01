import CoreGraphics
import Foundation
import ImageIO

/// 一張圖：網址、要帶的標頭，以及要不要交給書源重組。
/// 存檔時一行一張：`網址\t{標頭}\tP:{重組參數}`，與 Flutter 版相同。
struct ImageRef: Hashable, Sendable {
  var url: String
  var headers: [String: String] = [:]
  /// nil 不用重組；"null" 沒有參數
  var process: String?

  init(url: String, headers: [String: String] = [:], process: String? = nil) {
    self.url = url
    self.headers = headers
    self.process = process
  }

  init?(line: String) {
    let p = line.trimmed.components(separatedBy: "\t")
    guard ["http", "bookfile:", "epubfile:", "pdfpage:", "file:"].contains(where: p[0].hasPrefix) else { return nil }
    url = p[0]
    if p.count > 1 { headers = (JSON.parse(p[1]) as? [String: Any])?.mapValues { JSON.text($0) } ?? [:] }
    if p.count > 2, p[2].hasPrefix("P:") { process = p[2].dropPrefix(2) }
  }

  var line: String {
    if let process { return "\(url)\t\(JSON.string(headers))\tP:\(process)" }
    return headers.isEmpty ? url : "\(url)\t\(JSON.string(headers))"
  }
}

/// 解碼好、可以直接貼上去的圖；太長的條漫切成幾段（GPU 貼圖有長度上限）
final class Picture: @unchecked Sendable {
  let slices: [CGImage]
  let width: Int, height: Int
  var cost: Int { width * height * 4 }
  var aspect: CGFloat { CGFloat(height) / CGFloat(max(width, 1)) }
  init(_ s: [CGImage]) {
    slices = s
    width = s.first?.width ?? 1
    height = s.reduce(0) { $0 + $1.height }
  }
}

/// 漫畫圖片：硬碟 → 網路 → 書源重組。同一張同時只抓一次。
actor Pictures {
  static let shared = Pictures()
  private var running: [String: Task<Data, Error>] = [:]

  static var cacheDir: URL = {
    let u = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("manga")
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
  }()

  func data(_ r: ImageRef, _ book: Book) async throws -> Data {
    if r.url.hasPrefix("bookfile:") { return try Data(contentsOf: ChapterStore.bookDir(book).appendingPathComponent(r.url.dropPrefix(9))) }
    if r.url.hasPrefix("epubfile:") {
      guard let d = try await ChapterStore.shared.epub(book).data(r.url.dropPrefix(9)) else { throw AppError("書裡找不到這張圖") }
      return d
    }
    if r.url.hasPrefix("pdfpage:") {
      let u = LocalBook.pdfURL(book), n = Int(r.url.dropPrefix(8)) ?? 0
      return try await Task.detached(priority: .userInitiated) {
        guard let d = PDFPages.render(u, n, 1600) else { throw AppError("PDF 第 \(n + 1) 頁畫不出來") }
        return d
      }.value
    }
    let key = "\(r.url)|\(r.process ?? "")".md5
    if let t = running[key] { return try await t.value }
    let t = Task.detached(priority: .userInitiated) { () throws -> Data in
      let f = Self.cacheDir.appendingPathComponent(key)
      if let d = try? Data(contentsOf: f) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: f.path)
        return d
      }
      let t0 = Date()
      let url = r.url
      let tell: @Sendable (Double) -> Void = { PictureProgress.set(url, $0) }
      defer { PictureProgress.set(url, nil) }
      let d = try await HTTP.$progress.withValue(tell) { try await Self.fetch(r, book) }
      Perf.add("漫畫圖片下載", t0)
      try? d.write(to: f, options: .atomic)
      return d
    }
    running[key] = t
    defer { running[key] = nil }
    return try await t.value
  }

  private static func fetch(_ r: ImageRef, _ book: Book) async throws -> Data {
    var h = ["User-Agent": VerifiedHosts.ua(r.url) ?? HTTP.userAgent]
    for (k, v) in r.headers {
      for old in h.keys where old.lowercased() == k.lowercased() { h[old] = nil }
      h[k] = v
    }
    let u = URLText.encodeFull(r.url)
    var got = try? await HTTP.data(u, headers: h, timeout: 30)
    if got == nil || got!.1 >= 500 { got = try await HTTP.data(u, headers: h, timeout: 30) }
    let (d, c, hs, _) = got!
    if c >= 400 { throw AppError("圖片下載失敗（HTTP \(c)）") }
    guard let p = r.process, let s = Aidoku.source(book.origin) else {
      if size(d) == nil { throw AppError("網站回傳的不是圖片") }
      return d
    }
    let img = try await Aidoku.runtime(s.id).process(d, code: c, headers: hs, url: r.url, request: h, context: (JSON.parse(p) as? [String: Any])?.mapValues { JSON.text($0) })
    guard let out = AidokuRuntime.encode(img, "public.jpeg") else { throw AppError("圖片處理失敗") }
    return out
  }

  static func size(_ d: Data) -> CGSize? {
    guard let s = CGImageSourceCreateWithData(d as CFData, nil), let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any],
      let w = p[kCGImagePropertyPixelWidth] as? CGFloat, let h = p[kCGImagePropertyPixelHeight] as? CGFloat, w > 0, h > 0
    else { return nil }
    return CGSize(width: w, height: h)
  }

  /// 縮到夠清楚的寬度再解碼
  static func decode(_ d: Data, maxWidth: CGFloat) -> Picture? {
    guard let z = size(d), let s = CGImageSourceCreateWithData(d as CFData, nil) else { return nil }
    let k = min(1, maxWidth / z.width)
    let o: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceThumbnailMaxPixelSize: (max(z.width, z.height) * k).rounded(.up),
    ]
    guard let i = CGImageSourceCreateThumbnailAtIndex(s, 0, o as CFDictionary) else { return nil }
    if i.height <= 4096 { return Picture([i]) }
    var out: [CGImage] = []
    var y = 0
    while y < i.height {
      let h = min(2048, i.height - y)
      guard let part = i.cropping(to: CGRect(x: 0, y: y, width: i.width, height: h)),
        let c = CGContext(
          data: nil, width: i.width, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
      else { return Picture([i]) }
      c.draw(part, in: CGRect(x: 0, y: 0, width: i.width, height: h))
      if let m = c.makeImage() { out.append(m) }
      y += h
    }
    return Picture(out)
  }

  /// 超過上限就從最久沒看的刪起
  static func trim() {
    trim(cacheDir, 800 << 20)
    trim(Paths.dir("covers"), 200 << 20)
  }
  private static func trim(_ cacheDir: URL, _ limit: Int) {
    let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
    let l = ((try? FileManager.default.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: Array(keys))) ?? []).compactMap { u -> (URL, Int, Date)? in
      guard let v = try? u.resourceValues(forKeys: keys) else { return nil }
      return (u, v.fileSize ?? 0, v.contentModificationDate ?? .distantPast)
    }.sorted { $0.2 > $1.2 }
    var sum = 0
    for (u, n, _) in l {
      sum += n
      if sum > limit { try? FileManager.default.removeItem(at: u) }
    }
  }
}

/// 漫畫每張圖下載到幾成；畫面自己來看，不用一直通知
enum PictureProgress {
  private static let all = Locked<[String: Double]>([:])
  static func set(_ u: String, _ v: Double?) { all.with { $0[u] = v } }
  static func get(_ u: String) -> Double? { all.with { $0[u] } }
}
