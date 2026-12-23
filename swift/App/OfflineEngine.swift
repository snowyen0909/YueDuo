import AVFoundation
import Compression
import Foundation
import SherpaOnnxC
import ZIPFoundation

/// 解開模型壓縮檔：zip、tar、tar.bz2、tar.gz、tar.xz
enum Archives {
  static func extract(_ u: URL, to: URL) throws {
    try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
    let f = try FileHandle(forReadingFrom: u)
    defer { try? f.close() }
    let m = [UInt8](try f.read(upToCount: 6) ?? Data())
    try f.seek(toOffset: 0)
    if m.starts(with: [0x50, 0x4B]) { return try FileManager.default.unzipItem(at: u, to: to) }
    let w = TarWriter(to)
    func each(_ g: (Data) throws -> Void) throws { while let d = try f.read(upToCount: 1 << 18), !d.isEmpty { try autoreleasepool { try g(d) } } }
    if m.starts(with: [0x42, 0x5A, 0x68]) { try bz2(each, w) } else if m.starts(with: [0x1F, 0x8B]) { try gzip(each, w) } else if m.starts(with: [0xFD, 0x37, 0x7A, 0x58, 0x5A]) {
      let x = try InputFilter<Data>(.decompress, using: .lzma) { (n: Int) in try f.read(upToCount: n) }
      while let d = try x.readData(ofLength: 1 << 18), !d.isEmpty { try w.feed(d) }
    } else { try each(w.feed) }
  }
  private static func bz2(_ each: ((Data) throws -> Void) throws -> Void, _ w: TarWriter) throws {
    var s = bz_stream(), out = [CChar](repeating: 0, count: 1 << 19), done = false
    guard BZ2_bzDecompressInit(&s, 0, 0) == BZ_OK else { throw AppError("解壓縮失敗") }
    defer { BZ2_bzDecompressEnd(&s) }
    try each { d in
      if done { return }
      var d = d
      let n = d.count
      try d.withUnsafeMutableBytes { p in
        s.next_in = p.bindMemory(to: CChar.self).baseAddress
        s.avail_in = UInt32(n)
        while !done {
          let cap = out.count
          let (r, got): (Int32, Int) = out.withUnsafeMutableBufferPointer { o in
            s.next_out = o.baseAddress
            s.avail_out = UInt32(cap)
            let r = BZ2_bzDecompress(&s)
            return (r, cap - Int(s.avail_out))
          }
          if r != BZ_OK, r != BZ_STREAM_END { throw AppError("壓縮檔壞了，請重新下載") }
          if got > 0 { try w.feed(out.withUnsafeBytes { Data($0.prefix(got)) }) }
          if r == BZ_STREAM_END { done = true } else if s.avail_in == 0, got < cap { break }
        }
      }
    }
    if !done { throw AppError("壓縮檔不完整，請重新下載") }
  }
  private static func gzip(_ each: ((Data) throws -> Void) throws -> Void, _ w: TarWriter) throws {
    var s = z_stream(), out = [UInt8](repeating: 0, count: 1 << 19), done = false
    guard inflateInit2_(&s, 47, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw AppError("解壓縮失敗") }
    defer { inflateEnd(&s) }
    try each { d in
      if done { return }
      var d = d
      let n = d.count
      try d.withUnsafeMutableBytes { p in
        s.next_in = p.bindMemory(to: UInt8.self).baseAddress
        s.avail_in = UInt32(n)
        while !done {
          let cap = out.count
          let (r, got): (Int32, Int) = out.withUnsafeMutableBufferPointer { o in
            s.next_out = o.baseAddress
            s.avail_out = UInt32(cap)
            let r = inflate(&s, Z_NO_FLUSH)
            return (r, cap - Int(s.avail_out))
          }
          if r != Z_OK, r != Z_STREAM_END, r != Z_BUF_ERROR { throw AppError("壓縮檔壞了，請重新下載") }
          if got > 0 { try w.feed(out.withUnsafeBytes { Data($0.prefix(got)) }) }
          if r == Z_STREAM_END { done = true } else if s.avail_in == 0, got < cap { break }
        }
      }
    }
  }
}

