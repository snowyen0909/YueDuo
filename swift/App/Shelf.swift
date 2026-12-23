import SwiftUI
import UniformTypeIdentifiers

struct Folder: Hashable { let name: String }

struct ShelfView: View {
  @EnvironmentObject var app: AppState
  @AppStorage("shelfGrid") private var grid = true
  @State private var kind: Book.Kind?
  @State private var importing = false
  @State private var busy = false
  @State private var backup = false
  @State private var path = NavigationPath()

  private var kinds: [Book.Kind] {
    let have = Set(app.books.map(\.shelfKind))
    return Book.Kind.allCases.filter(have.contains)
  }

  var body: some View {
    NavigationStack(path: $path) {
      Group {
        if app.books.isEmpty {
          VStack(spacing: 14) {
            Image(systemName: "books.vertical").font(.largeTitle).foregroundStyle(.secondary)
            Text("書架是空的").foregroundStyle(.secondary)
            Button("還原閱多的備份") { backup = true }.buttonStyle(.borderedProminent)
            Button("匯入 EPUB") { importing = true }.buttonStyle(.bordered)
          }
        } else {
          ScrollView {
            if kinds.count > 1 { filter }
            if let kind {
              BookGrid(folders: [], books: app.books.filter { $0.shelfKind == kind }, grid: grid, path: $path)
            } else {
              BookGrid(folders: app.folders, books: app.books.filter(\.group.isEmpty), grid: grid, path: $path)
            }
          }
          .refreshable { await app.checkUpdates() }
        }
      }
      .navigationTitle("書架")
      .toolbar {
        ToolbarItemGroup(placement: .navigationBarTrailing) {
          if busy || app.checking { ProgressView() }
          Menu {
            Button { importing = true } label: { Label("匯入 EPUB", systemImage: "plus") }
            Button { Task { await app.checkUpdates() } } label: { Label("檢查更新", systemImage: "arrow.clockwise") }
            Button { grid.toggle() } label: { Label(grid ? "改成清單" : "改成書封", systemImage: grid ? "list.bullet" : "square.grid.2x2") }
            Button { backup = true } label: { Label("備份與同步", systemImage: "externaldrive") }
          } label: { Image(systemName: "ellipsis.circle") }
        }
      }
      .fileImporter(isPresented: $importing, allowedContentTypes: [.epub], allowsMultipleSelection: true) { r in
        guard case .success(let l) = r else { return }
        busy = true
        Task {
          for u in l { await app.importEPUB(u) }
          busy = false
        }
      }
      .sheet(isPresented: $backup) { BackupView() }
      .navigationDestination(for: Folder.self) { FolderView(folder: $0, grid: grid, path: $path) }
      .navigationDestination(for: Book.self) { DetailView(book: $0) }
    }
  }

  private var filter: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 8) {
        chip("全部 \(app.books.count)", nil)
        ForEach(kinds, id: \.self) { chip($0.rawValue, $0) }
      }.padding(.horizontal, 16).padding(.top, 4)
    }
  }
  private func chip(_ t: String, _ k: Book.Kind?) -> some View {
    Button { kind = k } label: {
      Text(t).font(.footnote.weight(kind == k ? .semibold : .regular)).padding(.horizontal, 14).padding(.vertical, 8)
        .background(kind == k ? Color.primary : Color(.secondarySystemFill), in: Capsule())
        .foregroundStyle(kind == k ? Color(.systemBackground) : Color.primary)
    }.buttonStyle(.plain)
  }
}

struct FolderView: View {
  let folder: Folder
  let grid: Bool
  @Binding var path: NavigationPath
  @EnvironmentObject var app: AppState
  @Environment(\.dismiss) private var dismiss
  @State private var renaming = false
  @State private var name = ""

  var body: some View {
    ScrollView { BookGrid(folders: [], books: app.books.filter { $0.group == folder.name }, grid: grid, path: $path) }
      .navigationTitle(folder.name).navigationBarTitleDisplayMode(.inline)
      .toolbar {
        Menu {
          Button("重新命名") {
            name = folder.name
            renaming = true
          }
          Button("解散資料夾") {
            app.renameFolder(folder.name, to: "")
            dismiss()
          }
        } label: { Image(systemName: "ellipsis.circle") }
      }
      .alert("資料夾名稱", isPresented: $renaming) {
        TextField("名稱", text: $name)
        Button("儲存") {
          if name.trimmed.isEmpty { return }
          app.renameFolder(folder.name, to: name.trimmed)
          dismiss()
        }
        Button("取消", role: .cancel) {}
      }
  }
}

/// 書架與資料夾共用的書籍排列
struct BookGrid: View {
  let folders: [String]
  let books: [Book]
  let grid: Bool
  @Binding var path: NavigationPath
  @EnvironmentObject var app: AppState
  @State private var reading: ReaderTarget?
  @State private var newFolderFor: Book?
  @State private var folderName = ""
  @State private var relink = false
  @State private var removing: Book?

