import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_flutter/models/book.dart';
import 'package:legado_flutter/pages/stats_page.dart';
import 'package:legado_flutter/services/reading_stats.dart';
import 'package:legado_flutter/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

String ago(int d) => ReadingStats.dayKey(DateTime.now().subtract(Duration(days: d)));

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ReadingStats.instance.days.clear();
    ReadingStats.instance.names.clear();
    ReadingStats.instance.lastRead.clear();
  });

  test('連續天數：今天沒讀時從昨天算起；最長紀錄', () {
    final s = ReadingStats.instance;
    for (final d in [1, 2, 3, 6, 7, 8, 9, 10]) {
      s.days[ago(d)] = DayStat(seconds: 600);
    }
    s.days[ago(4)] = DayStat(seconds: 20); // 只讀 20 秒不算
    expect(s.currentStreak, 3);
    expect(s.longestStreak, 5);
    s.days[ago(0)] = DayStat(chapters: 1);
    expect(s.currentStreak, 4);
  });

  testWidgets('翻頁、讀完一章都有記到今天', (t) async {
    final s = ReadingStats.instance;
    s.start(Book(name: '測試', bookUrl: 'u1', origin: 'o'));
    s.page();
    s.page();
    s.chapter();
    s.stop();
    final d = s.days[ago(0)]!;
    expect(d.pages, 2);
    expect(d.chapters, 1);
    expect(d.books.keys, ['u1']);
    expect(s.names['u1']!.$1, '測試');
  });

  test('刪除一本書的紀錄會扣掉它的時間；全部清除', () async {
    final s = ReadingStats.instance;
    s.days[ago(0)] = DayStat(seconds: 900, books: {'a': 600, 'b': 300});
    s.days[ago(1)] = DayStat(seconds: 200, books: {'a': 200});
    s.names['a'] = ('甲', '', '', '');
    s.names['b'] = ('乙', '', '', '');
    s.lastRead['a'] = 2;
    s.lastRead['b'] = 1;
    expect(s.history().map((h) => h.$1).toSet(), {'a', 'b'});
    await s.removeBook('a');
    expect(s.days[ago(0)]!.seconds, 300);
    expect(s.days.containsKey(ago(1)), isFalse);
    expect(s.history().map((h) => h.$1), ['b']);
    await s.clearAll();
    expect(s.days, isEmpty);
    expect(s.history(), isEmpty);
  });

  test('閱讀紀錄和統計分開：刪紀錄不動統計，清統計不動紀錄', () async {
    final s = ReadingStats.instance;
    s.days[ago(0)] = DayStat(seconds: 900, books: {'a': 600, 'b': 300});
    s.lastRead['a'] = 2;
    s.lastRead['b'] = 1;
    await s.removeHistory('a');
    expect(s.history().map((h) => h.$1), ['b']);
    expect(s.days[ago(0)]!.seconds, 900);
    await s.clearStats();
    expect(s.days, isEmpty);
    expect(s.history().map((h) => h.$1), ['b']);
    await s.clearHistory();
    expect(s.history(), isEmpty);
  });

  testWidgets('無痕模式不留紀錄、不算統計', (t) async {
    final s = ReadingStats.instance;
    await AppStore.instance.set('incognito', true);
    s.start(Book(name: '偷偷看', bookUrl: 'secret', origin: 'o'));
    s.page();
    s.chapter();
    s.stop();
    expect(s.lastRead.containsKey('secret'), isFalse);
    expect(s.days[ago(0)]?.pages ?? 0, 0);
    await AppStore.instance.set('incognito', false);
  });

  testWidgets('統計頁畫得出來', (t) async {
    t.view.physicalSize = const Size(1179, 2556);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    final s = ReadingStats.instance;
    for (var d = 0; d < 40; d++) {
      if (d % 5 == 4) continue;
      s.days[ago(d)] = DayStat(seconds: (d * 397) % 5400 + 120, chapters: d % 4 + 1, pages: d * 3 % 40 + 5, books: {'u${d % 3}': 900});
    }
    await t.pumpWidget(const MaterialApp(home: StatsPage()));
    await t.pump();
    expect(find.text('閱讀統計'), findsOneWidget);
    expect(find.text('連續閱讀天數'), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.tap(find.text('小時'));
    await t.pump();
    expect(t.takeException(), isNull);
  });
}
