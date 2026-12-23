import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 可以選的一個聲音：圓點、名稱、試聽
struct VoiceRow: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  let id: String, title: String
  var subtitle: String?
  var tag: String?
  var avatar: String?
  var enabled = true
  var before: () -> Void = {}
  var pick: ((String) -> Void)?
  var body: some View {
    let on = Voice.current == id
    HStack(spacing: 14) {
      if let avatar {
        Text(String(avatar.prefix(1))).fs(15, .bold).fg(on ? cs.accent : cs.soft).frame(width: 38, height: 38).background((on ? cs.tint : cs.deep).color, in: Circle())
      } else {
        Circle().stroke((on ? cs.accent : cs.soft).color, lineWidth: 2).frame(width: 20, height: 20).overlay { if on { Circle().fill(cs.accent.color).frame(width: 10, height: 10) } }
      }
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 6) {
          Text(tr(title)).fs(15, .semibold).lineLimit(1)
          if let tag { Tag(tag) }
        }
        if let subtitle, !subtitle.isEmpty { Text(tr(subtitle)).fs(12).fg(cs.soft).lineLimit(1) }
      }.frame(maxWidth: .infinity, alignment: .leading)
      IconButton("play_arrow_rounded", "試聽", size: 22, color: cs.soft) {
        before()
        VoicePreview.play(id)
      }
      if on, avatar != nil { Icon("check").fg(cs.accent) }
    }.padding(.leading, 18).padding(.trailing, 10).frame(minHeight: 60).contentShape(Rectangle()).opacity(enabled ? 1 : 0.4).disabled(!enabled)
      .onTapGesture {
        if !enabled { return }
        before()
        if let pick { pick(id) } else { VoicePreview.use(id) }
      }.accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
  }
}

// MARK: - 聲音選擇面板

