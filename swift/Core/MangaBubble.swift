import CoreGraphics
import Foundation
import ImageIO
import NaturalLanguage

/// 偵測到的氣泡、氣泡裡的字、氣泡外的字；座標是佔整頁的比例
struct MangaFind: Equatable, Sendable {
  enum Kind: Int, Sendable { case bubble, text, free }
  var kind: Kind, box: MangaBox, score: Double
  init(_ k: Kind, _ b: MangaBox, _ s: Double) { (kind, box, score) = (k, b, s) }
}

extension MangaBox {
  var area: Double { w * h }
  func holds(_ x: Double, _ y: Double, _ k: Double = 0) -> Bool { x >= self.x - w * k && x <= right + w * k && y >= self.y - h * k && y <= bottom + h * k }
  func overlap(_ b: MangaBox) -> Double { max(0, min(right, b.right) - max(x, b.x)) * max(0, min(bottom, b.bottom) - max(y, b.y)) }
  /// 兩框邊緣的距離
  func gap(_ b: MangaBox) -> (x: Double, y: Double) { (max(0, x - b.right, b.x - right), max(0, y - b.bottom, b.y - bottom)) }
  func grow(_ dx: Double, _ dy: Double) -> MangaBox {
    let a = max(x - dx, 0), b = max(y - dy, 0)
    return MangaBox(text: text, x: a, y: b, w: min(right + dx, 1) - a, h: min(bottom + dy, 1) - b, vertical: vertical)
  }
  func union(_ b: MangaBox) -> MangaBox {
    let x0 = min(x, b.x), y0 = min(y, b.y)
    return MangaBox(text: text, x: x0, y: y0, w: max(right, b.right) - x0, h: max(bottom, b.bottom) - y0, vertical: vertical)
  }
}

// MARK: - 字分進氣泡

enum MangaGroup {
  /// 重疊很多的只留分數高的；大氣泡包著小氣泡時兩個都留
  static func clean(_ l: [MangaFind]) -> [MangaFind] {
    var out: [MangaFind] = []
    for a in l.sorted(by: { $0.score > $1.score }) {
      let same = out.contains { b -> Bool in
        if (a.kind == .bubble) != (b.kind == .bubble) { return false }
        let i: Double = a.box.overlap(b.box), all: Double = a.box.area + b.box.area - i, small: Double = min(a.box.area, b.box.area)
        return i > all * 0.55 || (a.kind != .bubble && i > small * 0.8)
      }
      if !same { out.append(a) }
    }
    return out
  }
  struct Item: Equatable, Sendable {
    var box: MangaBox
    /// 所在的氣泡；nil 是沒找到
    var bubble: MangaBox?
    /// 確定在氣泡外面
    var free = false
  }
  static func bubble(_ x: Double, _ y: Double, _ finds: [MangaFind]) -> MangaBox? { finds.filter { $0.kind == .bubble && $0.box.holds(x, y) }.min { $0.box.area < $1.box.area }?.box }

  /// 辨識出來的一行行字照氣泡分組；不在任何氣泡裡的照原本的距離合併
  static func items(_ lines: [MangaBox], _ finds: [MangaFind], source: String, aspect: Double) -> [Item] {
    let f = clean(finds), text = f.filter { $0.kind != .bubble }
    let good = lines.filter { !$0.text.trimmed.isEmpty && $0.w > 0.003 && $0.h > 0.0015 }
    let k = max(aspect / 1.5, 1)
    var groups: [String: [MangaBox]] = [:], order: [String] = [], rest: [MangaBox] = [], info: [String: (MangaBox?, Bool)] = [:]
    for b in good {
      var key = "", home: (MangaBox?, Bool) = (nil, false)
      if let i = text.indices.filter({ text[$0].box.holds(b.cx, b.cy, 0.04) }).min(by: { text[$0].box.area < text[$1].box.area }) {
        let t = text[i].box, o = bubble(t.cx, t.cy, f)
        (key, home) = ("t\(i)", (o, o == nil && text[i].kind == .free))
      } else if let o = bubble(b.cx, b.cy, f) { (key, home) = ("b\(o.x),\(o.y),\(o.w)", (o, false)) }
      if key.isEmpty {
        rest.append(b)
        continue
      }
      if groups[key] == nil {
        order.append(key)
        info[key] = home
      }
      groups[key, default: []].append(b)
    }
    // 條漫先換算成一般頁面的比例，直排橫排才看得準
    func tall(_ b: MangaBox, _ k: Double) -> MangaBox { MangaBox(text: b.text, x: b.x, y: b.y * k, w: b.w, h: b.h * k, vertical: b.vertical) }
    var out = order.compactMap { n in MangaTrans.join(groups[n]!.map { tall($0, k) }, source: source).map { Item(box: tall($0, 1 / k), bubble: info[n]!.0, free: info[n]!.1) } }
    out += MangaTrans.merge(rest, source: source, aspect: aspect).map { Item(box: $0) }
    return sort(out, source: source)
  }
  static func sort(_ l: [Item], source: String) -> [Item] {
    let o = MangaTrans.order(l.map(\.box), japanese: source == "ja" || l.contains { $0.box.text.matches("[\\u3040-\\u30ff]") })
    var left = l
    return o.compactMap { b in left.firstIndex { $0.box == b }.map { left.remove(at: $0) } }
  }

