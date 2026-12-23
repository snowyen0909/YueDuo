import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 替換／插入未刪減章節：單檔、多檔或整包 ZIP，套用前先看配對
struct PatchSheet: View {
  @EnvironmentObject private var app: AppState
  @Environment(\.cs) private var cs
  let book: Book
  /// 書源原本的目錄（不含插入的）
  let toc: [BookChapter]
  let current: BookChapter?
  let changed: () -> Void
  @State private var list: [ChapterPatch] = []
  @State private var busy = false

  /// 關掉面板後才通知，免得邊改邊跳章
  @MainActor static func show(_ b: Book, _ chapters: [BookChapter], current: Int, _ done: @escaping () -> Void) {
    final class Flag { var on = false }
    let f = Flag(), c = chapters.indices.contains(current) && !ChapterPatches.inserted(chapters[current]) ? chapters[current] : nil
    Sheet.show(0.8, onClose: { if f.on { AppState.shared.autoBackup(); done() } }) { PatchSheet(book: b, toc: chapters.filter { !ChapterPatches.inserted($0) }, current: c) { f.on = true } }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text(tr("替換章節")).fs(22, .heavy)
        Spacer()
        if busy { Spinner(size: 18, width: 2) }
        IconButton("close", "關閉") { Nav.close() }
      }.padding(.leading, 20).padding(.trailing, 8)
      Wrap {
        Button { pick(false, false) } label: { IconLabel("upload_file_outlined", "選單檔／多檔") }.buttonStyle(FilledStyle(height: 40))
        Button { pick(true, false) } label: { IconLabel("folder_zip_outlined", "匯入 ZIP") }.buttonStyle(FilledStyle(kind: .neutral, height: 40))
        if current != nil {
          Button { pick(false, true) } label: { IconLabel("find_replace", "替換本章") }.buttonStyle(FilledStyle(kind: .outline, height: 40))
          Button { paste() } label: { IconLabel("content_paste_outlined", "貼上正文") }.buttonStyle(FilledStyle(kind: .outline, height: 40))
        }
      }.disabled(busy).padding(EdgeInsets(top: 0, leading: 16, bottom: 10, trailing: 16))
      Line()
      if list.isEmpty { EmptyHint(icon: "auto_fix_high_outlined", title: "尚未替換任何章節", message: "支援 .doc、.docx、.txt、.zip，可散張、多選或整包匯入") } else {
        HStack {
          Text(tr("已套用 \(list.count) 章")).fs(12.5).fg(cs.soft)
          Spacer()
          Button(tr("全部還原")) {
            Dialog.confirm("還原全部章節？", "會移除本書所有已替換與已插入的未刪減章節，恢復書源原版。", ok: "全部還原") {
              ChapterPatches.clear(book)
              did("已還原全部章節")
            }
          }.buttonStyle(FilledStyle(kind: .text, height: 40))
        }.padding(EdgeInsets(top: 6, leading: 16, bottom: 2, trailing: 8))
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(list) { p in
              HStack(spacing: 8) {
                Tag(p.replaces ? "已替換" : "已插入", p.replaces ? cs.tint : nil)
                VStack(alignment: .leading, spacing: 2) {
                  Text(p.title).fs(14, .semibold).lineLimit(1)
                  if !p.file.isEmpty { Text(p.file).fs(12).fg(cs.soft).lineLimit(1) }
                }.frame(maxWidth: .infinity, alignment: .leading)
                IconButton(p.replaces ? "restore" : "delete_outline", p.replaces ? "還原原版" : "刪除", size: 20) {
                  ChapterPatches.remove(book, p.id)
                  did(nil)
                }
              }.padding(.leading, 16).padding(.trailing, 4).frame(minHeight: 56)
              Line(indent: 16)
            }
          }
        }
      }
    }.onAppear(perform: reload)
  }

  private func reload() { list = ChapterPatches.of(book).sorted { ($0.num ?? .max, $0.at) < ($1.num ?? .max, $1.at) } }
  private func did(_ m: String?) {
    changed()
    reload()
    if let m { app.show(m) }
  }

  private func pick(_ zip: Bool, _ single: Bool) {
    let types: [UTType] = zip ? [.zip] : [.plainText, .rtf, .zip, .html, .item]
    Files.pick(types, multiple: !zip && !single) { urls in
      busy = true
      Task {
        defer { busy = false }
        let docs = await Task.detached { urls.flatMap { u in (try? Data(contentsOf: u)).map { ChapterDoc.read(u.lastPathComponent, $0) } ?? [] } }.value
        if docs.isEmpty { return app.show("無法解析所選檔案（支援 doc / docx / txt / zip）") }
        if single, let c = current, docs.count == 1 {
          return Dialog.confirm("替換本章？", "將「\(c.title)」替換為「\(docs[0].file)」（約 \(docs[0].text.count) 字）？", ok: "替換") { apply(c, docs[0].text, docs[0].file) }
        }
        let plan = ChapterPatches.plan(docs, toc)
        Sheet.show(0.85) {
          PatchPreview(toc: toc, plan: plan) { p in
            do {
              let (r, i) = try ChapterPatches.apply(book, p, toc)
              if r + i > 0 { did("已套用：" + [r > 0 ? "替換 \(r) 章" : "", i > 0 ? "插入 \(i) 章" : ""].filter { !$0.isEmpty }.joined(separator: "、")) }
            } catch { app.show("匯入失敗：\(error.localizedDescription)") }
          }
        }
      }
    }
  }
  private func apply(_ c: BookChapter, _ t: String, _ file: String) {
    do {
      try ChapterPatches.replace(book, c, t, file: file)
      did("已替換「\(c.title)」")
    } catch { app.show(error.localizedDescription) }
  }

  private final class Draft: ObservableObject { @Published var text = "" }
  private struct Field: View {
    @ObservedObject var d: Draft
    let hint: String
    var body: some View { InputBox { TextField(hint, text: $d.text, axis: .vertical).lineLimit(6...10).padding(.vertical, 10) } }
  }
  private func paste() {
    guard let c = current else { return }
    let d = Draft()
    Dialog.show("貼上未刪減正文", actions: [.init(title: "取消"), .init(title: "套用", filled: true, enabled: { !d.text.trimmed.isEmpty }) { apply(c, d.text.trimmed, "手動貼上") }]) { Field(d: d, hint: tr("貼上「\(c.title)」的完整正文")) }
  }
}

