import Foundation

/// 效能紀錄：各步驟花了多久，給試驗版比較用
enum Perf {
  struct Entry: Identifiable, Sendable {
    let id = UUID()
    let name: String
    let ms: Double
    let at = Date()
  }
  private static let list = Locked<[Entry]>([])
  static func add(_ name: String, _ since: Date) { add(name, ms: Date().timeIntervalSince(since) * 1000) }
  static func add(_ name: String, ms: Double) {
    list.with {
      $0.append(Entry(name: name, ms: ms))
      if $0.count > 1000 { $0.removeFirst($0.count - 1000) }
    }
  }
  static var entries: [Entry] { list.with { $0 } }
  static func clear() { list.with { $0.removeAll() } }

  struct Row: Identifiable, Sendable {
    var id: String { name }
    let name: String
    let count: Int, median: Double, worst: Double
  }
  static var summary: [Row] {
    Dictionary(grouping: entries, by: \.name).map { k, v in
      let s = v.map(\.ms).sorted()
      return Row(name: k, count: s.count, median: s[s.count / 2], worst: s.last ?? 0)
    }.sorted { $0.name < $1.name }
  }
}
