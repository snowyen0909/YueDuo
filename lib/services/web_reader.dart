// 網頁閱讀模式：從任何小說網頁抽出正文、找下一章／目錄、從目錄頁辨識章節清單。
// 不需要書源：網頁書的 origin 是 [webOrigin]，目錄存在離線快取，正文每章即時抓。

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;
import 'package:shared_preferences/shared_preferences.dart';

import '../engine/analyze_url.dart';
import '../models/book.dart';
import 'book_cache.dart';

/// 網頁書的書源標記
const webOrigin = 'web';

bool isWebBook(Book b) => b.origin == webOrigin;

class WebPage {
  final String url;
  final String title;
  final String text;
  final String? next;
  final String? prev;
  final String? toc;

  /// 下一個連結是「下一頁」（同一章分頁）而不是「下一章」
  final bool nextIsPage;

  /// 這頁看起來是目錄頁時的章節
  final List<BookChapter> chapters;
  final String bookName;
  final String author;
  final String cover;
  final String intro;
  const WebPage({
    required this.url,
    this.title = '',
    this.text = '',
    this.next,
    this.prev,
    this.toc,
    this.nextIsPage = false,
    this.chapters = const [],
    this.bookName = '',
    this.author = '',
    this.cover = '',
    this.intro = '',
  });

  bool get isToc => chapters.length >= 5;
}

class WebReader {
  // ───────────────────────── 下載 ─────────────────────────

  /// 測試時可以換掉
  static Future<String> Function(String url) fetcher = (url) async => (await AnalyzeUrl(url).getStrResponse()).body;

  static Future<String> fetch(String url) => fetcher(url);

  // ───────────────────────── 分析 ─────────────────────────

  static final _nextChapter = RegExp(r'^\s*(下一?[章节節回]|下一[章节節]\s*[>»→]*|next\s*chapter|下一章节|下章)\s*[>»→]*\s*$', caseSensitive: false);
  static final _nextPage = RegExp(r'^\s*(下一?[页頁]|next(\s*page)?|[>»→]{1,2}|下一页\s*[>»→]*)\s*$', caseSensitive: false);
  static final _prev = RegExp(r'^\s*[<«←]*\s*(上一?[章节節页頁回]|previous|prev)\s*[<«←]*\s*$', caseSensitive: false);
  static final _tocWord = RegExp(r'^\s*(目[录錄]|章[节節]目[录錄]|返回目[录錄]|章[节節]列表|全部章[节節]|返回[书書][页頁]|[书書]页|目[录錄]列表|catalog|contents)\s*$', caseSensitive: false);
  static final _chapterTitle = RegExp(r'(第\s*[\d零〇一二三四五六七八九十百千万萬两兩]+\s*[章节節回卷集部篇话話])|^\s*\d{1,5}[\.、\s]|chapter\s*\d+|序[章言]|楔子|番外|尾声|尾聲|后记|後記', caseSensitive: false);
  static final _junkLine = RegExp(
      r'(上一[章页頁]|下一[章页頁]|返回目[录錄]|加入[书書][签籤架]|投推[荐薦]票|[书書][签籤]|章[节節][错錯]误|章[节節]報錯|章[节節]报错|点此举报|[记記]住本站|手[机機][阅閱][读讀]|最新章[节節]|一秒[记記]住|本章未完|[继繼][续續][阅閱][读讀]|[点點][击擊]下一[页頁])');

  static dom.Document parse(String body) => html.parse(body);

