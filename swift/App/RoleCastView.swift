// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// 多角色朗讀與 AI 配音導演；流程移植自 Yuedu-reader TTSRoleCastView（MPL-2.0，© CHANG-JUI-LIN 與貢獻者）。
// https://github.com/CHANG-JUI-LIN/Yuedu-reader

import SwiftUI

@MainActor
enum RoleVoice {
  /// 空字串＝旁白
  static func label(_ id: String?) -> String {
    guard let id, !id.isEmpty else { return "旁白" }
    if let v = EdgeTTS.builtin.first(where: { "edge:\($0.id)" == id }) { return "\(v.name)（\(v.gender.label)）" }
    return Voice.name(id)
  }
  static var options: [String] {
    var l = [""]
    if Voice.current.hasPrefix("sys:") { l.append(Voice.current) }
    l += EdgeTTS.builtin.map { "edge:\($0.id)" }
    if AzureTTS.configured { for v in AzureTTS.known { l += ["azure:\(v.id)"] + v.roles.map { "azure:\(v.id)|\($0)" } } }
    if CloudTTS.configured(.openai) { l += CloudTTS.cloned.map { "openai:\($0.id)" } + CloudTTS.openaiVoices.map { "openai:\($0.id)" } }
    if CloudTTS.configured(.mimo) { l += CloudTTS.mimoVoices.map { "mimo:\($0.id)" } }
    l += HttpTTS.sources.map { "http:\($0.id)" } + LocalClone.all.map(\.voice)
    for v in OfflineVoice.all where v.kind != "zipvoice" { l += v.kind == "kokoro" ? KokoroVoice.all.map { "\(v.id)#\($0.id)" } : v.speakers > 1 ? (0..<min(v.speakers, 16)).map { "\(v.id)#\($0)" } : [v.id] }
    return l
  }
  static func pick(_ title: String, _ current: String?, _ f: @escaping (String) -> Void) {
    let l = options
    Sheet.show(0.65) {
      VStack(spacing: 8) {
        Text(title).fs(17, .bold)
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(l, id: \.self) { id in
              ListRow(title: label(id), trailing: {
                HStack(spacing: 0) {
                  if !id.isEmpty { IconButton("play_arrow", "試聽", size: 20) { VoicePreview.play(id) } }
                  if (current ?? "") == id { Icon("check") }
                }
              }) { Nav.close { f(id) } }
            }
          }
        }
      }
    }
  }
}

