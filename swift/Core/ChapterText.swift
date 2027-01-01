import Foundation

enum ChapterText {
  /// 正文第一段就是章節標題時不重複顯示；回傳略過了幾個字
  static func withoutTitle(_ b: [Block], _ t: String, _ raw: Bool) -> ([Block], Int) {
    if case .text(let f)? = b.first, !t.isEmpty, f.removing("\\s") == t.removing("\\s") { return (Array(b.dropFirst()), f.utf16.count + (raw ? 1 : 3)) }
    return (b, 0)
  }

  /// 排好要顯示的一章：淨化、翻譯、簡繁
  struct Ready: Sendable {
    var title = "", blocks: [Block] = [], skipped = 0
    /// 對照模式裡是原文的那幾段
    var old = Set<Int>()
    /// 要拿去翻譯的段落；已經翻好或不用翻是空的
    var todo: [String] = []
    var translated = false, foreign = false
  }
  static func ready(_ b: Book, _ ch: BookChapter, _ blocks: [Block], raw: Bool, convert cv: String, original: Bool = false) -> Ready {
    var r = Ready()
    let title = ReplaceRules.title(b, ch.title)
    (r.blocks, r.skipped) = withoutTitle(ReplaceRules.content(b, blocks, raw: raw), title, raw)
    r.title = b.origin == WebReader.origin ? WebReader.displayTitle(title) : title
    let src = NovelTrans.source(r.blocks)
    r.foreign = NovelTrans.foreign(src)
    if r.foreign, !original, NovelTrans.on(b) {
      if let t = NovelTrans.cached(b, ch, src) {
        (r.blocks, r.old) = NovelTrans.apply(r.blocks, t, both: NovelTrans.both, raw: raw)
        if !t.title.isEmpty { r.title = t.title }
        r.translated = true
      } else { r.todo = src }
    }
    if !cv.isEmpty {
      let old = r.old
      r.blocks = r.blocks.enumerated().map { i, x in if case .text(let t) = x, !old.contains(i) { return .text(ChineseConvert.shared.convert(t, cv)) } else { return x } }
      r.title = ChineseConvert.shared.convert(r.title, cv)
    }
    return r
  }

  /// 朗讀用的一章：淨化、翻譯、簡繁都和閱讀頁相同，位置就是進度的算法。[translate]：還沒翻的先翻好
  static func spoken(_ b: Book, _ s: BookSource?, _ list: [BookChapter], _ i: Int, translate: Bool = false) async throws -> String {
    let blocks = try await ChapterStore.shared.content(b, s, list, i, on: .preload)
    let raw = b.isLocal && !LocalBook.isEPUB(b), cv = ChineseConvert.mode
    func make() async -> Ready { await Task.detached(priority: .userInitiated) { ready(b, list[i], blocks, raw: raw, convert: cv) }.value }
    var r = await make()
    if translate, !r.todo.isEmpty, (try? await NovelTrans.run(b, list[i], r.todo)) != nil { r = await make() }
    // 對照時只唸譯文，原文換成一樣長的空白，位置才不會跑掉
    let text = r.blocks.enumerated().map { k, x in if r.old.contains(k), case .text(let t) = x { return Block.text(String(repeating: " ", count: ParaComments.mask(t).utf16.count)) } else { return x } }
    return Typesetter.spoken(text, extBase: r.skipped, raw: raw)
  }
}
