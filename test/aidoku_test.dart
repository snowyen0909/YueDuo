// ignore_for_file: avoid_print
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legado_flutter/aidoku/aidoku_manager.dart';
import 'package:legado_flutter/aidoku/models.dart';
import 'package:legado_flutter/aidoku/runtime.dart';
import 'package:legado_flutter/aidoku/selector.dart';
import 'package:legado_flutter/engine/analyze_url.dart';
import 'package:legado_flutter/engine/cookie_store.dart';
import 'package:legado_flutter/engine/kv_store.dart';
import 'package:html/parser.dart' as hp;
import 'package:shared_preferences/shared_preferences.dart';

const base = 'https://www.webmota.com';

String searchHtml() => '''<html><body>
${[for (var i = 1; i <= 3; i++) '''
<div class="comics-card"><a class="comics-card__poster" href="/comic/manga$i">
<amp-img noloading src="https://static.baozimh.com/cover/m$i.jpg?w=285"></amp-img></a>
<a class="comics-card__info" href="/comic/manga$i"><div class="comics-card__title"><h3>漫畫 $i 號</h3></div></a></div>'''].join()}
</body></html>''';

String mangaHtml() => '''<html><head>
<meta name="og:image" content="https://static.baozimh.com/cover/m1.jpg?x=1">
<meta name="og:novel:book_name" content="測試漫畫">
<meta name="og:novel:author" content="作者甲,作者甲, 作者乙">
<meta name="og:description" content="《測試漫畫》全集，這是一部測試用的漫畫。">
<meta name="og:novel:status" content="連載中">
</head><body>
<div class="tag-list"><span class="tag">連載中</span><span class="tag">日本</span><span class="tag">熱血</span></div>
<div class="section-title">最新章節</div>
<div><div class="section-title">章節目錄</div>
<div class="pure-g" id="chapter-items">
${[for (var i = 1; i <= 5; i++) '<div><a class="comics-chapters__item" href="/user/page_direct?comic_id=manga1&section_slot=0&chapter_slot=${i - 1}"><span>第$i話 標題$i</span></a></div>'].join()}
</div></div></body></html>''';

String chapterHtml() => '''<html><body>
${[for (var i = 1; i <= 4; i++) '<amp-img class="comic-contain__item" data-src="https://s1.bzcdn.net/scomic/manga1/0/$i.jpg"></amp-img>'].join()}
</body></html>''';

