// 介面截圖（給開發時目視檢查用）：SCREENSHOTS=1 flutter test test/screens_test.dart --update-goldens
// 圖檔輸出到 test/goldens/（不進版控）。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_flutter/pages/video_page.dart';
import 'package:legado_flutter/pages/stats_page.dart';
import 'package:legado_flutter/pages/rss_page.dart';
import 'package:legado_flutter/models/rss_source.dart';
import 'package:legado_flutter/services/deep_link.dart';
import 'package:legado_flutter/services/reading_stats.dart';
import 'package:legado_flutter/tts/read_aloud.dart';
import 'package:legado_flutter/pages/listen_page.dart';
import 'package:legado_flutter/pages/palette_editor_page.dart';
import 'package:legado_flutter/pages/bookshelf_page.dart';
import 'package:legado_flutter/pages/history_page.dart';
import 'package:legado_flutter/pages/reader_launcher.dart';
import 'package:legado_flutter/pages/reader/tap_zone_page.dart';
import 'package:legado_flutter/pages/replace_rules_page.dart';
import 'package:legado_flutter/services/bookmarks.dart';
import 'package:legado_flutter/services/local_book.dart';
import 'package:legado_flutter/services/chinese_convert.dart';
import 'package:legado_flutter/services/custom_fonts.dart';
import 'package:legado_flutter/services/web_reader.dart';
import 'package:legado_flutter/services/replace_rules.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'fake_video.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legado_flutter/engine/analyze_url.dart';
import 'package:legado_flutter/engine/kv_store.dart';
import 'package:legado_flutter/pages/explore_page.dart';
import 'package:legado_flutter/main.dart';
import 'package:legado_flutter/pages/disclaimer_page.dart' show disclaimerSettingsKey, disclaimerVersion;
import 'package:legado_flutter/models/book.dart';
import 'package:legado_flutter/models/book_source.dart';
import 'package:legado_flutter/pages/book_detail_page.dart';
import 'package:legado_flutter/pages/login_page.dart';
import 'package:legado_flutter/pages/reader/reader_page.dart';
import 'package:legado_flutter/pages/search_page.dart';
import 'package:legado_flutter/services/book_cache.dart';
import 'package:legado_flutter/store.dart';
import 'package:legado_flutter/pages/reader/curl_pager.dart';
import 'package:legado_flutter/pages/tts_voices_page.dart';
import 'package:legado_flutter/tts/offline_voices.dart';
import 'package:legado_flutter/pages/aidoku_page.dart';
import 'package:legado_flutter/aidoku/aidoku_manager.dart';
import 'package:legado_flutter/pages/source_editor_page.dart';
import 'package:legado_flutter/ui/widgets.dart';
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

/// 真實資料（由本機一次性抓取，存在 /tmp；沒有就用假資料）
List<Book> fixtureBooks() {
  final f = File('/tmp/fixture_books.json');
  if (!f.existsSync()) {
    return [for (var i = 0; i < names.length; i++) Book(name: names[i], author: '作者$i', bookUrl: 'https://a.com/b/$i', origin: 'https://a.com')];
  }
  return (jsonDecode(f.readAsStringSync()) as List).map((e) => Book.fromJson(Map<String, dynamic>.from(e))).toList();
}

List<String> fixtureToc() {
  final f = File('/tmp/fixture_toc.json');
  return f.existsSync() ? (jsonDecode(f.readAsStringSync()) as List).cast<String>() : [for (var i = 1; i <= 40; i++) '第$i章 夜色'];
}

String fixtureContent() {
  final f = File('/tmp/fixture_content.txt');
  return f.existsSync() ? f.readAsStringSync() : List.generate(30, (i) => '　　夜色深沉，城市的燈火像一條流動的河。').join('\n');
}

