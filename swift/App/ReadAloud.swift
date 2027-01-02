import AVFoundation
import Combine
import MediaPlayer
import UIKit

/// 小說朗讀：整個 App 共用一個。離開閱讀頁也會繼續唸，閱讀頁只負責高亮與跟著翻頁
@MainActor
final class ReadAloud: ObservableObject {
  static let shared = ReadAloud()

  @Published private(set) var book: Book?
  @Published private(set) var chapters: [BookChapter] = []
  @Published private(set) var chapter = 0
  @Published private(set) var index = 0
  /// 有朗讀工作（播放中或暫停中）
  @Published private(set) var active = false
  @Published private(set) var paused = false
  @Published private(set) var loading = false
  @Published private(set) var error: String?
  @Published private(set) var speakerName: String?
  @Published private(set) var delivery: Delivery?
  @Published private(set) var sleepAt: Date?
  @Published private(set) var sleepAtChapterEnd = false

  private(set) var content = ""
  private(set) var lines: [Sentence] = []
  /// 最近一句開始的時間
  private(set) var progressAt = Date()
  /// 開著的閱讀頁數量
  var readers = 0

  private let speaker = Speaker()
  private let keeper = SilentKeeper()
  private var source: BookSource?
  private var interrupted = false
  private var sinceSave = 0
  private var prefetched: Int?
  private var sleepTimer: Timer?
  private var work = 0
  private var watch: [AnyCancellable] = []

  private init() {
    speaker.onDone = { [weak self] in self?.next() }
    speaker.onError = { [weak self] e in
      guard let self else { return }
      self.error = e
      Log.add("朗讀失敗：\(e)")
      self.pause()
    }
    let c = NotificationCenter.default
    c.publisher(for: AVAudioSession.interruptionNotification).receive(on: DispatchQueue.main).sink { [weak self] n in self?.interruption(n) }.store(in: &watch)
    // 拔掉耳機就暫停
    c.publisher(for: AVAudioSession.routeChangeNotification).receive(on: DispatchQueue.main).sink { [weak self] n in
      let r = (n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
      if r == .oldDeviceUnavailable { self?.pause() }
    }.store(in: &watch)
    AICast.onChange = { [weak self] in self?.objectWillChange.send() }
  }

  func isBook(_ b: Book) -> Bool { active && book?.bookUrl == b.bookUrl }
  var title: String { chapters.indices.contains(chapter) ? chapters[chapter].title : "" }
  var sentence: String { active && lines.indices.contains(index) ? lines[index].text : "" }
  var progress: Double { lines.isEmpty ? 0 : min(Double(index) / Double(lines.count), 1) }
  /// 目前句子在正文中的範圍
  var highlight: Range<Int>? { active && lines.indices.contains(index) ? lines[index].start..<lines[index].end : nil }
  /// 本章還要幾分鐘（常速約每分鐘 260 字）
  var remaining: Int {
    guard active, lines.indices.contains(index) else { return 0 }
    let n = lines[index...].reduce(0) { $0 + $1.text.count }
    return max(Int((Double(n) / (260 * min(max(Prefs.shared.num("ttsRate") / 0.5, 0.5), 3))).rounded(.up)), 1)
  }

  static func split(_ t: String) -> [Sentence] {
    let on = !Voice.isSystem(Voice.current)
    // 線上語音按整句切，系統語音到逗號就切
    let l = Sentences.ranges(t, minLen: on ? 12 : 4, comma: !on)
    return RoleCast.enabled ? DialogueScript.split(t, l) : l
  }

  // MARK: 控制

  /// 從這章第 `from` 個字（進度的算法）開始唸
  func start(_ b: Book, _ s: BookSource?, _ l: [BookChapter], _ i: Int, from: Int) {
    AudioHub.shared.stop()
    speaker.stop()
    if book?.bookUrl != b.bookUrl { speaker.reset() }
    book = b
    source = s
    chapters = l
    active = true
    paused = false
    error = nil
    interrupted = false
    VolumeKeys.paused = true
    activate()
    ReadingStats.shared.setPlaying(true)
    remote()
    go(i, from: from)
  }

  func pause() {
    guard active, !paused else { return }
    paused = true
    speaker.stop()
    keeper.stop()
    ReadingStats.shared.setPlaying(false)
    save()
    nowPlaying()
  }
  func resume() {
    guard active, paused else { return }
    paused = false
    interrupted = false
    error = nil
    activate()
    ReadingStats.shared.setPlaying(true)
    if lines.isEmpty { go(chapter, from: book?.durChapterPos ?? 0) } else { speak() }
  }
  func toggle() { paused ? resume() : pause() }

  func stop() {
    guard active else { return }
    save()
    work += 1
    active = false
    paused = false
    loading = false
    speakerName = nil
    delivery = nil
    prefetched = nil
    cancelSleep()
    speaker.reset()
    keeper.stop()
    ReadingStats.shared.setPlaying(false)
    if readers == 0 { ReadingStats.shared.stop() }
    MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    Self.session(false)
    VolumeKeys.paused = false
  }

  func jump(_ i: Int) {
    guard active, chapters.indices.contains(i) else { return }
    speaker.stop()
    go(i, from: 0)
  }
  func restart(at pos: Int) {
    guard active else { return }
    speaker.stop()
    index = lines.firstIndex { $0.end > pos } ?? 0
    paused = false
    activate()
    speak()
  }
  /// 換了聲音、多角色：從目前這句重新唸
  func refresh() {
    guard active else { return }
    speaker.reset()
    prefetched = nil
    // 線上、系統的斷句方式不同，重新切並保持位置
    let at = highlight?.lowerBound ?? 0
    lines = Self.split(content)
    index = lines.firstIndex { $0.end > at } ?? 0
    if !paused, !loading { speak() }
  }
  /// 改了語速、音量
  func applyRate() {
    guard active, !paused, !loading else { return }
    speaker.reset()
    speak()
  }
  func applyBoost() {
    speaker.reload()
    if active, !paused, !loading { speak() }
  }
  func applyMix() { if active { activate() } }

  // MARK: 定時

  func sleep(minutes: Int?, chapterEnd: Bool = false) {
    sleepTimer?.invalidate()
    sleepAtChapterEnd = chapterEnd
    sleepAt = minutes.map { Date(timeIntervalSinceNow: Double($0) * 60) }
    guard let sleepAt else { return }
    let t = Timer(fire: sleepAt, interval: 0, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.sleepAt = nil
        self?.pause()
      }
    }
    RunLoop.main.add(t, forMode: .common)
    sleepTimer = t
  }
  func cancelSleep() { sleep(minutes: nil) }

