import Foundation
import SwiftSoup
import ZIPFoundation

/// 使用者匯入的未刪減章節：替換原章，或插入成新的一章。
/// 放在備份檔案區，清快取、重抓目錄、換源都不會不見，也跟著備份走；格式與正式版相同。
struct ChapterPatch: Identifiable, Sendable {
  var id: String, mode: String
  var targetUrl = "", targetTitle = "", afterUrl = ""
  var targetNum: Int?, afterNum: Int?, num: Int?
  var title: String, file = "", at: Int
  var replaces: Bool { mode == "replace" }

  init(id: String, mode: String, title: String, file: String) {
    (self.id, self.mode, self.title, self.file) = (id, mode, title, file)
    at = Int(Date().timeIntervalSince1970 * 1000)
  }
  init(_ m: [String: Any]) {
    func n(_ k: String) -> Int? { (m[k] as? NSNumber)?.intValue }
    id = JSON.text(m["id"])
    mode = m["mode"] as? String ?? "replace"
    targetUrl = JSON.text(m["targetUrl"])
    targetTitle = JSON.text(m["targetTitle"])
    afterUrl = JSON.text(m["insertAfterUrl"])
    targetNum = n("targetNum")
    afterNum = n("insertAfterNum")
    num = n("chapterNum")
    title = JSON.text(m["title"])
    file = JSON.text(m["sourceFile"])
    at = n("updatedAt") ?? 0
  }
  var json: [String: Any] {
    var d: [String: Any] = ["id": id, "mode": mode, "title": title, "updatedAt": at]
    for (k, v) in [("targetUrl", targetUrl), ("targetTitle", targetTitle), ("insertAfterUrl", afterUrl), ("sourceFile", file)] where !v.isEmpty { d[k] = v }
    for (k, v) in [("targetNum", targetNum), ("insertAfterNum", afterNum), ("chapterNum", num)] { if let v { d[k] = v } }
    return d
  }
}

enum ChapterPatches {
  static let prefix = "patch://"
  private static let cache = Locked<[String: [ChapterPatch]]>([:])

  static func inserted(_ c: BookChapter) -> Bool { c.url.hasPrefix(prefix) }
  private static func dir(_ hash: String) -> URL { Backup.filesDir.appendingPathComponent("chapter_patches/\(hash)") }
  static func parse(_ d: Data) -> [ChapterPatch] { ((try? JSONSerialization.jsonObject(with: d)) as? [Any] ?? []).compactMap { $0 as? [String: Any] }.map(ChapterPatch.init) }

  static func of(_ b: Book) -> [ChapterPatch] { load(b.bookUrl.md5) }
  private static func load(_ h: String) -> [ChapterPatch] {
    if let l = cache.with({ $0[h] }) { return l }
    let l = (try? Data(contentsOf: dir(h).appendingPathComponent("index.json"))).map(parse) ?? []
    cache.with { $0[h] = l }
    return l
  }
  static func reload() { cache.with { $0 = [:] } }
  private static func save(_ h: String, _ l: [ChapterPatch]) {
    cache.with { $0[h] = l }
    if l.isEmpty { return void(try? FileManager.default.removeItem(at: dir(h))) }
    try? FileManager.default.createDirectory(at: dir(h), withIntermediateDirectories: true)
    if let d = try? JSONSerialization.data(withJSONObject: l.map(\.json), options: .withoutEscapingSlashes) { try? d.write(to: dir(h).appendingPathComponent("index.json"), options: .atomic) }
  }
  private static func void(_ x: Void?) {}

  /// 還原備份時與現有的合併，同一筆取比較新的
  static func merge(_ mine: Data?, _ theirs: Data) -> Data {
    var out = mine.map(parse) ?? []
    for p in parse(theirs) { if let i = out.firstIndex(where: { $0.id == p.id }) { if p.at >= out[i].at { out[i] = p } } else { out.append(p) } }
    return (try? JSONSerialization.data(withJSONObject: out.map(\.json), options: .withoutEscapingSlashes)) ?? theirs
  }

