import Foundation

/// 微軟 Edge 線上神經語音（移植自 rany2/edge-tts v7.3+ 協定）。
/// 免 Azure 金鑰；屬非官方介面，微軟調整後可能失效。內容與 Flutter 版一致。
enum EdgeDrm {
  private static let initial: [UInt32] = [
    0x6A09E667, 0xBB67AE85, 0x3C6EF372, 0xA54FF53A, 0x510E527F, 0x9B05688C, 0x1F83D9AB, 0x5BE0CD19,
  ]
  private static let state: [UInt32] = [
    0xFD9FBEA2, 0x91243CE7, 0xBE499094, 0xCD2E1E0A, 0x6C006F49, 0x04BD35AB, 0xFEB0A7E4, 0x03EFFBD2,
  ]
  private static let schedule: [UInt32] = [
    0xEB24BF9E, 0x1558691F, 0xA0C09EE2, 0x0CFA32BA, 0xA622EE8C, 0xD1DD9491, 0xC0DD25A0, 0xF9E70AB6,
    0xF0C31573, 0x7058CE4E, 0x7188E606, 0x00E5AB33, 0xD258B060, 0x72766564,
  ]
  private static let rounds: [UInt32] = [
    0x428A2F98, 0x71374491, 0xB5C0FBCF, 0xE9B5DBA5, 0x3956C25B, 0x59F111F1, 0x923F82A4, 0xAB1C5ED5,
    0xD807AA98, 0x12835B01, 0x243185BE, 0x550C7DC3, 0x72BE5D74, 0x80DEB1FE, 0x9BDC06A7, 0xC19BF174,
    0xE49B69C1, 0xEFBE4786, 0x0FC19DC6, 0x240CA1CC, 0x2DE92C6F, 0x4A7484AA, 0x5CB0A9DC, 0x76F988DA,
    0x983E5152, 0xA831C66D, 0xB00327C8, 0xBF597FC7, 0xC6E00BF3, 0xD5A79147, 0x06CA6351, 0x14292967,
    0x27B70A85, 0x2E1B2138, 0x4D2C6DFC, 0x53380D13, 0x650A7354, 0x766A0ABB, 0x81C2C92E, 0x92722C85,
    0xA2BFE8A1, 0xA81A664B, 0xC24B8B70, 0xC76C51A3, 0xD192E819, 0xD6990624, 0xF40E3585, 0x106AA070,
    0x19A4C116, 0x1E376C08, 0x2748774C, 0x34B0BCB5, 0x391C0CB3, 0x4ED8AA4A, 0x5B9CCA4F, 0x682E6FF3,
    0x748F82EE, 0x78A5636F, 0x84C87814, 0x8CC70208, 0x90BEFFFA, 0xA4506CEB, 0xBEF9A3F7, 0xC67178F2,
  ]
  private static let coefficients: [(UInt32, UInt32)] = [
    (0xE82E91B1, 0xB32700D0), (0x44DE24C6, 0x88DFF51D), (0x3BEB65BC, 0x29514038), (0xC89C5933, 0xB328CBDF), (0x8D1EC211, 0xD405B4D5),
    (0x314EF5D5, 0x26E55F3C), (0xE92491B1, 0x607801C6), (0xF0A5B9D5, 0x82B2C1FB), (0x06064CF3, 0xFA51A3DA), (0xDA79FA60, 0x207CC464),
    (0xBED20560, 0x3C3C74F3), (0x89F9C9F8, 0xD2D14B61), (0x35FA38C6, 0xBB04A2C1), (0xCB49E3C6, 0xC5626167),
  ]
  private static let adjust: UInt32 = 0xC9DC_06A7

  private static func rotr(_ v: UInt32, _ n: UInt32) -> UInt32 { (v >> n) | (v << (32 - n)) }
  private static func rol16(_ v: UInt32) -> UInt32 { (v << 16) | (v >> 16) }
  private static func sigma0(_ v: UInt32) -> UInt32 { rotr(v, 7) ^ rotr(v, 18) ^ (v >> 3) }
  private static func sigma1(_ v: UInt32) -> UInt32 { rotr(v, 17) ^ rotr(v, 19) ^ (v >> 10) }

