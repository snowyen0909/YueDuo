import AVFoundation
import UIKit

/// 聲音 ID 的寫法和正式版相同：空字串＝系統語音，`edge:` `azure:` `openai:` `mimo:` `http:` `sys:`
enum Voice {
  static var current: String { Prefs.shared.string("ttsVoice") }

  static func isOnline(_ id: String) -> Bool { ["edge:", "azure:", "http:", "openai:", "mimo:"].contains(where: id.hasPrefix) }
  /// 離線模型或複刻的聲音
  static func isLocal(_ id: String) -> Bool { !id.hasPrefix("sys:") && !isOnline(id) && (LocalClone.find(id) != nil || OfflineVoice.parse(id) != nil) }
  static func isSystem(_ id: String) -> Bool { !isOnline(id) && !isLocal(id) }

  static func name(_ id: String) -> String {
    func find(_ l: [CloudVoiceInfo], _ s: String) -> String { l.first { $0.id == s }.map { "\($0.name)（\($0.localeLabel)）" } ?? s }
    if id.isEmpty { return "系統語音" }
    if id.hasPrefix("clone:") { return LocalClone.find(id).map { $0.name + "（本機複刻）" } ?? "已複刻聲音" }
    if let (v, sid, own) = OfflineVoice.parse(id) {
      if v.kind == "kokoro", let k = KokoroVoice.all.first(where: { $0.id == sid }) { return k.name }
      return own ? "\(v.name) #\(sid)" : v.name
    }
    guard let i = id.firstIndex(of: ":") else { return "系統語音" }
    let kind = id[..<i], v = String(id[id.index(after: i)...])
    switch kind {
    case "sys": return filled(Prefs.shared.string("ttsSysVoiceName_\(v)")) ?? SystemVoices.all.first { $0.identifier == v }?.name ?? "系統聲音"
    case "edge": return find(EdgeTTS.builtin, v)
    case "azure":
      let (s, r) = AzureTTS.parse(v)
      return find(AzureTTS.known, s) + (r.map { "・" + AzureTTS.roleLabel($0) } ?? "")
    case "http": return HttpTTS.find(v)?.name ?? "朗讀引擎"
    case "openai": return "OpenAI " + CloudTTS.label(.openai, v)
    case "mimo": return "MiMo " + CloudTTS.label(.mimo, v)
    default: return id
    }
  }
  static func origin(_ id: String) -> String {
    for (k, t) in [("edge:", "雲端 · 微軟 Edge"), ("azure:", "雲端 · Azure 語音"), ("openai:", "雲端 · OpenAI 相容"), ("mimo:", "雲端 · 小米 MiMo"), ("http:", "雲端 · 匯入朗讀引擎")] {
      if id.hasPrefix(k) { return t }
    }
    if id.hasPrefix("clone:") { return "本機複刻 · 不連網" }
    return isLocal(id) ? "中文 · 本機離線" : "中文 · 系統離線"
  }

  /// 一次合成最多幾個字
  static func limit(_ id: String) -> Int { id.hasPrefix("clone:") ? 45 : id.hasPrefix("openai:") || id.hasPrefix("mimo:") ? 200 : isLocal(id) ? 60 : 120 }
  /// 自己會演情緒的，不用再調音量
  static func acts(_ id: String) -> Bool { isOnline(id) && !id.hasPrefix("edge:") }

  static func clip(_ id: String, _ text: String, speed: Double, pitch: Double, delivery d: Delivery?) async throws -> (Data, String) {
    if isLocal(id) { return try await OfflineVoices.clip(id, text, speed: speed, pitch: pitch, delivery: d) }
    let i = id.firstIndex(of: ":")!, v = String(id[id.index(after: i)...])
    switch id[..<i] {
    case "edge":
      let p = Prosody(d)
      return (try await EdgeTTS.synthesize(text, v, speed: min(max(speed * p.rateFactor, 0.4), 2.5), pitch: min(max(pitch * p.pitchFactor, 0.5), 1.5)), "mp3")
    case "azure": return (try await AzureTTS.synthesize(text, v, speed: speed, pitch: pitch, delivery: d), "mp3")
    case "openai": return try await CloudTTS.synthesize(.openai, v, text, speed: speed, delivery: d)
    case "mimo": return try await CloudTTS.synthesize(.mimo, v, text, speed: speed, delivery: d)
    default:
      guard let s = HttpTTS.find(v) else { throw AppError("找不到這個朗讀引擎") }
      return try await HttpTTS.synthesize(s, text, speed, delivery: d)
    }
  }
}

