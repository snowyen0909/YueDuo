import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legado_flutter/engine/analyze_url.dart';
import 'package:legado_flutter/models/book.dart';
import 'package:legado_flutter/models/book_source.dart';
import 'package:legado_flutter/pages/reader/reader_page.dart';
import 'package:legado_flutter/store.dart';
import 'package:legado_flutter/ui/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

    // 打開選單 → 外觀 → 切成捲動模式
    await tester.tapAt(const Offset(195, 400));
    await settle(tester);
    await tester.tap(find.text('外觀'));
    await settle(tester);
    await tester.tap(find.text('捲動'));
    await settle(tester);
    expect(store.getS('pageMode'), 'scroll');
    expect(tester.takeException(), isNull);
  });
}
