import CoreGraphics
import Foundation
import ImageIO
import Vision

/// 漫畫翻譯：辨識（Vision／日漫離線模型／看圖模型）→ 翻譯（Google／OpenAI 相容／本機模型）→ 蓋在原圖上
struct MangaBox: Equatable, Sendable {
  var text: String, x: Double, y: Double, w: Double, h: Double
  var vertical = false
  var right: Double { x + w }
  var bottom: Double { y + h }
  var cx: Double { x + w / 2 }
  var cy: Double { y + h / 2 }
}

struct MangaRegion: Sendable {
  var box: MangaBox, text: String, bg: UInt32, fg: UInt32
  /// 可以排字的範圍：氣泡，沒有氣泡就是字的範圍
  var zone: MangaBox
  /// 氣泡裡面的輪廓（x、y 交錯）；空的是蓋圓角方塊
  var shape: [Double] = []
  /// 氣泡外的字：把字擦掉的小圖與位置
  var patch: Data?, patchBox: MangaBox?
  var hidden = false
  private static func flat(_ b: MangaBox) -> [Double] { [b.x, b.y, b.w, b.h] }
  private static func box(_ v: Any?) -> MangaBox? { (v as? [NSNumber]).flatMap { $0.count == 4 ? MangaBox(text: "", x: $0[0].doubleValue, y: $0[1].doubleValue, w: $0[2].doubleValue, h: $0[3].doubleValue) : nil } }
  var json: [String: Any] {
    var j: [String: Any] = ["x": box.x, "y": box.y, "w": box.w, "h": box.h, "o": box.text, "t": text, "v": box.vertical, "bg": Int(bg), "fg": Int(fg), "z": Self.flat(zone)]
    if !shape.isEmpty { j["s"] = shape.map { Int(($0 * 20000).rounded()) } }
    if let patch, let patchBox { (j["p"], j["pb"]) = (patch.base64EncodedString(), Self.flat(patchBox)) }
    if hidden { j["hide"] = true }
    return j
  }
  init(box: MangaBox, text: String, bg: UInt32, fg: UInt32) {
    self.box = box
    self.text = text
    self.bg = bg
    self.fg = fg
    zone = box
  }
  init(json m: [String: Any]) {
    func n(_ k: String) -> Double { (m[k] as? NSNumber)?.doubleValue ?? 0 }
    box = MangaBox(text: JSON.text(m["o"]), x: n("x"), y: n("y"), w: n("w"), h: n("h"), vertical: m["v"] as? Bool ?? false)
    text = JSON.text(m["t"])
    bg = (m["bg"] as? NSNumber)?.uint32Value ?? 0xFFFF_FFFF
    fg = (m["fg"] as? NSNumber)?.uint32Value ?? 0xFF11_1111
    zone = Self.box(m["z"]) ?? box
    shape = (m["s"] as? [NSNumber] ?? []).map { $0.doubleValue / 20000 }
    patch = (m["p"] as? String).flatMap { Data(base64Encoded: $0) }
    patchBox = Self.box(m["pb"])
    hidden = m["hide"] as? Bool ?? false
  }
}

struct LlmPreset {
  var id: String, label: String, base: String, model: String, vlm: String
  static let all = [
    LlmPreset(id: "deepseek", label: "DeepSeek", base: "https://api.deepseek.com/v1", model: "deepseek-chat", vlm: "deepseek-chat"),
    LlmPreset(id: "gemini", label: "Gemini", base: "https://generativelanguage.googleapis.com/v1beta/openai", model: "gemini-2.5-flash", vlm: "gemini-2.5-flash"),
    LlmPreset(id: "openai", label: "OpenAI", base: "https://api.openai.com/v1", model: "gpt-4o-mini", vlm: "gpt-4o-mini"),
    LlmPreset(id: "ollama", label: "本機 Ollama", base: "http://192.168.1.100:11434/v1", model: "qwen2.5:7b", vlm: "qwen2.5vl:7b"),
    LlmPreset(id: "custom", label: "自訂", base: "", model: "", vlm: ""),
  ]
}

/// 設定與 Flutter 版同鍵，跟著備份走
enum MangaTrans {
  static let google = "builtin_google", local = "builtin_local"
  private static var p: Prefs { .shared }

  static var ocr: String { ["vlm", "manga_ocr"].contains(p.string("mangaOcrEngine")) ? p.string("mangaOcrEngine") : "vision" }
  static var engine: String { ["llm", "local_llm"].contains(p.string("mangaTransEngine")) ? p.string("mangaTransEngine") : "free" }
  static var source: String { ["ja", "ko", "en"].contains(p.string("mangaTransSrc")) ? p.string("mangaTransSrc") : "auto" }
  static var targetPref: String { ["zh_Hant", "zh_Hans"].contains(p.string("mangaTransDst")) ? p.string("mangaTransDst") : "auto" }
  static var target: String { targetPref != "auto" ? targetPref : AppLocale.simplified ? "zh_Hans" : "zh_Hant" }
  static var preload: Bool { p.value("mangaTransPreload") as? Bool ?? true }
  static var autoGlossary: Bool { p.value("mangaAutoGlossary") as? Bool ?? true }
  static var customPrompt: String { p.string("mangaSystemPrompt").trimmed }
  static var extraPrompt: String { p.string("mangaLlmPrompt").trimmed }
  static var localModel: String { filled(p.string("mangaLocalLlmId")) ?? "qwen3_0_6b" }
  private static var preset: LlmPreset { LlmPreset.all.first { $0.id == p.string("mangaLlmPreset") } ?? LlmPreset.all[0] }

  // MARK: 服務

  static var activeId: String {
    let s = p.string("mangaActiveProvider").trimmed, l = AIProvider.all
    if s == google || s == local || l.contains(where: { $0.id == s }) { return s }
    return engine == "local_llm" ? local : engine == "llm" ? l.first?.id ?? google : google
  }
  static var active: AIProvider? { AIProvider.all.first { $0.id == activeId } }

