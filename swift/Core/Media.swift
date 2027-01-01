import Foundation

/// 有聲書、影片：從書源正文規則的結果找出播放網址
enum MediaURL {
  /// 支援「網址,{選項}」、相對網址、夾在文字或 HTML 裡的網址
  static func resolve(_ raw: String, _ base: String) throws -> (url: String, headers: [String: String]) {
    let t = raw.trimmed.replacingOccurrences(of: "\\/", with: "/"), s = t as NSString
    var h: [String: String] = [:], u = ""
    // 拿到整頁網頁時只認影音檔，不要抓到樣式表
    let page = t.matches("<(html|head|body|script|meta)[\\s>]", .caseInsensitive), any = "https?://[^\\s\"'<>]+"
    let media = Rx.make("(?:https?:)?//[^\\s\"'<>\\\\]+?\\.(?:mp3|m4a|m4s|aac|flac|ogg|wav|mp4|m3u8|mkv)(?:\\?[^\\s\"'<>]*)?(?![\\w])", .caseInsensitive)
    if page {
      guard let m = media?.firstMatch(in: t, range: t.fullRange) else { throw AppError("網頁裡沒有找到播放網址") }
      u = s.substring(with: m.range).replacingOccurrences(of: "&amp;", with: "&")
      if u.hasPrefix("//") { u = "https:" + u }
    } else if let m = Rx.make(any)?.firstMatch(in: t, range: t.fullRange) {
      u = s.substring(with: m.range)
      var at = -1
      if let r = u.range(of: ",{") {
        at = m.range.location + u[..<r.lowerBound].utf16.count
        u = String(u[..<r.lowerBound])
      } else if s.substring(from: NSMaxRange(m.range)).hasPrefix(",{") { at = NSMaxRange(m.range) }
      let end = s.range(of: "}", options: .backwards).location
      if at >= 0, end != NSNotFound, end > at, let j = JSON.lenient(s.substring(with: NSRange(location: at + 1, length: end - at))) as? [String: Any] {
        let hs = (j["headers"] as? [String: Any]) ?? (j["headers"] as? String).flatMap { JSON.lenient($0) as? [String: Any] } ?? [:]
        h = hs.mapValues { JSON.text($0) }
      }
      u = u.removing("[，。,;；)）\\]]+$").replacingOccurrences(of: "&amp;", with: "&")
    } else {
      u = t.components(separatedBy: "\n").map(\.trimmed).first { !$0.isEmpty } ?? ""
      if let r = u.range(of: ",{"), r.lowerBound > u.startIndex { u = String(u[..<r.lowerBound]) }
      if u.hasPrefix("//") { u = "https:" + u }
      if !u.isEmpty, base.hasPrefix("http"), u.hasPrefix("/") { u = URLText.absolute(base, u) }
    }
    guard u.hasPrefix("http") else { throw AppError("書源回傳的不是播放網址：\(t.prefix(80))") }
    return (URLText.encodeFull(u), h)
  }

  private static let audio = "^https?://[^\\s]+\\.(mp3|m4a|m4s|aac|flac|ogg|mp4|m3u8)(\\?[^\\s]*)?$"
  private static let tapPlay = "(function(){var l=document.querySelectorAll('audio,video');for(var i=0;i<l.length;i++)l[i].play();var b=document.querySelector('[class*=play-btn],[class*=playbtn],[class*=btn-play],#play,.play');if(b)b.click();})()"

  /// 每次都重新向書源要（簽名常常有時效），失敗才用上次存的
  static func load(_ b: Book, _ s: BookSource?, _ l: [BookChapter], _ i: Int, _ log: @escaping @Sendable (String) -> Void) async throws -> (url: String, headers: [String: String]) {
    if b.origin == WebVideo.origin { return try resolve(l[i].url, b.bookUrl) }
    let ch = l[i], file = ChapterStore.bookDir(b).appendingPathComponent(ch.url.md5 + ".txt")
    var raw = "", err: Error?
    if let s { do { raw = try await WebBook(s, on: .reader).raw(ch, book: b) } catch {
      err = error
      log("向書源取得內容失敗：\(error.localizedDescription)")
    } }
    if raw.trimmed.isEmpty {
      for x in Log.all.suffix(8) { log(x) }
      // 書源沒算出來：開那一章的網頁，聽它自己要播什麼
      let page = AnalyzedURL.splitOptions(ch.url)?.0 ?? ch.url
      if let s, page.hasPrefix("http") {
        log("書源沒給網址，改開網頁找")
        let v = await host.webView(nil, page, ["User-Agent": HTTP.userAgent].merging(s.headers) { $1 }, tapPlay, audio)
        if let v, v.hasPrefix("http"), v.matches(audio, .caseInsensitive) { raw = v }
      }
    }
    if raw.trimmed.isEmpty { raw = (try? String(contentsOf: file, encoding: .utf8)) ?? "" }
    if raw.trimmed.isEmpty {
      throw err ?? AppError(s == nil ? "找不到書源" : "書源沒有回傳播放網址")
    }
    log("書源回傳：\(raw.prefix(300))")
    var (u, h) = try resolve(raw, ch.url.hasPrefix("http") ? ch.url : s?.url ?? "")
    log("播放網址：\(u)")
    try? u.write(to: file, atomically: true, encoding: .utf8)
    h = (s?.headers ?? [:]).merging(h) { $1 }
    let c = CookieStore.shared.get(u)
    if !c.isEmpty, !h.keys.contains(where: { $0.lowercased() == "cookie" }) { h["Cookie"] = c }
    return (u, h)
  }
}
