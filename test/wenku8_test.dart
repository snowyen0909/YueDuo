// 選用 zh.wenku8-v1.aix 本機檔案，網路回應全部由測試提供。
import 'dart:io';
import 'package:fast_gbk/fast_gbk.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_flutter/pages/aidoku_page.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legado_flutter/aidoku/aidoku_manager.dart';
import 'package:legado_flutter/aidoku/models.dart';
import 'package:legado_flutter/aidoku/runtime.dart';
import 'package:legado_flutter/engine/analyze_url.dart';
import 'package:legado_flutter/engine/cookie_store.dart';
import 'package:legado_flutter/engine/kv_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:legado_flutter/pages/browser_page.dart';

void main() {
  test('輕小說文庫網頁登入僅允許官網 HTTPS 頁面', () {
    expect(BrowserPage.isWenkuPage('https://www.wenku8.net/login.php'), isTrue);
    expect(BrowserPage.isWenkuPage('https://wenku8.net/'), isTrue);
    expect(BrowserPage.isWenkuPage('https://www.wenku8.net.example.org/login.php'), isFalse);
    expect(BrowserPage.isWenkuPage('http://www.wenku8.net/'), isFalse);
    expect(BrowserPage.isWenkuPage('https://www.wenku8.net:8080/'), isFalse);
  });

  final aix = File(Platform.environment['WENKU8_AIX'] ?? 'build/zh.wenku8-v1.aix');
  test('輕小說文庫 v1 的書單、目錄、正文與驗證錯誤', () async {
    SharedPreferences.setMockInitialValues({});
    await KvStore.instance.load();
    await CookieStore.instance.load();
    final root = await Directory.systemTemp.createTemp('yueduo_wenku8_');
    final old = AnalyzeUrl.client;
    AidokuManager.rootOverride = root.path;
    addTearDown(() async {
      AnalyzeUrl.client = old;
      AidokuManager.rootOverride = null;
      await root.delete(recursive: true);
    });
    var html = '<table class="grid"><tr><td><div><a href="/book/123.htm" title="春日文库">'
        '<img src="/img/test.jpg"></a></div></td></tr></table><em id="pagestats">1/2</em>';
    final listingHtml = html;
    final methods = <String>[];
    var blocked = false;
    var search = false;
    AnalyzeUrl.client = MockClient((req) async {
      methods.add(req.method);
      if (blocked) return http.Response('<title>Just a moment...</title>', 403, headers: {'cf-mitigated': 'challenge'});
      if (search) {
        return http.Response('<a href="articleinfo.php?id=123">《春日文庫》作者</a>', 200,
            headers: {'content-type': 'text/html; charset=utf-8'});
      }
      return http.Response.bytes(gbk.encode('<html><body>$html</body></html>'), 200,
          headers: {'content-type': 'text/html; charset=gbk'});
    });
    final mgr = AidokuManager.instance;
    final source = await mgr.installBytes(await aix.readAsBytes());
    expect(source.id, 'zh.wenku8');
    expect(source.novel, isTrue);
    expect(source.matchesSearchKind('text'), isTrue);
    expect(source.matchesSearchKind('comic'), isFalse);
    final rt = await mgr.runtime(source.id);
    search = true;
    final books = await mgr.search(source, '春日', 1);
    expect(books.$1.single.name, '春日文庫');
    expect(books.$1.single.type, 0);
    search = false;
    final listing = AListing('dayvisit', '今日热榜');
    final result = await rt.mangaList(listing, 1);
    expect(result.entries.single.title, '春日文库');
    expect(result.hasNextPage, isTrue);
    html = '<table class="css"><tr><td class="vcss">卷一</td></tr><tr>'
        '<td class="ccss"><a href="read.php?aid=123&amp;cid=11">第一章 风</a></td>'
        '<td class="ccss"><a href="read.php?aid=123&amp;cid=12">第二章 雨</a></td></tr></table>';
    final book = await rt.mangaUpdate(result.entries.single, details: false);
    expect(book.chapters!.map((c) => c.key), ['123:12', '123:11']);
    html = '<div id="content">春天到了。<br>微风吹来。</div>';
    final pages = await rt.pageList(book, book.chapters!.last);
    expect(pages.single.text, contains('微风吹来'));
    const account = {'key': 'login', 'method': 'basic', 'notification': 'login'};
    rt.settings.set('login.username', 'old-reader');
    expect(await mgr.loginState(source, account), isNull);
    methods.clear();
    blocked = true;
    await expectLater(mgr.confirmWenkuLogin(source), throwsA(isA<AidokuChallenge>()));
    expect(await mgr.loginState(source, account), isNull);
    blocked = false;
    html = '<form>login</form>';
    await expectLater(mgr.confirmWenkuLogin(source), throwsA(isA<AidokuError>()));
    expect(await mgr.loginState(source, account), isNull);
    html = listingHtml;
    expect(await mgr.confirmWenkuLogin(source), isTrue);
    expect(await mgr.loginState(source, account), '官網帳號');
    expect(rt.settings.get('login'), 'logged_in');
    expect(rt.settings.get('login.username'), isNull);
    expect(rt.settings.get('login.password'), isNull);
    html = '本站正式关闭';
    expect(await mgr.confirmWenkuLogin(source), isFalse);
    expect(await mgr.loginState(source, account), isNull);
    expect(rt.settings.get('login'), isNull);
    expect(methods, isNotEmpty);
    expect(methods, everyElement('GET'));

    final sent = <Map<String, String>>[];
    var accepted = true;
    var status = 200;
    var requests = 0;
    var submissions = 0;
    AnalyzeUrl.client = MockClient((request) async {
      requests++;
      if (request.method == 'POST') submissions++;
      if (status != 200) return http.Response('<title>Attention Required! | Cloudflare</title>', status);
      if (blocked) return http.Response('<title>Just a moment...</title>', 403, headers: {'cf-mitigated': 'challenge'});
      if (request.method != 'POST') return http.Response('OK', 200);
      sent.add(Uri.splitQueryString(request.body));
      return http.Response.bytes(gbk.encode(accepted ? '登录成功' : '登录失败'), 200,
          headers: {'content-type': 'text/html; charset=gbk'});
    });
    const item = {'key': 'login', 'method': 'basic', 'notification': 'login'};
    expect(rt.has('handle_basic_login'), isTrue);
    final ok = await mgr.basicLogin(source, 'login', 'reader42', 'mock+value&42', notification: 'login');
    expect(sent.single['username'], 'reader42');
    expect(sent.single['password'], 'mock+value&42');
    expect(ok, isTrue);
    expect(rt.settings.get('login.password'), isNull);
    expect(await mgr.loginState(source, item), 'reader42');
    expect(rt.settings.get('login'), 'logged_in');
    await mgr.logout(source, item);
    expect(await mgr.loginState(source, item), isNull);
    accepted = false;
    expect(await mgr.basicLogin(source, 'login', 'reader42', 'wrong'), isFalse);
    expect(await mgr.loginState(source, item), isNull);
    final before = submissions;
    for (final code in [403, 429, 503]) {
      requests = 0;
      status = code;
      await expectLater(mgr.basicLogin(source, 'login', 'reader42', 'mock'),
          throwsA(isA<AidokuError>().having((e) => e.message, 'status', contains('$code'))));
      expect(requests, 1);
      expect(submissions, before);
      expect(await mgr.loginState(source, item), isNull);
    }
    status = 200;
    blocked = true;
    await expectLater(mgr.basicLogin(source, 'login', 'reader42', 'mock'), throwsA(isA<AidokuChallenge>()));
    expect(await mgr.loginState(source, item), isNull);
    expect(submissions, before);
    await expectLater(rt.mangaList(listing, 1), throwsA(isA<AidokuChallenge>()));
  }, skip: !aix.existsSync() ? '可設定 WENKU8_AIX 為本機書源檔案' : false);

  testWidgets('Android 官網登入後檢查書源，設定頁更新為已登入', (tester) async {
    final mgr = AidokuManager.instance;
    final old = AnalyzeUrl.client;
    final root = Directory.systemTemp.createTempSync('yueduo_account_');
    AidokuManager.rootOverride = root.path;
    addTearDown(() {
      AnalyzeUrl.client = old;
      AidokuManager.rootOverride = null;
      root.deleteSync(recursive: true);
    });
    SharedPreferences.setMockInitialValues({});
    final source = await tester.runAsync(() async {
      await KvStore.instance.load();
      await CookieStore.instance.load();
      return mgr.installBytes(await aix.readAsBytes());
    });
    AnalyzeUrl.client = MockClient((req) async => http.Response.bytes(
        gbk.encode(
            '<table class="grid"><tr><td><div><a href="/book/1.htm" title="测试"><img src="/test.jpg"></a></div></td></tr></table>'),
        200,
        headers: {'content-type': 'text/html; charset=gbk'}));
    Future<void> waitFor(String label) async {
      for (var i = 0; i < 100 && find.text(label).evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 30));
      }
      expect(find.text(label), findsOneWidget);
    }

    await tester.pumpWidget(MaterialApp(home: AidokuSettingsPage(source: source!)));
    await waitFor('官網登入');
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.text('檢查登入狀態'));
    await waitFor('登出');
    expect(find.text('已登入：官網帳號'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: !aix.existsSync());
}
