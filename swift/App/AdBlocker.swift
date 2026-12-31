import Combine
import Network
import SwiftUI
import WebKit

/// 瀏覽器去廣告：規則轉換後交給系統執行。只用在閱讀瀏覽器，登入、真人驗證和書源用的網頁不套用
@MainActor
final class AdBlocker: ObservableObject {
  static let shared = AdBlocker()
  /// 規則有變就加一，開著的網頁跟著換
  @Published private(set) var version = 0
  @Published private(set) var busy: Set<String> = []
  @Published private(set) var errors: [String: String] = [:]
  private var ready: [String: WKContentRuleList] = [:]
  private var line: Task<Void, Never>?
  private var checked = false

  static var on: Bool { Prefs.shared.bool("adBlock") }
  var rules: [WKContentRuleList] { AdList.all.filter(\.on).compactMap { ready[$0.id] } }

  func apply(_ c: WKUserContentController, _ url: String) {
    c.removeAllContentRuleLists()
    if Self.on, !WebData.allowsAds(url) { for r in rules { c.add(r) } }
  }

  /// 打開瀏覽器時準備；轉換過的直接用，不會重做
  func prepare() {
    if !Self.on { return }
    run { me in
      for l in AdList.all where l.on && me.ready[l.id] == nil { await me.load(l) }
      await me.autoUpdate()
    }
  }
  func changed() {
    version += 1
    prepare()
  }
  func update(_ ids: [String]) {
    run { me in for l in AdList.all where ids.contains(l.id) { await me.fetch(l) } }
  }
  func remove(_ id: String) {
    ready[id] = nil
    errors[id] = nil
    AdList.remove(id)
    version += 1
    Task { await Self.clean(id, keep: nil) }
  }

  /// 一份一份做，免得同時轉換吃太多記憶體
  private func run(_ f: @escaping @MainActor (AdBlocker) async -> Void) {
    let old = line
    line = Task {
      await old?.value
      await f(self)
    }
  }

  private func load(_ l: AdList) async {
    busy.insert(l.id)
    defer { busy.remove(l.id) }
    guard let store = WKContentRuleListStore.default() else { return }
    let t = await Task.detached(priority: .utility) { l.text.map { ($0, $0.md5) } }.value
    guard let (text, hash) = t else { return await fetch(l) }
    // 系統大版本不同，能用的語法也不同，要重新轉換
    let name = "yd-\(l.id)-\(hash.prefix(12))-\(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)"
    do {
      if let r = try? await store.contentRuleList(forIdentifier: name) { ready[l.id] = r } else {
        let t0 = Date(), c = await Task.detached(priority: .utility) { AdRules.convert(text) }.value, t1 = Date()
        var got = try? await store.compileContentRuleList(forIdentifier: name, encodedContentRuleList: c.json)
        if got == nil {
          Log.add("去廣告「\(l.name)」有系統不接受的規則，正在挑掉")
          let fixed = await AdRules.salvage(c.json) { j in (try? await store.compileContentRuleList(forIdentifier: "yd-test", encodedContentRuleList: j)) != nil }
          try? await store.removeContentRuleList(forIdentifier: "yd-test")
          if let fixed { got = try await store.compileContentRuleList(forIdentifier: name, encodedContentRuleList: fixed) }
        }
        guard let r = got else { throw AppError("系統沒有接受這份規則") }
        ready[l.id] = r
        AdList.change(l.id) { $0.count = c.count }
        Log.add(String(format: "去廣告「%@」：%d 條，轉換 %.1f 秒、載入 %.1f 秒%@", l.name, c.count, t1.timeIntervalSince(t0), Date().timeIntervalSince(t1), c.dropped > 0 ? "，超過上限略過 \(c.dropped) 條" : ""))
        await Self.clean(l.id, keep: name)
      }
      errors[l.id] = nil
      version += 1
    } catch {
      errors[l.id] = "無法載入"
      Log.add("去廣告「\(l.name)」載入失敗：\(error.localizedDescription)")
    }
  }
  private static func clean(_ id: String, keep: String?) async {
    guard let store = WKContentRuleListStore.default() else { return }
    for n in await store.availableIdentifiers() ?? [] where n.hasPrefix("yd-\(id)-") && n != keep { try? await store.removeContentRuleList(forIdentifier: n) }
  }

