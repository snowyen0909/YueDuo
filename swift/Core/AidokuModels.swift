import Foundation

/// postcard（Rust serde 的精簡二進位格式）
struct PostcardWriter {
  private(set) var data = Data()

  mutating func u8(_ v: UInt8) { data.append(v) }
  mutating func bool(_ v: Bool) { data.append(v ? 1 : 0) }
  mutating func varint(_ x: UInt64) {
    var v = x
    while v >= 0x80 {
      data.append(UInt8(v & 0x7F) | 0x80)
      v >>= 7
    }
    data.append(UInt8(v))
  }
  mutating func int(_ v: Int) { varint(UInt64(v)) }
  mutating func i32(_ v: Int) {
    let x = Int32(truncatingIfNeeded: v)
    varint(UInt64(UInt32(bitPattern: (x << 1) ^ (x >> 31))))
  }
  mutating func i64(_ v: Int) {
    let x = Int64(v)
    varint(UInt64(bitPattern: (x << 1) ^ (x >> 63)))
  }
  mutating func f32(_ v: Double) { withUnsafeBytes(of: Float(v).bitPattern.littleEndian) { data.append(contentsOf: $0) } }
  mutating func string(_ s: String) {
    int(s.utf8.count)
    data.append(contentsOf: s.utf8)
  }
  mutating func option<T>(_ v: T?, _ f: (inout PostcardWriter, T) -> Void) {
    guard let v else { return u8(0) }
    u8(1)
    f(&self, v)
  }
  mutating func list<T>(_ l: [T], _ f: (inout PostcardWriter, T) -> Void) {
    int(l.count)
    for x in l { f(&self, x) }
  }
  mutating func strings(_ l: [String]) { list(l) { $0.string($1) } }
  mutating func map(_ m: [String: String]) {
    int(m.count)
    for (k, v) in m {
      string(k)
      string(v)
    }
  }
}

struct PostcardReader {
  private let b: [UInt8]
  private var p = 0
  init(_ d: Data) { b = [UInt8](d) }

  mutating func u8() throws -> UInt8 {
    guard p < b.count else { throw AppError("書源資料不完整") }
    p += 1
    return b[p - 1]
  }
  mutating func bool() throws -> Bool { try u8() != 0 }
  mutating func varint() throws -> UInt64 {
    var r: UInt64 = 0, shift: UInt64 = 0
    while true {
      let x = try u8()
      if shift < 64 { r |= UInt64(x & 0x7F) << shift }
      if x < 0x80 { return r }
      shift += 7
    }
  }
  mutating func int() throws -> Int { Int(truncatingIfNeeded: try varint()) }
  mutating func i32() throws -> Int {
    let v = UInt32(truncatingIfNeeded: try varint())
    return Int(Int32(bitPattern: v >> 1) ^ -Int32(v & 1))
  }
  mutating func i64() throws -> Int {
    let v = try varint()
    return Int(Int64(bitPattern: v >> 1) ^ -Int64(v & 1))
  }
  mutating func f32() throws -> Double {
    var v: UInt32 = 0
    for i in 0..<4 { v |= UInt32(try u8()) << (8 * UInt32(i)) }
    return Double(Float(bitPattern: v))
  }
  mutating func string() throws -> String {
    let n = try int()
    guard n >= 0, p + n <= b.count else { throw AppError("書源資料的字串長度不對") }
    defer { p += n }
    return String(decoding: b[p..<(p + n)], as: UTF8.self)
  }
  mutating func option<T>(_ f: (inout PostcardReader) throws -> T) throws -> T? { try u8() == 0 ? nil : try f(&self) }
  mutating func list<T>(_ f: (inout PostcardReader) throws -> T) throws -> [T] {
    let n = try int()
    guard n >= 0, n <= b.count - p + 1 else { throw AppError("書源資料的清單長度不對") }
    var out: [T] = []
    for _ in 0..<n { out.append(try f(&self)) }
    return out
  }
  mutating func strings() throws -> [String] { try list { try $0.string() } }
  mutating func map() throws -> [String: String] {
    var m: [String: String] = [:]
    for _ in 0..<(try int()) {
      let k = try string()
      m[k] = try string()
    }
    return m
  }
}