  /// 分析一個網頁：正文、上下章、目錄、章節清單、書名作者
  static WebPage analyze(String body, String url, {List<String> block = const []}) {
    final doc = parse(body);
    final base = Uri.tryParse(url) ?? Uri();
    final metaName = _meta(doc, ['og:novel:book_name', 'og:title']);
    var author = _meta(doc, ['og:novel:author', 'author']);
    if (author.isEmpty) {
      final head = doc.body?.text ?? '';
      author = RegExp(r'作\s*者\s*[:：]\s*([^\s|<&，,/]{1,20})').firstMatch(head.length > 4000 ? head.substring(0, 4000) : head)?.group(1) ?? '';
    }
    final cover = _abs(base, _meta(doc, ['og:image']));
    final intro = _meta(doc, ['og:description', 'description']);

    String? next, prev, toc;
    var nextIsPage = false;
    for (final a in doc.querySelectorAll('a[href]')) {
      final t = a.text.replaceAll(RegExp(r'\s+'), '');
      final href = a.attributes['href'] ?? '';
      if (t.isEmpty || href.isEmpty || href.startsWith('javascript') || href == '#') continue;
      final abs = _abs(base, href);
      if (abs.isEmpty || abs == url) continue;
      if (next == null && _nextChapter.hasMatch(t)) {
        next = abs;
      } else if (next == null && _nextPage.hasMatch(t)) {
        next = abs;
        nextIsPage = true;
      } else if (prev == null && _prev.hasMatch(t)) {
        prev = abs;
      } else if (toc == null && _tocWord.hasMatch(t)) {
        toc = abs;
      }
    }
    next ??= _relLink(doc, base, 'next');
    prev ??= _relLink(doc, base, 'prev');
    // 有些網站把連結放在 script 變數裡
    final scripts = doc.querySelectorAll('script').map((e) => e.text).join('\n');
    next ??= _scriptVar(scripts, base, ['next_page', 'nextpage', 'next_url', 'nextUrl']);
    prev ??= _scriptVar(scripts, base, ['prev_page', 'prevpage', 'preview_page', 'prev_url']);
    toc ??= _scriptVar(scripts, base, ['index_page', 'bookurl', 'chapter_list', 'book_url']);

    final chapters = detectChapters(doc, url);
    final h1 = doc.querySelector('h1')?.text.trim() ?? '';
    final pageTitle = _pageTitle(doc);
    _removeJunk(doc, block);
    final content = _contentElement(doc);
    final title = h1.isNotEmpty && h1.length < 60 ? h1 : pageTitle;
    final text = content == null ? '' : cleanText(_toText(content), title);
    return WebPage(
      url: url,
      title: title,
      text: text,
      next: next,
      prev: prev,
      toc: toc,
      nextIsPage: nextIsPage,
      chapters: chapters,
      bookName: metaName.isNotEmpty ? metaName : (chapters.length >= 5 ? (h1.isNotEmpty ? h1 : pageTitle) : ''),
      author: author,
      cover: cover,
      intro: intro,
    );
  }

  static String _meta(dom.Document doc, List<String> names) {
    for (final n in names) {
      final e = doc.querySelector('meta[property="$n"]') ?? doc.querySelector('meta[name="$n"]');
      final v = e?.attributes['content']?.trim() ?? '';
      if (v.isNotEmpty) return v;
    }
    return '';
  }

  static String _abs(Uri base, String href) {
    if (href.isEmpty) return '';
    try {
      final u = base.resolve(href.trim());
      return u.scheme.startsWith('http') ? u.toString() : '';
    } catch (_) {
      return '';
    }
  }

  static String? _relLink(dom.Document doc, Uri base, String rel) {
    final e = doc.querySelector('link[rel="$rel"]') ?? doc.querySelector('a[rel="$rel"]');
    final h = e?.attributes['href'];
    return h == null ? null : (_abs(base, h).isEmpty ? null : _abs(base, h));
  }

  static String? _scriptVar(String js, Uri base, List<String> names) {
    for (final n in names) {
      final m = RegExp('$n\\s*[=:]\\s*["\']([^"\']+)["\']', caseSensitive: false).firstMatch(js);
      if (m != null) {
        final u = _abs(base, m.group(1)!);
        if (u.isNotEmpty) return u;
      }
    }
    return null;
  }

  static String _pageTitle(dom.Document doc) {
    final t = doc.querySelector('title')?.text.trim() ?? '';
    // 「第一章 xxx_書名_網站名」只留第一段
    return t.split(RegExp(r'\s*[_|｜\-–—]\s*')).first.trim();
  }

