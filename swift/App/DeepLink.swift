import SwiftUI
import UIKit
import UserNotifications

/// 一鍵導入：yuedu:// legado:// yueduo:// 與 Aidoku 的 aidoku://addSourceList
@MainActor
enum DeepLink {
  nonisolated static func handles(_ u: URL) -> Bool { ["legado", "yuedu", "yueduo", "aidoku"].contains(u.scheme?.lowercased() ?? "") }
  private static var last = ("", Date.distantPast)

  static func open(_ u: URL) {
    if u.isFileURL { return file(u) }
    guard handles(u) else { return }
    // 啟動時可能收到兩次
    if u.absoluteString == last.0, -last.1.timeIntervalSinceNow < 3 { return }
    last = (u.absoluteString, Date())
    Log.add("連結：\(u.absoluteString)")
    let app = AppState.shared, q = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems ?? []
    func arg(_ k: String) -> String { q.first { $0.name == k }?.value ?? "" }
    if u.scheme?.lowercased() == "aidoku" { return aidoku("\(u.host ?? "")\(u.path)".lowercased(), arg("url")) }
    let src = arg("src"), at = "\(u.host ?? "")\(u.path)".lowercased()
    if src.isEmpty { return }
    Task {
      do {
        var t = src.trimmed
        if !t.hasPrefix("["), !t.hasPrefix("{") {
          app.show("下載中…")
          let (d, c, _, _) = try await HTTP.data(t, headers: ["User-Agent": HTTP.userAgent], timeout: 30)
          if c >= 400 { throw AppError("HTTP \(c)") }
          t = Charset.decode(d, nil)
        }
        let b = at.contains("rss") ? [] : BookSource.parseList(t.replacingOccurrences(of: "\u{FEFF}", with: "")), r = at.contains("booksource") ? [] : RssSource.parse(t)
        if b.isEmpty, r.isEmpty { return app.show("這個連結裡沒有找到書源或訂閱源") }
        preview(b, r) {
          if !b.isEmpty { app.importSources(t) }
          if !r.isEmpty {
            RssSource.add(r)
            app.poke()
          }
          app.show([b.isEmpty ? "" : "已導入 \(b.count) 個書源", r.isEmpty ? "" : "已導入 \(r.count) 個訂閱源"].filter { !$0.isEmpty }.joined(separator: "，"))
        }
      } catch { app.show("下載失敗：\(error.localizedDescription)") }
    }
  }

  private static func file(_ u: URL) {
    let ok = u.startAccessingSecurityScopedResource(), app = AppState.shared, e = u.pathExtension.lowercased()
    if ["json", "aix"].contains(e) {
      let d = try? Data(contentsOf: u)
      if ok { u.stopAccessingSecurityScopedResource() }
      if let d { Task { await app.importAny(d) } }
      return
    }
    // 先複製出來，權限很快就收回
    let to = FileManager.default.temporaryDirectory.appendingPathComponent(u.lastPathComponent)
    try? FileManager.default.removeItem(at: to)
    try? FileManager.default.copyItem(at: u, to: to)
    if ok { u.stopAccessingSecurityScopedResource() }
    Task { await app.importBooks([to]) }
  }

  private static func aidoku(_ act: String, _ url: String) {
    let app = AppState.shared
    guard act.contains("addsourcelist"), url.hasPrefix("http") else { return app.show("看不懂這個 Aidoku 連結") }
    Task {
      do {
        let r = try await Aidoku.repo(url), have = Aidoku.repos.contains(url)
        Dialog.confirm("加入 Aidoku 書源清單", "\(url)\n\n裡面有 \(r.items.count) 個書源。" + (have ? "\n（這個清單已經加過了）" : "加入後就能在「Aidoku 書源」裡挑選安裝。"), ok: have ? "打開清單" : "加入") {
          if !have { Aidoku.repos.append(url) }
          Nav.push { AidokuSourcesView(tab: 1) }
        }
      } catch { app.show("讀取書源清單失敗：\(error.localizedDescription)") }
    }
  }

  private static func preview(_ b: [BookSource], _ r: [RssSource], _ f: @escaping () -> Void) {
    let app = AppState.shared, h1 = Set(app.sources.map(\.url)), h2 = Set(RssSource.all.map(\.url))
    let rows = b.map { ("menu_book_outlined", $0.name, filled($0.group) ?? $0.url, h1.contains($0.url)) } + r.map { ("rss_feed", $0.name, filled($0.group) ?? $0.url, h2.contains($0.url)) }
    let n = rows.filter(\.3).count
    Sheet.show(rows.count > 4 ? 0.7 : 0.45) {
      VStack(spacing: 0) {
        ListRow(title: [b.isEmpty ? "" : "\(b.count) 個書源", r.isEmpty ? "" : "\(r.count) 個訂閱源"].filter { !$0.isEmpty }.joined(separator: "、"), subtitle: n == 0 ? "全部都是新的" : "其中 \(n) 個已經有了，會更新成這個版本")
        Line()
        ScrollView { LazyVStack(spacing: 0) { ForEach(rows.indices, id: \.self) { i in ListRow(icon: rows[i].0, title: rows[i].1, subtitle: rows[i].2, lines: 1, trailing: { Tag(rows[i].3 ? "更新" : "新增") }) } } }
        HStack(spacing: 12) {
          Button(tr("取消")) { Nav.close() }.buttonStyle(FilledStyle(kind: .outline, wide: true))
          Button(tr("導入")) { Nav.close(then: f) }.buttonStyle(FilledStyle(wide: true))
        }.padding(16)
      }
    }
  }
}

/// 下載完成的提醒：App 在前景用畫面提示，在背景用系統通知
@MainActor
enum Notifier {
  private static var asked = false
  static func ask() {
    if asked { return }
    asked = true
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
  }
  static func send(_ title: String, _ text: String) {
    if UIApplication.shared.applicationState == .active { return AppState.shared.show("\(title)\n\(text)") }
    let c = UNMutableNotificationContent()
    c.title = title
    c.body = text
    c.sound = .default
    UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
  }
}
