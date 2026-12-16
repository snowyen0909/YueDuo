import 'package:flutter_test/flutter_test.dart';
import 'package:legado_flutter/models/book.dart';
import 'package:legado_flutter/services/web_reader.dart';
import 'package:shared_preferences/shared_preferences.dart';

const tocHtml = '''<html><head><title>十日終焉最新章節_十日終焉全文閱讀_某某小說網</title>
<meta property="og:novel:book_name" content="十日終焉"><meta property="og:novel:author" content="殺蟲隊隊員">
<meta property="og:image" content="/cover/1.jpg"></head><body>
<div class="nav"><a href="/">首頁</a><a href="/sort/1">玄幻</a><a href="/sort/2">都市</a><a href="/top">排行</a><a href="/full">完本</a></div>
<h1>十日終焉</h1>
<div class="newest"><dl><dd><a href="/b/1/3.html">第三章 謊言</a></dd><dd><a href="/b/1/2.html">第二章 遊戲</a></dd></dl></div>
<div id="list"><dl>
<dd><a href="/b/1/1.html">第一章 空屋</a></dd><dd><a href="/b/1/2.html">第二章 遊戲</a></dd><dd><a href="/b/1/3.html">第三章 謊言</a></dd>
<dd><a href="/b/1/4.html">第四章 規則</a></dd><dd><a href="/b/1/5.html">第五章 羊頭</a></dd><dd><a href="/b/1/6.html">第六章 贏面</a></dd>
</dl></div>
<div class="page"><a href="/b/1/index_2.html">下一頁</a></div>
</body></html>''';

const toc2Html = '''<html><body><div id="list"><dl>
<dd><a href="/b/1/7.html">第七章 十人</a></dd><dd><a href="/b/1/8.html">第八章 天亮</a></dd><dd><a href="/b/1/9.html">第九章 道</a></dd>
<dd><a href="/b/1/10.html">第十章 終焉</a></dd><dd><a href="/b/1/11.html">第十一章 回響</a></dd></dl></div></body></html>''';