http.Client server() => MockClient((req) async {
      final p = req.url.path;
      if (req.url.host == 'aidoku-community.github.io') {
        return http.Response.bytes(File('test/fixtures/aidoku/index.min.json').readAsBytesSync(), 200,
            headers: {'content-type': 'application/json; charset=utf-8'});
      }
      if (req.url.host.contains('webmota')) {
        final fb = fixtureBooks();
        String body;
        if (p == '/search') {
          body = [for (var i = 0; i < fb.length && i < 12; i++) '<div class="comics-card"><a class="comics-card__poster" href="/comic/m$i"><amp-img noloading src="${fb[i].coverUrl}"></amp-img></a><h3>${fb[i].name}</h3></div>'].join();
        } else if (p.startsWith('/api/')) {
          return j({'items': [for (var i = 0; i < fb.length && i < 12; i++) {'comic_id': 'm$i', 'topic_img': 'x.jpg', 'name': fb[i].name}], 'next': null});
        } else if (p.startsWith('/comic/')) {
          final b = fb.first;
          body = '<html><head><meta name="og:image" content="${b.coverUrl}"><meta name="og:novel:book_name" content="${b.name}">'
              '<meta name="og:novel:author" content="${b.author}"><meta name="og:description" content="《${b.name}》全集，${b.intro}">'
              '<meta name="og:novel:status" content="連載中"></head><body><span class="tag">連載中</span><span class="tag">國漫</span><span class="tag">懸疑</span>'
              '<div><div class="section-title">章節目錄</div><div class="pure-g" id="x">'
              '${[for (var i = 1; i <= 24; i++) '<a class="comics-chapters__item" href="/user/page_direct?comic_id=m0&chapter_slot=$i"><span>第$i話</span></a>'].join()}</div></div></body></html>';
        } else {
          body = '';
        }
        return http.Response.bytes(utf8.encode('<html><body>$body</body></html>'), 200, headers: {'content-type': 'text/html; charset=utf-8'});
      }
      if (p == '/static/source_config/config.json') {
        return j({'version': '5', 'hosts': [host, 'https://v2.qingtian618.com'], '小说': ['番茄', '七猫', '书旗', '塔读', 'QQ阅读']});
      }
      if (p == '/discovestyle') {
        Map h(String t) => {'title': '°・*.☆ $t ☆.*・°', 'url': '', 'style': {'layout_flexGrow': 1, 'layout_flexBasisPercent': 1}};
        Map k(String t) => {'title': t, 'url': '$host/discover?t=$t&page={{page}}', 'style': {'layout_flexGrow': 1, 'layout_flexBasisPercent': 0.29}};
        return j({'data': [
          h('排行榜'), for (final t in ['巔峰榜', '黑馬榜', '追更榜', '閱讀榜', '推薦榜', '月票榜', '完本榜', '書友榜', '禮物榜']) k(t),
          h('熱門標籤'), for (final t in ['玄幻', '穿越', '系統', '都市', '重生', '仙俠', '同人', '末日求生', '懸疑靈異', '空間', '多女主', '都市腦洞']) k(t),
          h('主題'), for (final t in ['都市生活', '搞笑輕鬆', '武俠', '懸疑', '遊戲動漫', '都市種田', '西方奇幻', '東方玄幻', '架空']) k(t),
        ]});
      }
      if (p == '/discover' || p == '/search') {
        final fb = fixtureBooks();
        final from = p == '/discover' ? (fb.length > 12 ? 12 : 0) : 0;
        return j({'data': [
          for (final b in fb.skip(from).take(18))
            {'book_name': b.name, 'author': b.author, 'book_id': b.bookUrl.hashCode.toString(), 'source': '番茄', 'tab': '小说',
             'abstract': b.intro, 'tags': b.kind, 'thumb_url': b.coverUrl, 'last_chapter_title': b.lastChapter}
        ]});
      }
      if (p.startsWith('/b/')) {
        final toc = fixtureToc();
        return http.Response('<ul>${[for (var i = 0; i < toc.length; i++) '<li><a href="/c/$i">${toc[i]}</a></li>'].join()}</ul>', 200,
            headers: {'content-type': 'text/html; charset=utf-8'});
      }
      if (p.startsWith('/c/')) {
        final body = fixtureContent().split('\n').map((l) => '<p>$l</p>').join();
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
    await loadFont('Menlo', ['/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf']);
    await loadFont('MaterialIcons', ['/opt/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf']);
    AppTheme.fontFamily = 'Noto';
    await loadFont('NotoSerif', [
      '/usr/share/fonts/opentype/noto/NotoSerifCJK-SemiBold.ttc',
      '/usr/share/fonts/opentype/noto/NotoSerifCJK-Bold.ttc',
    ]);
    AppTheme.serifOverride = 'NotoSerif';
  });

  Future<void> prepare(WidgetTester t, {bool dark = false, int palette = 0}) async {
    t.view.physicalSize = const Size(1179, 2556); // iPhone 15
    t.view.devicePixelRatio = 3;
    t.platformDispatcher.platformBrightnessTestValue = dark ? Brightness.dark : Brightness.light;
    SharedPreferences.setMockInitialValues({
      'settings': '{"$disclaimerSettingsKey":"$disclaimerVersion"}',
    });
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
          'ruleToc': {'chapterList': 'tag.li', 'chapterName': 'tag.a@text', 'chapterUrl': 'tag.a@href'},
          'ruleContent': {'content': 'id.c@html'}}),
        BookSource({'bookSourceUrl': 'https://b.com', 'bookSourceName': '有聲小說吧', 'bookSourceGroup': '有聲', 'bookSourceType': 1}),
      ]);
    final fb = fixtureBooks();
    final toc = fixtureToc();
    store.shelf
      ..clear()
      ..addAll([
        for (var i = 0; i < 8 && i < fb.length; i++)
          fb[i].copy()
            ..bookUrl = 'https://a.com/b/$i'
            ..origin = 'https://a.com'
            ..originName = '番茄'
            ..durChapterIndex = [6, 120, 3, 0, 410, 33, 77, 250][i]
            ..durChapterTitle = i == 3 ? '' : toc[[6, 20, 3, 0, 30, 33, 17, 25][i] % toc.length]
            ..totalChapters = [1496, 300, 820, 500, 960, 150, 1200, 400][i]
            ..type = i == 5 ? 1 : 0
            ..group = i >= 5 ? '追更中' : '',
      ]);
    if (palette > 0) {
      store.settings['useCustomPalette'] = true;
      store.settings['customPalette'] = {'accent': palettes[palette].accent.toARGB32(), 'bg': palettes[palette].bg.toARGB32(), 'card': palettes[palette].card.toARGB32(), 'ink': palettes[palette].ink.toARGB32()};
    }
    BookCover.imageOverride = (url) {
      final f = File('/tmp/covers/${md5Key(url)}.img');
      return f.existsSync() ? FileImage(f) : null;
    };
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
    await t.tap(find.byIcon(Icons.view_agenda_outlined));
    await settle(t);
    await shot(t, '02_bookshelf_list');
  }, skip: !enabled);

  for (var p = 0; p < palettes.length; p++) {
    testWidgets('配色 $p', (t) async {
      await prepare(t, palette: p);
      await t.pumpWidget(const MyApp());
      await settle(t);
      await shot(t, 'palette_$p');
    }, skip: !enabled);
  }

  testWidgets('搜尋紀錄與指定書源', (t) async {
    await prepare(t);
    await AppStore.instance.set('searchHistory', ['十日终焉', '诡秘之主', '道诡异仙', '我在精神病院学斩神', '宿命之环', '凡人修仙传']);
    await t.pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: const SearchPage()));
    await settle(t);
    await shot(t, '12_search_history');
    await t.tap(find.text('指定書源'));
    await settle(t);
    await shot(t, '13_pick_sources');
  }, skip: !enabled);

  testWidgets('發現（清單）', (t) async {
    await prepare(t);
    await AppStore.instance.set('exploreLayout', 'list');
    await t.pumpWidget(const MyApp());
    await t.tap(find.byIcon(Icons.explore_outlined));
    await settle(t);
    await settle(t);
    await t.tap(find.text('巔峰榜').first);
    await settle(t);
    await settle(t);
    await shot(t, '14_explore_list');
    await AppStore.instance.set('exploreLayout', 'grid');
  }, skip: !enabled);

  testWidgets('資料夾', (t) async {
    await prepare(t);
    await t.pumpWidget(const MyApp());
    await settle(t);
    await t.tap(find.text('追更中'));
    await settle(t);
    await shot(t, '15_folder');
  }, skip: !enabled);

  testWidgets('自訂配色', (t) async {
    await prepare(t);
    final custom = {'accent': 0xFF00A6A6, 'bg': 0xFFFDF6E3, 'card': 0xFFFFFFFF, 'ink': 0xFF3C3A36};
    await AppStore.instance.set('customPalette', custom);
    await t.pumpWidget(MaterialApp(key: UniqueKey(), debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: const PaletteEditorPage()));
    await settle(t);
    await shot(t, '16_palette_editor');
    await t.tap(find.text('主色'));
    await settle(t);
    await shot(t, '17_color_picker');
    await AppStore.instance.set('useCustomPalette', true);
    await t.pumpWidget(const MyApp());
    await settle(t);
    await shot(t, '18_custom_shelf');
    await t.tap(find.byIcon(Icons.person_outline));
    await settle(t);
    await shot(t, '19_settings_custom');
  }, skip: !enabled);

  testWidgets('書源編輯', (t) async {
    await prepare(t);
    final src = AppStore.instance.sources.first;
    await t.pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: SourceEditorPage(source: src)));
    await settle(t);
    await shot(t, '20_source_editor');
    await t.tap(find.text('目錄'));
    await settle(t);
    await shot(t, '21_source_editor_toc');
    await t.tap(find.byIcon(Icons.bug_report_outlined));
    await settle(t);
    await t.enterText(find.byType(TextField).last, '十日终焉');
    await t.tap(find.text('開始'));
    for (var i = 0; i < 6; i++) {
      await settle(t);
    }
    await shot(t, '22_source_debug');
  }, skip: !enabled);

  testWidgets('Aidoku 漫畫源', (t) async {
    await prepare(t);
    AidokuManager.rootOverride = Directory.systemTemp.createTempSync('aidoku_shot').path;
    final s = await t.runAsync(() => AidokuManager.instance.installBytes(File('test/fixtures/aidoku/zh.baozimanhua-v7.aix').readAsBytesSync()));
    await t.pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: const AidokuSourcesPage()));
    await settle(t);
    await shot(t, '25_aidoku_installed');
    await t.tap(find.text('可安裝'));
    for (var i = 0; i < 4; i++) {
      await settle(t);
    }
    await shot(t, '26_aidoku_available');
    await t.pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: AidokuBrowsePage(source: s!)));
    for (var i = 0; i < 6; i++) {
      await settle(t);
    }
    await shot(t, '27_aidoku_browse');
    final (books, _) = (await t.runAsync(() => AidokuManager.instance.search(s, '', 1)))!;
    await t.pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: BookDetailPage(book: books.first)));
    for (var i = 0; i < 8; i++) {
      await settle(t);
    }
    await shot(t, '28_aidoku_detail');
  }, skip: !enabled);

  testWidgets('Aidoku 首頁版面、登入、真人驗證', (t) async {
    // 本機截圖用：/tmp/zmh_rec.json 是錄下來的書源 API 回應（不進版本庫）
    final recFile = File('/tmp/zmh_rec.json');
    await prepare(t);
    final rec = (jsonDecode(recFile.readAsStringSync()) as Map).cast<String, String>();
    var blocked = false;
    final fallback = server();
    AnalyzeUrl.client = MockClient((req) async {
      if (blocked) {
        return http.Response('<title>Just a moment...</title><script src="/cdn-cgi/challenge-platform/x"></script>', 403,
            headers: {'cf-mitigated': 'challenge'});
      }
      final hit = rec[req.url.toString()];
      if (hit == null) {
        if (req.url.host == 'c.com') {
          return http.Response.bytes(utf8.encode('<html><body>${[for (final b in fixtureBooks().take(9)) '<li><a href="/b">${b.name}</a></li>'].join()}</body></html>'), 200,
              headers: {'content-type': 'text/html; charset=utf-8'});
        }
        return fallback.send(http.Request(req.method, req.url)..headers.addAll(req.headers)).then(http.Response.fromStream);
      }
      final parts = hit.split('|');
      return http.Response.bytes(base64Decode(parts[2]), int.parse(parts[0]), headers: {'content-type': parts[1]});
    });
    AidokuManager.rootOverride = Directory.systemTemp.createTempSync('aidoku_home_shot').path;
    final s = (await t.runAsync(() => AidokuManager.instance.installBytes(File('/tmp/aix/zh.zaimanhuanovel-v1.aix').readAsBytesSync())))!;
    await t.pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: AidokuBrowsePage(source: s)));
    for (var i = 0; i < 10; i++) {
      await settle(t);
    }
    await shot(t, '64_aidoku_home');
    await t.drag(find.byType(ListView).last, const Offset(0, -900));
    await settle(t);
    await shot(t, '65_aidoku_home_more');
    await t.drag(find.byType(ListView).last, const Offset(0, -1400));
    await settle(t);
    await shot(t, '66_aidoku_home_filters');
    await t.pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: AidokuSettingsPage(source: s)));
    for (var i = 0; i < 4; i++) {
      await settle(t);
    }
    await shot(t, '67_aidoku_login');
    await t.tap(find.text('登录'));
    await settle(t);
    await shot(t, '68_aidoku_login_dialog');
    await t.tap(find.text('取消'));
    await settle(t);
    blocked = true;
    await t.pumpWidget(MaterialApp(
        debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: AidokuBrowsePage(key: UniqueKey(), source: s)));
    for (var i = 0; i < 6; i++) {
      await settle(t);
    }
    await shot(t, '69_aidoku_verify');
    blocked = false;
    KvStore.instance.put('exploreSource', 'aidoku:${s.id}');
    AppStore.instance.sources.add(BookSource({
      'bookSourceUrl': 'https://c.com', 'bookSourceName': '起點排行', 'bookSourceGroup': '小說',
      'exploreUrl': '月票榜::https://c.com/r1\n暢銷榜::https://c.com/r2\n新書榜::https://c.com/r3\n完本榜::https://c.com/r4',
    }));
    await t.pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: ExplorePage(key: UniqueKey())));
    for (var i = 0; i < 10; i++) {
      await settle(t);
    }
    await shot(t, '70_explore_aidoku');
    await t.tap(find.text('一般書源'));
    for (var i = 0; i < 6; i++) {
      await settle(t);
    }
    await shot(t, '71_explore_legado');
  }, skip: !enabled || !File('/tmp/zmh_rec.json').existsSync() || !File('/tmp/aix/zh.zaimanhuanovel-v1.aix').existsSync());

  testWidgets('朗讀聲音', (t) async {
    await prepare(t);
    final mgr = OfflineVoiceManager.instance;
    mgr.load();
    mgr.voices
      ..clear()
      ..add(OfflineVoice(id: 'vits-icefall-zh-aishell3', name: 'AISHELL-3 中文', kind: 'vits', dir: '', files: const {}, numSpeakers: 174, sampleRate: 8000))
      ..add(OfflineVoice(id: 'my-voice', name: '我匯入的 MeloTTS', kind: 'vits', dir: '', files: const {}, numSpeakers: 1, sampleRate: 44100));
    await AppStore.instance.set('ttsVoice', 'vits-icefall-zh-aishell3');
    await AppStore.instance.set('ttsSpeaker', 12);
    await t.pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: const TtsVoicesPage()));
    await settle(t);
    await shot(t, '29_tts_voices');
    await AppStore.instance.set('azureKey', 'demo');
    await AppStore.instance.set('azureRegion', 'eastasia');
    await AppStore.instance.set('ttsVoice', 'azure:zh-TW-HsiaoChenNeural');
    await t.pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: const TtsVoicesPage()));
    await settle(t);
    await t.scrollUntilVisible(find.text('選擇微軟聲音'), 200, scrollable: find.byType(Scrollable).first);
    await settle(t);
    await shot(t, '33_azure_voices');
    await t.tap(find.text('選擇微軟聲音'));
    for (var i = 0; i < 6; i++) {
      await settle(t);
    }
    await shot(t, '34_azure_picker');
    await AppStore.instance.set('azureKey', '');
    await AppStore.instance.set('ttsVoice', '');
    mgr.voices.clear();
  }, skip: !enabled);

  testWidgets('書架（夜間）', (t) async {
    await prepare(t, dark: true);
    await t.pumpWidget(const MyApp());
    await settle(t);
    await shot(t, '01b_bookshelf_dark');
  }, skip: !enabled);

  testWidgets('發現', (t) async {
    await prepare(t);
    await t.pumpWidget(const MyApp());
    await t.tap(find.byIcon(Icons.explore_outlined));
    await settle(t);
    await settle(t);
    await shot(t, '03_explore');
    await t.drag(find.byType(CustomScrollView).last, const Offset(0, -1500));
    await settle(t);
    await shot(t, '03b_explore_scrolled');
  }, skip: !enabled);

  testWidgets('書源、我的', (t) async {
    await prepare(t);
    await t.pumpWidget(const MyApp());
    await t.tap(find.byIcon(Icons.hub_outlined));
    await settle(t);
    await shot(t, '04_sources');
    await t.tap(find.byIcon(Icons.person_outline));
    await settle(t);
    await shot(t, '05_settings');
  }, skip: !enabled);

  testWidgets('搜尋', (t) async {
    await prepare(t);
    await t.pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: const SearchPage(initial: '十日终焉')));
    await settle(t);
    await settle(t);
    await shot(t, '06_search');
  }, skip: !enabled);

  testWidgets('詳情', (t) async {
    await prepare(t);
    final b = AppStore.instance.shelf[0];
    await t.pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: BookDetailPage(book: b)));
    await settle(t);
    await shot(t, '07_detail');
  }, skip: !enabled);

  testWidgets('閱讀', (t) async {
    await prepare(t);
    final b = AppStore.instance.shelf[0]..durChapterPos = 0;
    final toc = fixtureToc();
    final chapters = [for (var i = 0; i < toc.length; i++) BookChapter(toc[i], 'https://a.com/c/$i', i)];
    await t.pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: ReaderPage(book: b, chapters: chapters, index: 6)));
    await settle(t);
    await shot(t, '08_reader');
    await t.tapAt(const Offset(196, 420));
    await settle(t);
    await shot(t, '09_reader_menu');
    await t.tap(find.text('設定'));
    await settle(t);
    await shot(t, '47_reader_panel');
    // 自訂字體：匯入一個宋體，在「字體與間距」選用
    await t.runAsync(() async {
      final bytes = await File('/usr/share/fonts/opentype/noto/NotoSerifCJK-Regular.ttc').readAsBytes();
      await CustomFonts.instance.add('思源宋體.ttc', bytes);
    });
    await AppStore.instance.set('readerFont', CustomFonts.instance.fonts.last.family);
    await t.tap(find.text('字體與間距'));
    await settle(t);
    await shot(t, '56_reader_fonts');
    await t.tapAt(const Offset(196, 120));
    await settle(t);
    await AppStore.instance.set('readerFont', '');
    await AppStore.instance.set('customFonts', []);
    await t.tap(find.text('設定'));
    await settle(t);
    await t.tapAt(const Offset(196, 200));
    await settle(t);
    // 長按選字 → 選單有「淨化」
    await t.longPressAt(const Offset(150, 330));
    await settle(t);
    await shot(t, '50_select_menu');
    await t.tap(find.text('淨化'));
    await settle(t);
    await shot(t, '51_purify_rule');
    await t.pageBack();
    await settle(t);
    await AppStore.instance.set('readerCustomBg', 0xFFFDF6E3);
    await AppStore.instance.set('readerCustomFg', 0xFF00563F);
    final ctx = t.element(find.byType(ReaderPage));
    editReaderColors(ctx);
    await settle(t);
    await shot(t, '23_reader_custom');
  }, skip: !enabled);

  testWidgets('朗讀高亮', (t) async {
    await prepare(t);
    // 系統語音的原生通道：假裝成功
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('flutter_tts'), (call) async => 1);
    await AppStore.instance.set('ttsVoice', '');
    final b = AppStore.instance.shelf[0]..durChapterPos = 0;
    final toc = fixtureToc();
    final chapters = [for (var i = 0; i < toc.length; i++) BookChapter(toc[i], 'https://a.com/c/$i', i)];
    await t.pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: ReaderPage(book: b, chapters: chapters, index: 6)));
    await settle(t);
    await t.tapAt(const Offset(196, 420));
    await settle(t);
    await t.tap(find.text('朗讀'));
    await settle(t);
    await shot(t, '30_tts_highlight');
    // 模擬唸完一句，高亮移到下一句
    final state = t.state(find.byType(ReaderPage)) as dynamic;
    state.debugTtsNext();
    await settle(t);
    await shot(t, '31_tts_highlight_next');
    // 使用者自己翻走 → 「回到朗讀處／從本頁讀」
    final st = t.state(find.byType(ReaderPage)) as dynamic;
    st.debugTurn(1);
    await settle(t);
    await shot(t, '40_tts_detached');
    // 朗讀頁
    await t.tap(find.descendant(of: find.byType(MiniPlayer), matching: find.byType(BookCover)));
    for (var i = 0; i < 6; i++) {
      await settle(t);
    }
    await shot(t, '41_listen_page');
    await t.tap(find.text('定時'));
    await settle(t);
    await shot(t, '42_listen_sleep');
    await t.tap(find.text('30 分鐘'));
    await settle(t);
    // 離開閱讀頁後，書架上還有迷你播放器
    await t.pumpWidget(MaterialApp(key: UniqueKey(), debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: const HomePage()));
    await settle(t);
    await shot(t, '43_home_miniplayer');
    await ReadAloud.instance.stop();
    await t.pump(const Duration(seconds: 1));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('flutter_tts'), null);
  }, skip: !enabled);

  testWidgets('iPad 橫放兩頁並排、導覽列文字、自訂導覽列與卡片顏色', (t) async {
    await prepare(t);
    t.view.physicalSize = const Size(2360, 1640);
    t.view.devicePixelRatio = 2;
    final b = AppStore.instance.shelf[0]..durChapterPos = 0;
    final toc = fixtureToc();
    final chapters = [for (var i = 0; i < toc.length; i++) BookChapter(toc[i], 'https://a.com/c/$i', i)];
    await t.pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: ReaderPage(book: b, chapters: chapters, index: 6)));
    await settle(t);
    await shot(t, '44_ipad_reader');
    // 雙頁仿真翻頁：右半頁繞書脊翻過去
    await AppStore.instance.set('pageMode', 'curl');
    await t.pumpWidget(MaterialApp(key: UniqueKey(), debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: ReaderPage(book: b, chapters: chapters, index: 6)));
    await settle(t);
    final g = await t.startGesture(const Offset(1100, 420));
    await g.moveBy(const Offset(-30, 0));
    await t.pump();
    await g.moveBy(const Offset(-330, 0));
    await t.pump();
    await shot(t, '48_ipad_flip');
    await g.moveBy(const Offset(-420, 0));
    await t.pump();
    await shot(t, '49_ipad_flip2');
    await g.up();
    await settle(t);
    await AppStore.instance.set('pageMode', 'slide');
    await AppStore.instance.set('customPalette', {
      'accent': 0xFF2E7D5B, 'bg': 0xFFF4F6F2, 'card': 0xFFFFFFFF, 'ink': 0xFF18221C, 'nav': 0xFF2E7D5B, 'hero': 0xFFDDE9E0,
    });
    await AppStore.instance.set('useCustomPalette', true);
    await AppStore.instance.set('navLabels', 'all');
    AppTheme.useCustom = true;
    AppTheme.custom = paletteFromMap(AppStore.instance.get<Map?>('customPalette'));
    t.view.physicalSize = const Size(1179, 2556);
    t.view.devicePixelRatio = 3;
    await t.pumpWidget(MaterialApp(key: UniqueKey(), debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: const HomePage()));
    await settle(t);
    await shot(t, '45_custom_nav_hero');
    await t.pumpWidget(MaterialApp(key: UniqueKey(), debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: const PaletteEditorPage()));
    await settle(t);
    await shot(t, '46_palette_editor');
    AppTheme.useCustom = false;
    await AppStore.instance.set('useCustomPalette', false);
    await AppStore.instance.set('navLabels', 'selected');
    // 書架管理、淨化規則、關掉部分導覽列分頁
    await t.pumpWidget(MaterialApp(key: UniqueKey(), debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: const HomePage()));
    await settle(t);
    await t.drag(find.byType(CustomScrollView).first, const Offset(0, -420));
    await settle(t);
    // 長按書本放開 → 進入多選
    await t.longPress(find.text('异兽迷城').last);
    await settle(t);
    expect(ShelfSelect.instance.active, isTrue);
    await t.tap(find.text('十日终焉之余念已安').last);
    await settle(t);
    await shot(t, '53_shelf_select');
    ShelfSelect.instance.end();
    await settle(t);
    await ReplaceRules.instance.import('[{"name":"去掉廣告","pattern":"最新章節請到.*?閱讀","isRegex":true,"group":"廣告"},{"name":"十日終焉－山羊頭","pattern":"山羊頭","replacement":"羊頭人","scope":"十日终焉"}]');
    await t.pumpWidget(MaterialApp(key: UniqueKey(), debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: const ReplaceRulesPage()));
    await settle(t);
    await shot(t, '52_replace_rules');
    await t.pumpWidget(MaterialApp(
        key: UniqueKey(), debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: const TapZonePage(bg: Color(0xFFA0805A), fg: Colors.white)));
    await settle(t);
    await shot(t, '55_tap_zones');
    final rs = ReadingStats.instance;
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final (i, b) in AppStore.instance.shelf.take(5).indexed) {
      rs.names[b.bookUrl] = (b.name, b.author, b.coverUrl, b.origin);
      rs.lastRead[b.bookUrl] = now - i * 20 * 3600 * 1000;
      rs.days.putIfAbsent(ReadingStats.dayKey(DateTime.now()), DayStat.new).books[b.bookUrl] = 600 + i * 900;
    }
    rs.names['https://x.com/b/9'] = ('詭秘之主', '愛潛水的烏賊', '', 'https://x.com');
    rs.lastRead['https://x.com/b/9'] = now - 9 * 86400 * 1000;
    await t.pumpWidget(MaterialApp(key: UniqueKey(), debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: const HistoryPage()));
    await settle(t);
    await shot(t, '57_history');
    // 簡繁轉換（台灣繁體）＋書籤
    await t.runAsync(() => ChineseConvert.instance.ensure('s2tw'));
    await AppStore.instance.set('chineseConvert', 's2tw');
    await t.runAsync(() => Bookmarks.instance.load());
    await Bookmarks.instance.add(b.bookUrl, b.name, 6, '第7章', 0, '一个老旧的钨丝灯被黑色的电线悬在屋子中央，闪烁着昏暗的光芒。');
    await Bookmarks.instance.add(b.bookUrl, b.name, 6, '第7章', 120, '房间的正中央放着一张大圆桌，看起来已经斑驳不堪。');
    await t.pumpWidget(MaterialApp(key: UniqueKey(), debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: ReaderPage(book: b, chapters: chapters, index: 6)));
    await settle(t);
    await t.runAsync(() => Future.delayed(const Duration(milliseconds: 300)));
    await settle(t);
    await shot(t, '58_reader_s2tw');
    await t.tapAt(const Offset(196, 420));
    await settle(t);
    await t.tap(find.text('目錄'));
    await settle(t);
    await t.tap(find.textContaining('書籤（'));
    await settle(t);
    await shot(t, '59_bookmarks');
    await AppStore.instance.set('chineseConvert', '');
    await Bookmarks.instance.removeBook(b.bookUrl);
    // 閱讀瀏覽器首頁
    final wd = WebBlocks.instance;
    await t.runAsync(() => wd.load());
    wd.shortcuts = [const WebLink('起點中文網', 'https://www.qidian.com'), const WebLink('晉江文學城', 'https://www.jjwxc.net'), const WebLink('維基文庫', 'https://zh.wikisource.org')];
    wd.bookmarks = [const WebLink('紅樓夢 - 維基文庫', 'https://zh.wikisource.org/wiki/紅樓夢')];
    wd.history = [const WebLink('第一回 甄士隱夢幻識通靈', 'https://zh.wikisource.org/wiki/紅樓夢/第001回')];
    await t.pumpWidget(MaterialApp(key: UniqueKey(), debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: const HomePage()));
    await settle(t);
    await t.tap(find.byIcon(Icons.travel_explore_outlined));
    await settle(t);
    await shot(t, '60_browser_home');
    await t.tap(find.byIcon(Icons.history));
    await settle(t);
    await shot(t, '60b_browser_history');
    await t.pageBack();
    await settle(t);
    // 本機書的插圖：自己一頁
    final lr = '/tmp/lr_test';
    BookCache.localRootPath = lr;
    final ib = Book(name: '插圖書', bookUrl: 'local://illus/x.epub', origin: 'local', originName: '本機 EPUB');
    final ich = [BookChapter('第一章 插圖', 'local://illus/x.epub#0', 0)];
    final cover = Directory('/tmp/covers').listSync().whereType<File>().firstWhere((f) => f.lengthSync() > 20000);
    await t.runAsync(() async {
      await Directory('$lr/${md5Key(ib.bookUrl)}/img').create(recursive: true);
      await cover.copy('$lr/${md5Key(ib.bookUrl)}/img/0001.jpg');
      await BookCache.putContent(ib, ich[0], '插圖前面的一段文字。\n${imgLine('0001.jpg')}\n插圖後面的一段文字。');
    });
    await t.pumpWidget(MaterialApp(key: UniqueKey(), debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: ReaderPage(book: ib, chapters: ich, index: 0)));
    await settle(t);
    final rs2 = t.state(find.byType(ReaderPage)) as dynamic;
    rs2.debugTurn(1);
    await settle(t);
    await t.runAsync(() => Future.delayed(const Duration(milliseconds: 300)));
    await settle(t);
    await shot(t, '61_reader_illustration');
    wd.shortcuts = [];
    wd.bookmarks = [];
    wd.history = [];
    await AppStore.instance.set('hiddenTabs', [1, 2]);
    await t.pumpWidget(MaterialApp(key: UniqueKey(), debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: const HomePage()));
    await settle(t);
    await t.tap(find.byIcon(Icons.person_outline));
    await settle(t);
    await t.scrollUntilVisible(find.text('調整導覽列'), 300, scrollable: find.byType(Scrollable).last);
    await settle(t);
    await shot(t, '54_tabs_hidden');
    await t.tap(find.text('調整導覽列'));
    await settle(t);
    await shot(t, '62_nav_tabs');
    await t.pageBack();
    await settle(t);
    final askBook = Book(name: '十日終焉', bookUrl: 'https://x.test/ask', origin: 'https://x.test');
    askAddToShelf(t.element(find.byType(Scaffold).first), askBook);
    await settle(t);
    await shot(t, '63_ask_shelf');
    await t.tap(find.text('不用'));
    await settle(t);
    await AppStore.instance.set('hiddenTabs', <int>[]);
    await ReplaceRules.instance.remove(List.of(ReplaceRules.instance.rules));
  }, skip: !enabled);

  for (final mode in ['slide', 'curl', 'scroll']) {
    testWidgets('朗讀時自動翻頁（$mode）', (t) async {
      await prepare(t);
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('flutter_tts'), (call) async => 1);
      await AppStore.instance.set('ttsVoice', '');
      await AppStore.instance.set('pageMode', mode);
      final b = AppStore.instance.shelf[0]..durChapterPos = 0;
      final chapters = [for (var i = 0; i < 3; i++) BookChapter('第${i + 1}章', 'https://a.com/c/$i', i)];
      await t.pumpWidget(MaterialApp(theme: AppTheme.light(), home: ReaderPage(book: b, chapters: chapters, index: 0)));
      await settle(t);
      await t.tapAt(const Offset(196, 420));
      await settle(t);
      await t.tap(find.text('朗讀'));
      await settle(t);
      final state = t.state(find.byType(ReaderPage)) as dynamic;
      expect(state.debugPageIndex, 0);
      for (var i = 0; i < 40; i++) {
        state.debugTtsNext();
        await settle(t);
      }
      expect(state.debugSpeaking, isTrue);
      if (mode == 'scroll') {
        expect(state.debugScrollOffset, greaterThan(100));
      } else {
        expect(state.debugPageIndex, greaterThan(0));
      }
      await ReadAloud.instance.stop();
      await t.pump(const Duration(seconds: 1));
      await AppStore.instance.set('pageMode', 'slide');
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('flutter_tts'), null);
    });
  }

  testWidgets('閱讀統計頁', (t) async {
    await prepare(t);
    final s = ReadingStats.instance..days.clear();
    String ago(int d) => ReadingStats.dayKey(DateTime.now().subtract(Duration(days: d)));
    final shelf = AppStore.instance.shelf;
    for (var d = 0; d < 120; d++) {
      if (d % 7 == 5 || (d > 12 && d % 3 == 0)) continue;
      final b = shelf[d % shelf.length];
      s.names[b.bookUrl] = (b.name, b.author, b.coverUrl, b.origin);
      s.days[ago(d)] = DayStat(seconds: (d * 397) % 5400 + 300, chapters: d % 4 + 1, pages: d * 3 % 40 + 5, books: {b.bookUrl: (d * 397) % 5400 + 300});
    }
    await t.pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: const StatsPage()));
    await settle(t);
    for (final b in shelf.take(5)) {
      s.lastRead[b.bookUrl] = DateTime.now().subtract(Duration(hours: shelf.indexOf(b) * 20)).millisecondsSinceEpoch;
    }
    await shot(t, '37_stats');
    await t.drag(find.byType(ListView).first, const Offset(0, -1400));
    await settle(t);
    await shot(t, '37b_stats_history');
    s.days.clear();
    s.names.clear();
    s.lastRead.clear();
  }, skip: !enabled);

  testWidgets('訂閱頁與一鍵導入預覽', (t) async {
    await prepare(t);
    AppStore.instance.rssSources
      ..clear()
      ..addAll([
        for (final n in ['少數派', '知乎日報', 'IT之家', '36氪', '豆瓣電影', 'B站排行', '微博熱搜', '國家地理'])
          RssSource({'sourceUrl': 'https://r.com/$n', 'sourceName': n}),
      ]);
    await t.pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: const RssPage()));
    await settle(t);
    await shot(t, '38_rss');
    await t.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      home: Builder(builder: (c) => Scaffold(body: Center(child: TextButton(onPressed: () => showImportPreview(c, [
        BookSource({'bookSourceUrl': 'https://a.com', 'bookSourceName': '筆趣閣', 'bookSourceGroup': '小說'}),
        BookSource({'bookSourceUrl': 'https://new.com', 'bookSourceName': '水山听书（优+）', 'bookSourceGroup': '☘️广播剧'}),
      ], const []), child: const Text('go'))))),
    ));
    await t.tap(find.text('go'));
    await settle(t);
    await shot(t, '39_import_preview');
    AppStore.instance.rssSources.clear();
  }, skip: !enabled);

  testWidgets('影片播放頁', (t) async {
    await prepare(t);
    VideoPlayerPlatform.instance = FakeVideoPlatform();
    AppStore.instance.sources.add(BookSource({
      'bookSourceUrl': 'https://m.v.com', 'bookSourceName': 'Y5影院', 'bookSourceType': 4,
      'ruleContent': {'content': "<js>'https://cdn.v.com/1/index.m3u8'</js>"},
    }));
    final book = Book(name: '武动乾坤 第七季', bookUrl: 'https://m.v.com/detail/1', origin: 'https://m.v.com', originName: 'Y5影院', type: 4);
    final chapters = [for (var i = 1; i <= 26; i++) BookChapter('第$i集', 'https://a.com/c/$i', i - 1)];
    await t.pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: VideoPage(book: book, chapters: chapters, index: 2)));
    for (var i = 0; i < 8; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await t.pump(const Duration(milliseconds: 50));
    }
    await shot(t, '36_video');
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 4));
  }, skip: !enabled);

  testWidgets('仿真翻頁：右→左（鏡像）', (t) async {
    await prepare(t);
    Widget pageW(int i) => ColoredBox(
          color: [const Color(0xFFF4E9D8), const Color(0xFFDCE8F4), const Color(0xFFE6F2DC)][i % 3],
          child: Center(child: Text('第 ${i + 1} 頁 ABC→', style: const TextStyle(fontSize: 40, color: Colors.black))),
        );
    Widget mirror(Widget w) => Transform.flip(flipX: true, child: w);
    await t.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      home: Scaffold(
        body: mirror(CurlPager(initialPage: 0, itemCount: 3, onPageChanged: (_) {}, itemBuilder: (_, i) => mirror(pageW(i)))),
      ),
    ));
    await settle(t);
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await t.pump();
    // 從左邊往右拖：右→左模式的「下一頁」
    final g = await t.startGesture(const Offset(20, 600));
    for (var i = 0; i < 12; i++) {
      await g.moveBy(const Offset(18, -6));
      await t.pump(const Duration(milliseconds: 16));
    }
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await t.pump();
    await shot(t, '32_curl_rtl');
    await g.up();
    await settle(t);
  }, skip: !enabled);

  testWidgets('書源多選', (t) async {
    await prepare(t);
    await t.pumpWidget(const MyApp());
    await t.tap(find.byIcon(Icons.hub_outlined));
    await settle(t);
    await t.tap(find.byTooltip('多選整理'));
    await settle(t);
    await t.tap(find.byType(Checkbox).at(1));
    await t.tap(find.byType(Checkbox).at(2));
    await settle(t);
    await shot(t, '24_sources_multi');
  }, skip: !enabled);

  testWidgets('仿真翻頁', (t) async {
    await prepare(t);
    await AppStore.instance.set('pageMode', 'curl');
    final b = AppStore.instance.shelf[0]..durChapterPos = 0;
    final toc = fixtureToc();
    final chapters = [for (var i = 0; i < toc.length; i++) BookChapter(toc[i], 'https://a.com/c/$i', i)];
    await t.pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: ReaderPage(book: b, chapters: chapters, index: 6)));
    await settle(t);
    final g = await t.startGesture(const Offset(370, 600));
    for (var i = 0; i < 12; i++) {
      await g.moveBy(const Offset(-18, -6));
      await t.pump(const Duration(milliseconds: 16));
    }
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await t.pump();
    await shot(t, '11_curl');
    await g.up();
    await settle(t);
    await AppStore.instance.set('pageMode', 'slide');
  }, skip: !enabled);

  testWidgets('登入', (t) async {
    await prepare(t);
    final s = AppStore.instance.sources.first;
    await t.pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: AppTheme.light(), home: FormLoginPage(source: s)));
    await settle(t);
    await shot(t, '10_login');
  }, skip: !enabled || realPath == null);
}