  // MARK: 一句話拆在兩格

  private static let hang = ["けど", "けれど", "のに", "から", "ので", "なら", "たら", "って", "でも", "して", "は", "が", "を", "に", "と", "で", "も", "の", "는데", "지만", "면서", "니까", "해서", "려고", "다가", "은", "는", "이", "가", "을", "를"]
  private static let glue = Set(["and", "but", "so", "or", "because", "that", "if", "when", "to", "of", "with", "for", "the", "a", "my", "your", "is", "are"])
  static func unfinished(_ s: String) -> Bool {
    let t = s.trimmed
    if t.count < 2 { return false }
    if t.matches("[,，、—–\\-~～]$|(\\.\\.\\.|…)$") { return true }
    if t.matches("[.!?。！？」』”\"）)♪♥]$") { return false }
    if let w = t.components(separatedBy: " ").last?.lowercased(), glue.contains(w) { return true }
    return hang.contains(where: t.hasSuffix)
  }
  /// 哪一格要接著下一格一起翻；回傳每組的編號
  static func pairs(_ l: [Item]) -> [[Int]] {
    var out: [[Int]] = [], i = 0
    while i < l.count {
      if i + 1 < l.count, !l[i].free, !l[i + 1].free, l[i].box.text.count + l[i + 1].box.text.count <= 120, unfinished(l[i].box.text) {
        let a = l[i].bubble ?? l[i].box, b = l[i + 1].bubble ?? l[i + 1].box, g = a.gap(b)
        if g.x <= max(a.w, b.w) * 0.6, g.y <= max(a.h, b.h) * 0.6 {
          out.append([i, i + 1])
          i += 2
          continue
        }
      }
      out.append([i])
      i += 1
    }
    return out
  }
  static func join(_ a: String, _ b: String) -> String {
    let c = a.trimmed, d = b.trimmed.removing("^(\\.{2,}|…+|[—–-]+)\\s*")
    return c.matches("[\\u3040-\\u30ff\\u3400-\\u9fff]$") || c.matches("[，、…]$") ? c + d : c + " " + d
  }
  /// 照原文長短切回兩格，盡量切在標點後面
  static func split(_ t: String, _ a: Int, _ b: Int) -> (String, String) {
    let c = Array(t.trimmed)
    if c.count < 4 { return (String(c), "") }
    let part: Double = Double(max(a, 1)) / Double(max(a, 1) + max(b, 1)), at = min(max(Int((Double(c.count) * part).rounded()), 1), c.count - 1), far = max(3, c.count / 4)
    let mark = Set("，、。！？…—；,.!?; ")
    // 沒有標點就切在詞的邊界，不把一個詞切開
    let s = String(c), cuts = Set(MangaLayout.pieces(s).reduce(into: [0]) { $0.append($0.last! + $1.count) })
    func near(_ f: (Int) -> Bool) -> Int? { (1..<c.count).filter { abs($0 - at) <= far && f($0) }.min { abs($0 - at) < abs($1 - at) } }
    let k = near { mark.contains(c[$0 - 1]) && !mark.contains(c[$0]) } ?? near(cuts.contains) ?? at
    return (String(c[..<k]).trimmed, String(c[k...]).trimmed)
  }
}

// MARK: - 氣泡形狀、擦字

/// 一塊縮小過的圖
private struct Tile {
  let w: Int, h: Int, x0: Int, y0: Int, x1: Int, y1: Int
  /// 0～255 的 R、G、B
  var c: [Float]
  var sx: Double { Double(w) / Double(x1 - x0) }
  var sy: Double { Double(h) / Double(y1 - y0) }

  init?(_ p: MangaTrans.Pixels, _ b: MangaBox, _ side: Int) {
    let pw = Double(p.width), ph = Double(p.height)
    x0 = min(max(Int(b.x * pw), 0), p.width - 1)
    y0 = min(max(Int(b.y * ph), 0), p.height - 1)
    x1 = min(max(Int((b.right * pw).rounded(.up)), x0 + 1), p.width)
    y1 = min(max(Int((b.bottom * ph).rounded(.up)), y0 + 1), p.height)
    let fw = x1 - x0, fh = y1 - y0
    if fw < 8 || fh < 8 { return nil }
    let k = min(1, Double(side) / Double(max(fw, fh)))
    w = max(Int((Double(fw) * k).rounded()), 8)
    h = max(Int((Double(fh) * k).rounded()), 8)
    c = [Float](repeating: 0, count: w * h * 3)
    for y in 0..<h {
      let a = y0 + y * fh / h, z = max(y0 + (y + 1) * fh / h, a + 1)
      for x in 0..<w {
        let l = x0 + x * fw / w, r = max(x0 + (x + 1) * fw / w, l + 1)
        var s0 = 0, s1 = 0, s2 = 0
        for yy in a..<z {
          for xx in l..<r {
            let o = (yy * p.width + xx) * 4
            s0 += Int(p.data[o])
            s1 += Int(p.data[o + 1])
            s2 += Int(p.data[o + 2])
          }
        }
        let n = Float((z - a) * (r - l)), o = (y * w + x) * 3
        c[o] = Float(s0) / n
        c[o + 1] = Float(s1) / n
        c[o + 2] = Float(s2) / n
      }
    }
  }
}