  private static func run(_ st: [UInt32], _ w: [UInt32], from: Int = 0) -> [UInt32] {
    var a = st[0], b = st[1], c = st[2], d = st[3], e = st[4], f = st[5], g = st[6], h = st[7]
    for i in from..<64 {
      let k = from == 14 && i == 14 ? adjust : rounds[i]
      let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
      let ch = g ^ (e & (f ^ g))
      let t1 = h &+ s1 &+ ch &+ k &+ w[i]
      let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
      let t2 = s0 &+ ((a & b) | (c & (a | b)))
      h = g
      g = f
      f = e
      e = d &+ t1
      d = c
      c = b
      b = a
      a = t1 &+ t2
    }
    return [a, b, c, d, e, f, g, h]
  }
  private static func expand(_ w: inout [UInt32], from: Int = 16) {
    for i in from..<64 { w.append(sigma1(w[i - 2]) &+ w[i - 7] &+ sigma0(w[i - 15]) &+ w[i - 16]) }
  }
  private static func start(_ p: [UInt8]) -> [UInt32] {
    let b = p.map(UInt32.init)
    var w = [UInt32](repeating: 0, count: 14)
    w.append(b[0] << 16 | b[1] << 8 | b[2])
    w.append(b[3] << 24 | b[4] << 16 | b[5] << 8 | b[6])
    for i in 16..<30 {
      var v = schedule[i - 16]
      if i - 2 >= 14 {
        let s = sigma1(w[i - 2])
        v = v &+ (i == 16 ? s ^ 0x000B_92C0 : s)
      }
      if i - 7 >= 14 { v = v &+ w[i - 7] }
      if i - 15 >= 14 {
        let s = sigma0(w[i - 15])
        v = v &+ (i == 29 ? s ^ 0x059C_0B80 : s)
      }
      w.append(v)
    }
    let a = sigma1(w[28]) &+ w[23], z = sigma0(w[15]) &+ w[14]
    w.append(a &+ z &+ adjust &- rounds[14])
    expand(&w, from: 31)
    return zip(initial, run(state, w, from: 14)).map { $0 &+ $1 }
  }
  private static func digest(_ data: [UInt8]) -> [UInt8] {
    let length = 57 + data.count
    let zeros = ((55 - length) % 64 + 64) % 64
    var padded = Array(data[7...]) + [0x80] + [UInt8](repeating: 0, count: zeros)
    let bits = UInt64(length * 8)
    for k in (0..<8).reversed() { padded.append(UInt8(truncatingIfNeeded: bits >> UInt64(k * 8))) }
    var st = start(Array(data[..<7]))
    for o in stride(from: 0, to: padded.count, by: 64) {
      var w = (0..<16).map { j -> UInt32 in padded[(o + j * 4)..<(o + j * 4 + 4)].reduce(0) { $0 << 8 | UInt32($1) } }
      expand(&w)
      st = zip(st, run(st, w)).map { $0 &+ $1 }
    }
    return st.flatMap { v in [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: v >> UInt32($0)) } }
  }
  private static func le(_ b: ArraySlice<UInt8>) -> UInt32 { b.reversed().reduce(0) { $0 << 8 | UInt32($1) } }

  private static func cs64(_ data: [UInt8], _ sha: [UInt8]) -> (UInt32, UInt32) {
    let ka = le(sha[0..<4]) | 1, kb = le(sha[4..<8]) | 1
    let factors = [ka &* 0x8289_3933, kb &* 0x8289_3933]
    var terms = coefficients.enumerated().map { $1.0 &* factors[$0 % 2] }
    var offsets = coefficients.map(\.1)
    var buf = [0] + data
    while buf.count % 4 != 0 { buf.append(0) }
    var words = stride(from: 0, to: buf.count, by: 4).map { le(buf[$0..<($0 + 4)]) }
    if words.count % 2 == 1 { words.append(0) }
    for (i, w) in words.enumerated() {
      var t = w &* (i % 2 == 0 ? ka : kb)
      var o = rol16(w) &* (i % 2 == 0 ? 0xEF05_69FB : 0xC317_13DB)
      if i == 0 {
        t = t &+ (0xF2F9_0B1A &* factors[0])
        o = o &+ 0x0B1A_0000
      }
      terms.append(t)
      offsets.append(o)
    }
    var swapAcc: UInt32 = 0, swapLast: UInt32 = 0, st: UInt32 = 0, acc: UInt32 = 0
    for i in stride(from: 0, to: terms.count, by: 2) {
      let x = terms[i], y = terms[i + 1]
      var t = rol16(offsets[i] &+ x)
      var q = t &* 0x76F5_0F34
      swapAcc = swapAcc &+ (rol16(q) &* 0xC3EF_EA97 &+ q)
      t = rol16(offsets[i + 1] &+ y)
      q = t &* 0x1881_CE3C
      swapLast = rol16(q) &* 0x35BD_1EC9 &+ q
      swapAcc = swapAcc &+ swapLast
      st = st &* ka &+ x
      for k: UInt32 in [0xCF98_B111, 0x8708_5B9F, 0x12CE_B96D, 0x257E_1D83] { st = rol16(st) &* k }
      acc = acc &+ st
      t = st &* kb &+ y
      for k: UInt32 in [0xA274_16F5, 0xD383_96FF, 0x7C93_2B89, 0xBFA4_9F69] { t = rol16(t) &* k }
      st = t
      acc = acc &+ st
    }
    return (swapLast ^ st, swapAcc ^ acc)
  }

  /// 手機時間和伺服器差幾秒
  static let skew = Locked<Double>(0)
  static var now: Double { Date().timeIntervalSince1970 + skew.with { $0 } }
  static func syncClock(_ date: String?) -> Bool {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(identifier: "GMT")
    f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
    guard let date, let d = f.date(from: date.trimmed) else { return false }
    skew.with { $0 += d.timeIntervalSince1970 - (Date().timeIntervalSince1970 + $0) }
    return true
  }

  static func token(_ t: Double = EdgeDrm.now) -> String {
    var ticks = Int(t.rounded(.down)) + 11_644_473_600
    ticks -= ticks % 300
    let data = Array("\(ticks * 10_000_000)\(EdgeTTS.clientToken)".utf8)
    let sha = digest(data)
    let (a, b) = cs64(data, sha)
    let head = [a, b].flatMap { v in [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: v >> UInt32($0)) } }
    return Data(head).hex.uppercased() + "-" + Data(sha).hex.uppercased()
  }
  static func muid() -> String { Data((0..<16).map { _ in UInt8.random(in: 0...255) }).hex.uppercased() }
}

