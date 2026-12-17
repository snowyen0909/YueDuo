// 刻意保留這個檔案：避免 `flutter create .` 產生預設的計數器測試。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_flutter/main.dart';
import 'package:legado_flutter/models/book_source.dart';
import 'package:legado_flutter/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('書源 JSON 解析', () {
    final list = BookSource.parseList(
        '[{"bookSourceUrl":"https://a.com","bookSourceName":"A","ruleSearch":{"bookList":"class.item"}}]');
    expect(list.single.name, 'A');
    expect(list.single.ruleSearch['bookList'], 'class.item');
  });

  testWidgets('App 能啟動並切換四個分頁', (tester) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({
      'sources': '[{"bookSourceUrl":"https://a.com","bookSourceName":"測試源","loginUrl":"/login","bookSourceGroup":"小說"}]',
      'shelf': '[{"name":"範例書","author":"作者","bookUrl":"https://a.com/b","origin":"https://a.com","durChapterTitle":"第一章"}]',
    });
    await AppStore.instance.load();
    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();
    expect(find.text('繼續閱讀'), findsOneWidget);
    expect(find.text('範例書'), findsWidgets);

    await tester.tap(find.byIcon(Icons.explore_outlined));
    await tester.pumpAndSettle();
    expect(find.text('沒有可用的發現頁'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.hub_outlined));
    await tester.pumpAndSettle();
    expect(find.text('測試源'), findsOneWidget);
    expect(find.text('需登入'), findsOneWidget);
    await tester.tap(find.text('測試源'));
    await tester.pumpAndSettle();
    expect(find.text('網頁登入'), findsOneWidget);
    expect(find.text('編輯 Cookie'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    // 閱讀統計不在導覽列，從「我的」上方的本週閱讀卡進入
    expect(find.byIcon(Icons.insights_outlined), findsNothing);
    await tester.tap(find.byIcon(Icons.person_outline));
    await tester.pumpAndSettle();
    expect(find.text('閱讀紀錄'), findsOneWidget);
    await tester.tap(find.text('本週閱讀'));
    await tester.pumpAndSettle();
    expect(find.text('閱讀統計'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('外觀與配色'), findsOneWidget);
    // 備份與同步在子頁裡
    await tester.tap(find.text('備份與 iCloud 同步'));
    await tester.pumpAndSettle();
    expect(find.text('WebDAV 同步'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