  static func setActive(_ id: String) {
    if let a = AIProvider.all.first(where: { $0.id == id }) {
      p.merge(["mangaActiveProvider": id, "mangaTransEngine": "llm", "mangaLlmBaseUrl": a.base, "mangaLlmApiKey": a.key, "mangaLlmModel": a.model])
    } else { p.merge(["mangaActiveProvider": id == local ? local : google, "mangaTransEngine": id == local ? "local_llm" : "free"]) }
  }
  private static func store(_ l: [AIProvider]) { p.set("mangaProviders", l.map { ["id": $0.id, "name": $0.name, "kind": "openai", "baseUrl": $0.base, "apiKey": $0.key, "model": $0.model] }) }
  static func upsert(_ a: AIProvider) {
    var l = AIProvider.all
    if let i = l.firstIndex(where: { $0.id == a.id }) { l[i] = a } else { l.append(a) }
    store(l)
    setActive(a.id)
  }
  static func remove(_ id: String) {
    let was = activeId == id
    store(AIProvider.all.filter { $0.id != id })
    if was { setActive(google) }
  }

  static var base: String { filled(active?.base) ?? filled(p.string("mangaLlmBaseUrl").trimmed) ?? preset.base }
  static var key: String { filled(active?.key) ?? p.string("mangaLlmApiKey").trimmed }
  static var model: String { filled(active?.model) ?? filled(p.string("mangaLlmModel").trimmed) ?? (ocr == "vlm" ? preset.vlm : preset.model) }

  static var tag: String {
    if ocr == "vlm" { return "vlm:\(model)" }
    return ocr + "+" + (engine == "llm" ? "llm:\(activeId):\(model)" : engine == "local_llm" ? "local:\(localModel)" : "free")
  }
  static var summary: String {
    if ocr == "vlm" { return "VLM 看圖" }
    return (ocr == "manga_ocr" ? "日漫離線 OCR" : "iOS Vision OCR") + " + " + (engine == "local_llm" ? "本機模型" : engine == "llm" ? active?.name ?? "自訂 AI" : "Google 翻譯")
  }

  // MARK: 名詞表

  static func glossary(_ book: String) -> [String: String] { (p.map("mangaGlossaries")[book] as? [String: Any])?.mapValues { JSON.text($0) } ?? [:] }
  static func setGlossary(_ book: String, _ m: [String: String]) {
    var all = p.map("mangaGlossaries")
    all[book] = m.isEmpty ? nil : m
    p.set("mangaGlossaries", all)
  }

  // MARK: 提示詞

  static func langName(_ t: String) -> String { t == "zh_Hans" ? "简体中文" : "繁體中文（台灣常用口語）" }
  static func defaultPrompt(_ t: String) -> String {
    [
      "你是專業的漫畫在地化譯者，負責將漫畫對白翻譯為「\(t)」。",
      "請將輸入 JSON 中 `lines` 陣列裡每個元素的 `text` 翻譯為自然、流暢、符合漫畫閱讀節奏的對白。",
      "",
      "### 翻譯原則",
      "1. **口語自然，拒絕翻譯腔**：以「真人會這樣說出口」為最高標準。優先使用簡短、有節奏感的句子，貼合漫畫對話框的閱讀體驗，不要擅自加戲或強行使用過時的網路流行語。",
      "2. **貼合語境與語氣**：",
      "   - 請先通讀整頁所有 `lines`，推測場景氛圍以及角色間的關係（上下級、朋友、敵人等）再開始翻譯。",
      "   - 注意原文省略的主詞與語尾助詞（如敬語、粗魯語氣、撒嬌、猶豫），用\(t)對應的語氣詞與句型呈現。",
      "   - 擬聲詞與狀聲詞請依情境與情緒意譯，若為單純背景音效可簡短翻譯或依習慣保留。",
      "   - 一句話常拆在相鄰的兩格：先當成完整的一句理解，再照原本的順序分回兩格，讀起來要接得上。",
      "3. **OCR 容錯**：輸入文字可能包含 OCR 辨識錯誤（如形近字、漏字、多餘符號），請結合上下文還原真實語意後再翻譯，切勿照字面硬翻。",
      "",
      "### 專有名詞一致性",
      "- **沿用詞彙表**：`glossary` 欄位提供已確定的譯法（鍵為原文，值為譯文），遇到時必須嚴格沿用。",
      "- **收集新名詞**：將本次新出現（`glossary` 中沒有）的人名、地名、組織名、招式或特殊設定詞，收錄至 `names` 欄位（格式為 `\"原文\": \"譯文\"`）。",
      "  - 嚴格限制：只收錄確定是「專有名詞」的短詞，不超過 8 個字。絕對不要收錄一般名詞、形容詞、短句對白、擬聲詞、數字或符號。若無新名詞，請回傳空物件 `{}`。",
      "",
      "### 輸出格式",
      "- 只輸出一個合法的 JSON 物件，不要包含 Markdown 標記（如 ```json）或任何解釋文字。",
      "- 格式：`{\"lines\":[{\"id\":0,\"text\":\"譯文\"}],\"names\":{\"原文\":\"譯文\"}}`",
      "- `lines` 中每個 `id` 必須與輸入完全一致且恰好出現一次，不可遺漏或合併。",
    ].joined(separator: "\n")
  }
  static func prompt(_ target: String) -> String {
    let n = langName(target)
    if !customPrompt.isEmpty { return customPrompt.replacingOccurrences(of: "$target", with: n) }
    return defaultPrompt(n) + (extraPrompt.isEmpty ? "" : "\n補充要求：" + extraPrompt)
  }

  // MARK: 合併文字行

  static func isCJK(_ s: String) -> Bool { s.matches("[\\u3040-\\u30ff\\u3400-\\u9fff\\uac00-\\ud7af]") }
  private static func kana(_ s: String) -> Bool { s.matches("[\\u3040-\\u30ff]") }
  private static func hangul(_ s: String) -> Bool { s.matches("[\\uac00-\\ud7af]") }