struct VoicePicker: View {
  @EnvironmentObject private var app: AppState
  @ObservedObject private var m = OfflineVoices.shared
  @Environment(\.cs) private var cs
  @MainActor static func show() { Sheet.show(0.86) { VoicePicker() } }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text(tr("聲音")).fs(20, .bold)
        Spacer()
        Button { Nav.close() } label: { Icon("close", 18).fg(cs.soft).frame(width: 32, height: 32).background(cs.deep.color, in: Circle()) }.buttonStyle(.plain).accessibilityLabel(tr("關閉"))
      }.padding(EdgeInsets(top: 0, leading: 20, bottom: 6, trailing: 16))
      ScrollView {
        VStack(spacing: 0) {
          SectionTitle("本機離線")
          GroupCard {
            if let k = OfflineVoice.kokoro { ForEach(KokoroVoice.all.filter { $0.id < k.speakers }) { v in VoiceRow(id: "\(k.id)#\(v.id)", title: v.name, subtitle: v.note, avatar: v.name, pick: pick) } } else { KokoroGet() }
            ForEach(m.voices.filter { $0.kind != "zipvoice" && $0.id != OfflineVoice.kokoro?.id }) { v in VoiceRow(id: v.id, title: v.name, subtitle: "\(v.label)・\(v.speakers) 種聲音", avatar: v.name, pick: pick) }
          }
          SectionTitle("我的")
          GroupCard {
            NewClone { VoicePreview.use($0.voice) }
            ForEach(m.clones) { c in
              VoiceRow(id: c.voice, title: c.name, subtitle: OfflineVoice.cloner == nil ? "需先下載離線複刻引擎（155 MB）" : String(format: "%.1f 秒樣本 · 不連網", Double(c.ms) / 1000), tag: "本機複刻", avatar: c.name, pick: pick)
                .onLongPressGesture { Dialog.confirm("刪除複刻聲音「\(c.name)」？", ok: "刪除") { m.remove(c) } }
            }
          }
          SectionTitle("雲端")
          GroupCard {
            ForEach(EdgeTTS.builtin, id: \.id) { v in VoiceRow(id: "edge:\(v.id)", title: EdgeTTS.styleLabel(v), subtitle: "雲端 · 免金鑰", tag: "微軟 Edge", avatar: v.name, pick: pick) }
          }
          if AzureTTS.configured {
            SectionTitle("微軟 Azure")
            GroupCard { ForEach(AzureTTS.known.prefix(6), id: \.id) { v in VoiceRow(id: "azure:\(v.id)", title: "\(v.name)（\(v.localeLabel)）", avatar: v.name, pick: pick) } }
          }
          if CloudTTS.configured(.openai), !CloudTTS.cloned.isEmpty {
            SectionTitle("雲端克隆")
            GroupCard { ForEach(CloudTTS.cloned) { v in VoiceRow(id: "openai:\(v.id)", title: v.name, avatar: v.name, pick: pick) } }
          }
          SectionTitle("更多聲音來源")
          GroupCard { VoiceSources() }
        }.padding(.bottom, 32)
      }.background(cs.bg.color)
    }
  }
  private func pick(_ id: String) {
    VoicePreview.use(id)
    Nav.close()
  }
}
/// Kokoro 還沒裝時的那一列
struct KokoroGet: View {
  @Environment(\.cs) private var cs
  @ObservedObject private var m = OfflineVoices.shared
  var body: some View {
    let p = m.progress[RecommendedVoice.kokoro.id]
    HStack(spacing: 14) {
      Icon("graphic_eq", 20).frame(width: 36, height: 36).background(cs.deep.color, in: RoundedRectangle(cornerRadius: 10))
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 6) {
          Text(tr("離線自然語音（Kokoro）")).fs(16, .semibold).lineLimit(1)
          Tag("本機離線")
        }
        if let p { ThinProgress(value: p) } else { Text(tr("一鍵下載（147 MB）・斷網暢聽")).fs(12).fg(cs.soft) }
      }.frame(maxWidth: .infinity, alignment: .leading)
      if let p { Text(p >= 0.99 ? tr("安裝中") : "\(Int(p * 100))%").fs(12.5) } else { Button(tr("下載")) { VoiceGet.run(.kokoro) }.buttonStyle(FilledStyle(kind: .neutral, height: 36)) }
    }.padding(.horizontal, 16).frame(minHeight: 62)
  }
}
@MainActor
enum VoiceGet {
  static func run(_ r: RecommendedVoice) {
    Task {
      do {
        let v = try await OfflineVoices.shared.download(r)
        VoicePreview.use(v.kind == "kokoro" ? "\(v.id)#\(KokoroVoice.all[0].id)" : v.id)
        Overlay.toast("已安裝「\(v.name)」")
      } catch is CancellationError {} catch { Overlay.toast("下載失敗：\(error.localizedDescription)") }
    }
  }
}
/// 系統、OpenAI、MiMo、httpTTS 的入口
private struct VoiceSources: View {
  @EnvironmentObject private var app: AppState
  var body: some View {
    let c = Voice.current, arrow = { Icon("chevron_right") }
    ListRow(icon: "phone_iphone_outlined", title: "這台裝置・系統語音", subtitle: c.isEmpty || c.hasPrefix("sys:") ? Voice.name(c) : "免下載，直接調用系統語音", trailing: arrow) { go { SystemVoicesView() } }
    ListRow(icon: "cloud_outlined", title: "OpenAI 相容／雲端克隆", trailing: arrow) { go { CloudVoicesView(service: .openai) } }
    ListRow(icon: "auto_awesome_outlined", title: "小米 MiMo 語音", trailing: arrow) { go { CloudVoicesView(service: .mimo) } }
    ListRow(icon: "settings_voice_outlined", title: "Legado 朗讀引擎（httpTTS）", subtitle: "已匯入 \(HttpTTS.sources.count) 個", trailing: arrow) { go { HttpVoicesView() } }
  }
  private func go<V: View>(@ViewBuilder _ v: @escaping () -> V) { Nav.close { Nav.push(v) } }
}

// MARK: - 朗讀設定頁

struct VoicesView: View {
  @EnvironmentObject private var app: AppState
  @ObservedObject private var m = OfflineVoices.shared
  @Environment(\.cs) private var cs

