import AVFoundation
import MediaToolbox

/// 有聲書放大音量：播放時在聲音輸出前放大，大聲處自動壓住
final class AudioBoost {
  final class State {
    var gain: Float = 1, live = Loudness.Live(), rate = 44100.0, usable = false, runs = 0
  }
  private let state = State()
  var gain: Double { get { Double(state.gain) } set { state.gain = Float(newValue) } }

  /// 測試用：處理過幾段
  var runs: Int { state.usable ? state.runs : 0 }

  /// 回傳接不接得上；即時串流（m3u8）沒有可以處理的音軌
  @MainActor func attach(_ item: AVPlayerItem) async -> Bool {
    if item.audioMix != nil { return true }
    guard let t = try? await item.asset.loadTracks(withMediaType: .audio).first else { return false }
    var c = MTAudioProcessingTapCallbacks(
      version: kMTAudioProcessingTapCallbacksVersion_0, clientInfo: Unmanaged.passRetained(state).toOpaque(),
      init: { _, info, out in out.pointee = info },
      finalize: { tap in Unmanaged<State>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release() },
      prepare: { tap, _, f in
        let s = Unmanaged<State>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue(), d = f.pointee
        s.rate = d.mSampleRate
        s.usable = d.mFormatID == kAudioFormatLinearPCM && d.mFormatFlags & kAudioFormatFlagIsFloat != 0 && d.mBitsPerChannel == 32
      },
      unprepare: nil,
      process: { tap, n, _, list, got, flags in
        if MTAudioProcessingTapGetSourceAudio(tap, n, list, flags, nil, got) != noErr { return }
        let s = Unmanaged<State>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
        s.runs += 1
        if s.usable { s.live.run(UnsafeMutableAudioBufferListPointer(list), s.gain, rate: s.rate) }
      })
    // 不同版本的 SDK 回傳型別不一樣
    guard let tap = Self.make({ MTAudioProcessingTapCreate(kCFAllocatorDefault, &c, kMTAudioProcessingTapCreationFlag_PostEffects, $0) }) else { return false }
    let p = AVMutableAudioMixInputParameters(track: t), m = AVMutableAudioMix()
    p.audioTapProcessor = Self.own(tap)
    m.inputParameters = [p]
    item.audioMix = m
    return true
  }
  private static func make<T>(_ f: (UnsafeMutablePointer<T?>) -> OSStatus) -> T? {
    var t: T?
    return f(&t) == noErr ? t : nil
  }
  private static func own(_ t: Unmanaged<MTAudioProcessingTap>) -> MTAudioProcessingTap { t.takeRetainedValue() }
  private static func own(_ t: MTAudioProcessingTap) -> MTAudioProcessingTap { t }
}
