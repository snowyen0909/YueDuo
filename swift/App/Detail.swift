import SwiftUI

/// 書籍詳情
struct DetailView: View {
  @Environment(\.cs) private var cs
  @EnvironmentObject var app: AppState
  @State var book: Book
  @State private var chapters: [BookChapter]?
  @State private var cached: Set<String> = []
  @State private var error: String?
  /// 網站只給 TXT 時的下載頁
  @State private var txt: String?
  @State private var intro = false
  @State private var reversed = false

  private var inShelf: Bool { app.books.contains { $0.id == book.id } }
  /// 書架上那份才有最新進度
  private var current: Book { app.books.first { $0.id == book.id } ?? book }
  private var saved: Int { (chapters ?? []).reduce(0) { $0 + (cached.contains($1.url.md5) ? 1 : 0) } }

  var body: some View {
    let b = current, total = chapters?.count ?? 0
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        IconButton("arrow_back_ios_new", "返回", size: 20) { Nav.pop() }
        Text(b.name).fs(16, .bold).lineLimit(1).padding(.leading, 4)
        Spacer()
        IconButton("edit_outlined", "編輯書籍") { edit() }
        IconButton("refresh", "重新整理") { Task { await load(cache: false) } }
      }.padding(.horizontal, 6).frame(height: 56).background(cs.deep.color.ignoresSafeArea(edges: .top))
      ScrollView {
        LazyVStack(spacing: 0) {
          head(b)
          HStack(spacing: 0) {
            let l = stats(b, total)
            ForEach(l.indices, id: \.self) { i in
              if i > 0 { cs.line.color.frame(width: 0.6, height: 30) }
              stat(l[i].0, l[i].1)
            }
          }.padding(.vertical, 14).background(cs.card.color, in: RoundedRectangle(cornerRadius: 16)).padding(EdgeInsets(top: 18, leading: 20, bottom: 0, trailing: 20))
          if !b.isLocal || b.type == 0 { offline(b, total) }
          if !b.intro.isEmpty { summary(b) }
          if let chapters, forgotten(b, chapters.count) {
            Button { CompanionView.show(.init(book: b, source: app.source(b.origin), chapters: chapters, chapter: b.durChapterIndex)) } label: {
              HStack(spacing: 12) {
                Duoyue().frame(width: 40, height: 40)
                Text(tr("好幾天沒看了，要回顧一下前情嗎？")).fs(14).frame(maxWidth: .infinity, alignment: .leading)
                Icon("chevron_right", 20).fg(cs.soft)
              }.padding(.horizontal, 14).padding(.vertical, 10).background(cs.card.color, in: RoundedRectangle(cornerRadius: 16)).contentShape(Rectangle())
            }.buttonStyle(Press()).padding(EdgeInsets(top: 14, leading: 20, bottom: 0, trailing: 20))
          }
          // 詳情載入後才知道題材
          if chapters != nil || error != nil { SimilarBooks(book: b).id(b.id) }
          if let error {
            HStack(spacing: 10) {
              Icon("error_outline").fg(cs.accent)
              Text(error).fs(13).fg(cs.onTint).frame(maxWidth: .infinity, alignment: .leading)
              if let txt { Button(tr("下載頁")) { Nav.push { WebBrowserView(url: txt) } }.buttonStyle(FilledStyle(kind: .text, height: 36)) } else {
                Button(tr("重試")) { Task { await load(cache: false) } }.buttonStyle(FilledStyle(kind: .text, height: 36))
              }
              Button(tr("換源")) { change() }.buttonStyle(FilledStyle(kind: .text, height: 36))
            }.padding(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 8)).background(cs.tint.color, in: RoundedRectangle(cornerRadius: 20)).padding(EdgeInsets(top: 12, leading: 16, bottom: 0, trailing: 16))
          }
          HStack(spacing: 10) {
            Text(tr("目錄")).serif(17)
            Text(chapters.map { $0.isEmpty ? "" : tr("最新：") + $0.last!.title } ?? tr("載入中")).fs(12.5).fg(cs.soft).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            IconButton(reversed ? "arrow_upward" : "arrow_downward", "反轉排序", size: 18) { reversed.toggle() }
          }.padding(EdgeInsets(top: 18, leading: 20, bottom: 4, trailing: 8))
          if let chapters {
            let n = chapters.count
            ForEach(0..<n, id: \.self) { i in row(chapters[reversed ? n - 1 - i : i], b) }.padding(.horizontal, 16)
          } else if error == nil { Busy() }
          Color.clear.frame(height: 24)
        }
      }
      bottom(b, total)
    }
    .background(cs.bg.color.ignoresSafeArea())
    .task { if chapters == nil { await load(cache: true) } else { await recount() } }
    .onAppear { Task { await recount() } }
  }

  // MARK: 各區塊

  private func head(_ b: Book) -> some View {
    let i = Discover.info(b), kinds = i.tags.prefix(5)
    return HStack(alignment: .bottom, spacing: 18) {
      BookCover(book: b, width: 112, radius: 8).onTapGesture { edit() }
      VStack(alignment: .leading, spacing: 0) {
        Text(b.name).serif(24).lineLimit(3)
        Text(b.author.isEmpty ? tr("佚名") : b.author).fs(14, .semibold).fg(cs.accent).padding(.top, 6)
        if !kinds.isEmpty || !i.state.isEmpty { Wrap(spacing: 6, run: 6) { if !i.state.isEmpty { Tag(i.state, cs.tint) }; ForEach(Array(kinds.enumerated()), id: \.offset) { Tag($1, cs.card) } }.padding(.top, 8) }
        if !b.originName.isEmpty { Text(tr("來源：") + b.originName).fs(12).fg(cs.soft).lineLimit(1).padding(.top, 8) }
      }.frame(maxWidth: .infinity, alignment: .leading)
    }.padding(EdgeInsets(top: 4, leading: 20, bottom: 22, trailing: 20)).background(cs.deep.color)
  }
  /// 看到一半、好幾天沒看的小說
  private func forgotten(_ b: Book, _ n: Int) -> Bool {
    if b.type != 0 && b.type != 3 || b.shelfKind == .pdf || !Prefs.shared.bool("readerCompanion") { return false }
    let days = (Date().timeIntervalSince1970 - b.lastReadTime / 1000) / 86400
    return b.durChapterIndex > 0 && b.durChapterIndex < n && b.lastReadTime > 0 && days > 3
  }
  /// 書源有給的才列；太擠時不列已下載（下面的離線快取看得到）
  private func stats(_ b: Book, _ total: Int) -> [(String, String)] {
    let i = Discover.info(b)
    var l = [(chapters == nil ? "—" : "\(total)", b.type == 2 ? "話" : "章節"),
             (b.durChapterTitle.isEmpty || total == 0 ? "未讀" : "\(Int((Double(b.durChapterIndex + 1) / Double(total) * 100).rounded()))%", "已讀")]
    if !i.updated.isEmpty { l.append((i.updated, "更新")) }
    if let r = i.rating { l.append((String(format: "%.1f", r), "評分")) }
    if !i.words.isEmpty { l.append((i.words, "字數")) }
    if l.count < 5 { l.append(("\(saved)", "已下載")) }
    return l
  }
  private func stat(_ v: String, _ t: String) -> some View {
    VStack(spacing: 2) {
      Text(tr(v)).fs(18, .bold).lineLimit(1).minimumScaleFactor(0.6).padding(.horizontal, 4)
      Text(tr(t)).fs(11).fg(cs.soft)
    }.frame(maxWidth: .infinity)
  }
  private func offline(_ b: Book, _ total: Int) -> some View {
    let p = Downloader.shared.progress[b.id]
    let st = p != nil ? "正在快取 \(p!.done)/\(p!.total) 章" : total == 0 ? "目錄載入中…" : saved == 0 ? "未快取" : saved >= total ? "已快取全部 \(total) 章" : "已快取 \(saved)/\(total) 章"
    return VStack(spacing: 10) {
      if !b.isLocal {
        HStack(spacing: 12) {
          Icon("download_for_offline_outlined").fg(cs.accent)
          VStack(alignment: .leading, spacing: 2) {
            Text(tr("離線快取")).fs(14, .bold)
            Text(tr(st)).fs(12).fg(cs.soft)
            if let p { ThinProgress(value: Double(p.done) / Double(max(p.total, 1))).padding(.top, 4) }
          }.frame(maxWidth: .infinity, alignment: .leading)
          if p != nil { Button(tr("取消")) { Downloader.shared.cancel(b) }.buttonStyle(FilledStyle(kind: .text, height: 40)) } else {
            Button(tr("快取全書")) { startDownload(b, chapters ?? []) { Task { await recount() } } }.buttonStyle(FilledStyle(kind: .text, height: 40)).disabled(total == 0 || saved >= total)
            IconButton("more_horiz", "更多") { downloads() }
          }
        }
      }
      if b.type == 0 {
        HStack(spacing: 10) {
          Button { export("epub") } label: { IconLabel("menu_book_outlined", "匯出 EPUB") }.buttonStyle(FilledStyle(kind: .outline, wide: true))
          Button { export("txt") } label: { IconLabel("description_outlined", "匯出 TXT") }.buttonStyle(FilledStyle(kind: .outline, wide: true))
        }.disabled(total == 0).padding(.trailing, 8)
      }
    }.padding(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 8)).background(cs.card.color, in: RoundedRectangle(cornerRadius: 16)).padding(EdgeInsets(top: 12, leading: 20, bottom: 0, trailing: 20))
  }
  private func summary(_ b: Book) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(tr("簡介")).serif(17)
      Text(b.intro.trimmed).fs(14).fg(cs.ink.alpha(0.85)).lineSpacing(8).lineLimit(intro ? nil : 3)
      Text(tr(intro ? "收起" : "展開全文")).fs(13).fg(cs.accent)
    }.frame(maxWidth: .infinity, alignment: .leading).padding(EdgeInsets(top: 18, leading: 20, bottom: 0, trailing: 20)).contentShape(Rectangle()).onTapGesture { withAnimation(.easeOut(duration: 0.2)) { intro.toggle() } }
  }
  private func row(_ c: BookChapter, _ b: Book) -> some View {
    let on = c.index == b.durChapterIndex && !b.durChapterTitle.isEmpty
    return Button { open(c.index) } label: {
      HStack(spacing: 6) {
        Text("\(c.index + 1)").fs(12).fg(cs.soft.alpha(0.7)).frame(width: 38, alignment: .leading)
        Text(b.origin == WebReader.origin ? WebReader.displayTitle(c.title) : c.title).fs(14.5, on ? .heavy : .medium).fg(on ? cs.accent : cs.ink).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        if cached.contains(c.url.md5) { Icon("offline_pin", 15).fg(cs.soft.alpha(0.6)) }
      }.padding(.horizontal, 8).padding(.vertical, 12).contentShape(Rectangle())
    }.buttonStyle(Press())
  }

  private func bottom(_ b: Book, _ total: Int) -> some View {
    let p = Downloader.shared.progress[b.id], started = !b.durChapterTitle.isEmpty, verb = b.type == 1 ? "收聽" : b.type == 4 ? "觀看" : "閱讀"
    return HStack(spacing: 8) {
      square(inShelf ? "bookmark" : "bookmark_add_outlined", inShelf ? "已在書架" : "加入書架", inShelf ? cs.accent : nil) { if inShelf { app.removeBook(b) } else { app.addBook(b) } }
      if !b.isLocal {
        square("download_outlined", p.map { "\($0.done)/\($0.total)" } ?? (saved > 0 ? "已存 \(saved)" : "下載"), nil, p.map { Double($0.done) / Double(max($0.total, 1)) }) { downloads() }
        square("swap_horiz", "換源") { change() }
      }
      Button { open(b.durChapterIndex, resume: true) } label: {
        VStack(spacing: 1) {
          Text(tr((started ? "繼續" : "開始") + verb)).fs(15, .bold)
          if started { Text(b.durChapterTitle + (b.type == 2 && b.durChapterPos > 0 ? " · 第 \(b.durChapterPos + 1) 頁" : "")).fs(11).lineLimit(1) }
        }.fg(cs.heroBg.on).padding(.horizontal, 10).frame(maxWidth: .infinity).frame(height: 54).background(cs.heroBg.color, in: RoundedRectangle(cornerRadius: 16)).opacity(total == 0 ? 0.4 : 1)
      }.buttonStyle(.plain).disabled(total == 0)
    }.padding(.horizontal, 16).padding(.vertical, 12).background(cs.bg.color.ignoresSafeArea(edges: .bottom)).overlay(alignment: .top) { Line() }
  }
  private func square(_ i: String, _ t: String, _ c: RGB? = nil, _ progress: Double? = nil, _ f: @escaping () -> Void) -> some View {
    Button(action: f) {
      VStack(spacing: 2) {
        if let progress { Spinner(size: 20, width: 2.5, value: progress) } else { Icon(i, 21) }
        Text(tr(t)).fs(10).lineLimit(1)
      }.fg(c ?? cs.ink).frame(width: 56, height: 54).background(cs.card.color, in: RoundedRectangle(cornerRadius: 16))
    }.buttonStyle(.plain)
  }

  // MARK: 動作

  private func recount() async {
    let b = book
    cached = await Task.detached { ChapterStore.cached(b) }.value
  }

  /// 先上網更新，失敗才用存下來的目錄
  private func load(cache: Bool) async {
    error = nil
    txt = nil
    let b = current, s = app.source(b.origin)
    if cache, chapters == nil, inShelf || b.isLocal { chapters = await Task.detached { ChapterStore.loadToc(b) }.value }
    if let chapters { app.alignWebBook(b, chapters: chapters) }
    warm(current, s)
    await recount()
    if b.isLocal {
      if chapters == nil { error = "本機書籍的檔案不見了，請重新匯入" }
      return
    }
    if !cache { chapters = nil }
    do {
      let t0 = Date()
      let (n, c) = try await BookLoader.update(b, s, on: .detail)
      Perf.add("載入詳情與目錄", t0)
      if c.isEmpty { throw AppError("目錄是空的") }
      var k = n
      k.totalChapters = c.count
      k.lastChapter = c.last?.title ?? ""
      // 原本的連結不是書頁，換成找到的那個
      if k.id != b.id, app.books.contains(where: { $0.id == b.id }) { app.replaceBook(b, k) }
      book = k
      chapters = ChapterPatches.toc(k, c)
      if let chapters { app.alignWebBook(k, chapters: chapters) }
      warm(current, s)
      await Task.detached { ChapterStore.saveToc(k, c) }.value
      if let old = app.books.first(where: { $0.id == k.id }) {
        k.durChapterIndex = old.durChapterIndex
        k.durChapterTitle = old.durChapterTitle
        k.durChapterPos = old.durChapterPos
        k.lastReadTime = old.lastReadTime
        k.group = old.group
        app.updateBook(k)
      }
    } catch is CancellationError {} catch {
      if chapters == nil { chapters = await Task.detached { ChapterStore.loadToc(b) }.value }
      self.error = error.localizedDescription
      txt = (error as? NoChapters)?.txt
    }
  }

  /// 先把要讀的那章抓好，點開始閱讀就能直接看到字
  private func warm(_ b: Book, _ s: BookSource?) {
    if b.type != 0 || b.isLocal { return }
    guard let l = chapters, !l.isEmpty else { return prepareSource(s) }
    let i = min(max(b.durChapterIndex, 0), l.count - 1)
    Task.detached(priority: .utility) { _ = try? await ChapterStore.shared.content(b, s, l, i, on: .reader) }
  }

  private func open(_ i: Int, resume: Bool = false) {
    var b = current
    if !resume, i != b.durChapterIndex {
      b.durChapterIndex = i
      b.durChapterPos = 0
    }
    read(ReaderTarget(book: b, chosen: !resume))
  }
  private func downloads() { downloadSheet(current, chapters ?? [], from: current.durChapterIndex) { Task { await recount() } } }

  private func change() {
    ChangeSourceView.show(current) { p in
      let old = current, on = inShelf
      chapters = nil
      error = nil
      Task {
        do {
          var (n, c) = try await ChangeSource.move(old, to: p, app.source(p.origin))
          if on { app.replaceBook(old, n) } else {
            n.durChapterIndex = 0
            n.durChapterTitle = ""
          }
          book = n
          chapters = c
          await recount()
          app.show("已換到「\(n.originName)」")
        } catch {
          app.show("換源失敗：\(error.localizedDescription)")
          await load(cache: true)
        }
      }
    }
  }

  private func edit() {
    BookEditor.show(current) { b, reset in
      book = b
      app.updateBook(b)
      app.show(reset ? "已還原預設資訊，重新整理中…" : "已儲存書籍資訊")
      if reset { Task { await load(cache: false) } }
    }
  }

  private func export(_ ext: String) {
    let b = current, c = chapters ?? []
    Task {
      let (l, miss) = await BookExport.collect(b, c)
      if l.isEmpty { return app.show("還沒有快取的章節，先快取再匯出") }
      let go: @MainActor () -> Void = {
        Task { @MainActor in
          do {
            let d = try await Task.detached { ext == "epub" ? try BookExport.epub(b, l) : BookExport.txt(b, l) }.value
            Files.save(BookExport.fileName(b, ext), d) { app.show("已匯出") }
          } catch { app.show(error.localizedDescription) }
        }
      }
      if miss > 0 { Dialog.confirm("匯出", "有 \(miss) 章還沒快取，只匯出已快取的 \(l.count) 章？", ok: "匯出") { go() } } else { go() }
    }
  }
}