  /// 從頁面的連結裡找出章節清單：同一個容器裡、像章節標題的連結最多的那一組
  static List<BookChapter> detectChapters(dom.Document doc, String url) {
    final base = Uri.tryParse(url) ?? Uri();
    final groups = <dom.Element, List<(String, String)>>{};
    for (final a in doc.querySelectorAll('a[href]')) {
      final t = a.text.trim().replaceAll(RegExp(r'\s+'), ' ');
      final href = a.attributes['href'] ?? '';
      if (t.isEmpty || t.length > 60 || href.startsWith('javascript') || href.startsWith('#')) continue;
      final abs = _abs(base, href);
      if (abs.isEmpty) continue;
      final u = Uri.tryParse(abs);
      if (u == null || u.host != base.host) continue;
      // 往上找到包含多個連結的容器（<li>、<dd> 這類只包一個連結的跳過）
      var p = a.parent;
      // 表格排版（一格一章）也一路往上到 <table>
      while (p != null && const {'li', 'dd', 'dt', 'span', 'td', 'th', 'tr', 'tbody', 'thead', 'p', 'b', 'strong', 'em', 'font'}.contains(p.localName)) {
        p = p.parent;
      }
      if (p == null) continue;
      groups.putIfAbsent(p, () => []).add((t, abs));
    }
    List<(String, String)>? best;
    var bestScore = 0;
    for (final g in groups.values) {
      final hits = g.where((e) => _chapterTitle.hasMatch(e.$1)).length;
      if (g.length < 5 || hits < g.length * 0.3) continue;
      final score = hits * 2 + g.length;
      if (score > bestScore) {
        bestScore = score;
        best = g;
      }
    }
    if (best == null) return const [];
    // 去掉重複網址（最新章節區塊常和完整目錄重複）
    final seen = <String>{};
    final out = <BookChapter>[];
    for (final (t, u) in best) {
      if (seen.add(u)) out.add(BookChapter(t, u, out.length));
    }
    return out;
  }

  /// 刪掉不可能是正文的元素，以及使用者遮蔽的區塊
  static void _removeJunk(dom.Document doc, List<String> block) {
    for (final sel in ['script', 'style', 'noscript', 'iframe', 'form', 'button', 'select', 'input', 'textarea', 'nav', 'footer', 'header', 'aside', 'ins']) {
      for (final e in doc.querySelectorAll(sel)) {
        e.remove();
      }
    }
    for (final sel in block) {
      try {
        for (final e in doc.querySelectorAll(sel)) {
          e.remove();
        }
      } catch (_) {}
    }
  }

  static const _knownContent = [
    '#content', '#chaptercontent', '#chapterContent', '#htmlContent', '#BookText', '#booktxt', '#booktext', '#nr1', '#nr', '#txt',
    '#TextContent', '#acontent', '#article', '.read-content', '.readcontent', '.chapter-content', '.content', '.txt', 'article',
  ];

  /// 找正文所在的元素：常見的 id/class 先試，沒有就挑「直接文字最多、連結最少」的元素
  static dom.Element? _contentElement(dom.Document doc) {
    for (final sel in _knownContent) {
      try {
        final e = doc.querySelector(sel);
        if (e != null && _ownTextLen(e) > 150) return e;
      } catch (_) {}
    }
    dom.Element? best;
    var bestScore = 0.0;
    for (final e in doc.querySelectorAll('div, article, section, td, main, body')) {
      final own = _ownTextLen(e);
      if (own < 30) continue;
      final all = e.text.length;
      final links = e.querySelectorAll('a').fold<int>(0, (n, a) => n + a.text.length);
      final density = all == 0 ? 1.0 : links / all;
      final punct = RegExp(r'[，。！？；：、“”,.!?]').allMatches(e.text).length;
      final score = (own + punct * 20) * (1 - density);
      if (score > bestScore) {
        bestScore = score;
        best = e;
      }
    }
    return best;
  }

  /// 元素自己的文字（直接的文字節點與 <p>、<br> 隔開的段落，不含更深的區塊）
  static int _ownTextLen(dom.Element e) {
    var n = 0;
    for (final c in e.nodes) {
      if (c is dom.Text) {
        n += c.text.trim().length;
      } else if (c is dom.Element && const {'p', 'span', 'font', 'b', 'strong', 'em', 'i'}.contains(c.localName)) {
        n += c.text.trim().length;
      }
    }
    return n;
  }

  static const _blocks = {'p', 'div', 'br', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'li', 'dd', 'dt', 'tr', 'section', 'article', 'blockquote'};

  static String _toText(dom.Element root) {
    final sb = StringBuffer();
    void walk(dom.Node n) {
      if (n is dom.Text) {
        sb.write(n.text);
      } else if (n is dom.Element) {
        final block = _blocks.contains(n.localName);
        if (block) sb.write('\n');
        for (final c in n.nodes) {
          walk(c);
        }
        if (block) sb.write('\n');
      }
    }

    walk(root);
    return sb.toString();
  }

