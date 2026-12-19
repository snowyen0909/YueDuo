import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legado_flutter/pages/manga_translate_settings_page.dart';
import 'package:legado_flutter/services/app_locale.dart';
import 'package:legado_flutter/services/local_manga_models.dart';
import 'package:legado_flutter/services/manga_inpaint.dart';
import 'package:legado_flutter/services/manga_translator.dart';
import 'package:legado_flutter/services/pdf_manga.dart';
import 'package:legado_flutter/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('mergeOcrLines：日漫直排氣泡按右到左合併，相異氣泡保持獨立', () {
    final boxes = [
      const RawOcrBox(text: '世界', x: 0.72, y: 0.14, w: 0.04, h: 0.22),
      const RawOcrBox(text: 'これは', x: 0.80, y: 0.12, w: 0.04, h: 0.24),
      const RawOcrBox(text: '新しい', x: 0.76, y: 0.13, w: 0.04, h: 0.23),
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

  test('MangaTextInpainter：抹除白底黑字筆畫並由背景擴散重建', () {
    // 40x40 白底圖，中央畫 8x8 黑字筆畫
    const w = 40, h = 40;
    final img = Uint8List(w * h * 4);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final o = (y * w + x) * 4;
        final isInk = x >= 16 && x < 24 && y >= 16 && y < 24;
        img[o] = isInk ? 10 : 248;
        img[o + 1] = isInk ? 10 : 246;
        img[o + 2] = isInk ? 10 : 240;
        img[o + 3] = 255;
      }
    }
    final patch = MangaTextInpainter.eraseRegion(img, w, h, x: 0.25, y: 0.25, w: 0.5, h: 0.5);
    expect(patch, isNotNull);
    // 原本中央的黑字像素應被重建為接近白底（> 220）
    final cx = patch!.width ~/ 2;
    final cy = patch.height ~/ 2;
    final off = (cy * patch.width + cx) * 4;
    expect(patch.rgba[off], greaterThan(220));
    expect(patch.rgba[off + 1], greaterThan(220));
    expect(patch.rgba[off + 2], greaterThan(220));
  });

  test('parseComicDetections：解析 YOLOv5 氣泡框並以 NMS 去除重疊框', () {
    final flat = <num>[
      200, 300, 100, 200, 0.90, 0.1, 0.95,
      205, 302, 100, 200, 0.80, 0.1, 0.85,
      700, 600, 120, 180, 0.85, 0.1, 0.90,
      500, 500, 100, 100, 0.10, 0.1, 0.20,
    ];
    final boxes = parseComicDetections(flat, const [1, 4, 7], 1000, 1000);
    expect(boxes.length, 2);
    expect(boxes[0].x, closeTo(0.15, 1e-6));
    expect(boxes[0].y, closeTo(0.20, 1e-6));
    expect(boxes[1].x, closeTo(0.64, 1e-6));
  });

  test('parseDbNetProbMap、decodeCtcLogits 與 RT-DETR 對白過濾', () {
    // 1. DBNet 機率圖：32x32 畫面中畫一塊 8x6 高機率文字區
    const mw = 32, mh = 32;
    final prob = List<double>.filled(mw * mh, 0.05);
    for (var y = 10; y < 16; y++) {
      for (var x = 8; x < 16; x++) {
        prob[y * mw + x] = 0.85;
      }
    }
    final dbBoxes = parseDbNetProbMap(prob, mw, mh);
    expect(dbBoxes.length, 1);
    expect(dbBoxes.first.x, lessThan(0.28));
    expect(dbBoxes.first.w, greaterThan(0.2));

    // 2. PP-OCR CTC Greedy 解碼（含 blank=0 與連續重複字元折疊）
    final dict = ['H', 'i', '!'];
    // 步驟序列：blank(0), H(1), H(1), blank(0), i(2), !(3)
    const steps = 6, vocab = 4;
    final logits = List<double>.filled(steps * vocab, -5.0);
    final seq = [0, 1, 1, 0, 2, 3];
    for (var t = 0; t < steps; t++) {
      logits[t * vocab + seq[t]] = 5.0;
    }
    expect(decodeCtcLogits(logits, steps, vocab, dict), 'Hi!');

    // 3. RT-DETR 氣泡偵測與背景雜字過濾（label 0=氣泡, 2=背景字）
    final rtdetr = parseRtDetrBoxes(
      const [0, 2],
      const [100, 100, 300, 300, 600, 600, 800, 800],
      const [0.9, 0.85],
      1000,
      1000,
    );
    expect(rtdetr.length, 2);
    final filtered = filterBoxesByDialogueBubbles(
      const [
        (x: 0.12, y: 0.12, w: 0.15, h: 0.15), // 在氣泡內，保留
        (x: 0.62, y: 0.62, w: 0.15, h: 0.15), // 僅在背景字框內，應過濾
      ],
      rtdetr,
    );
    expect(filtered.length, 1);
    expect(filtered.first.x, closeTo(0.12, 1e-6));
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
    expect(PdfPageImage.parseUrl(u), ('/var/mobile/doc/book.pdf', 12));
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

  test('MangaTextTranslator.translateLlmWithGlossary：VeneraX 提示詞、自動收錄 names 與 /models 抓取', () async {
    SharedPreferences.setMockInitialValues({});
    await AppStore.instance.load();

    final prev = MangaTextTranslator.client;
    String? sentSystem;
    Map<String, dynamic>? sentUser;
    MangaTextTranslator.client = MockClient((req) async {
      if (req.url.path.endsWith('/models')) {
        return http.Response.bytes(
          utf8.encode(jsonEncode({'data': [{'id': 'deepseek-chat'}, {'id': 'deepseek-reasoner'}]})),
          200,
        );
      }
      expect(req.url.toString(), 'https://api.example.com/v1/chat/completions');
      expect(req.headers['Authorization'], 'Bearer sk-test');
      final payload = jsonDecode(req.body) as Map<String, dynamic>;
      sentSystem = (payload['messages'] as List)[0]['content'] as String;
      sentUser = jsonDecode((payload['messages'] as List)[1]['content'] as String) as Map<String, dynamic>;
      final body = jsonEncode({
        'choices': [
          {
            'message': {
              'content': '```json\n{"lines":[{"id":0,"text":"芙莉蓮，出發吧！"},{"id":1,"text":"小琴沒事吧？"}],'
                  '"names":{"コト":"小琴","フリーレン":"芙莉蓮","12345":"12345","https://x.com":"網址"}}\n```',
            },
          },
        ],
      });
      return http.Response.bytes(utf8.encode(body), 200);
    });
    addTearDown(() => MangaTextTranslator.client = prev);

    final res = await MangaTextTranslator.translateLlmWithGlossary(
      const ['フリーレン、行こう！', 'コトは大丈夫？'],
      targetLang: 'zh_Hant',
      glossary: const {'フリーレン': '芙莉蓮'},
      contextLines: const ['準備好了嗎？'],
      baseUrl: 'https://api.example.com/v1/',
      apiKey: 'sk-test',
      model: 'deepseek-chat',
    );
    expect(sentSystem, contains('二次元漫画本地化译者'));
    expect(sentUser!['glossary'], {'フリーレン': '芙莉蓮'});
    expect(sentUser!['context'], ['準備好了嗎？']);
    expect(res.texts, ['芙莉蓮，出發吧！', '小琴沒事吧？']);
    // 已有名詞（フリーレン）、純數字、網址都被過濾，只保留新專有名詞 コト
    expect(res.names, {'コト': '小琴'});

    final models = await MangaTextTranslator.fetchModels(baseUrl: 'https://api.example.com/v1/', apiKey: 'sk-test');
    expect(models, ['deepseek-chat', 'deepseek-reasoner']);
  });

  test('TranslationProviderStore：多組 AI 服務儲存、切換與刪除退回 Google 翻譯', () async {
    SharedPreferences.setMockInitialValues({});
    await AppStore.instance.load();

    expect(TranslationProviderStore.active.kind, 'google');
    await TranslationProviderStore.upsert(
      const TranslationProvider(
        id: 'p_ds',
        name: 'DeepSeek',
        kind: 'openai',
        baseUrl: 'https://api.deepseek.com/v1',
        apiKey: 'sk-ds',
        model: 'deepseek-chat',
      ),
      activate: true,
    );
    expect(TranslationProviderStore.activeId, 'p_ds');
    expect(MangaTranslateConfig.translatorEngine, 'llm');
    expect(MangaTranslateConfig.llmModel, 'deepseek-chat');

    await TranslationProviderStore.setActive(TranslationProviderStore.localId);
    expect(MangaTranslateConfig.translatorEngine, 'local_llm');

    await TranslationProviderStore.setActive('p_ds');
    await TranslationProviderStore.remove('p_ds');
    expect(TranslationProviderStore.activeId, TranslationProviderStore.googleId);
    expect(MangaTranslateConfig.translatorEngine, 'free');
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

  testWidgets('MangaTranslateSettingsPage：模型管理四分頁、來源與授權、加速與並行設定', (tester) async {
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

    // 主頁清楚顯示 iOS Vision 離線 OCR、翻譯服務、模型管理、翻譯提示詞、加速與並行設定
    expect(find.text('辨識方式'), findsOneWidget);
    expect(find.text('iOS Vision 離線 OCR'), findsOneWidget);
    expect(find.text('模型管理'), findsOneWidget);
    expect(find.text('加速與並行設定'), findsOneWidget);

    // 進入「模型管理」：驗證 4 分類分頁（文字偵測／文字辨識／選用增強／離線翻譯）與「模型來源與授權」
    await tester.tap(find.text('模型管理'));
    await tester.pumpAndSettle();
    expect(find.text('我的模型'), findsOneWidget);
    expect(find.text('模型庫'), findsOneWidget);
    expect(find.text('Hugging Face 下載來源'), findsOneWidget);
    expect(find.text('PP-OCRv5 mobile'), findsOneWidget);
    expect(find.text('PP-OCRv6 small'), findsOneWidget);

    await tester.tap(find.text('文字辨識'));
    await tester.pumpAndSettle();
    expect(find.text('日語辨識（漫畫專用）'), findsOneWidget);
    expect(find.text('中文辨識（簡體 + 繁體）'), findsOneWidget);
    expect(find.text('英語辨識'), findsOneWidget);
    expect(find.text('韓語辨識'), findsOneWidget);

    await tester.tap(find.text('選用增強'));
    await tester.pumpAndSettle();
    expect(find.text('RT-DETR INT8 · 對白辨識'), findsOneWidget);

    await tester.tap(find.text('離線翻譯'));
    await tester.pumpAndSettle();
    expect(find.text('Qwen3 0.6B（輕量多語）'), findsOneWidget);

    // 點右上角 ? 進入「模型來源與授權」頁
    await tester.tap(find.byIcon(Icons.help_outline));
    await tester.pumpAndSettle();
    expect(find.text('模型來源與授權'), findsOneWidget);
    expect(find.text('漫畫翻譯模型與授權'), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    // 進入「加速與並行設定」頁
    await tester.tap(find.text('加速與並行設定'));
    await tester.pumpAndSettle();
    expect(find.text('本機辨識加速'), findsOneWidget);
    expect(find.text('文字消除'), findsOneWidget);
    expect(find.text('僅翻譯對白氣泡'), findsOneWidget);
    expect(find.text('預翻譯每次請求合併頁數'), findsOneWidget);
    expect(find.text('OCR 並行數（0 = 自動）'), findsOneWidget);
    expect(find.text('圖片下載並發數'), findsOneWidget);
    expect(find.text('翻譯請求並發數'), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    // 儲存並驗證名詞表計數
    await MangaTranslationService.instance.saveGlossary('https://manga.test/1', {'フリーレン': '芙莉蓮'});
    await tester.pumpAndSettle();
    expect(find.text('1 條'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