/// 這台裝置的中文聲音
enum SystemVoices {
  static var all: [AVSpeechSynthesisVoice] {
    AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("zh") || $0.language.hasPrefix("yue") }
      .sorted { ($0.language, -$0.quality.rawValue, $0.name) < ($1.language, -$1.quality.rawValue, $1.name) }
  }
}

/// 要唸的一段
struct Speech: Equatable {
  var voice: String
  var text: String
  var delivery: Delivery?
}

/// 把一段文字變成聲音播出來。雲端語音先合成成音檔再播，下一段事先備好
@MainActor
final class Speaker: NSObject, AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
  var onDone: () -> Void = {}
  var onError: (String) -> Void = { _ in }

  private var token = 0
  private var clips: [String: Task<URL, Error>] = [:]
  /// 已經載入好、按了就響的播放器
  private var ready: [String: AVAudioPlayer] = [:]
  private var player: AVAudioPlayer?
  private var finish: CheckedContinuation<Bool, Never>?
  private lazy var synth: AVSpeechSynthesizer = {
    let s = AVSpeechSynthesizer()
    s.usesApplicationAudioSession = true
    s.delegate = self
    return s
  }()
  private var utterance: AVSpeechUtterance?

  private static let folder: URL = {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent("tts")
    try? FileManager.default.removeItem(at: u)
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
  }()

  private var rate: Double { Prefs.shared.num("ttsRate") }
  private var speed: Double { min(max(rate / 0.5, 0.5), 2.5) }
  private var pitch: Double { Prefs.shared.num("ttsPitch") }
  private var volume: Double { Prefs.shared.num("ttsVolume") }
  /// 放大幾倍；超過 1 時系統語音也先錄成檔案才放大得了
  private var boost: Double { min(max(Prefs.shared.num("ttsBoost"), 1), 3) }
  private func direct(_ s: Speech) -> Bool { Voice.isSystem(s.voice) && boost <= 1 }

  // MARK: 合成

  private func key(_ s: Speech, _ part: String) -> String { "\(s.voice)|\(speed)|\(pitch)|\(s.delivery?.cacheTag ?? "")|\(part)" }

  private func clip(_ s: Speech, _ part: String) -> Task<URL, Error> {
    let k = key(s, part)
    if let t = clips[k] { return t }
    let sp = speed, pi = pitch, sys = Voice.isSystem(s.voice) ? words(s, part) : nil
    let t = Task.detached(priority: .userInitiated) { () throws -> URL in
      let t0 = Date()
      if let sys {
        let u = await Self.folder.appendingPathComponent("\(UUID().uuidString).caf")
        try await SystemClip.render(sys, to: u)
        return u
      }
      let (d, ext) = try await Voice.clip(s.voice, part, speed: sp, pitch: pi, delivery: s.delivery)
      Perf.add("語音合成", t0)
      let u = await Self.folder.appendingPathComponent("\(UUID().uuidString).\(ext)")
      try d.write(to: u)
      return u
    }
    clips[k] = t
    // 失敗的不留著，下次重試
    Task { if case .failure = await t.result { clips[k] = nil } }
    return t
  }

  func prepare(_ s: Speech) {
    if direct(s) { return }
    let parts = Sentences.parts(s.text, max: Voice.limit(s.voice))
    for (i, p) in parts.enumerated() {
      let k = key(s, p), t = clip(s, p)
      if i == 0 {
        Task { if let u = try? await t.value, ready[k] == nil, clips[k] != nil { ready[k] = await load(u) } }
      }
    }
  }
  private func load(_ u: URL) async -> AVAudioPlayer? {
    let g = boost, big = g > 1 ? await Task.detached(priority: .userInitiated) { Loudness.file(u, g) }.value : nil
    let p = try? AVAudioPlayer(contentsOf: big ?? u)
    // 播放器已經開著檔案，刪掉名字不影響播放
    if let big { try? FileManager.default.removeItem(at: big) }
    p?.delegate = self
    p?.prepareToPlay()
    return p
  }

  // MARK: 播放

  func speak(_ s: Speech) {
    halt()
    token += 1
    if direct(s) { return system(s) }
    let me = token, parts = Sentences.parts(s.text, max: Voice.limit(s.voice))
    let vol = volume * (Voice.acts(s.voice) ? 1 : Prosody(s.delivery).volumeFactor)
    Task {
      do {
        for (i, p) in parts.enumerated() {
          let u = try await clip(s, p).value
          guard me == token else { return }
          if i + 1 < parts.count { _ = clip(s, parts[i + 1]) }
          let k = key(s, p)
          var got = ready.removeValue(forKey: k)
          if got == nil { got = await load(u) }
          guard me == token else { return }
          guard let pl = got else { throw AppError("這段聲音播不出來") }
          player = pl
          pl.volume = Float(min(max(vol, 0), 1))
          let ok = await withCheckedContinuation { c in
            finish = c
            if !pl.play() { resume(false) }
          }
          guard me == token else { return }
          clips[k] = nil
          try? FileManager.default.removeItem(at: u)
          if !ok { throw AppError("這段聲音播不出來") }
        }
        if me == token { onDone() }
      } catch {
        // 有些系統語音不能錄，就不放大直接唸
        if me == token { if Voice.isSystem(s.voice) { system(s) } else { onError(error.localizedDescription) } }
      }
    }
  }
  private func resume(_ v: Bool) {
    let c = finish
    finish = nil
    c?.resume(returning: v)
  }

  private func system(_ s: Speech) {
    let u = words(s, s.text)
    u.volume = Float(min(max(volume * Prosody(s.delivery).volumeFactor, 0), 1))
    utterance = u
    synth.speak(u)
  }
  private func words(_ s: Speech, _ text: String) -> AVSpeechUtterance {
    let u = AVSpeechUtterance(string: text), p = Prosody(s.delivery)
    u.voice = s.voice.hasPrefix("sys:") ? AVSpeechSynthesisVoice(identifier: s.voice.dropPrefix(4)) : nil
    if u.voice == nil { u.voice = AVSpeechSynthesisVoice(language: "zh-TW") }
    u.rate = Float(min(max(rate * p.rateFactor, 0.15), 1))
    u.pitchMultiplier = Float(min(max(pitch * p.pitchFactor, 0.5), 2))
    return u
  }

  private func halt() {
    utterance = nil
    if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
    player?.stop()
    player = nil
    resume(false)
  }
  /// 停下目前這段；備好的聲音留著
  func stop() {
    token += 1
    halt()
  }
  /// 改了放大倍數：合成好的留著，只重新載入
  func reload() {
    stop()
    ready = [:]
  }
  /// 不唸了：全部丟掉
  func reset() {
    stop()
    for t in clips.values {
      t.cancel()
      Task { if let u = try? await t.value { try? FileManager.default.removeItem(at: u) } }
    }
    clips = [:]
    ready = [:]
  }

  nonisolated func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully ok: Bool) {
    Task { @MainActor in if p === player { resume(ok) } }
  }
  nonisolated func audioPlayerDecodeErrorDidOccur(_ p: AVAudioPlayer, error: Error?) {
    Task { @MainActor in if p === player { resume(false) } }
  }
  nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
    Task { @MainActor in
      guard u === utterance else { return }
      utterance = nil
      onDone()
    }
  }
}

