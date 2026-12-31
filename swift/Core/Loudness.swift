import AVFoundation

/// 把聲音放大到超過 100%；大聲的地方自動壓住，不會破音
enum Loudness {
  static let steps: [Double] = [1, 1.5, 2, 3]
  static func label(_ x: Double) -> String { x <= 1 ? "關" : x == x.rounded() ? "\(Int(x))×" : "\(x)×" }
  private static let block = 64, top: Float = 0.97

  /// 每 64 格算一次最多能放大幾倍：前面先降好，過了再慢慢放回來
  static func gains(_ peaks: [Float], _ gain: Float, rate: Double) -> [Float] {
    let want = peaks.map { $0 > 0 ? min(gain, top / $0) : gain }, n = want.count
    // 約 0.15 秒回到原本倍數
    let back = gain * Float(Double(block) / (0.15 * max(rate, 8000)))
    var out = [Float](repeating: gain, count: n + 1), now = gain
    for i in 0..<n {
      let near = want[i..<min(i + 4, n)].min()!
      now = min(near, now + back)
      out[i] = now
    }
    // 區塊之間取小的，連起來才不會有哪一格超過
    for i in stride(from: n, through: 1, by: -1) { out[i] = min(out[i - 1], i < n ? out[i] : out[i - 1]) }
    return out
  }
  static func boost(_ ch: [UnsafeMutablePointer<Float>], _ frames: Int, _ gain: Double, rate: Double) {
    if frames == 0 || gain <= 1 { return }
    let n = (frames + block - 1) / block
    var peaks = [Float](repeating: 0, count: n)
    for p in ch { for i in 0..<frames { let v = abs(p[i]); if v > peaks[i / block] { peaks[i / block] = v } } }
    let g = gains(peaks, Float(gain), rate: rate)
    for p in ch {
      for i in 0..<frames {
        let b = i / block, t = Float(i % block) / Float(block)
        p[i] *= g[b] + (g[b + 1] - g[b]) * t
      }
    }
  }
  /// 邊播邊放大：一次處理一小段，變小要馬上、變大慢慢來
  struct Live {
    private var now: Float = 1
    mutating func run(_ l: UnsafeMutableAudioBufferListPointer, _ gain: Float, rate: Double) {
      if gain <= 1, now >= 1 { now = 1; return }
      let back = gain * Float(Double(block) / (0.15 * max(rate, 8000)))
      // 左右聲道可能分開放，也可能交錯在一起
      var frames = Int.max
      for b in l { frames = min(frames, Int(b.mDataByteSize) / 4 / max(Int(b.mNumberChannels), 1)) }
      if l.count == 0 || frames == Int.max { return }
      var at = 0
      while at < frames {
        let end = min(at + block, frames)
        var peak: Float = 0
        for b in l {
          guard let p = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
          let k = max(Int(b.mNumberChannels), 1)
          for i in at * k..<end * k { peak = max(peak, abs(p[i])) }
        }
        let want = min(max(gain, 1), peak > 0 ? top / peak : max(gain, 1)), next = min(want, now + back), from = now
        for b in l {
          guard let p = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
          let k = max(Int(b.mNumberChannels), 1)
          for i in at..<end {
            let g = from + (next - from) * Float(i - at + 1) / Float(end - at)
            for c in 0..<k { p[i * k + c] = min(max(p[i * k + c] * g, -0.99), 0.99) }
          }
        }
        now = next
        at = end
      }
    }
  }
  /// 另存一份放大過的；失敗回 nil，照原本的播
  static func file(_ u: URL, _ gain: Double) -> URL? {
    guard gain > 1, let f = try? AVAudioFile(forReading: u), f.length > 0, let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)),
      (try? f.read(into: b)) != nil, let d = b.floatChannelData, !b.format.isInterleaved else { return nil }
    boost((0..<Int(b.format.channelCount)).map { d[$0] }, Int(b.frameLength), gain, rate: b.format.sampleRate)
    let out = u.deletingLastPathComponent().appendingPathComponent("\(UUID().uuidString).wav")
    let set: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: b.format.sampleRate, AVNumberOfChannelsKey: Int(b.format.channelCount), AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
    do {
      // 離開這一段檔案才會寫完整
      let w = try AVAudioFile(forWriting: out, settings: set)
      try w.write(from: b)
    } catch {
      try? FileManager.default.removeItem(at: out)
      return nil
    }
    return out
  }
}

/// 系統語音本身不能超過 100%，要放大時先錄成檔案
enum SystemClip {
  private final class Box: @unchecked Sendable {
    let synth = AVSpeechSynthesizer(), lock = NSLock()
    var file: AVAudioFile?, frames = 0, done: CheckedContinuation<Bool, Never>?
    func finish(_ ok: Bool) {
      lock.lock()
      let c = done
      done = nil
      file = nil
      lock.unlock()
      c?.resume(returning: ok)
    }
  }
  static func render(_ u: AVSpeechUtterance, to url: URL) async throws {
    let b = Box()
    let ok = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
      b.done = c
      b.synth.write(u) { x in
        guard let p = x as? AVAudioPCMBuffer else { return }
        if p.frameLength == 0 { return b.finish(b.frames > 0) }
        b.lock.lock()
        if b.done != nil {
          if b.file == nil { b.file = try? AVAudioFile(forWriting: url, settings: p.format.settings, commonFormat: p.format.commonFormat, interleaved: p.format.isInterleaved) }
          if let f = b.file, (try? f.write(from: p)) != nil { b.frames += Int(p.frameLength) }
        }
        b.lock.unlock()
      }
      DispatchQueue.global().asyncAfter(deadline: .now() + 20) { b.finish(false) }
    }
    if !ok { throw AppError("系統語音沒有聲音") }
  }
}
