import AVFoundation
import Combine
import MediaPlayer
import SwiftUI
import UIKit

/// 正在聽的有聲書：離開播放頁也留著，左下角的膠囊和播放頁看的是同一個
@MainActor
final class AudioHub: ObservableObject {
  static let shared = AudioHub()
  private(set) var model: MediaModel?
  // 播放頁建立時就會叫到這裡，不能在畫面更新的途中通知
  private func changed() { DispatchQueue.main.async { self.objectWillChange.send() } }

  /// 同一本就接著播，不重新載入
  func open(_ t: ReaderTarget) -> MediaModel {
    if let m = model, m.book.id == t.book.id {
      DispatchQueue.main.async { m.onPage = true }
      if t.chosen, t.book.durChapterIndex != m.index { DispatchQueue.main.async { m.play(t.book.durChapterIndex) } }
      return m
    }
    stop()
    let m = MediaModel(t)
    model = m
    changed()
    return m
  }
  /// 離開播放頁；根本沒播起來的就收掉
  func leave(_ m: MediaModel) {
    guard m === model else { return m.close() }
    if m.started, m.error == nil { m.onPage = false } else { stop() }
  }
  func stop() {
    guard let m = model else { return }
    model = nil
    m.close()
    changed()
  }
}

/// 有聲書（類型 1）和影片（類型 4）共用的播放器
@MainActor
final class MediaModel: ObservableObject {
  #if DEBUG
    static weak var latest: MediaModel?
  #endif
  @Published private(set) var book: Book
  @Published private(set) var chapters: [BookChapter] = []
  @Published private(set) var index: Int
  @Published private(set) var loading = true
  @Published private(set) var error: String?
  @Published private(set) var playing = false
  @Published private(set) var buffering = false
  @Published private(set) var position = 0.0
  @Published private(set) var duration = 0.0
  /// 串流失敗改成先下載時的進度
  @Published private(set) var download: Double?
  @Published var speed = 1.0 { didSet { if playing, !boost { player.rate = Float(speed) } } }
  let video: Bool
  @Published private(set) var player = AVPlayer()
  /// 短劇模式：直式、上下滑換集
  @Published private(set) var short = false
  @Published private(set) var portrait = false
  private var picked = false
  /// 換集前看的是哪一集
  private var shown = 0
  /// 先準備好的下一集
  struct Ahead { var index: Int, player: AVPlayer, item: AVPlayerItem, time = Date() }
  @Published private(set) var ahead: Ahead?
  /// 剛滑走的那一集，等動畫走完再收
  @Published private(set) var behind: Ahead?
  var web: Bool { book.origin == WebVideo.origin }
  private(set) var detail = ""

  private var work = 0
  private var closed = false
  /// 還沒跳到上次的位置前不存進度
  private var saving = false
  private var saved = -1
  private var clock: Any?
  private var watch: [AnyCancellable] = []
  private var playerWatch: AnyCancellable?
  private var itemWatch: [AnyCancellable] = []
  private var temp: URL?
  private var boost = false
  let loud = AudioBoost()
  /// 播起來過
  private(set) var started = false
  /// 播放頁開著；沒開的時候進度少存一點、不搶書架第一個位置
  var onPage = true { didSet { if onPage != oldValue { save() } } }
  @Published private(set) var sleepAt: Date?
  @Published private(set) var sleepAtEnd = false
  private var sleepTimer: Timer?
  /// 定時停在一集的結尾：再按播放就接下一集
  private var nextUp = false
  private var interrupted = false

  init(_ t: ReaderTarget) {
    book = t.book
    index = t.book.durChapterIndex
    video = t.book.type == 4
    ReadAloud.shared.stop()
    if video { AudioHub.shared.model?.pause() }
    VolumeKeys.paused = true
    session(true)
    if !video { remote() }
    if video {
      let s = KvStore.shared.get(shortKey)
      picked = s != nil
      short = s.map { $0 == "1" } ?? [book.kind, book.originName, source?.group ?? ""].joined(separator: " ").matches("短[剧劇]")
    }
    if !web { ReadingStats.shared.start(book, media: true) }
    hook()
    let c = NotificationCenter.default
    c.publisher(for: UIApplication.willResignActiveNotification).sink { [weak self] _ in self?.save() }.store(in: &watch)
    c.publisher(for: AVAudioSession.interruptionNotification).receive(on: DispatchQueue.main).sink { [weak self] n in
      guard let self, let t = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init) else { return }
      if t == .began { self.interrupted = self.playing } else if self.interrupted {
        self.interrupted = false
        let o = AVAudioSession.InterruptionOptions(rawValue: n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
        if o.contains(.shouldResume) { self.resume() }
      }
    }.store(in: &watch)
    Task { await start(chosen: t.chosen, toc: t.localToc) }
    #if DEBUG
      Self.latest = self
    #endif
  }

  private var source: BookSource? { AppState.shared.source(book.origin) }

