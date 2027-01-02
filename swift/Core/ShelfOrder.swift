import Foundation

/// 書架怎麼排：書照選的方式，資料夾照使用者排的順序（不跟著書跑）
enum ShelfOrder {
  static let keys = ["recent", "update", "added", "name"]
  static let names = ["最近閱讀", "最近更新", "加入時間", "書名"]

  /// 一樣的（例如都沒有更新過）維持書架原本的順序
  static func sort(_ l: [Book], _ by: String) -> [Book] {
    func stable(_ f: (Book, Book) -> Int) -> [Book] {
      l.enumerated().sorted { a, b in
        let c = f(a.element, b.element)
        return c == 0 ? a.offset < b.offset : c < 0
      }.map(\.element)
    }
    func late(_ a: Double, _ b: Double) -> Int { a == b ? 0 : a > b ? -1 : 1 }
    switch by {
    case "update": return stable { late($0.updateTime, $1.updateTime) }
    case "added": return stable { late($0.addTime, $1.addTime) }
    case "name": return stable { $0.name.localizedStandardCompare($1.name).rawValue }
    default: return l
    }
  }

  /// 排過的照排好的順序，新的放後面
  static func folders(_ books: [Book], _ saved: [String]) -> [String] {
    var seen = Set<String>()
    let all = books.map(\.group).filter { !$0.isEmpty && seen.insert($0).inserted }
    var used = Set<String>()
    let old = saved.filter { seen.contains($0) && used.insert($0).inserted }
    return old + all.filter { !used.contains($0) }
  }
  /// 把一個資料夾移到另一個現在的位置
  static func place(_ l: [String], _ f: String, at t: String) -> [String] {
    guard f != t, let a = l.firstIndex(of: f), let b = l.firstIndex(of: t) else { return l }
    var n = l
    n.remove(at: a)
    n.insert(f, at: b)
    return n
  }
}