// MARK: - 換源

struct ChangeSourceView: View {
  @Environment(\.cs) private var cs
  let book: Book
  let pick: (Book) -> Void
  @State private var list: [(Int, Book)] = []
  @State private var done = 0
  @State private var total = 0

  @MainActor static func show(_ b: Book, _ f: @escaping (Book) -> Void) { Sheet.show(0.75) { ChangeSourceView(book: b, pick: f) } }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        Text(tr("換源")).fs(22, .heavy)
        Text("\(done)/\(total)").fg(cs.soft)
        Spacer()
        if done < total { Spinner(size: 18, width: 2) }
      }.padding(EdgeInsets(top: 0, leading: 20, bottom: 8, trailing: 20))
      Line()
      if list.isEmpty, done >= total, total > 0 || done > 0 { EmptyHint(icon: "swap_horiz", title: "沒有找到其他來源") } else {
        ScrollView { LazyVStack(spacing: 0) { ForEach(list, id: \.1.id) { row($0.1); Line(indent: 74) } } }
      }
    }.task { await run() }
  }

  private func row(_ b: Book) -> some View {
    let now = b.origin == book.origin && (book.bookUrl.isEmpty || b.bookUrl == book.bookUrl), a = Aidoku.isAidoku(b.origin)
    let meta = [b.author.trimmed, b.lastChapter.trimmed.isEmpty ? "" : tr("最新：") + b.lastChapter.trimmed].filter { !$0.isEmpty }.joined(separator: " · ")
    return Button { Nav.close { pick(b) } } label: {
      HStack(spacing: 12) {
        BookCover(book: b, width: 46, radius: 5)
        VStack(alignment: .leading, spacing: 4) {
          HStack(spacing: 6) {
            Text(b.name).fs(14, .semibold).lineLimit(1)
            if now { Tag("目前", cs.tint) }
          }
          HStack(spacing: 4) {
            Icon(a ? "extension_outlined" : "source_outlined", 14)
            Text(b.originName.isEmpty ? b.origin : b.originName).fs(13, .medium).lineLimit(1)
            if a { Tag("Aidoku") }
          }.fg(cs.accent)
          if !meta.isEmpty { Text(meta).fs(12).fg(cs.soft).lineLimit(1) }
        }.frame(maxWidth: .infinity, alignment: .leading)
        if now { Icon("check_circle", 20).fg(cs.accent) }
      }.padding(.horizontal, 16).padding(.vertical, 10).contentShape(Rectangle())
    }.buttonStyle(Press()).disabled(now)
  }

  private func run() async {
    if total > 0 { return }
    let b = book, q = b.name.trimmed
    let jobs = sameBookJobs(b)
    total = jobs.count
    if jobs.isEmpty { return done = 0 }
    await withTaskGroup(of: [(Int, Book)].self) { g in
      var next = 0
      func add() {
        guard next < jobs.count else { return }
        let f = jobs[next]
        next += 1
        g.addTask {
          ((try? await f(q)) ?? []).map { (ChangeSource.score(b, $0), $0) }.filter { $0.0 > 0 }
        }
      }
      for _ in 0..<8 { add() }
      for await l in g {
        done += 1
        var have = Set(list.map(\.1.id))
        list = (list + l.filter { have.insert($0.1.id).inserted }).enumerated().sorted { ($1.element.0, $0.offset) < ($0.element.0, $1.offset) }.map(\.element)
        add()
      }
    }
  }
}

