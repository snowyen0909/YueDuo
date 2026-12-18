import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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

  testWidgets('全螢幕影片：緩衝、快進提示與水平拖曳進度時畫面維持滿版不縮到左上角', (t) async {
    t.view.physicalSize = const Size(2556, 1179); // 852 x 393 橫向全螢幕
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    // 攔截 SystemChrome 平台呼叫，讓 _fullscreen() 內的 await 立即完成並執行 Navigator.push
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (_) async => null);
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    SharedPreferences.setMockInitialValues({});
    await AppStore.instance.load();
    await KvStore.instance.load();
    final fake = FakeVideoPlatform();
    VideoPlayerPlatform.instance = fake;
    AnalyzeUrl.client = MockClient((_) async => http.Response('{"url":"https://cdn.v.com/ep1.m3u8"}', 200));
    AppStore.instance.sources
      ..clear()
      ..add(BookSource({
        'bookSourceUrl': 'https://m.v.com',
        'bookSourceName': '測試影院',
        'bookSourceType': 4,
        'ruleContent': {'content': r'$.url'},
      }));
    final book = Book(name: '全螢幕測試', author: '', bookUrl: 'https://m.v.com/detail/2', origin: 'https://m.v.com', originName: '測試影院', type: 4);
    final chapters = [BookChapter('第1集', 'https://m.v.com/ep/1', 0)];

    await t.pumpWidget(MaterialApp(
      home: Builder(builder: (c) => TextButton(onPressed: () => openReader(c, book, chapters, 0), child: const Text('go'))),
    ));
    await t.tap(find.text('go'));
    for (var i = 0; i < 10; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 50));
    }

    // 進入全螢幕（等兩個 SystemChrome await 完 + 推進 PageRouteBuilder 300ms 轉場讓底層進 offstage）
    await t.tap(find.byIcon(Icons.fullscreen));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    await t.pump(const Duration(milliseconds: 400));
    await t.pump(const Duration(milliseconds: 400));
    await t.pump();

    expect(find.byIcon(Icons.fullscreen_exit), findsOneWidget);
    expect(find.byType(FittedBox), findsOneWidget);
    expect(t.getSize(find.byType(FittedBox)), const Size(852, 393));

    // 1. 觸發緩衝轉圈（非 Positioned 子元件），全螢幕尺寸必須維持 852x393
    fake.emitEvent(VideoEvent(eventType: VideoEventType.bufferingStart));
    await t.pump();
    await t.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(t.getSize(find.byType(FittedBox)), const Size(852, 393));
    fake.emitEvent(VideoEvent(eventType: VideoEventType.bufferingEnd));
    await t.pump();
    await t.pump();

    // 2. 點擊快進 10 秒（出現提示膠囊），全螢幕尺寸必須維持 852x393
    await t.tap(find.byIcon(Icons.forward_10));
    await t.pump();
    expect(find.text('快進 10 秒'), findsOneWidget);
    expect(t.getSize(find.byType(FittedBox)), const Size(852, 393));

    // 3. 水平拖曳調整進度（不可被 onLongPressCancel 取消），且全螢幕尺寸維持 852x393
    final g = await t.startGesture(const Offset(300, 180));
    await g.moveBy(const Offset(30, 0));
    await t.pump();
    await g.moveBy(const Offset(130, 0));
    await t.pump();
    expect(find.textContaining(' / 24:00'), findsOneWidget);
    expect(t.getSize(find.byType(FittedBox)), const Size(852, 393));
    await g.up();
    await t.pump();

    // 退出全螢幕，讓全螢幕的 ValueListenableBuilder 先解除監聽再釋放 VideoPage
    await t.tap(find.byIcon(Icons.fullscreen_exit));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    await t.pump(const Duration(milliseconds: 400));
    await t.pump(const Duration(milliseconds: 400));
    await t.pump();

    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 5));
  });
}
