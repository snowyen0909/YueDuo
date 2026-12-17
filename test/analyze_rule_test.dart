import 'package:flutter_test/flutter_test.dart';
import 'package:legado_flutter/engine/analyze_rule.dart';
import 'package:legado_flutter/engine/analyze_url.dart';

const html = '''
<html><body>
<div class="list">
  <div class="item odd"><a href="/book/1.html">書一</a><span class="author">作者：甲</span></div>
  <div class="item"><a href="/book/2.html">書二</a><span class="author">作者：乙</span></div>
  <div class="item odd"><a href="/book/3.html">書三</a><span class="author">作者：丙</span></div>
</div>
<div id="content">第一段<br>第二段<br/>&nbsp;&nbsp;第三段<script>ad()</script></div>
<a id="next" href="2_2.html">下一頁</a>
</body></html>
''';

const json = '''
{"code":0,"data":{"list":[
  {"name":"書一","author":"甲","id":11},
  {"name":"書二","author":"乙","id":22}
]}}
''';

void main() {
  const base = 'https://example.com/search?q=x';

  group('預設語法', () {
    final ar = AnalyzeRule(html, baseUrl: base);

    test('class 清單', () {
      expect(ar.getElements('class.item').length, 3);
      expect(ar.getElements('class.item odd').length, 2);
    });

    test('索引與排除', () {
      final first = AnalyzeRule(ar.getElements('class.item.0').first);
      expect(first.getString('tag.a@text'), '書一');
      final last = AnalyzeRule(ar.getElements('class.item.-1').first);
      expect(last.getString('tag.a@text'), '書三');
      expect(ar.getElements('class.item!0').length, 2);
      expect(ar.getElements('class.item[0,2]').length, 2);
      expect(ar.getElements('class.item[1:2]').length, 2);
      expect(ar.getElements('-class.item').length, 3);
    });

    test('取屬性並轉絕對網址', () {
      final e = AnalyzeRule(ar.getElements('class.item').first, baseUrl: base);
      expect(e.getString('tag.a@href', isUrl: true), 'https://example.com/book/1.html');
      expect(e.getString('tag.a.0@text'), '書一');
    });

    test('正則替換', () {
      final e = AnalyzeRule(ar.getElements('class.item').first);
      expect(e.getString('class.author@text##作者：'), '甲');
      expect(e.getString(r'class.author@text##作者：(.+)##$1###'), '甲');
    });

    test('|| 與 &&', () {
      final e = AnalyzeRule(ar.getElements('class.item').first);
      expect(e.getString('class.nothing@text||tag.a@text'), '書一');
      expect(e.getString('tag.a@text&&class.author@text'), '書一\n作者：甲');
    });

    test('id 與 next', () {
      expect(ar.getString('id.next@href', isUrl: true), 'https://example.com/2_2.html');
    });

    test('正文 html 格式化', () {
      final c = HtmlFormatter.format(ar.getString('id.content@html'));
      expect(c, '　　第一段\n　　第二段\n　　第三段');
    });
  });

  group('CSS', () {
    final ar = AnalyzeRule(html, baseUrl: base);
    test('@css:', () {
      expect(ar.getElements('@css:.list > .item').length, 3);
      expect(ar.getString('@css:.item.odd a@href'), '/book/1.html\n/book/3.html');
      expect(ar.getString('@css:#next@text'), '下一頁');
    });
  });

  group('JSONPath', () {
    final ar = AnalyzeRule(json, baseUrl: 'https://api.example.com/s');
    test('清單與欄位', () {
      final list = ar.getElements(r'$.data.list[*]');
      expect(list.length, 2);
      final b = AnalyzeRule(list.first, baseUrl: 'https://api.example.com/s');
      expect(b.getString(r'$.name'), '書一');
      expect(b.getString('author'), '甲');
      expect(b.getString(r'https://api.example.com/book/{$.id}', isUrl: true),
          'https://api.example.com/book/11');
      expect(b.getString(r'/book/{{$.id}}.html', isUrl: true), 'https://api.example.com/book/11.html');
    });
    test('@json:', () {
      expect(ar.getElements(r'@json:$.data.list').length, 2);
    });
  });

  group('AnalyzeUrl', () {
    test('key 與 page', () {
      final u = AnalyzeUrl('/s?q={{key}}&p={{page}}', baseUrl: 'https://a.com', key: '斗羅', page: 2);
      expect(u.url, 'https://a.com/s?q=%E6%96%97%E7%BE%85&p=2');
      expect(u.method, 'GET');
    });
    test('GBK 與 POST 選項', () {
      final u = AnalyzeUrl('https://a.com/s,{"method":"POST","body":"kw={{key}}&p={{(page-1)*20}}","charset":"gbk"}',
          key: '中文', page: 3);
      expect(u.url, 'https://a.com/s');
      expect(u.method, 'POST');
      expect(u.body, 'kw=%D6%D0%CE%C4&p=40');
    });
    test('<,> 分頁', () {
      final u = AnalyzeUrl('https://a.com/s?q={{key}}<,&page={{page}}>', key: 'a', page: 2);
      expect(u.url, 'https://a.com/s?q=a&page=2');
    });
    test('absoluteUrl 保留 ,{webView} 選項且相容已編碼的 %7B', () {
      final resolved = AnalyzeRule.absoluteUrl('https://m.ting13.cc/book/1.html', '/play/1_1.html,{webView:“true”}');
      expect(resolved, 'https://m.ting13.cc/play/1_1.html,{webView:“true”}');
      final u = AnalyzeUrl(resolved);
      expect(u.url, 'https://m.ting13.cc/play/1_1.html');
      expect(u.webView, isTrue);

      final legacyEncoded = AnalyzeUrl('https://m.ting13.cc/play/1_1.html,%7BwebView:%E2%80%9Ctrue%E2%80%9D%7D');
      expect(legacyEncoded.url, 'https://m.ting13.cc/play/1_1.html');
      expect(legacyEncoded.webView, isTrue);

      // HTML 錯誤頁不應被當成相對網址拼到 baseUrl
      expect(AnalyzeRule.absoluteUrl('https://m.ting13.cc/play/1.html', '<!DOCTYPE html><html>404</html>'),
          '<!DOCTYPE html><html>404</html>');
    });
  });
}
