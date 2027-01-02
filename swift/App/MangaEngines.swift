import Foundation
import OnnxRuntimeBindings
import llama

/// 日漫離線辨識：comic-text-detector 找對話框，manga-ocr 讀字。一次只跑一頁
final class MangaOCR: @unchecked Sendable {
  static let shared = MangaOCR()
  private let queue = DispatchQueue(label: "manga.ocr", qos: .userInitiated)
  private var env: ORTEnv?, det: ORTSession?, enc: ORTSession?, dec: ORTSession?, vocab: [String] = []

  func unload() {
    queue.async { [self] in
      det = nil
      enc = nil
      dec = nil
      vocab = []
    }
  }
  func run(_ p: MangaTrans.Pixels) async throws -> [MangaBox] { try await withCheckedThrowingContinuation { c in queue.async { c.resume(with: Result { try self.work(p) }) } } }

  private func open() throws {
    if det != nil, enc != nil, dec != nil { return }
    let m = LocalModel.ocr, d = LocalModels.dir(m)
    if !LocalModels.ready(m) { throw AppError("尚未下載「日漫離線 OCR 模型包」（約 201 MB），請到「漫畫翻譯 → 離線模型管理」下載") }
    let e = try env ?? ORTEnv(loggingLevel: .warning)
    env = e
    let o = try ORTSessionOptions()
    try o.setIntraOpNumThreads(Int32(min(max(ProcessInfo.processInfo.processorCount - 1, 1), 4)))
    func s(_ n: String) throws -> ORTSession { try ORTSession(env: e, modelPath: d.appendingPathComponent(n).path, sessionOptions: o) }
    det = try s("comic-text-detector.onnx")
    enc = try s("encoder_model_quantized.onnx")
    dec = try s("decoder_model_quantized.onnx")
    vocab = try String(contentsOf: d.appendingPathComponent("vocab.txt"), encoding: .utf8).replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n")
  }
  private func tensor(_ l: [Float], _ s: [Int]) throws -> ORTValue { try ORTValue(tensorData: NSMutableData(data: l.withUnsafeBytes { Data($0) }), elementType: .float, shape: s.map { NSNumber(value: $0) }) }
  private func ints(_ l: [Int64]) throws -> ORTValue { try ORTValue(tensorData: NSMutableData(data: l.withUnsafeBytes { Data($0) }), elementType: .int64, shape: [1, NSNumber(value: l.count)]) }
  private func shape(_ v: ORTValue) throws -> [Int] { try v.tensorTypeAndShapeInfo().shape.map(\.intValue) }

