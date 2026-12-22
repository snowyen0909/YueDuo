import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legado_flutter/engine/analyze_url.dart';
import 'package:legado_flutter/pages/reader/paginator.dart';
import 'package:legado_flutter/pages/reader_listen_sheet.dart';
import 'package:legado_flutter/pages/voice_clone_page.dart';
import 'package:legado_flutter/store.dart';
import 'package:legado_flutter/tts/azure_tts.dart';
import 'package:legado_flutter/tts/cloud_tts.dart';
import 'package:legado_flutter/tts/http_tts.dart';
import 'package:legado_flutter/tts/offline_voices.dart';
import 'package:legado_flutter/tts/pronunciation.dart';
import 'package:legado_flutter/tts/reader_speaker.dart';
import 'package:legado_flutter/tts/tts_delivery.dart';
import 'package:legado_flutter/tts/voice_clone.dart';
import 'package:legado_flutter/tts/voice_labels.dart';
import 'package:shared_preferences/shared_preferences.dart';

final mp3 = Uint8List.fromList([0x49, 0x44, 0x33, 3, 0, 0, 0, 0, 0, 0, 1, 2, 3]);

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({'settings': '{"disclaimerAcceptedVersion":"v1.0"}'});
    await AppStore.instance.load();
  });

  group('朗讀引擎（Legado httpTTS）', () {
    test('解析：物件、陣列、一行一個', () {
      expect(HttpTtsStore.parse('{"name":"甲","url":"https://a/{{speakText}}"}').single.name, '甲');
      expect(HttpTtsStore.parse('[{"name":"甲","url":"u1"},{"name":"乙","url":"u2"},{"name":"沒網址"}]'), hasLength(2));
      expect(HttpTtsStore.parse('{"name":"甲","url":"u1"}\n{"name":"乙","url":"u2"}'), hasLength(2));
      expect(HttpTtsStore.parse('不是 JSON'), isEmpty);
    });

    test('GET 範本：speakText 編碼、speakSpeed 依 Legado 刻度', () async {
      Uri? got;
      AnalyzeUrl.client = MockClient((r) async {
        got = r.url;
        return http.Response.bytes(mp3, 200, headers: {'content-type': 'audio/mpeg'});
      });
      final src = HttpTtsSource({'name': 't', 'url': 'https://tts.example/api?text={{speakText}}&rate={{speakSpeed}}'});
      final (audio, ext) = await HttpTts.synthesize(src, '你好 世界', 1.5);
      expect(ext, 'mp3');
      expect(audio, mp3);
      expect(got!.queryParameters['text'], '你好 世界');
      expect(got!.queryParameters['rate'], '15');
    });

    test('POST 選項與 JS 運算式、jsLib 函式', () async {
      String? body;
      AnalyzeUrl.client = MockClient((r) async {
        body = r.body;
        return http.Response.bytes(mp3, 200);
      });
      final src = HttpTtsSource({
        'name': 't',
        'jsLib': 'function rate(s){ return (s - 10) * 5; }',
        'url': 'https://tts.example/v1,{"method":"POST","body":{"t":"{{speakText}}","r":"{{rate(speakSpeed)}}"}}',
      });
      await HttpTts.synthesize(src, '測試', 2.0);
      final j = jsonDecode(body!);
      expect(j['t'], '測試');
      expect(j['r'], '50');
    });

    test('httpTTS 注入 {{emotion}}／{{instruct}}／{{speaker}} 變數', () async {
      String? body;
      AnalyzeUrl.client = MockClient((r) async {
        body = r.body;
        return http.Response.bytes(mp3, 200);
      });
      final src = HttpTtsSource({
        'name': 'clone',
        'url': 'https://tts.example/v1,{"method":"POST","body":{"text":"{{speakText}}","emo":"{{emotion}}","ins":"{{instruct}}","sp":"{{speaker}}"}}',
      });
      await HttpTts.synthesize(
        src,
        '給我站住！',
        1.0,
        delivery: const TtsDelivery(emotion: TtsEmotion.angry, intensity: 3, instruct: '怒喝', speaker: '張若塵'),
      );
      final j = jsonDecode(body!);
      expect(j['emo'], 'angry');
      expect(j['ins'], '怒喝');
      expect(j['sp'], '張若塵');
    });

    test('伺服器回文字（額度用完等）會被拒絕', () async {
      AnalyzeUrl.client = MockClient((r) async => http.Response('{"error":"quota"}', 200, headers: {'content-type': 'application/json'}));
      final src = HttpTtsSource({'name': 't', 'url': 'https://tts.example/a?{{speakText}}'});
      expect(() => HttpTts.synthesize(src, '字', 1.0), throwsException);
    });

    test('loginCheckJs 從 JSON 取出 base64 音訊', () async {
      AnalyzeUrl.client = MockClient((r) async => http.Response(jsonEncode({'audio': base64.encode(mp3)}), 200,
          headers: {'content-type': 'application/json'}));
      final src = HttpTtsSource({
        'name': 't',
        'url': 'https://tts.example/a?{{speakText}}',
        'loginCheckJs': 'return JSON.parse(result.body().string()).audio;',
      });
      final (audio, _) = await HttpTts.synthesize(src, '字', 1.0);
      expect(audio, mp3);
    });

    test('匯入同網址會覆蓋', () {
      final s = HttpTtsStore.instance;
      s.import(HttpTtsStore.parse('{"id":"a","name":"舊","url":"u"}'));
      s.import(HttpTtsStore.parse('{"id":"a","name":"新","url":"u"}'));
      expect(s.sources.where((x) => x.url == 'u').single.name, '新');
      s.remove('a');
    });

    test('音訊格式辨識', () {
      expect(HttpTts.audioExt(mp3), 'mp3');
      expect(HttpTts.audioExt(Uint8List.fromList([...ascii.encode('RIFF'), 0, 0, 0, 0, ...ascii.encode('WAVE')])), 'wav');
      expect(HttpTts.audioExt(Uint8List.fromList(ascii.encode('OggS'))), 'ogg');
      expect(HttpTts.audioExt(Uint8List.fromList(ascii.encode('<html>'))), '');
    });
  });

  group('雲端語音', () {
    test('OpenAI 相容：端點、模型、指示、自架不需金鑰', () async {
      await AppStore.instance.set('openaiTtsBase', 'http://192.168.1.2:9880/v1/');
      expect(CloudTts.configured(CloudTtsService.openai), isTrue);
      final r = CloudTts.request(CloudTtsService.openai, 'my_voice', '你好', speed: 1.5);
      expect(r.url.toString(), 'http://192.168.1.2:9880/v1/audio/speech');
      expect(r.headers.containsKey('Authorization'), isFalse);
      final j = jsonDecode(r.body);
      expect(j['voice'], 'my_voice');
      expect(j['model'], CloudTts.defaultOpenAIModel);
      expect(j['speed'], 1.5);
      expect(j['instructions'], CloudTts.narration);

      // 帶情緒演繹與零樣本克隆參考音檔
      final r2 = CloudTts.request(
        CloudTtsService.openai,
        'my_clone',
        '小聲點！',
        delivery: const TtsDelivery(emotion: TtsEmotion.whisper, intensity: 3, instruct: '氣音耳語', persona: '年輕女性'),
        refAudioBase64: 'data:audio/wav;base64,UklGRg==',
        refText: '參考台詞',
      );
      final j2 = jsonDecode(r2.body);
      expect(j2['instructions'], contains('強烈低聲耳語'));
      expect(j2['instructions'], contains('氣音耳語'));
      expect((j2['references'] as List).single['text'], '參考台詞');
    });

    test('Azure SSML 支援情緒 style、styledegree 與 RolePlay role', () {
      final xml = AzureTts.ssml(
        '大膽狂徒！',
        'zh-CN-YunxiNeural|SeniorMale',
        1.0,
        1.0,
        const TtsDelivery(emotion: TtsEmotion.angry, intensity: 3),
        const {'angry', 'sad', 'cheerful'},
      );
      expect(xml, contains("xmlns:mstts='http://www.w3.org/2001/mstts'"));
      expect(xml, contains("role='SeniorMale'"));
      expect(xml, contains("style='angry'"));
      expect(xml, contains("styledegree='1.5'"));

      // 不支援 style 時自動退回 prosody 微調
      final fallback = AzureTts.ssml(
        '沒事了。',
        'zh-TW-HsiaoChenNeural',
        1.0,
        1.0,
        const TtsDelivery(emotion: TtsEmotion.whisper, intensity: 2),
        const <String>{},
      );
      expect(fallback, isNot(contains('mstts:express-as')));
      expect(fallback, contains("volume='-35%'"));
    });

    test('MiMo：chat/completions、api-key、解出 base64 WAV', () async {
      await AppStore.instance.set('mimoTtsKey', 'k');
      final r = CloudTts.request(CloudTtsService.mimo, '冰糖', '你好');
      expect(r.url.path, endsWith('/chat/completions'));
      expect(r.headers['api-key'], 'k');
      final j = jsonDecode(r.body);
      expect(j['messages'][1]['content'], '你好');
      expect(j['audio']['voice'], '冰糖');
      final wav = [...ascii.encode('RIFF'), 0, 0, 0, 0, ...ascii.encode('WAVE')];
      CloudTts.client = MockClient((_) async => http.Response(
          jsonEncode({'choices': [{'message': {'audio': {'data': base64.encode(wav)}}}]}), 200));
      final (audio, ext) = await CloudTts.synthesize(CloudTtsService.mimo, '冰糖', '你好');
      expect(ext, 'wav');
      expect(audio, wav);
    });
  });

  test('讀音替換：長詞優先、只換朗讀文字', () async {
    await Pronunciation.save([('長', '常'), ('長老', '掌老')]);
    expect(Pronunciation.apply('長老說長話'), '掌老說常話');
    await Pronunciation.save([]);
    expect(Pronunciation.apply('長老'), '長老');
  });

  group('本機離線聲音複刻（ZipVoice）與朗讀高亮', () {
    test('detectVoice 自動辨識 ZipVoice 離線複刻模型目錄', () async {
      final tmp = await Directory.systemTemp.createTemp('zipvoice_detect_');
      try {
        await File('${tmp.path}/tokens.txt').writeAsString('a 0\n');
        await File('${tmp.path}/lexicon.txt').writeAsString('ni n i\n');
        await File('${tmp.path}/encoder.int8.onnx').writeAsBytes([1, 2, 3, 4]);
        await File('${tmp.path}/decoder.int8.onnx').writeAsBytes([5, 6, 7, 8]);
        await File('${tmp.path}/vocos_24khz.onnx').writeAsBytes([9, 10, 11, 12]);
        final v = detectVoice(tmp.path, id: LocalVoiceCloneManager.modelId, name: '離線複刻');
        expect(v.kind, 'zipvoice');
        expect(v.files['encoder'], 'encoder.int8.onnx');
        expect(v.files['decoder'], 'decoder.int8.onnx');
        expect(v.files['vocoder'], 'vocos_24khz.onnx');
      } finally {
        if (await tmp.exists()) await tmp.delete(recursive: true);
      }
    });

    test('LocalVoiceCloneManager 新增／顯示／建立 ClonedOfflineSpeaker 與刪除', () async {
      final tmp = await Directory.systemTemp.createTemp('local_clones_');
      LocalVoiceCloneManager.rootOverride = tmp.path;
      LocalVoiceCloneManager.instance.resetForTest();
      try {
        final sampleWav = File('${tmp.path}/sample.wav');
        await sampleWav.writeAsBytes(wavBytes(Float32List(240), 24000));
        final created = await LocalVoiceCloneManager.instance.addClone(
          name: '沉舟自錄',
          wavSourcePath: sampleWav.path,
          refText: LocalVoiceCloneManager.samplePrompts.first,
          durationMs: 8200,
          gender: TtsVoiceGender.male,
          age: TtsVoiceAge.young,
        );
        expect(created.voiceId, startsWith('clone:'));
        expect(voiceDisplayName(created.voiceId), '沉舟自錄（本機複刻）');
        expect(voiceOriginSubtitle(created.voiceId), '本機複刻 · 不連網');

        final sp = ReaderSpeaker.createFor(created.voiceId);
        expect(sp, isA<ClonedOfflineSpeaker>());
        sp.dispose();

        await LocalVoiceCloneManager.instance.removeClone(created.id);
        expect(LocalVoiceCloneManager.instance.byId(created.id), isNull);
      } finally {
        LocalVoiceCloneManager.rootOverride = null;
        LocalVoiceCloneManager.instance.resetForTest();
        if (await tmp.exists()) await tmp.delete(recursive: true);
      }
    });

    test('highlightSpan 支援文字變色與底色塊兩種朗讀高亮', () {
      final textMode = highlightSpan('甲乙丙丁', 0, (1, 3), Colors.blue, textOnly: true);
      expect((textMode.children![1] as TextSpan).style?.color, Colors.blue);
      expect((textMode.children![1] as TextSpan).style?.backgroundColor, isNull);

      final boxMode = highlightSpan('甲乙丙丁', 0, (1, 3), Colors.amber, textOnly: false);
      expect((boxMode.children![1] as TextSpan).style?.backgroundColor, Colors.amber);
    });

    testWidgets('VoiceCloneSheet 呈現離線複刻頁面關鍵元素', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: VoiceCloneSheet())));
      expect(find.text('複刻一個聲音'), findsOneWidget);
      expect(find.text('這是我的聲音，或者我已取得本人同意'), findsOneWidget);
      expect(find.text('不連網，錄音只留在這台裝置'), findsOneWidget);
      expect(find.text('匯入一段錄音'), findsOneWidget);
      expect(find.textContaining('今天早上下了一場小雨'), findsOneWidget);
    });

    testWidgets('showReaderListenSheet 顯示精簡聽書面板且支援全螢幕模式切換', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => showReaderListenSheet(context, inListenPage: true),
                child: const Text('開啟聽書'),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('開啟聽書'));
      await tester.pumpAndSettle();

      expect(find.text('聽書'), findsOneWidget);
      expect(find.text('換聲音'), findsOneWidget);
      expect(find.text('朗讀高亮'), findsOneWidget);
      expect(find.text('人物聲音'), findsOneWidget);
      expect(find.text('逐句模式'), findsOneWidget);
      expect(find.text('看原文'), findsOneWidget);
      expect(find.text('背景混音'), findsOneWidget);
    });
  });
}
