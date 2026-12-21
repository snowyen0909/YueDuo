import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legado_flutter/engine/analyze_url.dart';
import 'package:legado_flutter/store.dart';
import 'package:legado_flutter/tts/cloud_tts.dart';
import 'package:legado_flutter/tts/http_tts.dart';
import 'package:legado_flutter/tts/pronunciation.dart';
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
}