  static func norm(_ s: String) -> String { ChineseConvert.shared.convert(s, "t2s").removing("[\\s\\p{P}\\p{S}]").lowercased() }

  static func replacement(_ b: Book, _ c: BookChapter) -> ChapterPatch? {
    if inserted(c) { return nil }
    let l = of(b).filter(\.replaces)
    if l.isEmpty { return nil }
    if let p = l.first(where: { !$0.targetUrl.isEmpty && $0.targetUrl == c.url }) { return p }
    // 換源後網址變了：用章號、再用標題對
    if let n = ChapterDoc.number(c.title), !ChapterDoc.extra(c.title), let p = l.first(where: { $0.targetNum == n }) { return p }
    let t = norm(c.title)
    return t.count < 2 ? nil : l.first { !$0.targetTitle.isEmpty && norm($0.targetTitle) == t }
  }

  static func content(_ b: Book, _ c: BookChapter) -> String? {
    let id = inserted(c) ? c.url.components(separatedBy: "/").last : replacement(b, c)?.id
    guard let id, !id.isEmpty, let t = try? String(contentsOf: dir(b.bookUrl.md5).appendingPathComponent(id + ".txt"), encoding: .utf8), !t.trimmed.isEmpty else { return nil }
    return t
  }

  /// 把插入的章節合併進目錄；重複做也不會多插
  static func toc(_ b: Book, _ raw: [BookChapter]) -> [BookChapter] {
    let h = b.bookUrl.md5, base = raw.filter { !inserted($0) }
    let ins = load(h).filter { !$0.replaces }.sorted { ($0.num ?? $0.afterNum ?? .max, $0.at) < ($1.num ?? $1.afterNum ?? .max, $1.at) }
    if ins.isEmpty { return base.count == raw.count ? raw : base.enumerated().map { BookChapter(title: $1.title, url: $1.url, index: $0) } }
    let nums = base.map { ChapterDoc.extra($0.title) ? nil : ChapterDoc.number($0.title) }
    var after: [Int: [ChapterPatch]] = [:], tail: [ChapterPatch] = []
    for p in ins {
      var at = p.afterUrl.isEmpty ? nil : base.firstIndex { $0.url == p.afterUrl }
      if at == nil, let n = p.afterNum { at = nums.firstIndex(of: n) }
      if at == nil, let n = p.afterNum ?? p.num { at = nums.indices.filter { nums[$0].map { $0 <= n } ?? false }.max { nums[$0]! < nums[$1]! } }
      if let at { after[at, default: []].append(p) } else { tail.append(p) }
    }
    var out: [BookChapter] = []
    func add(_ t: String, _ u: String) { out.append(BookChapter(title: t, url: u, index: out.count)) }
    for (i, c) in base.enumerated() {
      add(c.title, c.url)
      for p in after[i] ?? [] { add(p.title, "\(prefix)\(h)/\(p.id)") }
    }
    for p in tail { add(p.title, "\(prefix)\(h)/\(p.id)") }
    return out
  }

  private static func put(_ b: Book, _ p: ChapterPatch, _ text: String) throws {
    let h = b.bookUrl.md5
    var l = load(h)
    try FileManager.default.createDirectory(at: dir(h), withIntermediateDirectories: true)
    try text.write(to: dir(h).appendingPathComponent(p.id + ".txt"), atomically: true, encoding: .utf8)
    if let i = l.firstIndex(where: { $0.id == p.id }) { l[i] = p } else { l.append(p) }
    save(h, l)
  }
  private static func newId() -> String { "p_\(Int(Date().timeIntervalSince1970 * 1000))_\(Int.random(in: 0..<1_000_000))" }

