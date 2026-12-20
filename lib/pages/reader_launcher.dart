import 'package:flutter/material.dart';

import '../aidoku/aidoku_manager.dart';
import '../engine/analyze_url.dart';
import '../engine/web_book.dart';
import '../models/book.dart';
import '../services/book_cache.dart';
import '../services/chapter_patches.dart';
import '../services/web_reader.dart';
import '../services/webdav.dart';
import '../store.dart';
import '../ui/widgets.dart';
import 'audio_page.dart';
import 'manga_page.dart';
import 'pdf_page.dart';
import '../services/local_book.dart' show pdfBookType;
import '../services/pdf_manga.dart';
import 'reader/reader_page.dart';
import 'video_page.dart';

/// 取得目錄：先上網抓，失敗時用離線快取；成功就更新快取，並自動合併使用者插入的自訂章節。
/// 回傳 (目錄, 詳情頁回應)。
Future<(List<BookChapter>, StrResponse?)> loadToc(Book book,
    {bool preferCache = false}) async {
  final (rawToc, info) = await _loadRawToc(book, preferCache: preferCache);
  final merged = await ChapterPatchStore.instance.mergeToc(book, rawToc);
  return (merged, info);
}

Future<(List<BookChapter>, StrResponse?)> _loadRawToc(Book book,
    {bool preferCache = false}) async {
  if (book.origin.startsWith(aidokuOriginPrefix)) {
    if (preferCache) {
      final cached = await BookCache.loadToc(book);
      if (cached != null && cached.isNotEmpty) return (cached, null);
    }
    try {
      final toc = await AidokuManager.instance.toc(book);
      if (toc.isNotEmpty) await BookCache.saveToc(book, toc);
      if (AppStore.instance.inShelf(book)) AppStore.instance.saveShelf();
      return (toc, null);
    } catch (e) {
      final cached = await BookCache.loadToc(book);
      if (cached != null && cached.isNotEmpty) return (cached, null);
      rethrow;
    }
  }
  if (book.origin == 'local') {
    final cached = await BookCache.loadToc(book);
    if (cached == null || cached.isEmpty) throw Exception('本機書籍的檔案不見了，請重新匯入');
    return (cached, null);
  }
  if (isWebBook(book)) {
    final cached = await BookCache.loadToc(book);
    if (preferCache || book.tocUrl.isEmpty) {
      if (cached != null && cached.isNotEmpty) return (cached, null);
      if (book.tocUrl.isEmpty) throw Exception('這本網頁書的目錄不見了，請從瀏覽器重新加入');
    }
    try {
      final toc = await WebReader.tocFrom(book.tocUrl);
      if (toc.isNotEmpty) {
        book.totalChapters = toc.length;
        book.lastChapter = toc.last.title;
        await BookCache.saveToc(book, toc);
        return (toc, null);
      }
    } catch (_) {}
    if (cached != null && cached.isNotEmpty) return (cached, null);
    throw Exception('抓不到目錄');
  }
  final source = AppStore.instance.sourceOf(book.origin);
  if (preferCache) {
    final cached = await BookCache.loadToc(book);
    if (cached != null && cached.isNotEmpty) return (cached, null);
  }
  if (source == null) {
    final cached = await BookCache.loadToc(book);
    if (cached != null && cached.isNotEmpty) return (cached, null);
    throw Exception('找不到書源：${book.originName}');
  }
  try {
    final wb = WebBook(source);
    final info = await wb.getBookInfo(book);
    final toc = await wb.getToc(book, preloaded: info);
    if (toc.isNotEmpty) {
      book.totalChapters = toc.length;
      book.lastChapter = toc.last.title;
      await BookCache.saveToc(book, toc);
    }
    return (toc, info);
  } catch (e) {
    final cached = await BookCache.loadToc(book);
    if (cached != null && cached.isNotEmpty) return (cached, null);
    rethrow;
  }
}

/// 依書的類型開啟閱讀器
Future<void> openReader(
    BuildContext context, Book book, List<BookChapter> chapters, int index) {
  final i = index.clamp(0, chapters.isEmpty ? 0 : chapters.length - 1);
  final Widget page = switch (book.type) {
    1 => AudioPage(book: book, chapters: chapters, index: i),
    2 => MangaPage(book: book, chapters: chapters, index: i),
    4 => VideoPage(book: book, chapters: chapters, index: i),
    pdfBookType => PdfModeStore.isMangaMode(book.bookUrl)
        ? MangaPage(
            book: book,
            chapters: chapters.isNotEmpty
                ? chapters
                : [BookChapter(book.name, 'local://pdf', 0)],
            index: 0,
          )
        : PdfPage(book: book),
    _ => ReaderPage(book: book, chapters: chapters, index: i),
  };
  return Navigator.push(context, MaterialPageRoute(builder: (_) => page)).then((_) {
    if (context.mounted) askAddToShelf(context, book);
  });
}