enum MangaPaint {
  struct Shape: Sendable {
    /// 氣泡裡面的輪廓，x、y 交錯，佔整頁的比例；空的是找不到，改蓋圓角方塊
    var points: [Double], bg: UInt32
  }
  static func rgb(_ r: Float, _ g: Float, _ b: Float) -> UInt32 { 0xFF00_0000 | UInt32(min(max(r, 0), 255)) << 16 | UInt32(min(max(g, 0), 255)) << 8 | UInt32(min(max(b, 0), 255)) }
  static func light(_ c: UInt32) -> Double { (0.299 * Double(c >> 16 & 255) + 0.587 * Double(c >> 8 & 255) + 0.114 * Double(c & 255)) / 255 }

  /// 從字旁邊的底色往外填，碰到框線就停；底色不是單色回傳 nil
  static func shape(_ p: MangaTrans.Pixels, _ text: MangaBox, _ bubble: MangaBox?) -> Shape? {
    let a = shape(p, text, bubble, 0.6)
    // 不知道氣泡多大：先看附近，不夠再看遠一點
    return bubble == nil && a?.points.isEmpty == true ? shape(p, text, nil, 1.8) : a
  }
  private static func shape(_ p: MangaTrans.Pixels, _ text: MangaBox, _ bubble: MangaBox?, _ wide: Double) -> Shape? {
    let pw = Double(p.width), ph = Double(p.height)
    let area: MangaBox
    if let b = bubble {
      let m = max(3, min(b.w * pw, b.h * ph) * 0.04)
      area = b.union(text).grow(m / pw, m / ph)
    } else {
      let m = min(text.w * pw, text.h * ph) * wide
      area = text.grow(m / pw, m / ph)
    }
    guard let t = Tile(p, area, 200) else { return nil }
    let w = t.w, h = t.h
    func cx(_ v: Double) -> Int { min(max(Int(((v * pw - Double(t.x0)) * t.sx).rounded()), 0), w - 1) }
    func cy(_ v: Double) -> Int { min(max(Int(((v * ph - Double(t.y0)) * t.sy).rounded()), 0), h - 1) }
    let l = cx(text.x), r = cx(text.right), a = cy(text.y), z = cy(text.bottom)
    // 字框裡最多的顏色就是底色
    var bins: [Int: (n: Int, s: (Float, Float, Float))] = [:]
    for y in a...z {
      for x in l...r {
        let o = (y * w + x) * 3, k = Int(t.c[o]) / 24 | Int(t.c[o + 1]) / 24 << 4 | Int(t.c[o + 2]) / 24 << 8
        var b = bins[k] ?? (0, (0, 0, 0))
        b.n += 1
        b.s = (b.s.0 + t.c[o], b.s.1 + t.c[o + 1], b.s.2 + t.c[o + 2])
        bins[k] = b
      }
    }
    guard let top = bins.values.max(by: { $0.n < $1.n }) else { return nil }
    let n = Float(top.n), bg = (top.s.0 / n, top.s.1 / n, top.s.2 / n)
    var flat = [Bool](repeating: false, count: w * h)
    for i in 0..<(w * h) {
      let d0 = t.c[i * 3] - bg.0, d1 = t.c[i * 3 + 1] - bg.1, d2 = t.c[i * 3 + 2] - bg.2
      flat[i] = (d0 * d0 + d1 * d1 + d2 * d2) / 3 <= 46 * 46
    }
    var inside = [Bool](repeating: false, count: w * h), queue: [Int] = [], same = 0
    for y in a...z { for x in l...r where flat[y * w + x] { same += 1; inside[y * w + x] = true; queue.append(y * w + x) } }
    if Double(same) < Double((r - l + 1) * (z - a + 1)) * 0.45 { return nil }
    spread(&inside, &queue, w, h) { flat[$0] }
    let color = rgb(bg.0, bg.1, bg.2), none = Shape(points: [], bg: light(color) > 0.97 ? 0xFFFF_FFFF : color)
    var edge = 0
    for x in 0..<w { edge += (inside[x] ? 1 : 0) + (inside[(h - 1) * w + x] ? 1 : 0) }
    for y in 0..<h { edge += (inside[y * w] ? 1 : 0) + (inside[y * w + w - 1] ? 1 : 0) }
    // 框線沒有封閉，顏色流到外面去了
    if Double(edge) > Double(2 * (w + h)) * 0.3 { return none }
    // 外面走不到的洞（字的筆畫）都算裡面
    var outside = [Bool](repeating: false, count: w * h)
    for x in 0..<w { for i in [x, (h - 1) * w + x] where !inside[i] && !outside[i] { outside[i] = true; queue.append(i) } }
    for y in 0..<h { for i in [y * w, y * w + w - 1] where !inside[i] && !outside[i] { outside[i] = true; queue.append(i) } }
    spread(&outside, &queue, w, h) { !inside[$0] }
    var full = [Bool](repeating: false, count: w * h)
    // 半透明的氣泡會流到旁邊：不超過偵測到的範圍（橢圓角），但字一定要蓋到
    var e: (x: Double, y: Double, w: Double, h: Double)?
    if let b = bubble {
      let l = Double(cx(b.x)), r = Double(cx(b.right)), t = Double(cy(b.y)), d = Double(cy(b.bottom))
      e = ((l + r) / 2, (t + d) / 2, (r - l) * 0.52, (d - t) * 0.52)
    }
    for y in 1..<(h - 1) {
      for x in 1..<(w - 1) {
        let i = y * w + x
        // 內縮一點，框線完整留著
        if outside[i] || outside[i - 1] || outside[i + 1] || outside[i - w] || outside[i + w] { continue }
        if let e, !(l...r).contains(x) || !(a...z).contains(y) {
          let u = abs(Double(x) - e.x) / max(e.w, 1), v = abs(Double(y) - e.y) / max(e.h, 1)
          if u * u * u + v * v * v > 1 { continue }
        }
        full[i] = true
      }
    }
    let c = contour(full, w, h)
    if c.count < 6 { return none }
    var pts: [Double] = []
    for q in c {
      let px: Double = Double(t.x0) + (Double(q.0) + 0.5) / t.sx, py: Double = Double(t.y0) + (Double(q.1) + 0.5) / t.sy
      pts.append(px / pw)
      pts.append(py / ph)
    }
    return Shape(points: pts, bg: none.bg)
  }
  private static func spread(_ m: inout [Bool], _ q: inout [Int], _ w: Int, _ h: Int, _ ok: (Int) -> Bool) {
    while let i = q.popLast() {
      let x = i % w, y = i / w
      if x > 0, !m[i - 1], ok(i - 1) { m[i - 1] = true; q.append(i - 1) }
      if x + 1 < w, !m[i + 1], ok(i + 1) { m[i + 1] = true; q.append(i + 1) }
      if y > 0, !m[i - w], ok(i - w) { m[i - w] = true; q.append(i - w) }
      if y + 1 < h, !m[i + w], ok(i + w) { m[i + w] = true; q.append(i + w) }
    }
  }