  static func replace(_ b: Book, _ c: BookChapter, _ text: String, file: String) throws {
    var p = ChapterPatch(id: replacement(b, c)?.id ?? newId(), mode: "replace", title: c.title, file: file)
    p.targetUrl = c.url
    p.targetTitle = c.title
    p.targetNum = ChapterDoc.number(c.title)
    p.num = p.targetNum
    try put(b, p, text)
  }
  static func insert(_ b: Book, _ title: String, _ text: String, after: BookChapter?, num: Int?, file: String) throws {
    let t = title.trimmed.isEmpty ? "自訂章節" : title.trimmed
    var p = ChapterPatch(id: of(b).first { !$0.replaces && norm($0.title) == norm(t) }?.id ?? newId(), mode: "insert", title: t, file: file)
    p.afterUrl = after?.url ?? ""
    p.afterNum = after.flatMap { ChapterDoc.number($0.title) }
    p.num = num ?? ChapterDoc.number(t)
    try put(b, p, text)
  }
  static func remove(_ b: Book, _ id: String) {
    let h = b.bookUrl.md5
    try? FileManager.default.removeItem(at: dir(h).appendingPathComponent(id + ".txt"))
    save(h, load(h).filter { $0.id != id })
  }
  static func clear(_ b: Book) { save(b.bookUrl.md5, []) }

  /// 換源：帶到新書，之後改用章號與標題對
  static func move(_ a: Book, _ b: Book) {
    let x = a.bookUrl.md5, y = b.bookUrl.md5
    if x == y { return }
    let old = load(x)
    if old.isEmpty { return }
    var l = load(y)
    try? FileManager.default.createDirectory(at: dir(y), withIntermediateDirectories: true)
    for var p in old where !l.contains(where: { $0.id == p.id }) {
      guard (try? FileManager.default.copyItem(at: dir(x).appendingPathComponent(p.id + ".txt"), to: dir(y).appendingPathComponent(p.id + ".txt"))) != nil else { continue }
      p.targetUrl = ""
      p.afterUrl = ""
      l.append(p)
    }
    save(y, l)
  }

  // MARK: 配對計畫

  struct Plan: Identifiable, Sendable {
    let id = UUID()
    var doc: ChapterDoc
    var replaces: Bool
    /// 替換哪章，或插在哪章後面；nil 是目錄尾端
    var at: Int?
    var on = true, conflict = false
  }

  static func plan(_ docs: [ChapterDoc], _ toc: [BookChapter]) -> [Plan] {
    var byNum: [Int: Int] = [:]
    let nums = toc.map { ChapterDoc.number($0.title) }
    for (i, n) in nums.enumerated() { if let n, byNum[n] == nil, !ChapterDoc.extra(toc[i].title) { byNum[n] = i } }
    func anchor(_ n: Int?) -> Int? {
      if toc.isEmpty { return nil }
      guard let n else { return toc.count - 1 }
      return byNum[n] ?? nums.indices.filter { nums[$0].map { $0 <= n } ?? false }.max { nums[$0]! < nums[$1]! } ?? toc.count - 1
    }
    let names = toc.map { norm($0.title) }
    var out = docs.map { d -> Plan in
      if d.extra { return Plan(doc: d, replaces: false, at: anchor(d.num)) }
      var hit = d.num.flatMap { byNum[$0] }
      if hit == nil {
        let t = norm(d.title)
        if t.count >= 2 { hit = names.firstIndex { !$0.isEmpty && ($0 == t || $0.contains(t) || t.contains($0)) } }
      }
      return Plan(doc: d, replaces: hit != nil, at: hit ?? anchor(d.num))
    }
    out.sort { ($0.doc.num ?? .max, $0.doc.extra ? 1 : 0, $0.doc.file) < ($1.doc.num ?? .max, $1.doc.extra ? 1 : 0, $1.doc.file) }
    // 同一章有好幾個檔：優先不是 (1) 副本、不是合章、字數多的
    for (_, g) in Dictionary(grouping: out.indices.filter { out[$0].replaces }, by: { out[$0].at }) where g.count > 1 {
      func key(_ i: Int) -> (Int, Int, Int) { (out[i].doc.file.matches("\\(\\d+\\)") ? 1 : 0, out[i].doc.end == nil ? 0 : 1, -out[i].doc.text.count) }
      let best = g.min { key($0) < key($1) }
      for i in g {
        out[i].conflict = true
        out[i].on = i == best
      }
    }
    return out
  }

