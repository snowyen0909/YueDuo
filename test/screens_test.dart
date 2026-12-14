// 介面截圖（給開發時目視檢查用）：SCREENSHOTS=1 flutter test test/screens_test.dart --update-goldens
// 圖檔輸出到 test/goldens/（不進版控）。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legado_flutter/engine/analyze_url.dart';
import 'package:legado_flutter/engine/kv_store.dart';
import 'package:legado_flutter/main.dart';
import 'package:legado_flutter/models/book.dart';
import 'package:legado_flutter/models/book_source.dart';
import 'package:legado_flutter/pages/book_detail_page.dart';
import 'package:legado_flutter/pages/login_page.dart';
import 'package:legado_flutter/pages/reader/reader_page.dart';
import 'package:legado_flutter/pages/search_page.dart';
import 'package:legado_flutter/store.dart';
import 'package:legado_flutter/ui/app_host.dart';
import 'package:legado_flutter/ui/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> loadFont(String family, List<String> files) async {
  final l = FontLoader(family);
  for (final f in files) {
    if (File(f).existsSync()) l.addFont(Future.value(ByteData.view(File(f).readAsBytesSync().buffer)));
  }
  await l.load();
}

Future<void> settle(WidgetTester t) async {
  for (var i = 0; i < 8; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
    await t.pump(const Duration(milliseconds: 120));
  }
  await t.pump(const Duration(seconds: 1));
}

const host = 'https://v1.qingtian618.com';
http.Response j(Object o) => http.Response(jsonEncode(o), 200, headers: {'content-type': 'application/json; charset=utf-8'});

final names = ['十日終焉', '詭秘之主', '道詭異仙', '我在精神病院學斬神', '宿命之環', '凡人修仙傳', '劍來', '雪中悍刀行'];

http.Client server() => MockClient((req) async {
      final p = req.url.path;
      if (p == '/static/source_config/config.json') {
        return j({'version': '5', 'hosts': [host, 'https://v2.qingtian618.com'], '小说': ['番茄', '七猫', '书旗', '塔读', 'QQ阅读']});
      }
      if (p == '/discovestyle') {
        return j({'data': [
          for (final t in ['熱門標籤', '玄幻', '都市', '仙俠', '歷史', '科幻', '懸疑', '遊戲', '輕小說', '完本精品', '新書榜', '巔峰榜'])
            {'title': t, 'url': '$host/discover?t=$t&page={{page}}', 'style': {'layout_flexGrow': 1, 'layout_flexBasisPercent': 0.25}}
        ]});
      }
      if (p == '/discover' || p == '/search') {
        return j({'data': [
          for (var i = 0; i < names.length; i++)
            {'book_name': names[i], 'author': '作者$i', 'book_id': 'b$i', 'source': '番茄', 'tab': '小说',
             'abstract': '這是一段簡介，講述主角在一個奇異的世界裡，面對各種謎團與挑戰的故事。' * 2, 'tags': '玄幻,懸疑', 'last_chapter_title': '第${100 + i}章 終局'}
        ]});
      }
      if (p.startsWith('/c/')) {
        final body = List.generate(30, (i) => '<p>第$i段　夜色深沉，城市的燈火像一條流動的河。他站在窗前，看著遠方的霓虹一盞一盞亮起，心裡卻是一片空白。</p>').join();
        return http.Response('<div id="c">$body</div>', 200, headers: {'content-type': 'text/html; charset=utf-8'});
      }
      return http.Response('', 404);
    });