  private func work(_ p: MangaTrans.Pixels) throws -> [MangaBox] {
    try open()
    let n = 1024, k = min(Double(n) / Double(p.width), Double(n) / Double(p.height))
    let w = min(max(Int((Double(p.width) * k).rounded()), 1), n), h = min(max(Int((Double(p.height) * k).rounded()), 1), n)
    var t = [Float](repeating: 0, count: 3 * n * n)
    for y in 0..<h {
      let row = min(y * p.height / h, p.height - 1) * p.width
      for x in 0..<w {
        let s = (row + min(x * p.width / w, p.width - 1)) * 4, o = y * n + x
        for c in 0..<3 { t[c * n * n + o] = Float(p.data[s + c]) / 255 }
      }
    }
    let boxes = try autoreleasepool { () -> [MangaBox] in
      let out = try det!.run(withInputs: [det!.inputNames()[0]: try tensor(t, [1, 3, n, n])], outputNames: Set(try det!.outputNames()), runOptions: nil)
      for v in out.values {
        let s = try shape(v)
        if s.count == 3, s[2] >= 6 { return LocalTrans.boxes(floats(try v.tensorData() as Data), cols: s[2], w: w, h: h) }
      }
      return []
    }
    return try MangaTrans.order(boxes, japanese: true).compactMap { b in
      try autoreleasepool {
        var b = b
        b.text = try read(p, b)
        b.vertical = b.h > b.w * 1.15
        return b.text.isEmpty ? nil : b
      }
    }
  }
  private func floats(_ d: Data) -> [Float] { d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) } }

  private func read(_ p: MangaTrans.Pixels, _ b: MangaBox) throws -> String {
    let n = 224, px = b.w * 0.04, py = b.h * 0.04
    let x0 = max(b.x - px, 0) * Double(p.width), y0 = max(b.y - py, 0) * Double(p.height)
    let cw = max(min(b.right + px, 1) * Double(p.width) - x0, 1), ch = max(min(b.bottom + py, 1) * Double(p.height) - y0, 1)
    var t = [Float](repeating: 0, count: 3 * n * n)
    for y in 0..<n {
      let sy = min(max(Int(y0 + (Double(y) + 0.5) * ch / Double(n)), 0), p.height - 1)
      for x in 0..<n {
        let s = (sy * p.width + min(max(Int(x0 + (Double(x) + 0.5) * cw / Double(n)), 0), p.width - 1)) * 4
        let v = ((0.299 * Float(p.data[s]) + 0.587 * Float(p.data[s + 1]) + 0.114 * Float(p.data[s + 2])) / 255 - 0.5) * 2
        for c in 0..<3 { t[(c * n + y) * n + x] = v }
      }
    }
    let out = try enc!.run(withInputs: [enc!.inputNames()[0]: try tensor(t, [1, 3, n, n])], outputNames: Set(try enc!.outputNames()), runOptions: nil)
    guard let hidden = out["last_hidden_state"] ?? out.values.first else { return "" }
    let want = try dec!.inputNames(), mask = want.contains("encoder_attention_mask") ? try ints([Int64](repeating: 1, count: try shape(hidden)[1])) : nil
    var ids: [Int64] = [2]
    for _ in 0..<64 {
      let next = try autoreleasepool { () -> Int64 in
        var feed = ["input_ids": try ints(ids), "encoder_hidden_states": hidden]
        if want.contains("attention_mask") { feed["attention_mask"] = try ints([Int64](repeating: 1, count: ids.count)) }
        if let mask { feed["encoder_attention_mask"] = mask }
        let o = try dec!.run(withInputs: feed, outputNames: ["logits"], runOptions: nil)
        guard let l = o["logits"], let size = try shape(l).last else { return 3 }
        return (try l.tensorData() as Data).withUnsafeBytes { p in
          let f = p.bindMemory(to: Float.self), a = (ids.count - 1) * size
          var best = 3, top = -Float.infinity
          for i in 0..<size where a + i < f.count && f[a + i] > top {
            top = f[a + i]
            best = i
          }
          return Int64(best)
        }
      }
      if next == 3 || next == 0 { break }
      ids.append(next)
    }
    return LocalTrans.decode(ids.map(Int.init), vocab)
  }
}

/// 找出氣泡、氣泡裡的字、氣泡外的字（模型內附，10.6 MB）
final class BubbleFinder: @unchecked Sendable {
  static let shared = BubbleFinder()
  private let queue = DispatchQueue(label: "manga.bubbles", qos: .userInitiated)
  private var env: ORTEnv?, net: ORTSession?

  func unload() { queue.async { self.net = nil } }
  func run(_ p: MangaTrans.Pixels) async throws -> [MangaFind] { try await withCheckedThrowingContinuation { c in queue.async { c.resume(with: Result { try self.work(p) }) } } }

