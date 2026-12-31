import AuthenticationServices
import Network
import SwiftUI

/// 開系統瀏覽器登入；登入完瀏覽器會連回手機自己的 127.0.0.1，這裡接住
@MainActor
final class ChatGPTLogin: NSObject, ASWebAuthenticationPresentationContextProviding {
  private static var current: ChatGPTLogin?
  private var web: ASWebAuthenticationSession?, listener: NWListener?, done: CheckedContinuation<String, Error>?
  private var port: UInt16 = 0

  /// [browse] 測試時換掉開瀏覽器這一步
  static func run(browse: ((URL) -> Void)? = nil) async throws {
    current?.end(.failure(CancellationError()))
    let l = ChatGPTLogin()
    current = l
    defer { if current === l { current = nil } }
    try await l.listen()
    let d = ChatGPT.device
    try ChatGPT.save(d)
    let a = ChatGPT.Attempt(port: l.port, device: d)
    let target = try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, Error>) in
      l.done = c
      if let browse { browse(a.url) } else { l.open(a.url) }
    }
    try await ChatGPT.finish(a, target)
    Prefs.shared.set("ttsAiProviderId", ChatGPT.providerId)
  }

  private func open(_ u: URL) {
    let s = ASWebAuthenticationSession(url: u, callbackURLScheme: "yueduo-chatgpt") { [weak self] _, _ in
      // 收到回傳後自己關掉的也會走到這裡，那時 done 已經用掉了
      Task { @MainActor in self?.end(.failure(CancellationError())) }
    }
    s.presentationContextProvider = self
    web = s
    if !s.start() { end(.failure(AppError("打不開登入頁"))) }
  }
  func presentationAnchor(for s: ASWebAuthenticationSession) -> ASPresentationAnchor { Overlay.window ?? ASPresentationAnchor() }

  private func end(_ r: Result<String, Error>) {
    let c = done
    done = nil
    listener?.cancel()
    listener = nil
    web?.cancel()
    web = nil
    c?.resume(with: r)
  }

  private func listen() async throws {
    for p in [1455, 54321, 54329, 58731] as [UInt16] {
      if await start(p) {
        port = p
        return
      }
    }
    throw AppError("登入用的連接埠被占用了，關掉其他 App 再試")
  }
  private func start(_ p: UInt16) async -> Bool {
    let t = NWParameters.tcp
    t.allowLocalEndpointReuse = true
    // 只收這支手機自己的連線
    t.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: p)!)
    guard let l = try? NWListener(using: t) else { return false }
    let first = Locked<CheckedContinuation<Bool, Never>?>(nil)
    let tell: @Sendable (Bool) -> Void = { ok in
      let c = first.with { c -> CheckedContinuation<Bool, Never>? in
        defer { c = nil }
        return c
      }
      c?.resume(returning: ok)
    }
    let ok = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
      first.with { $0 = c }
      l.newConnectionHandler = { [weak self] c in
        c.start(queue: .main)
        Self.read(c, Data()) { s in Task { @MainActor in self?.got(s) } }
      }
      l.stateUpdateHandler = { [weak self] s in
        switch s {
        case .ready: tell(true)
        case .failed, .cancelled:
          tell(false)
          // 切去別的 App 收驗證碼再回來，系統可能把它收掉
          if case .failed = s { Task { @MainActor in self?.again() } }
        default: break
        }
      }
      l.start(queue: .main)
    }
    if ok { listener = l } else { l.cancel() }
    return ok
  }
  private func again() {
    if done == nil || port == 0 { return }
    listener = nil
    Task { _ = await start(port) }
  }
  private func got(_ target: String) {
    if done == nil { return }
    end(.success(target))
  }
  /// 只看第一行的路徑；不是登入回傳的就回 404
  nonisolated private static func read(_ c: NWConnection, _ old: Data, _ f: @escaping @Sendable (String) -> Void) {
    c.receive(minimumIncompleteLength: 1, maximumLength: 16384) { d, _, end, e in
      let all = old + (d ?? Data())
      guard all.range(of: Data("\r\n".utf8)) != nil else {
        if end || e != nil || all.count > 32768 { c.cancel() } else { read(c, all, f) }
        return
      }
      let p = String(decoding: all, as: UTF8.self).components(separatedBy: "\r\n")[0].components(separatedBy: " ")
      let hit = p.count > 1 && p[0] == "GET" && p[1].hasPrefix(ChatGPT.path + "?")
      let html = "<!DOCTYPE html><meta charset=utf-8><meta name=viewport content='width=device-width,initial-scale=1'><body style='font:18px -apple-system;text-align:center;padding-top:30vh'>\(hit ? "登入完成，回到閱多" : "")</body>"
      let r = "HTTP/1.1 \(hit ? "200 OK" : "404 Not Found")\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n" + html
      c.send(content: Data(r.utf8), completion: .contentProcessed { _ in
        c.cancel()
        if hit { f(p[1]) }
      })
    }
  }
}

