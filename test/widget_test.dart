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

  testWidgets('App 能啟動並切換三個分頁', (tester) async {
    SharedPreferences.setMockInitialValues({
      'sources': '[{"bookSourceUrl":"https://a.com","bookSourceName":"測試源","loginUrl":"/login"}]',
    });
    await AppStore.instance.load();
    await tester.pumpWidget(const MyApp());
    expect(find.text('書架'), findsWidgets);

    await tester.tap(find.text('搜尋'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);

    await tester.tap(find.text('書源'));
    await tester.pumpAndSettle();
    expect(find.text('測試源'), findsOneWidget);
    expect(find.textContaining('需登入'), findsOneWidget);

    await tester.tap(find.text('測試源'));
    await tester.pumpAndSettle();
    expect(find.text('編輯 Cookie'), findsOneWidget);
  });
}