struct RoleCastView: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  @ObservedObject private var aloud = ReadAloud.shared
  @State private var dirty = false
  @State private var tick = 0

  var body: some View {
    let url = aloud.book?.bookUrl ?? "", text = aloud.content
    let cast = RoleCast.load(url), roster = AICast.roster(url), ai = AICast.cached(url, text)
    let here: [(name: String, count: Int)] = ai.map { d in d.speakers.map { s in (s, d.lines.filter { $0.speaker == s }.count) } } ?? DialogueScript.characters(text)
    let names = Set(here.map(\.name))
    let others = Set(cast.keys).union(roster.filter { $0.firstChapter <= aloud.chapter }.map(\.name)).subtracting(names).sorted()
    Page("多角色朗讀", actions: {
      Button(tr("自動配音")) {
        let n = RoleCast.autoAssign(url, text).count
        if n > 0 { change() }
        app.show(n == 0 ? "沒有可自動配音的新角色" : "已為 \(n) 個角色配音")
      }.buttonStyle(FilledStyle(kind: .text, height: 40))
      IconButton("restart_alt", "重設本書角色") {
        Dialog.confirm("重設這本書的角色設定？", "會清除本書所有角色配音表與 AI 角色名冊，不影響書籍本身與其他聽書設定。", ok: "重設") {
          RoleCast.save(url, [:])
          AICast.clear(url)
          change()
          app.show("已重設本書角色設定")
        }
      }
    }) {
      ListPage(bottom: 40) {
        SectionTitle("說書演繹")
        GroupCard { director(url, text, ai != nil) }
        SectionTitle("基礎聲音")
        GroupCard {
          ListRow(icon: "record_voice_over_outlined", title: "旁白", trailing: { Text(tr(Voice.current.isEmpty ? "系統語音" : RoleVoice.label(Voice.current))).fs(14).fg(cs.soft) })
          let d = Prefs.shared.string("ttsDialogueVoice")
          ListRow(icon: "forum_outlined", title: "未標註說話者的對白", trailing: { Text(tr(RoleVoice.label(d))).fs(14).fg(cs.accent) }) {
            RoleVoice.pick(tr("未標註說話者的對白"), d) {
              Prefs.shared.set("ttsDialogueVoice", $0)
              change()
            }
          }
        }
        SectionTitle(ai != nil ? "本章角色（AI 分析）" : "本章角色")
        if here.isEmpty { Text(tr("這一章沒有認出角色，可點上方「立即分析本章對白」")).fs(14).fg(cs.soft).multilineTextAlignment(.center).padding(24) } else {
          GroupCard { ForEach(here, id: \.name) { c in row(url, c.name, "本章 \(c.count) 句", cast, roster) } }
        }
        if !others.isEmpty {
          SectionTitle("其他章節角色")
          GroupCard { ForEach(others, id: \.self) { n in row(url, n, "本章未出場", cast, roster) } }
        }
      }
    }.onDisappear { if dirty { aloud.refresh() } }
  }

  private func change() {
    dirty = true
    tick += 1
  }

  @ViewBuilder private func director(_ url: String, _ text: String, _ done: Bool) -> some View {
    let p = Prefs.shared, busy = AICast.analyzing(url, text), err = AICast.error(url, text)
    SwitchRow(icon: "auto_awesome_outlined", title: "AI 角色與對白分析", subtitle: "精準辨識說話人、別名與性別年齡", on: Binding(get: { AICast.enabled }, set: {
      p.set("ttsAiDialogue", $0)
      dirty = true
      if $0, AICast.config != nil { analyze(url, text) }
    }))
    SwitchRow(icon: "mood_outlined", title: "情緒演繹", subtitle: "Azure 情緒風格、OpenAI／MiMo 表演指示與語調起伏", on: Binding(get: { AICast.emotion }, set: {
      p.set("ttsEmotionMode", $0)
      dirty = true
    }))
    PrefSwitch("auto_fix_high_outlined", "新角色自動配音", key: "ttsAutoCast")
    ListRow(icon: "hub_outlined", title: "AI 服務", subtitle: AICast.config?.label ?? "未設定（點此選用或填寫）", trailing: { Icon("chevron_right") }) { AIServiceSheet.show() }
    ListRow(icon: "psychology_outlined", title: busy ? "正在分析本章對白…" : done ? "重新分析本章（已完成）" : "立即分析本章對白", subtitle: err, trailing: { if busy { Spinner(size: 20, width: 2) } }) { if !busy { analyze(url, text) } }
  }
  private func analyze(_ url: String, _ text: String) {
    if AICast.config == nil { return AIServiceSheet.show() }
    if text.isEmpty { return }
    let i = aloud.chapter
    Task {
      do {
        let d = try await AICast.analyze(url, chapter: i, text, force: true)
        change()
        app.show("分析完成：\(d.speakers.count) 位角色、\(d.lines.count) 句對白")
      } catch { app.show(error.localizedDescription) }
    }
  }

  private func row(_ url: String, _ name: String, _ count: String, _ cast: [String: String], _ roster: [CastCharacter]) -> some View {
    let m = roster.first { $0.name == name }
    let tags = [m?.gender.label ?? "", m?.age.label ?? "", m?.note ?? ""].filter { !$0.isEmpty }.joined(separator: "・")
    return ListRow(title: name, subtitle: [count, tags].filter { !$0.isEmpty }.joined(separator: " · "), lines: 1, trailing: { Text(tr(RoleVoice.label(cast[name]))).fs(14).fg(cs.accent) }) {
      RoleVoice.pick(name, cast[name]) {
        RoleCast.set(url, name, $0)
        change()
      }
    }.contextMenu {
      if cast[name] != nil {
        Button(tr("取消配音")) {
          RoleCast.set(url, name, nil)
          change()
        }
      }
    }
  }
}

