import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../aidoku/aidoku_manager.dart';
import '../engine/web_book.dart';
import '../models/book.dart';
import 'web_reader.dart';
import '../models/book_source.dart';
import 'chapter_patches.dart';
import 'notifier.dart';

/// 快取檔名用的雜湊
String md5Key(String s) => md5.convert(utf8.encode(s)).toString();

/// 離線快取：每本書一個資料夾，存目錄（toc.json）與各章內容（`md5(章節網址).txt`）。
class BookCache {
  static Directory? _root;

  static Future<Directory> root() async {
    final r = _root;
    if (r != null) return r;
    final base = await getApplicationSupportDirectory();
    final d = Directory('${base.path}/book_cache');
    await d.create(recursive: true);
    return _root = d;
  }

  static String? localRootPath;

  /// 本機書籍放在另一個資料夾，清除快取時不會被刪掉
  static Future<Directory> localRoot() async {
    final p = localRootPath;
    if (p != null) return Directory(p);
    final base = await getApplicationSupportDirectory();
    final d = Directory('${base.path}/local_books');
    await d.create(recursive: true);
    localRootPath = d.path;
    return d;
  }

  /// 本機書籍檔案（例如封面）的實際路徑；需先呼叫過 [localRoot]
  static String? localFile(Book b, String name) {
    final r = localRootPath;
    return r == null ? null : '$r/${md5Key(b.bookUrl)}/$name';
  }

  /// 儲存使用者自訂的書籍封面到本機持久區（不受「清除離線快取」影響），回傳 `localfile:...`
  static Future<String> saveCustomCover(Book b, Uint8List bytes, {String ext = 'jpg'}) async {
    final r = await localRoot();
    final dir = Directory('${r.path}/${md5Key(b.bookUrl)}');
    await dir.create(recursive: true);
    // 清掉該書先前的自訂封面檔，避免殘留垃圾檔案
    try {
      await for (final entity in dir.list()) {
        if (entity is File && entity.uri.pathSegments.last.startsWith('custom_cover_')) {
          await entity.delete();
        }
      }
    } catch (_) {}
    final safeExt = ext.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    final name = 'custom_cover_${DateTime.now().millisecondsSinceEpoch}.${safeExt.isEmpty ? 'jpg' : safeExt}';
    await File('${dir.path}/$name').writeAsBytes(bytes, flush: true);
    return 'localfile:$name';
  }

  /// 換源時把舊書的自訂本機封面複製到新書資料夾
  static Future<void> migrateCustomCover(Book oldBook, Book newBook) async {
    if (!oldBook.coverUrl.startsWith('localfile:custom_cover_')) return;
    try {
      final r = await localRoot();
      final name = oldBook.coverUrl.substring(10);
      final src = File('${r.path}/${md5Key(oldBook.bookUrl)}/$name');
      if (!await src.exists()) return;
      final dstDir = Directory('${r.path}/${md5Key(newBook.bookUrl)}');
      await dstDir.create(recursive: true);
      await src.copy('${dstDir.path}/$name');
    } catch (_) {}
  }

  /// 匯出所有書籍的自訂本機封面（供完整備份 ZIP 打包）
  static Future<Map<String, Uint8List>> exportCustomCovers() async {
    final out = <String, Uint8List>{};
    try {
      final r = await localRoot();
      if (!await r.exists()) return out;
      await for (final dir in r.list()) {
        if (dir is! Directory) continue;
        final hash = dir.uri.pathSegments.where((s) => s.isNotEmpty).last;
        await for (final f in dir.list()) {
          if (f is! File) continue;
          final name = f.uri.pathSegments.last;
          if (!name.startsWith('custom_cover_')) continue;
          out['custom_covers/$hash/$name'] = await f.readAsBytes();
        }
      }
    } catch (_) {}
    return out;
  }

  /// 還原完整備份 ZIP 內的自訂本機封面
  static Future<void> importCustomCovers(Map<String, Uint8List> files) async {
    if (files.isEmpty) return;
    final r = await localRoot();
    for (final e in files.entries) {
      final parts = e.key.replaceAll('\\', '/').split('/');
      if (parts.length != 3 || parts[0] != 'custom_covers') continue;
      final hash = parts[1], name = parts[2];
      if (hash.isEmpty || !name.startsWith('custom_cover_') || hash.contains('..') || name.contains('..')) continue;
      final dir = Directory('${r.path}/$hash');
      await dir.create(recursive: true);
      await File('${dir.path}/$name').writeAsBytes(e.value, flush: true);
    }
  }

  static Future<Directory> dirOf(Book b) => _dir(b);

  static Future<Directory> _dir(Book b) async {
    final r = b.origin == 'local' ? await localRoot() : await root();
    final d = Directory('${r.path}/${md5Key(b.bookUrl)}');
    await d.create(recursive: true);
    return d;
  }

  static Future<void> saveToc(Book b, List<BookChapter> chapters) async {
    try {
      final f = File('${(await _dir(b)).path}/toc.json');
      await f
          .writeAsString(jsonEncode(chapters.map((c) => c.toJson()).toList()));
    } catch (_) {}
  }

  static Future<List<BookChapter>?> loadToc(Book b) async {
    try {
      final f = File('${(await _dir(b)).path}/toc.json');
      if (!await f.exists()) return null;
      final text = await f.readAsString();
      // 上千章的目錄在主執行緒解析會卡一下：大檔改到背景 Isolate 解析
      if (text.length > 64 * 1024) return await compute(_parseToc, text);
      return _parseToc(text);
    } catch (_) {
      return null;
    }
  }

  static List<BookChapter> _parseToc(String text) {
    final list = jsonDecode(text) as List;
    return [
      for (var i = 0; i < list.length; i++) BookChapter.fromJson(list[i] as Map, i)
    ];
  }