  /// 最大一塊的外圍（順著邊走一圈），再簡化掉在同一條線上的點
  static func contour(_ m: [Bool], _ w: Int, _ h: Int) -> [(Int, Int)] {
    var seen = [Bool](repeating: false, count: w * h), best = 0, start = -1
    for i in 0..<(w * h) where m[i] && !seen[i] {
      var q = [i], n = 0
      seen[i] = true
      while let k = q.popLast() {
        n += 1
        let x = k % w, y = k / w
        func add(_ j: Int) {
          if !m[j] || seen[j] { return }
          seen[j] = true
          q.append(j)
        }
        if x > 0 { add(k - 1) }
        if x + 1 < w { add(k + 1) }
        if y > 0 { add(k - w) }
        if y + 1 < h { add(k + w) }
      }
      if n > best { (best, start) = (n, i) }
    }
    if start < 0 || best < 12 { return [] }
    let step = [(1, 0), (1, 1), (0, 1), (-1, 1), (-1, 0), (-1, -1), (0, -1), (1, -1)]
    func on(_ x: Int, _ y: Int) -> Bool { x >= 0 && y >= 0 && x < w && y < h && m[y * w + x] }
    var x = start % w, y = start / w, d = 6, l: [(Int, Int)] = []
    let first = (x, y)
    for _ in 0..<(w * h * 2) {
      l.append((x, y))
      // 從來的方向往回轉兩格開始找，走的就是外緣
      var k = (d + 6) % 8, moved = false
      for _ in 0..<8 {
        if on(x + step[k].0, y + step[k].1) {
          x += step[k].0
          y += step[k].1
          d = k
          moved = true
          break
        }
        k = (k + 1) % 8
      }
      if !moved || (x, y) == first { break }
    }
    return thin(l)
  }
  private static func thin(_ l: [(Int, Int)]) -> [(Int, Int)] {
    if l.count < 8 { return l }
    // 分成兩半各自簡化，不然頭尾同一點算不出距離
    let far = l.indices.max { a, b in
      let p = (l[a].0 - l[0].0, l[a].1 - l[0].1), q = (l[b].0 - l[0].0, l[b].1 - l[0].1)
      return p.0 * p.0 + p.1 * p.1 < q.0 * q.0 + q.1 * q.1
    }!
    var keep = Set([0, far]), jobs = [(0, far), (far, l.count)]
    while let (a, b) = jobs.popLast() {
      let p = l[a], q = l[b % l.count], dx = Double(q.0 - p.0), dy = Double(q.1 - p.1), len = max((dx * dx + dy * dy).squareRoot(), 1e-6)
      var top = 0.8, at = -1
      for i in (a + 1)..<max(b, a + 1) {
        let v = abs(dx * Double(l[i].1 - p.1) - dy * Double(l[i].0 - p.0)) / len
        if v > top { (top, at) = (v, i) }
      }
      if at > 0 {
        keep.insert(at)
        jobs += [(a, at), (at, b)]
      }
    }
    return keep.sorted().map { l[$0] }
  }