  /// 抓新的；失敗就繼續用原本的
  private func fetch(_ l: AdList) async {
    busy.insert(l.id)
    defer { busy.remove(l.id) }
    var last = "更新失敗"
    for u in l.urls {
      do {
        let t = try await Task.detached(priority: .utility) { () throws -> String in
          let (d, c, _, _) = try await HTTP.data(URLText.encodeFull(u), headers: ["User-Agent": HTTP.userAgent])
          if c >= 400 { throw AppError("HTTP \(c)") }
          let t = String(decoding: d, as: UTF8.self)
          try AdRules.check(t, l.id)
          try t.write(to: AdList.file(l.id), atomically: true, encoding: .utf8)
          return AdList.title(t) ?? ""
        }.value
        AdList.change(l.id) {
          $0.time = Int(Date().timeIntervalSince1970 * 1000)
          if $0.custom, !t.isEmpty { $0.name = t }
        }
        return await load(l)
      } catch { last = error.localizedDescription }
    }
    errors[l.id] = last
    Log.add("去廣告「\(l.name)」更新失敗：\(last)")
  }

  /// 三天更新一次；每次開 App 只檢查一次
  private func autoUpdate() async {
    let mode = Prefs.shared.string("adUpdate")
    if checked || mode == "off" { return }
    checked = true
    if mode == "wifi", await Self.metered() { return }
    let old = Int(Date().timeIntervalSince1970 * 1000) - 3 * 86_400_000
    for l in AdList.all where l.on && l.time < old { await fetch(l) }
  }
  private static func metered() async -> Bool {
    let m = NWPathMonitor(), once = Locked(false)
    return await withCheckedContinuation { c in
      m.pathUpdateHandler = { p in
        if once.with({ x in let y = x; x = true; return y }) { return }
        m.cancel()
        c.resume(returning: p.isExpensive || p.isConstrained || p.status != .satisfied)
      }
      m.start(queue: .global(qos: .utility))
    }
  }
}

// MARK: - 我的 → 瀏覽器

struct BrowserSettings: View {
  @EnvironmentObject var app: AppState
  @ObservedObject private var ads = AdBlocker.shared

  var body: some View {
    let on = AdBlocker.on, lists = AdList.all.filter(\.on), blocks = WebData.blockedHosts, allow = WebData.noAds
    Page("瀏覽器") {
      ListPage {
        SectionTitle("去廣告")
        GroupCard {
          SwitchRow(title: "去廣告", on: Binding(get: { on }, set: { v in
            Prefs.shared.set("adBlock", v)
            ads.changed()
          }))
          if on {
            ListRow(title: "規則清單", trailing: { value(ads.busy.isEmpty ? "\(lists.reduce(0) { $0 + $1.count }) 條" : "處理中…") }) { Nav.push { AdListsView() } }
            ListRow(title: "自動更新", trailing: { value(["off": "關閉", "wifi": "僅 Wi-Fi"][Prefs.shared.string("adUpdate")] ?? "都可以") }) {
              choose([("wifi", "僅 Wi-Fi"), ("all", "Wi-Fi 與行動網路"), ("off", "關閉")], "adUpdate")
            }
            ListRow(title: "不擋的網站", trailing: { value("\(allow.count)") }) { Nav.push { AdSitesView(manual: false) } }
          }
          ListRow(title: "手動遮蔽", trailing: { value("\(blocks.count) 個網站") }) { Nav.push { AdSitesView(manual: true) } }
        }
        SectionTitle("瀏覽")
        GroupCard {
          ListRow(title: "搜尋引擎", trailing: { value(WebData.engine.name) }) { choose(WebData.engines.map { ($0.key, $0.name) }, "searchEngine", WebData.engine.key) }
          ListRow(title: "預設縮放", trailing: { value("\(Prefs.shared.int("browserZoom"))%") }) {
            let l = [75, 90, 100, 110, 125, 150, 175, 200], z = Prefs.shared.int("browserZoom")
            Sheet.pick(l.map { ($0 == z ? "radio_button_checked" : "radio_button_unchecked", "\($0)%") }) { Prefs.shared.set("browserZoom", l[$0]) }
          }
          ListRow(title: "網頁版本", trailing: { value(browserDesktop ? "電腦版" : "手機版") }) {
            Sheet.pick([(browserDesktop ? "radio_button_unchecked" : "radio_button_checked", "手機版"), (browserDesktop ? "radio_button_checked" : "radio_button_unchecked", "電腦版")]) { Prefs.shared.set("browserDesktop", $0 == 1) }
          }
        }
        SectionTitle("隱私")
        GroupCard {
          ListRow(title: "清除瀏覽紀錄") {
            Dialog.confirm("清除所有瀏覽紀錄？", ok: "清除") {
              WebData.set(.history, [])
              app.show("已清除瀏覽紀錄")
            }
          }
        }
      }
    }
    .onAppear { ads.prepare() }
  }
  private func value(_ s: String) -> some View { Value(s: s) }
  private struct Value: View {
    @Environment(\.cs) private var cs
    let s: String
    var body: some View { Text(tr(s)).fs(13).fg(cs.soft).lineLimit(1) }
  }
  private func choose(_ l: [(String, String)], _ k: String, _ now: String? = nil) {
    let cur = now ?? Prefs.shared.string(k)
    Sheet.pick(l.map { ($0.0 == cur ? "radio_button_checked" : "radio_button_unchecked", $0.1) }) { Prefs.shared.set(k, l[$0].0) }
  }
}