  var body: some View {
    let p = Prefs.shared, cur = Voice.current, sp = min(max(p.num("ttsRate") / 0.5, 0.8), 3)
    Page("朗讀", actions: { IconButton("receipt_long_outlined", "朗讀紀錄") { Nav.push { LogView() } } }) {
      ListPage(bottom: 40) {
        GroupCard {
          HStack(spacing: 12) {
            box("graphic_eq", cs.accent)
            VStack(alignment: .leading, spacing: 2) {
              Text(tr(Voice.name(cur))).fs(15.5, .bold).lineLimit(1)
              Text(tr(Voice.origin(cur))).fs(12.5).fg(cs.soft).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
            IconButton("play_arrow_rounded", "試聽") { VoicePreview.play(cur) }
            HStack(spacing: 0) {
              Text(tr("換聲音")).fs(13)
              Icon("chevron_right", 18)
            }.fg(cs.soft)
          }.padding(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 12)).contentShape(Rectangle()).onTapGesture { VoicePicker.show() }
        }.padding(.top, 8)
        SectionTitle("聲音來源")
        GroupCard {
          if OfflineVoice.kokoro == nil { KokoroGet() } else { source("graphic_eq", "離線自然語音（Kokoro）", "已安裝・\(KokoroVoice.all.count) 個精選自然音色", tag: "本機離線") { VoicePicker.show() } }
          source("mic_none_rounded", "本機聲音複刻", m.clones.isEmpty ? "錄 10 秒自己的聲音・不連網、不花錢" : "已複刻 \(m.clones.count) 個聲音・\(OfflineVoice.cloner != nil ? "離線可用" : "需下載引擎")", tag: "不連網") { ClonesSheet.show() }
          source("public_rounded", "微軟 Edge 語音（免金鑰）", "選擇 Edge 聲音", tag: "免金鑰") { edge() }
          source("phone_iphone_outlined", "這台裝置・系統語音", "免下載，直接調用系統語音", tag: "本機離線") { Nav.push { SystemVoicesView() } }
          source("add", "新增聲音來源", "Azure、OpenAI、小米 MiMo、Legado、自訂模型") { Nav.push { MoreVoicesView() } }
        }
        SectionTitle("語速")
        GroupCard {
          HStack(spacing: 10) {
            Text(tr("慢")).fs(13).fg(cs.soft)
            YDSlider(value: Binding(get: { sp }, set: { p.set("ttsRate", min(max($0 * 0.5, 0.2), 1.5)) }), range: 0.8...3, step: 0.1) { ReadAloud.shared.applyRate() }
            Text(tr("快")).fs(13).fg(cs.soft)
            Text(String(format: "%.1f×", sp)).fs(14.5, .bold).frame(width: 42, alignment: .trailing)
          }.padding(.horizontal, 16).frame(height: 56)
        }
        SectionTitle("播放與高亮")
        GroupCard {
          SwitchRow(title: "與背景音樂同時播放", subtitle: "開啟後聽歌切歌不會打斷聽書朗讀", on: Binding(get: { p.bool("ttsMixWithOthers") }, set: {
            p.set("ttsMixWithOthers", $0)
            ReadAloud.shared.applyMix()
          }))
          ListRow(icon: "edit_outlined", title: "朗讀高亮", trailing: { HighlightSummary() }) { HighlightSheet.show() }
        }
        SectionTitle("說書與發音")
        GroupCard {
          toggle("多角色朗讀", "依角色與 AI 導演自動分配聲音", "ttsRoleMode")
          toggle("情緒演繹", "依台詞語氣調整風格與語調", "ttsEmotionMode")
          ListRow(title: "讀音替換", trailing: { Icon("chevron_right") }) { Nav.push { PronunciationView() } }
        }
      }
    }.onDisappear { VoicePreview.stop() }
  }
  private func toggle(_ t: String, _ s: String, _ k: String) -> some View {
    SwitchRow(title: t, subtitle: s, on: Binding(get: { Prefs.shared.bool(k) }, set: {
      Prefs.shared.set(k, $0)
      ReadAloud.shared.refresh()
    }))
  }
  private func box(_ i: String, _ c: RGB? = nil) -> some View { Icon(i, 20).fg(c ?? cs.ink).frame(width: 36, height: 36).background(cs.deep.color, in: RoundedRectangle(cornerRadius: 10)) }
  private func source(_ i: String, _ t: String, _ s: String, tag: String? = nil, _ f: @escaping () -> Void) -> some View {
    Button(action: f) {
      HStack(spacing: 14) {
        box(i)
        VStack(alignment: .leading, spacing: 3) {
          HStack(spacing: 6) {
            Text(tr(t)).fs(16, .semibold).lineLimit(1)
            if let tag { Tag(tag) }
          }
          Text(tr(s)).fs(12).fg(cs.soft).lineLimit(1)
        }.frame(maxWidth: .infinity, alignment: .leading)
        Icon("chevron_right").fg(cs.soft)
      }.padding(.horizontal, 16).frame(minHeight: 62).contentShape(Rectangle())
    }.buttonStyle(Press())
  }
  private func edge() { CloudVoiceList.show("edge:", EdgeTTS.builtin) { try await EdgeTTS.voices() } }
}

