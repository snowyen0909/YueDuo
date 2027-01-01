import Foundation
import SwiftSoup

/// 網頁漫畫：從漫畫網頁找出一話的圖，不需要書源。圖片被加密或打亂的網站看不出來
enum WebManga {
  private static let attrs = ["data-original", "data-src", "data-lazy-src", "data-lazyload", "data-lazy", "data-url", "data-echo", "data-cfsrc", "data-aload", "data-ks-lazyload", "zoomfile", "file", "src"]
  private static let blank = "(loading|placeholder|blank|spacer|lazy|grey|gray|pixel|default)[\\w-]*\\.(gif|png|jpe?g|svg|webp)|^data:|^about:"
  private static let junk = "logo|icon|avatar|banner|qrcode|ewm|sprite|button|/ads?[/_.-]|advert|emoji|face|captcha|\\.svg(\\?|$)"

  private static func attr(_ e: Element, _ k: String) -> String { ((try? e.attr(k)) ?? "").trimmed }
  private static func picture(_ e: Element, _ base: String) -> String? {
    for k in attrs {
      let v = attr(e, k)
      if v.isEmpty || v.matches(blank, .caseInsensitive) { continue }
      let u = URLText.absolute(base, v)
      if u.hasPrefix("http") { return u }
    }
    let set = attr(e, "srcset").components(separatedBy: ",").last?.trimmed.components(separatedBy: " ").first ?? ""
    return set.isEmpty ? nil : filled(URLText.absolute(base, set)).flatMap { $0.hasPrefix("http") ? $0 : nil }
  }

  /// 同一個容器裡最多圖的那一組；每張都連到不同網頁的是縮圖列表，不算
  static func images(_ body: String, _ url: String) -> [String] {
    guard let doc = try? HTMLText.parse(body) else { return [] }
    struct Hit { var url: String, up: [ObjectIdentifier], href: String }
    var hits: [Hit] = [], count: [ObjectIdentifier: Int] = [:], seen = Set<String>()
    for e in (try? doc.select("img, amp-img").array()) ?? [] {
      guard let u = picture(e, url), !u.matches(junk, .caseInsensitive), seen.insert(u).inserted else { continue }
      if let w = Int(attr(e, "width").removing("px$")), w > 0, w < 200 { continue }
      var up: [ObjectIdentifier] = [], href = "", p = e.parent()
      while let x = p {
        up.append(ObjectIdentifier(x))
        if href.isEmpty, x.tagName() == "a" { href = attr(x, "href") }
        p = x.parent()
      }
      for x in up { count[x, default: 0] += 1 }
      hits.append(Hit(url: u, up: up, href: href))
    }
    var best: [Hit] = []
    for box in Set(hits.compactMap { h in h.up.first { count[$0]! >= 3 } }) {
      let g = hits.filter { h in h.up.first { count[$0]! >= 3 } == box }
      let to = Set(g.map(\.href).filter { !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix("javascript") && !$0.matches("\\.(jpe?g|png|webp|gif|avif)(\\?|$)", .caseInsensitive) })
      if to.count * 2 > g.count { continue }
      if g.count > best.count { best = g }
    }
    if best.count >= 3 { return best.map(\.url) }
    let js = scripted(doc, url)
    if js.count >= 4 { return js }
    return []
  }
  /// 寫在 script 裡的圖片清單
  private static func scripted(_ doc: Document, _ url: String) -> [String] {
    let t = ((try? doc.select("script").array()) ?? []).map { $0.data() }.joined(separator: "\n").replacingOccurrences(of: "\\/", with: "/").replacingOccurrences(of: "\\u002F", with: "/")
    guard let rx = Rx.make("(?:https?:)?//[^\\s\"'\\\\<>,]+?\\.(?:jpe?g|png|webp|avif)(?:\\?[^\\s\"'\\\\<>]*)?(?=[\"'\\\\])", .caseInsensitive) else { return [] }
    var groups: [String: [String]] = [:], seen = Set<String>()
    for m in rx.matches(in: t, range: t.fullRange) {
      var u = t.ns.substring(with: m.range)
      if u.hasPrefix("//") { u = "https:" + u }
      if u.matches(junk, .caseInsensitive) || !seen.insert(u).inserted { continue }
      groups[u.components(separatedBy: "?")[0].removing("/[^/]*$"), default: []].append(u)
    }
    return groups.values.max { $0.count < $1.count } ?? []
  }
  /// 一頁一張、按下一頁看的網站：頁面裡最主要的那張
  private static func single(_ body: String, _ url: String) -> String? {
    guard let doc = try? HTMLText.parse(body) else { return nil }
    for q in ["#images img", "#image", "#mangaFile", "#comic img", "#content img", ".comic img", "[class*=manga] img", "[class*=comic] img", "[class*=chapter] img", "[class*=reader] img", "main img", "td img"] {
      if let e = try? doc.select(q).first(), let u = picture(e, url), !u.matches(junk, .caseInsensitive) { return u }
    }
    return nil
  }

