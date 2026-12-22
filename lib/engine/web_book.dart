import 'dart:convert';

import 'package:crypto/crypto.dart' show md5;
import 'package:html/parser.dart' show parseFragment;

import '../models/book.dart';
import '../models/book_source.dart';
import 'analyze_rule.dart';
import 'analyze_url.dart';
import 'js_engine.dart';
import 'kv_store.dart';

/// 對應 Legado 的 WebBook：搜尋 → 詳情 → 目錄 → 正文。
///
/// 每個解析步驟都包在 [JsEngine.run] 裡：JS 規則呼叫 java.ajax() 遇到還沒下載的網址時，
/// 會先下載再重跑該步驟。
class WebBook {
  final BookSource source;
  WebBook(this.source);

  Future<StrResponse> _fetch(String url,
      {String? key, int page = 1, String base = '', Book? book, BookChapter? chapter, bool throwOnHttpError = true, String? sourceRegex}) async {
    final au = await JsEngine.run(() => AnalyzeUrl(
          url,
          baseUrl: base.isEmpty ? source.url : base,
          key: key,
          page: page,
          context: book == null && chapter == null ? null : _rule(null, url, book: book, chapter: chapter),
          headers: source.headers,
          source: source,
        ));
    return au.getStrResponse(throwOnHttpError: throwOnHttpError, sourceRegex: sourceRegex);
  }

  AnalyzeRule _rule(dynamic content, String baseUrl, {Book? book, BookChapter? chapter, String? key}) =>
      AnalyzeRule(content, baseUrl: baseUrl, source: source, book: book, chapter: chapter, key: key);

  // ───────────────────────── 搜尋 ─────────────────────────

  Future<List<Book>> search(String key, {int page = 1}) async {
    if (source.searchUrl.isEmpty) return [];
    final res = await _fetch(source.searchUrl, key: key, page: page);
    return _parseBookList(res, source.ruleSearch, key: key);
  }

  Future<List<Book>> _parseBookList(StrResponse res, Map<String, String> r, {String? key}) {
    return JsEngine.run(() {
      final ar = _rule(res.body, res.url, key: key);
      final list = ar.getElements(r['bookList'] ?? '');
      final out = <Book>[];
      for (final e in list) {
        final a = ar.child(e, baseUrl: res.url);
        final name = _clean(a.getString(r['name'] ?? ''));
        if (name.isEmpty) continue;
        var bookUrl = a.getString(r['bookUrl'] ?? '', isUrl: true);
        if (bookUrl.isEmpty) bookUrl = res.url;
        out.add(Book(
          name: name,
          author: _cleanAuthor(a.getString(r['author'] ?? '')),
          bookUrl: bookUrl,
          coverUrl: a.getString(r['coverUrl'] ?? '', isUrl: true),
          intro: a.getString(r['intro'] ?? ''),
          kind: a.getString(r['kind'] ?? '').replaceAll('\n', ','),
          lastChapter: a.getString(r['lastChapter'] ?? ''),
          origin: source.url,
          originName: source.name,
          type: source.type,
        )..ruleVariables.addAll(a.variables));
      }
      return out;
    });
  }

  // ───────────────────────── 發現 ─────────────────────────

