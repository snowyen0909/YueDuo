// 用真實的聚合書源（大量 jsLib、data: 網址、登入按鈕、互動發現頁）跑完整流程。
// 書源檔不放進 repo：設定環境變數 LEGADO_REAL_SOURCE=<檔案路徑> 才會執行。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legado_flutter/engine/analyze_rule.dart';
import 'package:legado_flutter/engine/analyze_url.dart';
import 'package:legado_flutter/engine/cookie_store.dart';
import 'package:legado_flutter/engine/js_engine.dart';
import 'package:legado_flutter/engine/kv_store.dart';
import 'package:legado_flutter/engine/web_book.dart';
import 'package:legado_flutter/models/book_source.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeHost implements JsHost {
  @override
  Future<String?> webView(String url, Map<String, String> headers, {String? webJs, String? sourceRegex}) async => null;
  @override
  Future<String?> verificationCode(String imageUrl) async => null;
  final toasts = <String>[];
  final opened = <String>[];
  String? Function(String html)? onAwait;
  bool refreshed = false;
  @override
  void toast(String msg, {bool long = false}) => toasts.add(msg);
  @override
  void openBrowser(String url, String title, {String? html}) => opened.add(title);
  @override
  Future<String?> browserAwait(String url, String title, {String? html}) async => onAwait?.call(html ?? url);
  @override
  void refreshExplore(String sourceUrl) => refreshed = true;
  @override
  void searchBook(String key, {String? sourceUrl}) {}
}

const host = 'https://v1.qingtian618.com';
final calls = <String>[];

http.Response j(Object o) => http.Response(jsonEncode(o), 200, headers: {'content-type': 'application/json; charset=utf-8'});

http.Client fakeServer() => MockClient((req) async {
      final u = req.url;
      calls.add('${req.method} ${u.path}');
      switch (u.path) {
        case '/static/source_config/config.json':
          return j({'version': '5', 'hosts': [host], '小说': ['番茄', '七猫']});
        case '/search':
          final t = u.queryParameters['title'];
          return j({
            'data': [
              {'book_name': '$t（别名：测试）', 'author': '作者甲', 'book_id': 'b1', 'source': '番茄', 'tab': '小说',
               'thumb_url': 'https://img/1.jpg', 'abstract': '简介', 'status': '连载', 'score': '9.0', 'tags': '玄幻',
               'last_chapter_title': '第3章', 'word_number': '100万'},
            ]
          });
        case '/detail':
          return j({'data': {'book_name': '斗罗大陆', 'author': '作者甲', 'book_id': 'b1', 'source': '番茄', 'tab': '小说',
            'thumb_url': 'https://img/1.jpg', 'abstract': '详细简介', 'last_chapter_title': '第3章'}});
        case '/get_avatar':
          return j({'code': 1});
        case '/catalog':
          return j({'data': [for (var i = 1; i <= 3; i++) {'title': '第$i章', 'item_id': 'i$i', 'source': '番茄', 'tab': '小说'}]});
        case '/content':
          final body = jsonDecode(req.body) as Map;
          return j({'content': '<p>${body['item_id']} 第一段</p><p>第二段<comment ident="/c?x=1" count="5" /></p>'});
        case '/chapter_review_svg':
          return http.Response('<svg></svg>', 200);
        case '/discovestyle':
          return j({'data': [
            {'title': '玄幻', 'url': '$host/discover?type=1&page={{page}}', 'style': {'layout_flexBasisPercent': 0.25}},
          ]});
        case '/discover':
          return j({'data': [{'book_name': '发现书', 'author': '乙', 'book_id': 'd1', 'source': '番茄', 'tab': '小说'}]});
        case '/login_api':
          final b = jsonDecode(req.body) as Map;
          return j(b['password'] == 'right' ? {'code': 0, 'key': 'TOKEN_1234567890'} : {'code': 1, 'msg': '密码错误'});
      }
      return http.Response('not found', 404);
    });