/// 依地區分組的聲音清單；先放內建的，抓到線上清單再換上
private struct CloudVoiceList: View {
  let prefix: String
  @State var list: [CloudVoiceInfo]
  let load: () async throws -> [CloudVoiceInfo]
  @MainActor static func show(_ p: String, _ l: [CloudVoiceInfo], _ f: @escaping () async throws -> [CloudVoiceInfo]) { Sheet.show(0.8) { CloudVoiceList(prefix: p, list: l, load: f) } }
  var body: some View {
    let groups = list.reduce(into: [String]()) { if !$0.contains($1.localeLabel) { $0.append($1.localeLabel) } }
    ScrollView {
      LazyVStack(spacing: 0) {
        ForEach(groups, id: \.self) { g in
          SectionTitle(g)
          ForEach(list.filter { $0.localeLabel == g }, id: \.id) { v in
            let n = prefix == "azure:" ? v.styles.count : 0
            VoiceRow(id: prefix + v.id, title: "\(v.name)　\(v.gender == .female ? "女聲" : "男聲")", subtitle: n == 0 ? v.id : "\(v.id)・\(n) 種情緒風格")
          }
        }
      }.padding(.bottom, 30)
    }.task { if let l = try? await load(), !l.isEmpty { list = l } }
  }
}

// MARK: - 新增聲音來源