String chapterHtml(int n, {String extra = ''}) => '''<html><head><title>第$n章_十日終焉_某某小說網</title></head><body>
<div class="top"><a href="/">首頁</a> &gt; <a href="/b/1/">十日終焉</a></div>
<div class="bookname"><h1>第$n章 標題</h1>
<div class="bottem1"><a href="/b/1/${n - 1}.html">上一章</a><a href="/b/1/">章節目錄</a><a href="/b/1/${n + 1}.html">下一章</a><a href="/mark">加入書籤</a></div></div>
<div class="ad">請記住本站域名，手機閱讀更方便</div>
<div id="content">&nbsp;&nbsp;&nbsp;&nbsp;一個老舊的鎢絲燈被黑色的電線懸在屋子中央，閃爍著昏暗的光芒。<br><br>
&nbsp;&nbsp;&nbsp;&nbsp;靜謐的氣氛猶如墨汁滴入清水，正在房間內暈染蔓延。<br><br>
&nbsp;&nbsp;&nbsp;&nbsp;房間的正中央放著一張大圓桌，看起來已經斑駁不堪，桌子中央立著一尊小小的座鐘。$extra<br><br>
天才一秒記住本站地址
</div>
<div class="bottem2"><a href="/b/1/${n - 1}.html">上一章</a><a href="/b/1/">目錄</a><a href="/b/1/${n + 1}.html">下一章</a></div>
</body></html>''';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('章節頁：抽出正文、去掉雜訊、找到上下章與目錄', () {
    final p = WebReader.analyze(chapterHtml(5), 'https://novel.test/b/1/5.html');
    expect(p.title, '第5章 標題');
    expect(p.next, 'https://novel.test/b/1/6.html');
    expect(p.prev, 'https://novel.test/b/1/4.html');
    expect(p.toc, 'https://novel.test/b/1/');
    expect(p.nextIsPage, isFalse);
    expect(p.text.split('\n'), hasLength(3));
    expect(p.text, startsWith('一個老舊的鎢絲燈'));
    expect(p.text, isNot(contains('記住本站')));
    expect(p.isToc, isFalse);
  });

  test('沒有常見 id 的頁面：挑文字最多、連結最少的區塊', () {
    const body = '''<html><body><div class="menu"><a href="/a">連結一</a><a href="/b">連結二</a><a href="/c">連結三</a></div>
<div class="x"><div class="y"><p>第一段，很長的正文內容，這裡有很多字。</p><p>第二段！還有更多的字，讓它變成正文。</p>
<p>第三段？繼續寫下去，句子要夠長才會被選中。</p><p>第四段。最後一段正文。</p></div></div>
<div class="side"><a href="/1">推薦一</a><a href="/2">推薦二</a></div></body></html>''';
    final p = WebReader.analyze(body, 'https://x.test/1.html');
    expect(p.text.split('\n'), hasLength(4));
    expect(p.text, contains('第三段'));
  });

  test('目錄頁：辨識章節、去重、跟著目錄分頁', () async {
    WebReader.fetcher = (url) async => switch (url) {
          'https://novel.test/b/1/index_2.html' => toc2Html,
          _ => throw Exception('不該抓 $url'),
        };
    final p = WebReader.analyze(tocHtml, 'https://novel.test/b/1/');
    expect(p.isToc, isTrue);
    expect(p.chapters.first.title, '第一章 空屋');
    expect(p.chapters, hasLength(6));
    expect(p.bookName, '十日終焉');
    expect(p.author, '殺蟲隊隊員');
    expect(p.cover, 'https://novel.test/cover/1.jpg');
    final all = await WebReader.tocFrom('https://novel.test/b/1/', html: tocHtml);
    expect(all, hasLength(11));
    expect(all.last.title, '第十一章 回響');
    expect(all.last.index, 10);
  });

  test('從章節頁加入書架：自動找到目錄，定位到目前這章', () async {
    WebReader.fetcher = (url) async => switch (url) {
          'https://novel.test/b/1/' => tocHtml,
          'https://novel.test/b/1/index_2.html' => toc2Html,
          _ => chapterHtml(int.parse(RegExp(r'(\d+)\.html').firstMatch(url)!.group(1)!)),
        };
    final (book, toc, i) = await WebReader.bookFromPage('https://novel.test/b/1/3.html', chapterHtml(3));
    expect(book.name, '十日終焉');
    expect(book.origin, webOrigin);
    expect(book.tocUrl, 'https://novel.test/b/1/');
    expect(toc, hasLength(11));
    expect(i, 2);
    final text = await WebReader.chapterText(book, toc[4]);
    expect(text, contains('座鐘'));
  });

  test('表格排版的目錄（一格一章）也認得出來；作者從頁面文字找', () {
    final rows = [
      for (var r = 0; r < 4; r++)
        '<tr>${[for (var c = 1; c <= 4; c++) '<td><a href="/Book/Read/9,${r * 4 + c}">第${r * 4 + c}章 標題</a></td>'].join()}</tr>'
    ].join();
    final body = '<html><body><h1>表格書</h1><table><tr><td>作者:<a href="/List/x">某人</a> 分類: 遊戲</td></tr></table>'
        '<div id="tbchapterlist"><table>$rows</table></div></body></html>';
    final p = WebReader.analyze(body, 'https://t.test/Book/Chapter/9');
    expect(p.chapters, hasLength(16));
    expect(p.bookName, '表格書');
    expect(p.author, '某人');
  });

  test('同一章分好幾頁時接起來', () async {
    String part(int n, bool more) => '''<html><body><h1>第一章</h1><div id="content">這是第$n頁的正文，內容很長很長，足夠被當成正文。這是第$n頁的正文，內容很長很長，足夠被當成正文。
這是第$n頁的正文，內容很長很長，足夠被當成正文。這是第$n頁的正文，內容很長很長，足夠被當成正文。</div>
${more ? '<a href="/c/1_${n + 1}.html">下一頁</a>' : '<a href="/c/2.html">下一章</a>'}</body></html>''';
    WebReader.fetcher = (url) async => url.endsWith('1_2.html') ? part(2, true) : part(3, false);
    final text = await WebReader.chapterText(Book(name: 'x', bookUrl: 'u', origin: webOrigin), BookChapter('第一章', 'https://n.test/c/1.html', 0),
        html: part(1, true));
    expect(text, contains('第1頁'));
    expect(text, contains('第2頁'));
    expect(text, contains('第3頁'));
  });

  test('沒有目錄頁：沿著下一章接下去', () async {
    WebReader.fetcher = (url) async => chapterHtml(int.parse(RegExp(r'(\d+)\.html').firstMatch(url)!.group(1)!))
        .replaceAll('<a href="/b/1/">章節目錄</a>', '')
        .replaceAll('<a href="/b/1/">目錄</a>', '');
    final first = await WebReader.fetch('https://novel.test/b/1/1.html');
    final (book, toc, _) = await WebReader.bookFromPage('https://novel.test/b/1/1.html', first);
    expect(book.tocUrl, isEmpty);
    expect(toc, hasLength(1));
    expect(await WebReader.extendChain(book, toc, null), isTrue);
    expect(toc, hasLength(2));
    expect(toc[1].url, 'https://novel.test/b/1/2.html');
  });

  test('遮蔽的區塊不會進正文', () {
    final p = WebReader.analyze(chapterHtml(5, extra: '<span class="adv">廣告文字在這裡</span>'), 'https://novel.test/b/1/5.html',
        block: ['span.adv']);
    expect(p.text, isNot(contains('廣告文字')));
  });
}
