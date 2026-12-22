import 'dart:async';

import 'package:flutter/material.dart';

import '../aidoku/aidoku_manager.dart';
import '../engine/analyze_url.dart';
import '../engine/web_book.dart';
import '../models/book.dart';
import '../services/book_cache.dart';
import '../services/chapter_loader.dart';
import '../services/chapter_patches.dart';
import '../services/web_reader.dart';
import '../services/webdav.dart';
import '../store.dart';
import '../ui/book_open_route.dart';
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

/// 依書的類型開啟閱讀器。
/// [cover] 是書架上被點的那張封面的位置：有給、而且設定開著「開書動畫」時，用封面翻開的動畫進場。
/// [anchors] 用來在返回時重新找封面位置（書架可能已重新排序）。
Future<void> openReader(
    BuildContext context, Book book, List<BookChapter> chapters, int index,
    {Rect? cover, List<BuildContext> anchors = const []}) async {
  final i = index.clamp(0, chapters.isEmpty ? 0 : chapters.length - 1);
  final isNovel = !const {1, 2, 4, pdfBookType}.contains(book.type);
  // 小說：本機已有（快取／記憶體／匯入）的正文先讀好再進場，第一幀就能排好版，不會進場途中才跳出內容
  String? initialContent;
  if (isNovel && chapters.isNotEmpty) {
    try {
      initialContent = await ChapterLoader.loadLocal(book, chapters, i)
          .timeout(const Duration(milliseconds: 700), onTimeout: () => null);
    } catch (_) {}
    if (!context.mounted) return;
  }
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
    _ => ReaderPage(book: book, chapters: chapters, index: i, initialContent: initialContent),
  };
  final animate = cover != null &&
      !cover.isEmpty &&
      book.type != 1 &&
      book.type != 4 &&
      AppStore.instance.getB('bookOpenAnim') &&
      !MediaQuery.of(context).disableAnimations;
  final Route<void> route = animate
      ? BookOpenRoute<void>(builder: (_) => page, book: book, from: cover, anchors: anchors)
      : MaterialPageRoute<void>(builder: (_) => page);
  await Navigator.push(context, route);
  if (context.mounted) askAddToShelf(context, book);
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

/// 正在從書架開書（避免連點開兩次）
bool _opening = false;

/// 從書架直接繼續閱讀（目錄優先用快取，開得比較快）
Future<void> continueReading(BuildContext context, Book book) async {
  if (_opening) return;
  _opening = true;
  final nav = Navigator.of(context);
  // 被點的封面位置（開書動畫用）；返回時先找同一張卡片，找不到再找整個書架
  final cover = findCoverRect(context, book.bookUrl);
  final anchors = <BuildContext>[
    context,
    if (Scaffold.maybeOf(context)?.context case final c?) c,
  ];
  // 載入超過 0.3 秒才顯示轉圈，快取開書時不會閃一下對話框
  var spinner = false;
  final spinTimer = Timer(const Duration(milliseconds: 300), () {
    if (!context.mounted) return;
    spinner = true;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );
  });
  void hideSpinner() {
    spinTimer.cancel();
    if (spinner) {
      spinner = false;
      nav.pop();
    }
  }

  try {
    // WebDAV 進度和目錄同時進行；雲端最多等 1.5 秒，網路慢也不會卡住開書
    Future<void>? pull;
    final dav = AppStore.instance.getB('syncProgress') ? WebDav.fromSettings() : null;
    if (dav != null) {
      pull = dav.pullProgress(book).then((changed) {
        if (changed) AppStore.instance.saveShelf();
      }).catchError((_) {});
    }
    final tocFuture = loadToc(book, preferCache: true);
    // 等雲端進度時目錄可能先失敗：先掛上處理，錯誤留到下面 await 時再丟出
    unawaited(tocFuture.then((_) {}, onError: (_) {}));
    if (pull != null) await pull.timeout(const Duration(milliseconds: 1500), onTimeout: () {});
    final (toc, _) = await tocFuture;
    if (toc.isEmpty) throw Exception('目錄是空的');
    if (!context.mounted) {
      hideSpinner();
      return;
    }
    // 正文預讀（openReader 內）也算在轉圈時間裡；進場前把轉圈收掉
    final open = openReader(context, book, toc, book.durChapterIndex, cover: cover, anchors: anchors);
    // openReader 先讀本機正文（很快）才 push；在那之前收掉轉圈，避免蓋在閱讀頁上
    hideSpinner();
    _opening = false;
    await open;
  } catch (e) {
    hideSpinner();
    if (context.mounted) toast(context, '開啟失敗：$e');
  } finally {
    _opening = false;
  }
}

String _norm(String t) =>
    t.replaceAll(RegExp(r'[\s\p{P}]', unicode: true), '').toLowerCase();

/// 換源：取得新來源的詳情與目錄，依章名對應目前進度，並取代書架上的舊書。
Future<(Book, List<BookChapter>)> switchSource(Book old, Book picked) async {
  final neu = picked.copy()
    ..durChapterIndex = old.durChapterIndex
    ..durChapterTitle = old.durChapterTitle
    ..lastReadTime = old.lastReadTime
    ..group = old.group
    ..customFields = Set<String>.from(old.customFields);
  if (old.isCustom('name')) neu.name = old.name;
  if (old.isCustom('author')) neu.author = old.author;
  if (old.isCustom('kind')) neu.kind = old.kind;
  if (old.isCustom('type')) neu.type = old.type;
  if (old.isCustom('coverUrl')) {
    await BookCache.migrateCustomCover(old, neu);
    neu.coverUrl = old.coverUrl;
  } else if (neu.coverUrl.isEmpty) {
    neu.coverUrl = old.coverUrl;
  }
  if (old.isCustom('intro')) {
    neu.intro = old.intro;
  } else if (neu.intro.isEmpty) {
    neu.intro = old.intro;
  }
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
