import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_flutter/models/book.dart';
import 'package:legado_flutter/pages/reader_launcher.dart';
import 'package:legado_flutter/store.dart';
import 'package:legado_flutter/ui/nav_tabs.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppStore.instance.load();
    AppStore.instance.settings.remove('tabOrder');
    await AppStore.instance.set('hiddenTabs', <int>[]);
  });

  test('導覽列順序：照使用者排的，缺的補在後面，書架與我的不能隱藏', () async {
    // 閱讀統計不放在導覽列（從「我的」進入）
    expect(visibleTabs(), defaultTabOrder.where((i) => i != 4).toList());
    await AppStore.instance.set('tabOrder', [5, 4, 0]);
    await AppStore.instance.set('hiddenTabs', [0, 5, 2]);
    expect(visibleTabs(), [5, 0, 6, 1, 3]);
  });

  testWidgets('拖曳排序的頁面畫得出來，開關會隱藏分頁', (t) async {
    await t.pumpWidget(const MaterialApp(home: NavTabsPage()));
    await t.pumpAndSettle();
    expect(find.text('瀏覽'), findsOneWidget);
    // 第 3 個開關是「發現」（書架、瀏覽、發現…）
    await t.tap(find.byType(Switch).at(2));
    await t.pumpAndSettle();
    expect(visibleTabs(), isNot(contains(1)));
  });

  testWidgets('不在書架上的書：問要不要加入書架', (t) async {
    final b = Book(name: '路過的書', bookUrl: 'https://x.test/b/1', origin: 'https://x.test');
    late BuildContext ctx;
    await t.pumpWidget(MaterialApp(home: Builder(builder: (c) {
      ctx = c;
      return const Scaffold();
    })));
    askAddToShelf(ctx, b);
    await t.pumpAndSettle();
    expect(find.text('加入書架？'), findsOneWidget);
    await t.tap(find.text('加入書架'));
    await t.pumpAndSettle();
    expect(AppStore.instance.inShelf(b), isTrue);
    await AppStore.instance.removeFromShelf(b);
  });
}