/// 在閱讀頁上方按鈕自己移出書架的書：退出時就不再問要不要加入
final removedInReader = <String>{};

/// 讀完一本不在書架上的書（從搜尋、發現、瀏覽器打開的）時，問要不要加入書架
Future<void> askAddToShelf(BuildContext context, Book book) async {
  final store = AppStore.instance;
  if (removedInReader.remove(book.bookUrl)) return;
  if (store.inShelf(book) || book.origin == 'local' || !store.getB('askAddToShelf')) return;
  var never = false;
  final r = await showDialog<String>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, set) => AlertDialog(
        title: const Text('加入書架？'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('《${book.name}》還不在書架上。'),
          const SizedBox(height: 8),
          InkWell(
            onTap: () => set(() => never = !never),
            child: Row(children: [
              Checkbox(value: never, onChanged: (v) => set(() => never = v ?? false)),
              const Text('以後不要再問'),
            ]),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, never ? 'never' : null), child: const Text('不用')),
          FilledButton(onPressed: () => Navigator.pop(c, 'add'), child: const Text('加入書架')),
        ],
      ),
    ),
  );
  if (r == 'never') {
    await store.set('askAddToShelf', false);
    if (context.mounted) toast(context, '之後不再詢問');
  } else if (r == 'add') {
    book.lastReadTime = DateTime.now().millisecondsSinceEpoch;
    await store.addToShelf(book);
    if (context.mounted) toast(context, '已加入書架《${book.name}》');
  }
}

/// 從書架直接繼續閱讀（目錄優先用快取，開得比較快）
Future<void> continueReading(BuildContext context, Book book) async {
  final nav = Navigator.of(context);
  showDialog(
    context: context,
    barrierDismissible: false,
    builder: (_) => const Center(child: CircularProgressIndicator()),
  );
  try {
    // WebDAV 上有較新的進度就套用
    if (AppStore.instance.getB('syncProgress')) {
      try {
        if (await WebDav.fromSettings()?.pullProgress(book) == true) {
          AppStore.instance.saveShelf();
        }
      } catch (_) {}
    }
    final (toc, _) = await loadToc(book, preferCache: true);
    nav.pop();
    if (toc.isEmpty) throw Exception('目錄是空的');
    if (context.mounted) {
      await openReader(context, book, toc, book.durChapterIndex);
    }
  } catch (e) {
    nav.pop();
    if (context.mounted) toast(context, '開啟失敗：$e');
  }
}

String _norm(String t) =>
    t.replaceAll(RegExp(r'[\s\p{P}]', unicode: true), '').toLowerCase();

/// 換源：取得新來源的詳情與目錄，依章名對應目前進度，並取代書架上的舊書。
Future<(Book, List<BookChapter>)> switchSource(Book old, Book picked) async {
  final neu = picked.copy()
    ..durChapterIndex = old.durChapterIndex
    ..durChapterTitle = old.durChapterTitle
    ..lastReadTime = old.lastReadTime;
  if (neu.coverUrl.isEmpty) neu.coverUrl = old.coverUrl;
  if (neu.intro.isEmpty) neu.intro = old.intro;
  await ChapterPatchStore.instance.migrateBook(old, neu);
  final (toc, _) = await loadToc(neu);
  if (toc.isEmpty) throw Exception('新書源的目錄是空的');
  // 依章名找對應章節，找不到就用相同序號
  final target = _norm(old.durChapterTitle);
  var idx =
      target.isEmpty ? -1 : toc.indexWhere((c) => _norm(c.title) == target);
  if (idx < 0 && target.isNotEmpty) {
    final num = RegExp(r'第?[\d零一二三四五六七八九十百千萬两]+[章节節回話话]')
        .firstMatch(old.durChapterTitle)
        ?.group(0);
    if (num != null) idx = toc.indexWhere((c) => c.title.contains(num));
    if (idx < 0) {
      final digits = RegExp(r'\d+').firstMatch(old.durChapterTitle)?.group(0);
      if (digits != null) {
        idx = toc.indexWhere((c) => RegExp(r'\d+').firstMatch(c.title)?.group(0) == digits);
      }
    }
  }
  if (idx < 0) idx = old.durChapterIndex.clamp(0, toc.length - 1);
  neu.durChapterIndex = idx;
  neu.durChapterTitle = toc[idx].title;
  neu.durChapterPos = idx == old.durChapterIndex ? old.durChapterPos : 0;
  await AppStore.instance.replaceBook(old, neu);
  return (neu, toc);
}
