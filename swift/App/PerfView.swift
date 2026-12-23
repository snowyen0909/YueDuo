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
  @Environment(\.cs) private var cs
  @State private var rows: [Perf.Row] = []
  @State private var logs: [String] = []

  var body: some View {
    Page("效能") {
      ShareLink(item: report) { Icon("ios_share").fg(cs.ink).frame(width: 44, height: 44) }
      IconButton("delete_outline", "清除") {
        Perf.clear()
        reload()
      }
    } content: {
      if rows.isEmpty { EmptyHint(icon: "speed", title: "還沒有紀錄，先開本書看看") } else {
        ListPage {
          GroupCard {
            ForEach(rows) { r in
              ListRow(title: r.name, trailing: {
                VStack(alignment: .trailing) {
                  Text("一般 \(Int(r.median))・最久 \(Int(r.worst)) ms").fs(13)
                  Text("\(r.count) 次").fs(11)
                }
              })
            }
          }.padding(.top, 8)
        }
      }
    }.onAppear(perform: reload)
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