  struct Patch: Sendable { var png: Data, box: MangaBox, dark: Bool }
  /// 氣泡外的字：只蓋掉筆畫和它的描邊，用旁邊的顏色補；回傳一張中間不透明的小圖
  static func erase(_ p: MangaTrans.Pixels, _ text: MangaBox) -> Patch? {
    let pw = Double(p.width), ph = Double(p.height), m = min(text.w * pw, text.h * ph) * 0.18
    guard let t = Tile(p, text.grow(m / pw, m / ph), 256) else { return nil }
    let w = t.w, h = t.h, n = w * h
    var dark = [Bool](repeating: false, count: n), pale = dark, nd = 0, np = 0
    for i in 0..<n {
      let v = 0.299 * t.c[i * 3] + 0.587 * t.c[i * 3 + 1] + 0.114 * t.c[i * 3 + 2]
      dark[i] = v < 70
      pale[i] = v > 225
      nd += dark[i] ? 1 : 0
      np += pale[i] ? 1 : 0
    }
    // 字是黑的，外面常有一圈白邊；暗的畫面反過來
    let black = Double(nd) >= Double(n) * 0.04 && !(nd > n / 2 && Double(np) >= Double(n) * 0.04), core = black ? dark : pale, halo = black ? pale : dark
    let near = grow(core, w, h, 3), wide = grow(core, w, h, 6)
    var ink = [Bool](repeating: false, count: n)
    for i in 0..<n { ink[i] = near[i] || (wide[i] && halo[i]) }
    ink = grow(ink, w, h, 1)
    let q = max(2, min(w, h) / 20)
    for y in 0..<h { for x in 0..<w where x < q || y < q || x >= w - q || y >= h - q { ink[y * w + x] = false } }
    if !ink.contains(true) { return nil }
    let paint = fill(t.c, ink, w, h), soft = blur(ink.map { $0 ? 1 : 0 }, w, h)
    var d = [UInt8](repeating: 0, count: n * 4)
    for i in 0..<n {
      let a = min(soft[i] * 1.6, 1)
      for k in 0..<3 { d[i * 4 + k] = UInt8(min(max(paint[i * 3 + k] * a, 0), 255)) }
      d[i * 4 + 3] = UInt8(a * 255)
    }
    guard let c = d.withUnsafeMutableBytes({ b in
      CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
    }) else { return nil }
    let out = NSMutableData()
    guard let to = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(to, c, nil)
    if !CGImageDestinationFinalize(to) { return nil }
    return Patch(png: out as Data, box: MangaBox(text: "", x: Double(t.x0) / pw, y: Double(t.y0) / ph, w: Double(t.x1 - t.x0) / pw, h: Double(t.y1 - t.y0) / ph), dark: black)
  }
  private static func grow(_ m: [Bool], _ w: Int, _ h: Int, _ r: Int) -> [Bool] {
    var a = m
    for y in 0..<h { for x in 0..<w where m[y * w + x] { for k in max(x - r, 0)...min(x + r, w - 1) { a[y * w + k] = true } } }
    var b = a
    for y in 0..<h { for x in 0..<w where a[y * w + x] { for k in max(y - r, 0)...min(y + r, h - 1) { b[k * w + x] = true } } }
    return b
  }
  private static func blur(_ m: [Float], _ w: Int, _ h: Int) -> [Float] {
    var o = m
    for y in 1..<(h - 1) {
      for x in 1..<(w - 1) {
        let i = y * w + x, a: Float = m[i - w] + m[i + w], b: Float = m[i - 1] + m[i + 1]
        o[i] = (a + b + m[i] * 2) / 6
      }
    }
    return o
  }
  /// 縮小再放大，把缺的地方從粗到細補起來
  private static func fill(_ c: [Float], _ hole: [Bool], _ w: Int, _ h: Int) -> [Float] {
    if w <= 2 || h <= 2 || !hole.contains(true) { return mean(c, hole) }
    let w2 = (w + 1) / 2, h2 = (h + 1) / 2
    var s = [Float](repeating: 0, count: w2 * h2 * 3), n = [Float](repeating: 0, count: w2 * h2)
    for y in 0..<h {
      for x in 0..<w where !hole[y * w + x] {
        let o = y / 2 * w2 + x / 2
        n[o] += 1
        for k in 0..<3 { s[o * 3 + k] += c[(y * w + x) * 3 + k] }
      }
    }
    for i in 0..<(w2 * h2) where n[i] > 0 { for k in 0..<3 { s[i * 3 + k] /= n[i] } }
    let low = fill(s, n.map { $0 == 0 }, w2, h2)
    var out = c
    for y in 0..<h {
      for x in 0..<w where hole[y * w + x] {
        let fx: Float = max((Float(x) - 0.5) / 2, 0), fy: Float = max((Float(y) - 0.5) / 2, 0)
        let x0 = min(Int(fx), w2 - 1), y0 = min(Int(fy), h2 - 1), x1 = min(x0 + 1, w2 - 1), y1 = min(y0 + 1, h2 - 1)
        let dx: Float = fx - Float(x0), dy: Float = fy - Float(y0), ia = (y0 * w2 + x0) * 3, ib = (y0 * w2 + x1) * 3, ic = (y1 * w2 + x0) * 3, id = (y1 * w2 + x1) * 3
        for k in 0..<3 {
          let a: Float = low[ia + k] * (1 - dx) + low[ib + k] * dx, b: Float = low[ic + k] * (1 - dx) + low[id + k] * dx
          out[(y * w + x) * 3 + k] = a * (1 - dy) + b * dy
        }
      }
    }
    return out
  }
  private static func mean(_ c: [Float], _ hole: [Bool]) -> [Float] {
    var s: [Float] = [0, 0, 0], n: Float = 0, o = c
    for i in hole.indices where !hole[i] {
      n += 1
      for k in 0..<3 { s[k] += c[i * 3 + k] }
    }
    for i in hole.indices where hole[i] { for k in 0..<3 { o[i * 3 + k] = n > 0 ? s[k] / n : 200 } }
    return o
  }
}