  /// 解析 exploreUrl：`分類::網址` 以換行或 && 分隔、JSON 陣列、或 JS 產生上述內容。
  /// 發現分類。JS 產生的分類和 Legado 一樣會快取起來，下次直接用，
  /// 只有 [refresh]（下拉重整、書源呼叫 refreshExplore）或書源改過時才重跑腳本。
  Future<List<ExploreKind>> exploreKinds({bool refresh = false}) async {
    var raw = source.exploreUrl.trim();
    if (raw.isEmpty) return [];
    final pieces = AnalyzeRule.splitJs(raw);
    final cacheKey = 'exploreKinds_${source.url}';
    final hash = md5.convert(utf8.encode(raw)).toString();
    String? cached;
    if (pieces != null && !refresh) {
      try {
        final m = jsonDecode(KvStore.instance.get(cacheKey) ?? '');
        if (m is Map && m['h'] == hash && m['v'] is String && (m['v'] as String).isNotEmpty) cached = m['v'] as String;
      } catch (_) {}
    }
    if (cached != null) {
      raw = cached;
    } else if (pieces != null) {
      // 讓 UI 先完成換頁或按鈕動畫繪製，再於 JS 引擎執行較重的發現腳本
      await Future<void>.delayed(Duration.zero);
      final v = await JsEngine.run(() {
        dynamic cur = '';
        for (final p in pieces) {
          cur = p.isJs
              ? JsEngine.instance.eval(p.text, result: cur, baseUrl: source.url, source: source)
              : p.text;
        }
        return cur;
      });
      raw = v is String ? v.trim() : jsonEncode(v);
      if (raw.isNotEmpty) KvStore.instance.put(cacheKey, jsonEncode({'h': hash, 'v': raw}));
    }
    final out = <ExploreKind>[];
    if (raw.startsWith('[')) {
      try {
        for (final e in jsonDecode(raw) as List) {
          if (e is Map && (e['title'] ?? e['name']) != null) out.add(ExploreKind.fromJson(e));
        }
        return out;
      } catch (_) {}
    }
    for (final line in raw.split(RegExp(r'(&&|\n)+'))) {
      final i = line.indexOf('::');
      if (i < 0) {
        if (line.trim().isNotEmpty) out.add(ExploreKind(line.trim(), ''));
        continue;
      }
      out.add(ExploreKind(line.substring(0, i).trim(), line.substring(i + 2).trim()));
    }
    return out;
  }

  /// 執行發現頁按鈕 / 下拉選單 / 文字框的動作，或 {{js}} 連結。
  Future<void> exploreAction(String code, Map<String, dynamic> infoMap) async {
    var js = code.trim();
    if (js.startsWith('{{') && js.endsWith('}}')) js = js.substring(2, js.length - 2);
    if (js.isEmpty) return;
    await JsEngine.run(() => JsEngine.instance.eval(js, source: source, baseUrl: source.url, infoMap: infoMap));
  }

  Future<List<Book>> explore(String url, {int page = 1}) async {
    if (url.isEmpty) return [];
    final res = await _fetch(url, page: page);
    return _parseBookList(res, source.ruleExplore);
  }

  // ───────────────────────── 詳情 ─────────────────────────

  /// 回傳詳情頁的原始內容，若目錄網址等於詳情網址就能省一次請求。
  Future<StrResponse> getBookInfo(Book book) async {
    final res = await _fetch(book.bookUrl, book: book);
    final r = source.ruleBookInfo;
    await JsEngine.run(() {
      final ar = _rule(res.body, res.url, book: book);
      final init = r['init'] ?? '';
      if (init.isNotEmpty) {
        final e = ar.getElements(init);
        if (e.isNotEmpty) ar.setContent(e.first);
      }
      String pick(String key) => ar.getString(r[key] ?? '');
      final name = _clean(pick('name'));
      final author = _cleanAuthor(pick('author'));
      final intro = pick('intro');
      final kind = pick('kind');
      final last = pick('lastChapter');
      final cover = ar.getString(r['coverUrl'] ?? '', isUrl: true);
      final toc = ar.getString(r['tocUrl'] ?? '', isUrl: true);
      // 全部成功後才寫回，避免重跑時寫一半；使用者手動編輯鎖定的欄位不覆蓋
      if (name.isNotEmpty && !book.isCustom('name')) book.name = name;
      if (author.isNotEmpty && !book.isCustom('author')) book.author = author;
      if (intro.isNotEmpty && !book.isCustom('intro')) book.intro = intro;
      if (kind.isNotEmpty && !book.isCustom('kind')) book.kind = kind.replaceAll('\n', ',');
      if (last.isNotEmpty) book.lastChapter = last;
      if (cover.isNotEmpty && !book.isCustom('coverUrl')) book.coverUrl = cover;
      book.tocUrl = toc.isNotEmpty ? toc : res.url;
      if (!book.isCustom('type')) book.type = source.type;
      book.ruleVariables
        ..clear()
        ..addAll(ar.variables);
    });
    return res;
  }

