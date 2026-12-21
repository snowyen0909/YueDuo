import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legado_flutter/engine/analyze_url.dart';
import 'package:legado_flutter/pages/audio_page.dart';
import 'package:legado_flutter/store.dart';
import 'package:legado_flutter/tts/azure_tts.dart';
import 'package:legado_flutter/tts/reader_speaker.dart';
import 'package:legado_flutter/tts/tts_delivery.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:io';

class _FakePaths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  @override
  Future<String?> getTemporaryPath() async => Directory.systemTemp.createTempSync('tts').path;
}

class _FakePlayer implements ClipPlayer {
  _FakePlayer({this.delay = const Duration(milliseconds: 5)});
  final Duration delay;
  final played = <String>[];
  final preloaded = <String>[];
  Completer<bool>? _cur;
  @override
  Future<bool> playToEnd(String path) {
    played.add(File(path).readAsStringSync());
    _cur = Completer();
    // 模擬播放一小段時間
    Timer(delay, () {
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

  @override
  void preload(String path) {
    preloaded.add(File(path).readAsStringSync());
  }

  @override
  Future<void> keepAlive() async {}

  @override
  Future<void> setVolume(double v) async {}
}

class _TextSpeaker extends ClipSpeaker {
  @override
  Future<(Uint8List, String)> makeClip(String text, double speed, double pitch, {TtsDelivery? delivery}) async =>
      (Uint8List.fromList(utf8.encode(text)), 'txt');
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

  test('有聲書：從書源結果找出音訊網址', () {
    expect(resolveAudioUrl('https://cdn.x.com/a.mp3?sign=1&amp;t=2', '').$1.toString(), 'https://cdn.x.com/a.mp3?sign=1&t=2');
    final (u, h) = resolveAudioUrl('https://cdn.x.com/a.m4a,{"headers":{"Referer":"https://x.com/"}}', '');
    expect(u.toString(), 'https://cdn.x.com/a.m4a');
    expect(h['Referer'], 'https://x.com/');
    expect(resolveAudioUrl("https://cdn.x.com/b.mp3,{'headers':{'User-Agent':'abc'}}", '').$2['User-Agent'], 'abc');
    expect(resolveAudioUrl('/audio/1.mp3', 'https://api.x.com/ch/9').$1.toString(), 'https://api.x.com/audio/1.mp3');
    expect(resolveAudioUrl('//cdn.x.com/c.mp3', '').$1.toString(), 'https://cdn.x.com/c.mp3');
    expect(resolveAudioUrl('播放直鏈：\n<audio src="https://cdn.x.com/d.mp3"></audio>', '').$1.toString(), 'https://cdn.x.com/d.mp3');
    expect(() => resolveAudioUrl('本章內容是文字', ''), throwsFormatException);
  });

  test('有聲書：依檔頭魔術數修正錯誤的 Content-Type（如番茄聽書 video/mp4 實為 MP3）', () {
    // 實際番茄聽書前 8 bytes：FF FB D4 64 00 00 00 00，但伺服器標成 video/mp4
    expect(sniffAudioFormat([0xFF, 0xFB, 0xD4, 0x64, 0x00, 0x00], 'video/mp4', '/oo5QbkUw/'), ('audio/mpeg', 'mp3'));
    // ID3 標頭 MP3
    expect(sniffAudioFormat([0x49, 0x44, 0x33, 0x03, 0x00], 'application/octet-stream', '/play/1'), ('audio/mpeg', 'mp3'));
    // ISO BMFF (M4A/MP4)
    expect(sniffAudioFormat([0x00, 0x00, 0x00, 0x20, 0x66, 0x74, 0x79, 0x70], 'application/octet-stream', '/play/1'), ('audio/mp4', 'm4a'));
  });

  test('系統語音：先把下一兩句排進佇列，唸完依序回報', () async {
    final calls = <String>[];
    TestWidgetsFlutterBinding.ensureInitialized();
    const ch = MethodChannel('flutter_tts');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(ch, (c) async {
      if (c.method == 'speak') calls.add(c.arguments as String);
      if (c.method == 'stop') calls.add('<stop>');
      return 1;
    });
    final sp = SystemSpeaker();
    var done = 0;
    sp.onDone = () => done++;
    await sp.speak('甲');
    sp.prepare('乙');
    sp.prepare('丙');
    sp.prepare('丁'); // 最多排三句
    expect(calls, ['甲', '乙', '丙']);
    // 系統唸完「甲」
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.handlePlatformMessage(
        'flutter_tts', const StandardMethodCodec().encodeMethodCall(const MethodCall('speak.onComplete')), (_) {});
    expect(done, 1);
    await sp.speak('乙'); // 已經在佇列裡，不會重唸
    sp.prepare('丙');
    sp.prepare('丁');
    expect(calls, ['甲', '乙', '丙', '丁']);
    await sp.speak('戊'); // 跳到別句：清掉佇列重新開始
    expect(calls.sublist(4), ['<stop>', '戊']);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(ch, null);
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
    expect(req.body, contains("pitch='+0%'"));
    expect(req.body, contains('&lt;你好&gt; &amp; 再見'));
    await expectLater(AzureTts.synthesize('x', 'v', key: 'bad', region: 'eastasia'), throwsA(predicate((e) => '$e'.contains('金鑰'))));
    final voices = await AzureTts.voices(key: 'good', region: 'eastasia');
    expect(voices.map((v) => v.shortName), ['zh-CN-XiaoxiaoNeural']);
    expect(voices.first.localeLabel, '普通話');
  });

  test('ClipSpeaker 播放中會將下一句預載到備用播放器，消除切句停頓', () async {
    final player = _FakePlayer(delay: const Duration(milliseconds: 40));
    ClipSpeaker.playerFactory = () => player;
    final sp = _TextSpeaker();
    final sentences = ['第一句完整內容。', '第二句完整內容。', '第三句完整內容。'];
    var i = 0;
    final all = Completer<void>();
    sp.onDone = () {
      i++;
      if (i < sentences.length) {
        sp.speak(sentences[i]);
        if (i + 1 < sentences.length) sp.prepare(sentences[i + 1]);
      } else {
        all.complete();
      }
    };
    sp.onError = (e) => all.completeError(e);
    await sp.speak(sentences[0]);
    sp.prepare(sentences[1]);
    await all.future.timeout(const Duration(seconds: 5));
    expect(player.played, sentences);
    expect(player.preloaded, ['第二句完整內容。', '第三句完整內容。']);
  });

  test('sentenceRanges(splitComma: false) 保留逗號不切斷，並合併過短句', () {
    const text = '時值2月，冬日裏的晚霞灑落，行人都是笑容滿面的。\n四周靜的嚇人。黝黑神秘。\n另一段文字很長足以獨立成句。';
    final ranges = sentenceRanges(text, minLen: 12, splitComma: false);
    expect(ranges.map((r) => r.$2).toList(), [
      '時值2月，冬日裏的晚霞灑落，行人都是笑容滿面的。',
      '四周靜的嚇人。黝黑神秘。',
      '另一段文字很長足以獨立成句。',
    ]);
    // 位置偏移精確對應原文（供高亮用）
    for (final (off, s) in ranges) {
      expect(text.substring(off, off + s.length), s);
    }
  });
}
