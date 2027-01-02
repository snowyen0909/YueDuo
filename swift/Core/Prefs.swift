import Foundation

/// 使用者設定。鍵名、預設值與 Flutter 版相同，備份互通
final class Prefs: @unchecked Sendable {
  static let shared = Prefs()

  static let defaults: [String: Any] = [
    "showContinueCard": true, "bookOpenAnim": true, "fontSize": 19.0, "preloadChapters": 1, "lineHeight": 1.8, "paraSpacing": 0.6, "padding": 22.0,
    "readerTheme": 0, "readerFollowApp": true, "askAddToShelf": true, "pageMode": "slide", "autoReadSec": 15.0, "autoScrollSpeed": 30.0,
    "ttsRate": 0.5, "ttsPitch": 1.0, "ttsVolume": 1.0, "ttsBoost": 1.0, "mediaBoost": 1.0, "browserZoom": 100, "readerCompanion": true, "companionOK": false, "discoverTry": true, "discoverWiden": true, "novelTransMode": "only", "novelTransEngine": "google", "novelTransPreload": true, "ttsVolumeFollowSystem": true, "ttsSentenceMode": false, "ttsHighlightStyle": "text",
    "ttsHighlightColor": 0, "ttsMixWithOthers": false, "ttsRoleMode": false, "ttsAiDialogue": false, "ttsEmotionMode": true, "ttsAutoCast": true,
    "ttsPronunciation": "[]", "ttsDialogueVoice": "", "themeMode": "system", "appLanguage": "system", "appFont": "", "readerFont": "",
    "shelfLayout": "grid", "shelfSize": 1, "shelfSort": "recent", "shelfKind": "", "webdavUrl": "", "webdavUser": "", "webdavPass": "", "syncProgress": true,
    "backupFiles": true, "splashOn": true, "splashSec": 1.5,
    "adBlock": true, "adUpdate": "wifi",
  ]

  private let file = JSONFile("settings.json")
  private let state: Locked<[String: Any]>
  /// 改了設定就通知畫面
  var onChange: () -> Void = {}

  private init() {
    var j = file.load()
    if j.isEmpty {
      // 0.3 以前設定放在備份的 base 裡
      j = Backup.legacySettings()
    }
    if j["useCustomPalette"] == nil, let old = (j["palette"] as? NSNumber)?.intValue, old == 5 { j["useCustomPalette"] = true }
    state = Locked(j)
  }

  var all: [String: Any] { state.with { $0 } }
  func value(_ k: String) -> Any? { state.with { $0[k] } ?? Self.defaults[k] }
  func string(_ k: String) -> String { JSON.text(value(k)) }
  func bool(_ k: String) -> Bool { (value(k) as? Bool) ?? false }
  func num(_ k: String) -> Double { (value(k) as? NSNumber)?.doubleValue ?? 0 }
  func int(_ k: String) -> Int { (value(k) as? NSNumber)?.intValue ?? 0 }
  func map(_ k: String) -> [String: Any] { value(k) as? [String: Any] ?? [:] }
  func list(_ k: String) -> [Any]? { value(k) as? [Any] }
  func strings(_ k: String) -> [String] { (list(k) ?? []).map { JSON.text($0) } }

  func set(_ k: String, _ v: Any?) {
    state.with { $0[k] = v }
    changed()
  }
  func merge(_ m: [String: Any]) {
    state.with { $0.merge(m) { $1 } }
    changed()
  }
  private func changed() {
    file.save { [state] in state.with { $0.filter { !($0.value is NSNull) } } }
    onChange()
  }
}

// MARK: - 簡繁轉換

/// OpenCC 字典（Apache-2.0）：先比對詞組（最長優先），再逐字轉
final class ChineseConvert: @unchecked Sendable {
  static let shared = ChineseConvert()

  private final class Dict {
    var chars: [UInt16: [UInt16]] = [:]
    var phrases: [ArraySlice<UInt16>: [UInt16]] = [:]
    var firstMax: [UInt16: Int] = [:]

    init(_ c: String, _ p: String) {
      func read(_ n: String, _ f: ([UInt16], [UInt16]) -> Void) {
        guard let u = ChineseConvert.bundle.url(forResource: n, withExtension: "txt"), let t = try? String(contentsOf: u, encoding: .utf8) else { return }
        for l in t.split(whereSeparator: \.isNewline) {
          guard let tab = l.firstIndex(of: "\t"), tab != l.startIndex else { continue }
          let v = l[l.index(after: tab)...].split(separator: " ").first ?? ""
          f(Array(l[..<tab].utf16), Array(v.utf16))
        }
      }
      func add(_ k: [UInt16], _ v: [UInt16]) {
        if k.count == 1 { chars[k[0]] = v } else {
          phrases[k[...]] = v
          firstMax[k[0]] = min(max(firstMax[k[0]] ?? 0, k.count), 12)
        }
      }
      read(p, add)
      read(c, add)
    }

