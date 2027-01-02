import Foundation
import NaturalLanguage

/// 用系統的斷詞找題材詞：要剛好落在詞的邊界才算，「大明星」裡沒有「大明」，「中原神話」裡沒有「原神」
enum Words {
  /// 接在題材後面還是同一個意思：修仙者、末世文
  private static let tails = Set("者流文系向类型风".utf16)

  /// 每個詞的開頭與結尾（UTF-16 位置）
  static func cuts(_ s: String) -> Set<Int> {
    let t = NLTokenizer(unit: .word)
    t.setLanguage(.simplifiedChinese)
    t.string = s
    var out: Set<Int> = [0, s.utf16.count]
    t.enumerateTokens(in: s.startIndex..<s.endIndex) { r, _ in
      out.insert(r.lowerBound.utf16Offset(in: s))
      out.insert(r.upperBound.utf16Offset(in: s))
      return true
    }
    return out
  }
  static func fits(_ s: [UInt16], _ cuts: Set<Int>, _ from: Int, _ to: Int) -> Bool {
    if !cuts.contains(from) { return false }
    if cuts.contains(to) { return true }
    // 整個在同一個詞裡，後面只多一個「者、文」
    return to < s.count && tails.contains(s[to]) && cuts.contains(to + 1) && !(from + 1..<to).contains(where: cuts.contains)
  }
  /// 每個詞出現幾次。[text] 要先轉成簡體，標點留著
  static func count(_ text: String, _ words: [String]) -> [String: Int] {
    let may = words.filter(text.contains)
    if may.isEmpty { return [:] }
    var out: [String: Int] = [:]
    for s in text.splitting("[\\s\\p{P}\\p{S}]+") {
      let l = may.filter(s.contains)
      if l.isEmpty { continue }
      let c = cuts(s), u = Array(s.utf16), n = s as NSString
      for w in l {
        var at = n.range(of: w)
        while at.location != NSNotFound {
          let end = at.location + at.length
          if fits(u, c, at.location, end) { out[w, default: 0] += 1 }
          at = n.range(of: w, options: [], range: NSRange(location: end, length: n.length - end))
        }
      }
    }
    return out
  }
}