// 欄位順序必須與 aidoku-rs 的 struct 相同

struct AManga: Hashable, Sendable {
  var key = "", title = ""
  var cover: String?
  var artists: [String]?, authors: [String]?
  var description: String?, url: String?
  var tags: [String]?
  /// 0 未知 1 連載 2 完結 3 取消 4 休刊
  var status = 0
  var contentRating = 0
  /// 0 未知 1 左到右 2 右到左 3 直式 4 條漫
  var viewer = 0
  var updateStrategy = 0
  var nextUpdate: Int?
  var chapters: [AChapter]?

  init(key: String, title: String = "") {
    self.key = key
    self.title = title
  }

  func write(_ w: inout PostcardWriter) {
    w.string(key)
    w.string(title)
    w.option(cover) { $0.string($1) }
    w.option(artists) { $0.strings($1) }
    w.option(authors) { $0.strings($1) }
    w.option(description) { $0.string($1) }
    w.option(url) { $0.string($1) }
    w.option(tags) { $0.strings($1) }
    w.int(status)
    w.int(contentRating)
    w.int(viewer)
    w.int(updateStrategy)
    w.option(nextUpdate) { $0.i64($1) }
    w.option(chapters) { $0.list($1) { $1.write(&$0) } }
  }

  init(_ r: inout PostcardReader) throws {
    key = try r.string()
    title = try r.string()
    cover = try r.option { try $0.string() }
    artists = try r.option { try $0.strings() }
    authors = try r.option { try $0.strings() }
    description = try r.option { try $0.string() }
    url = try r.option { try $0.string() }
    tags = try r.option { try $0.strings() }
    status = try r.int()
    contentRating = try r.int()
    viewer = try r.int()
    updateStrategy = try r.int()
    nextUpdate = try r.option { try $0.i64() }
    chapters = try r.option { try $0.list { try AChapter(&$0) } }
  }

  /// 與 Flutter 版相同，存在書的 tocUrl 裡
  var json: [String: Any] {
    var d: [String: Any] = ["key": key, "title": title, "status": status, "contentRating": contentRating, "viewer": viewer]
    d["cover"] = cover
    d["artists"] = artists
    d["authors"] = authors
    d["description"] = description
    d["url"] = url
    d["tags"] = tags
    return d
  }
  init(json j: [String: Any]) {
    func l(_ k: String) -> [String]? { (j[k] as? [Any])?.map { JSON.text($0) } }
    func n(_ k: String) -> Int { (j[k] as? NSNumber)?.intValue ?? 0 }
    key = JSON.text(j["key"])
    title = JSON.text(j["title"])
    cover = j["cover"] as? String
    artists = l("artists")
    authors = l("authors")
    description = j["description"] as? String
    url = j["url"] as? String
    tags = l("tags")
    status = n("status")
    contentRating = n("contentRating")
    viewer = n("viewer")
  }
}

struct AChapter: Hashable, Sendable {
  var key = ""
  var title: String?
  var number: Double?, volume: Double?
  var date: Int?
  var scanlators: [String]?
  var url: String?, language: String?, thumbnail: String?
  var locked = false

  init(key: String, title: String?) {
    self.key = key
    self.title = title
  }

  func write(_ w: inout PostcardWriter) {
    w.string(key)
    w.option(title) { $0.string($1) }
    w.option(number) { $0.f32($1) }
    w.option(volume) { $0.f32($1) }
    w.option(date) { $0.i64($1) }
    w.option(scanlators) { $0.strings($1) }
    w.option(url) { $0.string($1) }
    w.option(language) { $0.string($1) }
    w.option(thumbnail) { $0.string($1) }
    w.bool(locked)
  }

  init(_ r: inout PostcardReader) throws {
    key = try r.string()
    title = try r.option { try $0.string() }
    number = try r.option { try $0.f32() }
    volume = try r.option { try $0.f32() }
    date = try r.option { try $0.i64() }
    scanlators = try r.option { try $0.strings() }
    url = try r.option { try $0.string() }
    language = try r.option { try $0.string() }
    thumbnail = try r.option { try $0.string() }
    locked = try r.bool()
  }