  /// 這一頁是不是漫畫：圖多、字少
  static func looks(_ body: String, _ page: WebPage) -> Bool {
    let n = images(body, page.url).count
    if n >= 3 { return page.text.count < n * 60 + 200 }
    return page.nextIsPage && page.text.count < 120 && single(body, page.url) != nil
  }
  /// 目錄上多半是「話、卷」的是漫畫
  static func looks(_ l: [BookChapter]) -> Bool { l.filter { $0.title.matches("[\\d零〇一二三四五六七八九十百]\\s*[话話卷]|[单單][行话話]本|chapter\\s*\\d", .caseInsensitive) }.count * 2 > l.count }

  private static func read(_ u: String) async throws -> String {
    let h = try await WebReader.fetch(u)
    if !images(h, u).isEmpty || single(h, u) != nil { return h }
    // 圖片是網頁腳本放進去的：開起來再看一次
    return await host.webView(nil, u, ["User-Agent": HTTP.userAgent], "document.documentElement.outerHTML", nil) ?? h
  }
  /// 一話的圖，一行一張
  static func chapter(_ c: BookChapter, html: String? = nil) async throws -> String {
    var at = c.url, h = if let html { html } else { try await read(at) }, out: [ImageRef] = [], seen: Set = [at], have = Set<String>()
    for n in 0..<120 {
      let l = images(h, at), some = l.isEmpty ? single(h, at).map { [$0] } ?? [] : l
      for u in some where have.insert(u).inserted { out.append(ImageRef(url: u, headers: ["Referer": at])) }
      let p = WebReader.analyze(h, at)
      guard !some.isEmpty, p.nextIsPage, let next = p.next, seen.insert(next).inserted else { break }
      if n > 0 || html != nil { try Task.checkCancellation() }
      guard let more = try? await read(next) else { break }
      (at, h) = (next, more)
    }
    if out.isEmpty { throw AppError("這一頁找不到漫畫圖片") }
    return out.map(\.line).joined(separator: "\n")
  }
  /// 沒有目錄時接下一話
  static func extend(_ l: [BookChapter]) async -> BookChapter? {
    guard let last = l.last else { return nil }
    var at = last.url, seen: Set = [at]
    for _ in 0..<120 {
      guard let h = try? await WebReader.fetch(at) else { return nil }
      let p = WebReader.analyze(h, at)
      guard let n = p.next, seen.insert(n).inserted else { return nil }
      if p.nextIsPage {
        at = n
        continue
      }
      guard !l.contains(where: { $0.url == n }), let q = try? await read(n) else { return nil }
      let np = WebReader.analyze(q, n)
      return looks(q, np) ? BookChapter(title: np.title.isEmpty ? "第 \(l.count + 1) 話" : np.title, url: n, index: l.count) : nil
    }
    return nil
  }
}
