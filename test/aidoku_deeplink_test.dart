// Aidoku 書源網站的「Add Repository」連結：aidoku://addSourceList?url=…
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legado_flutter/aidoku/aidoku_manager.dart';
import 'package:legado_flutter/engine/analyze_url.dart';
import 'package:legado_flutter/engine/kv_store.dart';
import 'package:legado_flutter/services/deep_link.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('點「Add Repository」會加入書源清單並打開可安裝列表', (t) async {
    SharedPreferences.setMockInitialValues({});
    await t.runAsync(() async {
      await KvStore.instance.load();
    });
    AidokuManager.rootOverride = Directory.systemTemp.createTempSync('aidoku_dl').path;
    const repoUrl = 'https://example.org/sources/index.min.json';
    AnalyzeUrl.client = MockClient((req) async {
      if (req.url.toString() == repoUrl) {
        return http.Response.bytes(
            utf8.encode(jsonEncode({
              'name': '測試清單',
              'sources': [
                {'id': 'zh.test', 'name': '測試書源', 'version': 1, 'iconURL': 'icon.png', 'downloadURL': 'test.aix', 'languages': ['zh']},
              ],
            })),
            200);
      }
      return http.Response('', 404);
    });
    final nav = GlobalKey<NavigatorState>();
    await t.pumpWidget(MaterialApp(navigatorKey: nav, home: const Scaffold(body: SizedBox())));
    final uri = Uri.parse('aidoku://addSourceList?url=$repoUrl');
    final done = DeepLinks.handle(nav.currentContext!, uri);
    for (var i = 0; i < 20 && find.text('加入').evaluate().isEmpty; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
    expect(find.textContaining('裡面有 1 個書源'), findsOneWidget);
    await t.tap(find.text('加入'));
    await t.pump();
    expect(AidokuManager.instance.repos, contains(repoUrl));
    expect(AidokuManager.instance.repos, [repoUrl], reason: '預設沒有社群清單');
    await done;
    // 會打開 Aidoku 書源列表；收掉畫面讓測試乾淨結束
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('測試書源'), findsWidgets);
    await t.pumpWidget(const SizedBox());
  });
}