  /// 整理成一段一行；去掉「上一章／加入書籤」這類雜訊和重複的章名
  static String cleanText(String raw, [String title = '']) {
    final lines = <String>[];
    final t0 = title.replaceAll(RegExp(r'\s+'), '');
    for (var l in raw.replaceAll(' ', ' ').replaceAll('　', ' ').split('\n')) {
      l = l.replaceAll(RegExp(r'[ \t\r]+'), ' ').trim();
      if (l.isEmpty) continue;
      if (l.length < 40 && _junkLine.hasMatch(l)) continue;
      // 正文開頭重複的章名（有時前面還帶書名）
      if (lines.isEmpty && t0.isNotEmpty) {
        final c = l.replaceAll(RegExp(r'\s+'), '');
        if (c == t0 || (c.contains(t0) && c.length < t0.length + 30)) continue;
      }
      lines.add(l);
    }
    return lines.join('\n');
  }

  // ───────────────────────── 網頁書 ─────────────────────────

  /// 一章的正文（同一章分成好幾頁時自動接下去，最多 12 頁）
  static Future<String> chapterText(Book book, BookChapter ch, {String? html}) async {
    final block = await WebBlocks.forUrl(ch.url);
    var page = analyze(html ?? await fetch(ch.url), ch.url, block: block);
    final parts = [page.text];
    final seen = {ch.url};
    for (var i = 0; i < 12 && page.nextIsPage && page.next != null && seen.add(page.next!); i++) {
      page = analyze(await fetch(page.next!), page.next!, block: block);
      parts.add(page.text);
    }
    final text = parts.where((e) => e.isNotEmpty).join('\n');
    if (text.isEmpty) throw Exception('這一頁抓不到正文');
    return text;
  }

  /// 從目錄頁抓完整章節清單（目錄分頁時跟著「下一頁」，最多 60 頁）
  static Future<List<BookChapter>> tocFrom(String tocUrl, {String? html}) async {
    var url = tocUrl;
    var page = analyze(html ?? await fetch(url), url);
    final all = <BookChapter>[...page.chapters];
    final seen = {url};
    for (var i = 0; i < 60 && page.next != null && page.nextIsPage && seen.add(page.next!); i++) {
      url = page.next!;
      page = analyze(await fetch(url), url);
      if (page.chapters.isEmpty) break;
      final have = all.map((c) => c.url).toSet();
      all.addAll(page.chapters.where((c) => !have.contains(c.url)));
    }
    return [for (var i = 0; i < all.length; i++) BookChapter(all[i].title, all[i].url, i)];
  }

  /// 從目前看的網頁做出一本網頁書：(書, 目錄, 目前是第幾章)
  /// 找得到目錄就用目錄；找不到就從這一章開始，讀的時候沿著「下一章」接下去
  static Future<(Book, List<BookChapter>, int)> bookFromPage(String url, String body) async {
    final page = analyze(body, url);
    String? tocUrl;
    WebPage? tocPage;
    var chapters = <BookChapter>[];
    if (page.isToc) {
      tocUrl = url;
      tocPage = page;
      chapters = await tocFrom(url, html: body);
    } else if (page.toc != null) {
      try {
        final tb = await fetch(page.toc!);
        tocPage = analyze(tb, page.toc!);
        if (tocPage.isToc) {
          tocUrl = page.toc!;
          chapters = await tocFrom(tocUrl, html: tb);
        }
      } catch (_) {}
    }
    var index = chapters.indexWhere((c) => c.url == url);
    if (chapters.isEmpty) {
      chapters = [BookChapter(page.title.isEmpty ? '第 1 章' : page.title, url, 0)];
      index = 0;
    }
    if (index < 0) index = 0;
    final host = Uri.tryParse(url)?.host ?? '';
    final name = [tocPage?.bookName, page.bookName, tocPage?.title]
        .firstWhere((e) => e != null && e.isNotEmpty, orElse: () => page.title.isEmpty ? host : page.title)!;
    final book = Book(
      name: name,
      author: tocPage?.author.isNotEmpty == true ? tocPage!.author : page.author,
      coverUrl: tocPage?.cover.isNotEmpty == true ? tocPage!.cover : page.cover,
      intro: tocPage?.intro ?? page.intro,
      bookUrl: tocUrl ?? url,
      tocUrl: tocUrl ?? '',
      origin: webOrigin,
      originName: host,
      totalChapters: chapters.length,
      lastChapter: chapters.last.title,
      durChapterIndex: index,
      durChapterTitle: chapters[index].title,
    );
    return (book, chapters, index);
  }

