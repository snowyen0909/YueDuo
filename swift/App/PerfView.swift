import QuartzCore
import SwiftUI

/// 主執行緒卡住（畫面停住）超過 50 毫秒就記下來
final class HitchMonitor: NSObject {
  static let shared = HitchMonitor()
  private var last: CFTimeInterval = 0
  private var link: CADisplayLink?

  func start() {
    let l = CADisplayLink(target: self, selector: #selector(tick))
    l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
    l.add(to: .main, forMode: .common)
    link = l
    NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.last = 0 }
  }

  @objc private func tick(_ l: CADisplayLink) {
    if last > 0 {
      let gap = (l.timestamp - last) * 1000
      if gap > 50, UIApplication.shared.applicationState == .active { Perf.add("畫面停住", ms: gap) }
    }
    last = l.timestamp
  }
}

struct PerfView: View {
  @State private var rows: [Perf.Row] = []
  @State private var logs: [String] = []

  var body: some View {
    NavigationStack {
      List {
        Section("各步驟耗時（毫秒）") {
          if rows.isEmpty { Text("還沒有紀錄，先開本書看看").foregroundStyle(.secondary) }
          ForEach(rows) { r in
            HStack {
              Text(r.name)
              Spacer()
              VStack(alignment: .trailing) {
                Text("一般 \(Int(r.median))・最久 \(Int(r.worst))").font(.callout.monospacedDigit())
                Text("\(r.count) 次").font(.caption).foregroundStyle(.secondary)
              }
            }
          }
        }
        Section("日誌") { ForEach(Array(logs.suffix(60).reversed().enumerated()), id: \.offset) { Text($0.element).font(.caption2.monospaced()).lineLimit(6) } }
      }
      .navigationTitle("效能")
      .toolbar {
        ToolbarItem(placement: .navigationBarLeading) {
          Button("清除") {
            Perf.clear()
            Log.clear()
            reload()
          }
        }
        ToolbarItem(placement: .navigationBarTrailing) { ShareLink(item: report) { Image(systemName: "square.and.arrow.up") } }
      }
      .onAppear(perform: reload)
      .refreshable { reload() }
    }
  }

  private func reload() {
    rows = Perf.summary
    logs = Log.all
  }
  private var report: String {
    "閱多試驗版 效能\n" + rows.map { "\($0.name)：\($0.count) 次，一般 \(Int($0.median)) ms，最久 \(Int($0.worst)) ms" }.joined(separator: "\n")
      + "\n\n日誌\n" + logs.suffix(80).joined(separator: "\n")
  }
}
