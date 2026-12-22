import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:fast_gbk/fast_gbk.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;

import '../models/book.dart';
import 'book_cache.dart';
import 'ebook_formats.dart';
import 'txt_toc_rules.dart';

/// 本機書籍的書源標記
const localOrigin = 'local';

/// 匯入的結果：書與拆好的章節（標題 + 內文）
class ParsedBook {
  final String name;
  final String author;
  final String intro;
  final List<(String, String)> chapters;
  final Uint8List? cover;
  final String coverExt;

  /// 書裡的圖片（檔名 → 內容），正文用 `<img src="localfile:img/檔名">` 一行表示
  final Map<String, Uint8List> images;

  /// 幾乎只有圖片（漫畫）：用漫畫閱讀器開
  final bool comic;

  /// TXT 拆章用的目錄規則（沒找到標題、按長度分段時是 null）
  final TxtTocRule? tocRule;

  /// TXT 原文（之後換目錄規則重新拆章用）
  String? sourceText;
  ParsedBook(this.name, this.author, this.chapters,
      {this.intro = '', this.cover, this.coverExt = 'jpg', this.images = const {}, this.comic = false, this.tocRule});
}

/// 正文裡代表一張圖片的那一行
String imgLine(String name) => '<img src="localfile:img/$name">';

final _imgLineRe = RegExp(r'^\s*<img\s+src="([^"]+)"[^>]*>\s*$');

/// 這一行是圖片的話回傳圖片位址
String? imageOfLine(String line) => line.contains('<img') ? _imgLineRe.firstMatch(line)?.group(1) : null;

/// 圖片很多、文字很少：當成漫畫
bool looksLikeComic(List<(String, String)> chapters, int imageCount) {
  if (imageCount < 5) return false;
  var text = 0;
  for (final c in chapters) {
    for (final l in c.$2.split('\n')) {
      if (imageOfLine(l) == null) text += l.trim().length;
    }
  }
  return text < imageCount * 30;
}

/// 圖片的副檔名（依檔頭判斷）
String imageExt(Uint8List b) {
  if (b.length > 3 && b[0] == 0x89 && b[1] == 0x50) return 'png';
  if (b.length > 3 && b[0] == 0x47 && b[1] == 0x49) return 'gif';
  if (b.length > 11 && b[8] == 0x57 && b[9] == 0x45 && b[10] == 0x42 && b[11] == 0x50) return 'webp';
  if (b.length > 2 && b[0] == 0xFF && b[1] == 0xD8) return 'jpg';
  return '';
}

/// 可以匯入的本機格式
const localBookExtensions = ['txt', 'epub', 'mobi', 'azw', 'azw3', 'prc', 'umd', 'pdf'];

/// PDF 書的 type（用系統內建的 PDF 檢視顯示，不拆章）
const pdfBookType = 5;

/// 匯入 TXT / EPUB / MOBI / AZW3 / UMD / PDF，拆章後存進本機書庫，回傳可加入書架的 [Book]。
class LocalBook {
  static String _ext(String fileName) {
    final dot = fileName.lastIndexOf('.');
    return dot < 0 ? '' : fileName.substring(dot + 1).toLowerCase();
  }

