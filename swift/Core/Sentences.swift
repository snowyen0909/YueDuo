import Foundation

/// 朗讀用的一小段；位置對應正文的 UTF-16
struct Sentence: Equatable {
  var start: Int
  var text: String
  var end: Int { start + text.utf16.count }
}

enum Sentences {
  private static func hasLetter(_ s: String) -> Bool { s.contains { $0.isLetter || $0.isNumber } }

  /// `comma` 為 true 時逗號就切（系統語音、離線語音較快）；為 false 時整句才切（線上語音自己會停頓）
  static func ranges(_ content: String, max: Int = 120, minLen: Int = 4, comma: Bool = true) -> [Sentence] {
    let p =
      comma
      ? "[^。！？!?；;…，,\\n]+[。！？!?；;…，,」』”\"）)]*"
      : "[^。！？!?；;…\\n]+[。！？!?；;…」』”\"）)]*"
    let soft = Set((comma ? "、：:" : "，,、：:").utf16)
    let s = content as NSString
    var raw: [Sentence] = []
    for m in Rx.make(p)!.matches(in: content, range: content.fullRange) {
      let full = s.substring(with: m.range)
      var start = m.range.location + full.prefix { $0.isWhitespace }.utf16.count
      var text = full.trimmed
      while text.utf16.count > max {
        let u = Array(text.utf16.prefix(max))
        var cut = max
        if let c = u.lastIndex(where: soft.contains), c >= max / 3 { cut = c + 1 }
        // 不要把一個字切成兩半
        if UTF16.isTrailSurrogate((text as NSString).character(at: cut)) { cut -= 1 }
        raw.append(Sentence(start: start, text: text.ns.substring(to: cut)))
        let rest = text.ns.substring(from: cut)
        start += cut + rest.prefix { $0.isWhitespace }.utf16.count
        text = rest.trimmed
      }
      if !text.isEmpty { raw.append(Sentence(start: start, text: text)) }
    }
    // 太短、或只有標點的接到後面那段；同一段落內才合併
    var out: [Sentence] = [], carry: Sentence?
    for r in raw {
      var cur = r
      if let c = carry {
        if s.substring(with: NSRange(location: c.end, length: cur.start - c.end)).contains("\n") { out.append(c) } else {
          cur = Sentence(start: c.start, text: s.substring(with: NSRange(location: c.start, length: cur.end - c.start)))
        }
        carry = nil
      }
      if cur.text.lazy.filter({ $0.isLetter || $0.isNumber }).prefix(minLen).count < minLen { carry = cur } else { out.append(cur) }
    }
    if let c = carry, hasLetter(c.text) { out.append(c) }
    return out.filter { hasLetter($0.text) }
  }

  /// 合成用的短句（一次合成整段會等太久）
  static func parts(_ text: String, max: Int = 80) -> [String] {
    var out: [String] = []
    for m in Rx.make("[^。！？!?；;…\\n]+[。！？!?；;…」』”\"）)]*")!.matches(in: text, range: text.fullRange) {
      var s = Array(text.ns.substring(with: m.range).trimmed)
      while s.count > max {
        var cut = max
        if let c = s[..<max].lastIndex(where: { "，,、：:".contains($0) }), c >= max / 3 { cut = c + 1 }
        out.append(String(s[..<cut]).trimmed)
        s = Array(String(s[cut...]).trimmed)
      }
      if !s.isEmpty { out.append(String(s)) }
    }
    // 合併太短的句子，減少停頓
    var merged: [String] = []
    for s in out { if let l = merged.last, l.count + s.count <= 24 { merged[merged.count - 1] = l + s } else { merged.append(s) } }
    return merged.filter(hasLetter)
  }
}

/// 讀音替換：只改唸出來的字，正文、高亮與進度都不動
enum Pronunciation {
  private static let cache = Locked<(String, [(from: String, to: String)])>(("", []))

  static var rules: [(from: String, to: String)] {
    let raw = Prefs.shared.string("ttsPronunciation")
    return cache.with {
      if $0.0 == raw { return $0.1 }
      let l = (JSON.parse(raw) as? [[String: Any]] ?? []).compactMap { m -> (from: String, to: String)? in
        let f = JSON.text(m["from"])
        return f.isEmpty ? nil : (f, JSON.text(m["to"]))
      }
      $0 = (raw, l.sorted { $0.from.count > $1.from.count })
      return $0.1
    }
  }
  static func save(_ l: [(from: String, to: String)]) { Prefs.shared.set("ttsPronunciation", JSON.string(l.map { ["from": $0.from, "to": $0.to] })) }

  /// 長的詞優先，同一位置只換一次
  static func apply(_ text: String) -> String { apply(text, rules) }
  static func apply(_ text: String, _ rs: [(from: String, to: String)]) -> String {
    if rs.isEmpty { return text }
    var out = "", rest = Substring(text)
    outer: while !rest.isEmpty {
      for r in rs where rest.hasPrefix(r.from) {
        out += r.to
        rest = rest.dropFirst(r.from.count)
        continue outer
      }
      out.append(rest.removeFirst())
    }
    return out
  }
}
