import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legado_flutter/engine/analyze_url.dart';
import 'package:legado_flutter/models/book_source.dart';
import 'package:legado_flutter/pages/palette_editor_page.dart';
import 'package:legado_flutter/pages/source_editor_page.dart';
import 'package:legado_flutter/pages/search_page.dart';
import 'package:legado_flutter/services/backup.dart';
import 'package:legado_flutter/store.dart';
import 'package:legado_flutter/ui/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppStore.instance.load();
    AppStore.instance.sources.clear();
  });

  test('自訂配色：只給日間四色就能推出夜間，且夜間文字夠亮', () {
    final p = paletteFromMap({'accent': 0xFF00A6A6, 'bg': 0xFFFDF6E3, 'card': 0xFFFFFFFF, 'ink': 0xFF3C3A36});
    expect(p.accent, const Color(0xFF00A6A6));
    expect(p.nBg.computeLuminance(), lessThan(0.03));
    expect(p.nInk.computeLuminance(), greaterThan(0.6));
    final q = paletteFromMap({'accent': 0xFF00A6A6, 'bg': 0xFFFDF6E3, 'card': 0xFFFFFFFF, 'ink': 0xFF3C3A36, 'nBg': 0xFF000000});
    expect(q.nBg, const Color(0xFF000000));
  });

  test('舊版選了「松綠」會轉成同色的自訂配色；選了自訂的維持自訂', () async {
    SharedPreferences.setMockInitialValues({'settings': '{"palette":1}'});
    await AppStore.instance.load();
    expect(AppStore.instance.getB('useCustomPalette'), isTrue);
    expect((AppStore.instance.get<Map?>('customPalette')!)['accent'], palettes[1].accent.toARGB32());
    SharedPreferences.setMockInitialValues({'settings': '{"palette":0}'});
    await AppStore.instance.load();
    expect(AppStore.instance.getB('useCustomPalette'), isFalse);
  });

  test('搜尋類型：依書源類型、分組關鍵字判斷，聚合書源都算', () {
    BookSource src(int type, String group, [String name = 'x']) =>
        BookSource({'bookSourceUrl': 'u', 'bookSourceName': name, 'bookSourceType': type, 'bookSourceGroup': group});
    expect(SearchPageKinds.matches(src(2, ''), 'comic'), isTrue);
    expect(SearchPageKinds.matches(src(0, '漫画'), 'comic'), isTrue);
    expect(SearchPageKinds.matches(src(0, '小说'), 'comic'), isFalse);
    expect(SearchPageKinds.matches(src(0, '聚合,番茄'), 'comic'), isTrue);
    expect(SearchPageKinds.matches(src(1, ''), 'text'), isFalse);
    expect(SearchPageKinds.matches(src(1, ''), 'audio'), isTrue);
    expect(SearchPageKinds.matches(src(1, ''), 'all'), isTrue);
  });

  test('備份檔：匯出再還原，書源與書架會合併回來', () async {
    final store = AppStore.instance;
    store.sources.add(BookSource({'bookSourceUrl': 'https://a.com', 'bookSourceName': 'A'}));
    final text = await Backup.encode();
    store.sources.clear();
    final (n, _) = await Backup.restore(text);
    expect(n, 1);
    expect(store.sources.single.name, 'A');
    expect(() => Backup.restore('{"foo":1}'), throwsA(isA<Exception>()));
  });

  testWidgets('自訂配色頁：套用後切換到自訂配色', (t) async {
    t.view.physicalSize = const Size(1179, 2556);
    t.view.devicePixelRatio = 3;
    await t.pumpWidget(MaterialApp(theme: AppTheme.light(), home: const PaletteEditorPage()));
    await t.tap(find.text('套用'));
    await t.pumpAndSettle();
    expect(AppStore.instance.getB('useCustomPalette'), isTrue);
    expect(AppStore.instance.get<Map?>('customPalette'), isNotNull);
  });

  testWidgets('書源編輯：改欄位、JSON 分頁同步、儲存回書源清單', (t) async {
    t.view.physicalSize = const Size(1179, 2556);
    t.view.devicePixelRatio = 3;
    final src = BookSource({
      'bookSourceUrl': 'https://a.com',
      'bookSourceName': '舊名',
      'ruleSearch': jsonEncode({'bookList': 'li', 'name': 'a@text'}),
    });
    AppStore.instance.sources.add(src);
    await t.pumpWidget(MaterialApp(theme: AppTheme.light(), home: SourceEditorPage(source: src)));
    await t.pumpAndSettle();

    await t.enterText(find.widgetWithText(TextField, '舊名'), '新名');
    await t.tap(find.text('搜尋'));
    await t.pumpAndSettle();
    expect(find.widgetWithText(TextField, 'a@text'), findsOneWidget); // 字串型規則也能編輯
    await t.enterText(find.widgetWithText(TextField, 'a@text'), 'a.title@text');

    await t.ensureVisible(find.text('JSON'));
    await t.pumpAndSettle();
    await t.tap(find.text('JSON'));
    await t.pumpAndSettle();
    final jsonField = find.byType(TextField).last;
    final text = t.widget<TextField>(jsonField).controller!.text;
    expect(text, contains('"新名"'));
    expect(text, contains('a.title@text'));
    // 在 JSON 分頁改，回到欄位分頁要看得到
    await t.enterText(jsonField, text.replaceAll('"li"', '"ul li"'));
    await t.tap(find.text('搜尋'));
    await t.pumpAndSettle();
    expect(find.widgetWithText(TextField, 'ul li'), findsOneWidget);

    await t.tap(find.text('儲存'));
    await t.pumpAndSettle();
    final saved = AppStore.instance.sources.single;
    expect(saved.name, '新名');
    expect(saved.ruleSearch['bookList'], 'ul li');
    expect(saved.ruleSearch['name'], 'a.title@text');
  });

  testWidgets('書源除錯：依序跑搜尋→詳情→目錄→正文', (t) async {
    t.view.physicalSize = const Size(1179, 2556);
    t.view.devicePixelRatio = 3;
    AnalyzeUrl.client = MockClient((req) async {
      final p = req.url.path;
      final html = switch (p) {
        '/s' => '<li><a href="/b/1">好書</a><i>某人</i></li>',
        '/b/1' => '<h1>好書</h1><ul><li><a href="/c/1">第一章</a></li><li><a href="/c/2">第二章</a></li></ul>',
        _ => '<div id="c">第一章的內容在這裡</div>',
      };
      return http.Response(html, 200, headers: {'content-type': 'text/html; charset=utf-8'});
    });
    await t.pumpWidget(MaterialApp(theme: AppTheme.light(), home: const SourceEditorPage()));
    await t.ensureVisible(find.text('JSON'));
    await t.pumpAndSettle();
    await t.tap(find.text('JSON'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).last, jsonEncode({
      'bookSourceUrl': 'https://a.com',
      'bookSourceName': '測試',
      'searchUrl': '/s?q={{key}}',
      'ruleSearch': {'bookList': 'tag.li', 'name': 'tag.a@text', 'author': 'tag.i@text', 'bookUrl': 'tag.a@href'},
      'ruleToc': {'chapterList': 'tag.li', 'chapterName': 'tag.a@text', 'chapterUrl': 'tag.a@href'},
      'ruleContent': {'content': 'id.c@text'},
    }));
    await t.tap(find.byIcon(Icons.bug_report_outlined));
    await t.pumpAndSettle();
    await t.tap(find.text('開始'));
    for (var i = 0; i < 20; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await t.pump();
    }
    expect(find.textContaining('搜尋到 1 本'), findsOneWidget);
    expect(find.textContaining('共 2 章'), findsOneWidget);
    expect(find.textContaining('第一章的內容在這裡'), findsOneWidget);
    expect(find.textContaining('✓ 完成'), findsOneWidget);
  });
}
