import SwiftUI

/// 閱讀中：這本書要不要翻、怎麼顯示
struct NovelTransSheet: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  @ObservedObject var model: ReaderModel
  @MainActor static func show(_ m: ReaderModel) { Sheet.show { NovelTransSheet(model: m) } }
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text(tr("翻譯這本書")).fs(17, .bold)
        Spacer()
        YDSwitch(on: Binding(get: { model.translate }, set: { model.setTranslate($0) }))
      }
      NovelTransForm { model.retranslate() }
      if model.translate {
        Button(tr("重新翻譯這本書")) {
          NovelTrans.clear(model.book)
          model.retranslate()
          Nav.close()
        }.buttonStyle(FilledStyle(kind: .neutral, wide: true))
      }
    }.padding(EdgeInsets(top: 0, leading: 20, bottom: 24, trailing: 20))
  }
}

struct NovelTransForm: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  var changed: () -> Void = {}
  private func bind(_ k: String) -> Binding<String> { Binding(get: { Prefs.shared.string(k) }, set: { v in
    if v == Prefs.shared.string(k) { return }
    Prefs.shared.set(k, v)
    changed()
  }) }
  var body: some View {
    let p = Prefs.shared
    VStack(alignment: .leading, spacing: 14) {
      Segmented(items: [("only", "只看譯文"), ("both", "原文對照")], value: bind("novelTransMode"))
      Segmented(items: [("google", "Google 翻譯"), ("ai", "AI 翻譯")], value: bind("novelTransEngine"))
      if p.string("novelTransEngine") == "ai" {
        Button { AIServiceSheet.show() } label: {
          HStack {
            Text(tr(AICast.config == nil ? "還沒設定 AI 服務，先用 Google 翻譯" : AICast.config!.label)).fs(13.5).fg(AICast.config == nil ? cs.error : cs.soft).lineLimit(1)
            Spacer()
            Text(tr("設定")).fs(13.5, .semibold).fg(cs.accent)
          }.contentShape(Rectangle())
        }.buttonStyle(.plain)
      }
      HStack {
        Text(tr("先翻好下一章")).fs(15)
        Spacer()
        YDSwitch(on: Binding(get: { p.bool("novelTransPreload") }, set: { p.set("novelTransPreload", $0) }))
      }
    }
  }
}

/// 我的 → 翻譯
struct TranslateHub: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  var body: some View {
    Page("翻譯") {
      ListPage {
        SectionTitle("小說")
        VStack(alignment: .leading, spacing: 12) {
          NovelTransForm()
          Text(tr("看外文小說時，點選單上方的「翻譯」開啟。")).fs(12.5).fg(cs.soft)
        }.padding(16).background(cs.card.color, in: RoundedRectangle(cornerRadius: 20)).padding(.horizontal, 16)
        SectionTitle("漫畫")
        MineGroup { MineRow("auto_fix_high_outlined", "漫畫翻譯", MangaTrans.summary) { Nav.push { MangaTranslateView() } } }
      }
    }
  }
}