  /// 換播放器（短劇接到準備好的下一集）時也要重接
  private func hook() {
    clock = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] t in MainActor.assumeIsolated { self?.tick(t.seconds) } }
    playerWatch = player.publisher(for: \.timeControlStatus).receive(on: DispatchQueue.main).sink { [weak self] s in
      guard let self, !self.closed else { return }
      let on = s != .paused
      self.buffering = s == .waitingToPlayAtSpecifiedRate
      if on == self.playing { return }
      self.playing = on
      if self.video {
        ReadingStats.shared.setPlaying(on)
      } else {
        // 暫停著看別的書時，音量鍵要還給翻頁
        VolumeKeys.paused = on
        ReadingStats.shared.background(on ? self.book : nil)
        if !on, ReadingStats.shared.isOn(self.book) { ReadingStats.shared.setPlaying(false) }
      }
      if !on { self.save() }
      self.nowPlaying()
    }
  }
  private func unhook() {
    if let clock { player.removeTimeObserver(clock) }
    clock = nil
    playerWatch = nil
  }

  // MARK: 短劇

  private var shortKey: String { "short_" + book.id.md5 }
  func setShort(_ on: Bool) {
    picked = true
    short = on
    KvStore.shared.put(shortKey, on ? "1" : "0")
    if on { prepare() } else { ahead = nil }
  }
  /// 先把下一集載好，滑過去就能播
  private func prepare() {
    let i = index + 1, me = work
    guard short, video, !closed, chapters.indices.contains(i), ahead?.index != i else { return }
    ahead = nil
    let b = book, s = source, l = chapters
    Task {
      try? await Task.sleep(nanoseconds: 800_000_000)
      guard me == work, !closed, short, let (u, h) = try? await MediaURL.load(b, s, l, i, { _ in }), me == work, !closed, short, let url = URL(string: u) else { return }
      let item = AVPlayerItem(asset: AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": Self.clean(h)]))
      item.audioTimePitchAlgorithm = .timeDomain
      item.preferredForwardBufferDuration = 8
      ahead = Ahead(index: i, player: AVPlayer(playerItem: item), item: item)
    }
  }
  private static func clean(_ h: [String: String]) -> [String: String] {
    var x = h.filter { !["accept", "accept-encoding", "host"].contains($0.key.lowercased()) }
    if !x.keys.contains(where: { $0.lowercased() == "user-agent" }) { x["User-Agent"] = HTTP.userAgent }
    return x
  }
  /// 有準備好就直接換過去；放太久網址可能過期
  private func takeAhead(_ i: Int) -> Bool {
    guard let a = ahead, a.index == i, a.item.status == .readyToPlay, Date().timeIntervalSince(a.time) < 480 else { return false }
    unhook()
    player.pause()
    if let old = player.currentItem {
      let b = Ahead(index: shown, player: player, item: old)
      behind = b
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
        b.player.replaceCurrentItem(with: nil)
        if self?.behind?.player === b.player { self?.behind = nil }
      }
    }
    player = a.player
    ahead = nil
    a.item.preferredForwardBufferDuration = 0
    hook()
    follow(a.item)
    let d = a.item.duration.seconds
    duration = d.isFinite ? d : 0
    loading = false
    saving = true
    resume()
    save(0)
    log("接上準備好的這一集")
    prepare()
    return true
  }

  private func start(chosen: Bool, toc: [BookChapter]?) async {
    let b = book
    var l = toc ?? []
    if l.isEmpty { l = await Task.detached { ChapterStore.loadToc(b) }.value ?? [] }
    if l.isEmpty {
      do {
        let (i, c) = try await BookLoader.update(b, source, on: .reader)
        book.tocUrl = i.tocUrl
        ChapterStore.saveToc(b, c)
        l = c
      } catch {
        self.error = error.localizedDescription
        loading = false
        return
      }
    }
    guard !l.isEmpty else {
      error = "沒有目錄"
      loading = false
      return
    }
    chapters = l
    play(min(max(index, 0), l.count - 1), resume: !chosen || book.durChapterPos > 0)
  }

  private func log(_ s: String) {
    detail += s + "\n"
    Log.add((video ? "影片：" : "聽書：") + s)
  }

  // MARK: 播放一章

  func play(_ i: Int, resume: Bool = false) {
    guard chapters.indices.contains(i), !closed else { return }
    if !resume { save() }
    nextUp = false
    let at = resume ? Double(book.durChapterPos) / 1000 : 0
    work += 1
    let me = work
    saving = false
    saved = -1
    shown = index
    index = i
    loading = true
    error = nil
    download = nil
    position = at
    duration = 0
    detail = ""
    itemWatch = []
    drop()
    if !resume, takeAhead(i) { return }
    ahead = nil
    player.pause()
    player.replaceCurrentItem(with: nil)
    let b = book, s = source, l = chapters
    log("第 \(i + 1) \(video ? "集" : "章")：\(l[i].title)")
    Task {
      do {
        let (u, h) = try await MediaURL.load(b, s, l, i) { m in Task { @MainActor in self.log(m) } }
        guard me == work else { return }
        let local = try await open(u, h, me)
        guard me == work else { return }
        if duration <= 0, let d = player.currentItem?.duration.seconds, d.isFinite { duration = d }
        var to = at
        if to > 0, duration > 5, to >= duration - 2 { to = duration - 3 }
        if to > 0 { await player.seek(to: CMTime(seconds: to, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) }
        guard me == work else { return }
        saving = true
        position = to
        save(to)
        self.resume()
        if !video, !local { fixDuration(u, h, me) }
        prepare()
      } catch {
        guard me == work else { return }
        log("錯誤：\(error.localizedDescription)")
        self.error = friendly(error)
      }
      if me == work {
        loading = false
        download = nil
        nowPlaying()
      }
    }
  }

  /// 依序換標頭試；有聲書都不行就整個下載再播。回傳是不是播本機檔
  private func open(_ link: String, _ head: [String: String], _ me: Int) async throws -> Bool {
    var (u, h, kind) = (link, head, "")
    if !video {
      let p = try await probe(u, h, me)
      if let f = p.file {
        temp = f
        try await ready(AVURLAsset(url: f), 25)
        return true
      }
      (u, h, kind) = (p.url, p.headers, p.kind)
    }
    guard let url = URL(string: u) else { throw AppError("播放網址不對") }
    let full = Self.clean(h)
    let plain = full.filter { !["referer", "origin"].contains($0.key.lowercased()) }
    var last: Error = AppError("無法播放")
    for (n, x) in [("書源標頭", full), ("不帶 Referer", plain), ("直接連線", [:])] where n != "不帶 Referer" || plain.count != full.count {
      do {
        var o: [String: Any] = x.isEmpty ? [:] : ["AVURLAssetHTTPHeaderFieldsKey": x]
        if #available(iOS 17, *), let m = Self.mime[kind] { o[AVURLAssetOverrideMIMETypeKey] = m }
        try await ready(AVURLAsset(url: url, options: o), video ? 35 : 25)
        log("\(n)：成功")
        return false
      } catch {
        guard me == work else { throw CancellationError() }
        last = error
        log("\(n)：失敗 \(error.localizedDescription)")
      }
    }
    if video { throw last }
    log("改成下載後播放")
    download = 0
    let f = try await fetch(u, h, kind) { [weak self] p in if self?.work == me { self?.download = p } }
    guard me == work else { throw CancellationError() }
    temp = f
    try await ready(AVURLAsset(url: f), 25)
    return true
  }
  private static let mime = ["mp3": "audio/mpeg", "aac": "audio/aac", "wav": "audio/wav", "flac": "audio/flac", "m4a": "audio/mp4"]

  private struct Probe {
    var url: String, headers: [String: String], kind = ""
    /// 只有 IPv4 拿得到，已經下載好的檔案
    var file: URL?
  }
  /// 先用普通的 GET 看開頭一小段：認格式，也找出伺服器肯給的連線方式。
  /// 剛產生的音檔會先回 404／5xx，等一下再試；中途重新向書源要一次網址
  private func probe(_ link: String, _ head: [String: String], _ me: Int) async throws -> Probe {
    var (u, h, last) = (link, head, "")
    for n in 0...6 {
      guard me == work else { throw CancellationError() }
      if n > 0 {
        log("音訊還沒準備好（\(last)），重試 \(n)/6")
        try await Task.sleep(nanoseconds: 3_000_000_000)
        guard me == work else { throw CancellationError() }
      }
      if n == 2 || n == 4, let x = try? await MediaURL.load(book, source, chapters, index, { _ in }) {
        guard me == work else { throw CancellationError() }
        log(x.url == u ? "重新要網址：一樣" : "重新要網址：\(x.url)")
        (u, h) = (x.url, x.headers)
      }
      for (name, x) in [("書源標頭", h), ("不帶標頭", [:])] where name == "書源標頭" || n < 2 {
        do {
          let r = try await Self.head(u, x, bare: name != "書源標頭")
          if r.code < 400 { return Probe(url: u, headers: x, kind: AudioKind.ext(r.data)) }
          last = "HTTP \(r.code)"
          if n < 2 { log("\(name)：\(last)　\(r.note)") }
        } catch {
          last = error.localizedDescription
          log("\(name)：\(last)")
        }
        guard me == work else { throw CancellationError() }
      }
      if n == 0 || n == 2 || n == 6 {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("audio-\(UUID().uuidString)")
        var ua = h
        if !ua.keys.contains(where: { $0.lowercased() == "user-agent" }) { ua["User-Agent"] = HTTP.userAgent }
        do {
          let c = try await IPv4.download(u, ua, to: f) { p in Task { @MainActor [weak self] in if self?.work == me { self?.download = p } } }
          log("IPv4：HTTP \(c)")
          if c < 300 {
            let b = (try? FileHandle(forReadingFrom: f)).flatMap { try? $0.read(upToCount: 16) } ?? Data(), e = AudioKind.ext(b)
            let to = f.appendingPathExtension(e.isEmpty ? "mp3" : e)
            try FileManager.default.moveItem(at: f, to: to)
            guard me == work else {
              try? FileManager.default.removeItem(at: to)
              throw CancellationError()
            }
            return Probe(url: u, headers: h, file: to)
          }
          last = "HTTP \(c)"
        } catch {
          if me != work { throw CancellationError() }
          log("IPv4：\(error.localizedDescription)")
        }
        try? FileManager.default.removeItem(at: f)
        download = nil
      }
    }
    throw AppError("音訊伺服器不給這支手機檔案（\(last)），換過標頭、IPv4 和新網址都一樣。可以切換 Wi-Fi／行動網路，或在書源裡換一個音色或來源。")
  }
  nonisolated private static func request(_ u: String, _ h: [String: String]) throws -> URLRequest {
    guard let x = URL(string: u) else { throw AppError("播放網址不對") }
    var r = URLRequest(url: x, timeoutInterval: 25)
    r.setValue(HTTP.userAgent, forHTTPHeaderField: "User-Agent")
    for (k, v) in h { r.setValue(v, forHTTPHeaderField: k) }
    return r
  }
  private final class Peer: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let ip = Locked("")
    func urlSession(_ s: URLSession, task: URLSessionTask, didFinishCollecting m: URLSessionTaskMetrics) { ip.with { $0 = m.transactionMetrics.last?.remoteAddress ?? "" } }
  }
  /// 不帶 Range 的普通 GET，讀到開頭就停；失敗時留下能看出原因的資訊
  nonisolated private static func head(_ u: String, _ h: [String: String], bare: Bool) async throws -> (data: Data, code: Int, note: String) {
    var r = try request(u, h)
    if bare { r.setValue(nil, forHTTPHeaderField: "User-Agent") }
    let peer = Peer()
    let (s, resp) = try await URLSession.shared.bytes(for: r, delegate: peer)
    let x = resp as? HTTPURLResponse, code = x?.statusCode ?? 200
    var d = Data()
    for try await b in s {
      d.append(b)
      if d.count >= (code < 400 ? 64 : 300) { break }
    }
    s.task.cancel()
    if code < 400 { return (d, code, "") }
    try? await Task.sleep(nanoseconds: 100_000_000)
    let hs = ["Server", "Via", "X-Cache", "x-tt-logid"].compactMap { k in x?.value(forHTTPHeaderField: k).map { "\(k)=\($0.prefix(60))" } }
    return (d, code, ([peer.ip.with { $0 }] + hs + [String(decoding: d, as: UTF8.self).replacingOccurrences(of: "\n", with: " ")]).filter { !$0.isEmpty }.joined(separator: " "))
  }

  private final class Fetch: NSObject, URLSessionDownloadDelegate {
    let ext: String, progress: (Double) -> Void
    var done: CheckedContinuation<URL, Error>?
    init(_ e: String, _ p: @escaping (Double) -> Void) {
      ext = e
      progress = p
    }
    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didWriteData n: Int64, totalBytesWritten w: Int64, totalBytesExpectedToWrite all: Int64) {
      if all > 0 { let p = Double(w) / Double(all); DispatchQueue.main.async { self.progress(p) } }
    }
    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo l: URL) {
      let c = (t.response as? HTTPURLResponse)?.statusCode ?? 200
      if c >= 400 { return finish(.failure(AppError("HTTP \(c)"))) }
      let head = (try? FileHandle(forReadingFrom: l)).flatMap { try? $0.read(upToCount: 16) } ?? Data()
      let e = AudioKind.ext(head)
      let to = FileManager.default.temporaryDirectory.appendingPathComponent("audio-\(UUID().uuidString)." + (e.isEmpty ? (ext.isEmpty ? "mp3" : ext) : e))
      finish(Result { try FileManager.default.moveItem(at: l, to: to); return to })
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) { if let e { finish(.failure(e)) } }
    private func finish(_ r: Result<URL, Error>) {
      let c = done
      done = nil
      c?.resume(with: r)
    }
  }
  private func fetch(_ u: String, _ h: [String: String], _ ext: String, _ p: @escaping (Double) -> Void) async throws -> URL {
    let r = try Self.request(u, h), d = Fetch(ext, p), s = URLSession(configuration: .default, delegate: d, delegateQueue: nil)
    defer { s.finishTasksAndInvalidate() }
    return try await withCheckedThrowingContinuation { c in
      d.done = c
      s.downloadTask(with: r).resume()
    }
  }

  private func ready(_ a: AVURLAsset, _ limit: Double) async throws {
    let item = AVPlayerItem(asset: a)
    item.audioTimePitchAlgorithm = .timeDomain
    itemWatch = []
    player.replaceCurrentItem(with: item)
    let t0 = Date()
    while item.status == .unknown {
      if Date().timeIntervalSince(t0) > limit { throw AppError("連線逾時") }
      try await Task.sleep(nanoseconds: 60_000_000)
      if player.currentItem !== item { throw CancellationError() }
    }
    if item.status == .failed { throw item.error ?? AppError("無法播放") }
    if !video { await amplify(item, quiet: true) }
    follow(item)
  }
  private func follow(_ item: AVPlayerItem) {
    itemWatch = []
    let c = NotificationCenter.default
    c.publisher(for: .AVPlayerItemDidPlayToEndTime, object: item).receive(on: DispatchQueue.main).sink { [weak self] _ in self?.ended() }.store(in: &itemWatch)
    c.publisher(for: .AVPlayerItemFailedToPlayToEndTime, object: item).receive(on: DispatchQueue.main).sink { [weak self] n in
      guard let self else { return }
      let e = n.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error ?? AppError("播放中斷")
      self.log("播放中錯誤：\(e.localizedDescription)")
      self.error = self.friendly(e)
    }.store(in: &itemWatch)
    item.publisher(for: \.duration).receive(on: DispatchQueue.main).sink { [weak self] d in if d.seconds.isFinite, d.seconds > 0 { self?.duration = d.seconds } }.store(in: &itemWatch)
    if video {
      item.publisher(for: \.presentationSize).receive(on: DispatchQueue.main).sink { [weak self] z in
        guard let self, z.width > 0, z.height > 0 else { return }
        self.portrait = z.height > z.width
        // 直式影片自動用短劇模式；自己選過的照選的
        if self.portrait, !self.picked, !self.short, !self.web { self.setShort(true) }
      }.store(in: &itemWatch)
    }
  }

  /// 伺服器沒給總長度時進度條不能拖：背景下載完換成本機檔
  private func fixDuration(_ u: String, _ h: [String: String], _ me: Int) {
    Task {
      try? await Task.sleep(nanoseconds: 2_500_000_000)
      guard me == work, !closed, duration <= 0 else { return }
      log("串流沒有總時長，下載完再換成本機檔")
      guard let f = try? await fetch(u, h, "", { _ in }) else { return }
      guard me == work, !closed, duration <= 0 else {
        try? FileManager.default.removeItem(at: f)
        return
      }
      let was = playing, at = position
      temp = f
      saving = false
      guard (try? await ready(AVURLAsset(url: f), 25)) != nil, me == work else { return }
      await player.seek(to: CMTime(seconds: at, preferredTimescale: 600))
      saving = true
      if was { resume() }
    }
  }
  private func drop() {
    if let t = temp { try? FileManager.default.removeItem(at: t) }
    temp = nil
  }

  private func friendly(_ e: Error) -> String {
    let s = "\(e)"
    if s.contains("403") || s.contains("-12660") { return "伺服器拒絕存取（HTTP 403），可能是來源站限制地區或 VPN。可以切換網路，或換源。" }
    if s.contains("404") || s.contains("-1100") { return "找不到檔案，連結可能已失效。按播放會重新取得網址再試。" }
    if s.contains("-1009") { return "沒有網路連線" }
    return e.localizedDescription
  }

  // MARK: 控制

  /// 沒開放大時完全不插手
  private func amplify(_ item: AVPlayerItem, quiet: Bool) async {
    let g = min(max(Prefs.shared.num("mediaBoost"), 1), 3)
    loud.gain = g
    if g <= 1 { return }
    if !(await loud.attach(item)) {
      log("放大音量：這個串流不能處理")
      if !quiet { AppState.shared.show("這個串流不能放大音量") }
    }
  }
  func setBoost(_ g: Double) {
    Prefs.shared.set("mediaBoost", g)
    guard let i = player.currentItem else { return }
    Task { await amplify(i, quiet: false) }
  }

  #if DEBUG
    func smokeEnd() { ended() }
  #endif
  private func ended() {
    if video || ReadingStats.shared.isOn(book) { ReadingStats.shared.chapter() }
    let more = index + 1 < chapters.count
    if sleepAtEnd {
      sleep(minutes: nil)
      player.pause()
      if more { mark(next: index + 1) } else { save(duration) }
      return
    }
    if more { return play(index + 1) }
    save(duration)
    // 整本聽完、也不在播放頁：膠囊收掉
    if !video, !onPage { AudioHub.shared.stop() }
  }
  /// 停在這集的結尾，進度記成下一集的開頭
  private func mark(next i: Int) {
    guard saving else { return }
    nextUp = true
    book.durChapterIndex = i
    book.durChapterTitle = chapters[i].title
    book.durChapterPos = 0
    book.lastReadTime = Date().timeIntervalSince1970 * 1000
    AppState.shared.saveProgress(book, front: onPage)
  }
  func resume() {
    if nextUp { return play(index + 1) }
    guard player.currentItem != nil else { return }
    // 中間開過影片，音訊要拿回來
    if !video, !playing { session(true) }
    started = true
    player.playImmediately(atRate: Float(speed))
  }
  func pause() { player.pause() }
  func sleep(minutes: Int?, atEnd: Bool = false) {
    sleepTimer?.invalidate()
    sleepTimer = nil
    sleepAtEnd = atEnd
    sleepAt = minutes.map { Date(timeIntervalSinceNow: Double($0) * 60) }
    guard let sleepAt else { return }
    let t = Timer(fire: sleepAt, interval: 0, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.sleepAt = nil
        self?.player.pause()
      }
    }
    RunLoop.main.add(t, forMode: .common)
    sleepTimer = t
  }
  func toggle() {
    if error != nil { return play(index, resume: true) }
    playing ? player.pause() : resume()
  }
  func seek(_ s: Double) {
    let t = min(max(s, 0), duration > 0 ? duration : s)
    position = t
    nextUp = false
    player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    save(t)
    nowPlaying()
  }
  func skip(_ d: Double) { seek(position + d) }
  /// 長按兩倍速
  func hold(_ on: Bool) {
    boost = on
    if playing { player.rate = on ? 2 : Float(speed) }
  }

  private func tick(_ s: Double) {
    if !saving || !s.isFinite { return }
    position = s
    let k = Int(s)
    if k != saved, k % (onPage ? 3 : 60) == 0 {
      saved = k
      save()
    }
  }
  private func save(_ s: Double? = nil) {
    guard saving, !nextUp, chapters.indices.contains(index) else { return }
    book.durChapterIndex = index
    book.durChapterTitle = chapters[index].title
    book.durChapterPos = Int((s ?? position) * 1000)
    book.totalChapters = chapters.count
    book.lastReadTime = Date().timeIntervalSince1970 * 1000
    if web { return WebVideo.save(book.bookUrl, duration > 0 && Double(book.durChapterPos) / 1000 > duration - 5 ? 0 : book.durChapterPos) }
    AppState.shared.saveProgress(book, front: onPage)
  }

  func change(_ p: Book) {
    loading = true
    save()
    player.pause()
    Task {
      do {
        let old = book, (n, l) = try await ChangeSource.move(old, to: p, AppState.shared.source(p.origin))
        AppState.shared.replaceBook(old, n)
        book = n
        chapters = l
        AppState.shared.show("已換到「\(n.originName)」")
        play(n.durChapterIndex)
      } catch {
        loading = false
        AppState.shared.show("換源失敗：\(error.localizedDescription)")
      }
    }
  }

  /// 加入或移出書架
  func shelf() {
    let app = AppState.shared, b = book
    if app.books.contains(where: { $0.id == b.id }) {
      app.removedInReader.insert(b.id)
      app.removeBook(b)
      app.show("已移出書架")
    } else {
      app.removedInReader.remove(b.id)
      app.addBook(b)
      app.show("已加入書架")
    }
  }

  func close() {
    if closed { return }
    save()
    closed = true
    work += 1
    unhook()
    ahead = nil
    player.pause()
    player.replaceCurrentItem(with: nil)
    playing = false
    watch = []
    itemWatch = []
    drop()
    sleepTimer?.invalidate()
    if video { ReadingStats.shared.stop() } else {
      ReadingStats.shared.background(nil)
      if ReadingStats.shared.isOn(book) { ReadingStats.shared.stop() }
    }
    MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    for (c, t) in targets { c.removeTarget(t) }
    session(false)
    VolumeKeys.paused = false
    if video {
      UIApplication.shared.isIdleTimerDisabled = false
      AudioHub.shared.model?.nowPlaying()
    }
  }

  // MARK: 系統

  private func session(_ on: Bool) {
    let s = AVAudioSession.sharedInstance()
    if on { try? s.setCategory(.playback, mode: video ? .moviePlayback : .spokenAudio) }
    try? s.setActive(on, options: on ? [] : .notifyOthersOnDeactivation)
  }
  private var targets: [(MPRemoteCommand, Any)] = []
  private func remote() {
    let c = MPRemoteCommandCenter.shared()
    func on(_ m: MPRemoteCommand, _ f: @escaping (MediaModel, MPRemoteCommandEvent) -> Void) {
      targets.append((m, m.addTarget { [weak self] e in
        MainActor.assumeIsolated {
          guard let self, !self.closed else { return .noActionableNowPlayingItem }
          f(self, e)
          return .success
        }
      }))
    }
    on(c.playCommand) { m, _ in m.resume() }
    on(c.pauseCommand) { m, _ in m.pause() }
    on(c.togglePlayPauseCommand) { m, _ in m.toggle() }
    on(c.nextTrackCommand) { m, _ in m.play(m.index + 1) }
    on(c.previousTrackCommand) { m, _ in m.play(m.index - 1) }
    on(c.changePlaybackPositionCommand) { m, e in if let p = e as? MPChangePlaybackPositionCommandEvent { m.seek(p.positionTime) } }
  }
  private var art: MPMediaItemArtwork?
  fileprivate func nowPlaying() {
    if video || closed || !chapters.indices.contains(index) { return }
    var m: [String: Any] = [
      MPMediaItemPropertyTitle: chapters[index].title, MPMediaItemPropertyArtist: book.name, MPNowPlayingInfoPropertyPlaybackRate: playing ? speed : 0,
      MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
    ]
    if duration > 0 { m[MPMediaItemPropertyPlaybackDuration] = duration }
    if let art { m[MPMediaItemPropertyArtwork] = art } else {
      Task {
        guard let i = await CoverLoader.load(book), art == nil else { return }
        art = MPMediaItemArtwork(boundsSize: i.size) { _ in i }
        nowPlaying()
      }
    }
    MPNowPlayingInfoCenter.default().nowPlayingInfo = m
  }
}