  // ───────────────────────── 目錄 ─────────────────────────

  Future<List<BookChapter>> getToc(Book book, {StrResponse? preloaded}) async {
    final r = source.ruleToc;
    final chapters = <BookChapter>[];
    final visited = <String>{};
    var res = preloaded != null && preloaded.url == book.tocUrl
        ? preloaded
        : await _fetch(book.tocUrl.isEmpty ? book.bookUrl : book.tocUrl, book: book);
    var listRule = r['chapterList'] ?? '';
    final reverse = listRule.startsWith('-');
    if (reverse) listRule = listRule.substring(1);

    Future<List<String>> parse(StrResponse page) => JsEngine.run(() {
          final ar = _rule(page.body, page.url, book: book);
          final found = <BookChapter>[];
          for (final e in ar.getElements(listRule)) {
            final a = ar.child(e, baseUrl: page.url);
            final title = a.getString(r['chapterName'] ?? '');
            if (title.isEmpty) continue;
            var url = a.getString(r['chapterUrl'] ?? '', isUrl: true);
            if (url.isEmpty) url = page.url;
            final vars = Map.of(a.variables)..removeWhere((k, v) => book.ruleVariables[k] == v);
            found.add(BookChapter(title, url, 0, ruleVariables: vars.isEmpty ? const {} : vars));
          }
          final nextRule = r['nextTocUrl'] ?? '';
          final next = nextRule.isEmpty ? <String>[] : ar.getStringList(nextRule, isUrl: true);
          chapters.addAll(found);
          return next;
        });

    for (var i = 0; i < 100; i++) {
      visited.add(res.url);
      final next = (await parse(res)).where((u) => !visited.contains(u)).toSet().toList();
      if (next.isEmpty) break;
      if (next.length > 1) {
        // 一次給出所有分頁網址
        final pages = await Future.wait(next.map((u) => _fetch(u, book: book)));
        for (final p in pages) {
          await parse(p);
        }
        break;
      }
      res = await _fetch(next.first, book: book);
    }

    final ordered = reverse ? chapters.reversed.toList() : chapters;
    final seen = <String>{};
    final out = <BookChapter>[];
    for (final c in ordered) {
      if (seen.add('${c.url}|${c.title}')) out.add(c.reindex(out.length));
    }
    return out;
  }

  // ───────────────────────── 正文 ─────────────────────────

  Future<String> getContent(BookChapter chapter, {Book? book, String? nextChapterUrl}) async {
    final r = source.ruleContent;
    final parts = <String>[];
    final visited = <String>{};
    final pages = [chapter.url];
    const limit = 30;
    for (var i = 0; i < pages.length; i++) {
      final url = pages[i];
      if (!visited.add(url)) continue;
      // 正文規則是 JS 時（常自己再呼叫 API），網頁回 4xx 也照樣交給規則處理，跟閱讀一樣
      final ruleText = r['content'] ?? '';
      final jsRule = ruleText.contains('<js>') || ruleText.trimLeft().startsWith('@js:');
      final sr = (r['sourceRegex'] ?? '').trim();
      final res = await _fetch(url, book: book, chapter: chapter, throwOnHttpError: !jsRule, sourceRegex: sr.isEmpty ? null : sr);
      final (text, next) = await JsEngine.run(() {
        final ar = _rule(res.body, res.url, book: book, chapter: chapter)..nextChapterUrl = nextChapterUrl;
        var t = ar.getString(r['content'] ?? '');
        t = t.contains('<') ? HtmlFormatter.format(t) : _formatPlain(t);
        final nextRule = r['nextContentUrl'] ?? '';
        final n = nextRule.isEmpty ? <String>[] : ar.getStringList(nextRule, isUrl: true);
        return (t, n);
      });
      parts.add(text);
      visited.add(res.url);
      for (final link in next) {
        if (pages.length >= limit || link == nextChapterUrl) break;
        if (!visited.contains(link) && !pages.contains(link)) pages.add(link);
      }
    }
    var content = parts.join('\n');
    final replace = r['replaceRegex'] ?? '';
    if (replace.isNotEmpty) {
      content = await JsEngine.run(() => _applyReplace(content, replace, book, chapter));
    }
    return content;
  }

