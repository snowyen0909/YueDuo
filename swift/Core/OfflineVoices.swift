import Foundation

/// 可以直接下載的離線語音（sherpa-onnx 官方發佈）
struct RecommendedVoice: Identifiable {
  var id: String, name: String, desc: String, mb: Int
  var url: String { "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/\(id).tar.bz2" }
  static let all = [
    RecommendedVoice(id: "vits-icefall-zh-aishell3", name: "AISHELL-3 中文", desc: "174 種聲音，檔案最小（音質普通）", mb: 32),
    RecommendedVoice(id: "sherpa-onnx-vits-zh-ll", name: "中文 5 人", desc: "5 種中文聲音", mb: 119),
    RecommendedVoice(id: "vits-melo-tts-zh_en", name: "MeloTTS 中英", desc: "中英文混合，音質好", mb: 167),
    RecommendedVoice(id: "kokoro-int8-multi-lang-v1_1", name: "Kokoro 多語", desc: "103 種中英文聲音，音質最好", mb: 147),
  ]
  static var kokoro: RecommendedVoice { all[3] }
}

/// Kokoro 裡挑過的中文聲音
struct KokoroVoice: Identifiable {
  var id: Int, name: String, note: String, gender: VoiceGender, age: VoiceAge
  static let all = [
    KokoroVoice(id: 95, name: "沉舟", note: "男 · 青年 · 穩、清", gender: .male, age: .young),
    KokoroVoice(id: 96, name: "松風", note: "男 · 中年 · 厚、緩", gender: .male, age: .adult),
    KokoroVoice(id: 97, name: "青崖", note: "男 · 青年 · 朗、澈", gender: .male, age: .young),
    KokoroVoice(id: 98, name: "長亭", note: "男 · 老年 · 沉、厚", gender: .male, age: .elder),
    KokoroVoice(id: 45, name: "清荷", note: "女 · 青年 · 甜、柔", gender: .female, age: .young),
    KokoroVoice(id: 46, name: "靜姝", note: "女 · 中年 · 淨、雅", gender: .female, age: .adult),
    KokoroVoice(id: 47, name: "慈雲", note: "女 · 老年 · 暖、緩", gender: .female, age: .elder),
    KokoroVoice(id: 48, name: "銀杏", note: "女 · 老年 · 沙、穩", gender: .female, age: .elder),
    KokoroVoice(id: 49, name: "晚晴", note: "女 · 青年 · 亮、輕", gender: .female, age: .young),
    KokoroVoice(id: 50, name: "素秋", note: "女 · 中年 · 溫、靜", gender: .female, age: .adult),
  ]
}

/// 裝好的離線語音模型；files 是相對於自己資料夾的路徑，逗號分隔
struct OfflineVoice: Identifiable, Equatable {
  var id: String, name: String, kind: String, files: [String: String]
  var speakers = 1, rate = 0
  var label: String { ["kokoro": "Kokoro", "matcha": "Matcha", "zipvoice": "ZipVoice 複刻"][kind] ?? "VITS" }

  private static let kv = "tts.voices"
  static var root: URL { folder("tts_voices") }
  static func folder(_ n: String) -> URL {
    var u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(n)
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    var v = URLResourceValues()
    v.isExcludedFromBackup = true
    try? u.setResourceValues(v)
    return u
  }
  var dir: URL { Self.root.appendingPathComponent(id) }

  static var all: [OfflineVoice] {
    get {
      (JSON.parse(KvStore.shared.get(kv) ?? "") as? [[String: Any]] ?? []).map { j in
        OfflineVoice(
          id: JSON.text(j["id"]), name: JSON.text(j["name"]), kind: JSON.text(j["kind"]), files: (j["files"] as? [String: Any] ?? [:]).mapValues { JSON.text($0) },
          speakers: max((j["numSpeakers"] as? NSNumber)?.intValue ?? 1, 1), rate: (j["sampleRate"] as? NSNumber)?.intValue ?? 0)
      }
    }
    set { KvStore.shared.put(kv, JSON.string(newValue.map { ["id": $0.id, "name": $0.name, "kind": $0.kind, "dir": $0.id, "files": $0.files, "numSpeakers": $0.speakers, "sampleRate": $0.rate] as [String: Any] })) }
  }
  /// `模型#聲音編號`，沒寫編號就用設定裡的
  static func parse(_ v: String) -> (voice: OfflineVoice, sid: Int, explicit: Bool)? {
    if v.isEmpty { return nil }
    let l = all, h = v.lastIndex(of: "#")
    if let h, let x = l.first(where: { $0.id == v[..<h] }) { return (x, min(max(Int(v[v.index(after: h)...]) ?? 0, 0), x.speakers - 1), true) }
    return l.first { $0.id == v }.map { ($0, min(max(Prefs.shared.int("ttsSpeaker"), 0), $0.speakers - 1), false) }
  }
  static var kokoro: OfflineVoice? { all.first { $0.kind == "kokoro" } }
  static var cloner: OfflineVoice? { all.first { $0.kind == "zipvoice" } }