  static Future<Book> import(String fileName, Uint8List bytes) async {
    final ext = _ext(fileName);
    if (ext == 'pdf') return _importPdf(fileName, bytes);
    final parsed = switch (ext) {
      'epub' => parseEpub(bytes, fileName),
      'mobi' || 'azw' || 'azw3' || 'prc' => MobiBook.parse(bytes, fileName),
      'umd' => UmdBook.parse(bytes, fileName),
      _ => parseTxt(bytes, fileName),
    };
    if (parsed.chapters.isEmpty) throw Exception('讀不到內容');
    // 目錄規則有標題處理 JavaScript：改寫標題
    final rule = parsed.tocRule;
    if (rule != null && rule.titleJs.trim().isNotEmpty) {
      final titles = await TxtTocRules.applyTitleJs(rule, [for (final c in parsed.chapters) c.$1]);
      for (var i = 0; i < titles.length; i++) {
        parsed.chapters[i] = (titles[i], parsed.chapters[i].$2);
      }
    }
    final comic = parsed.comic;
    final book = Book(
      name: parsed.name,
      author: parsed.author,
      intro: parsed.intro,
      bookUrl:
          'local://${md5Key('$fileName|${bytes.length}|${parsed.name}')}/$fileName',
      origin: localOrigin,
      originName: '本機 ${ext.isEmpty ? 'TXT' : ext.toUpperCase()}',
      totalChapters: parsed.chapters.length,
      lastChapter: parsed.chapters.last.$1,
      type: comic ? 2 : 0,
    );
    final dir = (await BookCache.dirOf(book)).path;
    if (parsed.sourceText != null) await File('$dir/source.txt').writeAsString(parsed.sourceText!);
    if (parsed.images.isNotEmpty) {
      await Directory('$dir/img').create(recursive: true);
      for (final e in parsed.images.entries) {
        await File('$dir/img/${e.key}').writeAsBytes(e.value);
      }
    }
    final toc = <BookChapter>[];
    for (var i = 0; i < parsed.chapters.length; i++) {
      final ch = BookChapter(parsed.chapters[i].$1, '${book.bookUrl}#$i', i);
      toc.add(ch);
      var body = parsed.chapters[i].$2;
      // 漫畫：每行一張圖（漫畫閱讀器的格式）
      if (comic) {
        body = [for (final l in body.split('\n')) if (imageOfLine(l) != null) imageOfLine(l)!].join('\n');
      }
      await BookCache.putContent(book, ch, body);
    }
    await BookCache.saveToc(book, toc);
    if (parsed.cover == null && comic && parsed.images.isNotEmpty) {
      book.coverUrl = 'localfile:img/${parsed.images.keys.first}';
    }
    if (parsed.cover != null) {
      final name = 'cover.${parsed.coverExt}';
      await File('${(await BookCache.dirOf(book)).path}/$name')
          .writeAsBytes(parsed.cover!);
      book.coverUrl = 'localfile:$name';
    }
    return book;
  }

  /// PDF：檔案原樣存起來，用系統內建的 PDF 檢視開啟
  static Future<Book> _importPdf(String fileName, Uint8List bytes) async {
    if (bytes.length < 5 || String.fromCharCodes(bytes.sublist(0, 5)) != '%PDF-') throw Exception('不是 PDF 檔');
    final (name, author) = _nameFromFile(fileName);
    final book = Book(
      name: name,
      author: author,
      bookUrl: 'local://${md5Key('$fileName|${bytes.length}')}/$fileName',
      origin: localOrigin,
      originName: '本機 PDF',
      type: pdfBookType,
      totalChapters: 1,
      lastChapter: '全文',
    );
    await File(await pdfPath(book)).writeAsBytes(bytes);
    await BookCache.saveToc(book, [BookChapter('全文', '${book.bookUrl}#0', 0)]);
    return book;
  }

  static Future<String> pdfPath(Book book) async => '${(await BookCache.dirOf(book)).path}/book.pdf';

  // ───────────────────────── TXT ─────────────────────────

  static String decodeText(Uint8List b) {
    if (b.length >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF) {
      return utf8.decode(b.sublist(3), allowMalformed: true);
    }
    if (b.length >= 2 && b[0] == 0xFF && b[1] == 0xFE) {
      return _utf16(b.sublist(2), little: true);
    }
    if (b.length >= 2 && b[0] == 0xFE && b[1] == 0xFF) {
      return _utf16(b.sublist(2), little: false);
    }
    try {
      return utf8.decode(b);
    } catch (_) {
      try {
        return gbk.decode(b);
      } catch (_) {
        return utf8.decode(b, allowMalformed: true);
      }
    }
  }

  static String _utf16(Uint8List b, {required bool little}) {
    final units = <int>[];
    for (var i = 0; i + 1 < b.length; i += 2) {
      units.add(little ? b[i] | (b[i + 1] << 8) : (b[i] << 8) | b[i + 1]);
    }
    return String.fromCharCodes(units);
  }

  static ParsedBook parseTxt(Uint8List bytes, String fileName) {
    final text =
        decodeText(bytes).replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final (name, author) = _nameFromFile(fileName);
    return splitText(text, name, author)..sourceText = text;
  }

