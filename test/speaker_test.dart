import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legado_flutter/engine/analyze_url.dart';
import 'package:legado_flutter/store.dart';
import 'package:legado_flutter/tts/azure_tts.dart';
import 'package:legado_flutter/tts/reader_speaker.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:io';

class _FakePaths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  @override
  Future<String?> getTemporaryPath() async => Directory.systemTemp.createTempSync('tts').path;
}

class _FakePlayer implements ClipPlayer {
  final played = <String>[];
  Completer<bool>? _cur;
  @override
  Future<bool> playToEnd(String path) {
    played.add(File(path).readAsStringSync());
    _cur = Completer();
    // 模擬播放一小段時間
    Timer(const Duration(milliseconds: 5), () {
      if (!(_cur?.isCompleted ?? true)) _cur!.complete(true);
    });
    return _cur!.future;
  }

  @override
  Future<void> stop() async {
    if (!(_cur?.isCompleted ?? true)) _cur!.complete(false);
  }

  @override
  void dispose() {}
}

class _TextSpeaker extends ClipSpeaker {
  @override
  Future<(Uint8List, String)> makeClip(String text, double speed) async => (Uint8List.fromList(utf8.encode(text)), 'txt');
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await AppStore.instance.load();
    PathProviderPlatform.instance = _FakePaths();
  });

  test('連續唸很多段不會停（之前唸兩句就停）', () async {
    final player = _FakePlayer();
    ClipSpeaker.playerFactory = () => player;
    final sp = _TextSpeaker();
    final sentences = ['第一句，', '第二句，', '第三句。', '第四句！', '第五句。'];
    var i = 0;
    final all = Completer<void>();
    sp.onDone = () {
      i++;
      if (i < sentences.length) {
        sp.speak(sentences[i]);
        sp.prepare(i + 1 < sentences.length ? sentences[i + 1] : '');
      } else {
        all.complete();
      }
    };
    sp.onError = (e) => all.completeError(e);
    await sp.speak(sentences[0]);
    await all.future.timeout(const Duration(seconds: 5));
    expect(player.played, sentences);
  });

  test('停止後不會再呼叫 onDone', () async {
    final player = _FakePlayer();
    ClipSpeaker.playerFactory = () => player;
    final sp = _TextSpeaker();
    var done = 0;
    sp.onDone = () => done++;
    await sp.speak('一段比較長的文字，');
    await Future<void>.delayed(const Duration(milliseconds: 1));
    await sp.stop();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(done, 0);
  });

  test('Azure：送出的 SSML、標頭與錯誤訊息', () async {
    late http.Request req;
    AnalyzeUrl.client = MockClient((r) async {
      req = r;
      if (r.url.path.endsWith('/voices/list')) {
        return http.Response.bytes(
            utf8.encode(jsonEncode([
              {'ShortName': 'zh-CN-XiaoxiaoNeural', 'LocalName': '晓晓', 'Locale': 'zh-CN', 'Gender': 'Female', 'StyleList': ['cheerful']},
              {'ShortName': 'en-US-AvaNeural', 'LocalName': 'Ava', 'Locale': 'en-US', 'Gender': 'Female'},
            ])),
            200);
      }
      if (r.headers['Ocp-Apim-Subscription-Key'] != 'good') return http.Response('', 401);
      return http.Response.bytes([0x49, 0x44, 0x33], 200);
    });
    final mp3 = await AzureTts.synthesize('他說：<你好> & 再見', 'zh-TW-HsiaoChenNeural', speed: 1.5, key: 'good', region: 'eastasia');
    expect(mp3, [0x49, 0x44, 0x33]);
    expect(req.url.toString(), 'https://eastasia.tts.speech.microsoft.com/cognitiveservices/v1');
    expect(req.headers['X-Microsoft-OutputFormat'], 'audio-24khz-48kbitrate-mono-mp3');
    expect(req.body, contains("xml:lang='zh-TW'"));
    expect(req.body, contains("rate='+50%'"));
    expect(req.body, contains('&lt;你好&gt; &amp; 再見'));
    await expectLater(AzureTts.synthesize('x', 'v', key: 'bad', region: 'eastasia'), throwsA(predicate((e) => '$e'.contains('金鑰'))));
    final voices = await AzureTts.voices(key: 'good', region: 'eastasia');
    expect(voices.map((v) => v.shortName), ['zh-CN-XiaoxiaoNeural']);
    expect(voices.first.localeLabel, '普通話');
  });
}