func clockText(_ s: Double) -> String {
  let n = Int(abs(s)), h = n / 3600, r = String(format: "%02d:%02d", n / 60 % 60, n % 60)
  return (s < 0 ? "-" : "") + (h > 0 ? "\(h):" : "") + r
}

// MARK: - 共用的上方列

private struct MediaBar: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  @ObservedObject var m: MediaModel
  var body: some View {
    let b = m.book, on = app.books.contains { $0.id == b.id }
    HStack(spacing: 0) {
      IconButton("arrow_back_ios_new", "返回", size: 20) {
        AudioHub.shared.leave(m)
        closeReader(m.book)
      }
      Text(b.name).fs(20, .heavy).lineLimit(1).padding(.leading, 4)
      Spacer(minLength: 4)
      if m.video { IconButton("phone_iphone_outlined", "短劇模式") { m.setShort(true) } }
      if !m.web {
        IconButton(on ? "library_add_check" : "library_add_outlined", on ? "移出書架" : "加入書架", color: on ? cs.accent : cs.ink) { m.shelf() }
        IconButton("swap_horiz", "換源") { ChangeSourceView.show(b) { m.change($0) } }
      }
      if !m.video { IconButton("receipt_long_outlined", "聽書紀錄") { Nav.push { LogView() } } }
    }.padding(.horizontal, 6).frame(height: 56)
      .onAppear { Nav.onSwipe {
        AudioHub.shared.leave(m)
        askAddToShelf(m.book)
      } }
  }
}
@MainActor
func showDetail(_ m: MediaModel) {
  let t = m.detail
  Dialog.show("詳細資訊", actions: [.init(title: "複製") { UIPasteboard.general.string = t }, .init(title: "關閉", filled: true)]) { Text(t).fs(12).textSelection(.enabled) }
}