/// Sherpa-ONNX 合成；一次只載一個模型，全部在同一條背景佇列跑
final class Sherpa: @unchecked Sendable {
  static let shared = Sherpa()
  private let queue = DispatchQueue(label: "sherpa", qos: .userInitiated)
  private var tts: OpaquePointer?, loaded = "", refs: [String: ([Float], Int32)] = [:]

  private func run<T>(_ f: @escaping () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { c in queue.async { c.resume(with: Result(catching: f)) } }
  }

  /// 載入並回報（聲音數、取樣率）
  func load(_ v: OfflineVoice) async throws -> (Int, Int) { try await run { try self.open(v) } }
  func unload() { queue.async { self.drop() } }
  private func drop() {
    if let tts { SherpaOnnxDestroyOfflineTts(tts) }
    tts = nil
    loaded = ""
    refs = [:]
  }
  @discardableResult private func open(_ v: OfflineVoice) throws -> (Int, Int) {
    if loaded != v.id || tts == nil {
      drop()
      var c = SherpaOnnxOfflineTtsConfig(), keep: [UnsafeMutablePointer<CChar>] = []
      defer { keep.forEach { free($0) } }
      func s(_ k: String) -> UnsafePointer<CChar>? {
        let p = strdup(v.path(k))!
        keep.append(p)
        return UnsafePointer(p)
      }
      switch v.kind {
      case "kokoro":
        c.model.kokoro.model = s("model")
        c.model.kokoro.voices = s("voices")
        c.model.kokoro.tokens = s("tokens")
        c.model.kokoro.lexicon = s("lexicon")
        c.model.kokoro.length_scale = 1
      case "zipvoice":
        c.model.zipvoice.tokens = s("tokens")
        c.model.zipvoice.encoder = s("encoder")
        c.model.zipvoice.decoder = s("decoder")
        c.model.zipvoice.vocoder = s("vocoder")
        c.model.zipvoice.lexicon = s("lexicon")
        c.model.zipvoice.feat_scale = 0.1
        c.model.zipvoice.t_shift = 0.5
        c.model.zipvoice.target_rms = 0.1
        c.model.zipvoice.guidance_scale = 1
      case "matcha":
        c.model.matcha.acoustic_model = s("model")
        c.model.matcha.vocoder = s("vocoder")
        c.model.matcha.tokens = s("tokens")
        c.model.matcha.lexicon = s("lexicon")
        c.model.matcha.noise_scale = 0.667
        c.model.matcha.length_scale = 1
      default:
        c.model.vits.model = s("model")
        c.model.vits.tokens = s("tokens")
        c.model.vits.lexicon = s("lexicon")
        c.model.vits.noise_scale = 0.667
        c.model.vits.noise_scale_w = 0.8
        c.model.vits.length_scale = 1
      }
      c.model.num_threads = Int32(min(max(ProcessInfo.processInfo.processorCount - 1, 1), 4))
      c.rule_fsts = s("ruleFsts")
      c.rule_fars = s("ruleFars")
      c.max_num_sentences = 1
      c.silence_scale = 0.2
      guard let t = SherpaOnnxCreateOfflineTts(&c) else { throw AppError("模型載入失敗，檔案可能不完整或格式不支援") }
      tts = t
      loaded = v.id
    }
    return (Int(SherpaOnnxOfflineTtsNumSpeakers(tts)), Int(SherpaOnnxOfflineTtsSampleRate(tts)))
  }

