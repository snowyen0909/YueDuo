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
  ParsedBook(this.name, this.author, this.chapters,
      {this.intro = '', this.cover, this.coverExt = 'jpg', this.images = const {}, this.comic = false});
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

  static final _chapterLine = RegExp(
    r'^[ \t　]*('
    r'第[0-9０-９零〇一二两兩三四五六七八九十百千万萬]+[章节節回卷集部篇話话幕][^\n]{0,30}'
    r'|(?:chapter|Chapter|CHAPTER)\s*\d+[^\n]{0,30}'
    r'|(?:序章|序言|序|楔子|引子|前言|尾声|尾聲|后记|後記|终章|終章|番外)[^\n]{0,24}'
    r')[ \t　]*$',
    multiLine: true,
  );

  static ParsedBook parseTxt(Uint8List bytes, String fileName) {
    final text =
        decodeText(bytes).replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final (name, author) = _nameFromFile(fileName);
    return splitText(text, name, author);
  }

  /// 依章節標題（第X章、Chapter N…）把整段文字拆章；找不到就每 6000 字一段
  static ParsedBook splitText(String text, String name, String author,
      {String intro = '', Uint8List? cover, String coverExt = 'jpg'}) {
    final head = text.length > 3000 ? text.substring(0, 3000) : text;
    final a =
        RegExp(r'作\s*者\s*[:：]\s*([^\s\n]{1,20})').firstMatch(head)?.group(1);
    if (a != null && author.isEmpty) author = a;

    final matches = _chapterLine
        .allMatches(text)
        .where((m) => m.group(0)!.trim().length <= 40)
        .toList();
    final chapters = <(String, String)>[];
    if (matches.length >= 2) {
      final pre = text.substring(0, matches.first.start).trim();
      if (pre.length > 30) chapters.add(('前言', pre));
      for (var i = 0; i < matches.length; i++) {
        final m = matches[i];
        final end = i + 1 < matches.length ? matches[i + 1].start : text.length;
        final body = text.substring(m.end, end).trim();
        if (body.isEmpty && i + 1 < matches.length) continue; // 卷名之類的空章
        chapters.add((m.group(0)!.trim(), body));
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
    return ParsedBook(name, author, chapters, intro: intro, cover: cover, coverExt: coverExt);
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
        opf.getElementsByTagName(tag).firstOrNull?.text.trim() ?? '';
    var (name, author) = _nameFromFile(fileName);
    if (meta('dc:title').isNotEmpty) name = meta('dc:title');
    if (meta('dc:creator').isNotEmpty) author = meta('dc:creator');
    final intro = html.parse(meta('dc:description')).body?.text.trim() ?? '';

    final manifest = <String,
        (String, String, String)>{}; // id → (href, media-type, properties)
    for (final it in opf.getElementsByTagName('item')) {
      manifest[it.attributes['id'] ?? ''] = (
        Uri.decodeFull(it.attributes['href'] ?? ''),
        it.attributes['media-type'] ?? '',
        it.attributes['properties'] ?? ''
      );
    }

    // 封面
    Uint8List? cover;
    var coverExt = 'jpg';
    var coverId = opf
        .getElementsByTagName('meta')
        .where((m) => m.attributes['name'] == 'cover')
        .firstOrNull
        ?.attributes['content'];
    coverId ??= manifest.entries
        .where((e) => e.value.$3.contains('cover-image'))
        .firstOrNull
        ?.key;
    final coverItem = manifest[coverId];
    if (coverItem != null && coverItem.$2.startsWith('image/')) {
      final f = file(base + coverItem.$1);
      if (f != null) {
        cover = f.content;
        coverExt = coverItem.$1.split('.').last.toLowerCase();
      }
    }

    // 目錄標題：EPUB3 nav 或 EPUB2 ncx
    final titles = <String, String>{};
    void addTitle(String dirOfToc, String href, String title) {
      final path = _normalize(dirOfToc + Uri.decodeFull(href.split('#').first));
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
        for (final np in html.parse(read(f)).getElementsByTagName('navpoint')) {
          final label = np.getElementsByTagName('text').firstOrNull?.text ?? '';
          final src = np
                  .getElementsByTagName('content')
                  .firstOrNull
                  ?.attributes['src'] ??
              '';
          addTitle(dir, src, label);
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
        for (final a in html.parse(read(f)).querySelectorAll('nav a')) {
          addTitle(dir, a.attributes['href'] ?? '', a.text);
        }
      }
    }

    final chapters = <(String, String)>[];
    final images = <String, Uint8List>{};
    final imageNames = <String, String>{}; // 檔案路徑 → 存檔名
    String? Function(String) imageIn(String chapterPath) => (src) {
          if (src.startsWith('data:') || src.startsWith('http')) return null;
          final dir = chapterPath.contains('/') ? chapterPath.substring(0, chapterPath.lastIndexOf('/') + 1) : '';
          final path = _normalize(dir + Uri.decodeFull(src.split('#').first));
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
    for (final ref in opf.getElementsByTagName('itemref')) {
      final item = manifest[ref.attributes['idref']];
      if (item == null || !item.$2.contains('html')) continue;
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
        if (tag == 'script' || tag == 'style') return;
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