/// AI 配音導演和多閱用哪個服務；可以共用漫畫翻譯設好的
struct AIServiceSheet: View {
  @MainActor static func show() { Sheet.show(0.8) { AIServiceSheet() } }
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        Text(tr("AI 服務")).fs(17, .bold)
        AIServiceForm()
      }.padding(EdgeInsets(top: 0, leading: 20, bottom: 20, trailing: 20))
    }
  }
}

/// 改了就存
struct AIServiceForm: View {
  @EnvironmentObject private var app: AppState
  @State private var base = Prefs.shared.string("ttsAiBaseUrl")
  @State private var key = Prefs.shared.string("ttsAiApiKey")
  @State private var model = Prefs.shared.string("ttsAiModel")
  @State private var hide = true
  @State private var testing = false
  @State private var fetching = false

  var body: some View {
    let p = Prefs.shared, l = AIProvider.usable, sel = p.string("ttsAiProviderId")
    VStack(alignment: .leading, spacing: 12) {
      if !l.isEmpty {
        Wrap {
          ForEach(l) { x in Chip(text: x.name.isEmpty ? x.model : x.name, on: sel == x.id || (sel.isEmpty && x.id == l[0].id && base.isEmpty)) { p.set("ttsAiProviderId", x.id) } }
          Chip(text: "自己填", on: sel == "_custom") { p.set("ttsAiProviderId", "_custom") }
        }
      }
      if l.isEmpty || sel == "_custom" { fields }
      Button { test() } label: {
        HStack(spacing: 8) {
          if testing { Spinner(size: 16, width: 2) } else { Icon("bolt_outlined", 18) }
          Text(tr(testing ? "測試中…" : "測試連線"))
        }
      }.buttonStyle(FilledStyle(kind: .neutral, wide: true)).disabled(testing || AICast.config == nil)
    }.textInputAutocapitalization(.never).autocorrectionDisabled()
  }
  @ViewBuilder private var fields: some View {
    Wrap {
      ForEach(LlmPreset.all.filter { !$0.base.isEmpty }, id: \.id) { p in
        Chip(text: p.label, on: base.hasPrefix(p.base)) {
          base = p.base
          model = p.model
          save()
        }
      }
    }
    Labeled("API 網址（Base URL）") { TextField("", text: $base, prompt: Text(verbatim: "https://api.deepseek.com/v1")).keyboardType(.URL).onChange(of: base) { _ in save() } }
    Labeled("API Key（本機 Ollama 可留空）") {
      HStack(spacing: 0) {
        Group { if hide { SecureField("", text: $key) } else { TextField("", text: $key) } }.onChange(of: key) { _ in save() }
        IconButton(hide ? "visibility_outlined" : "visibility_off_outlined", "顯示", size: 20) { hide.toggle() }.frame(height: 24)
      }
    }
    Labeled("模型名稱") {
      HStack(spacing: 0) {
        TextField("deepseek-chat", text: $model).onChange(of: model) { _ in save() }
        if fetching { Spinner(size: 16, width: 2).frame(width: 44) } else { IconButton("list_alt_outlined", "取得模型清單", size: 20) { fetch() }.frame(height: 24) }
      }
    }
  }
  private func save() { Prefs.shared.merge(["ttsAiProviderId": "_custom", "ttsAiBaseUrl": base.trimmed, "ttsAiApiKey": key.trimmed, "ttsAiModel": model.trimmed]) }
  private func fetch() {
    fetching = true
    Task {
      defer { fetching = false }
      do {
        let l = try await MangaTrans.models(base: base, key: key.trimmed)
        if l.isEmpty { return app.show("伺服器未回傳模型清單") }
        Sheet.show(0.7) { ScrollView { LazyVStack(spacing: 0) { ForEach(l, id: \.self) { m in ListRow(title: m) { Nav.close { model = m } } } } } }
      } catch { app.show(error.localizedDescription) }
    }
  }
  private func test() {
    testing = true
    Task {
      defer { testing = false }
      do {
        let r = try await AIChat.send("這是連線測試。", [(true, "請只回覆：OK")])
        app.show("連線成功：\(r.prefix(30))")
      } catch { app.show("連線失敗：\(error.localizedDescription)") }
    }
  }
}