  var json: [String: Any] {
    var d: [String: Any] = ["key": key, "locked": locked]
    d["title"] = title
    d["chapterNumber"] = number
    d["volumeNumber"] = volume
    d["dateUploaded"] = date
    d["scanlators"] = scanlators
    d["url"] = url
    d["language"] = language
    d["thumbnail"] = thumbnail
    return d
  }
  init(json j: [String: Any]) {
    key = JSON.text(j["key"])
    title = j["title"] as? String
    number = (j["chapterNumber"] as? NSNumber)?.doubleValue
    volume = (j["volumeNumber"] as? NSNumber)?.doubleValue
    date = (j["dateUploaded"] as? NSNumber)?.intValue
    scanlators = (j["scanlators"] as? [Any])?.map { JSON.text($0) }
    url = j["url"] as? String
    language = j["language"] as? String
    thumbnail = j["thumbnail"] as? String
    locked = (j["locked"] as? Bool) ?? false
  }

  /// 「第3卷 第12話 標題」；章名裡已經有數字就不重複
  var displayTitle: String {
    func n(_ v: Double) -> String { v == v.rounded() ? "\(Int(v))" : "\(Float(v))" }
    let t = (title ?? "").trimmed
    var p: [String] = []
    if let volume, !t.contains(n(volume)) { p.append("第\(n(volume))卷") }
    if let number, !t.contains(n(number)) { p.append("第\(n(number))話") }
    if !t.isEmpty { p.append(t) }
    return p.isEmpty ? key : p.joined(separator: " ")
  }
}

struct APage {
  enum Content {
    case url(String, [String: String]?)
    case text(String)
    case image(Int)
    case zip(String, String)
  }
  var content: Content

  init(_ r: inout PostcardReader) throws {
    switch try r.int() {
    case 0:
      let u = try r.string()
      content = .url(u, try r.option { try $0.map() })
    case 1: content = .text(try r.string())
    case 2: content = .image(try r.i32())
    case 3:
      let u = try r.string()
      content = .zip(u, try r.string())
    case let k: throw AppError("不認得的頁面類型 \(k)")
    }
    _ = try r.option { try $0.string() }  // 縮圖
    _ = try r.bool()
    _ = try r.option { try $0.string() }  // 說明
  }
}

struct AListing: Hashable, Identifiable, Sendable {
  var id: String, name: String, kind = 0
  init(id: String, name: String, kind: Int = 0) {
    self.id = id
    self.name = name
    self.kind = kind
  }
  func write(_ w: inout PostcardWriter) {
    w.string(id)
    w.string(name)
    w.int(kind)
  }
  init(_ r: inout PostcardReader) throws {
    id = try r.string()
    name = try r.string()
    kind = try r.int()
  }
}

enum AFilter: Hashable, Sendable {
  case text(String, String)
  case sort(String, Int, Bool)
  case check(String, Int)
  case select(String, String)
  case multi(String, [String], [String])
  case range(String, Double?, Double?)

  func write(_ w: inout PostcardWriter) {
    switch self {
    case .text(let i, let v):
      w.int(0)
      w.string(i)
      w.string(v)
    case .sort(let i, let n, let a):
      w.int(1)
      w.string(i)
      w.i32(n)
      w.bool(a)
    case .check(let i, let n):
      w.int(2)
      w.string(i)
      w.i32(n)
    case .select(let i, let v):
      w.int(3)
      w.string(i)
      w.string(v)
    case .multi(let i, let a, let b):
      w.int(4)
      w.string(i)
      w.strings(a)
      w.strings(b)
    case .range(let i, let a, let b):
      w.int(5)
      w.string(i)
      w.option(a) { $0.f32($1) }
      w.option(b) { $0.f32($1) }
    }
  }
  init(_ r: inout PostcardReader) throws {
    let k = try r.int(), i = try r.string()
    switch k {
    case 0: self = .text(i, try r.string())
    case 1:
      let n = try r.i32()
      self = .sort(i, n, try r.bool())
    case 2: self = .check(i, try r.i32())
    case 3: self = .select(i, try r.string())
    case 4:
      let a = try r.strings()
      self = .multi(i, a, try r.strings())
    case 5:
      let a = try r.option { try $0.f32() }
      self = .range(i, a, try r.option { try $0.f32() })
    default: throw AppError("不認得的篩選種類")
    }
  }
}