/// 匯入前的配對預覽
private struct PatchPreview: View {
  @Environment(\.cs) private var cs
  let toc: [BookChapter]
  @State var plan: [ChapterPatches.Plan]
  let done: ([ChapterPatches.Plan]) -> Void

  var body: some View {
    let on = plan.filter(\.on), bad = plan.filter(\.conflict).count
    VStack(spacing: 0) {
      HStack {
        VStack(alignment: .leading, spacing: 2) {
          Text(tr("匯入預覽確認")).fs(22, .heavy)
          Text(tr("共 \(plan.count) 章 · 替換 \(on.filter(\.replaces).count)、插入 \(on.filter { !$0.replaces }.count)\(bad > 0 ? "、同章衝突 \(bad)" : "")")).fs(12.5).fg(cs.soft)
        }
        Spacer()
        IconButton("close", "關閉") { Nav.close() }
      }.padding(EdgeInsets(top: 0, leading: 20, bottom: 6, trailing: 8))
      Line()
      ScrollView { LazyVStack(spacing: 0) { ForEach($plan) { $p in row($p); Line(indent: 52) } } }
      Button(tr("確認套用（已選 \(on.count) 章）")) { Nav.close { done(plan) } }.buttonStyle(FilledStyle(height: 46, wide: true)).disabled(on.isEmpty).padding(EdgeInsets(top: 8, leading: 16, bottom: 12, trailing: 16))
    }
  }
  private func row(_ b: Binding<ChapterPatches.Plan>) -> some View {
    let p = b.wrappedValue, name = p.at.flatMap { toc.indices.contains($0) ? toc[$0].title : nil }
    let to = p.replaces ? name.map { "替換：\($0)" } ?? "選擇替換章節" : name.map { "插入於：\($0) 後" } ?? "插入於目錄尾端"
    return HStack(alignment: .top, spacing: 4) {
      Button { select(p) } label: { Icon(p.on ? "check_box_rounded" : "check_box_outline_blank_rounded").fg(p.on ? cs.accent : cs.soft).frame(width: 44, height: 44) }.buttonStyle(.plain)
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 6) {
          Text(p.doc.title).fs(14, .semibold).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
          Text(tr("\(p.doc.text.count)字")).fs(11.5).fg(cs.soft)
        }
        Wrap(spacing: 6, run: 4) {
          Button { target(b) } label: {
            HStack(spacing: 4) {
              Text(tr(to)).fs(11.5, .semibold).lineLimit(1).frame(maxWidth: 210, alignment: .leading).fixedSize(horizontal: true, vertical: false)
              Icon("edit_outlined", 12)
            }.fg(p.replaces ? cs.accent : cs.ink).padding(.horizontal, 8).padding(.vertical, 3).background((p.replaces ? cs.tint : cs.deep).color, in: RoundedRectangle(cornerRadius: 6))
          }.buttonStyle(.plain)
          if p.conflict { Tag("同章衝突", cs.error.alpha(0.18)) }
          if let e = p.doc.end { Tag("合章 \(p.doc.num ?? 0)-\(e)") }
        }
      }.padding(.vertical, 8)
    }.padding(.leading, 4).padding(.trailing, 12)
  }
  /// 同一章只能選一個檔
  private func select(_ p: ChapterPatches.Plan) {
    guard let i = plan.firstIndex(where: { $0.id == p.id }) else { return }
    plan[i].on.toggle()
    if plan[i].on, p.replaces { for k in plan.indices where k != i && plan[k].replaces && plan[k].at == p.at { plan[k].on = false } }
  }
  private func target(_ b: Binding<ChapterPatches.Plan>) {
    let p = b.wrappedValue
    Sheet.show(0.78) {
      TargetPicker(toc: toc, replaces: p.replaces, at: p.at) { r, i in
        b.wrappedValue.replaces = r
        b.wrappedValue.at = i
        b.wrappedValue.on = true
      }
    }
  }
}