  /// 給 `ref` 就照那段錄音的聲音唸
  func speak(_ v: OfflineVoice, _ text: String, sid: Int = 0, speed: Double = 1, ref: LocalClone? = nil) async throws -> ([Float], Int) {
    try await run {
      try self.open(v)
      var g = SherpaOnnxGenerationConfig()
      g.silence_scale = 0.2
      g.speed = Float(speed)
      g.sid = Int32(sid)
      let say: (inout SherpaOnnxGenerationConfig) -> UnsafePointer<SherpaOnnxGeneratedAudio>? = { SherpaOnnxOfflineTtsGenerateWithConfig(self.tts, text, &$0, nil, nil) }
      let a: UnsafePointer<SherpaOnnxGeneratedAudio>?
      if let ref {
        if self.refs[ref.id] == nil {
          guard let w = SherpaOnnxReadWave(ref.file.path) else { throw AppError("找不到「\(ref.name)」的參考錄音檔，請重新錄製") }
          defer { SherpaOnnxFreeWave(w) }
          self.refs[ref.id] = (Array(UnsafeBufferPointer(start: w.pointee.samples, count: Int(w.pointee.num_samples))), w.pointee.sample_rate)
        }
        let (wave, rate) = self.refs[ref.id]!
        a = wave.withUnsafeBufferPointer { p in
          ref.text.withCString { t in
            g.reference_audio = p.baseAddress
            g.reference_audio_len = Int32(p.count)
            g.reference_sample_rate = rate
            g.reference_text = t
            g.num_steps = 4
            return say(&g)
          }
        }
      } else { a = say(&g) }
      guard let a else { throw AppError("離線合成失敗") }
      defer { SherpaOnnxDestroyOfflineTtsGeneratedAudio(a) }
      let n = Int(a.pointee.n), r = Int(a.pointee.sample_rate)
      if n <= 0 || r <= 0 { throw AppError("離線合成失敗") }
      return (Array(UnsafeBufferPointer(start: a.pointee.samples, count: n)), r)
    }
  }
}

/// 離線語音的下載、匯入與刪除
@MainActor
final class OfflineVoices: ObservableObject {
  static let shared = OfflineVoices()
  static let clonerId = "zipvoice-distill-int8-zh-en", clonerMB = 155
  @Published private(set) var progress: [String: Double] = [:]
  @Published private(set) var stage = ""
  @Published private(set) var importing = false
  @Published var voices = OfflineVoice.all { didSet { OfflineVoice.all = voices } }
  @Published var clones = LocalClone.all { didSet { LocalClone.all = clones } }

  private nonisolated static func unpack(_ u: URL, _ id: String, _ name: String?) async throws -> OfflineVoice {
    let out = OfflineVoice.root.appendingPathComponent(id)
    do {
      try Archives.extract(u, to: out)
      return try await check(try OfflineVoice.detect(out, id: id, name: name))
    } catch {
      try? FileManager.default.removeItem(at: out)
      throw error
    }
  }
  private nonisolated static func check(_ v: OfflineVoice) async throws -> OfflineVoice {
    var v = v
    (v.speakers, v.rate) = try await Sherpa.shared.load(v)
    v.speakers = max(v.speakers, 1)
    return v
  }
  private func add(_ v: OfflineVoice) { voices = voices.filter { $0.id != v.id } + [v] }

  func importFile(_ u: URL) async throws -> OfflineVoice {
    importing = true
    defer { importing = false }
    let base = filled(u.lastPathComponent.removing("\\.(zip|tar|tar\\.bz2|tbz|tar\\.gz|tgz|tar\\.xz)$", .caseInsensitive).replacing("[^\\w\\-.\\u4e00-\\u9fff]") { _ in "_" }) ?? "voice"
    var id = base, k = 2
    while voices.contains(where: { $0.id == id }) || FileManager.default.fileExists(atPath: OfflineVoice.root.appendingPathComponent(id).path) {
      id = "\(base)_\(k)"
      k += 1
    }
    let v = try await Task.detached { [id] in try await Self.unpack(u, id, nil) }.value
    add(v)
    return v
  }

  private func fetch(_ id: String, _ url: String, _ to: URL, _ a: Double, _ n: Double, mb: Int) async throws {
    try await FileDownload.run(url, to: to) { got, all in
      let t = a + min(Double(got) / Double(all > 0 ? all : mb << 20), 1) * n
      Task { @MainActor in if OfflineVoices.shared.progress[id] != nil { OfflineVoices.shared.progress[id] = t } }
    }
  }

  func download(_ r: RecommendedVoice) async throws -> OfflineVoice {
    if let v = voices.first(where: { $0.id == r.id }) { return v }
    if progress[r.id] != nil { throw CancellationError() }
    progress[r.id] = 0
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(r.id + ".tar.bz2"), id = r.id, name = r.name
    defer {
      progress[r.id] = nil
      try? FileManager.default.removeItem(at: tmp)
    }
    try await fetch(id, r.url, tmp, 0, 0.99, mb: r.mb)
    try? FileManager.default.removeItem(at: OfflineVoice.root.appendingPathComponent(id))
    let v = try await Task.detached { try await Self.unpack(tmp, id, name) }.value
    add(v)
    return v
  }

