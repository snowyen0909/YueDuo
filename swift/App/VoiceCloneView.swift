import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

/// 「複刻一個聲音」：錄 8–10 秒或匯入一段錄音，只留在這台裝置
struct VoiceCloneView: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  @StateObject private var rec = CloneRecorder()
  @ObservedObject private var m = OfflineVoices.shared
  let done: (LocalClone) -> Void
  @MainActor static func show(_ f: @escaping (LocalClone) -> Void) { Sheet.show(0.92) { VoiceCloneView(done: f) } }

  private static let lines = ["今天早上下了一場小雨，我們沿著河邊慢慢走回家，一路上聊了許多往事。", "微風輕輕吹過窗前，桌上的茶還冒著熱氣，翻開書頁就像踏進另一個世界。", "夜色漸深，遠處的燈火一點一點亮起，安靜的街道只剩下輕輕的腳步聲。"]
  @State private var agreed = false
  @State private var line = 0
  @State private var text = lines[0]
  @State private var name = "我的聲音 \(LocalClone.all.count + 1)"
  @State private var wav: URL?
  @State private var ms = 0
  @State private var gender = VoiceGender.unknown
  @State private var age = VoiceAge.unknown
  @State private var importing = false
  @State private var player: AVAudioPlayer?

  private var enabled: Bool { agreed && !importing }

  var body: some View {
    ScrollView {
      VStack(spacing: 0) {
        HStack {
          Text(tr("複刻一個聲音")).fs(20, .bold)
          Spacer()
          Button(tr("取消")) { Nav.close() }.buttonStyle(FilledStyle(kind: .text))
        }
        Button { agreed.toggle() } label: {
          HStack(alignment: .top, spacing: 10) {
            Icon(agreed ? "check_box_rounded" : "check_box_outline_blank_rounded", 22).fg(agreed ? cs.accent : cs.soft)
            VStack(alignment: .leading, spacing: 2) {
              Text(tr("這是我的聲音，或者我已取得本人同意")).fs(14.5, .semibold)
              Text(tr("先勾上這一項才能開始錄音或匯入音訊")).fs(12.5).fg(cs.soft)
            }
            Spacer(minLength: 0)
          }.modifier(CloneBox())
        }.buttonStyle(.plain).padding(.top, 10)
        VStack(alignment: .leading, spacing: 10) {
          HStack {
            Text(tr("請用平常自然的語氣唸這一句")).fg(cs.soft)
            Spacer()
            Button(tr("約 8 秒 · 換一句")) {
              line = (line + 1) % Self.lines.count
              text = Self.lines[line]
            }.buttonStyle(.plain).fg(cs.accent)
          }.fs(12.5)
          TextField(tr("輸入與錄音相符的文字"), text: $text, axis: .vertical).lineLimit(2...4).fs(16.5, .medium).lineSpacing(8)
        }.modifier(CloneBox()).padding(.top, 14)
        mic.padding(.top, 28)
        if wav != nil { result.padding(.top, 18) }
        Line().padding(.top, 22)
        HStack {
          Text(tr("不連網，錄音只留在這台裝置")).fs(12.5).fg(cs.soft)
          Spacer()
          Button { add() } label: {
            HStack(spacing: 2) {
              Text(tr(importing ? "轉檔中…" : "匯入一段錄音")).fs(13, .semibold)
              Icon("north_east", 14)
            }.fg(enabled ? cs.accent : cs.soft).padding(.vertical, 8)
          }.buttonStyle(.plain)
        }.padding(.top, 8)
      }.padding(EdgeInsets(top: 0, leading: 20, bottom: 24, trailing: 20))
    }
    .background(cs.bg.color)
    .onDisappear {
      rec.stop()
      player?.stop()
    }
  }

  private var mic: some View {
    VStack(spacing: 0) {
      Button { record() } label: {
        Icon(rec.on ? "stop_rounded" : "mic_none_rounded", 36).fg(rec.on ? cs.error : enabled ? cs.accent : cs.soft.alpha(0.4)).frame(width: 82, height: 82)
          .background((rec.on ? cs.error.alpha(0.15) : cs.card).color, in: Circle()).overlay { Circle().stroke((rec.on ? cs.error : enabled ? cs.accent.alpha(0.45) : cs.line).color, lineWidth: rec.on ? 2.5 : 1.5) }
      }.buttonStyle(.plain).accessibilityLabel(tr(rec.on ? "停止錄音" : "開始錄音"))
      HStack(spacing: 6) {
        ForEach(rec.bars.indices, id: \.self) { i in Capsule().fill((rec.on ? cs.accent.alpha(0.35 + rec.level * 0.65) : cs.line).color).frame(width: 5, height: rec.on ? 6 + rec.bars[i] * 18 : 5) }
      }.frame(height: 26).padding(.top, 14)
      Text(tr(rec.on ? String(format: "錄音中 %.1f 秒，唸完停頓一秒自動結束", rec.elapsed) : wav != nil ? String(format: "已取得聲音樣本（%.1f 秒），點上方麥克風可重錄", Double(ms) / 1000) : "點一下開始錄，唸完停頓一秒自動結束")).fs(13.5).fg(cs.soft).padding(.top, 10)
    }
  }

  private var result: some View {
    let p = m.progress[OfflineVoices.clonerId]
    return VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .bottom, spacing: 10) {
        Labeled("聲音名稱") { TextField("", text: $name) }
        Button { listen() } label: { IconLabel("play_arrow", "試聽錄音") }.buttonStyle(FilledStyle(kind: .neutral))
      }
      Wrap {
        ForEach([VoiceGender.unknown, .female, .male], id: \.self) { g in Chip(text: g == .unknown ? "性別不限" : g.label, on: gender == g) { gender = g } }
        ForEach([VoiceAge.young, .adult, .elder], id: \.self) { a in Chip(text: a.label, on: age == a) { age = age == a ? .unknown : a } }
      }
      if OfflineVoice.cloner != nil {
        Button(tr("完成並使用這個聲音")) { save() }.buttonStyle(FilledStyle(wide: true))
      } else if let p {
        ThinProgress(value: p)
        Text("\(tr(m.stage)) \(Int(p * 100))%").fs(12).fg(cs.soft)
      } else {
        HStack(spacing: 8) {
          Button { CloneEngine.get() } label: { IconLabel("download_outlined", "下載離線引擎（155 MB）") }.buttonStyle(FilledStyle(kind: .neutral, wide: true))
          Button(tr("先儲存樣本")) { save() }.buttonStyle(FilledStyle())
        }
      }
    }.modifier(CloneBox())
  }

  private func ask() -> Bool {
    if !agreed { app.show("請先勾選本人同意聲明") }
    return agreed
  }
  private func got(_ u: URL, _ n: Int) {
    wav = u
    ms = n
  }
  private func record() {
    if !ask() { return }
    let end: (URL, Int) -> Void = { u, n in
      got(u, n)
      if n < 1500 { app.show("錄音太短，建議唸完約 6–10 秒效果較佳") }
    }
    if rec.on { return rec.stop(end) }
    ReadAloud.shared.stop()
    AudioHub.shared.model?.pause()
    player?.stop()
    wav = nil
    Task { do { try await rec.start(end) } catch { app.show("無法錄音：\(error.localizedDescription)") } }
  }
  private func add() {
    if !ask() || rec.on || importing { return }
    Files.pick([.audio]) { l in
      guard let u = l.first else { return }
      importing = true
      Task {
        defer { importing = false }
        do {
          let (w, n) = try await CloneRecorder.convert(u)
          got(w, n)
          app.show("已匯入錄音，請確認上方對應台詞與這段錄音一致")
        } catch { app.show("匯入失敗：\(error.localizedDescription)") }
      }
    }
  }
  private func listen() {
    guard let wav else { return }
    if player?.isPlaying == true { return player!.stop() }
    try? AVAudioSession.sharedInstance().setCategory(.playback)
    player = try? AVAudioPlayer(contentsOf: wav)
    player?.play()
  }
  private func save() {
    guard let wav else { return }
    if text.trimmed.isEmpty { return app.show("請填寫錄音中唸的文字") }
    do {
      let c = try m.addClone(name, wav, text, ms: ms, gender, age)
      Nav.close { done(c) }
    } catch { app.show("儲存失敗：\(error.localizedDescription)") }
  }
}

