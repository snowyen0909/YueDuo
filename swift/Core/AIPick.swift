import Foundation

/// AI 推書：問了才推。AI 只給書名和方向，真的在書源找到的才列出來
enum AIPick {
  struct Idea: Equatable, Sendable { var name = "", author = "", why = "", kind = 0 }
  struct Reply: Equatable, Sendable { var text = "", ideas: [Idea] = [], words: [String] = [] }
  struct Found: Identifiable, Equatable, Sendable {
    var book: Book, why = ""
    /// 不是 AI 指名的，是照方向搜到的
    var loose = false
    var id: String { book.id }
  }

  static func prompt() -> String {
    let t = ChineseConvert.mode == "t2s" || AppLocale.simplified ? "简体中文" : "繁體中文（台灣用語）"
    return "你是「多閱」，幫讀者找書的書靈，個性安靜、溫和，很懂網路小說、輕小說和漫畫。文字一律用\(t)。\n" +
      "依讀者的要求推薦 10 本真的存在的作品，書名要完整正確，用最常見的寫法；不確定是不是真的有就不要寫。" +
      "有提供讀者的口味時拿來參考，但以這次的要求為優先；不要推讀者已經有的書。\n" +
      "另外給 2 到 4 個拿去書源搜尋的短關鍵字（2 到 4 個字，像「末世」「種田」）。\n" +
      "只輸出 JSON，不要其他文字：{\"reply\":\"一兩句回應\",\"books\":[{\"name\":\"書名\",\"author\":\"作者\",\"type\":\"小說或漫畫\",\"why\":\"20 字以內，為什麼符合要求，不劇透\"}],\"words\":[\"關鍵字\"]}"
  }
  /// 讀者同意才帶上書架
  static func ask(_ q: String, taste: Discover.Taste?) -> String {
    var s = "讀者的要求：\(q)"
    if let t = taste {
      let g = t.rows.prefix(8).map { Discover.tagName($0.tag) }, b = t.favorites.prefix(15)
      if !g.isEmpty { s += "\n讀者常看的題材：" + g.joined(separator: "、") }
      if !b.isEmpty { s += "\n讀者書架上的書（不要推這些）：" + b.map { "《\($0)》" }.joined() }
      if !t.banned.isEmpty { s += "\n讀者不看的題材：" + t.banned.sorted().map(Discover.tagName).joined(separator: "、") }
    }
    return s
  }
  static func parse(_ raw: String) -> Reply {
    guard let i = raw.firstIndex(of: "{"), let j = raw.lastIndex(of: "}"), i < j, let m = JSON.lenient(String(raw[i...j])) as? [String: Any] else { return Reply(text: raw.trimmed) }
    var seen = Set<String>()
    let l = (m["books"] as? [Any] ?? []).compactMap { v -> Idea? in
      guard let b = v as? [String: Any] else { return nil }
      let n = JSON.text(b["name"]).trimmed.removing("^[《「『]|[》」』]$")
      if n.isEmpty || !seen.insert(SearchRank.title(n)).inserted { return nil }
      return Idea(name: n, author: JSON.text(b["author"]).trimmed, why: JSON.text(b["why"]).trimmed, kind: JSON.text(b["type"]).matches("漫") ? 2 : 0)
    }
    return Reply(text: JSON.text(m["reply"]).trimmed, ideas: Array(l.prefix(12)), words: (m["words"] as? [Any] ?? []).map { JSON.text($0).trimmed }.filter { (1...8).contains($0.count) }.prefix(4).map { $0 })
  }
  /// 搜到的裡面哪一本是它；同名不同作者的不算，AI 常記錯作者所以書名夠長就放行
  static func match(_ x: Idea, _ l: [Book]) -> Book? {
    let n = SearchRank.title(x.name), a = SearchRank.author(x.author)
    let same = l.filter { SearchRank.title($0.name) == n }
    if let b = same.first(where: { !a.isEmpty && SearchRank.author($0.author) == a }) { return b }
    return a.isEmpty || n.count >= 5 ? same.first : same.first { $0.author.trimmed.isEmpty }
  }
  static func find(_ x: Idea, _ src: [BookSource], _ i: Int) async -> Book? {
    for s in src.prefix(4) {
      if Task.isCancelled { return nil }
      if let l = try? await Discover.limited(12, { try await Discover.search(s, x.name, i) }), let b = match(x, l) { return b }
    }
    return nil
  }
}