  private func work(_ p: MangaTrans.Pixels) throws -> [MangaFind] {
    if net == nil {
      guard let u = Bundle.main.url(forResource: "bubbles", withExtension: "onnx") else { return [] }
      let e = try env ?? ORTEnv(loggingLevel: .warning), o = try ORTSessionOptions()
      env = e
      try o.setIntraOpNumThreads(Int32(min(max(ProcessInfo.processInfo.processorCount - 1, 1), 4)))
      net = try ORTSession(env: e, modelPath: u.path, sessionOptions: o)
    }
    // 條漫太長會縮到看不清，切成幾段
    let part = p.width * 8 / 5
    if p.height <= p.width * 11 / 5 { return try look(p, 0, p.height) }
    var out: [MangaFind] = [], y = 0
    while true {
      let h = min(part, p.height - y)
      // 切在邊上的留給完整的那一段
      out += try look(p, y, h).filter { f in
        let a = f.box.y * Double(p.height) - Double(y), b = f.box.bottom * Double(p.height) - Double(y)
        return !(y > 0 && a < 4) && !(y + h < p.height && b > Double(h) - 4)
      }
      if y + h >= p.height { return out }
      y += part * 3 / 4
    }
  }
  private func look(_ p: MangaTrans.Pixels, _ top: Int, _ h: Int) throws -> [MangaFind] {
    let n = 640, w = p.width
    var t = [Float](repeating: 0, count: 3 * n * n)
    p.data.withUnsafeBufferPointer { d in
      for y in 0..<n {
        let y0 = top + y * h / n, y1 = max(top + (y + 1) * h / n, y0 + 1)
        for x in 0..<n {
          let x0 = x * w / n, x1 = max((x + 1) * w / n, x0 + 1)
          var s = (0, 0, 0)
          for yy in y0..<y1 {
            for xx in x0..<x1 {
              let o = (yy * w + xx) * 4
              s = (s.0 + Int(d[o]), s.1 + Int(d[o + 1]), s.2 + Int(d[o + 2]))
            }
          }
          let k = Float((y1 - y0) * (x1 - x0)) * 255, i = y * n + x
          t[i] = Float(s.0) / k
          t[n * n + i] = Float(s.1) / k
          t[2 * n * n + i] = Float(s.2) / k
        }
      }
    }
    return try autoreleasepool {
      let size: [Int64] = [Int64(w), Int64(h)]
      let out = try net!.run(withInputs: [
        "images": try ORTValue(tensorData: NSMutableData(data: t.withUnsafeBytes { Data($0) }), elementType: .float, shape: [1, 3, NSNumber(value: n), NSNumber(value: n)]),
        "orig_target_sizes": try ORTValue(tensorData: NSMutableData(data: size.withUnsafeBytes { Data($0) }), elementType: .int64, shape: [1, 2]),
      ], outputNames: ["labels", "boxes", "scores"], runOptions: nil)
      guard let l = out["labels"], let b = out["boxes"], let s = out["scores"] else { return [] }
      let kinds = (try l.tensorData() as Data).withUnsafeBytes { Array($0.bindMemory(to: Int64.self)) }
      let box = (try b.tensorData() as Data).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }, score = (try s.tensorData() as Data).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
      let W = Double(w), H = Double(h), all = Double(p.height)
      return score.indices.compactMap { i -> MangaFind? in
        guard let k = MangaFind.Kind(rawValue: Int(kinds[i])), score[i] >= (k == .bubble ? 0.35 : 0.33) else { return nil }
        let x0 = min(max(Double(box[i * 4]), 0), W), y0 = min(max(Double(box[i * 4 + 1]), 0), H), x1 = min(max(Double(box[i * 4 + 2]), 0), W), y1 = min(max(Double(box[i * 4 + 3]), 0), H)
        if x1 - x0 < 10 || y1 - y0 < 10 { return nil }
        return MangaFind(k, MangaBox(text: "", x: x0 / W, y: (Double(top) + y0) / all, w: (x1 - x0) / W, h: (y1 - y0) / all), Double(score[i]))
      }
    }
  }
}

/// 本機 GGUF 翻譯模型，一句一句翻
final class LocalLLM: @unchecked Sendable {
  static let shared = LocalLLM()
  private let queue = DispatchQueue(label: "local.llm", qos: .userInitiated)
  private var model: OpaquePointer?, ctx: OpaquePointer?, path = ""
  private static let start: Void = llama_backend_init()

  func unload() { queue.async { self.drop() } }
  private func drop() {
    if let ctx { llama_free(ctx) }
    if let model { llama_model_free(model) }
    ctx = nil
    model = nil
    path = ""
  }
  func run(_ l: [String], _ target: String, _ g: [String: String]) async throws -> [String] { try await withCheckedThrowingContinuation { c in queue.async { c.resume(with: Result { try self.work(l, target, g) }) } } }