  /// 有聲書、漫畫用：不排版，直接回傳規則結果（音訊網址或含圖片的 HTML/網址清單）。
  Future<String> getContentRaw(BookChapter chapter, {Book? book, String? nextChapterUrl}) async {
    final r = source.ruleContent;
    final parts = <String>[];
    final visited = <String>{};
    final pages = [chapter.url];
    const limit = 50;
    for (var i = 0; i < pages.length; i++) {
      final url = pages[i];
      if (!visited.add(url)) continue;
      // 正文規則是 JS 時（常自己再呼叫 API），網頁回 4xx 也照樣交給規則處理，跟閱讀一樣
      final ruleText = r['content'] ?? '';
      final jsRule = ruleText.contains('<js>') || ruleText.trimLeft().startsWith('@js:');
      final sr = (r['sourceRegex'] ?? '').trim();
      final res = await _fetch(url, book: book, chapter: chapter, throwOnHttpError: !jsRule, sourceRegex: sr.isEmpty ? null : sr);
      final (text, next) = await JsEngine.run(() {
        final ar = _rule(res.body, res.url, book: book, chapter: chapter)..nextChapterUrl = nextChapterUrl;
        final isMedia = source.type == 1 || source.type == 4 || book?.type == 1 || book?.type == 4;
        final t = isMedia
            ? ar.getString(r['content'] ?? '', isUrl: true)
            : _absolutizeImages(ar.getString(r['content'] ?? ''), res.url);
        final nextRule = r['nextContentUrl'] ?? '';
        final n = nextRule.isEmpty || isMedia ? <String>[] : ar.getStringList(nextRule, isUrl: true);
        return (t, n);
      });
      parts.add(text);
      visited.add(res.url);
      for (final link in next) {
        if (pages.length >= limit || link == nextChapterUrl) break;
        if (!visited.contains(link) && !pages.contains(link)) pages.add(link);
      }
    }
    return parts.join('\n');
  }

  /// 把正文中的圖片（<img src / data-src / data-original> 或一行一個網址）整理成絕對網址清單。
  static String _absolutizeImages(String content, String base) {
    final urls = <String>[];
    if (RegExp(r'<img\b', caseSensitive: false).hasMatch(content)) {
      for (final image in parseFragment(content).querySelectorAll('img')) {
        // 延遲載入的圖片常先寫入空白 src，再給真正的圖片網址。
        for (final attr in ['data-original', 'data-src', 'data-lazy-src', 'data-lazy', 'src']) {
          final src = image.attributes[attr]?.trim() ?? '';
          if (src.isEmpty || src.startsWith('data:image/') || src.startsWith('javascript:')) continue;
          urls.add(AnalyzeRule.absoluteUrl(base, src));
          break;
        }
      }
    } else {
      for (final l in content.split(RegExp(r'[\n,]'))) {
        final t = l.trim();
        if (t.isNotEmpty) urls.add(AnalyzeRule.absoluteUrl(base, t));
      }
    }
    return urls.join('\n');
  }

  String _applyReplace(String content, String rule, Book? book, BookChapter chapter) {
    // JS 形式：直接交給規則引擎，result 為正文
    if (AnalyzeRule.splitJs(rule) != null) {
      final ar = _rule(content, chapter.url, book: book, chapter: chapter);
      return ar.getString(rule);
    }
    return AnalyzeRule.replaceContent(content, rule);
  }

  static String _formatPlain(String s) => s
      .split('\n')
      .map((l) => l.trim().replaceAll(RegExp(r'^[　 ]+'), ''))
      .where((l) => l.isNotEmpty)
      .map((l) => '　　$l')
      .join('\n');

  static String _clean(String s) => s.replaceAll(RegExp(r'\s+'), ' ').trim();

  static String _cleanAuthor(String s) =>
      _clean(s).replaceFirst(RegExp(r'^(作\s*者|author)\s*[:：]\s*', caseSensitive: false), '');
}