struct CloudVoiceInfo {
  var id: String, name: String, locale: String, gender: VoiceGender
  var styles: [String] = [], roles: [String] = []
  var localeLabel: String {
    [
      "zh-CN": "普通話", "zh-TW": "台灣", "zh-HK": "粵語", "zh-CN-liaoning": "東北話", "zh-CN-shaanxi": "陝西話", "zh-CN-henan": "河南話",
      "zh-CN-shandong": "山東話", "zh-CN-sichuan": "四川話", "wuu-CN": "吳語", "yue-CN": "粵語（簡）",
    ][locale] ?? locale
  }
}

enum EdgeTTS {
  static let host = "speech.platform.bing.com/consumer/speech/synthesize/readaloud"
  static let clientToken = "6A5AA1D4EAFF4E9FB37E23D68491D6F4"
  private static let version = "143.0.3650.75"
  private static let agent =
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 Edg/143.0.0.0"
  private static let listHeaders = [
    "Sec-CH-UA": "\" Not;A Brand\";v=\"99\", \"Microsoft Edge\";v=\"143\", \"Chromium\";v=\"143\"", "Sec-CH-UA-Mobile": "?0", "Accept": "*/*",
    "Sec-Fetch-Site": "none", "Sec-Fetch-Mode": "cors", "Sec-Fetch-Dest": "empty", "User-Agent": agent, "Accept-Language": "en-US,en;q=0.9",
  ]

