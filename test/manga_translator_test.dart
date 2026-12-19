import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legado_flutter/pages/manga_translate_settings_page.dart';
import 'package:legado_flutter/services/app_locale.dart';
import 'package:legado_flutter/services/manga_translator.dart';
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
    // 右上氣泡排在前面，且欄序為右→左：これは + 新しい + 世界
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
    // 20x20 測試圖：外圍純白、中間黑字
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

    // 20x20 暗色氣泡圖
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

  test('MangaTextTranslator.translateFree：單次請求批次翻譯並還原編號', () async {
    final prev = MangaTextTranslator.client;
    var calls = 0;
    MangaTextTranslator.client = MockClient((req) async {
      calls++;
      expect(req.url.host, 'translate.googleapis.com');
      expect(req.url.queryParameters['tl'], 'zh-TW');
      final body = jsonEncode([
        [
          ['[[1]] 你好\n', '[[1]] こんにちは\n'],
          ['[[2]] 再見', '[[2]] さようなら'],
        ],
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

  testWidgets('MangaTranslateSettingsPage：引擎切換、模型設定與名詞表', (tester) async {
    tester.view.physicalSize = const Size(1200, 4200);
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

    expect(find.text('系統離線 OCR'), findsOneWidget);
    expect(find.text('VLM 看圖直譯'), findsOneWidget);
    expect(find.text('免費翻譯'), findsOneWidget);
    expect(find.text('自訂 AI 模型'), findsOneWidget);
    expect(find.text('測試連線'), findsNothing);

    // 切到自訂 AI 模型，應顯示 API 設定與測試連線按鈕
    await tester.tap(find.text('自訂 AI 模型'));
    await tester.pumpAndSettle();
    expect(MangaTranslateConfig.translatorEngine, 'llm');
    expect(find.text('DeepSeek'), findsOneWidget);
    expect(find.text('測試連線'), findsOneWidget);

    // 切到 VLM 看圖直譯，隱藏第二層翻譯引擎切換但保留 AI 模型設定
    await tester.tap(find.text('VLM 看圖直譯'));
    await tester.pumpAndSettle();
    expect(MangaTranslateConfig.ocrEngine, 'vlm');
    expect(find.text('免費翻譯'), findsNothing);
    expect(find.text('測試連線'), findsOneWidget);

    // 儲存並讀取名詞表
    await MangaTranslationService.instance.saveGlossary('https://manga.test/1', {'フリーレン': '芙莉蓮'});
    await tester.pumpAndSettle();
    expect(MangaTranslationService.instance.glossaryOf('https://manga.test/1')['フリーレン'], '芙莉蓮');
    expect(tester.takeException(), isNull);
  });
}
