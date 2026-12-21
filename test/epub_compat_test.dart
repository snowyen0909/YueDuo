import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_flutter/services/local_book.dart';

// 1x1 PNG
final _png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==');

Uint8List _epub(Map<String, Object> files) {
  final a = Archive();
  files.forEach((k, v) {
    final b = v is String ? utf8.encode(v) : v as List<int>;
    a.addFile(ArchiveFile(k, b.length, b));
  });
  return Uint8List.fromList(ZipEncoder().encode(a));
}

const _container = '<?xml version="1.0"?><container xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
    '<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>';

String _page(String body) => '<?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title></title></head><body>$body</body></html>';

void main() {
  test('中文檔名、meta cover 寫檔名 id、SVG 封面、ruby', () {
    final b = LocalBook.parseEpub(
        _epub({
          'mimetype': 'application/epub+zip',
          'META-INF/container.xml': _container,
          'OEBPS/content.opf': '''<?xml version="1.0"?>
<package version="2.0" xmlns="http://www.idpf.org/2007/opf"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
<dc:title>測試書</dc:title><dc:creator>某人</dc:creator><meta name="cover" content="封面圖.png"/></metadata>
<manifest>
<item id="封面圖.png" href="Images/封面圖.png" media-type="image/png"/>
<item id="cp" href="Text/封面.xhtml" media-type="application/xhtml+xml"/>
<item id="c1" href="Text/第一章.xhtml" media-type="application/xhtml+xml"/>
<item id="c2" href="Text/%E7%AC%AC%E4%BA%8C%E7%AB%A0.xhtml" media-type="application/xhtml+xml"/>
<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
</manifest><spine toc="ncx"><itemref idref="cp"/><itemref idref="c1"/><itemref idref="c2"/></spine></package>''',
          'OEBPS/toc.ncx': '''<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/"><navMap>
<navPoint id="n1"><navLabel><text>第一章 開始</text></navLabel><content src="Text/第一章.xhtml"/>
  <navPoint id="n2"><navLabel><text>第二章 繼續</text></navLabel><content src="Text/%E7%AC%AC%E4%BA%8C%E7%AB%A0.xhtml"/></navPoint>
</navPoint></navMap></ncx>''',
          'OEBPS/Images/封面圖.png': _png,
          'OEBPS/Text/封面.xhtml': _page('<svg xmlns:xlink="http://www.w3.org/1999/xlink"><image xlink:href="../Images/封面圖.png"/></svg>'),
          'OEBPS/Text/第一章.xhtml': _page('<h1>第一章 開始</h1><p>他看著<ruby>漢字<rt>かんじ</rt></ruby>。</p>'),
          'OEBPS/Text/第二章.xhtml': _page('<p>第二段內容</p>'),
        }),
        'x.epub');
    expect(b.name, '測試書');
    expect(b.author, '某人');
    expect(b.cover, isNotNull);
    final titles = b.chapters.map((c) => c.$1).toList();
    expect(titles, containsAll(['第一章 開始', '第二章 繼續']));
    final c1 = b.chapters.firstWhere((c) => c.$1 == '第一章 開始').$2;
    expect(c1, contains('他看著漢字。'));
    expect(c1, isNot(contains('かんじ')));
  });

  test('opf: 前綴標籤、空 spine 改用 manifest 順序、cover-image 屬性', () {
    final b = LocalBook.parseEpub(
        _epub({
          'META-INF/container.xml': _container,
          'OEBPS/content.opf': '''<?xml version="1.0"?>
<opf:package version="3.0" xmlns:opf="http://www.idpf.org/2007/opf"><opf:metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>前綴書</dc:title></opf:metadata>
<opf:manifest>
<opf:item id="img" href="c.png" media-type="image/png" properties="cover-image"/>
<opf:item id="a" href="a.xhtml" media-type="application/xhtml+xml"/>
<opf:item id="b" href="b.xhtml" media-type="application/xhtml+xml"/>
</opf:manifest><opf:spine></opf:spine></opf:package>''',
          'OEBPS/c.png': _png,
          'OEBPS/a.xhtml': _page('<h2>甲</h2><p>一</p>'),
          'OEBPS/b.xhtml': _page('<h2>乙</h2><p>二</p>'),
        }),
        'y.epub');
    expect(b.name, '前綴書');
    expect(b.cover, isNotNull);
    expect(b.chapters.map((c) => c.$1), ['甲', '乙']);
  });

  test('decodeHref 只解 %XX、保留中文', () {
    expect(LocalBook.decodeHref('Images/QQ截图1.png'), 'Images/QQ截图1.png');
    expect(LocalBook.decodeHref('a%20b/中文%E5%9C%96.png'), 'a b/中文圖.png');
  });
}
