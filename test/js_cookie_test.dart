// 這些測試會真的跑 QuickJS（Linux/Windows/Android 用的引擎）。
// Linux 執行前需設定：LIBQUICKJSC_PATH=<pub-cache>/flutter_js-x/linux/shared/libquickjs_c_bridge_plugin.so
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legado_flutter/engine/analyze_rule.dart';
import 'package:legado_flutter/engine/analyze_url.dart';
import 'package:legado_flutter/engine/cookie_store.dart';
import 'package:legado_flutter/engine/js_engine.dart';
import 'package:legado_flutter/engine/web_book.dart';
import 'package:legado_flutter/models/book_source.dart';
import 'package:shared_preferences/shared_preferences.dart';

const html = '''
<div class="list">
  <div class="item"><a href="/b/1">書一</a></div>
  <div class="item"><a href="/b/2">書二</a></div>
</div>''';

/// 假伺服器：記錄每個請求，依路徑回應。
final requests = <http.BaseRequest>[];

http.Client fakeServer() => MockClient((req) async {
      requests.add(req);
      final p = req.url.path;
      switch (p) {
        case '/api/token':
          return http.Response('{"token":"T123"}', 200);
        case '/login':
          return http.Response('', 302, headers: {
            'location': '/home',
            'set-cookie': 'sid=abc; Path=/; HttpOnly, theme=dark; Expires=Wed, 21 Oct 2099 07:28:00 GMT',
          });
        case '/home':
          return http.Response('home', 200, headers: {'set-cookie': 'visited=1'});
        case '/echo-cookie':
          return http.Response(req.headers['Cookie'] ?? '', 200);
        case '/search':
          final q = req.url.queryParameters['q'];
          final t = req.url.queryParameters['t'];
          if (t != 'T123') return http.Response('bad token', 403);
          return http.Response(
              jsonEncode({
                'data': [
                  {'title': '$q 第一部', 'writer': '甲', 'id': 1},
                  {'title': '$q 第二部', 'writer': '乙', 'id': 2},
                ]
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'});
        default:
          return http.Response('not found', 404);
      }
    });

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    CookieStore.instance.clear();
    requests.clear();
    AnalyzeUrl.client = fakeServer();
    JsEngine.instance.clearCache();
  });

  group('JS 基本', () {
    test('@js: 與 <js>', () {
      final ar = AnalyzeRule('{"a":[1,2,3]}');
      expect(ar.getString('@js:JSON.parse(result).a.length'), '3');
      expect(ar.getString('<js>1+2</js>'), '3');
      expect(ar.getString('{{1+2}}'), '3');
      expect(ar.getString('id-{{[1,2].join("-")}}.html'), 'id-1-2.html');
    });

    test('規則串接 JS：result 是前一段的輸出', () {
      final ar = AnalyzeRule(html, baseUrl: 'https://a.com/');
      final items = ar.getElements('class.item');
      final a = ar.child(items.first);
      expect(a.getString('tag.a@text<js>result + "！"</js>'), '書一！');
      expect(a.getString('tag.a@href@js:result.replace("/b/", "/book/")', isUrl: true),
          'https://a.com/book/1');
    });

    test('JS 回傳陣列當清單', () {
      final ar = AnalyzeRule('{"x":{"list":[{"n":"甲"},{"n":"乙"}]}}');
      final list = ar.getElements('@js:JSON.parse(result).x.list');
      expect(list.length, 2);
      expect(ar.child(list[1]).getString(r'$.n'), '乙');
    });

    test('JS 中呼叫 java.getString（巢狀）', () {
      final ar = AnalyzeRule(html);
      expect(ar.getString('@js:java.getString("class.item.1@tag.a@text") + "/" + result.length'),
          startsWith('書二/'));
    });

    test('java 工具函式', () {
      final ar = AnalyzeRule('');
      expect(ar.getString('@js:java.md5Encode("abc")'), '900150983cd24fb0d6963f7d28e17f72');
      expect(ar.getString('@js:java.md5Encode16("abc")'), '3cd24fb0d6963f7d');
      expect(ar.getString('@js:java.base64Encode("你好")'), '5L2g5aW9');
      expect(ar.getString('@js:java.base64Decode("5L2g5aW9")'), '你好');
      expect(ar.getString('@js:java.encodeURI("中文","gbk")'), '%D6%D0%CE%C4');
      expect(ar.getString('@js:java.put("k","v1"); java.get("k")'), 'v1');
      expect(ar.getString('@js:cache.put("c","x"); cache.get("c")'), 'x');
    });

    test('JS 錯誤不會讓程式崩潰', () {
      final ar = AnalyzeRule('');
      expect(ar.getString('@js:undefinedFunc()'), '');
      expect(JsEngine.instance.logs.last, contains('JS 錯誤'));
    });
  });

  group('java.ajax（同步呼叫，先中斷再重跑）', () {
    test('ajax 取得內容', () async {
      final v = await JsEngine.run(() => AnalyzeRule('', baseUrl: 'https://a.com/')
          .getString('@js:JSON.parse(java.ajax("/api/token")).token'));
      expect(v, 'T123');
      // 第二次直接命中快取，不再送出請求
      final n = requests.length;
      final v2 = await JsEngine.run(() => AnalyzeRule('', baseUrl: 'https://a.com/')
          .getString('@js:JSON.parse(java.ajax("https://a.com/api/token")).token'));
      expect(v2, 'T123');
      expect(requests.length, n + 1); // 絕對網址是另一個快取鍵
    });

    test('java.connect 與 ajaxAll', () async {
      final v = await JsEngine.run(() => AnalyzeRule('', baseUrl: 'https://a.com/').getString(
          '@js:var r = java.connect("/api/token"); r.code() + "|" + r.url() + "|" + '
          'java.ajaxAll(["/api/token","/home"]).map(function(x){return x.body()}).join(",")'));
      expect(v, '200|https://a.com/api/token|{"token":"T123"},home');
    });
  });

  group('Cookie', () {
    test('重新導向時保存 Set-Cookie，之後自動帶上', () async {
      final res = await AnalyzeUrl('https://www.a.com/login').getStrResponse();
      expect(res.url, 'https://www.a.com/home');
      expect(res.body, 'home');
      expect(CookieStore.instance.getKey('https://a.com', 'sid'), 'abc');
      expect(CookieStore.instance.getKey('https://m.a.com', 'theme'), 'dark');
      expect(CookieStore.instance.getKey('https://a.com', 'visited'), '1');

      final echo = await AnalyzeUrl('https://m.a.com/echo-cookie').getStrResponse();
      expect(echo.body, contains('sid=abc'));
      expect(echo.body, contains('theme=dark'));
    });

    test('書源標頭的 Cookie 與保存的 Cookie 合併', () async {
      CookieStore.instance.setCookie('https://a.com', 'sid=old; x=1');
      final echo = await AnalyzeUrl('https://a.com/echo-cookie', headers: {'cookie': 'sid=new'}).getStrResponse();
      final m = CookieStore.parseCookieString(echo.body);
      expect(m['sid'], 'new');
      expect(m['x'], '1');
    });

    test('JS 讀寫 Cookie', () async {
      final ar = AnalyzeRule('');
      ar.getString('@js:cookie.setCookie("https://b.com", "uid=9; token=zz")');
      expect(ar.getString('@js:cookie.getKey("http://www.b.com/x", "token")'), 'zz');
      expect(ar.getString('@js:java.getCookie("b.com", "uid")'), '9');
      ar.getString('@js:cookie.removeCookie("b.com")');
      expect(CookieStore.instance.getCookie('https://b.com'), '');
    });

    test('主網域判斷', () {
      expect(CookieStore.domainOf('https://m.www.example.com/x'), 'example.com');
      expect(CookieStore.domainOf('http://read.qidian.com.cn'), 'qidian.com.cn');
      expect(CookieStore.domainOf('http://127.0.0.1:8080/'), '127.0.0.1');
    });
  });

  group('完整流程：JS 書源', () {
    test('searchUrl 用 JS 先取 token，再用 JSON 規則解析', () async {
      final source = BookSource({
        'bookSourceUrl': 'https://a.com',
        'bookSourceName': 'JS 測試源',
        'searchUrl': '@js:var t = JSON.parse(java.ajax("/api/token")).token;'
            '"/search?q=" + key + "&t=" + t + "&p=" + page',
        'ruleSearch': {
          'bookList': r'$.data[*]',
          'name': r'$.title',
          'author': r'$.writer##^(.)$##作者$1',
          'bookUrl': r'/book/{{$.id}}<js>result + "?from=" + source.bookSourceName</js>',
        },
      });
      final books = await WebBook(source).search('斗羅');
      expect(books.length, 2);
      expect(books.first.name, '斗羅 第一部');
      expect(books.first.author, '作者甲');
      expect(Uri.decodeFull(books.first.bookUrl), 'https://a.com/book/1?from=JS 測試源');
    });
  });
}