private struct AdListsView: View {
  @EnvironmentObject var app: AppState
  @ObservedObject private var ads = AdBlocker.shared
  var body: some View {
    Page("規則清單", actions: { IconButton("refresh", "全部更新") { ads.update(AdList.all.filter(\.on).map(\.id)) }.disabled(!ads.busy.isEmpty) }) {
      ListPage {
        GroupCard {
          ForEach(AdList.all) { l in
            SwitchRow(title: l.name, subtitle: note(l), on: Binding(get: { l.on }, set: { v in
              AdList.change(l.id) { $0.on = v }
              ads.changed()
            }))
            .contextMenu {
              Button(tr("更新")) { ads.update([l.id]) }
              if l.custom { Button(tr("刪除"), role: .destructive) { ads.remove(l.id) } }
            }
          }
          ListRow(icon: "add", title: "加入規則網址") {
            Dialog.prompt("加入規則網址", hint: "https://", ok: "加入") { u in
              do { ads.update([try AdList.add(u).id]) } catch { app.show(error.localizedDescription) }
            }
          }
        }.padding(.top, 8)
      }
    }
  }
  private func note(_ l: AdList) -> String? {
    if ads.busy.contains(l.id) { return "處理中…" }
    if let e = ads.errors[l.id] { return e }
    var s = l.count > 0 ? ["\(l.count) 條"] : []
    if l.time > 0 { s.append(Date(timeIntervalSince1970: Double(l.time) / 1000).formatted(.dateTime.month(.defaultDigits).day().hour().minute()) + " 更新") } else if l.id == "auto" { s.append("內建") }
    return s.isEmpty ? nil : s.joined(separator: "・")
  }
}

/// 不擋的網站、手動遮蔽過的網站
private struct AdSitesView: View {
  @EnvironmentObject var app: AppState
  @Environment(\.cs) private var cs
  let manual: Bool
  var body: some View {
    let l: [(String, Int)] = manual ? WebData.blockedHosts.map { ($0.host, $0.count) } : WebData.noAds.map { ($0, 0) }
    Page(manual ? "手動遮蔽" : "不擋的網站") {
      if l.isEmpty { EmptyHint(icon: "block", title: "目前沒有") } else {
        ListPage {
          GroupCard {
            ForEach(l, id: \.0) { h, n in
              ListRow(title: h, subtitle: n > 0 ? "\(n) 個區塊" : nil, trailing: {
                IconButton("close", "移除", size: 18, color: cs.soft) { if manual { WebData.setBlocks("https://" + h, []) } else { WebData.removeNoAds(h) } }
              })
            }
          }.padding(.top, 8)
        }
      }
    }
  }
}