  var body: some View {
    Group {
      if grid {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 100, maximum: 150), spacing: 16)], spacing: 18) {
          ForEach(folders, id: \.self) { f in
            NavigationLink(value: Folder(name: f)) { folderTile(f) }.buttonStyle(.plain)
          }
          ForEach(books) { b in
            Button { open(b) } label: { tile(b) }.buttonStyle(.plain).contextMenu { menu(b) }
          }
        }.padding(16)
      } else {
        LazyVStack(spacing: 0) {
          ForEach(folders, id: \.self) { f in
            NavigationLink(value: Folder(name: f)) {
              HStack(spacing: 12) {
                Image(systemName: "folder").frame(width: 48)
                Text(f).lineLimit(1)
                Spacer()
                Text("\(app.books.filter { $0.group == f }.count)").foregroundStyle(.secondary)
              }.padding(.horizontal, 16).padding(.vertical, 14).contentShape(Rectangle())
            }.buttonStyle(.plain)
          }
          ForEach(books) { b in
            Button { open(b) } label: { row(b) }.buttonStyle(.plain).contextMenu { menu(b) }
          }
        }
      }
    }
    .fullScreenCover(item: $reading) { ReaderScreen(target: $0) }
    .alert("新資料夾", isPresented: Binding(get: { newFolderFor != nil }, set: { if !$0 { newFolderFor = nil } })) {
      TextField("名稱", text: $folderName)
      Button("建立") { if let b = newFolderFor, !folderName.trimmed.isEmpty { app.move([b.id], to: folderName.trimmed) } }
      Button("取消", role: .cancel) {}
    }
    .alert("把這本書移出書架？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { b in
      Button("移出", role: .destructive) { app.removeBook(b) }
      Button("取消", role: .cancel) {}
    } message: { Text($0.name) }
    .fileImporter(isPresented: $relink, allowedContentTypes: [.epub]) { r in
      if case .success(let u) = r { Task { await app.importEPUB(u) } }
    }
  }

  private func open(_ b: Book) {
    if b.origin.hasPrefix("aidoku:") || b.shelfKind == .pdf || (b.isLocal && !b.bookUrl.lowercased().hasSuffix(".epub")) {
      return app.show("這種內容試驗版還不能開")
    }
    if ChapterStore.missingFile(b) {
      app.show("重新選這本書的 EPUB，會接回原本的進度")
      relink = true
      return
    }
    reading = ReaderTarget(book: b)
  }

  private func tile(_ b: Book) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      CoverView(book: b).overlay(alignment: .topTrailing) { badge(b) }
        .overlay(alignment: .bottomLeading) { if b.isLocal, ChapterStore.missingFile(b) { tag("缺檔案") } }
      Text(b.name).font(.footnote.weight(.medium)).lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
      Text(progress(b)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
    }
  }

  private func row(_ b: Book) -> some View {
    HStack(spacing: 12) {
      CoverView(book: b).frame(width: 48)
      VStack(alignment: .leading, spacing: 4) {
        Text(b.name).font(.body.weight(.medium)).lineLimit(1)
        Text([b.author, progress(b)].filter { !$0.isEmpty }.joined(separator: "・")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        if !b.lastChapter.isEmpty { Text("最新：\(b.lastChapter)").font(.caption).foregroundStyle(.secondary).lineLimit(1) }
      }
      Spacer()
      badge(b)
    }.padding(.horizontal, 16).padding(.vertical, 8).contentShape(Rectangle())
  }

  private func progress(_ b: Book) -> String {
    b.lastReadTime == 0 ? "未讀" : b.totalChapters > 0 ? "\(min(b.durChapterIndex + 1, b.totalChapters))/\(b.totalChapters) 章" : b.durChapterTitle
  }

  @ViewBuilder private func badge(_ b: Book) -> some View {
    if let n = app.newChapters[b.id], n > 0 {
      Text("+\(n)").font(.caption2.bold()).foregroundStyle(.white).padding(.horizontal, 6).padding(.vertical, 2).background(.red, in: Capsule()).padding(4)
    }
  }
  private func tag(_ t: String) -> some View {
    Text(t).font(.caption2).foregroundStyle(.white).padding(.horizontal, 6).padding(.vertical, 3).background(.black.opacity(0.6), in: Capsule()).padding(4)
  }

  private func folderTile(_ f: String) -> some View {
    let l = app.books.filter { $0.group == f }
    return VStack(alignment: .leading, spacing: 6) {
      RoundedRectangle(cornerRadius: 8).fill(Color(.secondarySystemFill)).aspectRatio(0.72, contentMode: .fit)
        .overlay {
          LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible())], spacing: 6) { ForEach(l.prefix(4)) { CoverView(book: $0) } }.padding(8)
        }
      Text(f).font(.footnote.weight(.medium)).lineLimit(2, reservesSpace: true)
      Text("\(l.count) 本").font(.caption2).foregroundStyle(.secondary)
    }
  }

  @ViewBuilder private func menu(_ b: Book) -> some View {
    if !b.isLocal { Button { path.append(b) } label: { Label("書籍詳情", systemImage: "info.circle") } }
    Button { app.moveToTop(b) } label: { Label("移到最前面", systemImage: "arrow.up.to.line") }
    Menu {
      ForEach(app.folders.filter { $0 != b.group }, id: \.self) { f in Button(f) { app.move([b.id], to: f) } }
      Button("新資料夾…") {
        folderName = ""
        newFolderFor = b
      }
    } label: { Label("移到資料夾", systemImage: "folder") }
    if !b.group.isEmpty { Button { app.move([b.id], to: "") } label: { Label("移出「\(b.group)」", systemImage: "tray.and.arrow.up") } }
    if !b.isLocal {
      Button {
        Task {
          await ChapterStore.shared.clear(b)
          app.show("已清除下載的章節")
        }
      } label: { Label("清除下載的章節", systemImage: "trash.slash") }
    }
    Button(role: .destructive) { removing = b } label: { Label("移出書架", systemImage: "trash") }
  }
}

