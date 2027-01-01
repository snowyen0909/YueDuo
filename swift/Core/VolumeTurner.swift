import Foundation

/// 音量鍵翻頁的判斷：音量離開基準就是按了鍵，翻一頁再調回去；調好之前的變化都不算，確定回到基準才接下一次
@MainActor
final class VolumeTurner {
  var read: () -> Float = { 0.5 }
  var write: (Float) -> Void = { _ in }
  var later: (Double, @escaping @MainActor () -> Void) -> Void = { _, _ in }
  /// true 往下一頁
  var turn: (Bool) -> Void = { _ in }
  /// 有彈窗蓋著，當一般音量鍵用
  var covered: () -> Bool = { false }

  private(set) var on = false
  /// original 是使用者自己的音量，base 是翻頁期間停住的音量
  private(set) var original: Float = 0.5, base: Float = 0.5
  private var busy = false, round = 0

  private func at(_ v: Float) -> Bool { abs(read() - v) < 0.01 }
  /// 最大或最小時按了不會變，先往中間挪一點
  private func middle(_ v: Float) -> Float { min(max(v, 0.1), 0.9) }

  func start() {
    on = true
    original = read()
    base = middle(original)
    settle()
  }
  /// 換了耳機或喇叭，音量本來就會跳
  func rebase() { if on { start() } }
  private func settle() {
    busy = true
    round += 1
    let r = round
    later(0.3) { [self] in
      if !on || r != round { return }
      if at(base) { busy = false } else { pull(r, 0) }
    }
  }
  func stop() {
    if !on { return }
    on = false
    round += 1
    let r = round
    if at(original) { return }
    write(original)
    later(0.2) { [self] in if r == round, !at(original) { write(original) } }
  }
  func changed(_ v: Float) {
    if !on || busy || abs(v - base) < 0.01 { return }
    if covered() {
      original = v
      base = middle(v)
      return
    }
    busy = true
    round += 1
    turn(v < base)
    pull(round, 0)
  }
  private func pull(_ r: Int, _ n: Int) {
    write(base)
    later(0.15) { [self] in
      if !on || r != round { return }
      if at(base) { busy = false } else if n < 4 { pull(r, n + 1) } else {
        // 調不回去就認了，至少下一次還能翻
        base = middle(read())
        busy = false
      }
    }
  }
}