  /// 複刻引擎：ZipVoice 加上聲碼器
  func downloadCloner() async throws {
    let id = Self.clonerId
    if OfflineVoice.cloner != nil { return }
    if progress[id] != nil { throw CancellationError() }
    progress[id] = 0
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(id + ".tar.bz2"), out = OfflineVoice.root.appendingPathComponent(id)
    let host = "https://github.com/k2-fsa/sherpa-onnx/releases/download/"
    defer {
      progress[id] = nil
      try? FileManager.default.removeItem(at: tmp)
    }
    do {
      stage = "下載離線複刻模型（1/2）…"
      try await fetch(id, host + "tts-models/sherpa-onnx-zipvoice-distill-int8-zh-en-emilia.tar.bz2", tmp, 0, 0.62, mb: 104)
      stage = "解壓縮模型…"
      progress[id] = 0.65
      let dir = try await Task.detached { () -> URL in
        try? FileManager.default.removeItem(at: out)
        try Archives.extract(tmp, to: out)
        let l = FileManager.default.enumerator(at: out, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        return l.first { $0.lastPathComponent == "tokens.txt" }?.deletingLastPathComponent() ?? out
      }.value
      stage = "下載高音質聲碼器（2/2）…"
      try await fetch(id, host + "vocoder-models/vocos_24khz.onnx", dir.appendingPathComponent("vocos_24khz.onnx"), 0.72, 0.23, mb: 52)
      stage = "驗證離線複刻引擎…"
      progress[id] = 0.97
      let v = try await Task.detached { try await Self.check(try OfflineVoice.detect(out, id: id, name: "離線聲音複刻（ZipVoice）")) }.value
      add(v)
    } catch {
      try? FileManager.default.removeItem(at: out)
      throw error
    }
  }

  func rename(_ v: OfflineVoice, _ n: String) { if let i = voices.firstIndex(where: { $0.id == v.id }) { voices[i].name = n } }
  func remove(_ v: OfflineVoice) {
    Sherpa.shared.unload()
    voices.removeAll { $0.id == v.id }
    try? FileManager.default.removeItem(at: v.dir)
    if Voice.current == v.id || Voice.current.hasPrefix(v.id + "#") { VoicePreview.use("") }
  }
  func remove(_ c: LocalClone) {
    clones.removeAll { $0.id == c.id }
    try? FileManager.default.removeItem(at: c.file)
    if Voice.current == c.voice { VoicePreview.use("") }
  }
  func addClone(_ name: String, _ wav: URL, _ text: String, ms: Int, _ g: VoiceGender, _ a: VoiceAge) throws -> LocalClone {
    let now = Int(Date().timeIntervalSince1970 * 1000), id = "c_\(now)"
    let c = LocalClone(id: id, name: filled(name) ?? "我的聲音 \(clones.count + 1)", wav: id + ".wav", text: text.trimmed, ms: ms, gender: g, age: a, created: now)
    try FileManager.default.copyItem(at: wav, to: c.file)
    clones.insert(c, at: 0)
    return c
  }

  /// 朗讀用；音高靠改取樣率
  nonisolated static func clip(_ id: String, _ text: String, speed: Double, pitch: Double, delivery d: Delivery?) async throws -> (Data, String) {
    let q = Prosody(d), p = min(max(pitch * q.pitchFactor, 0.6), 1.6)
    let out: ([Float], Int)
    if let c = LocalClone.find(id) {
      guard let e = OfflineVoice.cloner else { throw AppError("尚未下載「離線聲音複刻引擎（ZipVoice）」，請先到朗讀設定下載（約 \(clonerMB) MB）") }
      out = try await Sherpa.shared.speak(e, text, speed: min(max(min(max(speed * q.rateFactor, 0.5), 2.5) / p, 0.6), 2.5), ref: c)
    } else if let (v, sid, _) = OfflineVoice.parse(id) {
      out = try await Sherpa.shared.speak(v, text, sid: sid, speed: min(max(min(max(speed * q.rateFactor, 0.3), 3) / p, 0.3), 3))
    } else { throw AppError("找不到這個聲音") }
    return (WAV.make(out.0, Int((Double(out.1) * p).rounded())), "wav")
  }
}

/// 錄一段 24 kHz 單聲道給複刻用；也能把匯入的音檔轉成同樣格式
@MainActor
final class CloneRecorder: ObservableObject {
  @Published private(set) var on = false
  @Published private(set) var elapsed = 0.0
  @Published private(set) var bars = [Double](repeating: 0.15, count: 10)
  @Published private(set) var level = 0.0
  private var rec: AVAudioRecorder?, timer: Timer?, spoke = false, silent: Date?
  private static let format: [String: Any] = [
    AVFormatIDKey: Int(kAudioFormatLinearPCM), AVSampleRateKey: 24000.0, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
  ]

