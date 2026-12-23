// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// 多角色朗讀：找出正文裡的對話、判斷是誰說的。
//
// 移植自 Yuedu-reader（MPL-2.0，© CHANG-JUI-LIN 與貢獻者）：
//   Modules/Core/ReaderCore/CoreText/ReaderDialogueSpeakerDetector.swift
//   Modules/Core/ReaderCore/CoreText/ReaderDialogueSegmentation.swift
//   Modules/Core/ReaderCore/CoreText/DialogueHighlighter.swift（dialogueRanges）
// https://github.com/CHANG-JUI-LIN/Yuedu-reader
// 依 MPL-2.0 規定，本檔維持 MPL-2.0 授權（與本專案 GPL-3.0 相容）。

import Foundation

struct DialogueSpan: Equatable {
  var start: Int, end: Int
  var speaker: String?
}

/// 從引號前後的敘述判斷是誰在說話。刻意保守：不像說話者標示就回傳 nil，那句用旁白的聲音。
enum SpeakerDetector {
  private static let verbs: [[Character]] = [
    "說道", "说道", "問道", "问道", "答道", "喊道", "叫道", "吼道", "喝道", "笑道", "嘆道", "叹道", "回道", "應道", "应道", "開口", "开口",
    "說", "说", "道", "問", "问", "答", "喊", "叫", "吼", "笑", "嘆", "叹",
  ].map(Array.init)
  private static let modifiers = Set("地的得大小又才便就也還还忙急連连冷淡微輕轻緩缓沉低高笑怒哼一再接著着續续")
  private static let particles = Set("的地得著着了")
  private static let manner = Set("聲声氣气音")
  private static let function = Set("沒没無无不這这那誰谁們们裡里中上下外有是了個个都")
  static let pronouns: Set<String> = [
    "他", "她", "它", "牠", "祂", "我", "你", "您", "妳", "俺", "咱", "吾", "他們", "她們", "它們", "我們", "你們", "咱們", "他们", "她们", "它们", "我们",
    "你们", "咱们", "大家", "眾人", "众人", "有人", "對方", "对方", "此人", "那人", "這人", "这人", "眾", "众",
  ]
  private static let separators = Set("，,。.！!？?；;：:、…—－-·\u{3000} \t\n\r「」『』“”\"'()（）").union(["\r\n"])
  private static let maxName = 4
  private static let window = 10

  static func speaker(_ before: String, _ after: String, sharedBefore: Bool = false, sharedAfter: Bool = false) -> String? {
    if sharedBefore, let n = beat(before) { return n }
    if sharedAfter, let n = beat(after) { return n }
    return leadIn(before) ?? trailer(after)
  }
  private static func head(_ s: String) -> ArraySlice<Character> { Array(s).drop { separators.contains($0) } }

  private static func beat(_ s: String) -> String? { valid(Array(head(s).prefix { isName($0) }.prefix(maxName))) }

  private static func leadIn(_ s: String) -> String? {
    var c = Array(s.trimmed)
    while let l = c.last, separators.contains(l) { c.removeLast() }
    for v in verbs where c.count >= v.count && Array(c.suffix(v.count)) == v { return name(Array(c.dropLast(v.count))) }
    return nil
  }
  private static func trailer(_ s: String) -> String? {
    let h = Array(head(s).prefix(window))
    guard let at = firstVerb(h), at > 0 else { return nil }
    return name(Array(h[..<at]))
  }
  /// 單字動詞（道）後面緊接名字用字時不算（齊源老道面露無奈）
  private static func firstVerb(_ c: [Character]) -> Int? {
    for i in c.indices {
      for v in verbs where c[i...].starts(with: v) {
        if v.count > 1 { return i }
        if i + 1 >= c.count || !isName(c[i + 1]) { return i }
      }
    }
    return nil
  }
  private static func name(_ s: [Character]) -> String? {
    var c = s
    while let l = c.last, modifiers.contains(l) { c.removeLast() }
    while let l = c.last, !isName(l) { c.removeLast() }
    return valid(Array(c.reversed().prefix { isName($0) }.reversed()))
  }
  private static func valid(_ s: [Character]) -> String? {
    let c = Array(s.drop { particles.contains($0) })
    guard !c.isEmpty, c.count <= maxName, !manner.contains(c.last!), !c.contains(where: function.contains) else { return nil }
    let n = String(c)
    return pronouns.contains(n) ? nil : n
  }
  private static func isName(_ c: Character) -> Bool {
    guard c.unicodeScalars.count == 1, let v = c.unicodeScalars.first?.value else { return false }
    return (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) || v == 0xB7 || v == 0x2022
  }
}

/// 位置一律是 UTF-16，與排版、進度相同
enum DialogueScript {
  private struct Seg { var start: Int, end: Int, dialogue: Bool }
  private static let openers: Set<UInt16> = [0x300C, 0x300E, 0x201C, 0x0022, 0xFF02]
  private static let closers: Set<UInt16> = [0x300D, 0x300F, 0x201D, 0x0022, 0xFF02]
  private static let connectors = Set("，。！？、；：…—－-· \u{3000}\t\n\r".utf16)
  private static let continuations = Set("，,、；;：:")

  /// 引號範圍（可巢狀；換段會結束沒收尾的引號）
  static func ranges(_ u: [UInt16]) -> [Range<Int>] {
    var out: [Range<Int>] = [], depth = 0, start = 0
    for (i, c) in u.enumerated() {
      if c == 0x0A || c == 0x2028 || c == 0x2029 {
        if depth > 0 { out.append(start..<i) }
        depth = 0
      } else if (c == 0x22 || c == 0xFF02) && depth > 0 {
        depth -= 1
        if depth == 0 { out.append(start..<(i + 1)) }
      } else if openers.contains(c) {
        if depth == 0 { start = i }
        depth += 1
      } else if closers.contains(c), depth > 0 {
        depth -= 1
        if depth == 0 { out.append(start..<(i + 1)) }
      }
    }
    if depth > 0, start < u.count { out.append(start..<u.count) }
    return out
  }