    func apply(_ s: [UInt16]) -> [UInt16] {
      var out: [UInt16] = []
      out.reserveCapacity(s.count)
      var i = 0
      while i < s.count {
        var n = min(firstMax[s[i]] ?? 0, s.count - i)
        var hit = false
        while n >= 2 {
          if let v = phrases[s[i..<(i + n)]] {
            out += v
            i += n
            hit = true
            break
          }
          n -= 1
        }
        if hit { continue }
        if let v = chars[s[i]] { out += v } else { out.append(s[i]) }
        i += 1
      }
      return out
    }
  }

  static var bundle: Bundle {
    #if SWIFT_PACKAGE
      return .module
    #else
      return .main
    #endif
  }

  private let dicts = Locked<[String: Dict]>([:])
  private func dict(_ c: String, _ p: String) -> Dict {
    dicts.with { d in
      if let x = d[c] { return x }
      let x = Dict(c, p)
      d[c] = x
      return x
    }
  }

  /// 閱讀器設定：空字串不轉換、s2tw 轉繁體（台灣用語）、t2s 轉簡體
  static var mode: String {
    let m = Prefs.shared.string("chineseConvert")
    return m == "s2t" ? "s2tw" : m
  }

  func convert(_ s: String, _ mode: String = ChineseConvert.mode) -> String {
    if mode.isEmpty || s.isEmpty { return s }
    var u = Array(s.utf16)
    if mode == "t2s" { u = dict("TSCharacters", "TSPhrases").apply(u) } else {
      u = dict("STCharacters", "STPhrases").apply(u)
      if mode == "s2tw" { u = dict("TWVariants", "TWPhrases").apply(u) }
    }
    return String(decoding: u, as: UTF16.self)
  }
}

/// 介面語言：預設繁體，可切簡體
enum AppLocale {
  static let terms: [(String, String)] = [
    ("檔案 App", "文件 App"), ("導覽列", "导航栏"), ("資料夾", "文件夹"), ("上下捲動", "上下滚动"), ("自動捲動", "自动滚动"), ("捲動", "滚动"), ("全螢幕", "全屏"),
    ("螢幕", "屏幕"), ("影片", "视频"), ("音訊", "音频"), ("快取", "缓存"), ("預設", "默认"), ("雲碟", "云盘"), ("檔案", "文件"), ("設定", "设置"), ("搜尋", "搜索"),
    ("連結", "链接"), ("匯入", "导入"), ("匯出", "导出"), ("網路", "网络"), ("裝置", "设备"), ("介面", "界面"), ("軟體", "软件"), ("相容", "兼容"), ("紀錄", "记录"),
    ("資訊", "信息"), ("字級", "字号"), ("剪貼簿", "剪贴板"), ("伺服器", "服务器"), ("圖示", "图标"), ("點選", "点选"), ("程式", "程序"), ("帳密", "账密"),
    ("繁體中文", "繁体中文"), ("簡體中文", "简体中文"), ("字體", "字体"), ("繁體", "繁体"), ("簡體", "简体"),
  ]
  static var code: String { ["zh_Hant", "zh_Hans"].contains(Prefs.shared.string("appLanguage")) ? Prefs.shared.string("appLanguage") : "system" }
  static var simplified: Bool {
    if code != "system" { return code == "zh_Hans" }
    let l = (Locale.preferredLanguages.first ?? "").lowercased()
    return l.hasPrefix("zh-hans") || l == "zh-cn" || l == "zh-sg"
  }
  static var label: String { ["zh_Hant": "繁體中文", "zh_Hans": "簡體中文"][code] ?? "跟隨系統" }

  private static let cache = Locked<[String: String]>([:])
  static func translate(_ s: String) -> String {
    if !simplified || s.isEmpty { return s }
    if let c = cache.with({ $0[s] }) { return c }
    let t = ChineseConvert.shared.convert(terms.reduce(s) { $0.replacingOccurrences(of: $1.0, with: $1.1) }, "t2s")
    cache.with { if $0.count < 2000 { $0[s] = t } }
    return t
  }
}
func tr(_ s: String) -> String { AppLocale.translate(s) }

// MARK: - 閱讀統計

/// 每天讀了多久、幾章、幾頁、哪些書；格式與 Flutter 版相同
final class ReadingStats: @unchecked Sendable {
  static let shared = ReadingStats()