// MARK: - 直排轉橫排

/// 系統的辨識讀不到直排：把字一個個剪下來排成橫的再給它讀
enum MangaUpright {
  private static let row = 84, cell = 56, margin = 20
  struct Sheet { var image: CGImage, rows: [(box: Int, y0: Double, y1: Double)] }

  static func sheet(_ p: MangaTrans.Pixels, _ boxes: [MangaBox]) -> Sheet? {
    var all: [(box: Int, w: Int, d: [Float])] = []
    for (i, b) in boxes.enumerated() { for r in columns(p, b) { all.append((i, r.w, r.d)) } }
    guard let w = all.map(\.w).max() else { return nil }
    let step = row + 16, h = all.count * step
    var d = [UInt8](repeating: 255, count: w * h)
    for (k, r) in all.enumerated() { for y in 0..<row { for x in 0..<r.w { d[(k * step + y) * w + x] = UInt8(255 - min(max(r.d[y * r.w + x], 0), 1) * 255) } } }
    guard let c = d.withUnsafeMutableBytes({ b in CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)?.makeImage() }) else { return nil }
    return Sheet(image: c, rows: all.enumerated().map { k, r in (r.box, Double(k * step) / Double(h), Double(k * step + row) / Double(h)) })
  }
  /// 讀回來的每一行接成各自的氣泡
  static func texts(_ s: Sheet, _ l: [MangaBox], _ n: Int) -> [String] {
    var out = [String](repeating: "", count: n)
    for r in s.rows { out[r.box] += l.filter { $0.cy >= r.y0 && $0.cy < r.y1 }.sorted { $0.x < $1.x }.map { $0.text.removing("\\s+") }.joined() }
    return out
  }

  private static func columns(_ p: MangaTrans.Pixels, _ b: MangaBox) -> [(w: Int, d: [Float])] {
    guard let t = Tile(p, b.grow(3 / Double(p.width), 3 / Double(p.height)), 1200) else { return [] }
    let w = t.w, h = t.h, n = w * h
    var g = [Float](repeating: 0, count: n), bins = [Int](repeating: 0, count: 22)
    for i in 0..<n {
      g[i] = 0.299 * t.c[i * 3] + 0.587 * t.c[i * 3 + 1] + 0.114 * t.c[i * 3 + 2]
      bins[Int(g[i]) / 12] += 1
    }
    // 最多的亮度是底，離它越遠越像字
    let bg = Float(bins.firstIndex(of: bins.max()!)! * 12 + 6)
    var d = g.map { max(bg > 110 ? bg - $0 : $0 - bg, 0) }
    let top = max(d.sorted()[min(Int(Double(n) * 0.995), n - 1)], 40)
    for i in 0..<n { d[i] = min(d[i] / top, 1) }
    var ink = d.map { $0 > 0.45 }
    // 碰到邊的是框線或背景的線，不是字
    var q: [Int] = [], bad = [Bool](repeating: false, count: n)
    for x in 0..<w { q += [x, (h - 1) * w + x] }
    for y in 0..<h { q += [y * w, y * w + w - 1] }
    q = q.filter { ink[$0] }
    for i in q { bad[i] = true }
    while let i = q.popLast() {
      let x = i % w, y = i / w
      for yy in max(y - 1, 0)...min(y + 1, h - 1) { for xx in max(x - 1, 0)...min(x + 1, w - 1) where ink[yy * w + xx] && !bad[yy * w + xx] { bad[yy * w + xx] = true; q.append(yy * w + xx) } }
    }
    for i in 0..<n where bad[i] {
      ink[i] = false
      let x = i % w, y = i / w
      for yy in max(y - 1, 0)...min(y + 1, h - 1) { for xx in max(x - 1, 0)...min(x + 1, w - 1) { d[yy * w + xx] = 0 } }
    }
    // 分欄；注音假名那種細的不要
    var cols: [(a: Int, b: Int)] = []
    for x in 0..<w where (0..<h).contains(where: { ink[$0 * w + x] }) { if let l = cols.last, x - l.b <= max(1, w / 120) { cols[cols.count - 1].b = x + 1 } else { cols.append((x, x + 1)) } }
    guard let big = cols.map({ $0.b - $0.a }).max(), big >= 6 else { return [] }
    return cols.filter { Double($0.b - $0.a) >= Double(big) * 0.5 }.reversed().compactMap { line(d, ink, w, h, $0.a, $0.b, Double(big)) }
  }
  private static func line(_ d: [Float], _ ink: [Bool], _ w: Int, _ h: Int, _ a: Int, _ b: Int, _ big: Double) -> (w: Int, d: [Float])? {
    let r = (0..<h).map { y in Double((a..<b).reduce(0) { $0 + (ink[y * w + $1] ? 1 : 0) }) }
    guard let top = r.firstIndex(where: { $0 > 0 }), let end = r.lastIndex(where: { $0 > 0 }) else { return nil }
    // 一欄的字距是固定的：找一組切得最乾淨的格線
    var best = (cost: Double.infinity, p: big, from: Double(top))
    for p in stride(from: big * 0.9, to: big * 1.4, by: max(big * 0.02, 0.5)) {
      for off in stride(from: 0.0, to: p, by: max(p / 16, 1)) {
        var sum = 0.0, cuts = 0, at = Double(top) - off
        while at < Double(end + 1) {
          let y = Int(at.rounded())
          if y > top, y <= end {
            sum += r[y] + 0.5 * r[y - 1]
            sum += 0.5 * r[min(y + 1, h - 1)]
            cuts += 1
          }
          at += p
        }
        let c: Double = sum / Double(max(cuts, 1)) / big + abs(p / big - 1.08) * 0.25
        if c < best.cost { best = (c, p, Double(top) - off) }
      }
    }
    var cells: [(from: Int, a: Int, b: Int)] = [], y = best.from
    while y <= Double(end) {
      let s = max(Int(y.rounded()), 0), e = min(Int((y + best.p).rounded()), h)
      if e > s, let i = (s..<e).first(where: { r[$0] > 0 }), let j = (s..<e).last(where: { r[$0] > 0 }) { cells.append((s, i, j + 1)) }
      y += best.p
    }
    let width = cells.count * cell + margin * 2, k = Double(cell - 6) / best.p
    var out = [Float](repeating: 0, count: width * row)
    for (n, c) in cells.enumerated() {
      guard let x0 = (a..<b).first(where: { x in (c.a..<c.b).contains { ink[$0 * w + x] } }), let x1 = (a..<b).last(where: { x in (c.a..<c.b).contains { ink[$0 * w + x] } }) else { continue }
      let pw = x1 - x0 + 1, ph = c.b - c.a
      // 長音、刪節號在直排是直的
      let turn = ph > pw * 3 && Double(ph) > best.p * 0.45, sw = turn ? ph : pw, sh = turn ? pw : ph
      let tw = min(max(Int(Double(sw) * k), 1), cell + 20), th = min(max(Int(Double(sh) * k), 1), row - 6)
      var ox = margin + n * cell + cell / 2 - tw / 2, oy = (row - th) / 2
      // 句號、逗號在直排靠右上，橫排靠左下
      if Double(ph) < best.p * 0.5, Double(pw) < best.p * 0.5, Double(x0 - a) > Double(b - a) * 0.4, Double(c.a - c.from) < best.p * 0.4 { (ox, oy) = (margin + n * cell + 4, row - th - 18) }
      for ty in 0..<th {
        for tx in 0..<tw {
          let fx = (Double(tx) + 0.5) * Double(sw) / Double(tw) - 0.5, fy = (Double(ty) + 0.5) * Double(sh) / Double(th) - 0.5
          // 逆時針轉九十度
          let u = turn ? Double(pw - 1) - fy : fx, v = turn ? fx : fy
          let ux: Double = min(max(u, 0), Double(pw - 1)), vy: Double = min(max(v, 0), Double(ph - 1))
          let i = Int(ux), j = Int(vy), i1 = min(i + 1, pw - 1), j1 = min(j + 1, ph - 1)
          let dx = Float(ux - Double(i)), dy = Float(vy - Double(j))
          func at(_ x: Int, _ y: Int) -> Float { d[(c.a + y) * w + x0 + x] }
          let hi: Float = at(i, j) * (1 - dx) + at(i1, j) * dx, lo: Float = at(i, j1) * (1 - dx) + at(i1, j1) * dx
          let z: Float = hi * (1 - dy) + lo * dy
          let o = (oy + ty) * width + ox + tx
          if ox + tx >= 0, ox + tx < width, oy + ty >= 0, oy + ty < row { out[o] = max(out[o], z) }
        }
      }
    }
    return (width, out)
  }
}

