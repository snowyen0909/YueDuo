import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legado_flutter/pages/manga_translate_settings_page.dart';
import 'package:legado_flutter/services/app_locale.dart';
import 'package:legado_flutter/services/local_manga_models.dart';
import 'package:legado_flutter/services/manga_translator.dart';
import 'package:legado_flutter/services/pdf_manga.dart';
import 'package:legado_flutter/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('mergeOcrLines：日漫直排氣泡按右到左合併，相異氣泡保持獨立', () {
    final boxes = [
      // 右邊氣泡的三欄直排日文（故意打亂順序）
      const RawOcrBox(text: '世界', x: 0.72, y: 0.14, w: 0.04, h: 0.22),
      const RawOcrBox(text: 'これは', x: 0.80, y: 0.12, w: 0.04, h: 0.24),
      const RawOcrBox(text: '新しい', x: 0.76, y: 0.13, w: 0.04, h: 0.23),
      // 左邊另一個獨立氣泡
      const RawOcrBox(text: 'すごい', x: 0.18, y: 0.55, w: 0.04, h: 0.22),
    ];

    final merged = mergeOcrLines(boxes, sourceLang: 'ja');
    expect(merged.length, 2);
    expect(merged[0].text, 'これは新しい世界');
    expect(merged[0].vertical, isTrue);
    expect(merged[1].text, 'すごい');
    expect(merged[1].vertical, isTrue);
  });

  test('mergeOcrLines：英文橫排氣泡按上到下合併', () {
    final boxes = [
      const RawOcrBox(text: 'ARE YOU', x: 0.20, y: 0.20, w: 0.30, h: 0.04),
      const RawOcrBox(text: 'READY NOW?', x: 0.21, y: 0.25, w: 0.32, h: 0.04),
      const RawOcrBox(text: 'YES!', x: 0.65, y: 0.70, w: 0.15, h: 0.04),
    ];

    final merged = mergeOcrLines(boxes, sourceLang: 'en');
    expect(merged.length, 2);
    expect(merged[0].text, 'ARE YOU READY NOW?');
    expect(merged[0].vertical, isFalse);
    expect(merged[1].text, 'YES!');
    expect(merged[1].vertical, isFalse);
  });

  test('sampleBubbleColors：白底氣泡回傳亮白底＋深字，黑底氣泡回傳暗底＋亮字', () {
    final whiteImg = Uint8List(20 * 20 * 4);
    for (var i = 0; i < 20 * 20; i++) {
      whiteImg[i * 4] = 250;
      whiteImg[i * 4 + 1] = 250;
      whiteImg[i * 4 + 2] = 250;
      whiteImg[i * 4 + 3] = 255;
    }
    final (wBg, wFg) = sampleBubbleColors(whiteImg, 20, 20, 0.2, 0.2, 0.6, 0.6);
    expect(wBg, 0xFFFCFCFC);
    expect(wFg, 0xFF111111);

    final darkImg = Uint8List(20 * 20 * 4);
    for (var i = 0; i < 20 * 20; i++) {
      darkImg[i * 4] = 24;
      darkImg[i * 4 + 1] = 24;
      darkImg[i * 4 + 2] = 28;
      darkImg[i * 4 + 3] = 255;
    }
    final (dBg, dFg) = sampleBubbleColors(darkImg, 20, 20, 0.2, 0.2, 0.6, 0.6);
    expect((dBg >> 16) & 0xFF, lessThan(40));
    expect(dFg, 0xFFF7F7F7);
  });

  test('parseComicDetections：解析 YOLOv5 氣泡框並以 NMS 去除重疊框', () {
    // 模擬 3 筆偵測：前兩筆高度重疊（保留較高分），第三筆獨立
    final flat = <num>[
      200, 300, 100, 200, 0.90, 0.1, 0.95, // x: 150..250, y: 200..400, conf=0.855
      205, 302, 100, 200, 0.80, 0.1, 0.85, // 與上筆高度重疊，應被抑制
      700, 600, 120, 180, 0.85, 0.1, 0.90, // 獨立氣泡
      500, 500, 100, 100, 0.10, 0.1, 0.20, // 低分雜訊，應過濾
    ];
    final boxes = parseComicDetections(flat, const [1, 4, 7], 1000, 1000);
    expect(boxes.length, 2);
    expect(boxes[0].x, closeTo(0.15, 1e-6));
    expect(boxes[0].y, closeTo(0.20, 1e-6));
    expect(boxes[0].w, closeTo(0.10, 1e-6));
    expect(boxes[0].h, closeTo(0.20, 1e-6));
    expect(boxes[1].x, closeTo(0.64, 1e-6));
  });

  test('decodeMangaOcrTokens 與 cleanLocalLlmOutput 與提示詞建構', () {
    final vocab = ['[PAD]', '[UNK]', '[CLS]', '[SEP]', '[MASK]', 'こ', '##ん', 'に', 'ち', 'は', '...'];
    expect(decodeMangaOcrTokens([2, 5, 6, 7, 8, 9, 10, 3], vocab), 'こんにちは…');

    expect(cleanLocalLlmOutput('<think>思考中...</think>\n譯文：「別跑！」'), '別跑！');
    expect(cleanLocalLlmOutput('「沒事吧？」'), '沒事吧？');

    final sakuraMsgs = buildLocalTranslateMessages(
      family: 'sakura',
      text: 'フリーレン、行こう',
      targetLang: 'zh_Hant',
      glossary: const {'フリーレン': '芙莉蓮'},
    );
    expect(sakuraMsgs.length, 2);
    expect(sakuraMsgs[1].content, contains('フリーレン->芙莉蓮'));

    final qwenMsgs = buildLocalTranslateMessages(
      family: 'qwen3',
      text: 'おはよう',
      targetLang: 'zh_Hant',
    );
    expect(qwenMsgs[1].content, endsWith('/no_think'));
  });

  test('PdfPageImage 與 PdfModeStore：URL 解析與漫畫模式記憶', () async {
    SharedPreferences.setMockInitialValues({});
    await AppStore.instance.load();

    final u = PdfPageImage.buildUrl('/var/mobile/doc/book.pdf', 12);
    final parsed = PdfPageImage.parseUrl(u);
    expect(parsed, ('/var/mobile/doc/book.pdf', 12));
    expect(PdfPageImage.parseUrl('https://example.com/a.jpg'), isNull);

    expect(PdfModeStore.isMangaMode('local://pdf/1'), isFalse);
    await PdfModeStore.setMangaMode('local://pdf/1', true);
    expect(PdfModeStore.isMangaMode('local://pdf/1'), isTrue);
    await PdfModeStore.setMangaMode('local://pdf/1', false);
    expect(PdfModeStore.isMangaMode('local://pdf/1'), isFalse);
  });

  test('MangaTextTranslator.translateFree：使用 Google /translate_a/t POST 批次 1:1 對應翻譯', () async {
    final prev = MangaTextTranslator.client;
    var calls = 0;
    MangaTextTranslator.client = MockClient((req) async {
      calls++;
      expect(req.method, 'POST');
      expect(req.url.host, 'translate.googleapis.com');
      expect(req.url.path, '/translate_a/t');
      expect(req.url.queryParameters['client'], 'dict-chrome-ex');
      expect(req.url.queryParameters['tl'], 'zh-TW');
      expect(req.body, contains('q=${Uri.encodeQueryComponent('こんにちは')}'));
      expect(req.body, contains('q=${Uri.encodeQueryComponent('さようなら')}'));
      final body = jsonEncode([
        ['你好', 'ja'],
        ['再見', 'ja'],
      ]);
      return http.Response.bytes(utf8.encode(body), 200);
    });
    addTearDown(() => MangaTextTranslator.client = prev);

    final out = await MangaTextTranslator.translateFree(
      const ['こんにちは', 'さようなら'],
      sourceLang: 'ja',
      targetLang: 'zh_Hant',
    );
    expect(calls, 1);
    expect(out, ['你好', '再見']);
    expect(MangaTextTranslator.parseGoogleBatchResponse('["你好","ja"]', 1), ['你好']);
    expect(MangaTextTranslator.parseGoogleBatchResponse('["譯文1","譯文2"]', 2), ['譯文1', '譯文2']);
  });

  test('MangaTextTranslator.translateLlm：帶入名詞表並解析 Markdown JSON 陣列', () async {
    final prev = MangaTextTranslator.client;
    String? sentSystem;
    MangaTextTranslator.client = MockClient((req) async {
      expect(req.url.toString(), 'https://api.example.com/v1/chat/completions');
      expect(req.headers['Authorization'], 'Bearer sk-test');
      final payload = jsonDecode(req.body) as Map<String, dynamic>;
      sentSystem = (payload['messages'] as List)[0]['content'] as String;
      final body = jsonEncode({
        'choices': [
          {
            'message': {'content': '```json\n["芙莉蓮，出發吧！", "嗯。"]\n```'},
          },
        ],
      });
      return http.Response.bytes(utf8.encode(body), 200);
    });
    addTearDown(() => MangaTextTranslator.client = prev);

    final out = await MangaTextTranslator.translateLlm(
      const ['フリーレン、行こう！', 'うん。'],
      targetLang: 'zh_Hant',
      glossary: const {'フリーレン': '芙莉蓮'},
      baseUrl: 'https://api.example.com/v1/',
      apiKey: 'sk-test',
      model: 'deepseek-chat',
    );
    expect(sentSystem, contains('フリーレン => 芙莉蓮'));
    expect(out, ['芙莉蓮，出發吧！', '嗯。']);
  });

  test('MangaTextTranslator.parseVlmRegions：解析 0..1000 座標與直橫排', () {
    const raw = '```json\n[{"box":[100,200,400,350],"text":"快逃！","vertical":true}]\n```';
    final res = MangaTextTranslator.parseVlmRegions(raw);
    expect(res.length, 1);
    expect(res[0].text, '快逃！');
    expect(res[0].x, closeTo(0.2, 1e-6));
    expect(res[0].y, closeTo(0.1, 1e-6));
    expect(res[0].w, closeTo(0.15, 1e-6));
    expect(res[0].h, closeTo(0.3, 1e-6));
    expect(res[0].vertical, isTrue);
  });

  testWidgets('MangaTranslateSettingsPage：分層主頁、翻譯服務子頁、離線模型子頁與名詞表', (tester) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    await AppStore.instance.load();
    await AppLocale.instance.setLanguage(AppLocale.zhHant);

    await tester.pumpWidget(
      const MaterialApp(
        home: MangaTranslateSettingsPage(bookUrl: 'https://manga.test/1', bookName: '測試漫畫'),
      ),
    );
    await tester.pumpAndSettle();

    // 主頁保持乾淨分組列
    expect(find.text('辨識方式'), findsOneWidget);
    expect(find.text('翻譯服務'), findsOneWidget);
    expect(find.text('Google 翻譯'), findsOneWidget);
    expect(find.text('離線模型管理'), findsOneWidget);
    expect(find.text('來源語言'), findsOneWidget);
    expect(find.text('目標語言'), findsOneWidget);
    expect(find.text('本書名詞表'), findsOneWidget);

    // 進入「翻譯服務」子頁：切換本機離線模型與自訂 AI
    await tester.tap(find.text('翻譯服務'));
    await tester.pumpAndSettle();
    expect(find.text('Google 翻譯'), findsOneWidget);
    expect(find.text('本機離線模型'), findsOneWidget);
    expect(find.text('自訂 AI'), findsOneWidget);

    await tester.tap(find.text('本機離線模型'));
    await tester.pumpAndSettle();
    expect(MangaTranslateConfig.translatorEngine, 'local_llm');

    await tester.tap(find.text('自訂 AI'));
    await tester.pumpAndSettle();
    expect(MangaTranslateConfig.translatorEngine, 'llm');
    expect(find.text('DeepSeek'), findsOneWidget);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    // 進入「離線模型管理」子頁：檢查 OCR 與 GGUF 模型清單
    await tester.tap(find.text('離線模型管理'));
    await tester.pumpAndSettle();
    expect(find.text('日漫離線 OCR 模型包'), findsOneWidget);
    expect(find.text('Qwen3 0.6B（輕量多語）'), findsOneWidget);
    expect(find.text('Sakura 1.5B（日漫專精）'), findsOneWidget);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    // 儲存並驗證名詞表
    await MangaTranslationService.instance.saveGlossary('https://manga.test/1', {'フリーレン': '芙莉蓮'});
    await tester.pumpAndSettle();
    expect(find.text('1 條'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