struct MoreVoicesView: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  @ObservedObject private var m = OfflineVoices.shared
  var body: some View {
    let arrow = { Icon("chevron_right") }
    Page("新增聲音來源", actions: { IconButton("file_open_outlined", "匯入 Sherpa-ONNX 模型") { add() } }) {
      ListPage(bottom: 40) {
        if m.importing {
          HStack(spacing: 12) {
            Spinner(size: 20, width: 2.5)
            Text(tr("解壓縮並載入模型中…"))
          }.padding(16)
        }
        SectionTitle("雲端與第三方朗讀")
        GroupCard {
          ListRow(icon: "key_outlined", title: AzureTTS.configured ? "微軟 Azure（\(AzureTTS.region)）" : "微軟 Azure 神經語音", subtitle: AzureTTS.configured ? "已設定金鑰・點此更改或清除" : "需自備 Azure 金鑰（免費層每月 50 萬字）", trailing: arrow) { Sheet.show { AzureSheet() } }
          if AzureTTS.configured {
            ListRow(icon: "record_voice_over_outlined", title: "選擇 Azure 聲音", trailing: arrow) { CloudVoiceList.show("azure:", AzureTTS.known) { try await AzureTTS.voices() } }
          }
          ListRow(icon: "cloud_outlined", title: "OpenAI 相容／雲端聲音克隆", subtitle: "OpenAI、CosyVoice、GPT-SoVITS、SiliconFlow", trailing: arrow) { Nav.push { CloudVoicesView(service: .openai) } }
          ListRow(icon: "auto_awesome_outlined", title: "小米 MiMo 語音", subtitle: "支援自然語言表演指示", trailing: arrow) { Nav.push { CloudVoicesView(service: .mimo) } }
          ListRow(icon: "settings_voice_outlined", title: "Legado 朗讀引擎（httpTTS）", subtitle: "已匯入 \(HttpTTS.sources.count) 個", trailing: arrow) { Nav.push { HttpVoicesView() } }
        }
        SectionTitle("下載更多離線模型")
        GroupCard {
          ForEach(RecommendedVoice.all) { r in
            let p = m.progress[r.id]
            ListRow(title: r.name, subtitle: "\(r.desc)・約 \(r.mb) MB", trailing: {
              if m.voices.contains(where: { $0.id == r.id }) { Icon("check_circle").fg(cs.accent) } else if let p { Spinner(size: 34, width: 2.8, value: p).overlay { Text("\(Int(p * 100))").fs(10.5) } } else {
                Button(tr("下載")) { VoiceGet.run(r) }.buttonStyle(FilledStyle(kind: .neutral, height: 36))
              }
            })
          }
        }
        let l = m.voices.filter { $0.kind != "zipvoice" }
        if !l.isEmpty {
          SectionTitle("已安裝的離線模型")
          GroupCard { ForEach(l) { installed($0) } }
        }
      }
    }
  }
  private func add() {
    Files.pick([.zip, .archive, .data]) { l in
      guard let u = l.first else { return }
      Task {
        do {
          let v = try await m.importFile(u)
          VoicePreview.use(v.id)
          app.show("已匯入「\(v.name)」（\(v.speakers) 種聲音）")
        } catch { app.show("匯入失敗：\(error.localizedDescription)") }
      }
    }
  }
  @ViewBuilder private func installed(_ v: OfflineVoice) -> some View {
    let now = OfflineVoice.parse(Voice.current), on = now?.voice.id == v.id, sid = on ? now!.sid : 0
    HStack(spacing: 0) {
      VoiceRow(id: on ? Voice.current : v.id, title: v.name, subtitle: "\(v.label)・\(v.speakers) 種聲音" + (v.rate > 0 ? "・\(v.rate / 1000) kHz" : ""))
      Menu {
        Button(tr("重新命名")) { Dialog.prompt("重新命名", v.name) { m.rename(v, $0) } }
        Button(tr("刪除"), role: .destructive) { m.remove(v) }
      } label: { Icon("more_vert", 20).fg(cs.soft).frame(width: 40, height: 44) }
    }
    if on, v.speakers > 1 {
      HStack(spacing: 0) {
        Text(tr("聲音編號"))
        IconButton("remove_circle_outline", "上一個聲音") { VoicePreview.use("\(v.id)#\(sid - 1)") }.disabled(sid <= 0)
        Text("\(sid)").fs(15, .bold).frame(width: 40)
        IconButton("add_circle_outline", "下一個聲音") { VoicePreview.use("\(v.id)#\(sid + 1)") }.disabled(sid >= v.speakers - 1)
        Spacer()
      }.padding(.horizontal, 20).padding(.bottom, 8)
    }
  }
}

private struct AzureSheet: View {
  @Environment(\.cs) private var cs
  @State private var key = AzureTTS.key
  @State private var region = AzureTTS.region.isEmpty ? "eastasia" : AzureTTS.region
  @State private var error: String?
  @State private var busy = false
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(tr("Azure 語音服務")).fs(18, .bold)
      Text(tr("1. 到 portal.azure.com 註冊（可用免費帳戶）\n2. 建立資源，搜尋「語音服務」（Speech），定價層選「Free F0」\n3. 建好後到「金鑰與端點」，複製「金鑰 1」和「位置／區域」")).fs(13).lineSpacing(4).fg(cs.soft)
      Labeled("金鑰") { SecureField("", text: $key) }
      Labeled("區域（例如 eastasia、japaneast）") { TextField("", text: $region).textInputAutocapitalization(.never).autocorrectionDisabled() }
      if let error { Text(error).fs(13).fg(cs.error) }
      HStack {
        if AzureTTS.configured {
          Button(tr("清除")) {
            Prefs.shared.set("azureKey", "")
            if Voice.current.hasPrefix("azure:") { VoicePreview.use("") }
            Nav.close()
          }.buttonStyle(FilledStyle(kind: .text))
        }
        Spacer()
        Button(tr(busy ? "測試中…" : "儲存")) { save() }.buttonStyle(FilledStyle()).disabled(busy || key.trimmed.isEmpty || region.trimmed.isEmpty)
      }
    }.padding(EdgeInsets(top: 0, leading: 20, bottom: 16, trailing: 20)).frame(minHeight: 400, alignment: .top)
  }
  private func save() {
    busy = true
    error = nil
    let k = key.trimmed, r = region.trimmed.lowercased()
    Task {
      do {
        _ = try await AzureTTS.voices(key: k, region: r)
        Prefs.shared.merge(["azureKey": k, "azureRegion": r])
        Nav.close()
      } catch {
        self.error = error.localizedDescription
        busy = false
      }
    }
  }
}