// MARK: - 有聲書

struct AudioScreen: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  @StateObject private var m: MediaModel
  @State private var drag: Double?
  private static let speeds = [0.75, 1.0, 1.25, 1.5, 2.0]
  init(target: ReaderTarget) { _m = StateObject(wrappedValue: AudioHub.shared.open(target)) }

  var body: some View {
    let i = m.index, n = m.chapters.count
    VStack(spacing: 0) {
      MediaBar(m: m)
      BookCover(book: m.book, width: 180, radius: 16).padding(.vertical, 24)
      Text(m.chapters.indices.contains(i) ? m.chapters[i].title : m.book.durChapterTitle).fs(22, .bold).multilineTextAlignment(.center).lineLimit(2).padding(.horizontal, 32)
      Text(m.book.author).fs(14).fg(cs.soft).padding(.top, 4)
      if let e = m.error {
        Text(e).fs(14).fg(cs.error).multilineTextAlignment(.center).padding(EdgeInsets(top: 16, leading: 24, bottom: 4, trailing: 24))
        Button { showDetail(m) } label: { IconLabel("info_outline", "詳細資訊") }.buttonStyle(FilledStyle(kind: .text))
      }
      if let d = m.download {
        VStack(spacing: 6) {
          ThinProgress(value: d)
          Text(tr("串流失敗，改為下載後播放 \(Int(d * 100))%")).fs(12).fg(cs.soft)
        }.padding(.horizontal, 32).padding(.vertical, 12)
      }
      Spacer()
      VStack(spacing: 4) {
        YDSlider(value: Binding(get: { drag ?? m.position }, set: { drag = $0 }), range: 0...max(m.duration, 1)) {
          if let d = drag { m.seek(d) }
          drag = nil
        }.disabled(m.duration <= 0).opacity(m.duration > 0 ? 1 : 0.4)
        HStack {
          Text(clockText(drag ?? m.position))
          Spacer()
          Text(m.duration > 0 ? clockText(m.duration) : "--:--")
        }.fs(14)
      }.padding(.horizontal, 24)
      HStack {
        big("skip_previous_rounded", "上一章") { m.play(i - 1) }.disabled(i <= 0)
        big("replay_10", "倒退 10 秒") { m.skip(-10) }
        if m.loading { Spinner().frame(width: 76, height: 76) } else {
          Button { m.toggle() } label: { Icon(m.playing ? "pause_rounded" : "play_arrow_rounded", 44).fg(.white).frame(width: 76, height: 76).background(cs.accent.color, in: Circle()) }.buttonStyle(.plain).accessibilityLabel(tr(m.playing ? "暫停" : "播放"))
        }
        big("forward_30", "前進 30 秒") { m.skip(30) }
        big("skip_next_rounded", "下一章") { m.play(i + 1) }.disabled(i + 1 >= n)
      }.padding(.horizontal, 12).padding(.top, 8)
      HStack(spacing: 2) {
        Button { m.speed = Self.speeds[((Self.speeds.firstIndex(of: m.speed) ?? 1) + 1) % Self.speeds.count] } label: { IconLabel("speed", "\(speedText(m.speed))x") }
        let b = Prefs.shared.num("mediaBoost")
        Menu {
          ForEach(Loudness.steps, id: \.self) { x in Button((abs(b - x) < 0.01 ? "✓ " : "") + Loudness.label(x)) { m.setBoost(x) } }
        } label: { IconLabel("volume_up_outlined", b > 1 ? Loudness.label(b) : "放大音量") }
        Button { sleepSheet(long: true, end: "播完這一集", m.sleepAt, m.sleepAtEnd) { m.sleep(minutes: $0, atEnd: $1) } } label: { SleepLabel(m: m) }.accessibilityLabel(tr("定時關閉"))
        Button { MediaToc.show(m) } label: { IconLabel("format_list_bulleted", "章節") }
      }.buttonStyle(FilledStyle(kind: .text)).padding(.vertical, 12)
    }.background(cs.bg.color.ignoresSafeArea())
  }
  private func big(_ i: String, _ t: String, _ f: @escaping () -> Void) -> some View { IconButton(i, t, size: 32, tap: f).frame(maxWidth: .infinity) }
}
/// 設了定時就倒數
private struct SleepLabel: View {
  @ObservedObject var m: MediaModel
  var body: some View {
    if let t = m.sleepAt { TimelineView(.periodic(from: .now, by: 1)) { c in IconLabel("timer_outlined", clockText(max(t.timeIntervalSince(c.date), 0))) } } else { IconLabel("timer_outlined", m.sleepAtEnd ? "播完" : "定時") }
  }
}
private func speedText(_ s: Double) -> String { s == s.rounded() ? String(format: "%.1f", s) : "\(s)" }