  // MARK: 內部

  /// 載入一章再唸
  private func go(_ i: Int, from: Int) {
    guard let b = book else { return }
    work += 1
    let me = work, old = content
    chapter = i
    index = 0
    lines = []
    content = ""
    loading = true
    prefetched = nil
    Task {
      do {
        let t = try await ChapterText.spoken(b, source, chapters, i, translate: true)
        guard me == work, active else { return }
        content = t
        lines = Self.split(t)
        index = lines.firstIndex { $0.end > from } ?? 0
        error = nil
        loading = false
        analyze(i, t, previous: old)
        save()
        if paused { nowPlaying() } else { speak() }
      } catch {
        guard me == work, active else { return }
        loading = false
        self.error = error.localizedDescription
        Log.add("朗讀換章失敗：\(error.localizedDescription)")
        pause()
      }
    }
  }

  private func segment(_ t: String, _ s: Sentence) -> (Speech, RoleCast.Segment) {
    let g = RoleCast.resolve(book?.bookUrl ?? "", t, s)
    return (Speech(voice: g.voice ?? Voice.current, text: Pronunciation.apply(s.text), delivery: g.delivery), g)
  }

  private func speak() {
    guard active, !paused, !loading else { return }
    guard index < lines.count else { return nextChapter() }
    let (s, g) = segment(content, lines[index])
    if speakerName != g.speaker { speakerName = g.speaker }
    if delivery != g.delivery { delivery = g.delivery }
    progressAt = Date()
    sinceSave += 1
    if sinceSave >= 8 { save() }
    speaker.speak(s)
    nowPlaying()
    for l in lines.dropFirst(index + 1).prefix(3) { speaker.prepare(segment(content, l).0) }
    // 快唸完時先把下一章抓好、合成前兩句，換章幾乎沒有停頓
    let n = chapter + 1
    if index + 4 >= lines.count, n < chapters.count, prefetched != n, let b = book {
      prefetched = n
      let me = work, old = content
      Task {
        guard let t = try? await ChapterText.spoken(b, source, chapters, n, translate: true) else { return prefetched = nil }
        guard me == work, active, !paused else { return }
        analyze(n, t, previous: old)
        for l in Self.split(t).prefix(2) { speaker.prepare(segment(t, l).0) }
      }
    }
  }