// MARK: - 備份與同步

struct ZipDocument: FileDocument {
  static var readableContentTypes: [UTType] { [.zip] }
  let data: Data
  init(_ d: Data) { data = d }
  init(configuration c: ReadConfiguration) throws { data = c.file.regularFileContents ?? Data() }
  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct BackupView: View {
  @EnvironmentObject var app: AppState
  @Environment(\.dismiss) private var dismiss
  @State private var picking = false
  @State private var saving = false
  @State private var doc: ZipDocument?
  @State private var busy = ""
  @State private var message = ""
  @State private var url = Backup.setting("webdavUrl")
  @State private var user = Backup.setting("webdavUser")
  @State private var pass = Backup.setting("webdavPass")
  @State private var sync = AppState.syncOn

  var body: some View {
    NavigationStack {
      Form {
        Section("檔案") {
          Button("還原備份檔") { picking = true }
          Button("匯出備份檔") {
            work("正在產生備份…") {
              doc = ZipDocument(try await app.backupData())
              saving = true
              return ""
            }
          }
        }
        Section {
          TextField("網址", text: $url).keyboardType(.URL)
          TextField("帳號", text: $user)
          SecureField("密碼", text: $pass)
          Button("儲存並測試") { work("連線中…") { try await dav().check(); return "連線成功" } }
          Toggle("同步閱讀進度", isOn: $sync).onChange(of: sync) { Backup.set("syncProgress", $0) }
          Button("還原正式版的雲端備份") { work("下載中…") { try await app.restore(try await dav().restore(own: false)) } }
          Button("還原試驗版的雲端備份") { work("下載中…") { try await app.restore(try await dav().restore(own: true)) } }
          Button("備份到雲端") { work("上傳中…") { try await dav().backup(try await app.backupData()); return "已備份到雲端" } }
        } header: { Text("WebDAV") } footer: { Text("試驗版存成另一個檔案，不會蓋掉正式版的備份。") }
        .textInputAutocapitalization(.never).autocorrectionDisabled()
      }
      .disabled(!busy.isEmpty)
      .overlay {
        if !busy.isEmpty { VStack(spacing: 10) { ProgressView(); Text(busy).font(.callout) }.padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16)) }
      }
      .navigationTitle("備份與同步").navigationBarTitleDisplayMode(.inline)
      .toolbar { Button("完成") { dismiss() } }
      .fileImporter(isPresented: $picking, allowedContentTypes: [.zip, .json]) { r in
        guard case .success(let u) = r else { return }
        work("還原中…") {
          let ok = u.startAccessingSecurityScopedResource()
          defer { if ok { u.stopAccessingSecurityScopedResource() } }
          let d = try await Task.detached { try Data(contentsOf: u) }.value
          return try await app.restore(d)
        }
      }
      .fileExporter(isPresented: $saving, document: doc, contentType: .zip, defaultFilename: Backup.fileName) { r in
        if case .success = r { app.show("已匯出備份") }
        doc = nil
      }
      .alert(message, isPresented: Binding(get: { !message.isEmpty }, set: { if !$0 { message = "" } })) { Button("好") {} }
    }
  }

  private func dav() throws -> WebDAV {
    Backup.set("webdavUrl", url.trimmed)
    Backup.set("webdavUser", user.trimmed)
    Backup.set("webdavPass", pass)
    guard let d = WebDAV.saved else { throw AppError("網址要以 https:// 開頭") }
    return d
  }

  private func work(_ t: String, _ f: @escaping () async throws -> String) {
    busy = t
    Task {
      do {
        message = try await f()
        // 備份裡可能帶了 WebDAV 帳號
        url = Backup.setting("webdavUrl")
        user = Backup.setting("webdavUser")
        pass = Backup.setting("webdavPass")
        sync = AppState.syncOn
      } catch { message = error.localizedDescription }
      busy = ""
    }
  }
}