private struct MediaToc: View {
  @Environment(\.cs) private var cs
  @ObservedObject var m: MediaModel
  @MainActor static func show(_ m: MediaModel) { Sheet.show(0.7) { MediaToc(m: m) } }
  var body: some View {
    ScrollViewReader { r in
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(m.chapters.indices, id: \.self) { i in
            Button { Nav.close { m.play(i) } } label: { Text(m.chapters[i].title).fs(14, i == m.index ? .bold : .regular).fg(i == m.index ? cs.accent : cs.ink).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).frame(height: 48).contentShape(Rectangle()) }.buttonStyle(.plain).id(i)
          }
        }
      }.onAppear { r.scrollTo(m.index, anchor: .center) }
    }
  }
}

// MARK: - 影片

struct VideoLayer: UIViewRepresentable {
  final class V: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var l: AVPlayerLayer { layer as! AVPlayerLayer }
  }
  let player: AVPlayer, fit: Int
  func makeUIView(context: Context) -> V {
    let v = V()
    v.l.player = player
    return v
  }
  func updateUIView(_ v: V, context: Context) { v.l.videoGravity = [.resizeAspect, .resizeAspectFill, .resize][fit] }
}

struct VideoScreen: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  @StateObject private var m: MediaModel
  init(target: ReaderTarget) { _m = StateObject(wrappedValue: MediaModel(target)) }

  var body: some View {
    Group { if m.short { ShortScreen(m: m) { full() } } else { plain } }.statusBarHidden(m.short)
  }
  private var plain: some View {
    GeometryReader { g in
      let l = m.chapters, i = m.index
      VStack(spacing: 0) {
        MediaBar(m: m)
        VideoPanel(m: m, full: false) { full() }.frame(height: min(g.size.width * 9 / 16, g.size.height * 0.45))
        HStack(spacing: 0) {
          VStack(alignment: .leading, spacing: 2) {
            Text(l.indices.contains(i) ? l[i].title : "").fs(17, .semibold).lineLimit(2)
            Text(m.web ? m.book.originName : tr("\(m.book.originName)・共 \(l.count) 集")).fs(13).fg(cs.soft).lineLimit(1)
          }.frame(maxWidth: .infinity, alignment: .leading)
          SpeedMenu(m: m, color: cs.ink)
          IconButton("skip_next", "下一集") { m.play(i + 1) }.disabled(i + 1 >= l.count)
        }.padding(EdgeInsets(top: 14, leading: 16, bottom: 4, trailing: 8))
        Line().padding(.vertical, 8)
        if m.web { Spacer() } else {
        Text(tr("選集")).fs(14, .semibold).fg(cs.soft).frame(maxWidth: .infinity, alignment: .leading).padding(EdgeInsets(top: 0, leading: 16, bottom: 8, trailing: 16))
        ScrollViewReader { r in
          ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 84, maximum: 140), spacing: 8)], spacing: 8) {
              ForEach(l.indices, id: \.self) { k in
                let on = k == i
                Button { if !on { m.play(k) } } label: { Text(l[k].title).fs(13, on ? .semibold : .regular).fg(on ? cs.accent : cs.ink).lineLimit(1).padding(.horizontal, 6).frame(maxWidth: .infinity).frame(height: 44).background((on ? cs.tint : cs.deep).color, in: RoundedRectangle(cornerRadius: 10)) }.buttonStyle(.plain).id(k)
              }
            }.padding(EdgeInsets(top: 0, leading: 16, bottom: 24, trailing: 16))
          }.onChange(of: l.count) { _ in r.scrollTo(i, anchor: .center) }
        }
        }
      }
    }.background(cs.bg.color.ignoresSafeArea())
  }
  private func full() {
    let m = m
    Orientation.set(.landscape)
    Nav.cover { VideoPanel(m: m, full: true) {
      Nav.close()
      Orientation.set(nil)
    }.background(Color.black.ignoresSafeArea()).statusBarHidden(true).persistentSystemOverlays(.hidden) }
  }
}