  /// 回傳 (替換, 插入) 章數
  static func apply(_ b: Book, _ plan: [Plan], _ toc: [BookChapter]) throws -> (Int, Int) {
    var r = 0, n = 0
    for p in plan where p.on && !p.doc.text.trimmed.isEmpty {
      let c = p.at.flatMap { toc.indices.contains($0) ? toc[$0] : nil }
      if p.replaces, let c {
        try replace(b, c, p.doc.text, file: p.doc.file)
        r += 1
      } else {
        try insert(b, p.doc.title, p.doc.text, after: c, num: p.doc.num, file: p.doc.file)
        n += 1
      }
    }
    return (r, n)
  }
}

/// 從 doc／docx／txt／md／rtf／zip 讀出來的一章
struct ChapterDoc: Sendable {
  var file: String, title: String, text: String
  var num: Int?
  /// 合章（第 214–216 章）的最後一章
  var end: Int?
  var extra = false

  // MARK: 章號

  private static let digit = "0-9零〇○一二两兩三四五六七八九十百千万萬"
  static func integer(_ raw: String) -> Int? {
    let s = raw.trimmed
    if s.isEmpty { return nil }
    if let n = Int(s) { return n }
    let map: [Character: Int] = ["零": 0, "〇": 0, "○": 0, "一": 1, "二": 2, "两": 2, "兩": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
    var total = 0, section = 0, n = 0
    for c in s {
      if let d = map[c] ?? c.wholeNumberValue.flatMap({ $0 < 10 ? $0 : nil }) {
        n = d
        continue
      }
      switch c {
      case "十", "百", "千":
        section += (n == 0 ? 1 : n) * (c == "十" ? 10 : c == "百" ? 100 : 1000)
        n = 0
      case "万", "萬":
        total += (section + n) * 10000
        section = 0
        n = 0
      default: return nil
      }
    }
    return total + section + n
  }
  static func range(_ t: String) -> (Int, Int)? {
    guard let g = t.groups("第\\s*([\(digit)]+)\\s*章?\\s*(?:[-~～至到]+)\\s*第?\\s*([\(digit)]+)\\s*[章节節回話话集]"), let a = integer(g[1] ?? ""), let b = integer(g[2] ?? "") else { return nil }
    return (a, b)
  }
  static func number(_ t: String) -> Int? {
    range(t)?.0 ?? t.groups("第\\s*([\(digit)]+)\\s*[章节節回話话集]").flatMap { integer($0[1] ?? "") } ?? t.groups("^\\s*(\\d{1,5})(?:[\\s._\\-、：:]+|$)").flatMap { Int($0[1] ?? "") }
  }
  static func extra(_ t: String) -> Bool { t.matches("番外|後記|后记|特別篇|特别篇|彩蛋|外傳|外传|if線|if线", .caseInsensitive) }

  // MARK: 讀檔

  static func read(_ file: String, _ d: Data, outer: String? = nil, depth: Int = 0) -> [ChapterDoc] {
    let lower = file.lowercased(), zip = d.starts(with: [0x50, 0x4B, 3, 4])
    if zip, !lower.hasSuffix(".docx"), depth < 4, let a = try? Archive(data: d, accessMode: .read), a["word/document.xml"] == nil { return unzip(file, a, depth) }
    let t = tidy(plain(d))
    if t.isEmpty { return [] }
    func clean(_ s: String) -> String { (s.components(separatedBy: "/").last ?? s).removing("(?i)\\.(docx?|txt|md|rtf|zip)$").removing("\\s*\\(\\d+\\)\\s*$").trimmed }
    let base = clean(file), hint = outer.map(clean) ?? ""
    // 壓縮包裡的檔名沒有章號時，用外層檔名
    let title = number(base) != nil || hint.isEmpty ? base : hint
    let r = range(title), name = file.components(separatedBy: "/").last ?? file
    if let l = merged(t, name, expect: r != nil) { return l }
    let first = t.components(separatedBy: "\n").first { !$0.trimmed.isEmpty } ?? ""
    return [
      ChapterDoc(
        file: outer.map { "\($0) / \(name)" } ?? name, title: title.isEmpty ? base : title, text: t, num: number(title) ?? number(first), end: r.flatMap { $0.1 > $0.0 ? $0.1 : nil },
        extra: extra(title) || extra(hint))
    ]
  }

  private static func unzip(_ name: String, _ a: Archive, _ depth: Int) -> [ChapterDoc] {
    let l = a.compactMap { e -> (Entry, String)? in
      if e.type != .file { return nil }
      // Windows 打包的檔名多半是 GBK，沒有標記時會變亂碼
      let raw = e.path, odd = raw.unicodeScalars.contains { (0x80..<0x2600).contains($0.value) } && !raw.unicodeScalars.contains { (0x4E00..<0xA000).contains($0.value) }
      let n = odd ? e.path(using: Charset.gb18030) : raw, last = n.components(separatedBy: "/").last ?? n
      if n.hasPrefix("__MACOSX/") || last.hasPrefix("._") || !n.lowercased().matches("\\.(docx?|txt|md|rtf|zip)$") { return nil }
      return (e, n)
    }
    return l.flatMap { e, n -> [ChapterDoc] in
      var d = Data()
      guard (try? a.extract(e, consumer: { d.append($0) })) != nil, !d.isEmpty else { return [] }
      return read(n, d, outer: l.count == 1 ? name : nil, depth: depth + 1)
    }
  }

  /// 一個檔裡有好幾章：依標題行拆開
  private static func merged(_ t: String, _ file: String, expect: Bool) -> [ChapterDoc]? {
    let lines = t.components(separatedBy: "\n")
    var at: [(Int, String, Int)] = []
    for (i, x) in lines.enumerated() {
      let l = x.trimmed
      if !l.isEmpty, l.count <= 52, l.matches("^第\\s*[\(digit)]+\\s*[章节節回話话集]"), let n = number(l) { at.append((i, l, n)) }
    }
    if at.count < 2 || (!expect && at.count == 2 && at[0].2 == at[1].2) { return nil }
    let out = at.indices.compactMap { k -> ChapterDoc? in
      let b = lines[(at[k].0 + 1)..<(k + 1 < at.count ? at[k + 1].0 : lines.count)].joined(separator: "\n").trimmed
      return b.count < 20 ? nil : ChapterDoc(file: file + "（自動拆章）", title: at[k].1, text: tidy(b), num: at[k].2, extra: extra(at[k].1))
    }
    return out.count >= 2 ? out : nil
  }

  static func tidy(_ s: String) -> String {
    var out: [String] = []
    for l in s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n") {
      if l.trimmed.isEmpty { if let x = out.last, !x.isEmpty { out.append("") } } else { out.append(l.removing("\\s+$")) }
    }
    return out.joined(separator: "\n").trimmed
  }