  /// 零散的行併成同一個對話框：直排右到左、橫排上到下
  static func merge(_ raw: [MangaBox], source: String = "auto", aspect: Double) -> [MangaBox] {
    // 距離門檻是照一般頁面定的，條漫先換算成一般頁面的高度
    let k = max(aspect / 1.5, 1)
    func scale(_ l: [MangaBox], _ k: Double) -> [MangaBox] { l.map { MangaBox(text: $0.text, x: $0.x, y: $0.y * k, w: $0.w, h: $0.h * k, vertical: $0.vertical) } }
    return k == 1 ? merge(raw, source: source) : scale(merge(scale(raw, k), source: source), 1 / k)
  }
  static func merge(_ raw: [MangaBox], source: String = "auto") -> [MangaBox] {
    let b = raw.filter { !$0.text.trimmed.isEmpty && $0.w > 0.005 && $0.h > 0.005 }
    if b.isEmpty { return [] }
    let vert = b.map { upright($0, source) }
    var parent = Array(b.indices)
    func find(_ x: Int) -> Int {
      var x = x
      while parent[x] != x { x = parent[x] }
      return x
    }
    for i in b.indices {
      for j in (i + 1)..<max(b.count, i + 1) {
        let p = b[i], q = b[j]
        let xGap = max(0, p.x - q.right, q.x - p.right), yGap = max(0, p.y - q.bottom, q.y - p.bottom)
        let near: Bool
        if vert[i], vert[j] {
          near = min(p.bottom, q.bottom) - max(p.y, q.y) > -min(p.h, q.h) * 0.15 && xGap <= max(max(p.w, q.w) * 1.35, 0.032)
        } else if !vert[i], !vert[j] {
          near = min(p.right, q.right) - max(p.x, q.x) > -min(p.w, q.w) * 0.12 && yGap <= max(max(p.h, q.h) * 1.15, 0.025)
        } else {
          let c = min(p.w, p.h, q.w, q.h) * 0.8
          near = xGap <= c && yGap <= c
        }
        if near { parent[find(i)] = find(j) }
      }
    }
    let out = Dictionary(grouping: b.indices, by: find).values.compactMap { g in join(g.map { b[$0] }, source: source) }
    return order(out, japanese: source == "ja" || out.contains { kana($0.text) })
  }
  private static func upright(_ x: MangaBox, _ source: String) -> Bool {
    if hangul(x.text) || !isCJK(x.text) { return false }
    if x.vertical { return true }
    return x.h > x.w * 1.35 || (source == "ja" && x.h >= x.w * 1.05 && x.text.count >= 2)
  }
  /// 同一個對話框的幾行接成一段
  static func join(_ b: [MangaBox], source: String) -> MangaBox? {
    let vert = b.map { upright($0, source) }, g = Array(b.indices)
    if g.isEmpty { return nil }
    let up = g.filter { vert[$0] }.count * 2 >= g.count && g.contains { isCJK(b[$0].text) }
    // 先分欄（行）再排，避免容差比較不一致
    let line = g.map { up ? min(b[$0].w, 1) : b[$0].h }.min()! * 0.5
    var rows: [[Int]] = []
    for i in g.sorted(by: { up ? b[$0].cx > b[$1].cx : b[$0].cy < b[$1].cy }) {
      if let r = rows.last?.first, abs(up ? b[r].cx - b[i].cx : b[r].cy - b[i].cy) <= max(line, 0.004) { rows[rows.count - 1].append(i) } else { rows.append([i]) }
    }
    let l = rows.flatMap { $0.sorted { up ? b[$0].y < b[$1].y : b[$0].x < b[$1].x } }.map { b[$0] }
    let cjk = l.contains { isCJK($0.text) && !hangul($0.text) }
    let t = l.map(\.text.trimmed).joined(separator: cjk ? "" : " ").replacing("\\s+") { _ in " " }.trimmed
    if t.isEmpty { return nil }
    let x = l.map(\.x).min()!, y = l.map(\.y).min()!
    let w = min(max(l.map(\.right).max()! - x, 0.01), 1), h = min(max(l.map(\.bottom).max()! - y, 0.01), 1)
    return MangaBox(text: t, x: x, y: y, w: w, h: h, vertical: up && (h > w * 1.15 || b.contains(where: \.vertical)) && !hangul(t))
  }
  static func order(_ l: [MangaBox], japanese: Bool) -> [MangaBox] {
    l.sorted {
      let a = Int($0.y * 4), b = Int($1.y * 4)
      if a != b { return a < b }
      return $0.x == $1.x ? $0.y < $1.y : japanese ? $0.x > $1.x : $0.x < $1.x
    }
  }

  // MARK: 取色

  /// 對話框外緣的底色，與看得清楚的字色
  static func colors(_ i: Pixels, _ b: MangaBox) -> (UInt32, UInt32) {
    if i.width < 1 || i.height < 1 { return (0xFFFF_FFFF, 0xFF11_1111) }
    func at(_ v: Double, _ n: Int) -> Int { Int((min(max(v, 0), 1) * Double(n - 1)).rounded()) }
    let x0 = at(b.x - 0.008, i.width), x1 = at(b.right + 0.008, i.width), y0 = at(b.y - 0.008, i.height), y1 = at(b.bottom + 0.008, i.height)
    var c: [[Int]] = [[], [], []]
    for k in 0...6 {
      let sx = x0 + (x1 - x0) * k / 6, sy = y0 + (y1 - y0) * k / 6
      for (x, y) in [(sx, y0), (sx, y1), (x0, sy), (x1, sy)] {
        let o = (y * i.width + x) * 4
        for n in 0..<3 { c[n].append(Int(i.data[o + n])) }
      }
    }
    let at7 = Int(Double(c[0].count) * 0.7)
    var v = c.map { $0.sorted()[at7] }
    let lum = (0.299 * Double(v[0]) + 0.587 * Double(v[1]) + 0.114 * Double(v[2])) / 255
    if lum > 0.88, abs(v[0] - v[1]) < 18, abs(v[1] - v[2]) < 18 { v = [252, 252, 252] }
    return (0xFF00_0000 | UInt32(v[0]) << 16 | UInt32(v[1]) << 8 | UInt32(v[2]), lum >= 0.48 ? 0xFF11_1111 : 0xFFF7_F7F7)
  }