/// 只有全螢幕影片可以橫放
@MainActor
enum Orientation {
  static var mask: UIInterfaceOrientationMask = base
  private static var base: UIInterfaceOrientationMask { UIDevice.current.userInterfaceIdiom == .pad ? .all : .portrait }
  static func set(_ m: UIInterfaceOrientationMask?) {
    mask = m ?? base
    guard let w = Overlay.window, let s = w.windowScene else { return }
    var t: UIViewController? = w.rootViewController
    while let x = t {
      x.setNeedsUpdateOfSupportedInterfaceOrientations()
      t = x.presentedViewController
    }
    s.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { Log.add("轉向：\($0.localizedDescription)") }
  }
}

struct SpeedMenu: View {
  @ObservedObject var m: MediaModel
  let color: RGB
  var body: some View {
    Menu {
      ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0], id: \.self) { s in Button("\(speedText(s))x") { m.speed = s } }
    } label: {
      HStack(spacing: 4) {
        Icon("speed", 20)
        Text("\(speedText(m.speed))x").fs(14)
      }.fg(color).padding(8).contentShape(Rectangle())
    }
  }
}

/// 畫面、手勢、控制列；一般與全螢幕共用
struct VideoPanel: View {
  @ObservedObject var m: MediaModel
  let full: Bool
  let toggleFull: () -> Void
  @State private var controls = true
  @State private var locked = false
  @State private var drawer = false
  @State private var fit = 0
  @State private var hint: String?
  @State private var target: Double?
  @State private var from = 0.0
  @State private var fast = false
  @State private var slide: Double?
  /// 每次操作加一，四秒沒動就收起控制列
  @State private var touch = 0
  private let w = RGB.white
  private static let fits = ["原始比例", "鋪滿畫面", "拉伸填滿"]

