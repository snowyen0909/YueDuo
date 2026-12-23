import PDFKit
import SwiftUI

/// PDF 文件模式：可縮放、捲動，記住讀到哪；右上角可改用漫畫閱讀器
struct PDFScreen: View {
  @Environment(\.cs) private var cs
  let book: Book
  let manga: () -> Void
  @StateObject private var holder = Holder()

  @MainActor final class Holder: ObservableObject {
    let view = PDFView()
    var page: Int { view.currentPage.flatMap { view.document?.index(for: $0) } ?? 0 }
  }

  static func isManga(_ b: Book) -> Bool { Prefs.shared.map("pdfMangaMode")[b.bookUrl] as? Bool ?? false }
  static func setManga(_ b: Book, _ on: Bool) {
    var m = Prefs.shared.map("pdfMangaMode")
    m[b.bookUrl] = on
    Prefs.shared.set("pdfMangaMode", m)
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        IconButton("arrow_back_ios_new", "返回", size: 20) {
          save()
          ReadingStats.shared.stop()
          closeReader(book)
        }
        Text(book.name).fs(18, .heavy).lineLimit(1).padding(.leading, 4)
        Spacer(minLength: 8)
        IconButton("auto_stories_outlined", "切換為漫畫模式") {
          Self.setManga(book, true)
          manga()
        }
      }.padding(.horizontal, 6).frame(height: 56)
      Pdf(view: holder.view, url: LocalBook.pdfURL(book), start: book.durChapterPos)
    }
    .background(cs.bg.color.ignoresSafeArea())
    .onAppear {
      ReadingStats.shared.start(book)
      Nav.onSwipe {
        save()
        ReadingStats.shared.stop()
        askAddToShelf(book)
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: .PDFViewPageChanged)) { _ in
      ReadingStats.shared.page()
      save()
    }
  }
  private func save() {
    var b = book
    b.durChapterIndex = 0
    b.durChapterPos = holder.page
    b.durChapterTitle = "第 \(holder.page + 1) 頁"
    b.totalChapters = 1
    b.lastReadTime = Date().timeIntervalSince1970 * 1000
    AppState.shared.saveProgress(b)
  }

  private struct Pdf: UIViewRepresentable {
    let view: PDFView, url: URL, start: Int
    func makeUIView(context: Context) -> PDFView {
      view.document = PDFDocument(url: url)
      view.autoScales = true
      view.displayMode = .singlePageContinuous
      view.backgroundColor = .clear
      if let p = view.document?.page(at: start) { DispatchQueue.main.async { view.go(to: p) } }
      return view
    }
    func updateUIView(_ v: PDFView, context: Context) {}
  }
}
