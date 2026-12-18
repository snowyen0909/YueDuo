import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legado_flutter/engine/analyze_url.dart';
import 'package:legado_flutter/engine/rss.dart';
import 'package:legado_flutter/models/rss_source.dart';
import 'package:legado_flutter/models/book_source.dart';
import 'package:legado_flutter/services/deep_link.dart';
import 'package:legado_flutter/store.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

const feed = '''<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/" xmlns:media="http://search.yahoo.com/mrss/">
<channel><title>測試</title>
<item><title>第一篇 &amp; 標題</title><link>https://n.com/a/1</link><pubDate>Mon, 14 Dec 2026 10:00:00 +0800</pubDate>
<description><![CDATA[<p>摘要<img src="https://n.com/1.jpg"></p>]]></description></item>
<item><title>第二篇</title><link>/a/2</link><media:thumbnail url="https://n.com/2.jpg"/></item>
</channel></rss>''';

const atom = '''<?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom"><title>A</title>
<entry><title>Atom 一</title><link rel="alternate" href="https://b.com/x"/><updated>2026-12-01</updated><summary>內容</summary></entry></feed>''';

const page = '''<html><body><ul class="list">
<li><a href="/p/1">新聞甲</a><span class="t">12-14</span><img src="/i/1.png"></li>
<li><a href="/p/2">新聞乙</a><span class="t">12-13</span></li>
</ul><a class="next" href="/list?page=2">下一頁</a></body></html>''';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('標準 RSS 與 Atom', () {
    final a = RssEngine.parseFeed(feed, 'https://n.com/rss');
    expect(a.map((x) => x.title), ['第一篇 & 標題', '第二篇']);
    expect(a[0].description, '摘要');
    expect(a[0].image, 'https://n.com/1.jpg');
    expect(a[1].link, 'https://n.com/a/2');
    expect(a[1].image, 'https://n.com/2.jpg');
    final b = RssEngine.parseFeed(atom, 'https://b.com/');
    expect(b.single.title, 'Atom 一');
    expect(b.single.link, 'https://b.com/x');
  });

  test('規則型訂閱源：分類、文章、下一頁、內文', () async {
    AnalyzeUrl.client = MockClient((r) async {
      if (r.url.path == '/list') return http.Response.bytes(utf8.encode(page), 200, headers: {'content-type': 'text/html; charset=utf-8'});
      if (r.url.path == '/p/1') {
        return http.Response.bytes(utf8.encode('<div id="c"><p>正文</p></div>'), 200, headers: {'content-type': 'text/html; charset=utf-8'});
      }
      return http.Response('', 404);
    });
    final s = RssSource({
      'sourceUrl': 'https://n.com',
      'sourceName': '新聞',
      'sortUrl': '最新::https://n.com/list\n熱門::https://n.com/list?hot=1',
      'ruleArticles': 'class.list@tag.li',
      'ruleTitle': 'tag.a@text',
      'ruleLink': 'tag.a@href',
      'rulePubDate': 'class.t@text',
      'ruleImage': 'tag.img@src',
      'ruleNextPage': 'class.next@href',
      'ruleContent': 'id.c@html',
    });
    final e = RssEngine(s);
    final sorts = await e.sorts();
    expect(sorts.map((x) => x.$1), ['最新', '熱門']);
    final (list, next) = await e.articles(sorts.first.$2);
    expect(list.map((a) => a.title), ['新聞甲', '新聞乙']);
    expect(list.first.link, 'https://n.com/p/1');
    expect(list.first.image, 'https://n.com/i/1.png');
    expect(list.first.pubDate, '12-14');
    expect(next, 'https://n.com/list?page=2');
    expect(await e.content(list.first), contains('正文'));
  });

  test('一鍵導入連結', () {
    const src = 'https://shuyuan-api.yiove.com/import/book-source/ed260bbb-522c-42bc-9ddc-78aed197834b';
    expect(parseImportLink(Uri.parse('yuedu://booksource/importonline?src=${Uri.encodeComponent(src)}')), ('book', src));
    expect(parseImportLink(Uri.parse('yuedu://rsssource/importonline?src=https%3A%2F%2Fa.com%2Fr.json')), ('rss', 'https://a.com/r.json'));
    expect(parseImportLink(Uri.parse('legado://import/bookSource?src=https://a.com/b.json')), ('book', 'https://a.com/b.json'));
    expect(parseImportLink(Uri.parse('legado://import/auto?src=https://a.com/x.json'))!.$1, 'auto');
    expect(parseImportLink(Uri.parse('yueduo://booksource/importonline?src=https://a.com/b.json')), ('book', 'https://a.com/b.json'));
    expect(parseImportLink(Uri.parse('https://a.com/?src=1')), isNull);
  });

  testWidgets('導入前顯示要導入的書源', (t) async {
    await AppStore.instance.load();
    AppStore.instance.sources
      ..clear()
      ..add(BookSource({'bookSourceUrl': 'https://old.com', 'bookSourceName': '舊的'}));
    bool? result;
    await t.pumpWidget(MaterialApp(
      home: Builder(
        builder: (c) => TextButton(
          onPressed: () async => result = await showImportPreview(c, [
            BookSource({'bookSourceUrl': 'https://old.com', 'bookSourceName': '舊的'}),
            BookSource({'bookSourceUrl': 'https://new.com', 'bookSourceName': '新書源', 'bookSourceGroup': '小說'}),
          ], [
            RssSource({'sourceUrl': 'https://r.com', 'sourceName': '新聞訂閱'}),
          ]),
          child: const Text('go'),
        ),
      ),
    ));
    await t.tap(find.text('go'));
    await t.pumpAndSettle();
    expect(find.text('2 個書源、1 個訂閱源'), findsOneWidget);
    expect(find.text('新書源'), findsOneWidget);
    expect(find.text('更新'), findsOneWidget);
    expect(find.text('新增'), findsNWidgets(2));
    await t.tap(find.text('導入'));
    await t.pumpAndSettle();
    expect(result, isTrue);
  });

  test('辨認訂閱源 JSON（不會把書源當成訂閱源）', () {
    final list = RssSource.parseList('[{"sourceUrl":"https://a","sourceName":"A"},{"bookSourceUrl":"https://b"}]');
    expect(list.single.name, 'A');
  });
}
