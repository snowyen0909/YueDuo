// 書源登入：表單值用 result.get(k) 讀、圖片驗證碼（java.getVerificationCode）
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legado_flutter/engine/analyze_rule.dart';
import 'package:legado_flutter/engine/analyze_url.dart';
import 'package:legado_flutter/engine/js_engine.dart';
import 'package:legado_flutter/engine/kv_store.dart';
import 'package:legado_flutter/models/book_source.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Host implements JsHost {
  final toasts = <String>[];
  final captchas = <String>[];
  String? answer = 'ab12';
  @override
  void toast(String msg, {bool long = false}) => toasts.add(msg);
  @override
  void openBrowser(String url, String title, {String? html}) {}
  @override
  Future<String?> browserAwait(String url, String title, {String? html}) async => null;
  @override
  Future<String?> webView(String url, Map<String, String> headers, {String? webJs, String? sourceRegex}) async => null;
  @override
  Future<String?> verificationCode(String imageUrl) async {
    captchas.add(imageUrl);
    return answer;
  }

  @override
  void refreshExplore(String sourceUrl) {}
  @override
  void searchBook(String key, {String? sourceUrl}) {}
}

void main() {
  late BookSource src;
  final posts = <http.Request>[];
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await KvStore.instance.load();
    posts.clear();
    src = BookSource((jsonDecode(File('test/fixtures/login_captcha_source.json').readAsStringSync()) as List).first as Map<String, dynamic>);
    var n = 0;
    AnalyzeUrl.client = MockClient((r) async {
      posts.add(r);
      if (r.url.path.endsWith('/auth/captcha')) {
        n++;
        return http.Response(jsonEncode({'code': 200, 'data': {'captcha_id': 'cid$n', 'image': 'data:image/png;base64,iVBORw0KGgo='}}), 200);
      }
      if (r.url.path.endsWith('/auth/login')) {
        final b = jsonDecode(r.body) as Map;
        if (b['captcha_answer'] != 'ab12') return http.Response('{"error":"bad captcha"}', 200);
        return http.Response.bytes(
            utf8.encode(jsonEncode({
              'data': {
                'tokens': {'access_token': 'T' * 40, 'refresh_token': 'R' * 40, 'expires_in': 7200},
                'user': {'nickname': '測試'}
              }
            })),
            200);
      }
      return http.Response('{}', 200);
    });
  });

  String loginJs() {
    var code = src.loginUrl.trim();
    final pieces = AnalyzeRule.splitJs(code);
    if (pieces != null) code = pieces.where((p) => p.isJs).map((p) => p.text).join('\n');
    return code;
  }

  test('result.get 讀得到表單值，驗證碼輸入後完成登入', () async {
    final host = _Host();
    JsEngine.host = host;
    final form = {'邮箱': 'someone@example.com', '密码': 'pw-123456'};
    await JsEngine.run(() => JsEngine.instance.eval('${loginJs()}\naswSignIn()', source: src, baseUrl: src.url, result: form));
    await Future<void>.delayed(Duration.zero);
    expect(host.toasts, isNot(contains('请先填写邮箱与密码')));
    expect(host.captchas, hasLength(1));
    expect(host.captchas.single, startsWith('data:image/png;base64,'));
    final captchaPosts = posts.where((r) => r.url.path.endsWith('/auth/captcha')).length;
    expect(captchaPosts, 1, reason: '重跑腳本時驗證碼請求要用快取，否則圖片和 captcha_id 會對不上');
    final login = posts.where((r) => r.url.path.endsWith('/auth/login')).single;
    final body = jsonDecode(login.body) as Map;
    expect(body['email'], 'someone@example.com');
    expect(body['captcha_id'], 'cid1');
    expect(body['captcha_answer'], 'ab12');
    expect(host.toasts.any((t) => t.contains('登录成功')), isTrue, reason: host.toasts.join(' | '));
  });

  test('取消驗證碼就停在那裡，不送登入', () async {
    final host = _Host()..answer = null;
    JsEngine.host = host;
    await JsEngine.run(() => JsEngine.instance.eval('${loginJs()}\naswSignIn()',
        source: src, baseUrl: src.url, result: {'邮箱': 'a@b.c', '密码': 'x'}));
    await Future<void>.delayed(Duration.zero);
    expect(posts.where((r) => r.url.path.endsWith('/auth/login')), isEmpty);
    expect(host.toasts, contains('已取消登录'));
  });

  test('getLoginInfoMap() 也能用 .get()', () async {
    JsEngine.host = _Host();
    KvStore.instance.put('loginInfo_${src.url}', jsonEncode({'邮箱': 'x@y.z'}));
    final v = await JsEngine.run(() => JsEngine.instance.eval("String(source.getLoginInfoMap().get('邮箱'))", source: src, baseUrl: src.url));
    expect(v, 'x@y.z');
  });
}