void main() {
  final path = Platform.environment['LEGADO_REAL_SOURCE'];
  final skip = path == null || !File(path).existsSync();
  late BookSource source;
  late FakeHost fake;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await KvStore.instance.load();
    CookieStore.instance.clear();
    KvStore.instance.put('srcVar_光遇聚合', null);
    calls.clear();
    AnalyzeUrl.client = fakeServer();
    fake = FakeHost();
    JsEngine.host = fake;
    if (!skip) source = BookSource.parseList(File(path).readAsStringSync()).single;
  });

  String? variable(String k) {
    final v = KvStore.instance.get('srcVar_光遇聚合');
    if (v == null || v.isEmpty) return null;
    final m = jsonDecode(v) as Map;
    return m[k] == null ? null : (m[k] is String ? m[k] : jsonEncode(m[k]));
  }

  test('搜尋 → 詳情 → 目錄 → 正文', () async {
    final wb = WebBook(source);
    final books = await wb.search('斗罗大陆');
    expect(books, hasLength(1));
    final b = books.single;
    expect(b.name, '斗罗大陆');
    expect(b.author, '作者甲');
    expect(b.bookUrl, startsWith('data:;base64,'));
    expect(b.kind, contains('玄幻'));
    expect(b.lastChapter, '番茄 第3章');
    // ajax 包在 try/catch 裡也不能被當成「線路壞掉」而自動切換
    expect(variable('线路'), isNull);
    expect(calls.where((c) => c.contains('/search')), hasLength(1));

    final info = await wb.getBookInfo(b);
    expect(b.tocUrl, startsWith('data:;base64,'));
    final toc = await wb.getToc(b, preloaded: info);
    expect(toc.map((c) => c.title), ['第1章', '第2章', '番茄:第3章']);
    expect(b.type, 0, reason: 'book.type = 8（新版旗標：文字）應換回 0');

    final text = await wb.getContent(toc.first, book: b);
    expect(text, contains('i1 第一段'));
    expect(text, contains('第二段'));
    expect(text, isNot(contains('<')));
  }, skip: skip);

  test('發現頁：互動元件與分類書單', () async {
    final wb = WebBook(source);
    final kinds = await wb.exploreKinds();
    final types = kinds.map((k) => k.type).toSet();
    expect(types, containsAll(['select', 'text', 'button']));
    final platform = kinds.firstWhere((k) => k.title == '平台');
    expect(platform.chars, ['番茄', '七猫']);
    final link = kinds.firstWhere((k) => k.title == '玄幻');
    expect(link.url, contains('/discover?type=1'));
    expect(kinds.any((k) => k.title == '登录晴天书源' && k.isScriptLink), isTrue);
    // 雲端設定只抓一次並保存
    expect(variable('云端配置'), contains('"version":"5"'));

    final books = await wb.explore(link.url);
    expect(books.single.name, '发现书');

    // 下拉選單：切換「频道」→ 存到書源變數並要求重新整理發現頁
    final channel = kinds.firstWhere((k) => k.title == '频道');
    await wb.exploreAction(channel.action, {'频道': '女频'});
    expect(variable('频道'), '女频');
    await Future<void>.delayed(Duration.zero);
    expect(fake.refreshed, isTrue);

    // {{java.startBrowser(...)}} 連結
    await wb.exploreAction(kinds.firstWhere((k) => k.title == '登录晴天书源').url, {});
    await Future<void>.delayed(Duration.zero);
    expect(fake.opened, contains('登录书源'));
  }, skip: skip);

  test('登入按鈕：result 是表單內容，成功後寫入 Cookie', () async {
    final loginJs = source.loginUrl;
    Future<void> press(String action, Map form) => JsEngine.run(
        () => JsEngine.instance.eval('$loginJs\n$action', source: source, baseUrl: source.url, result: form));

    await press('login(true)', {'邮箱': 'a@b.com', '密码': 'wrong'});
    await Future<void>.delayed(Duration.zero);
    expect(fake.toasts.last, contains('密码错误'));
    expect(CookieStore.instance.getKey(host, 'qttoken'), '');

    await press('login(true)', {'邮箱': 'a@b.com', '密码': 'right'});
    await Future<void>.delayed(Duration.zero);
    expect(fake.toasts.last, contains('登录成功'));
    expect(CookieStore.instance.getKey(host, 'qttoken'), 'TOKEN_1234567890');
    // 提示只出現一次（重跑時不會重複）
    expect(fake.toasts.where((t) => t.contains('正在登录')), hasLength(2));
  }, skip: skip);

  test('startBrowserAwait：設定頁按 ✓ 後讀回頁面內容', () async {
    fake.onAwait = (html) {
      expect(html, contains('线路选择'));
      return html.replaceFirst(RegExp(r'<span id="serverValue">[^<]*</span>'), '<span id="serverValue">https://v9.example.com</span>');
    };
    await JsEngine.run(() => JsEngine.instance.eval('getServerSettings()', source: source, baseUrl: source.url));
    expect(variable('线路'), 'https://v9.example.com');

    // 使用者取消：不改設定，只提示
    fake.onAwait = (_) => null;
    await JsEngine.run(() => JsEngine.instance.eval('getServerSettings()', source: source, baseUrl: source.url));
    await Future<void>.delayed(Duration.zero);
    expect(variable('线路'), 'https://v9.example.com');
    expect(fake.toasts.last, contains('√'));
  }, skip: skip);

  tearDownAll(dumpLogs);

  test('checkEnv 判斷為功能完整的「改版」', () {
    final r = AnalyzeRule('', source: source);
    expect(r.getString('@js:checkEnv()'), '改版');
  }, skip: skip);
}

// 除錯：列出 JS 錯誤
void dumpLogs() {
  for (final l in JsEngine.instance.logs.where((l) => l.contains('錯誤') || l.contains('失敗'))) {
    // ignore: avoid_print
    print('LOG> ${l.length > 300 ? l.substring(0, 300) : l}');
  }
}