  /// 不用等清單也能直接選
  private static let table: [(String, String, String)] = [
    ("zh-CN-XiaoxiaoNeural", "曉曉", "曉曉・溫暖自然女聲"), ("zh-CN-XiaoyiNeural", "曉伊", "曉伊・靈動活潑女聲"),
    ("zh-CN-YunjianNeural", "雲健", "雲健・沉穩播講男聲"), ("zh-CN-YunxiNeural", "雲希", "雲希・陽光清朗男聲"),
    ("zh-CN-YunxiaNeural", "雲夏", "雲夏・少年清亮男聲"), ("zh-CN-YunyangNeural", "雲揚", "雲揚・新聞播報男聲"),
    ("zh-CN-liaoning-XiaobeiNeural", "曉北", "曉北・東北風趣女聲"), ("zh-CN-shaanxi-XiaoniNeural", "曉妮", "曉妮・陝西溫婉女聲"),
    ("zh-HK-HiuGaaiNeural", "曉佳", "曉佳・粵語溫柔女聲"), ("zh-HK-HiuMaanNeural", "曉曼", "曉曼・粵語自然女聲"),
    ("zh-HK-WanLungNeural", "雲龍", "雲龍・粵語穩重男聲"), ("zh-TW-HsiaoChenNeural", "曉臻", "曉臻・台灣溫潤女聲"),
    ("zh-TW-HsiaoYuNeural", "曉雨", "曉雨・台灣清新女聲"), ("zh-TW-YunJheNeural", "雲哲", "雲哲・台灣沉穩男聲"),
  ]
  static let builtin: [CloudVoiceInfo] = table.map { v in
    let locale = v.0.components(separatedBy: "-").dropLast().joined(separator: "-")
    return CloudVoiceInfo(id: v.0, name: v.1, locale: locale, gender: VoiceGender(parse: String(v.2.suffix(2).prefix(1))), styles: [v.2])
  }
  static func styleLabel(_ v: CloudVoiceInfo) -> String { v.styles.first ?? "\(v.name)・\(v.localeLabel)" }