  func start(_ done: @escaping (URL, Int) -> Void) async throws {
    let s = AVAudioSession.sharedInstance()
    let ok = await withCheckedContinuation { c in s.requestRecordPermission { c.resume(returning: $0) } }
    if !ok { throw AppError("請先在系統「設定 › 閱多」開啟麥克風權限") }
    try s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
    try s.setActive(true)
    let u = FileManager.default.temporaryDirectory.appendingPathComponent("clone_\(UUID().uuidString).wav")
    let r = try AVAudioRecorder(url: u, settings: Self.format)
    r.isMeteringEnabled = true
    guard r.prepareToRecord(), r.record() else { throw AppError("無法啟動麥克風錄音") }
    rec = r
    on = true
    spoke = false
    silent = nil
    elapsed = 0
    let t = Timer(timeInterval: 0.09, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.poll(done) } }
    RunLoop.main.add(t, forMode: .common)
    timer = t
  }
  private func poll(_ done: @escaping (URL, Int) -> Void) {
    guard let rec, rec.isRecording else { return }
    rec.updateMeters()
    let db = Double(rec.averagePower(forChannel: 0))
    level = min(max((db + 52) / 48, 0), 1)
    elapsed = rec.currentTime
    bars = bars.dropFirst() + [0.15 + level * 0.85]
    if db > -38 {
      spoke = true
      silent = nil
    } else if spoke, silent == nil { silent = Date() }
    // 唸完停一秒，或滿 15 秒就結束
    if elapsed >= 15 || (spoke && elapsed >= 2.5 && (silent.map { Date().timeIntervalSince($0) } ?? 0) >= 1.1) { stop(done) }
  }
  func stop(_ done: ((URL, Int) -> Void)? = nil) {
    timer?.invalidate()
    timer = nil
    guard let r = rec else { return }
    rec = nil
    on = false
    let ms = Int(r.currentTime * 1000)
    r.stop()
    try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: [.allowBluetoothA2DP, .allowAirPlay])
    done?(r.url, ms)
  }

  /// 任何音檔 → 24 kHz 單聲道 WAV，最多 15 秒
  nonisolated static func convert(_ u: URL) async throws -> (URL, Int) {
    let a = AVURLAsset(url: u)
    guard let t = try await a.loadTracks(withMediaType: .audio).first else { throw AppError("檔案內沒有音軌") }
    let r = try AVAssetReader(asset: a), o = AVAssetReaderTrackOutput(track: t, outputSettings: format.merging([AVLinearPCMIsNonInterleaved: false]) { $1 })
    guard r.canAdd(o) else { throw AppError("無法解碼這個音訊格式") }
    r.add(o)
    r.startReading()
    var pcm = Data()
    while pcm.count < 24000 * 2 * 15, let b = o.copyNextSampleBuffer() { if let d = try? b.dataBuffer?.dataBytes() { pcm.append(d) } }
    pcm = pcm.prefix(24000 * 2 * 15)
    if pcm.isEmpty { throw AppError("轉換後的音檔沒有聲音資料") }
    let out = FileManager.default.temporaryDirectory.appendingPathComponent("clone_\(UUID().uuidString).wav")
    try WAV.wrap(pcm, 24000).write(to: out)
    return (out, pcm.count / 48)
  }
}