  var body: some View {
    GeometryReader { g in
      ZStack {
        Color.black
        VideoLayer(player: m.player, fit: fit)
        Color.clear.contentShape(Rectangle()).gesture(gestures(g.size.width))
        if m.loading || m.buffering { Spinner().allowsHitTesting(false) }
        if let e = m.error, !m.loading { failed(e) }
        bubbles
        if controls, m.error == nil {
          if locked {
            IconButton("lock_outline", "解除鎖定", color: w) {
              locked = false
              touch += 1
            }.background(.black.opacity(0.54), in: Circle()).padding(16).frame(maxWidth: .infinity, alignment: .leading)
          } else {
            if full { top.frame(maxHeight: .infinity, alignment: .top) }
            bottom.frame(maxHeight: .infinity, alignment: .bottom)
          }
        }
        if drawer { episodes.frame(width: min(g.size.width * 0.42, 320)).frame(maxWidth: .infinity, alignment: .trailing) }
      }.clipped()
    }
    .task(id: touch) {
      try? await Task.sleep(nanoseconds: 4_000_000_000)
      if !Task.isCancelled, m.playing, !drawer, slide == nil { controls = false }
    }
    .onChange(of: m.playing) { _ in touch += 1 }
  }

  private func say(_ s: String) {
    hint = s
    touch += 1
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { if hint == s { hint = nil } }
  }
  /// 左右拖曳調進度、按住兩倍速、點一下收放控制列、點兩下暫停
  private func gestures(_ width: CGFloat) -> some Gesture {
    let ok = !locked && !drawer && m.duration > 0
    let drag = DragGesture(minimumDistance: 14).onChanged { d in
      guard ok, target != nil || abs(d.translation.width) > abs(d.translation.height) else { return }
      if target == nil { from = m.position }
      let span = min(180, max(60, m.duration * 0.12))
      target = min(max(from + Double(d.translation.width / max(width, 200)) * span, 0), m.duration)
    }.onEnded { _ in
      if let t = target { m.seek(t) }
      target = nil
      touch += 1
    }
    let hold = LongPressGesture(minimumDuration: 0.4).sequenced(before: DragGesture(minimumDistance: 0)).onChanged { v in
      if case .second(true, _) = v, ok, !fast {
        fast = true
        m.hold(true)
      }
    }.onEnded { _ in unhold() }
    let taps = TapGesture(count: 2).onEnded { if !locked { m.toggle() } }.exclusively(before: TapGesture().onEnded {
      if drawer { drawer = false } else { controls.toggle() }
      touch += 1
    })
    return drag.simultaneously(with: hold).simultaneously(with: taps)
  }
  private func unhold() {
    if fast { m.hold(false) }
    fast = false
  }

