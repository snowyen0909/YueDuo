import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legado_flutter/engine/analyze_url.dart';
import 'package:legado_flutter/engine/kv_store.dart';
import 'package:legado_flutter/models/book.dart';
import 'package:legado_flutter/models/book_source.dart';
import 'package:legado_flutter/pages/reader_launcher.dart';
import 'package:legado_flutter/store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'fake_video.dart';

void main() {
  testWidgets('影片書源：取得播放網址、帶書源標頭播放、切換選集', (t) async {
    t.view.physicalSize = const Size(1179, 2556);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    await AppStore.instance.load();
    await KvStore.instance.load();
    final fake = FakeVideoPlatform();
    VideoPlayerPlatform.instance = fake;
    AnalyzeUrl.client = MockClient((r) async {
      final ep = r.url.queryParameters['nid'];
      return http.Response('{"data":{"list":[{"needLogin":false,"url":"https://cdn.v.com/$ep/index.m3u8"}]}}', 200);
    });
    AppStore.instance.sources
      ..clear()
      ..add(BookSource({
        'bookSourceUrl': 'https://m.v.com',
        'bookSourceName': '測試影院',
        'bookSourceType': 4,
        'header': '{"Referer":"https://m.v.com/","Accept":"text/html"}',
        'ruleContent': {'content': r'$.data.list[0].url'},
      }));
    final book = Book(name: '測試動畫', author: '', bookUrl: 'https://m.v.com/detail/1', origin: 'https://m.v.com', originName: '測試影院', type: 4);
    final chapters = [for (var i = 1; i <= 12; i++) BookChapter('第$i集', 'https://m.v.com/api/ep?id=1&nid=$i', i - 1)];
    await t.pumpWidget(MaterialApp(
      home: Builder(builder: (c) => TextButton(onPressed: () => openReader(c, book, chapters, 0), child: const Text('go'))),
    ));
    await t.tap(find.text('go'));
    for (var i = 0; i < 10; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 50));
    }
    expect(fake.created, ['https://cdn.v.com/1/index.m3u8']);
    expect(fake.headers.single['Referer'], 'https://m.v.com/');
    expect(fake.headers.single.containsKey('Accept'), isFalse);
    expect(find.text('第1集'), findsWidgets);
    await t.tap(find.text('第3集'));
    for (var i = 0; i < 10; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 50));
    }
    expect(fake.created.last, 'https://cdn.v.com/3/index.m3u8');
    expect(book.durChapterIndex, 2);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 4));
  });
}