  struct Day {
    var seconds = 0, chapters = 0, pages = 0
    var books: [String: Int] = [:]
    init() {}
    init(_ j: [String: Any]) {
      func n(_ k: String) -> Int { (j[k] as? NSNumber)?.intValue ?? 0 }
      seconds = n("s")
      chapters = n("c")
      pages = n("p")
      books = (j["b"] as? [String: Any] ?? [:]).compactMapValues { ($0 as? NSNumber)?.intValue }
    }
    var json: [String: Any] { ["s": seconds, "c": chapters, "p": pages, "b": books] }
    var active: Bool { seconds >= 60 || chapters > 0 || pages >= 3 }
  }
  struct State {
    var days: [String: Day] = [:]
    /// 書的網址 → 書名、作者、封面、書源
    var names: [String: [String]] = [:]
    var last: [String: Int] = [:]
  }
  struct Entry: Identifiable {
    var id: String { url }
    let url: String, seconds: Int, last: Int
  }

  private let file = JSONFile("stats.json")
  private let state = Locked(State())
  var onChange: () -> Void = {}

  private var book: String?
  /// 有聲書離開播放頁還在播：別的書看完後換它繼續算
  private var behind: Book?
  private var media = false, playing = false
  private var tickAt: Date?
  private var touched = Date()
  private var timer: Timer?
  /// App 是否在前景，由介面更新
  var foreground = true

  private init() { merge(file.load(), notify: false) }

  static func key(_ d: Date) -> String {
    let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
    return String(format: "%d-%02d-%02d", c.year!, c.month!, c.day!)
  }

  var snapshot: State { state.with { $0 } }
  var json: [String: Any] { state.with { ["days": $0.days.mapValues(\.json), "names": $0.names, "last": $0.last] } }
  private func save() {
    file.save { [state] in state.with { ["days": $0.days.mapValues(\.json), "names": $0.names, "last": $0.last] } }
  }
  private func changed() {
    save()
    onChange()
  }

  /// 每天取較多的那份
  func merge(_ j: [String: Any], notify: Bool = true) {
    state.with { s in
      for (k, v) in j["days"] as? [String: Any] ?? [:] {
        let d = Day(v as? [String: Any] ?? [:])
        if d.seconds > s.days[k]?.seconds ?? -1 { s.days[k] = d }
      }
      for (k, v) in j["names"] as? [String: Any] ?? [:] where s.names[k] == nil { s.names[k] = (v as? [Any] ?? []).map { JSON.text($0) } }
      for (k, v) in j["last"] as? [String: Any] ?? [:] { s.last[k] = max(s.last[k] ?? 0, (v as? NSNumber)?.intValue ?? 0) }
    }
    if notify { changed() }
  }

  // MARK: 計時（主執行緒）

  func start(_ b: Book, media m: Bool = false) {
    tick()
    timer?.invalidate()
    timer = nil
    book = nil
    if Prefs.shared.bool("incognito") { return }  // 無痕：不留紀錄、不算統計
    book = b.bookUrl
    media = m
    playing = false
    tickAt = Date()
    touched = Date()
    state.with { s in
      s.names[b.bookUrl] = [b.name, b.author, b.coverUrl, b.origin, "\(b.type)"]
      s.last[b.bookUrl] = Int(Date().timeIntervalSince1970 * 1000)
      s.days[Self.key(Date()), default: Day()].books[b.bookUrl, default: 0] += 0
    }
    timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.tick() }
  }
  func stop() {
    tick()
    timer?.invalidate()
    timer = nil
    book = nil
    changed()
    if let b = behind {
      start(b, media: true)
      setPlaying(true)
    }
  }
  /// 在背景播的有聲書；正在看別的書時只算看的那本
  func background(_ b: Book?) {
    behind = b
    guard let b else { return }
    if book == nil { start(b, media: true) }
    if book == b.bookUrl { setPlaying(true) }
  }
  func isOn(_ b: Book) -> Bool { book == b.bookUrl }
  func setPlaying(_ v: Bool) {
    if v == playing { return }
    tick()
    playing = v
    touched = Date()
  }
  func page() { count { $0.pages += 1 } }
  func chapter() { count { $0.chapters += 1 } }
  private func count(_ f: (inout Day) -> Void) {
    tick()
    touched = Date()
    if book != nil { state.with { f(&$0.days[Self.key(Date()), default: Day()]) } }
    save()
  }

  /// 五分鐘沒翻頁也沒在朗讀就不算；一次最多算 1 分鐘
  func tick() {
    let now = Date(), last = tickAt
    tickAt = now
    guard let book, let last else { return }
    guard media ? playing : playing || (foreground && now.timeIntervalSince(touched) < 300) else { return }
    let s = min(max(Int(now.timeIntervalSince(last)), 0), 60)
    if s == 0 { return }
    state.with {
      $0.days[Self.key(now), default: Day()].seconds += s
      $0.days[Self.key(now), default: Day()].books[book, default: 0] += s
    }
    save()
  }

  // MARK: 紀錄與統計

  func history() -> [Entry] {
    state.with { s in
      var t: [String: Int] = [:]
      for d in s.days.values { t.merge(d.books) { $0 + $1 } }
      return s.last.map { Entry(url: $0.key, seconds: t[$0.key] ?? 0, last: $0.value) }.sorted { $0.last > $1.last }
    }
  }
  func removeHistory(_ url: String) {
    state.with { $0.last[url] = nil }
    changed()
  }
  func clearHistory() {
    state.with { $0.last = [:] }
    changed()
  }
  func clearStats() {
    state.with { $0.days = [:] }
    changed()
  }

  var streak: Int {
    let d = snapshot.days, c = Calendar.current
    var t = Date(), n = 0
    if d[Self.key(t)]?.active != true { t = c.date(byAdding: .day, value: -1, to: t)! }
    while d[Self.key(t)]?.active == true {
      n += 1
      t = c.date(byAdding: .day, value: -1, to: t)!
    }
    return n
  }
  var longest: Int {
    let c = Calendar.current
    let l = snapshot.days.filter(\.value.active).keys.compactMap { k -> Date? in
      let p = k.split(separator: "-").compactMap { Int($0) }
      return p.count == 3 ? c.date(from: DateComponents(year: p[0], month: p[1], day: p[2])) : nil
    }.sorted()
    var best = 0, cur = 0
    var prev: Date?
    for d in l {
      cur = prev.map { c.dateComponents([.day], from: $0, to: d).day == 1 } == true ? cur + 1 : 1
      best = max(best, cur)
      prev = d
    }
    return best
  }
}

