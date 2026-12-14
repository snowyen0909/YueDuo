import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:fast_gbk/fast_gbk.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_flutter/services/local_book.dart';

Uint8List _epub() {
  final a = Archive();
  void add(String name, String text) {
    final b = utf8.encode(text);
    a.addFile(ArchiveFile(name, b.length, b));
  }

  add('mimetype', 'application/epub+zip');
  add('META-INF/container.xml',
      '<container><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>');
  add('OEBPS/content.opf', '''<package><metadata>
<dc:title>測試之書</dc:title><dc:creator>某作者</dc:creator><dc:description>&lt;p&gt;一本書&lt;/p&gt;</dc:description>
<meta name="cover" content="cov"/></metadata>
<manifest>
<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
<item id="cov" href="img/c.jpg" media-type="image/jpeg"/>
<item id="c1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>
<item id="c1b" href="text/ch1b.xhtml" media-type="application/xhtml+xml"/>
<item id="c2" href="text/ch%202.xhtml" media-type="application/xhtml+xml"/>
</manifest><spine><itemref idref="c1"/><itemref idref="c1b"/><itemref idref="c2"/></spine></package>''');
  add('OEBPS/toc.ncx', '''<ncx><navMap>
<navPoint><navLabel><text>第一章 開始</text></navLabel><content src="text/ch1.xhtml"/></navPoint>
<navPoint><navLabel><text>第二章 結束</text></navLabel><content src="text/ch 2.xhtml#x"/></navPoint>
</navMap></ncx>''');
  add('OEBPS/img/c.jpg', 'JPEGDATA');
  add('OEBPS/text/ch1.xhtml', '<html><body><h1>第一章 開始</h1><p>第一段</p><p>　第二段 </p></body></html>');
  add('OEBPS/text/ch1b.xhtml', '<html><body><p>續頁內容</p></body></html>');
  add('OEBPS/text/ch 2.xhtml', '<html><body><div>最後<br/>一行</div></body></html>');
  return Uint8List.fromList(ZipEncoder().encode(a));
}

void main() {
  test('TXT 依章節標題拆章、GBK 自動辨識', () {
    const text = '作者：小明\n這是書的前言，介紹一下這本書在講什麼，內容有點長所以會成為一個獨立的章節。這是書的前言。\n'
        '第一章 起點\n內容一\n內容一之二\n第2章 中段\n內容二\n  第十二回　終局  \n內容三\n';
    for (final bytes in [utf8.encode(text), gbk.encode(text.replaceAll('這', '这').replaceAll('個', '个'))]) {
      final b = LocalBook.parseTxt(Uint8List.fromList(bytes), '《好書》.txt');
      expect(b.name, '好書');
      expect(b.author, '小明');
      expect(b.chapters.map((c) => c.$1).toList(), ['前言', '第一章 起點', '第2章 中段', '第十二回　終局']);
      expect(b.chapters[1].$2, '內容一\n內容一之二');
    }
  });

  test('TXT 沒有章節時按長度分段', () {
    final text = List.filled(2000, '一行文字內容\n').join();
    final b = LocalBook.parseTxt(Uint8List.fromList(utf8.encode(text)), '雜記 作者：某人.txt');
    expect(b.name, '雜記');
    expect(b.author, '某人');
    expect(b.chapters.length, greaterThan(2));
    expect(b.chapters.first.$1, '第 1 段');
    expect(b.chapters.map((c) => c.$2).join('\n').length, text.trim().length);
  });

  test('EPUB 讀取書名、作者、封面、目錄標題並合併續頁', () {
    final b = LocalBook.parseEpub(_epub(), 'x.epub');
    expect(b.name, '測試之書');
    expect(b.author, '某作者');
    expect(b.intro, '一本書');
    expect(utf8.decode(b.cover!), 'JPEGDATA');
    expect(b.chapters.map((c) => c.$1).toList(), ['第一章 開始', '第二章 結束']);
    expect(b.chapters[0].$2, '第一段\n第二段\n續頁內容');
    expect(b.chapters[1].$2, '最後\n一行');
  });
}