// MARK: - 編輯書籍

/// 改過的欄位會鎖定，不被書源蓋掉
struct BookEditor: View {
  @Environment(\.cs) private var cs
  let book: Book
  let done: (Book, Bool) -> Void
  @State private var b: Book
  @State private var url: String

  @MainActor static func show(_ b: Book, _ f: @escaping (Book, Bool) -> Void) { Sheet.show(0.88) { BookEditor(book: b, done: f) } }
  init(book: Book, done: @escaping (Book, Bool) -> Void) {
    self.book = book
    self.done = done
    _b = State(initialValue: book)
    _url = State(initialValue: book.coverUrl.hasPrefix("http") ? book.coverUrl : "")
  }

  var body: some View {
    let local = b.coverUrl.hasPrefix("localfile:")
    VStack(spacing: 0) {
      HStack {
        Button(tr("取消")) { Nav.close() }.buttonStyle(FilledStyle(kind: .text, height: 38))
        Text(tr("編輯書籍")).fs(17, .bold).frame(maxWidth: .infinity)
        Button(tr("儲存"), action: save).buttonStyle(FilledStyle(height: 38))
      }.padding(.horizontal, 12).padding(.bottom, 6)
      Line()
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          HStack(spacing: 14) {
            BookCover(book: b, width: 76, radius: 8).onTapGesture { pickCover() }
            VStack(alignment: .leading, spacing: 4) {
              Text(tr("書籍封面")).fs(15, .bold)
              Text(tr(local ? "已套用本機圖片（支援備份）" : b.coverUrl.isEmpty ? "使用預設線裝封面" : "使用網路圖片封面")).fs(12.5).fg(cs.soft)
              Wrap(spacing: 8, run: 8) {
                Button { CoverFinder.show(b) { d in setCover(d, "jpg") } } label: { IconLabel("travel_explore", "找封面") }.buttonStyle(FilledStyle(kind: .neutral, height: 36))
                Button { pickCover() } label: { IconLabel("photo_library_outlined", "選擇圖片") }.buttonStyle(FilledStyle(kind: .neutral, height: 36))
                if !b.coverUrl.isEmpty { Button(tr("清除")) { b.coverUrl = ""; url = "" }.buttonStyle(FilledStyle(kind: .outline, height: 36)) }
              }.padding(.top, 6)
            }
            Spacer(minLength: 0)
          }.padding(14).background(cs.bg.color, in: RoundedRectangle(cornerRadius: 16))
          Labeled("封面圖片網址") {
            TextField(tr(local ? "已選本機圖片，輸入網址可覆蓋" : "https://..."), text: $url).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
              .onChange(of: url) { t in if !t.trimmed.isEmpty { b.coverUrl = t.trimmed } else if !local { b.coverUrl = "" } }
          }
          Labeled("書名") { TextField("", text: $b.name) }
          Labeled("作者") { TextField("", text: $b.author) }
          Labeled("標籤／分類") { TextField(tr("以逗號分隔，例如：奇幻,連載中"), text: $b.kind) }
          Labeled("書架資料夾") { TextField(tr("留空代表放在書架主頁"), text: $b.group) }
          let folders = AppState.shared.folders
          if !folders.isEmpty {
            Wrap(spacing: 8, run: 6) {
              Chip(text: "無資料夾", on: b.group.trimmed.isEmpty) { b.group = "" }
              ForEach(folders, id: \.self) { f in Chip(text: f, on: b.group.trimmed == f) { b.group = f } }
            }
          }
          if b.shelfKind != .pdf {
            Text(tr("書籍類型")).fs(13, .semibold).fg(cs.soft)
            Wrap { ForEach([(0, "小說"), (2, "漫畫"), (1, "有聲"), (4, "影片")], id: \.0) { v, t in Chip(text: t, on: b.type == v) { b.type = v } } }
          }
          Labeled("簡介") { TextField("", text: $b.intro, axis: .vertical).lineLimit(3...8).fs(14) }
          if !book.isLocal, !book.customFields.isEmpty {
            Button {
              Dialog.confirm("還原書源預設資訊？", "將解除自訂書名、封面、作者與簡介的鎖定，並重新從書源載入原始資料。", ok: "還原") {
                var n = book
                n.customFields = []
                if n.coverUrl.hasPrefix("localfile:custom_cover_") { n.coverUrl = "" }
                Nav.close { done(n, true) }
              }
            } label: { IconLabel("restore", "還原書源預設資訊") }.buttonStyle(FilledStyle(kind: .outline, wide: true))
          }
        }.padding(EdgeInsets(top: 16, leading: 20, bottom: 32, trailing: 20))
      }.scrollDismissesKeyboard(.interactively)
    }
  }

  private func pickCover() {
    Files.pick([.image]) { l in
      guard let u = l.first else { return }
      do { setCover(try Data(contentsOf: u), u.pathExtension) } catch { Overlay.toast("選取圖片失敗：\(error.localizedDescription)") }
    }
  }
  private func setCover(_ d: Data, _ ext: String) {
    do { b.coverUrl = try Backup.saveCover(book, d, ext: ext); url = "" } catch { Overlay.toast("選取圖片失敗：\(error.localizedDescription)") }
  }
  private func save() {
    b.name = b.name.trimmed
    if b.name.isEmpty { return Overlay.toast("書名不能是空的") }
    b.group = b.group.trimmed
    for (k, p) in [("name", \Book.name), ("author", \.author), ("kind", \.kind), ("intro", \.intro), ("coverUrl", \.coverUrl)] as [(String, KeyPath<Book, String>)] where b[keyPath: p] != book[keyPath: p] && !b.customFields.contains(k) { b.customFields.append(k) }
    if b.type != book.type, !b.customFields.contains("type") { b.customFields.append("type") }
    let n = b
    Nav.close { done(n, false) }
  }
}
