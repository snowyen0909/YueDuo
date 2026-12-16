// 讀一章的正文：記憶體 → 離線快取 → 書源。閱讀器與朗讀共用。

import '../aidoku/aidoku_manager.dart';
import '../engine/web_book.dart';
import '../models/book.dart';
import '../store.dart';
import 'book_cache.dart';
import 'chinese_convert.dart';
import 'replace_rules.dart';
import 'web_reader.dart';

class ChapterLoader {
  static final _mem = <String, String>{};

  /// 瀏覽器已經載好的網頁，閱讀模式打開時不用再抓一次
  static final _html = <String, String>{};
  static void primeHtml(String url, String html) => _html[url] = html;

  /// 正文（已套用淨化規則）
  static Future<String> load(Book book, List<BookChapter> chapters, int i, {bool refresh = false}) async =>
      ChineseConvert.instance.convertAsync(ReplaceRules.instance.applyContent(book, await _raw(book, chapters, i, refresh: refresh)));

  static Future<String> _raw(Book book, List<BookChapter> chapters, int i, {bool refresh = false}) async {
    final ch = chapters[i];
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
    final next = i + 1 < chapters.length ? chapters[i + 1].url : null;
    final text = await WebBook(source).getContent(ch, book: book, nextChapterUrl: next);
    _mem[ch.url] = text;
    BookCache.putContent(book, ch, text);
    return text;
  }
}