// MARK: - 書籤

struct Bookmark: Identifiable, Hashable, Sendable {
  var id: Int
  var bookUrl: String, bookName: String
  var chapter: Int, chapterTitle: String
  var pos: Int, text: String, time: Int

  init(_ j: [String: Any]) {
    func n(_ k: String) -> Int { (j[k] as? NSNumber)?.intValue ?? 0 }
    id = n("id")
    bookUrl = JSON.text(j["b"])
    bookName = JSON.text(j["n"])
    chapter = n("c")
    chapterTitle = JSON.text(j["ct"])
    pos = n("p")
    text = JSON.text(j["t"])
    time = n("at")
  }
  var json: [String: Any] { ["id": id, "b": bookUrl, "n": bookName, "c": chapter, "ct": chapterTitle, "p": pos, "t": text, "at": time] }
}

final class Bookmarks: @unchecked Sendable {
  static let shared = Bookmarks()
  private let file = JSONFile("bookmarks.json")
  private let list: Locked<[Bookmark]>
  var onChange: () -> Void = {}
  private init() { list = Locked((file.load()["list"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }.map(Bookmark.init)) }

  var all: [Bookmark] { list.with { $0 } }
  private func change(_ f: (inout [Bookmark]) -> Void) {
    list.with(f)
    file.save { [list] in ["list": list.with { $0.map(\.json) }] }
    onChange()
  }
  func alignWebChapters(_ url: String, _ chapters: [BookChapter]) {
    var changed: [Int: Int] = [:]
    for mark in of(url) {
      let i = WebReader.index(mark.chapter, title: mark.chapterTitle, in: chapters)
      if i != mark.chapter { changed[mark.id] = i }
    }
    guard !changed.isEmpty else { return }
    change { marks in
      for i in marks.indices where marks[i].bookUrl == url {
        if let n = changed[marks[i].id] { marks[i].chapter = n }
      }
    }
  }
  func of(_ url: String) -> [Bookmark] { all.filter { $0.bookUrl == url }.sorted { ($0.chapter, $0.pos) < ($1.chapter, $1.pos) } }
  func inRange(_ url: String, _ chapter: Int, _ r: Range<Int>) -> Bookmark? { all.first { $0.bookUrl == url && $0.chapter == chapter && r.contains($0.pos) } }
  @discardableResult
  func add(_ b: Book, chapter: Int, title: String, pos: Int, text: String) -> Bookmark {
    let t = text.replacing("\\s+") { _ in " " }.trimmed, now = Date().timeIntervalSince1970
    let m = Bookmark(["id": Int(now * 1e6), "b": b.bookUrl, "n": b.name, "c": chapter, "ct": title, "p": pos, "t": t.count > 80 ? t.prefix(80) + "…" : t, "at": Int(now * 1000)] as [String: Any])
    change { $0.append(m) }
    return m
  }
  func remove(_ id: Int) { change { $0.removeAll { $0.id == id } } }
  func merge(_ l: [Any]) {
    let have = Set(all.map(\.id))
    let more = l.compactMap { $0 as? [String: Any] }.map(Bookmark.init).filter { !have.contains($0.id) }
    if !more.isEmpty { change { $0 += more } }
  }
}