  static func plain(_ d: Data) -> String {
    if d.starts(with: [0x50, 0x4B, 3, 4]) { return docx(d) }
    if d.starts(with: [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]) { return Word97.text(Bytes(d)) }
    if d.starts(with: Data("{\\rtf".utf8)) { return rtf(d) }
    let t = LocalBook.decode(d)
    return t.trimmed.lowercased().matches("^(<!doctype html|<html|<body)") ? HTMLText.format(t) : t
  }

  private static func docx(_ d: Data) -> String {
    guard let a = try? Archive(data: d, accessMode: .read), let e = a["word/document.xml"] else { return "" }
    var x = Data()
    guard (try? a.extract(e, consumer: { x.append($0) })) != nil, let doc = try? SwiftSoup.parse(String(decoding: x, as: UTF8.self), "", Parser.xmlParser()), let ps = try? doc.getElementsByTag("w:p").array() else { return "" }
    func walk(_ n: Node, _ s: inout String) {
      guard let e = n as? Element else { return }
      switch e.tagName() {
      case "w:t": for c in e.getChildNodes() { if let t = c as? TextNode { s += t.getWholeText() } }
      case "w:tab": s += "\t"
      case "w:br", "w:cr": s += "\n"
      default: for c in e.getChildNodes() { walk(c, &s) }
      }
    }
    return ps.map { p in
      var s = ""
      walk(p, &s)
      return s
    }.joined(separator: "\n")
  }

