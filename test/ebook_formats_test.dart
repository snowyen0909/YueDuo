import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_flutter/services/ebook_formats.dart';

Uint8List be16(int v) => Uint8List(2)..buffer.asByteData().setUint16(0, v);
Uint8List be32(int v) => Uint8List(4)..buffer.asByteData().setUint32(0, v);
Uint8List le16(int v) => Uint8List(2)..buffer.asByteData().setUint16(0, v, Endian.little);
Uint8List le32(int v) => Uint8List(4)..buffer.asByteData().setUint32(0, v, Endian.little);

/// 做一個最小的 MOBI 檔（不壓縮、UTF-8、有書名與作者）
Uint8List makeMobi(String htmlText, {String title = '測試書', String author = '某作者', int compression = 1, List<Uint8List>? records}) {
  final text = utf8.encode(htmlText);
  final textRecs = records ?? [Uint8List.fromList(text)];
  final name = utf8.encode(title);
  // EXTH：100 作者
  final a = utf8.encode(author);
  final exth = BytesBuilder()
    ..add(ascii.encode('EXTH'))
    ..add(be32(12 + 8 + a.length))
    ..add(be32(1))
    ..add(be32(100))
    ..add(be32(8 + a.length))
    ..add(a);
  const headerLen = 0xE8;
  final r0 = Uint8List(16 + headerLen + exth.length + name.length + 4);
  final h = r0.buffer.asByteData();
  h.setUint16(0, compression);
  h.setUint32(4, text.length);
  h.setUint16(8, textRecs.length);
  h.setUint16(10, 4096);
  r0.setAll(16, ascii.encode('MOBI'));
  h.setUint32(20, headerLen);
  h.setUint32(28, 65001);
  h.setUint32(36, 6);
  h.setUint32(84, 16 + headerLen + exth.length);
  h.setUint32(88, name.length);
  h.setUint32(108, 0xFFFFFFFF);
  h.setUint32(128, 0x40);
  h.setUint16(0xF2, 0);
  r0.setAll(16 + headerLen, exth.toBytes());
  r0.setAll(16 + headerLen + exth.length, name);
  final recs = [r0, ...textRecs];
  final head = Uint8List(78 + recs.length * 8 + 2);
  head.buffer.asByteData().setUint16(76, recs.length);
  var off = head.length;
  for (var i = 0; i < recs.length; i++) {
    head.buffer.asByteData().setUint32(78 + i * 8, off);
    off += recs[i].length;
  }
  return (BytesBuilder()
        ..add(head)
        ..add([for (final r in recs) ...r]))
      .toBytes();
}

void main() {
  test('PalmDOC 解壓縮：字面、距離複製、空白加字元', () {
    final out = palmDocDecompress(Uint8List.fromList([0x61, 0x62, 0x63, 0x80, 0x1B, 0xE1, 0x02, 0x41, 0x42]));
    expect(latin1.decode(out), 'abcabcabc aAB');
  });

  test('MOBI：依書內目錄（filepos）拆章，讀出書名作者', () {
    const pre = '<html><body><h2>目錄</h2><p><a filepos=0000000300>第一章 開始</a></p><p><a filepos=0000000400>第二章 結束</a></p>';
    var body = pre.padRight(300);
    body += '<mbp:pagebreak/><h2>第一章 開始</h2><p>第一章的正文。</p>'.padRight(100);
    body += '<mbp:pagebreak/><h2>第二章 結束</h2><p>第二章的正文。</p></body></html>';
    // filepos 是位元組位置：用 ASCII 填充讓位置對齊（中文是多位元組，調整內容使之對齊）
    final bytes = utf8.encode(body);
    final p1 = bytes.indexOf(utf8.encode('<mbp:pagebreak/>').first, 300);
    expect(p1, greaterThanOrEqualTo(300));
    final book = MobiBook.parse(makeMobi(body), 'x.mobi');
    expect(book.name, '測試書');
    expect(book.author, '某作者');
    expect(book.chapters.length, 2);
    expect(book.chapters[0].$1, '第一章 開始');
    expect(book.chapters[1].$2, contains('第二章的正文'));
  });

  test('MOBI：沒有目錄時依分頁符號拆章', () {
    const body = '<html><body><h2>序</h2><p>序的內容。</p><mbp:pagebreak/><h2>第一回</h2><p>正文。</p></body></html>';
    final book = MobiBook.parse(makeMobi(body), 'y.mobi');
    expect(book.chapters.map((e) => e.$1), ['序', '第一回']);
  });

  test('MOBI：有 DRM 的會說明打不開', () {
    final b = makeMobi('<p>x</p>');
    final r0 = b.buffer.asByteData().getUint32(78);
    b.buffer.asByteData().setUint16(r0 + 12, 2);
    expect(() => MobiBook.parse(b, 'drm.azw'), throwsA(predicate((e) => '$e'.contains('DRM'))));
  });

  test('UMD：讀出書名、作者、章節', () {
    List<int> seg(int id, List<int> data) => [0x23, ...le16(id), 0, 5 + data.length, ...data];
    List<int> blk(List<int> data) => [0x24, ...le32(0x1234), ...le32(9 + data.length), ...data];
    List<int> u16(String s) => [for (final c in s.codeUnits) ...le16(c)];
    final text = '第一章 開始 這是第一章。 第二章 結束 這是第二章。';
    final raw = u16(text);
    final ch2 = u16('第一章 開始 這是第一章。 ').length;
    final titles = <int>[for (final t in ['第一章 開始', '第二章 結束']) ...[u16(t).length, ...u16(t)]];
    final file = <int>[
      0x89, 0x9B, 0x9A, 0xDE,
      ...seg(1, [1, 0, 0]),
      ...seg(2, u16('UMD 測試')),
      ...seg(3, u16('寫書人')),
      ...seg(0x83, le32(0x1111)), ...blk([...le32(0), ...le32(ch2)]),
      ...seg(0x84, le32(0x2222)), ...blk(titles),
      ...blk(const ZLibEncoder().encode(raw)),
    ];
    final book = UmdBook.parse(Uint8List.fromList(file), 'a.umd');
    expect(book.name, 'UMD 測試');
    expect(book.author, '寫書人');
    expect(book.chapters.map((e) => e.$1), ['第一章 開始', '第二章 結束']);
    expect(book.chapters[1].$2, contains('這是第二章'));
  });
}