// MARK: - 系統語音

struct SystemVoicesView: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  var body: some View {
    let l = SystemVoices.all
    Page("系統離線語音") {
      ListPage(bottom: 40) {
        SectionTitle("這台裝置的聲音")
        GroupCard {
          VoiceRow(id: "", title: "預設中文聲音")
          ForEach(l, id: \.identifier) { v in
            let q = v.quality.rawValue
            VoiceRow(id: "sys:\(v.identifier)", title: v.name, subtitle: v.language + (q == 3 ? "・高品質" : q == 2 ? "・加強" : ""), before: { Prefs.shared.set("ttsSysVoiceName_\(v.identifier)", v.name) })
          }
        }
        Text(tr("更多聲音可到「設定 › 輔助使用 › 朗讀內容 › 聲音」下載。")).fs(12.5).fg(cs.soft).frame(maxWidth: .infinity, alignment: .leading).padding(EdgeInsets(top: 8, leading: 22, bottom: 0, trailing: 20))
      }
    }
  }
}

// MARK: - httpTTS

struct HttpVoicesView: View {
  @EnvironmentObject private var app: AppState
  @State private var list = HttpTTS.sources
  var body: some View {
    Page("朗讀引擎", actions: {
      More(icon: "add") {
        Button(tr("從剪貼簿匯入")) { take(UIPasteboard.general.string ?? "") }
        Button(tr("從網址匯入")) {
          Dialog.prompt("從網址匯入", hint: "https://…", ok: "匯入") { u in
            Task { do { take(String(decoding: try await HTTP.data(u).0, as: UTF8.self)) } catch { Overlay.toast("匯入失敗：\(error.localizedDescription)") } }
          }
        }
        Button(tr("從檔案匯入")) { Files.pick([.json, .plainText, .data]) { l in if let u = l.first, let t = try? String(contentsOf: u, encoding: .utf8) { take(t) } } }
      }
    }) {
      if list.isEmpty { EmptyHint(icon: "settings_voice_outlined", title: "還沒有朗讀引擎", message: "右上角匯入 Legado 格式的朗讀引擎（httpTTS JSON）") } else {
        ListPage {
          GroupCard {
            ForEach(list) { s in
              HStack(spacing: 0) {
                VoiceRow(id: "http:\(s.id)", title: s.name, subtitle: String(s.url.prefix(60)))
                More {
                  if s.hasLogin { Button(tr("登入／參數設定")) { openLogin(s.source) } }
                  Button(tr("刪除"), role: .destructive) {
                    HttpTTS.remove(s.id)
                    if Voice.current == "http:\(s.id)" { VoicePreview.use("") }
                    list = HttpTTS.sources
                  }
                }
              }
            }
          }.padding(.top, 8)
        }
      }
    }
  }
  private func take(_ t: String) {
    let l = HttpTTS.parse(t)
    if l.isEmpty { return Overlay.toast(tr("沒有認出朗讀引擎（需要 Legado 的 httpTTS JSON）")) }
    HttpTTS.add(l)
    list = HttpTTS.sources
    Overlay.toast(tr("已匯入 \(l.count) 個朗讀引擎"))
  }
}

// MARK: - OpenAI 相容、MiMo