  private func failed(_ e: String) -> some View {
    VStack(spacing: 10) {
      Text(e).fs(13).fg(w.alpha(0.7)).multilineTextAlignment(.center)
      HStack {
        Button(tr("重試")) { m.play(m.index, resume: true) }
        Button(tr("詳細資訊")) { showDetail(m) }
      }.buttonStyle(FilledStyle(kind: .text))
    }.padding(20)
  }
  @ViewBuilder private var bubbles: some View {
    if fast { bubble("2.0x 倍速播放中").padding(12).frame(maxHeight: .infinity, alignment: .top) }
    if let t = target {
      VStack(spacing: 2) {
        Text("\(clockText(t)) / \(clockText(m.duration))").fs(18, .bold).fg(w)
        Text((t >= from ? "+" : "") + clockText(t - from)).fs(13).fg(w.alpha(0.8))
      }.padding(.horizontal, 18).padding(.vertical, 10).background(.black.opacity(0.87), in: RoundedRectangle(cornerRadius: 14)).allowsHitTesting(false)
    } else if let hint, !fast { bubble(hint) }
  }
  private func bubble(_ s: String) -> some View { Text(tr(s)).fs(13, .semibold).fg(w).padding(.horizontal, 14).padding(.vertical, 7).background(.black.opacity(0.87), in: Capsule()).allowsHitTesting(false) }

  private var top: some View {
    HStack(spacing: 0) {
      IconButton("close", "退出全螢幕", size: 26, color: w, tap: toggleFull)
      Text("\(m.book.name) · \(m.chapters.indices.contains(m.index) ? m.chapters[m.index].title : "")").fs(16, .semibold).fg(w).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
      IconButton("aspect_ratio_outlined", Self.fits[fit], color: w) {
        fit = (fit + 1) % 3
        say(Self.fits[fit])
      }
      IconButton("lock_open_outlined", "鎖定螢幕", color: w) {
        locked = true
        touch += 1
      }
      if m.chapters.count > 1 { IconButton("video_library_outlined", "選集", color: w) { drawer.toggle() } }
    }.padding(.horizontal, 8).padding(.vertical, 4).background(LinearGradient(colors: [.black.opacity(0.87), .clear], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
  }
  private var bottom: some View {
    let p = target ?? slide ?? m.position
    return VStack(spacing: 0) {
      HStack(spacing: 8) {
        Text(clockText(p)).fs(12).fg(w)
        YDSlider(value: Binding(get: { p }, set: { slide = $0 }), range: 0...max(m.duration, 1)) {
          if let s = slide { m.seek(s) }
          slide = nil
          touch += 1
        }
        Text(clockText(m.duration)).fs(12).fg(w)
      }.padding(.horizontal, 8)
      HStack(spacing: 0) {
        IconButton(m.playing ? "pause_rounded" : "play_arrow_rounded", m.playing ? "暫停" : "播放", size: 28, color: w) {
          m.toggle()
          touch += 1
        }
        IconButton("replay_10", "快退 10 秒", size: 22, color: w) {
          m.skip(-10)
          say("快退 10 秒")
        }
        IconButton("forward_10", "快進 10 秒", size: 22, color: w) {
          m.skip(10)
          say("快進 10 秒")
        }
        if full, m.index + 1 < m.chapters.count { IconButton("skip_next", "下一集", color: w) { m.play(m.index + 1) } }
        Spacer()
        SpeedMenu(m: m, color: w)
        IconButton(full ? "fullscreen_exit" : "fullscreen", full ? "退出全螢幕" : "全螢幕", color: w, tap: toggleFull)
      }
    }.padding(.horizontal, full ? 16 : 4).padding(.top, 10).background(LinearGradient(colors: [.clear, .black.opacity(0.87)], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
  }
  private var episodes: some View {
    VStack(spacing: 0) {
      HStack {
        Text(tr("選集")).fs(16, .bold).fg(w).padding(.leading, 16)
        Spacer()
        IconButton("close", "關閉", size: 20, color: w.alpha(0.7)) { drawer = false }
      }
      ScrollView {
        LazyVStack(spacing: 8) {
          ForEach(m.chapters.indices, id: \.self) { i in
            let on = i == m.index
            Button { if !on {
              drawer = false
              m.play(i)
            } } label: { Text(m.chapters[i].title).fs(13, on ? .bold : .regular).fg(on ? w : w.alpha(0.7)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 10).background(.white.opacity(on ? 0.24 : 0.1), in: RoundedRectangle(cornerRadius: 8)) }.buttonStyle(.plain)
          }
        }.padding(12)
      }
    }.background(.black.opacity(0.9))
  }
}