// MARK: - 排字

enum MangaLayout {
  private static let close = Set("，。、！？…：；」』）)》〉】”’,.!?:;~～—%％"), open = Set("「『（(《〈【“‘")
  /// 切成不該拆開的小段：一個詞一段，標點跟著前面的字，左引號跟著後面的字
  static func pieces(_ t: String) -> [String] {
    let s = t.trimmed.replacing("\\s*\\n\\s*") { _ in " " }, k = NLTokenizer(unit: .word)
    if s.isEmpty { return [] }
    // 系統的斷詞對繁體不準（「我們」會切開），換成簡體來切；字數不變，位置就對得上
    let chars = Array(s), plain = ChineseConvert.shared.convert(s, "t2s"), q = plain.count == chars.count ? plain : s
    k.setLanguage(.simplifiedChinese)
    k.string = q
    var cut = [0]
    k.enumerateTokens(in: q.startIndex..<q.endIndex) { r, _ in
      let a = q.distance(from: q.startIndex, to: r.lowerBound)
      cut += [a, a + q.distance(from: r.lowerBound, to: r.upperBound)]
      return true
    }
    cut.append(chars.count)
    var raw: [String] = []
    for (a, b) in zip(cut, cut.dropFirst()) where a < b {
      let x = String(chars[a..<b])
      // 斷詞沒切開的標點一個一個來
      if x.contains(where: { close.contains($0) || open.contains($0) || $0 == " " }), !x.matches("[A-Za-z0-9]") { raw += x.map(String.init) } else { raw.append(x) }
    }
    var out: [String] = [], head = ""
    for x in raw {
      if x.trimmed.isEmpty {
        if !out.isEmpty, head.isEmpty { out[out.count - 1] += " " }
      } else if x.allSatisfy(close.contains), !out.isEmpty, head.isEmpty { out[out.count - 1] += x } else if x.allSatisfy(open.contains) { head += x } else {
        out.append(head + x)
        head = ""
      }
    }
    if !head.isEmpty { out.append(head) }
    return out
  }
  /// 太長的詞還是得拆；標點照樣不放行首
  static func letters(_ p: [String]) -> [String] {
    p.flatMap { w -> [String] in
      if w.matches("^[\\x21-\\x7e ]+$") { return [w] }
      var o: [String] = []
      for c in w { if close.contains(c) || c == " ", !o.isEmpty { o[o.count - 1].append(c) } else if let l = o.last, l.allSatisfy(open.contains) { o[o.count - 1].append(c) } else { o.append(String(c)) } }
      return o
    }
  }
  /// 排進 [n] 行；[room] 是每一行有多寬。放不下回傳 nil
  static func fill(_ p: [String], rows n: Int, width: (String) -> CGFloat, room: (Int) -> CGFloat) -> [String]? {
    var out: [String] = [], line = ""
    for w in p {
      if line.isEmpty || width((line + w).trimmed) <= room(out.count) {
        line += w
        if width(line.trimmed) > room(out.count) { return nil }
      } else {
        out.append(line.trimmed)
        if out.count >= n { return nil }
        line = w
        if width(line.trimmed) > room(out.count) { return nil }
      }
    }
    out.append(line.trimmed)
    return out.count <= n ? out : nil
  }
  /// 輪廓在 [a]～[b] 這一條裡，從 [center] 往兩邊各能走多遠（取小的）；[flip] 是改看直的
  static func half(_ l: [CGPoint], _ a: CGFloat, _ b: CGFloat, center: CGFloat, flip: Bool = false) -> CGFloat {
    var best = CGFloat.infinity
    for k in 0...4 {
      let v = a + (b - a) * (CGFloat(k) + 0.02) / 4.04
      var left = -CGFloat.infinity, right = CGFloat.infinity, n = 0
      for i in l.indices {
        let p = l[i], q = l[(i + 1) % l.count], py = flip ? p.x : p.y, qy = flip ? q.x : q.y, px = flip ? p.y : p.x, qx = flip ? q.y : q.x
        if (py <= v) == (qy <= v) { continue }
        let x = px + (qx - px) * (v - py) / (qy - py)
        n += x < center ? 1 : 0
        if x < center { left = max(left, x) } else { right = min(right, x) }
      }
      // 中心不在輪廓裡面
      if n % 2 == 0 { return 0 }
      best = min(best, center - left, right - center)
    }
    return best.isFinite ? max(best, 0) : 0
  }
}