  /// 從解開的資料夾認出是哪一種模型
  static func detect(_ root: URL, id: String, name: String? = nil) throws -> OfflineVoice {
    let fm = FileManager.default
    let found = (fm.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []).filter { $0.lastPathComponent == "tokens.txt" }
    guard let tokens = found.min(by: { $0.pathComponents.count < $1.pathComponents.count }) else { throw AppError("找不到 tokens.txt，這不是 Sherpa-ONNX 的語音模型") }
    let dir = tokens.deletingLastPathComponent(), names = try fm.contentsOfDirectory(atPath: dir.path).sorted()
    func size(_ n: String) -> Int { ((try? fm.attributesOfItem(atPath: dir.appendingPathComponent(n).path))?[.size] as? Int) ?? 0 }
    let onnx = names.filter { $0.lowercased().hasSuffix(".onnx") }.sorted { size($0) > size($1) }
    guard let biggest = onnx.first else { throw AppError("找不到 .onnx 模型檔") }
    let lex = names.filter { $0.lowercased().hasPrefix("lexicon") && $0.lowercased().hasSuffix(".txt") }
    if lex.isEmpty, names.contains("espeak-ng-data") { throw AppError("這個模型要用 espeak-ng 轉換發音（例如 Piper 英文模型），目前的離線引擎不支援；請改用有 lexicon.txt 的模型") }
    func has(_ w: String...) -> String? { onnx.first { n in w.contains { n.lowercased().contains($0) } } }
    let coder = has("vocos", "hifigan", "vocoder")
    var kind = "vits", f = ["tokens": "tokens.txt", "model": biggest]
    if let v = names.first(where: { $0.lowercased() == "voices.bin" }) {
      kind = "kokoro"
      f["model"] = onnx.first { $0.lowercased() == "model.onnx" } ?? biggest
      f["voices"] = v
    } else if let e = has("encoder"), let d = has("decoder"), let coder {
      kind = "zipvoice"
      f.merge(["encoder": e, "decoder": d, "vocoder": coder, "model": d]) { $1 }
    } else if coder != nil || has("matcha") != nil {
      guard let coder, let m = onnx.first(where: { $0 != coder }) else { throw AppError("Matcha 模型還需要聲碼器（例如 vocos-22khz-univ.onnx），請放進同一個資料夾再匯入") }
      kind = "matcha"
      f["vocoder"] = coder
      f["model"] = m
    }
    if !lex.isEmpty { f["lexicon"] = lex.joined(separator: ",") }
    for (k, x) in [("ruleFsts", ".fst"), ("ruleFars", ".far")] {
      let l = names.filter { $0.hasSuffix(x) }
      if !l.isEmpty { f[k] = l.joined(separator: ",") }
    }
    let up = dir.standardizedFileURL.pathComponents.dropFirst(root.standardizedFileURL.pathComponents.count).joined(separator: "/")
    if !up.isEmpty { f = f.mapValues { $0.components(separatedBy: ",").map { up + "/" + $0 }.joined(separator: ",") } }
    return OfflineVoice(id: id, name: name ?? (up.isEmpty ? id : dir.lastPathComponent), kind: kind, files: f)
  }
  func path(_ k: String) -> String { files[k].map { $0.components(separatedBy: ",").map { dir.appendingPathComponent($0).path }.joined(separator: ",") } ?? "" }
}

/// 在這台裝置上複刻的聲音
struct LocalClone: Identifiable, Equatable {
  var id: String, name: String, wav: String, text: String
  var ms = 0, gender = VoiceGender.unknown, age = VoiceAge.unknown, created = 0
  var voice: String { "clone:" + id }
  static var root: URL { OfflineVoice.folder("cloned_voices") }
  var file: URL { Self.root.appendingPathComponent(wav) }