  /// 讀到最後一章時：沿著「下一章」把下一章加進目錄（沒有目錄頁的網頁書用）
  static Future<bool> extendChain(Book book, List<BookChapter> chapters, String? html) async {
    if (chapters.isEmpty) return false;
    final last = chapters.last;
    final page = analyze(html ?? await fetch(last.url), last.url);
    var next = page.next;
    // 「下一頁」是同一章的分頁就一路跳過
    var p = page;
    for (var i = 0; i < 12 && p.nextIsPage && next != null; i++) {
      p = analyze(await fetch(next), next);
      next = p.next;
    }
    if (next == null || chapters.any((c) => c.url == next)) return false;
    final np = analyze(await fetch(next), next);
    if (np.text.length < 50) return false;
    chapters.add(BookChapter(np.title.isEmpty ? '第 ${chapters.length + 1} 章' : np.title, next, chapters.length));
    book.totalChapters = chapters.length;
    book.lastChapter = chapters.last.title;
    await BookCache.saveToc(book, chapters);
    return true;
  }
}

// ───────────────────────── 遮蔽、收藏、紀錄 ─────────────────────────

class WebLink {
  final String title;
  final String url;
  final int time;
  const WebLink(this.title, this.url, [this.time = 0]);
  Map<String, dynamic> toJson() => {'t': title, 'u': url, 'at': time};
  factory WebLink.fromJson(Map m) => WebLink('${m['t'] ?? ''}', '${m['u'] ?? ''}', (m['at'] as num?)?.toInt() ?? 0);
}

/// 網頁瀏覽的資料：導航捷徑、收藏、瀏覽紀錄、每個網站遮蔽的區塊
class WebBlocks extends ChangeNotifier {
  WebBlocks._();
  static final instance = WebBlocks._();

  static const _key = 'webData';
  bool _loaded = false;
  List<WebLink> shortcuts = [];
  List<WebLink> bookmarks = [];
  List<WebLink> history = [];

  /// 網站 host → CSS 選擇器
  Map<String, List<String>> blocks = {};

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final p = await SharedPreferences.getInstance();
      final j = jsonDecode(p.getString(_key) ?? '{}') as Map;
      List<WebLink> list(String k) => ((j[k] as List?) ?? const []).whereType<Map>().map(WebLink.fromJson).toList();
      shortcuts = list('shortcuts');
      bookmarks = list('bookmarks');
      history = list('history');
      blocks = {
        for (final e in ((j['blocks'] as Map?) ?? const {}).entries) '${e.key}': [for (final s in (e.value as List)) '$s'],
      };
    } catch (_) {}
    notifyListeners();
  }

  Future<void> reload() {
    _loaded = false;
    return load();
  }

  Map<String, dynamic> toJson() => {
        'shortcuts': shortcuts.map((e) => e.toJson()).toList(),
        'bookmarks': bookmarks.map((e) => e.toJson()).toList(),
        'history': history.map((e) => e.toJson()).toList(),
        'blocks': blocks,
      };

  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_key, jsonEncode(toJson()));
    notifyListeners();
  }

  static String hostOf(String url) => Uri.tryParse(url)?.host ?? '';

  static Future<List<String>> forUrl(String url) async {
    await instance.load();
    return instance.blocks[hostOf(url)] ?? const [];
  }

  Future<void> addBlock(String url, String selector) async {
    final h = hostOf(url);
    final list = blocks.putIfAbsent(h, () => []);
    if (!list.contains(selector)) list.add(selector);
    await save();
  }

  Future<void> clearBlocks(String url) async {
    blocks.remove(hostOf(url));
    await save();
  }

  Future<void> visit(String title, String url) async {
    if (!url.startsWith('http')) return;
    history.removeWhere((e) => e.url == url);
    history.insert(0, WebLink(title, url, DateTime.now().millisecondsSinceEpoch));
    if (history.length > 300) history = history.sublist(0, 300);
    await save();
  }

  bool isBookmarked(String url) => bookmarks.any((e) => e.url == url);

  Future<void> toggleBookmark(String title, String url) async {
    if (isBookmarked(url)) {
      bookmarks.removeWhere((e) => e.url == url);
    } else {
      bookmarks.insert(0, WebLink(title, url, DateTime.now().millisecondsSinceEpoch));
    }
    await save();
  }

  Future<void> addShortcut(String title, String url) async {
    shortcuts.removeWhere((e) => e.url == url);
    shortcuts.add(WebLink(title, url));
    await save();
  }
}