  struct Pixels: @unchecked Sendable {
    var data: [UInt8], width: Int, height: Int
    init(data: [UInt8], width: Int, height: Int) {
      self.data = data
      self.width = width
      self.height = height
    }
    init(_ i: CGImage) {
      width = i.width
      height = i.height
      var d = [UInt8](repeating: 255, count: width * height * 4)
      let w = width, h = height
      d.withUnsafeMutableBytes { p in
        let c = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        c?.draw(i, in: CGRect(x: 0, y: 0, width: w, height: h))
      }
      data = d
    }
  }

  // MARK: 辨識

  /// 一次辨識一頁，不佔住其他背景工作
  private static let eyes = DispatchQueue(label: "manga.vision", qos: .userInitiated)
  static func see(_ i: CGImage, _ lang: String) async throws -> [MangaBox] { try await withCheckedThrowingContinuation { c in eyes.async { c.resume(with: Result { try tall(i, lang) }) } } }

  /// 條漫太長會被縮到看不清，切成幾段分別辨識；重疊處重複的丟掉
  private static func tall(_ i: CGImage, _ lang: String) throws -> [MangaBox] {
    if i.height <= i.width * 5 / 2 { return try vision(i, lang) }
    let part = i.width * 3 / 2, step = part - i.width / 5, all = Double(i.height)
    var out: [MangaBox] = [], y = 0
    while true {
      let h = min(part, i.height - y)
      if let c = i.cropping(to: CGRect(x: 0, y: y, width: i.width, height: h)) {
        for var b in try vision(c, lang) {
          // 切在邊上的字留給完整的那一段
          if y > 0, b.y < 0.005 { continue }
          if y + h < i.height, b.bottom > 0.995 { continue }
          b.y = (Double(y) + b.y * Double(h)) / all
          b.h = b.h * Double(h) / all
          if !out.contains(where: { $0.x < b.cx && b.cx < $0.right && $0.y < b.cy && b.cy < $0.bottom }) { out.append(b) }
        }
      }
      if y + h >= i.height { return out }
      y += step
    }
  }
  static func vision(_ i: CGImage, _ lang: String) throws -> [MangaBox] {
    let r = VNRecognizeTextRequest()
    r.recognitionLevel = .accurate
    r.usesLanguageCorrection = true
    r.revision = VNRecognizeTextRequestRevision3
    r.automaticallyDetectsLanguage = lang == "auto"
    r.recognitionLanguages = ["ja": ["ja-JP", "en-US"], "ko": ["ko-KR", "en-US"], "en": ["en-US"]][lang] ?? ["ja-JP", "ko-KR", "en-US", "zh-Hant", "zh-Hans"]
    try VNImageRequestHandler(cgImage: i).perform([r])
    return (r.results ?? []).compactMap { o in
      guard let t = o.topCandidates(1).first?.string.trimmed, !t.isEmpty else { return nil }
      let b = o.boundingBox
      return MangaBox(text: t, x: b.minX, y: min(max(1 - b.maxY, 0), 1), w: b.width, h: b.height)
    }
  }

  // MARK: Google

  static func free(_ l: [String], source: String, target: String) async throws -> [String] {
    var chunks: [[String]] = [], n = 0
    for t in l {
      if chunks.isEmpty || chunks[chunks.count - 1].count >= 64 || n + t.count > 6000 {
        chunks.append([])
        n = 0
      }
      chunks[chunks.count - 1].append(t)
      n += t.count
    }
    var out: [String] = []
    for c in chunks {
      let body = c.map { "q=" + URLText.encodeComponent($0) }.joined(separator: "&")
      let u = "https://translate.googleapis.com/translate_a/t?client=dict-chrome-ex&sl=\(source)&tl=\(target == "zh_Hans" ? "zh-CN" : "zh-TW")"
      var last: Error = AppError("Google 翻譯失敗")
      var got: [String]?
      for k in 0..<3 where got == nil {
        if k > 0 { try await Task.sleep(nanoseconds: UInt64(k) * 500_000_000) }
        do {
          let (d, s, _, _) = try await HTTP.data(u, method: "POST", body: body, headers: ["Content-Type": "application/x-www-form-urlencoded; charset=utf-8", "User-Agent": "Mozilla/5.0"], timeout: 25)
          if s != 200 {
            last = AppError("Google 翻譯失敗：HTTP \(s)")
            if s != 429, s < 500 { break }
          } else if let r = googleReply(String(decoding: d, as: UTF8.self), c.count) { got = r } else { last = AppError("Google 翻譯回傳格式不符") }
        } catch { last = error }
      }
      guard let got else { throw last }
      out += got
    }
    return out
  }
  /// `["譯文"]` 或 `[["譯文","ja"]]`
  static func googleReply(_ raw: String, _ n: Int) -> [String]? {
    guard let l = JSON.parse(raw) as? [Any] else { return nil }
    func one(_ v: Any) -> String? { ((v as? String) ?? (v as? [Any])?.first as? String)?.trimmed }
    if n == 1 { return l.first.flatMap(one).map { [$0] } }
    let o = l.compactMap(one)
    return l.count == n && o.count == n ? o : nil
  }

  // MARK: OpenAI 相容

  struct Reply { var texts: [String], names: [String: String] = [:] }

  static func endpoint(_ b: String) -> String {
    let b = b.trimmed.removing("/+$")
    return b.isEmpty || b.hasSuffix("/chat/completions") ? b : b + "/chat/completions"
  }
  static func chat(_ messages: [[String: Any]], base: String, key: String, model: String, temperature: Double, what: String) async throws -> String {
    let u = endpoint(base)
    if u.isEmpty || model.isEmpty { throw AppError("請先到「漫畫翻譯 → 翻譯服務」填寫 API 網址與模型名稱") }
    var h = ["Content-Type": "application/json"]
    if !key.isEmpty { h["Authorization"] = "Bearer " + key }
    let (d, s, _, _) = try await HTTP.data(u, method: "POST", body: JSON.string(["model": model, "temperature": temperature, "messages": messages] as [String: Any]), headers: h, timeout: 60)
    let t = String(decoding: d, as: UTF8.self)
    if !(200..<300).contains(s) { throw AppError("\(what)失敗（HTTP \(s)）：\(t.prefix(160))") }
    let c = ((JSON.parse(t) as? [String: Any])?["choices"] as? [Any])?.first as? [String: Any]
    return JSON.text((c?["message"] as? [String: Any])?["content"]).trimmed
  }

