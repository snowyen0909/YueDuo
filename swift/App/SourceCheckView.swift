import SwiftUI
import UIKit

@MainActor
final class SourceCheckModel: ObservableObject {
  /// 離開頁面也繼續測
  static let shared = SourceCheckModel()
  @Published private(set) var results = SourceCheck.all
  @Published private(set) var list: [String] = []
  @Published private(set) var total = 0
  @Published private(set) var done = 0
  @Published private(set) var busy: Set<String> = []
  @Published private(set) var running = false
  private var task: Task<Void, Never>?
  /// 一條線一次只測一個書源，卡住的不會拖累別人
  private var lanes = (0..<6).map { ScriptWorker("check\($0)", silent: true) }

  func open(_ l: [BookSource]) { if !running { list = l.map(\.url) } }
  func start(_ urls: [String]) {
    if running || urls.isEmpty { return }
    let app = AppState.shared
    var line = urls.compactMap { app.source($0) }.filter { !Aidoku.isAidoku($0.url) }
    total = line.count
    done = 0
    running = true
    UIApplication.shared.isIdleTimerDisabled = true
    task = Task {
      var offline = false
      await withTaskGroup(of: (Int, BookSource, Result<SourceCheck.Result, Error>).self) { g in
        var free = Array(lanes.indices)
        while true {
          while !line.isEmpty, !free.isEmpty, !offline, !Task.isCancelled {
            let i = free.removeFirst(), s = line.removeFirst(), w = lanes[i]
            busy.insert(s.url)
            g.addTask { do { return (i, s, .success(try await SourceCheck.run(s, on: w))) } catch { return (i, s, .failure(error)) } }
          }
          guard let (i, s, r) = await g.next() else { break }
          busy.remove(s.url)
          if case .success(let x) = r {
            done += 1
            results[s.url] = x
            SourceCheck.set(s.url, x)
            if x.state == .ok { DiscoverCache.shared.revive([s.url]) }
          } else if case .failure(let e) = r, e is SourceCheck.Offline { offline = true }
          if !line.isEmpty, !offline, !Task.isCancelled {
            // 腳本還卡著就換一條
            let w = lanes[i]
            if (try? await withLimit(0.5) { try await w.run { _ in true } }) == nil { lanes[i] = ScriptWorker("check\(i)", silent: true) }
          }
          free.append(i)
        }
      }
      busy = []
      running = false
      UIApplication.shared.isIdleTimerDisabled = false
      SourceCheck.save(keep: Set(app.sources.map(\.url)))
      if offline { app.show("沒有網路，已停止檢測") }
    }
  }
  func stop() { task?.cancel() }
}

struct SourceCheckView: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  @ObservedObject private var m = SourceCheckModel.shared
  @State private var only: SourceCheck.State?
  let sources: [BookSource]
  static func name(_ s: SourceCheck.State) -> String { ["fail": "失效", "verify": "要驗證", "login": "要登入", "empty": "沒結果", "ok": "正常"][s.rawValue]! }

  var body: some View {
    let all = m.list.compactMap { app.source($0) }, bad = all.filter { m.results[$0.url]?.state == .fail && $0.enabled }
    let shown = all.filter { only == nil || m.results[$0.url]?.state == only }
    let n = Dictionary(grouping: all.compactMap { m.results[$0.url]?.state }, by: { $0 }).mapValues(\.count)
    Page("檢測書源", actions: {
      Button(tr(m.running ? "停止" : "開始")) { if m.running { m.stop() } else { m.start(m.list) } }.buttonStyle(FilledStyle(height: 36)).padding(.trailing, 10)
    }) {
      VStack(spacing: 0) {
        if m.running {
          ThinProgress(value: Double(m.done) / Double(max(m.total, 1))).padding(.horizontal, 16)
          Text("\(m.done)/\(m.total)").fs(12.5).fg(cs.soft).padding(.vertical, 8)
        }
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 8) {
            Chip(text: tr("全部") + " \(all.count)", on: only == nil) { only = nil }
            ForEach(SourceCheck.State.allCases.filter { n[$0] != nil }, id: \.self) { s in Chip(text: tr(Self.name(s)) + " \(n[s]!)", on: only == s) { only = only == s ? nil : s } }
          }.padding(.horizontal, 16).padding(.vertical, 1)
        }.padding(.bottom, 8)
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(shown) { s in
              row(s)
              Line(indent: 18)
            }
          }.background(cs.card.color).clipShape(RoundedRectangle(cornerRadius: 20)).padding(EdgeInsets(top: 0, leading: 16, bottom: 100, trailing: 16))
        }
      }
    }
    .overlay(alignment: .bottom) {
      if !m.running, !bad.isEmpty {
        Button(tr("停用 \(bad.count) 個失效的書源")) {
          app.editSources(Set(bad.map(\.url))) { $0.enabled = false }
          app.show("已停用 \(bad.count) 個書源")
        }.buttonStyle(FilledStyle(height: 50, wide: true)).padding(.horizontal, 20).padding(.bottom, 24)
      }
    }
    .onAppear { m.open(sources) }
  }

  private func row(_ s: BookSource) -> some View {
    let r = m.results[s.url]
    return HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 3) {
        Text(s.name.isEmpty ? s.url : s.name).fs(15.5, .semibold).fg(s.enabled ? cs.ink : cs.soft).lineLimit(1)
        if let r, r.state != .ok { Text(tr(r.stage) + "：" + tr(r.message)).fs(12).fg(cs.soft).lineLimit(2) }
      }.frame(maxWidth: .infinity, alignment: .leading)
      if !s.enabled { Tag("已停用") }
      if m.busy.contains(s.url) { Spinner(size: 18, width: 2) } else if let r {
        if r.state == .ok { Text(String(format: "%.1fs", Double(r.ms) / 1000)).fs(12.5).fg(cs.soft) }
        Text(tr(Self.name(r.state))).fs(13, .semibold).fg(r.state == .fail ? cs.error : r.state == .ok ? cs.accent : cs.ink)
      }
    }
    .padding(EdgeInsets(top: 11, leading: 18, bottom: 11, trailing: 16)).contentShape(Rectangle()).onTapGesture { menu(s, r) }
  }

  private func menu(_ s: BookSource, _ r: SourceCheck.Result?) {
    Sheet.show {
      VStack(spacing: 0) {
        ListRow(title: s.name, subtitle: r.map { $0.state == .ok ? "正常" : tr($0.stage) + "：" + tr($0.message) } ?? s.url, lines: 6)
        Line()
        if !m.running { ListRow(icon: "refresh", title: "重新檢測") { Nav.close { m.start([s.url]) } } }
        if !s.loginUrl.isEmpty || !s.loginUi.isEmpty { ListRow(icon: "login", title: "登入") { Nav.close { openLogin(s) } } }
        if r?.state == .verify, s.url.hasPrefix("http") {
          ListRow(icon: "verified_user_outlined", title: "開網頁驗證") { Nav.close { Overlay.present(BrowserView(request: BrowserRequest(url: s.url, title: s.name, html: nil, done: nil))) } }
        }
        ListRow(icon: "edit_outlined", title: "編輯與除錯") { Nav.close { Nav.push(swipeBack: false) { SourceEditor(s) } } }
        ListRow(icon: s.enabled ? "visibility_off_outlined" : "visibility_outlined", title: s.enabled ? "停用" : "啟用") { Nav.close { app.editSources([s.url]) { $0.enabled = !s.enabled } } }
        DangerRow(icon: "delete_outline", title: "刪除") { Nav.close { app.deleteSources([s.url]) } }
      }.padding(.bottom, 8)
    }
  }
}
