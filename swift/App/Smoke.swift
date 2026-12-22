#if DEBUG
  import SwiftUI

  /// 只在除錯版存在：CI 用模擬器自動跑一遍流程並截圖（YD_SMOKE=explore|reader|menu）
  enum Smoke {
    static let turn = Notification.Name("smoke.turn")
    static var mode: String? { ProcessInfo.processInfo.environment["YD_SMOKE"] }
    static func note(_ s: String) {
      let u = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("smoke.txt")
      let old = (try? String(contentsOf: u, encoding: .utf8)) ?? ""
      try? (old + s + "\n").write(to: u, atomically: true, encoding: .utf8)
    }
    static func report() {
      for r in Perf.summary { note("PERF \(r.name)：\(r.count) 次，一般 \(Int(r.median))，最久 \(Int(r.worst))") }
      for l in Log.all { note("LOG \(l)") }
    }
  }

  struct SmokeView: View {
    let mode: String
    @EnvironmentObject var app: AppState
    @State private var target: ReaderTarget?
    @State private var detail: Book?

    var body: some View {
      Group {
        if mode == "explore" {
          ExploreView()
        } else if let target {
          ReaderScreen(target: target)
        } else if let detail {
          NavigationStack { DetailView(book: detail) }
        } else {
          ProgressView()
        }
      }
      .task { await run() }
    }

    private func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }

    private func run() async {
      do {
        let d = try await HTTP.data("http://127.0.0.1:8765/source.json").0
        app.importSources(String(decoding: d, as: UTF8.self))
        guard let s = app.sources.first else { return Smoke.note("FAIL 沒有書源") }
        if mode == "explore" {
          await sleep(6)
          return Smoke.report()
        }
        let l = try await WebBook(s, on: .reader).search("測試")
        Smoke.note("SEARCH \(l.count) \(l.first?.name ?? "")")
        guard let b = l.first else { return Smoke.report() }
        if mode == "detail" {
          detail = b
          await sleep(4)
          return Smoke.report()
        }
        app.addBook(b)
        if mode == "epub" { return }
        target = ReaderTarget(book: b)
        await sleep(4)
        for i in 0..<14 {
          NotificationCenter.default.post(name: Smoke.turn, object: i < 10)
          await sleep(1.1)
          let k = app.books.first
          Smoke.note("TURN \(i) 章 \(k?.durChapterIndex ?? -1) 位置 \(k?.durChapterPos ?? -1)")
        }
        Smoke.report()
        Smoke.note("DONE")
      } catch { Smoke.note("FAIL \(error)") }
    }
  }
#endif