  private static func rtf(_ d: Data) -> String {
    let b = [UInt8](d)
    var out = "", hex: [UInt8] = [], i = 0, depth = 0, skip = 0
    func flush() {
      if !hex.isEmpty { out += Charset.decode(Data(hex), "gbk") }
      hex = []
    }
    func at(_ s: String) -> Bool { b[i...].starts(with: Array(s.utf8)) }
    func alpha(_ c: UInt8) -> Bool { (c | 32) >= 97 && (c | 32) <= 122 }
    while i < b.count {
      let c = b[i]
      if c == 123 {
        flush()
        depth += 1
        if skip == 0, ["{\\*", "{\\fonttbl", "{\\colortbl", "{\\stylesheet", "{\\info"].contains(where: at) { skip = depth }
        i += 1
      } else if c == 125 {
        flush()
        if skip == depth { skip = 0 }
        depth = max(depth - 1, 0)
        i += 1
      } else if skip > 0 { i += 1 } else if c == 92 {
        i += 1
        guard i < b.count else { break }
        let n = b[i]
        if n == 39, i + 2 < b.count {
          if let v = UInt8(String(decoding: b[(i + 1)...(i + 2)], as: UTF8.self), radix: 16) { hex.append(v) }
          i += 3
          continue
        }
        flush()
        if !alpha(n) {
          if [92, 123, 125].contains(n) { out += String(UnicodeScalar(n)) } else if n == 10 || n == 13 { out += "\n" }
          i += 1
          continue
        }
        let s = i
        while i < b.count, alpha(b[i]) { i += 1 }
        let word = String(decoding: b[s..<i], as: UTF8.self), t = i
        if i < b.count, b[i] == 45 { i += 1 }
        while i < b.count, b[i] >= 48, b[i] <= 57 { i += 1 }
        let num = Int(String(decoding: b[t..<i], as: UTF8.self))
        if i < b.count, b[i] == 32 { i += 1 }
        switch word {
        case "par", "line": out += "\n"
        case "tab": out += "  "
        case "u":
          if let num { out += String(decoding: [UInt16(truncatingIfNeeded: num)], as: UTF16.self) }
          if i < b.count, b[i] == 63 { i += 1 }  // 後面的替代字元
        default: break
        }
      } else {
        if c != 10, c != 13 {
          flush()
          out += String(UnicodeScalar(c))
        }
        i += 1
      }
    }
    flush()
    return out
  }
}

/// Word 97–2003 的 .doc：OLE2 容器＋分段表
private enum Word97 {
  static func text(_ d: Bytes) -> String {
    let st = streams(d)
    guard let w = st["WordDocument"].map({ Bytes($0) }), w.count >= 0x1AA else { return "" }
    let tbl = (st[w.le16(0x0A) & 0x200 != 0 ? "1Table" : "0Table"] ?? st["1Table"] ?? st["0Table"]).map { Bytes($0) }
    func utf16(_ o: Int, _ n: Int) -> String { String(decoding: stride(from: o, to: min(o + n, w.count) - 1, by: 2).map { UInt16(w.le16($0)) }, as: UTF16.self) }
    let off = w.le32(0x1A2), len = w.le32(0x1A6), limit = w.le32(0x4C)
    if let tbl, len > 0, off + len <= tbl.count {
      let c = Bytes(tbl.slice(off, off + len))
      var p = 0
      while p < c.count, c[p] == 1 { p += 3 + c.le16(p + 1) }
      let n = (c.le32(p + 1) - 4) / 12, s = p + 5
      if c[p] == 2, n > 0, s + 4 + n * 12 <= c.count {
        var out = ""
        for i in 0..<n {
          let cnt = c.le32(s + (i + 1) * 4) - c.le32(s + i * 4), fc = c.le32(s + (n + 1) * 4 + i * 8 + 2)
          if cnt <= 0 { continue }
          if fc & 0x4000_0000 != 0 {
            let o = (fc & 0x3FFF_FFFF) >> 1
            out += String(bytes: w.slice(o, o + cnt), encoding: .windowsCP1252) ?? ""
          } else { out += utf16(fc & 0x3FFF_FFFF, cnt * 2) }
        }
        return clean(limit > 0 ? (out as NSString).substring(to: min(limit, out.utf16.count)) : out)
      }
    }
    let a = w.le32(0x18), b = w.le32(0x1C)
    return b > a && b <= w.count ? clean(utf16(a, b - a)) : ""
  }