  private func work(_ l: [String], _ target: String, _ g: [String: String]) throws -> [String] {
    let u: URL, family: String
    if MangaTrans.localModel == "custom" {
      guard let c = LocalModels.custom else { throw AppError("尚未匯入自訂 GGUF 模型，請到「漫畫翻譯 → 離線模型管理」下載或匯入") }
      let n = c.lastPathComponent.lowercased()
      u = c
      family = n.contains("sakura") ? "sakura" : n.contains("hy-mt") || n.contains("hymt") ? "hymt" : n.contains("qwen3") ? "qwen3" : "custom"
    } else {
      let m = LocalModels.selected
      if !LocalModels.ready(m) { throw AppError("尚未下載「\(m.name)」，請到「漫畫翻譯 → 離線模型管理」下載") }
      u = LocalModels.dir(m).appendingPathComponent(m.files[0].name)
      family = m.family
    }
    if path != u.path || ctx == nil {
      drop()
      _ = Self.start
      var mp = llama_model_default_params()
      #if targetEnvironment(simulator)
        mp.n_gpu_layers = 0
      #endif
      guard let m = llama_model_load_from_file(u.path, mp) else { throw AppError("本機翻譯模型載入失敗，檔案可能不完整") }
      var cp = llama_context_default_params()
      cp.n_ctx = 2048
      cp.n_batch = 2048
      // 留兩個核心給畫面
      cp.n_threads = Int32(max(ProcessInfo.processInfo.processorCount - 2, 1))
      cp.n_threads_batch = cp.n_threads
      guard let c = llama_init_from_model(m, cp) else {
        llama_model_free(m)
        throw AppError("記憶體不足，換小一點的模型試試")
      }
      model = m
      ctx = c
      path = u.path
      Log.add("漫譯模型：載入 \(u.lastPathComponent)")
    }
    return try l.map { t in
      if t.trimmed.isEmpty { return "" }
      let s = LocalTrans.clean(try generate(LocalTrans.messages(family, t, target, g)))
      return ChineseConvert.shared.convert(s.isEmpty ? t : s, target == "zh_Hans" ? "t2s" : "s2tw")
    }
  }

  private func prompt(_ l: [(role: String, text: String)]) -> String {
    var keep: [UnsafeMutablePointer<CChar>] = []
    defer { keep.forEach { free($0) } }
    func c(_ s: String) -> UnsafePointer<CChar>? {
      keep.append(strdup(s))
      return UnsafePointer(keep.last!)
    }
    let chat = l.map { llama_chat_message(role: c($0.role), content: c($0.text)) }, tmpl = llama_model_chat_template(model, nil)
    var buf = [CChar](repeating: 0, count: 16384)
    let n = llama_chat_apply_template(tmpl, chat, chat.count, true, &buf, Int32(buf.count))
    if n > 0, Int(n) <= buf.count { return String(decoding: buf.prefix(Int(n)).map { UInt8(bitPattern: $0) }, as: UTF8.self) }
    // 範本認不得時用最常見的 ChatML
    return l.map { "<|im_start|>\($0.role)\n\($0.text)<|im_end|>\n" }.joined() + "<|im_start|>assistant\n"
  }

  private func generate(_ l: [(role: String, text: String)]) throws -> String {
    guard let ctx, let model, let vocab = llama_model_get_vocab(model) else { throw AppError("模型沒有載入") }
    let p = prompt(l), size = Int32(p.utf8.count)
    var tokens = [llama_token](repeating: 0, count: Int(size) + 16)
    let n = llama_tokenize(vocab, p, size, &tokens, Int32(tokens.count), true, true)
    if n <= 0 || n > 1700 { throw AppError("這句太長，本機模型翻不了") }
    tokens = Array(tokens.prefix(Int(n)))
    llama_memory_clear(llama_get_memory(ctx), true)
    let s = llama_sampler_chain_init(llama_sampler_chain_default_params())!
    defer { llama_sampler_free(s) }
    llama_sampler_chain_add(s, llama_sampler_init_top_k(40))
    llama_sampler_chain_add(s, llama_sampler_init_top_p(0.9, 1))
    llama_sampler_chain_add(s, llama_sampler_init_temp(0.2))
    llama_sampler_chain_add(s, llama_sampler_init_dist(42))
    var out: [UInt8] = [], piece = [CChar](repeating: 0, count: 256)
    for _ in 0..<256 {
      let r = tokens.withUnsafeMutableBufferPointer { llama_decode(ctx, llama_batch_get_one($0.baseAddress, Int32($0.count))) }
      if r != 0 { throw AppError("本機模型運算失敗") }
      let t = llama_sampler_sample(s, ctx, -1)
      if llama_vocab_is_eog(vocab, t) { break }
      let k = llama_token_to_piece(vocab, t, &piece, Int32(piece.count), 0, false)
      if k > 0 { out += piece.prefix(Int(k)).map { UInt8(bitPattern: $0) } }
      tokens = [t]
    }
    return String(decoding: out, as: UTF8.self)
  }
}
