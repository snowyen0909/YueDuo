// 本機離線聲音複刻原生橋接（iOS）：
// 1. 錄製 24kHz 16-bit Mono Linear PCM WAV（直接給 Sherpa-ONNX ZipVoice 離線複刻模型使用）
// 2. 即時回傳麥克風音量與靜音時長，支援「唸完停頓一秒自動結束」
// 3. 將使用者匯入的任意音檔（m4a/mp3/wav/caf/aac）轉成標準 24kHz Mono 16-bit PCM WAV（最多裁切 15 秒）
// 4. 列出一般系統離線中文語音（不含 iOS 17 Personal Voice）
final class VoiceCloneBridge: NSObject, AVAudioRecorderDelegate {
  static let shared = VoiceCloneBridge()

  private var recorder: AVAudioRecorder?
  private var recordPath: String?
  private var startedAt: Date?
  private var spokeAt: Date?
  private var silentSince: Date?

  static func register(with registry: FlutterPluginRegistry) {
    guard let registrar = registry.registrar(forPlugin: "VoiceCloneBridge") else { return }
    let cloneCh = FlutterMethodChannel(name: "yueduo/voice_clone", binaryMessenger: registrar.messenger())
    cloneCh.setMethodCallHandler { call, result in
      shared.handle(call, result: result)
    }
    let sysCh = FlutterMethodChannel(name: "yueduo/system_voices", binaryMessenger: registrar.messenger())
    sysCh.setMethodCallHandler { call, result in
      if call.method == "voices" {
        var list: [[String: String]] = []
        for voice in AVSpeechSynthesisVoice.speechVoices() {
          if #available(iOS 17.0, *), voice.voiceTraits.contains(.isPersonalVoice) {
            continue
          }
          list.append([
            "identifier": voice.identifier,
            "name": voice.name,
            "language": voice.language,
            "quality": String(voice.quality.rawValue),
          ])
        }
        result(list)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "startRecording":
      guard let args = call.arguments as? [String: Any], let path = args["path"] as? String else {
        result(FlutterError(code: "arg", message: "missing path", details: nil))
        return
      }
      startRecording(path: path, result: result)
    case "pollMeter":
      result(pollMeter())
    case "stopRecording":
      result(stopRecording())
    case "convertToWav":
      guard let args = call.arguments as? [String: Any],
            let inputPath = args["inputPath"] as? String,
            let outputPath = args["outputPath"] as? String else {
        result(FlutterError(code: "arg", message: "missing paths", details: nil))
        return
      }
      DispatchQueue.global(qos: .userInitiated).async {
        do {
          let durMs = try Self.convertTo24kMonoWav(inputPath: inputPath, outputPath: outputPath)
          DispatchQueue.main.async { result(["path": outputPath, "durationMs": durMs]) }
        } catch {
          DispatchQueue.main.async {
            result(FlutterError(code: "convert", message: error.localizedDescription, details: nil))
          }
        }
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func startRecording(path: String, result: @escaping FlutterResult) {
    let session = AVAudioSession.sharedInstance()
    let begin: () -> Void = { [weak self] in
      guard let self = self else { return }
      do {
        self.recorder?.stop()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
        try session.setActive(true)
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let settings: [String: Any] = [
          AVFormatIDKey: Int(kAudioFormatLinearPCM),
          AVSampleRateKey: 24000.0,
          AVNumberOfChannelsKey: 1,
          AVLinearPCMBitDepthKey: 16,
          AVLinearPCMIsFloatKey: false,
          AVLinearPCMIsBigEndianKey: false,
        ]
        let rec = try AVAudioRecorder(url: url, settings: settings)
        rec.delegate = self
        rec.isMeteringEnabled = true
        guard rec.prepareToRecord(), rec.record() else {
          result(FlutterError(code: "record", message: "無法啟動麥克風錄音", details: nil))
          return
        }
        self.recorder = rec
        self.recordPath = path
        self.startedAt = Date()
        self.spokeAt = nil
        self.silentSince = nil
        result(true)
      } catch {
        result(FlutterError(code: "record", message: error.localizedDescription, details: nil))
      }
    }

    switch session.recordPermission {
    case .granted:
      begin()
    case .denied:
      result(FlutterError(code: "denied", message: "請先在系統「設定 › 閱多」開啟麥克風權限", details: nil))
    case .undetermined:
      session.requestRecordPermission { granted in
        DispatchQueue.main.async {
          if granted {
            begin()
          } else {
            result(FlutterError(code: "denied", message: "未授權麥克風權限", details: nil))
          }
        }
      }
    @unknown default:
      begin()
    }
  }

  private func pollMeter() -> [String: Any] {
    guard let rec = recorder, rec.isRecording else {
      return ["recording": false, "level": 0.0, "elapsedMs": 0, "silentMs": 0, "hasSpeech": false]
    }
    rec.updateMeters()
    let db = rec.averagePower(forChannel: 0) // -160 .. 0 dB
    let norm = max(0.0, min(1.0, Double((db + 52.0) / 48.0)))
    let now = Date()
    let elapsedMs = Int(now.timeIntervalSince(startedAt ?? now) * 1000)
    // 超過 -38 dB 視為有說話
    if db > -38.0 {
      spokeAt = now
      silentSince = nil
    } else if spokeAt != nil {
      if silentSince == nil { silentSince = now }
    }
    let silentMs = silentSince != nullDate ? Int(now.timeIntervalSince(silentSince!) * 1000) : 0
    return [
      "recording": true,
      "level": norm,
      "elapsedMs": elapsedMs,
      "silentMs": silentMs,
      "hasSpeech": spokeAt != nil,
    ]
  }

  private var nullDate: Date? { nil }

  private func stopRecording() -> [String: Any] {
    let path = recordPath ?? ""
    let elapsedMs = Int(Date().timeIntervalSince(startedAt ?? Date()) * 1000)
    recorder?.stop()
    recorder = nil
    try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: [.allowBluetoothA2DP, .allowAirPlay])
    return ["path": path, "durationMs": elapsedMs]
  }

  /// 使用原生 AVAssetReader 把任意音檔轉成 24kHz 16-bit Mono PCM WAV（上限 15 秒）
  private static func convertTo24kMonoWav(inputPath: String, outputPath: String) throws -> Int {
    let inputURL = URL(fileURLWithPath: inputPath)
    let asset = AVURLAsset(url: inputURL)
    guard let track = asset.tracks(withMediaType: .audio).first else {
      throw NSError(domain: "VoiceClone", code: 1, userInfo: [NSLocalizedDescriptionKey: "檔案內沒有音軌"])
    }
    let reader = try AVAssetReader(asset: asset)
    let outSettings: [String: Any] = [
      AVFormatIDKey: Int(kAudioFormatLinearPCM),
      AVSampleRateKey: 24000.0,
      AVNumberOfChannelsKey: 1,
      AVLinearPCMBitDepthKey: 16,
      AVLinearPCMIsFloatKey: false,
      AVLinearPCMIsBigEndianKey: false,
      AVLinearPCMIsNonInterleaved: false,
    ]
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: outSettings)
    guard reader.canAdd(output) else {
      throw NSError(domain: "VoiceClone", code: 2, userInfo: [NSLocalizedDescriptionKey: "無法解碼這個音訊格式"])
    }
    reader.add(output)
    reader.startReading()

    let maxBytes = 24000 * 2 * 15 // 最多取前 15 秒
    var pcm = Data()
    while let buf = output.copyNextSampleBuffer(), pcm.count < maxBytes {
      if let block = CMSampleBufferGetDataBuffer(buf) {
        let len = CMBlockBufferGetDataLength(block)
        var chunk = Data(count: len)
        chunk.withUnsafeMutableBytes { ptr in
          if let base = ptr.baseAddress {
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: len, destination: base)
          }
        }
        let remain = maxBytes - pcm.count
        pcm.append(chunk.prefix(remain))
      }
    }
    if pcm.isEmpty {
      throw NSError(domain: "VoiceClone", code: 3, userInfo: [NSLocalizedDescriptionKey: "轉換後的音檔沒有聲音資料"])
    }

    let outURL = URL(fileURLWithPath: outputPath)
    try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let wav = buildWavHeader(pcmLength: pcm.count, sampleRate: 24000) + pcm
    try wav.write(to: outURL, options: .atomic)
    return Int(Double(pcm.count / 2) / 24.0)
  }

  private static func buildWavHeader(pcmLength: Int, sampleRate: Int) -> Data {
    var d = Data()
    func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
    func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
    d.append(contentsOf: "RIFF".utf8)
    u32(UInt32(36 + pcmLength))
    d.append(contentsOf: "WAVE".utf8)
    d.append(contentsOf: "fmt ".utf8)
    u32(16)
    u16(1) // PCM
    u16(1) // mono
    u32(UInt32(sampleRate))
    u32(UInt32(sampleRate * 2))
    u16(2)
    u16(16)
    d.append(contentsOf: "data".utf8)
    u32(UInt32(pcmLength))
    return d
  }
}
