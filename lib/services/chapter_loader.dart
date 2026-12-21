// 讀一章的正文：記憶體 → 離線快取 → 書源。閱讀器與朗讀共用。

import '../aidoku/aidoku_manager.dart';
import '../engine/web_book.dart';
import '../models/book.dart';
import '../store.dart';
import 'book_cache.dart';
import 'chapter_patches.dart';
import 'chinese_convert.dart';
import 'replace_rules.dart';
import 'web_reader.dart';

class ChapterLoader {
  static final _mem = <String, String>{};

  /// 瀏覽器已經載好的網頁，閱讀模式打開時不用再抓一次
  static final _html = <String, String>{};
  static void primeHtml(String url, String html) => _html[url] = html;

  /// 正文（已套用淨化規則；若本章有使用者匯入的替換／插入版本，優先載入，除非 [useOriginal] 為 true）
  static Future<String> load(Book book, List<BookChapter> chapters, int i,
          {bool refresh = false, bool useOriginal = false}) async =>
      ChineseConvert.instance.convertAsync(ReplaceRules.instance.applyContent(
          book, await _raw(book, chapters, i, refresh: refresh, useOriginal: useOriginal)));

  /// 只從本機（匯入的替換章節、記憶體、離線快取）讀正文，不上網；沒有就回傳 null。
  /// 開書時先讀好，閱讀頁第一幀就能排版。
  static Future<String?> loadLocal(Book book, List<BookChapter> chapters, int i) async {
    if (i < 0 || i >= chapters.length) return null;
    final ch = chapters[i];
    String? raw;
    final patched = await ChapterPatchStore.instance.readContent(book, ch);
    if (patched != null && patched.trim().isNotEmpty) {
      raw = patched;
    } else if (ChapterPatchStore.isInsertedChapter(ch)) {
      return null;
    } else {
      raw = _mem[ch.url];
      if (raw == null) {
        final cached = await BookCache.getContent(book, ch);
        if (cached == null) return null;
        raw = _mem[ch.url] = cached;
      }
    }
    return ChineseConvert.instance.convertAsync(ReplaceRules.instance.applyContent(book, raw));
  }

  static Future<String> _raw(Book book, List<BookChapter> chapters, int i,
      {bool refresh = false, bool useOriginal = false}) async {
    final ch = chapters[i];
    if (!useOriginal || ChapterPatchStore.isInsertedChapter(ch)) {
      final patched = await ChapterPatchStore.instance.readContent(book, ch);
      if (patched != null && patched.trim().isNotEmpty) return patched;
      if (ChapterPatchStore.isInsertedChapter(ch)) {
        throw Exception('找不到已匯入的自訂章節內容');
      }
    }
    if (!refresh || book.origin == 'local') {
      final m = _mem[ch.url];
      if (m != null) return m;
      final cached = await BookCache.getContent(book, ch);
      if (cached != null) return _mem[ch.url] = cached;
    }
    if (book.origin == 'local') throw Exception('本機書籍的這一章不見了，請重新匯入');
    if (isWebBook(book)) {
      final html = _html.remove(ch.url);
      final text = await WebReader.chapterText(book, ch, html: html);
      _mem[ch.url] = text;
      BookCache.putContent(book, ch, text);
      // 沒有目錄頁的網頁書：讀到最後一章時沿著「下一章」接下去
      if (book.tocUrl.isEmpty && i == chapters.length - 1) {
        WebReader.extendChain(book, chapters, null).catchError((_) => false);
      }
      return text;
    }
    if (book.origin.startsWith(aidokuOriginPrefix)) {
      final text = await AidokuManager.instance.text(book, ch);
      _mem[ch.url] = text;
      BookCache.putContent(book, ch, text);
      return text;
    }
    final source = AppStore.instance.sourceOf(book.origin);
    if (source == null) throw Exception('找不到書源「${book.originName}」，可以試試換源');
    String? next;
    for (var k = i + 1; k < chapters.length; k++) {
      if (!ChapterPatchStore.isInsertedChapter(chapters[k])) {
        next = chapters[k].url;
        break;
      }
    }
    final text = await WebBook(source).getContent(ch, book: book, nextChapterUrl: next);
    _mem[ch.url] = text;
    BookCache.putContent(book, ch, text);
    return text;
  }
}