  static func llm(_ l: [String], target: String, glossary: [String: String] = [:], context: [String] = [], temperature: Double = 0.2, base b: String? = nil, key k: String? = nil, model m: String? = nil) async throws -> Reply {
    if l.isEmpty { return Reply(texts: []) }
    var j: [String: Any] = ["lines": l.enumerated().map { ["id": $0, "text": $1] as [String: Any] }]
    if !glossary.isEmpty { j["glossary"] = glossary }
    if !context.isEmpty { j["context"] = context }
    let c = try await chat([["role": "system", "content": prompt(target)], ["role": "user", "content": JSON.string(j)]], base: b ?? base, key: k ?? key, model: m ?? model, temperature: temperature, what: "AI 翻譯")
    guard let r = parse(c, l.count, glossary) else { throw AppError("AI 回傳格式無法解析：\(c.prefix(200))") }
    return r
  }

  private static func unfence(_ s: String) -> String { s.removing("<think>[\\s\\S]*?</think>", .caseInsensitive).trimmed.removing("^```(?:json)?\\s*").removing("\\s*```$").trimmed }
  private static func cut(_ s: String, _ a: Character, _ z: Character) -> Any? {
    guard let i = s.firstIndex(of: a), let j = s.lastIndex(of: z), i < j else { return nil }
    return JSON.parse(String(s[i...j]))
  }
  static func parse(_ raw: String, _ n: Int, _ known: [String: String] = [:]) -> Reply? {
    let s = unfence(raw)
    if let o = cut(s, "{", "}") as? [String: Any], let l = o["lines"] as? [Any] {
      var t = [String?](repeating: nil, count: n)
      for (i, v) in l.enumerated() {
        let m = v as? [String: Any], id = m == nil ? i : (m!["id"] as? NSNumber)?.intValue ?? i
        if t.indices.contains(id), t[id] == nil { t[id] = JSON.text(m == nil ? v : m!["text"]).trimmed }
      }
      if t.contains(where: { $0 != nil }) {
        var names: [String: String] = [:]
        for (k, v) in o["names"] as? [String: Any] ?? [:] {
          let k = k.trimmed, v = JSON.text(v).trimmed, bad = "(^https?://|^\\d+[\\d\\s.\\-:]*$)"
          if k.isEmpty || v.isEmpty || k == v || k.count > 16 || v.count > 16 || k.matches(bad) || v.matches(bad) || known[k] != nil { continue }
          names[k] = v
        }
        return Reply(texts: t.map { $0 ?? "" }, names: names)
      }
    }
    if let l = cut(s, "[", "]") as? [Any], l.count == n { return Reply(texts: l.map { JSON.text($0).trimmed }) }
    let l = s.components(separatedBy: "\n").map { $0.removing("^\\s*\\d+[.)）、]\\s*").trimmed }.filter { !$0.isEmpty }
    return l.count == n ? Reply(texts: l) : nil
  }

  static func models(base: String, key: String) async throws -> [String] {
    var b = base.trimmed.removing("/+$")
    if b.isEmpty { throw AppError("請先填寫 API 網址") }
    if b.hasSuffix("/chat/completions") { b = b.removing("/chat/completions$") }
    let (d, s, _, _) = try await HTTP.data(b + "/models", headers: key.isEmpty ? [:] : ["Authorization": "Bearer " + key])
    if !(200..<300).contains(s) { throw AppError("取得模型清單失敗（HTTP \(s)）") }
    let j = JSON.parse(String(decoding: d, as: UTF8.self)), l = (j as? [String: Any])?["data"] as? [Any] ?? j as? [Any] ?? []
    return l.compactMap { filled((($0 as? [String: Any])?["id"] ?? $0) as? String) }.sorted()
  }

  // MARK: 看圖模型

  static func vlm(_ png: Data, target: String, glossary: [String: String]) async throws -> [MangaBox] {
    let g = glossary.isEmpty ? "" : "\n專有名詞對照：" + glossary.map { "\($0.key)=\($0.value)" }.joined(separator: "、")
    let t = "請辨識這張漫畫圖片中的所有對話氣泡與文字，將其翻譯為自然流暢的\(langName(target))。"
      + "僅輸出 JSON 陣列，格式為 [{\"box\":[ymin,xmin,ymax,xmax],\"text\":\"譯文\",\"vertical\":true}]，"
      + "其中 box 座標為 0 到 1000 的整數（左上為 0,0，右下為 1000,1000），vertical 表示原氣泡是否為直排。"
      + "不要輸出任何多餘解釋。" + g + (extraPrompt.isEmpty ? "" : "\n" + extraPrompt)
    let image: [String: Any] = ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + png.base64EncodedString()]]
    return regions(try await chat([["role": "user", "content": [["type": "text", "text": t], image]]], base: base, key: key, model: model, temperature: 0.1, what: "VLM 翻譯"))
  }
  static func regions(_ raw: String) -> [MangaBox] {
    (cut(unfence(raw), "[", "]") as? [Any] ?? []).compactMap { v in
      guard let m = v as? [String: Any], let t = filled(m["text"]), let b = (m["box"] as? [Any])?.compactMap({ ($0 as? NSNumber)?.doubleValue }), b.count >= 4 else { return nil }
      let c = b.map { min(max($0 / 1000, 0), 1) }, w = min(max(c[3] - c[1], 0.01), 1), h = min(max(c[2] - c[0], 0.01), 1)
      return MangaBox(text: t, x: c[1], y: c[0], w: w, h: h, vertical: m["vertical"] as? Bool == true || h > w * 1.4)
    }
  }
}

/// 翻譯結果：記憶體＋硬碟快取，同一頁同時只翻一次
@MainActor
final class MangaTranslator {
  static let shared = MangaTranslator()
  /// 有頁面翻好、開始翻或失敗；參數是圖片網址，nil 是全部
  static let changed = Notification.Name("manga.translated")

