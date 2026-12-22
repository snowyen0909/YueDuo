import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legado_flutter/engine/analyze_rule.dart';
import 'package:legado_flutter/engine/analyze_url.dart';
import 'package:legado_flutter/engine/web_book.dart';
import 'package:legado_flutter/models/book_source.dart';
import 'package:legado_flutter/models/book.dart';

void main() {
  const html = '<ul><li data-id="u@a">甲</li><li>乙</li><li>丙</li><li>丁</li></ul>';
  test('範圍限制在現有元素，去重並保留順序，步長零不會無限迴圈', () {
    final ar = AnalyzeRule(html);
    expect(ar.getString('tag.li[3:1,2,0]@text'), '丁\n丙\n乙\n甲');
    expect(ar.getString('tag.li[0:99:0]@text'), '甲');
    expect(ar.getString('tag.li[-99:99999999:2]@text'), '甲\n丙');
    expect(ar.getString('tag.li[!1:2]@text'), '甲\n丁');
    expect(ar.getString('tag.li[:: -1]@text'), '甲\n丁');
    expect(ar.getString('tag.li[--]@text'), '');
  });
  test('選擇器引號內的 @ 不是屬性分隔符號', () {
    final ar = AnalyzeRule(html);
    expect(ar.getString('li[data-id="u@a"]@text'), '甲');
    expect(ar.getElements('li[data-id="u@a"]'), hasLength(1));
    expect(ar.getString('@css:li[data-id="u@a"]'), '甲');
  });
  test('Jsoup 正則屬性、區塊空白與正文替換保留群組', () {
    final ar = AnalyzeRule('<a href="/book/12">甲<br>乙<script>x()</script></a>');
    expect(ar.getString(r'@css:a[href~="/book/[0-9]+"]@text'), '甲 乙');
    expect(AnalyzeRule.replaceContent('甲123乙', r'##甲(\d+)乙##第$1章'), '第123章');
  });
  test('階段式正則清單、可選群組、欄位替換與原文擷取', () {
    final ar = AnalyzeRule('0:外面;[1:甲;2:乙/作者;]');
    final rows = ar.getElements(r':\[[^\]]+\]&&(\d+):([^/;]+)(?:/([^;]+))?;');
    expect(rows, hasLength(2));
    expect(ar.child(rows.first).getString(r'$2-$3'), '甲-');
    expect(ar.child(rows.last).getString(r'$2/$3##作者##乙作者'), '乙/乙作者');
    expect(ar.getString(r'##(?i)(\d+):甲##$1###'), '1');
    expect(ar.getElements(':('), isEmpty);
  });
  test('暫存變數繼承、讀寫 JS 互通、每筆獨立', () {
    final ar = AnalyzeRule(html);
    final items = ar.getElements('@put:{"first":"tag.li.0@text"}tag.li');
    final a = ar.child(items[1]);
    expect(a.getString("@put:{current:'text'}@get:{first}/@get:{current}"), '甲/乙');
    expect(a.getString('@js:java.get("current")'), '乙');
    a.getString('@js:java.put("memo","記錄")');
    expect(a.getString('@get:{memo}'), '記錄');
    expect(ar.child(items[2]).getString('@get:{memo}'), '');
  });
  test('漫畫延遲圖片不採用占位圖，保留圖片順序與網址查詢參數', () async {
    final old = AnalyzeUrl.client;
    addTearDown(() => AnalyzeUrl.client = old);
    AnalyzeUrl.client = MockClient((_) async =>
        http.Response('<main><img src="blank.gif" data-src="/a?x=1&amp;y=2"><img data-original="/b"></main>', 200));
    final web = WebBook(BookSource({
      'bookSourceType': 2,
      'ruleContent': {'content': 'tag.main@html'}
    }));
    final urls = await web.getContentRaw(BookChapter('1', 'https://books.example/read', 0));
    expect(urls, 'https://books.example/a?x=1&y=2\nhttps://books.example/b');
  });
  test('由搜尋、詳情、倒序目錄讀到分頁正文，保留書名和絕對網址', () async {
    final old = AnalyzeUrl.client;
    addTearDown(() => AnalyzeUrl.client = old);
    final pages = {
      '/search': '7|春日;8|夏天;',
      '/book/7': '<h1>春日</h1><a href="/toc">目錄</a>',
      '/toc': '2:雨;1:晴;',
      '/read/1': '<div>第一頁</div><a href="1b">繼續</a><a href="1b">重複</a><a href="1c">末頁</a>',
      '/read/1c': '<div>第三頁</div><a href="1">第一頁</a>',
      '/read/1b': '<div>第二頁</div><a href="2">下一章</a>',
    };
    AnalyzeUrl.client = MockClient(
        (req) async => http.Response(pages[req.url.path]!, 200, headers: {'content-type': 'text/html; charset=utf-8'}));
    final web = WebBook(BookSource({
      'bookSourceUrl': 'https://books.example',
      'searchUrl': '/search?q={{key}}',
      'ruleSearch': {
        'bookList': r':(\d+)\|([^;]+);',
        'name': r'$2',
        'bookUrl': r'''$1@js:java.put("bid",result);"/book/"+result'''
      },
      'ruleBookInfo': {'name': 'tag.h1@text', 'tocUrl': 'tag.a@href'},
      'ruleToc': {
        'chapterList': r'-:(\d+):([^;]+);',
        'chapterName': r'$2',
        'chapterUrl': r'''$1@js:java.put("cid",result);"/read/"+result'''
      },
      'ruleContent': {'content': 'tag.div@html', 'nextContentUrl': 'tag.a@href'},
    }));
    final books = await web.search('春');
    expect(books.map((b) => b.name), ['春日', '夏天']);
    final book = books.first;
    expect(book.bookUrl, 'https://books.example/book/7');
    expect(book.copy().ruleVariables['bid'], '7');
    expect(books.last.ruleVariables['bid'], '8');
    expect(book.toJson(), isNot(contains('ruleVariables')));
    await web.getBookInfo(book);
    final toc = await web.getToc(book);
    expect(toc.map((c) => c.title), ['晴', '雨']);
    final rule = AnalyzeRule('', source: web.source, book: book, chapter: toc.first);
    expect(rule.getString('@get:{bid}/@get:{cid}'), '7/1');
    final text = await web.getContent(toc.first, book: book, nextChapterUrl: toc.last.url);
    expect(text, contains('第一頁'));
    expect(text, endsWith('第三頁'));
    expect('第二頁'.allMatches(text), hasLength(1));
  });
}