  /// 本機 TXT 換目錄規則重新拆章（[rule] 為 null 時自動挑）。回傳新的目錄。
  static Future<List<BookChapter>> resplit(Book book, TxtTocRule? rule) async {
    final dir = (await BookCache.dirOf(book)).path;
    final src = File('$dir/source.txt');
    final old = await BookCache.loadToc(book) ?? const <BookChapter>[];
    String text;
    if (await src.exists()) {
      text = await src.readAsString();
    } else {
      // 舊版匯入的書沒存原文：用目前的章節接回去
      final buf = StringBuffer();
      for (final c in old) {
        final body = await BookCache.getContent(book, c) ?? '';
        if (c.title != '前言' && !RegExp(r'^第 \d+ 段$').hasMatch(c.title)) buf.writeln(c.title);
        buf.writeln(body);
      }
      text = buf.toString();
      await src.writeAsString(text);
    }
    final parsed = splitText(text, book.name, book.author, rule: rule);
    if (parsed.chapters.isEmpty) throw Exception('讀不到內容');
    var titles = [for (final c in parsed.chapters) c.$1];
    final used = parsed.tocRule;
    if (used != null) titles = await TxtTocRules.applyTitleJs(used, titles);
    for (final c in old) {
      try {
        await File('$dir/${md5Key(c.url)}.txt').delete();
      } catch (_) {}
    }
    final toc = <BookChapter>[];
    for (var i = 0; i < parsed.chapters.length; i++) {
      final ch = BookChapter(titles[i], '${book.bookUrl}#$i', i);
      toc.add(ch);
      await BookCache.putContent(book, ch, parsed.chapters[i].$2);
    }
    await BookCache.saveToc(book, toc);
    book.totalChapters = toc.length;
    book.lastChapter = toc.last.title;
    if (book.durChapterIndex >= toc.length) book.durChapterIndex = toc.length - 1;
    return toc;
  }

  /// 依 TXT 目錄規則把整段文字拆章：沒指定 [rule] 時自動挑找到最多標題的規則；
  /// 都找不到（或規則是按長度分段）就每 6000 字一段
  static ParsedBook splitText(String text, String name, String author,
      {String intro = '', Uint8List? cover, String coverExt = 'jpg', TxtTocRule? rule}) {
    final head = text.length > 3000 ? text.substring(0, 3000) : text;
    final a =
        RegExp(r'作\s*者\s*[:：]\s*([^\s\n]{1,20})').firstMatch(head)?.group(1);
    if (a != null && author.isEmpty) author = a;

    final used = rule ?? TxtTocRules.instance.pick(text);
    final re = used?.regex;
    List<RegExpMatch> matches = const [];
    if (re != null) {
      try {
        matches = re.allMatches(text).where((m) {
          final t = m.group(0)!.trim();
          return t.isNotEmpty && t.length <= 60;
        }).toList();
      } catch (_) {}
    }
    final chapters = <(String, String)>[];
    if (matches.length >= (rule != null ? 1 : 2)) {
      final pre = text.substring(0, matches.first.start).trim();
      if (pre.length > 30) chapters.add(('前言', pre));
      for (var i = 0; i < matches.length; i++) {
        final m = matches[i];
        final end = i + 1 < matches.length ? matches[i + 1].start : text.length;
        final body = text.substring(m.end, end).trim();
        if (body.isEmpty && i + 1 < matches.length) continue; // 卷名之類的空章
        chapters.add((used!.titleOf(m), body));
      }
    } else {
      // 沒有章節標題：每 6000 字左右切一段，盡量切在換行
      var start = 0, n = 1;
      while (start < text.length) {
        var end = (start + 6000).clamp(0, text.length);
        if (end < text.length) {
          final nl = text.indexOf('\n', end);
          if (nl > 0 && nl - end < 1500) end = nl;
        }
        final body = text.substring(start, end).trim();
        if (body.isNotEmpty) chapters.add(('第 ${n++} 段', body));
        start = end;
      }
    }
    return ParsedBook(name, author, chapters, intro: intro, cover: cover, coverExt: coverExt, tocRule: matches.isEmpty ? null : used);
  }

  static (String, String) nameFromFile(String fileName) => _nameFromFile(fileName);

  static (String, String) _nameFromFile(String fileName) {
    var base = fileName.split(RegExp(r'[/\\]')).last;
    final dot = base.lastIndexOf('.');
    if (dot > 0) base = base.substring(0, dot);
    final quoted = RegExp(r'《(.+?)》').firstMatch(base)?.group(1);
    final author =
        RegExp(r'作者\s*[:：]?\s*([^\s\]】)）]+)').firstMatch(base)?.group(1) ?? '';
    var name = quoted ??
        base
            .replaceAll(RegExp(r'[（(\[【].*?[)）\]】]'), '')
            .split(RegExp(r'\s*作者'))
            .first
            .trim();
    if (name.isEmpty) name = base;
    return (name, author);
  }

  // ───────────────────────── EPUB ─────────────────────────