  /// 本機模型由 App 提供
  nonisolated(unsafe) static var localOCR: (MangaTrans.Pixels) async throws -> [MangaBox] = { _ in throw AppError("這個版本沒有離線辨識") }
  /// 找氣泡；沒有模型時是空的，照文字距離分
  nonisolated(unsafe) static var bubbles: (MangaTrans.Pixels) async throws -> [MangaFind] = { _ in [] }
  nonisolated(unsafe) static var localLLM: ([String], String, [String: String]) async throws -> [String] = { _, _, _ in throw AppError("這個版本沒有本機翻譯模型") }

  private var mem: [String: [MangaRegion]] = [:]
  private var running: [String: Task<[MangaRegion], Error>] = [:]
  private var errors: [String: String] = [:]
  private var recent: [String: [String]] = [:]
  private var job = 0
  private(set) var progress: (done: Int, total: Int)?

  private func key(_ b: String, _ u: String) -> String { "\(b)|\(u)|\(MangaTrans.target)|\(MangaTrans.tag)|2".md5 }
  func peek(_ b: String, _ u: String) -> [MangaRegion]? { mem[key(b, u)] }
  func busy(_ b: String, _ u: String) -> Bool { running[key(b, u)] != nil }
  func error(_ b: String, _ u: String) -> String? { errors[key(b, u)] }
  private func tell(_ u: String?) { NotificationCenter.default.post(name: Self.changed, object: u) }

