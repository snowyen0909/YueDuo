import Foundation

enum ChapterText {
  /// 正文第一段就是章節標題時不重複顯示；回傳略過了幾個字
  static func withoutTitle(_ b: [Block], _ t: String, _ raw: Bool) -> ([Block], Int) {
    if case .text(let f)? = b.first, !t.isEmpty, f.removing("\\s") == t.removing("\\s") { return (Array(b.dropFirst()), f.utf16.count + (raw ? 1 : 3)) }
    return (b, 0)
  }

  /// 朗讀用的一章：淨化、簡繁都和閱讀頁相同，位置就是進度的算法
  static func spoken(_ b: Book, _ s: BookSource?, _ list: [BookChapter], _ i: Int) async throws -> String {
    let blocks = try await ChapterStore.shared.content(b, s, list, i, on: .preload)
    let raw = b.isLocal && !LocalBook.isEPUB(b), cv = ChineseConvert.mode
    return await Task.detached(priority: .userInitiated) {
      let (body, skipped) = withoutTitle(ReplaceRules.content(b, blocks, raw: raw), ReplaceRules.title(b, list[i].title), raw)
      let text = cv.isEmpty ? body : body.map { x in if case .text(let t) = x { return .text(ChineseConvert.shared.convert(t, cv)) } else { return x } }
      return Typesetter.spoken(text, extBase: skipped, raw: raw)
    }.value
  }
}