  /// 欄位代碼只留顯示的部分
  private static func clean(_ s: String) -> String {
    var out = String.UnicodeScalarView(), depth = 0, shown = false
    for c in s.unicodeScalars {
      switch c.value {
      case 0x13:
        depth += 1
        shown = false
      case 0x14: if depth > 0 { shown = true }
      case 0x15:
        depth = max(depth - 1, 0)
        if depth == 0 { shown = false }
      default:
        if depth > 0, !shown { continue }
        switch c.value {
        case 7, 0x0A, 0x0B, 0x0D: out.append("\n")
        case 9: out.append(contentsOf: "  ".unicodeScalars)
        case 0x20...: out.append(c)
        default: break
        }
      }
    }
    return String(out)
  }

  private static func streams(_ d: Bytes) -> [String: [UInt8]] {
    let ss = d.le16(30), ms = d.le16(32), end = 0xFFFF_FFFA
    guard (7...16).contains(ss), (4...ss).contains(ms) else { return [:] }
    let sec = 1 << ss, mini = 1 << ms
    func at(_ s: Int) -> Int { (s + 1) * sec }
    var difat = (0..<109).map { d.le32(76 + $0 * 4) }
    var s = d.le32(68), seen = Set<Int>()
    while s < end, seen.insert(s).inserted, at(s) + sec <= d.count {
      difat += (0..<(sec / 4 - 1)).map { d.le32(at(s) + $0 * 4) }
      s = d.le32(at(s) + sec - 4)
    }
    var fat: [Int] = []
    for f in difat where f < end && at(f) + sec <= d.count { fat += (0..<(sec / 4)).map { d.le32(at(f) + $0 * 4) } }
    func chain(_ start: Int, _ size: Int? = nil) -> [UInt8] {
      var out: [UInt8] = [], s = start, seen = Set<Int>()
      while s < end, s < fat.count, seen.insert(s).inserted, at(s) < d.count {
        out += d.slice(at(s), at(s) + sec)
        if let size, out.count >= size { break }
        s = fat[s]
      }
      return size.map { Array(out.prefix($0)) } ?? out
    }
    let mf = Bytes(d.le32(60) < end ? chain(d.le32(60)) : []), dir = Bytes(chain(d.le32(48)))
    var l: [(name: String, type: Int, start: Int, size: Int)] = []
    for i in stride(from: 0, to: dir.count - 127, by: 128) {
      let n = dir.le16(i + 64)
      if dir[i + 66] == 0 || n < 2 || n > 64 { continue }
      l.append((String(decoding: (0..<(n / 2 - 1)).map { UInt16(dir.le16(i + $0 * 2)) }, as: UTF16.self), dir[i + 66], dir.le32(i + 116), dir.le32(i + 120)))
    }
    let small = Bytes(l.first { $0.type == 5 }.map { chain($0.start, $0.size) } ?? [])
    var out: [String: [UInt8]] = [:]
    for e in l where e.type == 2 {
      if e.size >= d.le32(56) {
        out[e.name] = chain(e.start, e.size)
        continue
      }
      var x: [UInt8] = [], s = e.start, seen = Set<Int>()
      while s < end, s * 4 < mf.count, x.count < e.size, seen.insert(s).inserted {
        x += small.slice(s * mini, (s + 1) * mini)
        s = mf.le32(s * 4)
      }
      out[e.name] = Array(x.prefix(e.size))
    }
    return out
  }
}
