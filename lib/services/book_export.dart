// 把已快取的章節匯出成 TXT 或 EPUB（只讀本機快取，不上網）。

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../models/book.dart';
import 'chapter_loader.dart';
import 'local_book.dart' show imageOfLine;

class BookExport {
  /// 讀出已快取的章節（標題, 正文）；回傳內容與缺少的章數
  static Future<(List<(String, String)>, int)> collect(Book book, List<BookChapter> chapters,
      {void Function(int done, int total)? onProgress}) async {
    final out = <(String, String)>[];
    var missing = 0;
    for (var i = 0; i < chapters.length; i++) {
      final text = await ChapterLoader.loadLocal(book, chapters, i);
      if (text == null) {
        missing++;
      } else {
        out.add((chapters[i].title, text));
      }
      onProgress?.call(i + 1, chapters.length);
    }
    return (out, missing);
  }

  static List<String> _paras(String text) => text
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty && imageOfLine(l) == null)
      .toList();

  static Uint8List txt(Book book, List<(String, String)> chapters) {
    final b = StringBuffer()
      ..writeln(book.name)
      ..writeln(book.author.isEmpty ? '' : '作者：${book.author}')
      ..writeln();
    for (final (title, text) in chapters) {
      b
        ..writeln(title)
        ..writeln();
      for (final p in _paras(text)) {
        b.writeln('　　$p');
      }
      b.writeln();
    }
    return Uint8List.fromList(utf8.encode(b.toString()));
  }

  static String _esc(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');

  static Uint8List epub(Book book, List<(String, String)> chapters) {
    final a = Archive();
    void add(String name, String content, {bool store = false}) {
      final bytes = utf8.encode(content);
      a.addFile(store ? ArchiveFile.noCompress(name, bytes.length, bytes) : ArchiveFile(name, bytes.length, bytes));
    }

    final id = 'urn:yueduo:${book.bookUrl.hashCode.toUnsigned(32)}';
    final title = _esc(book.name);
    final author = _esc(book.author);
    // mimetype 必須是第一個檔案而且不壓縮
    add('mimetype', 'application/epub+zip', store: true);
    add('META-INF/container.xml', '''<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>''');
    add('OEBPS/style.css', 'body{line-height:1.8;margin:0 4%;}h2{text-align:center;margin:1.5em 0 1em;}p{text-indent:2em;margin:0 0 .6em;}');

    final manifest = StringBuffer(), spine = StringBuffer(), nav = StringBuffer(), ncx = StringBuffer();
    for (var i = 0; i < chapters.length; i++) {
      final (t, text) = chapters[i];
      final name = 'c${i + 1}.xhtml';
      final body = StringBuffer()..write('<h2>${_esc(t)}</h2>');
      for (final p in _paras(text)) {
        body.write('<p>${_esc(p)}</p>');
      }
      add('OEBPS/$name', '''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" lang="zh">
<head><meta charset="UTF-8"/><title>${_esc(t)}</title><link rel="stylesheet" href="style.css"/></head>
<body>$body</body></html>''');
      manifest.writeln('<item id="c${i + 1}" href="$name" media-type="application/xhtml+xml"/>');
      spine.writeln('<itemref idref="c${i + 1}"/>');
      nav.writeln('<li><a href="$name">${_esc(t)}</a></li>');
      ncx.writeln('<navPoint id="n${i + 1}" playOrder="${i + 1}"><navLabel><text>${_esc(t)}</text></navLabel><content src="$name"/></navPoint>');
    }
    add('OEBPS/nav.xhtml', '''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" lang="zh">
<head><meta charset="UTF-8"/><title>目錄</title></head>
<body><nav epub:type="toc" id="toc"><h1>目錄</h1><ol>
$nav</ol></nav></body></html>''');
    add('OEBPS/toc.ncx', '''<?xml version="1.0" encoding="UTF-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
<head><meta name="dtb:uid" content="$id"/></head>
<docTitle><text>$title</text></docTitle>
<navMap>
$ncx</navMap></ncx>''');
    final modified = DateTime.now().toUtc().toIso8601String().split('.').first;
    add('OEBPS/content.opf', '''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid" xml:lang="zh">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
<dc:identifier id="bookid">$id</dc:identifier>
<dc:title>$title</dc:title>
<dc:creator>$author</dc:creator>
<dc:language>zh</dc:language>
<meta property="dcterms:modified">${modified}Z</meta>
</metadata>
<manifest>
<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
<item id="css" href="style.css" media-type="text/css"/>
$manifest</manifest>
<spine toc="ncx">
$spine</spine>
</package>''');
    return Uint8List.fromList(ZipEncoder().encode(a));
  }

  /// 檔名不能有的字元拿掉
  static String fileName(Book book, String ext) =>
      '${book.name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '').trim().isEmpty ? 'book' : book.name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '').trim()}.$ext';
}