  static Future<String?> getContent(Book b, BookChapter c) async {
    try {
      final f = File('${(await _dir(b)).path}/${md5Key(c.url)}.txt');
      if (await f.exists()) return await f.readAsString();
    } catch (_) {}
    return null;
  }

  static Future<void> putContent(Book b, BookChapter c, String text) async {
    if (text.trim().isEmpty) return;
    try {
      await File('${(await _dir(b)).path}/${md5Key(c.url)}.txt')
          .writeAsString(text);
    } catch (_) {}
  }

  /// 已快取的章節網址（以 md5 比對）
  static Future<Set<String>> cachedKeys(Book b) async {
    try {
      final d = await _dir(b);
      return d
          .listSync()
          .whereType<File>()
          .map((f) => f.uri.pathSegments.last)
          .where((n) => n.endsWith('.txt'))
          .map((n) => n.substring(0, n.length - 4))
          .toSet();
    } catch (_) {
      return {};
    }
  }

  static Future<int> cachedCount(Book b, List<BookChapter> chapters) async {
    final keys = await cachedKeys(b);
    return chapters.where((c) => keys.contains(md5Key(c.url))).length;
  }

  /// 下載狀況：(已下載章數, 目錄章數, 位元組)；沒有任何快取時回傳 null
  static Future<(int, int, int)?> stat(Book b) async {
    try {
      final r = b.origin == 'local' ? await localRoot() : await root();
      final d = Directory('${r.path}/${md5Key(b.bookUrl)}');
      if (!await d.exists()) return null;
      var bytes = 0, chapters = 0;
      await for (final f in d.list()) {
        if (f is! File) continue;
        bytes += await f.length();
        if (f.path.endsWith('.txt')) chapters++;
      }
      if (chapters == 0) return null;
      final toc = await loadToc(b);
      return (chapters, toc?.length ?? chapters, bytes);
    } catch (_) {
      return null;
    }
  }

  /// 清除快取；本機書籍只有 [removeLocal] 為 true 才會刪
  static Future<void> clear(Book b, {bool removeLocal = false}) async {
    if (b.origin == 'local' && !removeLocal) return;
    try {
      await (await _dir(b)).delete(recursive: true);
    } catch (_) {}
  }

  static Future<int> totalBytes() async {
    try {
      var n = 0;
      await for (final f in (await root()).list(recursive: true)) {
        if (f is File) n += await f.length();
      }
      return n;
    } catch (_) {
      return 0;
    }
  }

  static Future<void> clearAll() async {
    try {
      await (await root()).delete(recursive: true);
      _root = null;
    } catch (_) {}
  }
}

/// 背景下載章節（同時 3 章），進度用 [progress] 通知畫面。
class CacheDownloader {
  CacheDownloader._();
  static final instance = CacheDownloader._();

  /// bookUrl → (完成數, 總數)
  final progress = ValueNotifier<Map<String, (int, int)>>({});
  final Set<String> _cancel = {};

  bool isRunning(Book b) => progress.value.containsKey(b.bookUrl);

  /// Aidoku 書：漫畫存圖片網址、小說存正文
  static Future<String> _aidoku(Book book, BookChapter c) async {
    if (book.type == 0) return AidokuManager.instance.text(book, c);
    try {
      return await AidokuManager.instance.pages(book, c);
    } on AidokuTextChapter catch (e) {
      return e.text;
    }
  }

  void cancel(Book b) => _cancel.add(b.bookUrl);

  Future<void> download(
      Book book, BookSource? source, List<BookChapter> chapters,
      {int from = 0, int? count}) async {
    if (isRunning(book)) return;
    final end = count == null
        ? chapters.length
        : (from + count).clamp(0, chapters.length);
    final keys = await BookCache.cachedKeys(book);
    final todo = [
      for (var i = from; i < end; i++)
        if (!ChapterPatchStore.isInsertedChapter(chapters[i]) && !keys.contains(md5Key(chapters[i].url))) i
    ];
    var done = 0, failed = 0;
    void report() =>
        progress.value = {...progress.value, book.bookUrl: (done, todo.length)};
    report();
    final wb = source == null ? null : WebBook(source);
    var next = 0;
    Future<void> worker() async {
      while (next < todo.length && !_cancel.contains(book.bookUrl)) {
        final i = todo[next++];
        try {
          final c = chapters[i];
          final nextUrl = i + 1 < chapters.length ? chapters[i + 1].url : null;
          final text = book.origin.startsWith(aidokuOriginPrefix)
              ? await _aidoku(book, c)
              : wb == null
              ? await WebReader.chapterText(book, c)
              : book.type == 0
                  ? await wb.getContent(c, book: book, nextChapterUrl: nextUrl)
                  : await wb.getContentRaw(c, book: book, nextChapterUrl: nextUrl);
          await BookCache.putContent(book, c, text);
        } catch (_) {
          failed++;
        }
        done++;
        report();
      }
    }

    await Future.wait(List.generate(3, (_) => worker()));
    final cancelled = _cancel.remove(book.bookUrl);
    progress.value = {...progress.value}..remove(book.bookUrl);
    if (todo.isEmpty) {
      Notifier.instance.notify('《${book.name}》', '選的章節都已經下載過了');
    } else if (cancelled) {
      Notifier.instance.notify('《${book.name}》已停止下載', '完成 ${done - failed} 章');
    } else {
      Notifier.instance.notify('《${book.name}》下載完成',
          failed == 0 ? '共 ${todo.length} 章' : '成功 ${done - failed} 章，失敗 $failed 章（可以再下載一次補上）');
    }
  }
}