private struct CloneBox: ViewModifier {
  @Environment(\.cs) private var cs
  func body(content: Content) -> some View { content.padding(14).frame(maxWidth: .infinity, alignment: .leading).background(cs.card.color, in: RoundedRectangle(cornerRadius: 16)) }
}

@MainActor
enum CloneEngine {
  static func get() {
    Task {
      do {
        try await OfflineVoices.shared.downloadCloner()
        Overlay.toast("離線聲音複刻引擎已就緒")
      } catch is CancellationError {} catch { Overlay.toast("下載失敗：\(error.localizedDescription)") }
    }
  }
}

/// 本機複刻的管理面板
struct ClonesSheet: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  @ObservedObject private var m = OfflineVoices.shared
  @MainActor static func show() { Sheet.show(0.72) { ClonesSheet() } }
  var body: some View {
    let ready = OfflineVoice.cloner != nil, p = m.progress[OfflineVoices.clonerId]
    ScrollView {
      VStack(spacing: 0) {
        Text(tr("本機聲音複刻")).fs(19, .bold).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.bottom, 10)
        GroupCard {
          NewClone { VoicePreview.use($0.voice) }
          HStack(spacing: 16) {
            Icon("memory_outlined")
            VStack(alignment: .leading, spacing: 4) {
              Text(tr("離線複刻引擎（ZipVoice 中英）")).fs(16)
              if let p { ThinProgress(value: p) } else { Text(tr(ready ? "已就緒（離線可用）" : "一鍵下載・約 \(OfflineVoices.clonerMB) MB")).fs(12.5).fg(cs.soft) }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if ready { Icon("check_circle").fg(cs.accent) } else if let p { Text("\(Int(p * 100))%").fs(12.5) } else { Button(tr("下載")) { CloneEngine.get() }.buttonStyle(FilledStyle(kind: .neutral, height: 36)) }
          }.padding(.horizontal, 16).frame(minHeight: 64)
        }
        if !m.clones.isEmpty {
          SectionTitle("我的複刻聲音")
          GroupCard {
            ForEach(m.clones) { c in
              HStack(spacing: 0) {
                VoiceRow(id: c.voice, title: c.name, subtitle: String(format: "%.1f 秒樣本 · 僅留在本裝置", Double(c.ms) / 1000))
                IconButton("delete_outline", "刪除", size: 20) { m.remove(c) }.padding(.trailing, 8)
              }
            }
          }
        }
      }.padding(.bottom, 28)
    }
  }
}
/// 「複刻一個聲音」那一列
struct NewClone: View {
  @Environment(\.cs) private var cs
  let done: (LocalClone) -> Void
  var body: some View {
    Button { Nav.close { VoiceCloneView.show(done) } } label: {
      HStack(spacing: 14) {
        Icon("add").fg(cs.accent).frame(width: 38, height: 38).background(cs.tint.color, in: Circle())
        VStack(alignment: .leading, spacing: 3) {
          Text(tr("複刻一個聲音")).fs(15, .bold).fg(cs.accent)
          Text(tr("錄 10 秒自己的聲音・不連網、不花錢")).fs(12.5).fg(cs.soft)
        }.frame(maxWidth: .infinity, alignment: .leading)
      }.padding(.horizontal, 18).frame(minHeight: 60).contentShape(Rectangle())
    }.buttonStyle(Press())
  }
}