struct CloudVoicesView: View {
  @EnvironmentObject private var app: AppState
  let service: CloudService
  var body: some View {
    let p = Prefs.shared, mimo = service == .mimo, ok = CloudTTS.configured(service), pre = service.rawValue + ":"
    let baseKey = mimo ? "mimoTtsBase" : "openaiTtsBase", keyKey = mimo ? "mimoTtsKey" : "openaiTtsKey", noKey = CloudTTS.key(service).isEmpty
    Page(mimo ? "小米 MiMo 語音" : "OpenAI 相容／聲音克隆") {
      ListPage(bottom: 40) {
        if !mimo {
          SectionTitle("快速範本")
          Wrap(spacing: 8, run: 8) {
            ForEach(CloudTTS.presets) { t in
              Chip(text: t.label) {
                p.merge(["openaiTtsBase": t.base, "openaiTtsModel": t.model])
                app.show("已套用「\(t.label)」範本")
              }
            }
          }.padding(.horizontal, 16).frame(maxWidth: .infinity, alignment: .leading)
        }
        SectionTitle("連線")
        GroupCard {
          ListRow(title: "端點", subtitle: CloudTTS.base(service)) { edit(baseKey, "端點", CloudTTS.defaultBase(service)) }
          ListRow(title: "金鑰", subtitle: noKey ? (mimo ? "未設定" : "未設定（自架伺服器可不填）") : "已設定") { edit(keyKey, "金鑰", "", secure: true) }
          if !mimo { ListRow(title: "模型", subtitle: CloudTTS.model) { edit("openaiTtsModel", "模型", CloudTTS.defaultModel) } }
        }
        if !mimo {
          SectionTitle("自訂／克隆聲音") { Button { CloneSheet.show() } label: { IconLabel("add", "新增") }.buttonStyle(FilledStyle(kind: .text, height: 34)) }
          GroupCard {
            if CloudTTS.cloned.isEmpty { ListRow(title: "尚未新增克隆聲音", subtitle: "可填入 CosyVoice / GPT-SoVITS / IndexTTS 音色名，或附帶 3–15 秒參考音檔") { CloneSheet.show() } }
            ForEach(CloudTTS.cloned) { v in
              HStack(spacing: 0) {
                VoiceRow(id: pre + v.id, title: v.name, subtitle: [v.label.isEmpty ? "" : v.id, v.gender.label, v.age.label, v.audio.isEmpty ? "" : "含參考音檔"].filter { !$0.isEmpty }.joined(separator: " · "), enabled: ok)
                IconButton("edit_outlined", "編輯", size: 20) { CloneSheet.show(v) }
              }.padding(.trailing, 4)
            }
          }
        }
        SectionTitle("內建聲音")
        GroupCard { ForEach(mimo ? CloudTTS.mimoVoices : CloudTTS.openaiVoices) { v in VoiceRow(id: pre + v.id, title: v.name, enabled: ok) } }
      }
    }
  }
  private func edit(_ k: String, _ t: String, _ hint: String, secure: Bool = false) { Dialog.prompt(t, Prefs.shared.string(k), hint: hint, ok: "儲存", secure: secure, allowEmpty: true) { Prefs.shared.set(k, $0) } }
}

