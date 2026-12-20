import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:legado_flutter/aidoku/selector.dart';
import 'package:legado_flutter/engine/analyze_rule.dart';
import 'package:legado_flutter/engine/cookie_store.dart';
import 'package:legado_flutter/engine/kv_store.dart';
import 'package:legado_flutter/main.dart';
import 'package:legado_flutter/models/book.dart';
import 'package:legado_flutter/models/book_source.dart';
import 'package:legado_flutter/pages/browser_page.dart' show safeWebUri;
import 'package:legado_flutter/pages/change_source_sheet.dart' show ChangeSourceTile, changeSourceMatchScore;
import 'package:legado_flutter/pages/disclaimer_page.dart';
import 'package:legado_flutter/pages/manga_page.dart' show isMangaModeLocked, resolveMangaMode;
import 'package:legado_flutter/pages/reader/paginator.dart';
import 'package:legado_flutter/services/backup.dart';
import 'package:legado_flutter/services/chinese_convert.dart';
import 'package:legado_flutter/services/manga_translator.dart';
import 'package:legado_flutter/services/para_comments.dart';
import 'package:legado_flutter/services/txt_toc_rules.dart';
import 'package:legado_flutter/store.dart';
import 'package:legado_flutter/tts/read_aloud.dart';
import 'package:legado_flutter/ui/theme.dart';
import 'package:legado_flutter/ui/widgets.dart' show BookCover;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('段評／神評論／本章說解析與渲染', () {
    test('光遇源 iOS paraForiOS 格式：段評氣泡、神評論、本章說完整保留', () {
      final reviewSvg = base64Encode(utf8.encode(
        '<svg xmlns="http://www.w3.org/2000/svg"><text>本章說 128 條評論</text></svg>',
      ));
      final html = '''
<div rs-native>第一段正文內容。<comment count="42" onPress="java.showReadingBrowser('https://qingtian618.com/cmt?book_id=1&amp;source=书旗&amp;idx=0','番茄段评')"></div>
<div rs-native><div rs-native><img onPress="java.showReadingBrowser('https://qingtian618.com/god?id=99','段评')" src="https://qingtian618.com/god.png"></div></div>
<div rs-native>第二段沒有段評。</div>
<div rs-native><img onPress="java.showReadingBrowser('https://qingtian618.com/get_review?book_id=1&amp;source=书旗','番茄本章说')" src="data:image/svg+xml;base64,$reviewSvg"></div>
''';

      final formatted = HtmlFormatter.format(html);
      final lines = formatted.split('\n');
      expect(lines.length, 4);

      // 第 1 行：段落＋行內段評
      final (clean1, cmt1) = ParaComments.extractInline(lines[0]);
      expect(clean1, '　　第一段正文內容。');
      expect(cmt1, isNotNull);
      expect(cmt1!.count, '42');
      expect(cmt1.url, 'https://qingtian618.com/cmt?book_id=1&source=书旗&idx=0');
      expect(cmt1.title, '番茄段评');

      // 第 2 行：神評論卡片
      final godCard = ParaComments.parseCardLine(lines[1]);
      expect(godCard, isNotNull);
      expect(godCard!.url, 'https://qingtian618.com/god?id=99');
      expect(godCard.title, '段评');
      expect(godCard.imageUrl, 'https://qingtian618.com/god.png');

      // 第 3 行：普通段落
      final (clean3, cmt3) = ParaComments.extractInline(lines[2]);
      expect(clean3, '　　第二段沒有段評。');
      expect(cmt3, isNull);

      // 第 4 行：本章說卡片（含從 SVG 解出的副標文字）
      final reviewCard = ParaComments.parseCardLine(lines[3]);
      expect(reviewCard, isNotNull);
      expect(reviewCard!.url, 'https://qingtian618.com/get_review?book_id=1&source=书旗');
      expect(reviewCard.title, '番茄本章说');
      expect(reviewCard.subtitle, '本章說 128 條評論');

      // 書籤摘要會乾淨移除標記
      expect(ParaComments.strip(lines[0]), '　　第一段正文內容。');
      expect(ParaComments.strip(lines[3]), isEmpty);

      // 朗讀斷句：不會唸出標記與評論卡片，且字元偏移與正文完全對齊
      final sentences = ReadAloud.split(formatted);
      expect(sentences.any((s) => s.$2.contains('CMT') || s.$2.contains('http')), isFalse);
      final firstSent = sentences.first;
      expect(formatted.substring(firstSent.$1, firstSent.$1 + firstSent.$2.length), firstSent.$2);
      expect(firstSent.$2, contains('第一段正文內容'));
    });

    test('安卓／改版閱讀 showCmt 與原始 comment ident 格式也能解析', () {
      final html = '''
<p>這是一段測試文字。<comment ident="https://example.com/c/1" count="1050" /></p>
<p><img src="data:image/svg+xml;base64,PHN2Zz48dGV4dD4xMjwvdGV4dD48L3N2Zz4=,{'type':'qtbzs',"js":"showCmt('https://example.com/review/2','番茄','本章说')",'style':'FULL'}"></p>
''';
      final formatted = HtmlFormatter.format(html);
      final lines = formatted.split('\n');
      final (clean, cmt) = ParaComments.extractInline(lines[0]);
      expect(clean, '　　這是一段測試文字。');
      expect(cmt, isNotNull);
      expect(cmt!.displayCount, '999+');
      expect(cmt.url, 'https://example.com/c/1');

      final card = ParaComments.parseCardLine(lines[1]);
      expect(card, isNotNull);
      expect(card!.url, 'https://example.com/review/2');
      expect(card.title, '番茄本章说');
    });

    testWidgets('分頁與 PageView2：氣泡與評論卡片可點擊並觸發回呼', (tester) async {
      final html = '''
<div rs-native>正文內容測試。<comment count="18" onPress="java.showReadingBrowser('https://example.com/para/1','番茄段評')"></div>
<div rs-native><img onPress="java.showReadingBrowser('https://example.com/review/1','番茄本章說')" src="data:image/svg+xml;base64,"></div>
''';
      final content = HtmlFormatter.format(html);
      const style = ReaderStyle(fontSize: 18, lineHeight: 1.8, paraSpacing: 0.6, color: Colors.black87);
      final pages = paginate('第一章', content, const Size(320, 520), style);
      expect(pages, isNotEmpty);

      final tapped = <(String, String)>[];
      var pointerDownCount = 0;

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 320,
            height: 520,
            child: PageView2(
              page: pages.first,
              style: style,
              onCommentPointerDown: () => pointerDownCount++,
              onCommentTap: (u, t) => tapped.add((u, t)),
            ),
          ),
        ),
      ));

      expect(find.text('18'), findsOneWidget);
      expect(find.text('番茄本章說'), findsOneWidget);

      await tester.tap(find.text('18'));
      await tester.pump();
      expect(tapped.last, ('https://example.com/para/1', '番茄段評'));
      expect(pointerDownCount, 1);

      await tester.tap(find.text('番茄本章說'));
      await tester.pump();
      expect(tapped.last, ('https://example.com/review/1', '番茄本章說'));
      expect(pointerDownCount, 2);
      expect(tester.takeException(), isNull);
    });

    test('URL 中的 &para_index / &para 不會被 HTML5 實體誤轉成 ¶，且舊快取可自動修復', () {
      const html =
          '''<div rs-native>測試段落。<comment count="5" onPress="java.showReadingBrowser('https://v1.qingtian618.com/get_comment?book_id=123&amp;para_index=5&amp;para=2&amp;source=番茄','番茄段评')"></div>''';
      final formatted = HtmlFormatter.format(html);
      final (_, cmt) = ParaComments.extractInline(formatted);
      expect(cmt, isNotNull);
      expect(
        cmt!.url,
        'https://v1.qingtian618.com/get_comment?book_id=123&para_index=5&para=2&source=番茄',
      );
      expect(cmt.url.contains('¶'), isFalse);

      // 模擬舊快取中被誤轉成 ¶ 的標記也能自動還原
      final corruptedMarker = ParaComments.encodeInline(
        const ParaComment(
          count: '5',
          url: 'https://v1.qingtian618.com/get_comment?book_id=123¶_index=5&source=番茄',
          title: '番茄段評',
        ),
      );
      final (_, healed) = ParaComments.extractInline('　　段落$corruptedMarker');
      expect(healed!.url, 'https://v1.qingtian618.com/get_comment?book_id=123&para_index=5&source=番茄');
    });

    test('safeWebUri：對未編碼中文查詢參數進行 percent-encoding 且不重複編碼', () {
      final u1 = safeWebUri('https://v1.qingtian618.com/get_review?book_id=1&source=番茄');
      expect(u1.toString(), 'https://v1.qingtian618.com/get_review?book_id=1&source=%E7%95%AA%E8%8C%84');
      final u2 = safeWebUri('https://v1.qingtian618.com/get_review?book_id=1&source=%E7%95%AA%E8%8C%84');
      expect(u2.toString(), 'https://v1.qingtian618.com/get_review?book_id=1&source=%E7%95%AA%E8%8C%84');
    });

    test('漫畫翻譯預設提示詞使用新版在地化規範並正確套用目標語言', () {
      final p = defaultMangaTranslatePrompt('繁體中文（台灣常用口語）');
      expect(p, contains('你是專業的漫畫在地化譯者，負責將漫畫對白翻譯為「繁體中文（台灣常用口語）」'));
      expect(p, contains('口語自然，拒絕翻譯腔'));
      expect(p, contains('OCR 容錯'));
      expect(p, contains('{"lines":[{"id":0,"text":"譯文"}],"names":{"原文":"譯文"}}'));
    });
  });

  group('完整備份與還原（含登入資訊、Cookie、書源變數與憑證）', () {
    test('完整備份往返保留 Cookie、KvStore 登入與變數、WebDAV 密碼與 AI 金鑰', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AppStore.instance;
      await store.load();
      await CookieStore.instance.load();
      await KvStore.instance.load();
      await TxtTocRules.instance.load();

      // 準備測試資料
      store.sources
        ..clear()
        ..add(BookSource({'bookSourceUrl': 'https://qingtian618.com', 'bookSourceName': '光遇聚合'}));
      store.shelf
        ..clear()
        ..add(Book(
          name: '測試小說',
          author: '作者',
          bookUrl: 'https://qingtian618.com/b/1',
          origin: 'https://qingtian618.com',
          lastReadTime: 1000,
        ));
      await store.set('webdavUrl', 'https://dav.example.com/dav/');
      await store.set('webdavUser', 'alice');
      await store.set('webdavPass', 'super-secret-pass');
      await store.set('mangaLlmApiKey', 'sk-test-12345');
      await store.set(disclaimerSettingsKey, disclaimerVersion);

      CookieStore.instance.clear();
      CookieStore.instance.setCookie('https://qingtian618.com', 'qttoken=tok_abc; uid=42');
      CookieStore.instance.setCookie('https://fanqienovel.com', 'sessionid=fq_xyz');

      KvStore.instance.put('loginInfo_https://qingtian618.com', '{"user":"alice","pass":"pw"}');
      KvStore.instance.put('srcVar_https://qingtian618.com', '{"段评设置":{"段评开关":"true"}}');
      KvStore.instance.put('book:https://qingtian618.com/b/1', '{"custom":"4"}');
      KvStore.instance.put('aidoku.zh.demo.password', 'aidoku-secret');

      // 匯出完整備份
      final encoded = await Backup.encode();
      final decoded = jsonDecode(encoded) as Map<String, dynamic>;
      expect(decoded['version'], 3);
      expect((decoded['settings'] as Map)['webdavPass'], 'super-secret-pass');
      expect((decoded['settings'] as Map)['mangaLlmApiKey'], 'sk-test-12345');
      expect((decoded['cookies'] as Map)['qingtian618.com'], {'qttoken': 'tok_abc', 'uid': '42'});
      expect(((decoded['kv'] as Map)['data'] as Map)['loginInfo_https://qingtian618.com'], '{"user":"alice","pass":"pw"}');
      expect(((decoded['kv'] as Map)['data'] as Map)['aidoku.zh.demo.password'], 'aidoku-secret');

      // 清空所有本機狀態
      store.sources.clear();
      store.shelf.clear();
      store.settings.clear();
      CookieStore.instance.clear();
      KvStore.instance.put('loginInfo_https://qingtian618.com', null);
      KvStore.instance.put('srcVar_https://qingtian618.com', null);
      KvStore.instance.put('book:https://qingtian618.com/b/1', null);
      KvStore.instance.put('aidoku.zh.demo.password', null);

      // 還原備份
      final (srcCount, bookCount) = await Backup.restore(encoded);
      expect((srcCount, bookCount), (1, 1));
      expect(store.getS('webdavUrl'), 'https://dav.example.com/dav/');
      expect(store.getS('webdavUser'), 'alice');
      expect(store.getS('webdavPass'), 'super-secret-pass');
      expect(store.getS('mangaLlmApiKey'), 'sk-test-12345');
      expect(CookieStore.instance.getKey('https://qingtian618.com', 'qttoken'), 'tok_abc');
      expect(CookieStore.instance.getKey('https://fanqienovel.com', 'sessionid'), 'fq_xyz');
      expect(KvStore.instance.get('loginInfo_https://qingtian618.com'), '{"user":"alice","pass":"pw"}');
      expect(KvStore.instance.get('srcVar_https://qingtian618.com'), '{"段评设置":{"段评开关":"true"}}');
      expect(KvStore.instance.get('book:https://qingtian618.com/b/1'), '{"custom":"4"}');
      expect(KvStore.instance.get('aidoku.zh.demo.password'), 'aidoku-secret');

      // 相容舊版 v2 備份（不含 webdavPass）不會清空既有 WebDAV 密碼
      final legacyV2 = jsonEncode({
        'app': 'legado_flutter',
        'version': 2,
        'sources': [],
        'shelf': [],
        'settings': {'fontSize': 21.0},
      });
      await Backup.restore(legacyV2);
      expect(store.getS('webdavPass'), 'super-secret-pass');
      expect(store.getD('fontSize'), 21.0);
    });
  });

  group('首次啟動強制 30 秒免責協議', () {
    testWidgets('未同意時鎖定於免責協議 30 秒，倒數結束同意後進入主畫面', (tester) async {
      tester.view.physicalSize = const Size(1170, 2532);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);

      SharedPreferences.setMockInitialValues({});
      await AppStore.instance.load();
      AppStore.instance.settings.remove(disclaimerSettingsKey);

      await tester.pumpWidget(const MyApp());
      await tester.pump();

      // 顯示免責協議頁，尚未進入主畫面
      expect(find.byType(DisclaimerPage), findsOneWidget);
      expect(find.byType(HomePage), findsNothing);
      expect(find.text('協議版本：v1.0 · 更新日期：2026-12-19'), findsOneWidget);
      expect(find.text('閱讀前的重要說明'), findsOneWidget);
      expect(find.text('一、軟體性質與專案定位'), findsOneWidget);
      expect(find.text('八、傳播偏好與說明變更'), findsOneWidget);

      // 確認沒有漏掉的原始 markdown 星號
      expect(find.textContaining('***'), findsNothing);
      expect(find.textContaining('**'), findsNothing);

      // 初始按鈕停用（30 秒）
      expect(find.text('請閱讀協議（30 秒）'), findsOneWidget);
      final btn0 = tester.widget<FilledButton>(find.byType(FilledButton));
      expect(btn0.onPressed, isNull);

      // 過了 29 秒仍停用（剩 1 秒）
      await tester.pump(const Duration(seconds: 29));
      expect(find.text('請閱讀協議（1 秒）'), findsOneWidget);
      final btn29 = tester.widget<FilledButton>(find.byType(FilledButton));
      expect(btn29.onPressed, isNull);

      // 滿 30 秒後啟用「我已閱讀並同意」
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('我已閱讀並同意'), findsOneWidget);
      final btn30 = tester.widget<FilledButton>(find.byType(FilledButton));
      expect(btn30.onPressed, isNotNull);

      // 點擊同意後寫入設定並切換到 HomePage
      await tester.tap(find.text('我已閱讀並同意'));
      await tester.pumpAndSettle();
      expect(AppStore.instance.getS(disclaimerSettingsKey), disclaimerVersion);
      expect(find.byType(HomePage), findsOneWidget);
      expect(find.byType(DisclaimerPage), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('閱讀器日間／夜間配色與各自獨立自訂', () {
    test('日間自訂與夜間自訂各自獨立儲存且互不覆蓋', () {
      final settings = <String, dynamic>{
        'readerCustomBg': 0xFFF5F0E1,
        'readerCustomFg': 0xFF222222,
        'readerNightCustomBg': 0xFF0E141B,
        'readerNightCustomFg': 0xFFC8D4E0,
      };
      final day = readerThemeOf(customDayReaderTheme, settings);
      final night = readerThemeOf(customNightReaderTheme, settings);
      expect(day.$1, '日間自訂');
      expect(day.$2, const Color(0xFFF5F0E1));
      expect(day.$3, const Color(0xFF222222));
      expect(night.$1, '夜間自訂');
      expect(night.$2, const Color(0xFF0E141B));
      expect(night.$3, const Color(0xFFC8D4E0));
      expect(isNightReaderThemeId(customDayReaderTheme), isFalse);
      expect(isNightReaderThemeId(customNightReaderTheme), isTrue);
      expect(dayReaderThemeIds.every((id) => !isNightReaderThemeId(id)), isTrue);
      expect(nightReaderThemeIds.every(isNightReaderThemeId), isTrue);
    });
  });

  group('Aidoku 選擇器 [*] 與換源繁簡書名比對', () {
    test('jsoupSelect 支援 [*] 與拷貝漫畫使用的 script:not([*])', () {
      final doc = html_parser.parse('''
<html><head>
<script src="app.js"></script>
<script type="text/javascript">var typed = 1;</script>
<script>var target = "copy_manga_data";</script>
</head><body>
<div id="a"><p>plain</p><span class="x">attr</span></div>
</body></html>
''');
      final inlineScripts = jsoupSelect(doc, 'script:not([*])');
      expect(inlineScripts.length, 1);
      expect(inlineScripts.single.text, contains('copy_manga_data'));

      final withAnyAttr = jsoupSelect(doc.body!, '[*]');
      expect(withAnyAttr.map((e) => e.localName).toList(), ['div', 'span']);
    });

    test('changeSourceMatchScore 支援繁簡書名、標點與漫畫副標相容', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      await ChineseConvert.instance.ensureT2S();
      final target = Book(name: '入間同學入魔了', author: '西修', bookUrl: 'u1', origin: 'aidoku:zh.copymanga', type: 2);
      final simp = Book(name: '入间同学入魔了', author: '西修', bookUrl: 'u2', origin: 'aidoku:zh.other', type: 2);
      final punct = Book(name: '入間同學入魔了！', author: '', bookUrl: 'u3', origin: 'https://m.com', type: 2);
      final suffix = Book(name: '入间同学入魔了（全彩）', author: '西修', bookUrl: 'u4', origin: 'aidoku:zh.color', type: 2);
      final other = Book(name: '海賊王', author: '尾田', bookUrl: 'u5', origin: 'aidoku:zh.op', type: 2);

      expect(changeSourceMatchScore(target, simp), 2);
      expect(changeSourceMatchScore(target, punct), 2);
      expect(changeSourceMatchScore(target, suffix), 1);
      expect(changeSourceMatchScore(target, other), 0);
    });

    test('段首縮排兩格：自動清掉既有空白避免變四格、跨頁續段不重複縮排且 offset 對齊', () {
      final longPara = List.filled(25, '這是一段很長的正文測試內容，用來確認跨頁斷行時只有第一段開頭會縮排。').join();
      final content = '第一段沒有空格。\n　　第二段原本有兩格。\n$longPara';
      const offStyle = ReaderStyle(fontSize: 18, lineHeight: 1.8, paraSpacing: 0.6, color: Colors.black, paraIndent: false);
      const onStyle = ReaderStyle(fontSize: 18, lineHeight: 1.8, paraSpacing: 0.6, color: Colors.black, paraIndent: true);

      final pagesOff = paginate('第一章', content, const Size(260, 260), offStyle);
      expect(pagesOff.expand((p) => p.items).any((it) => it.indent), isFalse);

      final pagesOn = paginate('第一章', content, const Size(260, 260), onStyle);
      final allItems = pagesOn.expand((p) => p.items).toList();
      // 標題不縮排
      expect(allItems.first.isTitle, isTrue);
      expect(allItems.first.indent, isFalse);
      // 第一段縮排、offset = 0
      final p1 = allItems.firstWhere((it) => it.text.startsWith('第一段'));
      expect(p1.indent, isTrue);
      expect(p1.offset, 0);
      // 第二段原本有兩個全形空白，去除後不重複變四格，且 offset 仍對齊原文中的「第」字
      final p2 = allItems.firstWhere((it) => it.text.startsWith('第二段'));
      expect(p2.indent, isTrue);
      expect(content.substring(p2.offset, p2.offset + 3), '第二段');
      // 長段落跨頁：首片段有縮排，後續跨頁片段不重複縮排
      final longFrags = allItems.where((it) => it.text.contains('這是一段很長')).toList();
      expect(longFrags.length, greaterThan(1));
      expect(longFrags.first.indent, isTrue);
      expect(longFrags.skip(1).every((it) => !it.indent), isTrue);

      // 全域與單本覆蓋優先序
      final settings = <String, dynamic>{
        'globalParaIndent': true,
        'bookParaIndentMap': {'book_off': false},
      };
      expect(resolveBookParaIndent(settings, 'book_default'), isTrue);
      expect(resolveBookParaIndent(settings, 'book_off'), isFalse);
      settings['globalParaIndent'] = false;
      settings['bookParaIndentMap'] = {'book_on': true};
      expect(resolveBookParaIndent(settings, 'book_default'), isFalse);
      expect(resolveBookParaIndent(settings, 'book_on'), isTrue);
    });

    test('漫畫單本固定翻頁模式：固定書不受全域變更影響，未固定書跟隨全域', () {
      final settings = <String, dynamic>{
        'mangaMode': 'curl_rtl',
        'mangaBookModes': {'webtoon_1': 'scroll'},
      };
      expect(isMangaModeLocked(settings, 'webtoon_1'), isTrue);
      expect(isMangaModeLocked(settings, 'jp_manga_2'), isFalse);
      expect(resolveMangaMode(settings, 'webtoon_1'), 'scroll');
      expect(resolveMangaMode(settings, 'jp_manga_2'), 'curl_rtl');

      // 更改全域模式，已固定的韓漫仍維持上下捲動
      settings['mangaMode'] = 'ltr';
      expect(resolveMangaMode(settings, 'webtoon_1'), 'scroll');
      expect(resolveMangaMode(settings, 'jp_manga_2'), 'ltr');

      // 取消固定後改跟隨全域模式
      (settings['mangaBookModes'] as Map).remove('webtoon_1');
      expect(isMangaModeLocked(settings, 'webtoon_1'), isFalse);
      expect(resolveMangaMode(settings, 'webtoon_1'), 'ltr');
    });

    testWidgets('ChangeSourceTile 顯示書籍封面、書名與來源書源', (tester) async {
      var tapped = false;
      final aidokuBook = Book(
        name: '入間同學入魔了',
        author: '西修',
        bookUrl: 'https://copymanga.site/comic/iruma',
        origin: 'aidoku:zh.copymanga',
        originName: '拷貝漫畫',
        lastChapter: '第360話',
        type: 2,
      );
      final currentBook = Book(
        name: '入間同學入魔了',
        author: '西修',
        bookUrl: 'https://src.example/iruma',
        origin: 'https://src.example',
        originName: '範例漫畫源',
        type: 2,
      );

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Column(children: [
            ChangeSourceTile(book: aidokuBook, current: false, onTap: () => tapped = true),
            ChangeSourceTile(book: currentBook, current: true, onTap: () => tapped = false),
          ]),
        ),
      ));

      expect(find.byType(BookCover), findsNWidgets(2));
      expect(find.text('入間同學入魔了'), findsNWidgets(2));
      expect(find.text('拷貝漫畫'), findsOneWidget);
      expect(find.text('Aidoku'), findsOneWidget);
      expect(find.text('範例漫畫源'), findsOneWidget);
      expect(find.text('目前'), findsOneWidget);
      expect(find.textContaining('第360話'), findsOneWidget);

      await tester.tap(find.text('拷貝漫畫'));
      expect(tapped, isTrue);
    });
  });
}