  /// EPUB 裡的路徑解碼：只解 %XX，中文等非 ASCII 字元原樣保留
  /// （Dart 的 Uri.decodeFull 遇到中文檔名會丟例外，整本匯入失敗）
  static String decodeHref(String s) {
    if (!s.contains('%')) return s;
    try {
      return Uri.decodeFull(s);
    } catch (_) {}
    return s.replaceAllMapped(RegExp(r'(?:%[0-9A-Fa-f]{2})+'), (m) {
      final hex = m.group(0)!;
      final bytes = [for (var i = 0; i < hex.length; i += 3) int.parse(hex.substring(i + 1, i + 3), radix: 16)];
      return utf8.decode(bytes, allowMalformed: true);
    });
  }

  /// 找標籤（相容 `opf:item`、`ncx:navPoint` 這類帶前綴的寫法）
  static List<dom.Element> _tags(dom.Node root, String name) {
    final want = name.toLowerCase();
    final out = <dom.Element>[];
    void walk(dom.Node n) {
      for (final c in n.nodes) {
        if (c is dom.Element) {
          final t = (c.localName ?? '').toLowerCase();
          if (t == want || t.endsWith(':$want')) out.add(c);
          walk(c);
        }
      }
    }

    walk(root);
    return out;
  }

  static ParsedBook parseEpub(Uint8List bytes, String fileName) {
    final zip = ZipDecoder().decodeBytes(bytes);
    ArchiveFile? file(String path) {
      final p = _normalize(path);
      return zip.findFile(p) ??
          zip.files
              .where((f) => f.name.toLowerCase() == p.toLowerCase())
              .firstOrNull;
    }

    String read(ArchiveFile f) => decodeText(f.content);

    final container = file('META-INF/container.xml');
    if (container == null) throw Exception('不是有效的 EPUB（缺少 container.xml）');
    final opfPath =
        RegExp(r'full-path="([^"]+)"').firstMatch(read(container))?.group(1);
    final opfFile = opfPath == null ? null : file(opfPath);
    if (opfFile == null) throw Exception('不是有效的 EPUB（找不到 OPF）');
    final base = opfPath!.contains('/')
        ? opfPath.substring(0, opfPath.lastIndexOf('/') + 1)
        : '';
    final opf = html.parse(read(opfFile));

    String meta(String tag) =>
        _tags(opf, tag.split(':').last).where((e) => e.text.trim().isNotEmpty).firstOrNull?.text.trim() ?? '';
    var (name, author) = _nameFromFile(fileName);
    if (meta('dc:title').isNotEmpty) name = meta('dc:title');
    if (meta('dc:creator').isNotEmpty) author = meta('dc:creator');
    final intro = html.parse(meta('dc:description')).body?.text.trim() ?? '';

    final manifest = <String,
        (String, String, String)>{}; // id → (href, media-type, properties)
    for (final it in _tags(opf, 'item')) {
      manifest[it.attributes['id'] ?? ''] = (
        decodeHref(it.attributes['href'] ?? ''),
        it.attributes['media-type'] ?? '',
        it.attributes['properties'] ?? ''
      );
    }

    // 封面
    Uint8List? cover;
    var coverExt = 'jpg';
    // 依序找：EPUB3 cover-image、<meta name="cover">（值可能是 id 也可能是檔名）、
    // id／檔名含 cover 的圖片、guide 的封面頁裡第一張圖
    final coverMeta = _tags(opf, 'meta').where((m) => m.attributes['name'] == 'cover').firstOrNull?.attributes['content'];
    bool isImage((String, String, String) v) =>
        v.$2.startsWith('image/') || RegExp(r'\.(jpe?g|png|gif|webp|bmp)$', caseSensitive: false).hasMatch(v.$1);
    // 書裡明確標示的封面直接採用；猜的（檔名含 cover）要真的是圖片才用
    final declared = <String>[
      ...manifest.entries.where((e) => e.value.$3.split(' ').contains('cover-image')).map((e) => e.value.$1),
      if (coverMeta != null && manifest[coverMeta] != null && isImage(manifest[coverMeta]!)) manifest[coverMeta]!.$1,
      if (coverMeta != null) ...manifest.values.where((v) => v.$1 == coverMeta || v.$1.endsWith('/$coverMeta')).map((v) => v.$1),
    ];
    final guessed = manifest.entries
        .where((e) => isImage(e.value) && (e.key.toLowerCase().contains('cover') || e.value.$1.toLowerCase().contains('cover')))
        .map((e) => e.value.$1);
    for (final (href, sure) in [for (final h in declared) (h, true), for (final h in guessed) (h, false)]) {
      final f = file(base + href);
      if (f == null) continue;
      final sniff = imageExt(f.content);
      if (sniff.isEmpty && !sure) continue;
      cover = f.content;
      coverExt = sniff.isNotEmpty ? sniff : href.split('.').last.toLowerCase();
      break;
    }
    if (cover == null) {
      final guideCover = _tags(opf, 'reference')
          .where((r) => (r.attributes['type'] ?? '').toLowerCase().contains('cover'))
          .firstOrNull
          ?.attributes['href'];
      final pagePath = guideCover == null ? null : _normalize(base + decodeHref(guideCover.split('#').first));
      final page = pagePath == null ? null : file(pagePath);
      if (page != null) {
        final d = html.parse(read(page));
        for (final el in [..._tags(d, 'img'), ..._tags(d, 'image')]) {
          final src = el.attributes['src'] ??
              el.attributes.entries.where((e) => e.key.toString().toLowerCase().endsWith('href')).firstOrNull?.value;
          if (src == null) continue;
          final dir = pagePath!.contains('/') ? pagePath.substring(0, pagePath.lastIndexOf('/') + 1) : '';
          final f = file(_normalize(dir + decodeHref(src.split('#').first)));
          if (f != null && imageExt(f.content).isNotEmpty) {
            cover = f.content;
            coverExt = imageExt(f.content);
            break;
          }
        }
      }
    }

    // 目錄標題：EPUB3 nav 或 EPUB2 ncx
    final titles = <String, String>{};
    void addTitle(String dirOfToc, String href, String title) {
      final path = _normalize(dirOfToc + decodeHref(href.split('#').first));
      if (title.trim().isNotEmpty) titles.putIfAbsent(path, () => title.trim());
    }

    final navItem = manifest.values
        .where((v) => v.$3.split(' ').contains('nav'))
        .firstOrNull;
    final ncxItem = manifest.values
        .where((v) => v.$2 == 'application/x-dtbncx+xml')
        .firstOrNull;
    if (ncxItem != null) {
      final path = base + ncxItem.$1;
      final f = file(path);
      if (f != null) {
        final dir = path.contains('/')
            ? path.substring(0, path.lastIndexOf('/') + 1)
            : '';
        for (final np in _tags(html.parse(read(f)), 'navpoint')) {
          // 只取這個 navPoint 自己的標籤（巢狀的子項目各自處理）
          final label = _tags(np, 'navlabel').firstOrNull;
          final text = label == null ? '' : (_tags(label, 'text').firstOrNull?.text ?? label.text);
          final src = _tags(np, 'content').firstOrNull?.attributes['src'] ?? '';
          addTitle(dir, src, text.replaceAll(RegExp(r'\s+'), ' '));
        }
      }
    }
    if (navItem != null && titles.isEmpty) {
      final path = base + navItem.$1;
      final f = file(path);
      if (f != null) {
        final dir = path.contains('/')
            ? path.substring(0, path.lastIndexOf('/') + 1)
            : '';
        final navDoc = html.parse(read(f));
        final navs = _tags(navDoc, 'nav');
        // 優先用 epub:type="toc" 的目錄，不要 landmarks／page-list
        final toc = navs.where((n) => n.attributes.entries.any((e) => e.key.toString().endsWith('type') && e.value.contains('toc'))).firstOrNull ??
            navs.firstOrNull;
        for (final a in toc == null ? const <dom.Element>[] : _tags(toc, 'a')) {
          addTitle(dir, a.attributes['href'] ?? '', a.text.replaceAll(RegExp(r'\s+'), ' '));
        }
      }
    }

    final chapters = <(String, String)>[];
    final images = <String, Uint8List>{};
    final imageNames = <String, String>{}; // 檔案路徑 → 存檔名
    String? Function(String) imageIn(String chapterPath) => (src) {
          if (src.startsWith('data:') || src.startsWith('http')) return null;
          final dir = chapterPath.contains('/') ? chapterPath.substring(0, chapterPath.lastIndexOf('/') + 1) : '';
          final path = _normalize(dir + decodeHref(src.split('#').first));
          final have = imageNames[path];
          if (have != null) return have;
          final f = file(path);
          if (f == null) return null;
          final bytes = f.content;
          final ext = imageExt(bytes);
          if (ext.isEmpty) return null;
          final name = '${(images.length + 1).toString().padLeft(4, '0')}.$ext';
          images[name] = bytes;
          return imageNames[path] = name;
        };
    final navPath = navItem == null ? null : _normalize(base + navItem.$1);
    // 有些書 spine 是空的：改用 manifest 裡的網頁檔順序
    var refs = [for (final r in _tags(opf, 'itemref')) r.attributes['idref'] ?? ''];
    if (refs.where((r) => manifest[r] != null).isEmpty) {
      refs = [for (final e in manifest.entries) if (e.value.$2.contains('html') || e.value.$1.endsWith('html') || e.value.$1.endsWith('.htm')) e.key];
    }
    for (final idref in refs) {
      final item = manifest[idref];
      final isHtml = item != null &&
          (item.$2.contains('html') || item.$2.contains('oeb') || RegExp(r'\.x?html?$', caseSensitive: false).hasMatch(item.$1));
      if (item == null || !isHtml) continue;
      final path = _normalize(base + item.$1);
      if (path == navPath) continue;
      final f = file(path);
      if (f == null) continue;
      final doc = html.parse(read(f));
      final body = htmlToText(doc.body, image: imageIn(path));
      final title = titles[path] ??
          doc.querySelector('h1, h2, h3')?.text.trim() ??
          doc.getElementsByTagName('title').firstOrNull?.text.trim() ??
          '';
      if (body.trim().isEmpty) continue;
      if (titles[path] == null && chapters.isNotEmpty && title.isEmpty) {
        // 沒有目錄標題的續頁，併進上一章
        final last = chapters.removeLast();
        chapters.add((last.$1, '${last.$2}\n$body'));
        continue;
      }
      chapters.add((
        title.isEmpty ? '第 ${chapters.length + 1} 節' : title,
        _dropLeadingTitle(body, title)
      ));
    }
    return ParsedBook(name, author, chapters,
        intro: intro, cover: cover, coverExt: coverExt, images: images, comic: looksLikeComic(chapters, images.length));
  }

