// 刻意保留這個檔案：避免 `flutter create .` 產生預設的計數器測試。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_flutter/main.dart';
import 'package:legado_flutter/models/book_source.dart';
import 'package:legado_flutter/pages/disclaimer_page.dart' show disclaimerSettingsKey, disclaimerVersion;
import 'package:legado_flutter/services/app_locale.dart';
import 'package:legado_flutter/services/chinese_convert.dart';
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
      'settings': '{"$disclaimerSettingsKey":"$disclaimerVersion"}',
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
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('外觀與配色'), findsOneWidget);
    expect(find.text('字體設定'), findsOneWidget);
    expect(find.text('介面語言'), findsOneWidget);
    // 捲動一下避開底部浮動導覽列再點備份
    await tester.drag(find.byType(ListView).first, const Offset(0, -320));
    await tester.pumpAndSettle();
    await tester.tap(find.text('備份與同步'));
    await tester.pumpAndSettle();
    expect(find.text('WebDAV 同步'), findsOneWidget);
    expect(find.text('匯出完整備份'), findsOneWidget);
    expect(find.text('從檔案還原'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('我的頁：字體設定與 App 介面繁中／簡中切換', (tester) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({
      'settings': '{"$disclaimerSettingsKey":"$disclaimerVersion"}',
    });
    await AppStore.instance.load();
    await tester.runAsync(() => ChineseConvert.instance.ensureT2S());
    await AppLocale.instance.setLanguage(AppLocale.zhHant);
    addTearDown(() => AppLocale.instance.setLanguage(AppLocale.zhHant));

    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();

    // 切到「我的」並進入「字體設定」
    await tester.tap(find.byIcon(Icons.person_outline));
    await tester.pumpAndSettle();
    await tester.tap(find.text('字體設定'));
    await tester.pumpAndSettle();
    expect(find.text('閱讀字體'), findsOneWidget);
    expect(find.text('匯入自訂字體'), findsOneWidget);
    expect(find.text('字級'), findsOneWidget);
    expect(find.text('行距'), findsOneWidget);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    // 切換 App 語言為簡體中文（選單含「跟隨系統」且無多餘副標說明）
    await tester.tap(find.text('介面語言'));
    await tester.pumpAndSettle();
    expect(find.text('跟隨系統'), findsWidgets);
    expect(find.text('台灣用字'), findsNothing);
    await tester.tap(find.text('简体中文'));
    await tester.pumpAndSettle();
    expect(AppLocale.isSimplified, isTrue);
    expect(find.text('字体设置'), findsOneWidget);
    expect(find.text('界面语言'), findsOneWidget);
    expect(find.text('漫画翻译'), findsOneWidget);
    expect(find.text('外观与配色'), findsOneWidget);
    expect(find.text('阅读记录'), findsOneWidget);

    // 切回跟隨系統與繁體中文
    await tester.tap(find.text('界面语言'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('繁體中文'));
    await tester.pumpAndSettle();
    expect(AppLocale.isSimplified, isFalse);
    expect(find.text('字體設定'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
