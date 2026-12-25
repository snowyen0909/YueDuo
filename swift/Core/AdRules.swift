import ContentBlockerConverter
import Foundation

/// 去廣告規則清單
struct AdList: Identifiable, Equatable, Sendable {
  let id: String
  var name: String, urls: [String], on: Bool
  /// 轉換後可用的條數、上次更新（毫秒；0 是還在用內建的）
  var count = 0, time = 0
  var custom: Bool { id.hasPrefix("c-") }

  static let builtin: [AdList] = [
    AdList(id: "auto", name: "綜合規則", urls: ["https://raw.githubusercontent.com/lingeringsound/adblock_auto/main/Rules/adblock_auto_lite.txt", "https://cdn.jsdelivr.net/gh/lingeringsound/adblock_auto@main/Rules/adblock_auto_lite.txt"], on: true),
    AdList(id: "adgcn", name: "AdGuard 中文", urls: ["https://filters.adtidy.org/extension/safari/filters/224.txt"], on: false),
    AdList(id: "easycn", name: "EasyList China", urls: ["https://easylist-downloads.adblockplus.org/easylistchina.txt"], on: false),
    AdList(id: "easy", name: "EasyList", urls: ["https://easylist.to/easylist/easylist.txt"], on: false),
  ]

  /// 設定只記使用者改過的部分，跟著備份走；規則檔不備份，還原後會重新準備
  static var all: [AdList] {
    let m = (Prefs.shared.list("adLists") ?? []).compactMap { $0 as? [String: Any] }
    func fill(_ l: AdList, _ j: [String: Any]) -> AdList {
      var x = l
      x.on = j["on"] as? Bool ?? l.on
      x.count = (j["count"] as? NSNumber)?.intValue ?? 0
      x.time = (j["time"] as? NSNumber)?.intValue ?? 0
      return x
    }
    return builtin.map { b in m.first { JSON.text($0["id"]) == b.id }.map { fill(b, $0) } ?? b }
      + m.filter { JSON.text($0["id"]).hasPrefix("c-") }.map { fill(AdList(id: JSON.text($0["id"]), name: JSON.text($0["name"]), urls: [JSON.text($0["url"])], on: true), $0) }
  }
  private static func save(_ l: [AdList]) {
    Prefs.shared.set("adLists", l.map { x -> [String: Any] in
      var j: [String: Any] = ["id": x.id, "on": x.on, "count": x.count, "time": x.time]
      if x.custom {
        j["name"] = x.name
        j["url"] = x.urls[0]
      }
      return j
    })
  }
  static func change(_ id: String, _ f: (inout AdList) -> Void) {
    var l = all
    guard let i = l.firstIndex(where: { $0.id == id }) else { return }
    f(&l[i])
    save(l)
  }
  static func add(_ url: String) throws -> AdList {
    let u = url.trimmed
    guard u.matches("^https?://[^\\s/]+", .caseInsensitive) else { throw AppError("請輸入 http 或 https 開頭的網址") }
    if all.contains(where: { $0.urls.contains(u) }) { throw AppError("已經有這份清單了") }
    let x = AdList(id: "c-" + String(u.md5.prefix(12)), name: URL(string: URLText.encodeFull(u))?.host ?? u, urls: [u], on: true)
    save(all + [x])
    return x
  }
  static func remove(_ id: String) {
    save(all.filter { $0.id != id })
    try? FileManager.default.removeItem(at: file(id))
  }
  static func file(_ id: String) -> URL { Paths.dir("adlists").appendingPathComponent(id + ".txt") }

  /// 規則內容：更新過的優先，其次是內建的
  var text: String? {
    if let t = try? String(contentsOf: Self.file(id), encoding: .utf8) { return t }
    return id == "auto" ? ChineseConvert.bundle.url(forResource: "adblock_lite", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } : nil
  }
  static func title(_ t: String) -> String? { t.prefix(4000).components(separatedBy: "\n").lazy.compactMap { $0.groups("^!\\s*Title:\\s*(.+?)\\s*$", .caseInsensitive)?[1] }.first }
}

enum AdRules {
  static func lines(_ t: String) -> [String] { t.components(separatedBy: .newlines).filter { !$0.isEmpty && !$0.hasPrefix("!") && !$0.hasPrefix("[Adblock") }.map(lower) }
  /// 「A.com,b.com##.ad」的網域改成小寫；系統遇到一個大寫就會整份拒收
  private static func lower(_ s: String) -> String {
    guard let i = s.firstIndex(of: "#"), i > s.startIndex, s[i...].hasPrefix("##") || s[i...].hasPrefix("#@#") || s[i...].hasPrefix("#?#") else { return s }
    let d = s[..<i]
    if d.contains("/") || d.contains("$") || !d.contains(where: \.isUppercase) { return s }
    return d.lowercased() + s[i...]
  }

  /// 系統拒收時，找出有問題的幾條拿掉，其餘照用
  static func salvage(_ json: String, _ ok: (String) async -> Bool) async -> String? {
    guard let all = JSON.parse(json) as? [Any], !all.isEmpty else { return nil }
    var tries = 0
    func good(_ r: Range<Int>) async -> [Range<Int>] {
      tries += 1
      if tries > 400 || Task.isCancelled { return [] }
      if await ok(JSON.string(Array(all[r]))) { return [r] }
      if r.count == 1 { return [] }
      let m = r.lowerBound + r.count / 2
      return await good(r.lowerBound..<m) + good(m..<r.upperBound)
    }
    let l = await good(0..<all.count).flatMap { all[$0] }
    return l.isEmpty ? nil : JSON.string(l)
  }
  /// 抓回來的真的是規則，不是錯誤網頁；綜合規則突然變很少時也不採用
  static func check(_ t: String, _ id: String) throws {
    let head = t.prefix(300).lowercased().trimmed
    if head.hasPrefix("<") || head.contains("<html") { throw AppError("網址回傳的是網頁，不是規則") }
    let n = lines(t).count
    if n == 0 || id == "auto" && n < 10000 { throw AppError("規則內容不完整") }
  }
  /// 轉成系統看得懂的格式；系統一份最多 15 萬條，多的會略過
  static func convert(_ t: String) -> (json: String, count: Int, dropped: Int) {
    autoreleasepool {
      let r = ContentBlockerConverter().convertArray(rules: lines(t), safariVersion: .autodetect(), advancedBlocking: false)
      return (r.safariRulesJSON, r.sourceSafariCompatibleRulesCount, r.discardedSafariRules)
    }
  }
}