  static String _dropLeadingTitle(String body, String title) {
    final t = title.trim();
    if (t.isEmpty) return body;
    final lines = body.split('\n');
    if (lines.isNotEmpty && lines.first.trim() == t) {
      return lines.skip(1).join('\n').trim();
    }
    return body;
  }

  static String _normalize(String path) {
    final out = <String>[];
    for (final seg in path.split('/')) {
      if (seg.isEmpty || seg == '.') continue;
      if (seg == '..') {
        if (out.isNotEmpty) out.removeLast();
      } else {
        out.add(seg);
      }
    }
    return out.join('/');
  }

  static const _blocks = {
    'p',
    'div',
    'br',
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'li',
    'tr',
    'blockquote',
    'section',
    'article',
    'pre',
    'hr',
  };

  /// 把 HTML 轉成一段一行的純文字
  /// [image]：把圖片的 src 換成存好的檔名（回傳 null 就略過這張圖）
  static String htmlToText(dom.Element? root, {String? Function(String src)? image}) {
    if (root == null) return '';
    final buf = StringBuffer();
    void walk(dom.Node n) {
      if (n is dom.Text) {
        buf.write(n.text.replaceAll(RegExp(r'[ \t\r\n]+'), ' '));
      } else if (n is dom.Element) {
        final tag = n.localName ?? '';
        if (tag == 'script' || tag == 'style' || tag == 'rt' || tag == 'rp' || tag == 'head') return;
        if (image != null && (tag == 'img' || tag == 'image')) {
          // SVG 的 xlink:href 在 html 套件裡的屬性名稱不是一般字串，用名稱比對
          String? attr(String suffix) =>
              n.attributes.entries.where((e) => e.key.toString().toLowerCase().endsWith(suffix)).firstOrNull?.value;
          final src = n.attributes['src'] ?? attr('href') ?? n.attributes['recindex'] ?? '';
          final name = src.isEmpty ? null : image(src);
          if (name != null) buf.write('\n${imgLine(name)}\n');
          return;
        }
        final block = _blocks.contains(tag);
        if (block) buf.write('\n');
        for (final c in n.nodes) {
          walk(c);
        }
        if (block) buf.write('\n');
      }
    }

    walk(root);
    return buf
        .toString()
        .split('\n')
        .map((l) => l.replaceAll(RegExp(r'^[\s　]+|[\s　]+$'), ''))
        .where((l) => l.isNotEmpty)
        .join('\n');
  }
}