  private func next() {
    guard active, !paused else { return }
    index += 1
    // 逐句模式：唸完一句就停
    if Prefs.shared.bool("ttsSentenceMode"), index < lines.count { return pause() }
    speak()
  }
  private func nextChapter() {
    if sleepAtChapterEnd {
      sleepAtChapterEnd = false
      index = max(lines.count - 1, 0)
      return pause()
    }
    guard chapter + 1 < chapters.count else { return stop() }
    ReadingStats.shared.chapter()
    go(chapter + 1, from: 0)
  }
  #if DEBUG
    func smokeNext() { next() }
  #endif

  /// 開了 AI 角色分析就在背景跑
  private func analyze(_ i: Int, _ t: String, previous: String) {
    guard let b = book?.bookUrl, RoleCast.enabled, AICast.enabled, AICast.config != nil, AICast.cached(b, t) == nil else { return }
    Task {
      do { try await AICast.analyze(b, chapter: i, t, previous: previous) } catch { Log.add("AI 說書：背景分析略過，\(error.localizedDescription)") }
    }
  }

  private func save() {
    sinceSave = 0
    guard var b = book, !lines.isEmpty || active, chapters.indices.contains(chapter) else { return }
    b.durChapterIndex = chapter
    b.durChapterTitle = title
    if lines.indices.contains(index) { b.durChapterPos = lines[index].start }
    b.totalChapters = chapters.count
    b.lastReadTime = Date().timeIntervalSince1970 * 1000
    book = b
    AppState.shared.saveProgress(b)
  }

  // MARK: 系統

  static func session(_ on: Bool) {
    let s = AVAudioSession.sharedInstance()
    do {
      if on {
        let mix = Prefs.shared.bool("ttsMixWithOthers")
        try s.setCategory(.playback, mode: .spokenAudio, options: mix ? [.mixWithOthers] : [])
      }
      try s.setActive(on, options: on ? [] : .notifyOthersOnDeactivation)
    } catch { Log.add("音訊工作階段：\(error.localizedDescription)") }
  }
  private func activate() {
    Self.session(true)
    keeper.start()
  }

  private func interruption(_ n: Notification) {
    if Prefs.shared.bool("ttsMixWithOthers") { return }
    guard let t = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init) else { return }
    if t == .began {
      if active, !paused {
        pause()
        interrupted = true
      }
    } else {
      let o = AVAudioSession.InterruptionOptions(rawValue: n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
      let go = interrupted && active && paused && o.contains(.shouldResume)
      interrupted = false
      if go { resume() }
    }
  }

  private var wired = false
  /// 鎖定畫面、耳機線控
  private func remote() {
    if wired { return }
    wired = true
    let c = MPRemoteCommandCenter.shared()
    func on(_ m: MPRemoteCommand, _ f: @escaping (ReadAloud) -> Void) {
      m.addTarget { _ in
        MainActor.assumeIsolated {
          guard ReadAloud.shared.active else { return .noActionableNowPlayingItem }
          f(.shared)
          return .success
        }
      }
    }
    on(c.playCommand) { $0.resume() }
    on(c.pauseCommand) { $0.pause() }
    on(c.togglePlayPauseCommand) { $0.toggle() }
    on(c.nextTrackCommand) { $0.jump($0.chapter + 1) }
    on(c.previousTrackCommand) { $0.jump($0.chapter - 1) }
  }
  private func nowPlaying() {
    guard active, let b = book else { return }
    var m: [String: Any] = [
      MPMediaItemPropertyTitle: title, MPMediaItemPropertyArtist: b.name, MPNowPlayingInfoPropertyPlaybackRate: paused ? 0 : 1,
      MPNowPlayingInfoPropertyIsLiveStream: true,
    ]
    if let i = art?.1, art?.0 == b.bookUrl { m[MPMediaItemPropertyArtwork] = i } else if art?.0 != b.bookUrl {
      art = (b.bookUrl, nil)
      Task {
        guard let i = await CoverLoader.load(b), art?.0 == b.bookUrl else { return }
        art = (b.bookUrl, MPMediaItemArtwork(boundsSize: i.size) { _ in i })
        nowPlaying()
      }
    }
    MPNowPlayingInfoCenter.default().nowPlayingInfo = m
  }
  private var art: (String, MPMediaItemArtwork?)?
}