private struct CloneSheet: View {
  @Environment(\.cs) private var cs
  let old: String?
  @State var v: ClonedVoiceProfile
  @MainActor static func show(_ v: ClonedVoiceProfile? = nil) { Sheet.show(0.8) { CloneSheet(old: v?.id, v: v ?? ClonedVoiceProfile(id: "")) } }
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        Text(tr(old == nil ? "新增克隆聲音" : "編輯克隆聲音")).fs(18, .bold)
        Labeled("聲音名稱 / Voice ID") { TextField(tr("例如：my_clone_1 或伺服器角色名"), text: $v.id).textInputAutocapitalization(.never).autocorrectionDisabled() }
        Labeled("顯示別名（可選）") { TextField(tr("例如：低沉男主"), text: $v.label) }
        Segmented(items: [(VoiceGender.unknown, "不限"), (.female, "女"), (.male, "男")], value: $v.gender)
        Wrap { ForEach([VoiceAge.child, .young, .adult, .elder, .unknown], id: \.self) { a in Chip(text: a == .unknown ? "年齡不限" : a.label, on: v.age == a) { v.age = a } } }
        HStack {
          VStack(alignment: .leading, spacing: 3) {
            Text(v.audio.isEmpty ? tr("附帶參考音檔（可選，零樣本克隆用）") : URL(fileURLWithPath: v.audio).lastPathComponent).fs(14).lineLimit(1)
            Text(tr("3–15 秒清晰人聲 wav / mp3 / m4a")).fs(12).fg(cs.soft)
          }.frame(maxWidth: .infinity, alignment: .leading)
          if v.audio.isEmpty { Button(tr("選檔")) { file() }.buttonStyle(FilledStyle(kind: .text)) } else { IconButton("close", "移除", size: 18) { v.audio = "" } }
        }
        if !v.audio.isEmpty { Labeled("參考音檔說的文字（可選）") { TextField("", text: $v.text, axis: .vertical).lineLimit(1...3) } }
        HStack {
          if let old {
            Button(tr("刪除")) {
              CloudTTS.saveCloned(CloudTTS.cloned.filter { $0.id != old })
              Nav.close()
            }.buttonStyle(FilledStyle(kind: .text))
          }
          Spacer()
          Button(tr("儲存")) { save() }.buttonStyle(FilledStyle()).disabled(v.id.trimmed.isEmpty)
        }
      }.padding(EdgeInsets(top: 0, leading: 20, bottom: 24, trailing: 20))
    }
  }
  private func file() {
    Files.pick([.audio]) { l in
      guard let u = l.first else { return }
      let to = ClonedVoiceProfile.folder.appendingPathComponent("\(Int(Date().timeIntervalSince1970 * 1000))_\(u.lastPathComponent)")
      do {
        try FileManager.default.copyItem(at: u, to: to)
        v.audio = to.path
      } catch { Overlay.toast(error.localizedDescription) }
    }
  }
  private func save() {
    var l = CloudTTS.cloned, n = v
    n.id = v.id.trimmed
    if let i = l.firstIndex(where: { $0.id == old ?? n.id }) { l[i] = n } else { l.append(n) }
    CloudTTS.saveCloned(l)
    Nav.close()
  }
}

// MARK: - 讀音替換

struct PronunciationView: View {
  @EnvironmentObject private var app: AppState
  var body: some View {
    let l = Pronunciation.rules
    Page("讀音替換", actions: { IconButton("add", "新增") { PronunciationSheet.show(nil) } }) {
      if l.isEmpty { EmptyHint(icon: "spellcheck", title: "還沒有讀音替換", message: "把唸錯的詞換成正確讀音，只影響朗讀，不改正文") } else {
        ListPage { GroupCard { ForEach(l.indices, id: \.self) { i in ListRow(title: l[i].from, subtitle: "唸成：" + (l[i].to.isEmpty ? "（不唸）" : l[i].to)) { PronunciationSheet.show(i) } } }.padding(.top, 8) }
      }
    }
  }
}
private struct PronunciationSheet: View {
  let index: Int?
  @State var from: String
  @State var to: String
  @MainActor static func show(_ i: Int?) {
    let r = i.map { Pronunciation.rules[$0] }
    Sheet.show { PronunciationSheet(index: i, from: r?.from ?? "", to: r?.to ?? "") }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(tr(index == nil ? "新增讀音" : "編輯讀音")).fs(18, .bold)
      Labeled("原文") { TextField(tr("例如：長老"), text: $from) }
      Labeled("唸成") { TextField(tr("例如：掌老"), text: $to) }
      HStack {
        if let index {
          Button(tr("刪除")) {
            var l = Pronunciation.rules
            l.remove(at: index)
            Pronunciation.save(l)
            Nav.close()
          }.buttonStyle(FilledStyle(kind: .text))
        }
        Spacer()
        Button(tr("儲存")) {
          var l = Pronunciation.rules
          if let index { l[index] = (from, to) } else { l.append((from, to)) }
          Pronunciation.save(l)
          Nav.close()
        }.buttonStyle(FilledStyle()).disabled(from.isEmpty)
      }
    }.padding(EdgeInsets(top: 0, leading: 20, bottom: 16, trailing: 20))
  }
}
