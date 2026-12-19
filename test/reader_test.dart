import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legado_flutter/engine/analyze_url.dart';
import 'package:legado_flutter/models/book.dart';
import 'package:legado_flutter/models/book_source.dart';
import 'package:legado_flutter/pages/reader/reader_page.dart';
import 'package:legado_flutter/pages/settings_page.dart';
import 'package:legado_flutter/store.dart';
import 'package:legado_flutter/tts/reader_speaker.dart';
import 'package:legado_flutter/ui/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeBgKeeper implements BackgroundAudioKeeper {
  int starts = 0;
  int stops = 0;
  bool disposed = false;
  bool active = false;

  @override
  Future<void> start() async {
    starts++;
    active = true;
  }

  @override
  Future<void> stop() async {
    stops++;
    active = false;
  }

  @override
  void dispose() {
    disposed = true;
    active = false;
  }
}

/// 讓（模擬的）網路與檔案存取真的跑完，再把動畫跑完
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pump(const Duration(milliseconds: 100));
  }
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  testWidgets('閱讀器：分頁、翻頁、跨章、切換捲動模式', (tester) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final store = AppStore.instance;
    await store.load();
    store.sources
      ..clear()
      ..add(BookSource({
        'bookSourceUrl': 'https://a.com',
        'bookSourceName': 'A',
        'ruleContent': {'content': 'id.c@html'},
      }));
    AnalyzeUrl.client = MockClient((req) async {
      final n = req.url.pathSegments.last;
      final body = List.generate(60, (i) => '<p>第$n章第$i段，這是一段很長很長的測試文字，用來把頁面塞滿。</p>').join();
      return http.Response('<div id="c">$body</div>', 200, headers: {'content-type': 'text/html; charset=utf-8'});
    });
    final book = Book(name: '測試書', bookUrl: 'https://a.com/b', origin: 'https://a.com');
    final chapters = [for (var i = 0; i < 3; i++) BookChapter('第${i + 1}章', 'https://a.com/c/${i + 1}', i)];

    await tester.pumpWidget(MaterialApp(theme: AppTheme.light(), home: ReaderPage(book: book, chapters: chapters, index: 0)));
    await settle(tester);
    expect(find.textContaining('第1章第0段'), findsOneWidget);
    final total = RegExp(r'1/(\d+)').firstMatch(
        tester.widgetList<Text>(find.byType(Text)).map((t) => t.data ?? '').firstWhere((s) => RegExp(r'^1/\d+').hasMatch(s)))!;
    final pages = int.parse(total.group(1)!);
    expect(pages, greaterThan(2));

    // 點右側翻到下一頁
    await tester.tapAt(const Offset(370, 400));
    await settle(tester);
    expect(find.textContaining('2/$pages'), findsOneWidget);
    expect(book.durChapterPos, greaterThan(0));

    // 一直翻到下一章
    for (var i = 0; i < pages - 1; i++) {
      await tester.tapAt(const Offset(370, 400));
      await settle(tester);
    }
    expect(find.textContaining('第2章第0段'), findsOneWidget);
    expect(book.durChapterIndex, 1);

    // 往回翻一頁回到上一章最後一頁
    await tester.tapAt(const Offset(20, 400));
    await settle(tester);
    expect(book.durChapterIndex, 0);
    expect(find.textContaining('$pages/$pages'), findsOneWidget);

    // 打開選單 → 設定 → 翻頁設定 → 切成捲動模式（繼承閱讀位置，不跳回首頁），並測試音量鍵翻頁開關
    await tester.tapAt(const Offset(195, 400));
    await settle(tester);
    await tester.tap(find.text('設定'));
    await settle(tester);
    expect(find.text('字體與間距'), findsOneWidget);
    await tester.tap(find.text('翻頁設定'));
    await settle(tester);
    await tester.tap(find.text('捲動'));
    await settle(tester);
    expect(store.getS('pageMode'), 'scroll');
    final readerState = tester.state(find.byType(ReaderPage)) as dynamic;
    expect(readerState.debugScrollOffset, greaterThan(0), reason: '從末頁切到上下捲動應繼承閱讀位置，不可跳回首頁');
    // 再切回滑動模式，仍停在後面而非跳回第 1 頁
    await tester.tap(find.text('滑動'));
    await settle(tester);
    expect(store.getS('pageMode'), 'slide');
    expect(readerState.debugPageIndex, greaterThan(0), reason: '從捲動切回滑動應保留目前閱讀位置');
    // 測回捲動與音量鍵翻頁開關
    await tester.tap(find.text('捲動'));
    await settle(tester);
    expect(store.getS('pageMode'), 'scroll');
    expect(find.text('音量鍵翻頁'), findsOneWidget);
    expect(store.getB('volumeKeyTurn'), isFalse);
    await tester.tap(find.text('音量鍵翻頁'));
    await settle(tester);
    expect(store.getB('volumeKeyTurn'), isTrue);
    await tester.tap(find.text('音量鍵翻頁'));
    await settle(tester);
    expect(store.getB('volumeKeyTurn'), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('音量鍵翻頁已從設定頁移出', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await AppStore.instance.load();
    await tester.pumpWidget(MaterialApp(theme: AppTheme.light(), home: const SettingsPage()));
    await tester.pump();
    expect(find.text('音量鍵翻頁'), findsNothing);
  });

  testWidgets('朗讀背景保活：開始時啟動、切句不斷開、暫停與停止時關閉', (tester) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    final keeper = _FakeBgKeeper();
    final prevKeeper = BackgroundAudioKeeper.create;
    BackgroundAudioKeeper.create = () => keeper;
    addTearDown(() => BackgroundAudioKeeper.create = prevKeeper);

    const ttsChannel = MethodChannel('flutter_tts');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(ttsChannel, (_) async => 1);
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(ttsChannel, null));

    SharedPreferences.setMockInitialValues({});
    final store = AppStore.instance;
    await store.load();
    store.sources
      ..clear()
      ..add(BookSource({
        'bookSourceUrl': 'https://a.com',
        'bookSourceName': 'A',
        'ruleContent': {'content': 'id.c@html'},
      }));
    AnalyzeUrl.client = MockClient((req) async => http.Response(
          '<div id="c"><p>第一句測試文字。第二句測試文字。第三句測試文字。</p></div>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        ));

    final book = Book(name: '朗讀書', bookUrl: 'https://a.com/tts', origin: 'https://a.com');
    final chapters = [BookChapter('第一章', 'https://a.com/c/1', 0)];

    await tester.pumpWidget(MaterialApp(theme: AppTheme.light(), home: ReaderPage(book: book, chapters: chapters, index: 0)));
    await settle(tester);
    expect(keeper.starts, 0);

    // 打開選單 → 朗讀
    await tester.tapAt(const Offset(195, 400));
    await settle(tester);
    await tester.tap(find.text('朗讀'));
    await settle(tester);
    expect(keeper.active, isTrue);
    expect(keeper.starts, 1);
    expect(keeper.stops, 0);

    // 模擬切換到下一句：保活持續運作不中斷
    final state = tester.state(find.byType(ReaderPage)) as dynamic;
    state.debugTtsNext();
    await settle(tester);
    expect(keeper.active, isTrue);
    expect(keeper.stops, 0);

    // 暫停朗讀（迷你播放器）→ 保活停止
    await tester.tap(find.byIcon(Icons.pause));
    await settle(tester);
    expect(keeper.active, isFalse);
    expect(keeper.stops, 1);

    // 恢復朗讀 → 保活重新啟動
    await tester.tap(find.byIcon(Icons.play_arrow));
    await settle(tester);
    expect(keeper.active, isTrue);
    expect(keeper.starts, 2);

    // 關閉朗讀 → 保活停止
    await tester.tap(find.byIcon(Icons.close));
    await settle(tester);
    expect(keeper.active, isFalse);

    // 朗讀由全 App 共用，離開閱讀頁不影響（已停止就不會再啟動）
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(keeper.active, isFalse);
  });
}