private struct TargetPicker: View {
  @Environment(\.cs) private var cs
  let toc: [BookChapter]
  @State var replaces: Bool
  let at: Int?
  let done: (Bool, Int?) -> Void
  @State private var q = ""
  var body: some View {
    let k = q.trimmed.lowercased(), l = toc.indices.filter { k.isEmpty || toc[$0].title.lowercased().contains(k) || "\($0 + 1)".contains(k) }
    VStack(spacing: 8) {
      Segmented(items: [(true, "替換指定章節"), (false, "插入到該章後面")], value: $replaces).padding(.horizontal, 16)
      InputBox(icon: "search") { TextField(tr("搜尋章號或章名"), text: $q).autocorrectionDisabled() }.padding(.horizontal, 16)
      if !replaces { ListRow(icon: "vertical_align_bottom", title: "插入在目錄最尾端") { Nav.close { done(false, nil) } } }
      Line()
      ScrollViewReader { r in
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(l, id: \.self) { i in
              Button { Nav.close { done(replaces, i) } } label: {
                Text("\(i + 1). \(toc[i].title)").fs(14, i == at ? .bold : .regular).fg(i == at ? cs.accent : cs.ink).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).frame(height: 46).contentShape(Rectangle())
              }.buttonStyle(Press()).id(i)
            }
          }
        }.onAppear { if let at { r.scrollTo(at, anchor: .center) } }
      }
    }
  }
}

/// 選一條規則重新拆章；nil 是自動
enum TxtRulePicker {
  @MainActor static func show(_ f: @escaping (TxtTocRule?) -> Void) {
    Sheet.show(0.6) {
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          Text(tr("用哪條規則重新拆章？")).fs(16, .bold).padding(EdgeInsets(top: 0, leading: 20, bottom: 8, trailing: 20))
          ListRow(icon: "auto_awesome_outlined", title: "自動", subtitle: "用找到最多標題的規則") { Nav.close { f(nil) } }
          ForEach(TxtTocRules.all.filter(\.valid)) { r in
            ListRow(icon: r.bySize ? "straighten" : "format_list_numbered", title: r.name, subtitle: r.example.components(separatedBy: "\n")[0], lines: 1) { Nav.close { f(r) } }
          }
        }
      }
    }
  }
}