  /// zh-CN-liaoning-XiaobeiNeural → 服務要的完整名稱
  static func fullName(_ voice: String) throws -> String {
    let v = voice.trimmed
    if let g = v.groups("^([a-z]{2,}(?:-[A-Z][a-z]{3})?)-([A-Z]{2,})-(.+Neural)$"), let lang = g[1], var region = g[2], var name = g[3] {
      if let i = name.firstIndex(of: "-") {
        region += "-" + name[..<i]
        name = String(name[name.index(after: i)...])
      }
      return "Microsoft Server Speech Text to Speech Voice (\(lang)-\(region), \(name))"
    }
    if v.matches("^Microsoft Server Speech Text to Speech Voice \\(.+,.+\\)$") { return v }
    throw AppError("無效的 Edge 語音名稱：\(voice)")
  }
  static func escape(_ s: String) -> String {
    s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
      .replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "'", with: "&apos;")
  }
  private static func clean(_ s: String) -> String { s.replacing("[\\x00-\\x08\\x0B\\x0C\\x0E-\\x1F]") { _ in " " } }
  private static func signed(_ v: Double) -> String { String(format: "%+d", Int(v.rounded())) }

  static func ssml(_ escaped: String, _ full: String, speed: Double, pitch: Double) -> String {
    "<speak version='1.0' xmlns='http://www.w3.org/2001/10/synthesis' xml:lang='en-US'><voice name='\(full)'>"
      + "<prosody pitch='\(signed((min(max(pitch, 0.5), 1.5) - 1) * 50))Hz' rate='\(signed((min(max(speed, 0.5), 2.5) - 1) * 100))%' volume='+0%'>"
      + "\(escaped)</prosody></voice></speak>"
  }

  /// 長文依位元組上限分段（先切好再跳脫，不會切到實體中間）
  static func chunks(_ text: String, max: Int = 4096) -> [String] {
    var out: [String] = [], cur = "", size = 0
    for c in clean(text) {
      let e = escape(String(c)), n = e.utf8.count
      if size + n > max {
        // 盡量切在換行或空白
        if let i = cur.lastIndex(where: { $0 == "\n" }) ?? cur.lastIndex(of: " "), i > cur.startIndex {
          let rest = String(cur[cur.index(after: i)...])
          out.append(String(cur[..<i]).trimmed)
          cur = rest
        } else {
          out.append(cur.trimmed)
          cur = ""
        }
        size = cur.utf8.count
      }
      cur += e
      size += n
    }
    out.append(cur.trimmed)
    return out.filter { !$0.isEmpty }
  }

  /// 音訊幀；結尾的空幀回傳 nil
  static func frame(_ d: Data) throws -> Data? {
    let b = Data(d)
    guard b.count >= 2 else { throw AppError("Edge 語音的資料不完整") }
    let n = Int(b[0]) << 8 | Int(b[1])
    guard b.count >= 2 + n else { throw AppError("Edge 語音的資料不完整") }
    var h: [String: String] = [:]
    for l in String(decoding: b[2..<(2 + n)], as: UTF8.self).components(separatedBy: "\r\n") {
      if let i = l.firstIndex(of: ":") { h[String(l[..<i]).trimmed] = String(l[l.index(after: i)...]).trimmed }
    }
    let body = b.subdata(in: (2 + n)..<b.count)
    guard h["Path"] == "audio" else { throw AppError("Edge 語音回傳了別的內容") }
    if h["Content-Type"] == nil, body.isEmpty { return nil }
    guard h["Content-Type"] == "audio/mpeg", !body.isEmpty else { throw AppError("Edge 語音的格式不對") }
    return body
  }

  private static func query(_ extra: String = "") -> String { "\(extra)&Sec-MS-GEC=\(EdgeDrm.token())&Sec-MS-GEC-Version=2-\(version)" }
  private static func list() async throws -> (Data, Int, [String: String], String) {
    var h = listHeaders
    h["Cookie"] = "muid=\(EdgeDrm.muid());"
    return try await HTTP.data("https://\(host)/voices/list?trustedclienttoken=\(clientToken)\(query())", headers: h)
  }
  /// 線上的中文聲音清單
  static func voices() async throws -> [CloudVoiceInfo] {
    var r = try await list()
    if r.1 == 403, EdgeDrm.syncClock(r.2["date"]) { r = try await list() }
    guard r.1 == 200 else {
      throw AppError(r.1 == 403 ? "Edge 語音驗證被拒絕（HTTP 403，可能是系統時間偏差或微軟改版）" : r.1 == 429 ? "Edge 語音請求過於頻繁，請稍後再試（HTTP 429）" : "Edge 語音服務錯誤（HTTP \(r.1)）")
    }
    return (JSON.parse(String(decoding: r.0, as: UTF8.self)) as? [[String: Any]] ?? []).compactMap { j in
      let id = JSON.text(j["ShortName"]), loc = JSON.text(j["Locale"])
      guard ["zh", "wuu", "yue"].contains(where: loc.hasPrefix) else { return nil }
      if let b = builtin.first(where: { $0.id == id }) { return b }
      let n = filled(j["LocalName"]) ?? (id.components(separatedBy: "-").last ?? id).replacingOccurrences(of: "Neural", with: "")
      return CloudVoiceInfo(id: id, name: n, locale: loc, gender: VoiceGender(parse: JSON.text(j["Gender"])))
    }
  }

  static func synthesize(_ text: String, _ voice: String, speed: Double = 1, pitch: Double = 1) async throws -> Data {
    let full = try fullName(voice), l = chunks(text)
    if l.isEmpty { throw AppError("Edge 語音沒有可朗讀的文字") }
    var out = Data()
    for c in l { out += try await chunk(ssml(c, full, speed: speed, pitch: pitch)) }
    return out
  }

  private struct ClosedEarly: Error {}
  private static let session: URLSession = {
    let c = URLSessionConfiguration.ephemeral
    c.httpShouldSetCookies = false
    c.timeoutIntervalForRequest = 30
    return URLSession(configuration: c)
  }()

  private static func chunk(_ body: String) async throws -> Data {
    var synced = false, retries = 0
    while true {
      do { return try await once(body) } catch is ClosedEarly {
        guard retries < 2 else { throw AppError("Edge 語音連線在送出音訊前中斷，請稍後再試") }
        try await Task.sleep(nanoseconds: 500_000_000 << UInt64(retries))
        retries += 1
      } catch let e as AppError { throw e } catch is CancellationError { throw CancellationError() } catch {
        // 連不上多半是手機時間不準：對一次時間再試
        if !synced {
          synced = true
          if let r = try? await list(), EdgeDrm.syncClock(r.2["date"]) { continue }
        }
        throw AppError("Edge 語音連線失敗：\(error.localizedDescription)")
      }
    }
  }

  private static func once(_ body: String) async throws -> Data {
    let id = EdgeDrm.muid().lowercased()
    guard let u = URL(string: "wss://\(host)/edge/v1?TrustedClientToken=\(clientToken)&ConnectionId=\(id)\(query())") else { throw AppError("網址不對") }
    var r = URLRequest(url: u)
    r.timeoutInterval = 15
    for (k, v) in [
      "Pragma": "no-cache", "Origin": "chrome-extension://jdiccldimpdaibmpdkjnbmckianbfold", "User-Agent": agent, "Accept-Language": "en-US,en;q=0.9",
      "Cookie": "muid=\(EdgeDrm.muid());",
    ] { r.setValue(v, forHTTPHeaderField: k) }
    let ws = session.webSocketTask(with: r)
    ws.maximumMessageSize = 16 << 20
    ws.resume()
    defer { ws.cancel(with: .normalClosure, reason: nil) }
    // 太久沒回應就斷線
    let guardTask = Task {
      try await Task.sleep(nanoseconds: 45_000_000_000)
      ws.cancel()
    }
    defer { guardTask.cancel() }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(identifier: "GMT")
    f.dateFormat = "EEE MMM dd yyyy HH:mm:ss"
    let ts = f.string(from: Date()) + " GMT+0000 (Coordinated Universal Time)"
    try await ws.send(
      .string(
        "X-Timestamp:\(ts)\r\nContent-Type:application/json; charset=utf-8\r\nPath:speech.config\r\n\r\n"
          + #"{"context":{"synthesis":{"audio":{"metadataoptions":{"sentenceBoundaryEnabled":"true","wordBoundaryEnabled":"false"},"outputFormat":"audio-24khz-48kbitrate-mono-mp3"}}}}"#
          + "\r\n"))
    try await ws.send(
      .string("X-RequestId:\(EdgeDrm.muid().lowercased())\r\nContent-Type:application/ssml+xml\r\nX-Timestamp:\(ts)Z\r\nPath:ssml\r\n\r\n\(body)"))
    var audio = Data()
    while true {
      let m: URLSessionWebSocketTask.Message
      do { m = try await ws.receive() } catch {
        if ws.closeCode == .invalid { throw error }
        if audio.isEmpty { throw ClosedEarly() }
        throw AppError("Edge 語音連線提早中斷，音訊不完整")
      }
      switch m {
      case .string(let s):
        let head = s.components(separatedBy: "\r\n\r\n")[0]
        if head.matches("(^|\n)Path:\\s*turn\\.end") {
          if audio.isEmpty { throw AppError("Edge 語音沒有回傳任何音訊（可能是文字無法朗讀或暫時不可用）") }
          return audio
        }
      case .data(let d): if let a = try frame(d) { audio += a }
      @unknown default: break
      }
    }
  }
}