void main() {
  final enabled = Platform.environment['SCREENSHOTS'] == '1';
  final realPath = Platform.environment['LEGADO_REAL_SOURCE'];

  setUpAll(() async {
    if (!enabled) return;
    await loadFont('Noto', [
      '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc',
      '/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc',
    ]);
    await loadFont('MaterialIcons', ['/opt/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf']);
    AppTheme.fontFamily = 'Noto';
  });

  Future<void> prepare(WidgetTester t, {bool dark = false}) async {
    t.view.physicalSize = const Size(1179, 2556); // iPhone 15
    t.view.devicePixelRatio = 3;
    t.platformDispatcher.platformBrightnessTestValue = dark ? Brightness.dark : Brightness.light;
    SharedPreferences.setMockInitialValues({});
    final store = AppStore.instance;
    await store.load();
    await KvStore.instance.load();
    AnalyzeUrl.client = server();
    AppJsHost.install();
    store.sources
      ..clear()
      ..addAll([
        if (realPath != null && File(realPath).existsSync()) ...BookSource.parseList(File(realPath).readAsStringSync()),
        BookSource({'bookSourceUrl': 'https://a.com', 'bookSourceName': '筆趣閣', 'bookSourceGroup': '小說', 'searchUrl': '/s?q={{key}}',
          'ruleContent': {'content': 'id.c@html'}}),
        BookSource({'bookSourceUrl': 'https://b.com', 'bookSourceName': '有聲小說吧', 'bookSourceGroup': '有聲', 'bookSourceType': 1}),
      ]);
    store.shelf
      ..clear()
      ..addAll([
        for (var i = 0; i < 7; i++)
          Book(name: names[i], author: '作者$i', bookUrl: 'https://a.com/b/$i', origin: 'https://a.com', originName: '筆趣閣',
              durChapterIndex: i * 37, durChapterTitle: i == 3 ? '' : '第${i * 37 + 1}章 夜色', totalChapters: 300,
              lastChapter: '第300章 終局', intro: '這是一段簡介。' * 6, kind: '玄幻,懸疑,完結', type: i == 5 ? 1 : 0),
      ]);
    addTearDown(t.view.reset);
  }

  Future<void> shot(WidgetTester t, String name) async {
    await expectLater(find.byType(MaterialApp).first, matchesGoldenFile('goldens/$name.png'));
  }

  testWidgets('書架', (t) async {
    await prepare(t);
    await t.pumpWidget(const MyApp());
    await settle(t);
    await shot(t, '01_bookshelf');
    await t.tap(find.byIcon(Icons.view_list_outlined));
    await settle(t);
    await shot(t, '02_bookshelf_list');
  }, skip: !enabled);

  testWidgets('發現', (t) async {
    await prepare(t);
    await t.pumpWidget(const MyApp());
    await t.tap(find.text('發現'));
    await settle(t);
    await settle(t);
    await shot(t, '03_explore');
  }, skip: !enabled);

  testWidgets('書源、我的', (t) async {
    await prepare(t);
    await t.pumpWidget(const MyApp());
    await t.tap(find.text('書源'));
    await settle(t);
    await shot(t, '04_sources');
    await t.tap(find.text('我的'));
    await settle(t);
    await shot(t, '05_settings');
  }, skip: !enabled);

  testWidgets('搜尋', (t) async {
    await prepare(t);
    await t.pumpWidget(MaterialApp(theme: AppTheme.light(), home: const SearchPage(initial: '詭秘')));
    await settle(t);
    await settle(t);
    await shot(t, '06_search');
  }, skip: !enabled);

  testWidgets('詳情', (t) async {
    await prepare(t);
    final b = AppStore.instance.shelf[1];
    await t.pumpWidget(MaterialApp(theme: AppTheme.light(), home: BookDetailPage(book: b)));
    await settle(t);
    await shot(t, '07_detail');
  }, skip: !enabled);

  testWidgets('閱讀', (t) async {
    await prepare(t);
    final b = AppStore.instance.shelf[0];
    final chapters = [for (var i = 0; i < 5; i++) BookChapter('第${i + 1}章 夜色', 'https://a.com/c/$i', i)];
    await t.pumpWidget(MaterialApp(theme: AppTheme.light(), home: ReaderPage(book: b, chapters: chapters, index: 0)));
    await settle(t);
    await shot(t, '08_reader');
    await t.tapAt(const Offset(196, 420));
    await settle(t);
    await shot(t, '09_reader_menu');
  }, skip: !enabled);

  testWidgets('登入', (t) async {
    await prepare(t);
    final s = AppStore.instance.sources.first;
    await t.pumpWidget(MaterialApp(theme: AppTheme.light(), home: FormLoginPage(source: s)));
    await settle(t);
    await shot(t, '10_login');
  }, skip: !enabled || realPath == null);
}