/// AI 服務裡的 ChatGPT 帳號
struct ChatGPTCard: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  @State private var busy = false
  @State private var models: [ChatGPT.Model] = []
  @State private var tick = 0

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if let a = ChatGPT.account {
        HStack {
          VStack(alignment: .leading, spacing: 2) {
            Text("ChatGPT").fs(15.5, .bold)
            Text(a.email.isEmpty ? tr("已登入") : a.email).fs(12.5).fg(cs.soft).lineLimit(1)
          }
          Spacer()
          Button(tr("登出")) { out() }.buttonStyle(FilledStyle(kind: .text, height: 34))
        }
        Button { pick() } label: {
          HStack {
            Text(tr("模型")).fs(14)
            Spacer()
            if busy { Spinner(size: 16, width: 2) }
            Text(models.first { $0.id == ChatGPT.model }?.name ?? (ChatGPT.model.isEmpty ? tr("自動") : ChatGPT.model)).fs(14).fg(cs.soft)
            Icon("chevron_right", 18).fg(cs.soft)
          }.frame(height: 36).contentShape(Rectangle())
        }.buttonStyle(.plain)
      } else {
        Button { login() } label: {
          HStack(spacing: 8) {
            if busy { Spinner(size: 18, width: 2) }
            Text(tr("使用 ChatGPT 繼續"))
          }
        }.buttonStyle(FilledStyle(wide: true)).disabled(busy)
        Text(tr("用你 ChatGPT 方案內的額度，不用另外填金鑰。用量可以在 ChatGPT 設定裡管理。")).fs(12.5).fg(cs.soft)
      }
    }.padding(14).background(cs.card.color, in: RoundedRectangle(cornerRadius: 16)).id(tick)
  }
  private func login() {
    busy = true
    Task {
      do {
        try await ChatGPTLogin.run()
        models = (try? await ChatGPT.models()) ?? []
        if !models.contains(where: { $0.id == ChatGPT.model }) { Prefs.shared.set("chatgptModel", models.first?.id ?? "") }
        app.show("已登入 ChatGPT")
      } catch is CancellationError {} catch { app.show(error.localizedDescription) }
      busy = false
      tick += 1
    }
  }
  private func out() {
    Dialog.confirm("登出 ChatGPT？", ok: "登出") {
      Task {
        let ok = await ChatGPT.signOut()
        if Prefs.shared.string("ttsAiProviderId") == ChatGPT.providerId { Prefs.shared.set("ttsAiProviderId", "") }
        app.show(ok ? "已登出 ChatGPT" : "這支手機已登出。ChatGPT 那邊沒有回應，可以到 ChatGPT 設定裡中斷連結")
        tick += 1
      }
    }
  }
  private func pick() {
    if busy { return }
    busy = true
    Task {
      do {
        let l = try await ChatGPT.models()
        models = l
        Sheet.pick(l.map { ($0.id == ChatGPT.model ? "radio_button_checked" : "radio_button_unchecked", $0.name) }) { Prefs.shared.set("chatgptModel", l[$0].id) }
      } catch { app.show(error.localizedDescription) }
      busy = false
      tick += 1
    }
  }
}

/// 我的 → 多閱
struct CompanionSettings: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  @State private var notes = 0
  var body: some View {
    Page("多閱") {
      ListPage {
        Duoyue(full: true).frame(height: 190).frame(maxWidth: .infinity).padding(.vertical, 10)
        GroupCard {
          PrefSwitch("chrome_reader_mode_outlined", "顯示在閱讀選單", key: "readerCompanion")
          ListRow(icon: "hub_outlined", title: "AI 服務", subtitle: AICast.config?.label ?? "未設定", trailing: { Icon("chevron_right") }) { AIServiceSheet.show() }
          ListRow(icon: "delete_outline", title: "清除前情提要", trailing: { Text(notes == 0 ? "" : "\(notes)").fs(14).fg(cs.soft) }) {
            Dialog.confirm("清除所有書的前情提要？", "下次回顧要重新整理，會再用到 AI。", ok: "清除") {
              Companion.clearAll()
              count()
              app.show("已清除")
            }
          }
        }
      }
    }.onAppear { count() }
  }
  private func count() { notes = Companion.count }
}