struct ALink: Hashable, Sendable {
  enum Target: Hashable, Sendable { case url(String), listing(AListing), manga(AManga) }
  var title: String, subtitle: String?, image: String?, target: Target?
  init(_ r: inout PostcardReader) throws {
    title = try r.string()
    subtitle = try r.option { try $0.string() }
    image = try r.option { try $0.string() }
    target = try r.option { r in
      switch try r.int() {
      case 0: return .url(try r.string())
      case 1: return .listing(try AListing(&r))
      case 2: return .manga(try AManga(&r))
      default: throw AppError("不認得的連結種類")
      }
    }
  }
}

/// 首頁的一個區塊
struct AHomeSection: Hashable, Sendable {
  struct FilterItem: Hashable, Sendable { var title: String, values: [AFilter]? }
  var title: String?, subtitle: String?
  /// 0 輪播圖 1 大卡片 2 橫向捲動 3 清單 4 最新章節 5 篩選標籤 6 連結
  var kind = 0
  var links: [ALink] = []
  var mangas: [AManga] = []
  var latest: [(AManga, AChapter)] = []
  var filters: [FilterItem] = []
  var listing: AListing?
  var ranking = false

  var isEmpty: Bool { links.isEmpty && mangas.isEmpty && latest.isEmpty && filters.isEmpty }
  static func == (a: Self, b: Self) -> Bool {
    a.title == b.title && a.kind == b.kind && a.links == b.links && a.mangas == b.mangas && a.filters == b.filters && a.latest.map(\.0) == b.latest.map(\.0)
  }
  func hash(into h: inout Hasher) {
    h.combine(title)
    h.combine(kind)
  }

  init(_ r: inout PostcardReader) throws {
    title = try r.option { try $0.string() }
    subtitle = try r.option { try $0.string() }
    kind = try r.int()
    switch kind {
    case 0:
      links = try r.list { try ALink(&$0) }
      _ = try r.option { try $0.f32() }
      _ = try r.option { try $0.i32() }
      _ = try r.option { try $0.i32() }
    case 1:
      mangas = try r.list { try AManga(&$0) }
      _ = try r.option { try $0.f32() }
    case 2:
      links = try r.list { try ALink(&$0) }
      listing = try r.option { try AListing(&$0) }
    case 3:
      ranking = try r.bool()
      _ = try r.option { try $0.i32() }
      links = try r.list { try ALink(&$0) }
      listing = try r.option { try AListing(&$0) }
    case 4:
      _ = try r.option { try $0.i32() }
      latest = try r.list { r in
        let m = try AManga(&r)
        return (m, try AChapter(&r))
      }
      listing = try r.option { try AListing(&$0) }
    case 5:
      filters = try r.list { r in
        let t = try r.string()
        return FilterItem(title: t, values: try r.option { try $0.list { try AFilter(&$0) } })
      }
    case 6: links = try r.list { try ALink(&$0) }
    default: throw AppError("不認得的首頁區塊")
    }
  }

  static func read(_ d: Data) throws -> [AHomeSection] {
    var r = PostcardReader(d)
    return try r.list { try AHomeSection(&$0) }
  }

  /// 書源先送版面、再一塊一塊補內容
  static func merge(_ old: [AHomeSection], _ d: Data) throws -> [AHomeSection] {
    var r = PostcardReader(d)
    switch try r.int() {
    case 0: return try r.list { try AHomeSection(&$0) }
    case 1:
      let s = try AHomeSection(&r)
      var l = old
      if let i = l.firstIndex(where: { $0.title == s.title && ($0.isEmpty || $0.kind == s.kind) }) { l[i] = s } else { l.append(s) }
      return l
    default: return old
    }
  }
}