/// 用獨立播放器循環播無聲檔：等合成、換章時不會因為沒聲音被系統暫停
@MainActor
final class SilentKeeper {
  private var player: AVAudioPlayer?

  /// 1 秒 16 kHz 單聲道的靜音 WAV
  private static let wav: Data = {
    let n = 32000
    func le(_ v: Int, _ k: Int) -> Data { Data((0..<k).map { UInt8(truncatingIfNeeded: v >> ($0 * 8)) }) }
    var d = Data("RIFF".utf8) + le(36 + n, 4) + Data("WAVEfmt ".utf8) + le(16, 4)
    d += le(1, 2) + le(1, 2) + le(16000, 4) + le(32000, 4) + le(2, 2) + le(16, 2)
    return d + Data("data".utf8) + le(n, 4) + Data(count: n)
  }()

  func start() {
    if player == nil {
      player = try? AVAudioPlayer(data: Self.wav)
      player?.numberOfLoops = -1
      // 音量是 0 的播放器會被當成閒置
      player?.volume = 0.01
    }
    player?.play()
  }
  func stop() { player?.pause() }
}

/// 試聽
@MainActor
enum VoicePreview {
  private static let speaker = Speaker()
  static func play(_ id: String) {
    let a = ReadAloud.shared
    if (a.active && !a.paused) || AudioHub.shared.model?.playing == true { return Overlay.toast(tr("朗讀中，先暫停再試聽")) }
    func end() { if !a.active { ReadAloud.session(false) } }
    ReadAloud.session(true)
    speaker.onDone = end
    speaker.onError = { e in
      Overlay.toast(tr("試聽失敗：") + e)
      end()
    }
    speaker.reset()
    speaker.speak(Speech(voice: id, text: "天色漸暗，街燈一盞一盞亮起來。他翻開書，紙頁發出細微的聲響。"))
  }
  static func stop() { speaker.reset() }
  /// 換成這個聲音
  static func use(_ id: String) {
    Prefs.shared.set("ttsVoice", id)
    ReadAloud.shared.refresh()
  }
}