  nonisolated static let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("manga_translations")
  nonisolated static func size() -> Int {
    ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []).reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
  }
  func clear() {
    mem = [:]
    errors = [:]
    try? FileManager.default.removeItem(at: Self.dir)
    tell(nil)
  }

  @discardableResult func page(_ book: String, _ url: String, force: Bool = false, _ image: @escaping @Sendable () async throws -> CGImage) async throws -> [MangaRegion] {
    let k = key(book, url)
    if !force, let m = mem[k] { return m }
    if let t = running[k] { return try await t.value }
    errors[k] = nil
    let ctx = recent[book] ?? []
    let t = Task.detached(priority: .userInitiated) { () throws -> [MangaRegion] in
      let f = Self.dir.appendingPathComponent(k + ".json")
      if !force, let d = try? Data(contentsOf: f), let j = JSON.parse(String(decoding: d, as: UTF8.self)) as? [String: Any], let l = j["regions"] as? [[String: Any]] { return l.map(MangaRegion.init(json:)) }
      let (r, last) = try await Self.work(book, try await image(), ctx)
      try? FileManager.default.createDirectory(at: Self.dir, withIntermediateDirectories: true)
      try? Data(JSON.string(["regions": r.map(\.json), "targetLang": MangaTrans.target, "engine": MangaTrans.tag, "ts": Int(Date().timeIntervalSince1970 * 1000)] as [String: Any]).utf8).write(to: f)
      await MainActor.run { if !last.isEmpty { MangaTranslator.shared.recent[book] = Array((ctx + last).suffix(6)) } }
      Log.add("漫譯：完成 \(r.count) 個氣泡（\(MangaTrans.tag)）")
      return r
    }
    running[k] = t
    tell(url)
    defer {
      running[k] = nil
      tell(url)
    }
    do {
      let r = try await t.value
      mem[k] = r
      return r
    } catch {
      errors[k] = error.localizedDescription
      Log.add("漫譯：失敗 \(error.localizedDescription)")
      throw error
    }
  }

  /// 塗色、擦字、可以排字的範圍
  private nonisolated static func region(_ px: MangaTrans.Pixels, _ i: MangaGroup.Item, _ t: String) -> MangaRegion {
    let c = MangaTrans.colors(px, i.box)
    var r = MangaRegion(box: i.box, text: t, bg: c.0, fg: c.1)
    let w = Double(px.width), h = Double(px.height), side = min(i.box.w * w, i.box.h * h)
    if !i.free, let s = MangaPaint.shape(px, i.box, i.bubble) {
      r.bg = s.bg
      r.fg = MangaPaint.light(s.bg) >= 0.48 ? 0xFF11_1111 : 0xFFF7_F7F7
      if !s.points.isEmpty {
        r.shape = s.points
        if let b = i.bubble { r.zone = b.union(i.box) } else {
          let x = stride(from: 0, to: s.points.count, by: 2).map { s.points[$0] }, y = stride(from: 1, to: s.points.count, by: 2).map { s.points[$0] }
          r.zone = MangaBox(text: "", x: x.min()!, y: y.min()!, w: x.max()! - x.min()!, h: y.max()! - y.min()!)
        }
      } else { r.zone = i.box.grow(side * 0.1 / w, side * 0.1 / h) }
      return r
    }
    // 底色不是單色：不蓋方塊，只把字擦掉
    if let p = MangaPaint.erase(px, i.box) {
      r.patch = p.png
      r.patchBox = p.box
      r.fg = p.dark ? 0xFF11_1111 : 0xFFF7_F7F7
      r.bg = p.dark ? 0xFFFF_FFFF : 0xFF11_1111
    }
    r.zone = i.box.grow(side * 0.12 / w, side * 0.12 / h)
    return r
  }
  /// 直排的轉成橫的再讀；氣泡裡明明有字卻沒讀到的，切下來放大再讀一次
  private nonisolated static func reread(_ i: CGImage, _ px: MangaTrans.Pixels, _ lines: [MangaBox], _ finds: [MangaFind], _ src: String) async throws -> [MangaBox] {
    var out = lines, n = 0
    let w = Double(i.width), h = Double(i.height), all = MangaGroup.clean(finds).filter { $0.kind != .bubble }
    if src == "auto" || src == "ja" {
      let up = all.map(\.box).filter { b in
        if b.h * h < b.w * w * 1.2 { return false }
        // 已經讀到橫的句子就不是直排
        return lines.filter { b.holds($0.cx, $0.cy, 0.05) && $0.w * w > $0.h * h * 1.2 }.reduce(0) { $0 + $1.text.count } < 3
      }
      if !up.isEmpty, let s = MangaUpright.sheet(px, up) {
        for (b, t) in zip(up, MangaUpright.texts(s, try await MangaTrans.see(s.image, src), up.count)) where MangaTrans.isCJK(t) {
          let had = out.filter { b.holds($0.cx, $0.cy, 0.05) }.reduce(0) { $0 + $1.text.count }
          if t.count < had { continue }
          out.removeAll { b.holds($0.cx, $0.cy, 0.05) }
          out.append(MangaBox(text: t, x: b.x, y: b.y, w: b.w, h: b.h, vertical: true))
        }
      }
    }
    let now = out
    for f in all where f.kind == .text && n < 12 && !now.contains(where: { f.box.holds($0.cx, $0.cy, 0.05) }) {
      n += 1
      let b = f.box.grow(f.box.w * 0.08, f.box.h * 0.08), r = CGRect(x: b.x * w, y: b.y * h, width: b.w * w, height: b.h * h).integral
      guard let c = i.cropping(to: r), let big = zoom(c) else { continue }
      for var x in try await MangaTrans.see(big, src) {
        (x.x, x.y, x.w, x.h) = ((r.minX + x.x * r.width) / w, (r.minY + x.y * r.height) / h, x.w * r.width / w, x.h * r.height / h)
        out.append(x)
      }
    }
    return out
  }
  private nonisolated static func zoom(_ c: CGImage) -> CGImage? {
    let k = min(max(700 / Double(max(c.width, c.height)), 1), 3), w = Int(Double(c.width) * k), h = Int(Double(c.height) * k)
    guard let x = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
    x.interpolationQuality = .high
    x.draw(c, in: CGRect(x: 0, y: 0, width: w, height: h))
    return x.makeImage()
  }

  private nonisolated static func work(_ book: String, _ i: CGImage, _ ctx: [String]) async throws -> ([MangaRegion], [String]) {
    let target = MangaTrans.target, src = MangaTrans.source, g = MangaTrans.glossary(book)
    let px = MangaTrans.Pixels(i), t0 = Date()
    var finds: [MangaFind] = []
    do { finds = try await bubbles(px) } catch { Log.add("漫譯：找氣泡失敗，改照文字距離分：\(error.localizedDescription)") }
    Perf.add("漫譯：找氣泡", t0)
    func home(_ b: MangaBox) -> MangaGroup.Item {
      let o = MangaGroup.bubble(b.cx, b.cy, finds)
      return .init(box: b, bubble: o, free: o == nil && finds.contains { $0.kind == .free && $0.box.holds(b.cx, b.cy) })
    }
    if MangaTrans.ocr == "vlm" {
      guard let d = jpeg(i, 1400) else { throw AppError("無法編碼圖片") }
      return (try await MangaTrans.vlm(d, target: target, glossary: g).map { b in
        var o = b
        o.text = ""
        return region(px, home(o), b.text)
      }, [])
    }
    let l: [MangaGroup.Item]
    if MangaTrans.ocr == "manga_ocr" { l = try await localOCR(px).map(home) } else {
      let lines = try await reread(i, px, try await MangaTrans.see(i, src), finds, src)
      l = MangaGroup.items(lines, finds, source: src, aspect: Double(i.height) / Double(max(i.width, 1)))
    }
    if l.isEmpty { return ([], []) }
    let out = try await translate(book, l, ctx, target, src, g), t1 = Date()
    let r = l.enumerated().map { region(px, $1, out.indices.contains($0) ? filled(out[$0]) ?? $1.box.text : $1.box.text) }
    Perf.add("漫譯：塗色與擦字", t1)
    return (r, out.filter { !$0.trimmed.isEmpty })
  }
  private nonisolated static func translate(_ book: String, _ l: [MangaGroup.Item], _ ctx: [String], _ target: String, _ src: String, _ g: [String: String]) async throws -> [String] {
    if MangaTrans.engine == "llm" {
      let r = try await MangaTrans.llm(l.map(\.box.text), target: target, glossary: g, context: ctx)
      if MangaTrans.autoGlossary, !r.names.isEmpty {
        await MainActor.run { MangaTrans.setGlossary(book, MangaTrans.glossary(book).merging(r.names) { a, _ in a }) }
        Log.add("漫譯：自動收錄 \(r.names.count) 個專有名詞：\(r.names.keys.joined(separator: "、"))")
      }
      return r.texts
    }
    // 一句一句翻的引擎看不到前後文，拆成兩格的句子先接起來再翻
    let p = MangaGroup.pairs(l), text = p.map { $0.count == 1 ? l[$0[0]].box.text : MangaGroup.join(l[$0[0]].box.text, l[$0[1]].box.text) }
    let got = MangaTrans.engine == "local_llm" ? try await localLLM(text, target, g) : try await MangaTrans.free(text, source: src, target: target)
    var out = l.map(\.box.text)
    for (k, x) in p.enumerated() where got.indices.contains(k) {
      if x.count == 1 { out[x[0]] = got[k] } else { (out[x[0]], out[x[1]]) = MangaGroup.split(got[k], out[x[0]].count, out[x[1]].count) }
    }
    return out
  }

  // MARK: 單獨一句

  /// 改一句：換譯文、藏起來
  func edit(_ book: String, _ url: String, _ n: Int, _ f: (inout MangaRegion) -> Void) {
    let k = key(book, url)
    guard var l = mem[k], l.indices.contains(n) else { return }
    f(&l[n])
    mem[k] = l
    try? Data(JSON.string(["regions": l.map(\.json), "targetLang": MangaTrans.target, "engine": MangaTrans.tag, "ts": Int(Date().timeIntervalSince1970 * 1000)] as [String: Any]).utf8).write(to: Self.dir.appendingPathComponent(k + ".json"))
    tell(url)
  }
  /// 重翻一句；原文可以先改過
  func again(_ book: String, _ url: String, _ n: Int, _ source: String) async throws -> String {
    guard let l = peek(book, url), l.indices.contains(n) else { throw AppError("這一頁還沒翻好") }
    let g = MangaTrans.glossary(book), target = MangaTrans.target
    let t: String?
    switch MangaTrans.ocr == "vlm" ? "llm" : MangaTrans.engine {
    case "llm":
      // 整頁的原文和譯文都給它參考，溫度高一點才不會翻出一樣的
      let page = l.enumerated().filter { $0.offset != n && !$0.element.text.isEmpty }.map { $0.element.box.text.isEmpty ? $0.element.text : "\($0.element.box.text) → \($0.element.text)" }
      t = try await MangaTrans.llm([source], target: target, glossary: g, context: page + ["上次翻成「\(l[n].text)」，請換一個更好的說法"], temperature: 0.7).texts.first
    case "local_llm": t = try await Self.localLLM([source], target, g).first
    default: t = try await MangaTrans.free([source], source: MangaTrans.source, target: target).first
    }
    guard let t = filled(t) else { throw AppError("翻譯服務沒有回傳內容") }
    edit(book, url, n) {
      $0.text = t
      $0.box.text = source
    }
    return t
  }

  private nonisolated static func jpeg(_ i: CGImage, _ side: Int) -> Data? {
    let d = NSMutableData()
    guard let c = CGImageDestinationCreateWithData(d, "public.jpeg" as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(c, i, [kCGImageDestinationImageMaxPixelSize: side, kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
    return CGImageDestinationFinalize(c) ? d as Data : nil
  }

  /// 整話依序翻，不並行
  func chapter(_ book: String, _ l: [(String, @Sendable () async throws -> CGImage)]) {
    if l.isEmpty { return }
    job += 1
    let me = job
    progress = (0, l.count)
    tell(nil)
    Task {
      for (i, x) in l.enumerated() {
        if job != me { return }
        _ = try? await page(book, x.0, x.1)
        if job != me { return }
        progress = (i + 1, l.count)
        tell(nil)
      }
      progress = nil
      tell(nil)
    }
  }
  func cancel() {
    job += 1
    progress = nil
    tell(nil)
  }
}

/// 本機模型共用的小工具
enum LocalTrans {
  /// YOLOv5 格式的輸出 → 對話框（0…1），重疊的留信心高的
  static func boxes(_ f: [Float], cols: Int, w: Int, h: Int, conf: Float = 0.35, iou: Double = 0.35) -> [MangaBox] {
    var l: [(Float, MangaBox)] = []
    for o in stride(from: 0, to: f.count - cols + 1, by: cols) where f[o + 4] >= conf {
      let c = f[o + 4] * (f[(o + 5)..<(o + cols)].max() ?? 0)
      if c < conf { continue }
      func n(_ v: Float, _ s: Int) -> Double { min(max(Double(v) / Double(s), 0), 1) }
      let x0 = n(f[o] - f[o + 2] / 2, w), x1 = n(f[o] + f[o + 2] / 2, w), y0 = n(f[o + 1] - f[o + 3] / 2, h), y1 = n(f[o + 1] + f[o + 3] / 2, h)
      if x1 - x0 < 0.012 || y1 - y0 < 0.012 { continue }
      l.append((c, MangaBox(text: "", x: x0, y: y0, w: x1 - x0, h: y1 - y0)))
    }
    var keep: [MangaBox] = []
    for (_, a) in l.sorted(by: { $0.0 > $1.0 }) {
      let hit = keep.contains { b in
        let i = max(0, min(a.right, b.right) - max(a.x, b.x)) * max(0, min(a.bottom, b.bottom) - max(a.y, b.y)), s = a.w * a.h, t = b.w * b.h
        return i > 0 && (i / (s + t - i) >= iou || i / min(s, t) >= 0.78)
      }
      if !hit { keep.append(a) }
    }
    return keep
  }
  static func decode(_ ids: [Int], _ vocab: [String]) -> String {
    ids.filter { $0 >= 5 && $0 < vocab.count }.map { vocab[$0] }.filter { !($0.hasPrefix("[") && $0.hasSuffix("]")) }.map { $0.hasPrefix("##") ? $0.dropPrefix(2) : $0 }.joined()
      .removing("\\s+").replacing("\\.{2,}") { _ in "…" }.replacingOccurrences(of: "⋯", with: "…").trimmed
  }
  /// 去掉思考、前綴和引號
  static func clean(_ raw: String) -> String {
    var s = raw.removing("<think>[\\s\\S]*?</think>", .caseInsensitive).removing("<think>[\\s\\S]*$", .caseInsensitive).trimmed
    s = s.removing("^(譯文|译文|翻譯|翻译|結果|结果|Translation)\\s*[:：]\\s*", .caseInsensitive)
    for (a, b) in [("「", "」"), ("\"", "\""), ("“", "”")] where s.count >= 2 && s.hasPrefix(a) && s.hasSuffix(b) { return String(s.dropFirst().dropLast()).trimmed }
    return s.trimmed
  }
  static func messages(_ family: String, _ text: String, _ target: String, _ g: [String: String]) -> [(role: String, text: String)] {
    let lang = target == "zh_Hans" ? "简体中文" : "繁體中文", hint = g.isEmpty ? "" : "\n專有名詞對照：" + g.map { "\($0.key)=\($0.value)" }.joined(separator: "、")
    switch family {
    case "sakura":
      let l = g.map { "\($0.key)->\($0.value)" }.joined(separator: "\n")
      return [
        ("system", "你是一个轻小说翻译模型，可以流畅通顺地以日本轻小说的风格将日文翻译成简体中文，并联系上下文正确使用人称代词，不擅自添加原文中没有的代词。"),
        ("user", (l.isEmpty ? "" : "根据以下术语表（可以为空）：\n\(l)\n") + "将下面的日文文本翻译成中文：" + text),
      ]
    case "hymt": return [("user", "将以下漫画对白翻译为自然流畅的\(lang)，只输出译文，不要解释。\(hint)\n\(text)")]
    default: return [("system", "你是漫畫翻譯。將輸入的漫畫對白翻成自然口語的\(lang)，只輸出譯文，不要解釋。\(hint)"), ("user", text + (family == "qwen3" ? " /no_think" : ""))]
    }
  }
}
