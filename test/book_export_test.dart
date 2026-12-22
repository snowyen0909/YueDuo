import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_flutter/models/book.dart';
import 'package:legado_flutter/services/book_export.dart';

void main() {
  final book = Book.fromJson({'bookUrl': 'https://x/1', 'name': '測試<書>', 'author': '某人', 'origin': 'https://x'});
  final chapters = [('第一章', '　　第一段\n\n第二段 & 符號'), ('第二章', '內容')];

  test('TXT 匯出包含標題與段落', () {
    final s = utf8.decode(BookExport.txt(book, chapters));
    expect(s, contains('測試<書>'));
    expect(s, contains('第一章'));
    expect(s, contains('　　第二段 & 符號'));
  });

  test('EPUB：mimetype 在第一個且不壓縮，章節有跳脫', () {
    final zip = ZipDecoder().decodeBytes(BookExport.epub(book, chapters));
    expect(zip.files.first.name, 'mimetype');
    expect(utf8.decode(zip.files.first.content), 'application/epub+zip');
    final c1 = utf8.decode(zip.findFile('OEBPS/c1.xhtml')!.content);
    expect(c1, contains('<p>第二段 &amp; 符號</p>'));
    final opf = utf8.decode(zip.findFile('OEBPS/content.opf')!.content);
    expect(opf, contains('測試&lt;書&gt;'));
    expect(opf, contains('idref="c2"'));
  });

  test('檔名去掉不合法字元', () {
    expect(BookExport.fileName(book, 'epub'), '測試書.epub');
  });
}