  private static let kv = "tts.localClones"
  static var all: [LocalClone] {
    get {
      (JSON.parse(KvStore.shared.get(kv) ?? "") as? [[String: Any]] ?? []).map { j in
        LocalClone(
          id: JSON.text(j["id"]), name: JSON.text(j["name"]), wav: JSON.text(j["wavFile"]), text: JSON.text(j["refText"]), ms: (j["durationMs"] as? NSNumber)?.intValue ?? 0,
          gender: VoiceGender(parse: JSON.text(j["gender"])), age: VoiceAge(parse: JSON.text(j["age"])), created: (j["createdAt"] as? NSNumber)?.intValue ?? 0)
      }.filter { !$0.id.isEmpty }
    }
    set {
      KvStore.shared.put(kv, JSON.string(newValue.map { ["id": $0.id, "name": $0.name, "wavFile": $0.wav, "refText": $0.text, "durationMs": $0.ms, "gender": $0.gender.rawValue, "age": $0.age.rawValue, "createdAt": $0.created] as [String: Any] }))
    }
  }
  static func find(_ v: String) -> LocalClone? { v.hasPrefix("clone:") ? all.first { $0.id == v.dropPrefix(6) } : nil }
}

enum WAV {
  static func le(_ v: Int, _ k: Int) -> Data { Data((0..<k).map { UInt8(truncatingIfNeeded: v >> ($0 * 8)) }) }
  /// 16-bit 單聲道
  static func wrap(_ pcm: Data, _ rate: Int) -> Data {
    var d = Data("RIFF".utf8) + le(36 + pcm.count, 4) + Data("WAVEfmt ".utf8) + le(16, 4)
    d += le(1, 2) + le(1, 2) + le(rate, 4) + le(rate * 2, 4) + le(2, 2) + le(16, 2)
    return d + Data("data".utf8) + le(pcm.count, 4) + pcm
  }
  static func make(_ s: [Float], _ rate: Int) -> Data {
    let l = s.map { Int16(max(-32768, min(32767, ($0 * 32767).rounded()))).littleEndian }
    return wrap(l.withUnsafeBytes { Data($0) }, rate)
  }
}

/// tar 邊解壓邊寫檔，不把整包放進記憶體
final class TarWriter {
  private let root: URL
  private var head = Data(), file: FileHandle?, left = 0, pad = 0, long: String?, meta: Data?, metaKind: UInt8 = 0
  init(_ u: URL) { root = u }

  func feed(_ d: Data) throws {
    var d = d[...]
    while !d.isEmpty {
      if left > 0 {
        let n = min(left, d.count), part = d.prefix(n)
        if meta != nil { meta!.append(part) } else { try file?.write(contentsOf: part) }
        d = d.dropFirst(n)
        left -= n
        if left == 0 { try end() }
      } else if pad > 0 {
        let n = min(pad, d.count)
        d = d.dropFirst(n)
        pad -= n
      } else {
        let n = min(512 - head.count, d.count)
        head.append(d.prefix(n))
        d = d.dropFirst(n)
        if head.count == 512 {
          let h = [UInt8](head)
          head = Data()
          try start(h)
        }
      }
    }
  }
  private func start(_ h: [UInt8]) throws {
    if h.allSatisfy({ $0 == 0 }) { return }
    func s(_ a: Int, _ n: Int) -> String { String(decoding: h[a..<a + n].prefix { $0 != 0 }, as: UTF8.self) }
    let size = Int(s(124, 12).trimmed, radix: 8) ?? 0, kind = h[156]
    left = size
    pad = (512 - size % 512) % 512
    if [UInt8(ascii: "x"), UInt8(ascii: "L"), UInt8(ascii: "g")].contains(kind) {
      meta = Data()
      metaKind = kind
      if size == 0 { try end() }
      return
    }
    let pre = s(257, 5) == "ustar" ? s(345, 155) : "", name = long ?? (pre.isEmpty ? "" : pre + "/") + s(0, 100)
    long = nil
    let parts = name.components(separatedBy: "/").filter { !$0.isEmpty && $0 != "." }
    if parts.isEmpty || parts.contains("..") { return }
    let u = parts.reduce(root) { $0.appendingPathComponent($1) }
    if kind == UInt8(ascii: "5") || name.hasSuffix("/") { return try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true) }
    if kind != 0, kind != UInt8(ascii: "0") { return }
    try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: u.path, contents: nil)
    file = try FileHandle(forWritingTo: u)
    if size == 0 { try end() }
  }
  private func end() throws {
    if let m = meta {
      let t = String(decoding: m, as: UTF8.self)
      if metaKind == UInt8(ascii: "L") { long = t.replacingOccurrences(of: "\0", with: "") }
      if metaKind == UInt8(ascii: "x"), let p = t.components(separatedBy: "\n").compactMap({ $0.range(of: " path=").map { r in String($0[r.upperBound...]) } }).first { long = p }
      meta = nil
    }
    try file?.close()
    file = nil
  }
}