void main() {
  late Uint8List wasm;
  late Map source;
  final requests = <String>[];

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await KvStore.instance.load();
    await CookieStore.instance.load();
    final zip = ZipDecoder().decodeBytes(File('test/fixtures/aidoku/zh.baozimanhua-v7.aix').readAsBytesSync());
    wasm = zip.findFile('Payload/main.wasm')!.content;
    source = jsonDecode(utf8.decode(zip.findFile('Payload/source.json')!.content));
    AnalyzeUrl.client = MockClient((req) async {
      requests.add(req.url.toString());
      final p = req.url.path;
      String body;
      if (p == '/search') {
        body = searchHtml();
      } else if (p.startsWith('/api/bzmhq/amp_comic_list')) {
        return http.Response(jsonEncode({
          'items': [
            {'comic_id': 'a1', 'topic_img': 'a1.jpg', 'name': '熱門一'},
            {'comic_id': 'a2', 'topic_img': 'a2.jpg', 'name': '熱門二'},
          ],
          'next': 'more',
        }), 200, headers: {'content-type': 'application/json'});
      } else if (p.startsWith('/comic/')) {
        body = mangaHtml();
      } else if (p == '/user/page_direct') {
        body = chapterHtml();
      } else {
        return http.Response('not found', 404);
      }
      return http.Response.bytes(utf8.encode(body), 200, headers: {'content-type': 'text/html; charset=utf-8'});
    });
  });

  Future<AidokuRuntime> open() async {
    final settings = AidokuSettings('zh.baozimanhua');
    final urls = (source['info']['urls'] as List).cast<String>();
    settings.defaults['url'] = urls.first;
    final rt = AidokuRuntime('zh.baozimanhua', wasm, settings, log: print);
    await rt.init();
    return rt;
  }

  test('包子漫畫：搜尋（HTML）', () async {
    final rt = await open();
    final sw = Stopwatch()..start();
    final r = await rt.search('海賊', 1);
    print('search ${sw.elapsedMilliseconds}ms');
    expect(requests.last, startsWith('$base/search?q='));
    expect(r.entries.map((e) => e.title), ['漫畫 1 號', '漫畫 2 號', '漫畫 3 號']);
    expect(r.entries.first.key, 'manga1');
    expect(r.entries.first.cover, 'https://static.baozimh.com/cover/m1.jpg');
  });

  test('包子漫畫：分類列表（JSON API）', () async {
    final rt = await open();
    final r = await rt.search('', 1);
    expect(requests.last, contains('/api/bzmhq/amp_comic_list'));
    expect(r.entries.map((e) => e.title), ['熱門一', '熱門二']);
    expect(r.hasNextPage, isTrue);
  });

  test('包子漫畫：詳情、章節、圖片', () async {
    final rt = await open();
    final sw = Stopwatch()..start();
    final m = await rt.mangaUpdate(AManga(key: 'manga1', title: ''));
    print('update ${sw.elapsedMilliseconds}ms');
    expect(m.title, '測試漫畫');
    expect(m.authors, ['作者甲, 作者乙']);
    expect(m.status, 1);
    expect(m.viewer, 2); // 日本 → 右到左
    expect(m.description, '這是一部測試用的漫畫。');
    expect(m.tags, ['日本', '熱血']);
    expect(m.cover, 'https://static.baozimh.com/cover/m1.jpg');
    expect(m.chapters!.length, 5);
    expect(m.chapters!.first.title, '第5話 標題5'); // 目錄反轉，新的在前
    expect(m.chapters!.first.chapterNumber, 5);
    final pages = await rt.pageList(m, m.chapters!.last);
    expect(pages.map((p) => p.url), [for (var i = 1; i <= 4; i++) 'https://s1.bzcdn.net/scomic/manga1/0/$i.jpg']);
    final (url, headers) = await rt.imageRequest(pages.first.url!, null);
    expect(url, 'https://s1.baozimh.com/scomic/manga1/0/1.jpg');
    expect(headers['Referer'], base);
  });

  test('設定：書源讀得到網址設定，改了之後換網域', () async {
    final rt = await open();
    rt.settings.set('url', 'https://tw.baozimh.com');
    await rt.search('x', 1);
    expect(requests.last, startsWith('https://tw.baozimh.com/search'));
    rt.settings.set('url', null);
  });

  test('安裝 .aix → 搜尋 → 目錄 → 圖片（轉成 App 的書）', () async {
    AidokuManager.rootOverride = Directory.systemTemp.createTempSync('aidoku').path;
    final mgr = AidokuManager.instance;
    final s = await mgr.installBytes(File('test/fixtures/aidoku/zh.baozimanhua-v7.aix').readAsBytesSync());
    expect(s.id, 'zh.baozimanhua');
    expect(s.name, '包子漫畫');
    expect(s.urls.first, base);
    final (books, _) = await mgr.search(s, '測試', 1);
    final b = books.first;
    expect(b.origin, 'aidoku:zh.baozimanhua');
    expect(b.type, 2);
    expect(AidokuManager.mangaKeyOf(b), 'manga1');
    final toc = await mgr.toc(b);
    expect(b.name, '測試漫畫');
    expect(b.author, '作者甲, 作者乙');
    expect(b.kind, '連載中,日本,熱血');
    expect(toc.map((c) => c.title).first, '第1話 標題1');
    expect(toc.length, 5);
    final pages = await mgr.pages(b, toc.first);
    final lines = pages.split('\n');
    expect(lines.length, 4);
    expect(lines.first, startsWith('https://s1.baozimh.com/scomic/manga1/0/1.jpg\t'));
    expect(jsonDecode(lines.first.split('\t')[1]), {'Referer': base});
    // iOS 更新 App 後資料夾路徑會變：把整個資料夾搬走、換根目錄，書源還要能用
    final moved = Directory.systemTemp.createTempSync('aidoku_moved').path;
    Directory(AidokuManager.rootOverride!).renameSync('$moved/aidoku');
    AidokuManager.rootOverride = '$moved/aidoku';
    final fresh = await mgr.runtimeReload('zh.baozimanhua');
    expect((await fresh.search('x', 1)).entries, isNotEmpty);
    await mgr.uninstall(s);
    expect(mgr.byId('zh.baozimanhua'), isNull);
  });

  test('jsoup 相容選擇器', () {
    final doc = hp.parse('''<div id="a"><ul><li class="x">一</li><li>二 <b>粗</b></li><li data-n="3">三</li></ul>
      <p>段落 hello</p><span class="tag">t1</span><span class="tag">t2</span></div>''');
    List<String> t(String q) => jsoupSelect(doc, q).map((e) => normalizedText(e)).toList();
    expect(t('li:eq(1)'), ['二 粗']);
    expect(t('li:lt(2)'), ['一', '二 粗']);
    expect(t('li:gt(0)'), ['二 粗', '三']);
    expect(t('li:contains(粗)'), ['二 粗']);
    expect(t('li:has(b)'), ['二 粗']);
    expect(t('li:not(.x)'), ['二 粗', '三']);
    expect(t('li[data-n]'), ['三']);
    expect(t('ul > li:nth-child(2n+1)'), ['一', '三']);
    expect(t('li:last-child'), ['三']);
    expect(t('p:matches(hel+o)'), ['段落 hello']);
    expect(t('span.tag:first-of-type'), ['t1']);
    expect(t('li.x + li'), ['二 粗']);
    expect(t('li.x ~ li'), ['二 粗', '三']);
    expect(t('#a li, p'), ['一', '二 粗', '三', '段落 hello']);
    final ul = jsoupSelect(doc, 'ul').single;
    expect(jsoupSelect(ul, '> li').length, 3);
    expect(jsoupSelect(ul, 'ul li').length, 3); // 起點本身可以當祖先比對（同 jsoup）
    expect(jsoupSelect(ul, 'div li').length, 0); // 起點以上不算
  });
}