  private static func sub(_ s: NSString, _ a: Int, _ b: Int) -> String { s.substring(with: NSRange(location: a, length: b - a)) }

  private static func segments(_ s: NSString, _ u: [UInt16], _ p: Range<Int>, _ spans: ArraySlice<Range<Int>>) -> [Seg] {
    var merged: [Range<Int>] = []
    for sp in spans {
      if let l = merged.last, sp.lowerBound >= l.upperBound, u[l.upperBound..<sp.lowerBound].allSatisfy(connectors.contains) {
        merged[merged.count - 1] = l.lowerBound..<sp.upperBound
      } else { merged.append(sp) }
    }
    var out: [Seg] = [], cur = p.lowerBound
    for sp in merged {
      if sp.lowerBound > cur, !sub(s, cur, sp.lowerBound).trimmed.isEmpty { out.append(Seg(start: cur, end: sp.lowerBound, dialogue: false)) }
      out.append(Seg(start: sp.lowerBound, end: sp.upperBound, dialogue: true))
      cur = sp.upperBound
    }
    if cur < p.upperBound, !sub(s, cur, p.upperBound).trimmed.isEmpty { out.append(Seg(start: cur, end: p.upperBound, dialogue: false)) }
    return out
  }

  /// 兩句對話中間的敘述以逗號結尾：同一個人說話被打斷
  private static func sharedBeat(_ i: Int, _ g: [Seg], _ s: NSString) -> Bool {
    guard i >= 2, i - 1 < g.count, !g[i - 1].dialogue, g[i - 2].dialogue else { return false }
    return sub(s, g[i - 1].start, g[i - 1].end).trimmed.last.map(continuations.contains) ?? false
  }

  static func attributions(_ text: String) -> [DialogueSpan] {
    let u = Array(text.utf16), s = text as NSString
    let all = ranges(u)
    if all.isEmpty { return [] }
    var out: [DialogueSpan] = [], p = 0, k = 0
    while p <= u.count {
      let e = u[p...].firstIndex(of: 0x0A) ?? u.count
      let from = k
      while k < all.count, all[k].upperBound <= e { k += 1 }
      if e > p, k > from {
        let g = segments(s, u, p..<e, all[from..<k])
        for i in g.indices where g[i].dialogue {
          let shared = sharedBeat(i, g, s)
          var before = ""
          if i > 0, !g[i - 1].dialogue, !(i >= 2 && g[i - 2].dialogue && !shared) { before = sub(s, g[i - 1].start, g[i - 1].end) }
          let after = i + 1 < g.count && !g[i + 1].dialogue ? sub(s, g[i + 1].start, g[i + 1].end) : ""
          let who = SpeakerDetector.speaker(before, after, sharedBefore: shared, sharedAfter: sharedBeat(i + 2, g, s))
          out.append(DialogueSpan(start: g[i].start, end: g[i].end, speaker: who))
        }
      }
      p = e + 1
    }
    return out
  }

  /// 留最近三章
  private static let cache = Locked<[(String, [DialogueSpan])]>([])
  static func of(_ s: String) -> [DialogueSpan] {
    if let hit = cache.with({ $0.first { $0.0 == s }?.1 }) { return hit }
    let v = attributions(s)
    cache.with {
      $0.append((s, v))
      if $0.count > 3 { $0.removeFirst() }
    }
    return v
  }

  /// 在對話邊界切開，讓每一段只用一個聲音
  static func split(_ content: String, _ l: [Sentence]) -> [Sentence] {
    let spans = of(content)
    if spans.isEmpty { return l }
    let edges = Set(spans.flatMap { [$0.start, $0.end] }).sorted(), s = content as NSString
    var out: [Sentence] = []
    for r in l {
      let cuts = edges.filter { $0 > r.start && $0 < r.end }
      if cuts.isEmpty {
        out.append(r)
        continue
      }
      var cur = r.start
      for c in cuts + [r.end] {
        let piece = sub(s, cur, c)
        if piece.contains(where: { $0.isLetter || $0.isNumber }) {
          let lead = piece.prefix { $0.isWhitespace }.utf16.count
          out.append(Sentence(start: cur + lead, text: piece.trimmed))
        }
        cur = c
      }
    }
    return out
  }

  /// 整段都在引號內才算對話
  static func span(_ content: String, _ start: Int, _ end: Int) -> DialogueSpan? { of(content).first { $0.start <= start && end <= $0.end } }

  /// 本章出現的角色與台詞句數（多的在前）
  static func characters(_ content: String) -> [(name: String, count: Int)] {
    var order: [String] = [], n: [String: Int] = [:]
    for d in of(content) {
      guard let s = d.speaker else { continue }
      if n[s] == nil { order.append(s) }
      n[s, default: 0] += 1
    }
    return order.enumerated().sorted { (-n[$0.element]!, $0.offset) < (-n[$1.element]!, $1.offset) }.map { ($0.element, n[$0.element]!) }
  }

  /// 粗估性別：名字後面同一句裡接「她」或「他」的次數
  static func guessGender(_ content: String, _ name: String) -> VoiceGender {
    var he = 0, she = 0
    for part in content.components(separatedBy: name).dropFirst() {
      let seg = part.prefix(24).prefix { !"。！？\n".contains($0) }
      if seg.contains("她") { she += 1 }
      if seg.contains("他") { he += 1 }
    }
    if she >= 2, she > he * 2 { return .female }
    if he >= 2, he > she * 2 { return .male }
    return .unknown
  }
}
