import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legado_flutter/engine/analyze_url.dart';
import 'package:legado_flutter/pages/tts_voices_page.dart';
import 'package:legado_flutter/store.dart';
import 'package:legado_flutter/tts/edge_tts.dart';
import 'package:legado_flutter/tts/reader_speaker.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _DirectHttpOverrides extends HttpOverrides {}

class _FakePaths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  final _dir = Directory.systemTemp.createTempSync('edge_tts_test').path;

  @override
  Future<String?> getTemporaryPath() async => _dir;

  @override
  Future<String?> getApplicationDocumentsPath() async => _dir;
}

class _DummyClipPlayer implements ClipPlayer {
  @override
  Future<bool> playToEnd(String path) async => true;

  @override
  Future<void> stop() async {}

  @override
  void dispose() {}

  @override
  void preload(String path) {}

  @override
  Future<void> keepAlive() async {}

  @override
  Future<void> setVolume(double v) async {}
}

Uint8List _makeBinaryFrame(String header, List<int> payload) {
  final hBytes = utf8.encode(header);
  final out = Uint8List(2 + hBytes.length + payload.length);
  out[0] = (hBytes.length >> 8) & 0xFF;
  out[1] = hBytes.length & 0xFF;
  out.setRange(2, 2 + hBytes.length, hBytes);
  out.setRange(2 + hBytes.length, out.length, payload);
  return out;
}

void main() {
  setUp(EdgeDrm.resetClockSkew);

  group('EdgeDrm', () {
    test('Sec-MS-GEC v2 與原版 rany2/edge-tts 黃金向量逐字一致', () {
      expect(
        EdgeDrm.generateSecMsGecV2(1700000000),
        '2CD23A2CA0B2595A-F3C846C370E05F9CC83ACC5F995C5F5D87A4D0F14CE8936A0F902E64099E38A2',
      );
      expect(
        EdgeDrm.generateSecMsGecV2(1700000100),
        '0919602B5750900A-EC9DD394F23CB5635CF62A0E8E24136DCD32B26D10C543B10082E482D7516397',
      );
      expect(
        EdgeDrm.generateSecMsGecV2(1700000399),
        '0919602B5750900A-EC9DD394F23CB5635CF62A0E8E24136DCD32B26D10C543B10082E482D7516397',
      );
      expect(
        EdgeDrm.generateSecMsGecV2(1700000400),
        '73C7C85FE76CF347-452672184D494A9F80E179C2FBFEE2E98480C4D4AAFC1F4A577E43B023BEEEC9',
      );
      expect(
        EdgeDrm.generateSecMsGecV2(1765800000),
        'B9B5447115B4FD1A-6BB36279F5B3D1B53F84F786AF05C81A86909ABE30E695496BBE88FFAE2E3E83',
      );
    });

    test('parseRfc2616Date 與時鐘偏差累積', () {
      expect(EdgeDrm.parseRfc2616Date('Tue, 14 Nov 2023 22:13:20 GMT'), 1700000000.0);
      expect(EdgeDrm.parseRfc2616Date('not a date'), isNull);
      expect(EdgeDrm.parseRfc2616Date(''), isNull);

      EdgeDrm.adjClockSkewSeconds(5);
      EdgeDrm.adjClockSkewSeconds(-2);
      expect(EdgeDrm.clockSkewSeconds, 3);
    });

    test('generateMuid 與 headersWithMuid 不改動原 map', () {
      expect(RegExp(r'^[0-9A-F]{32}$').hasMatch(EdgeDrm.generateMuid()), isTrue);
      final orig = {'User-Agent': 'test'};
      final combined = EdgeDrm.headersWithMuid(orig);
      expect(orig, {'User-Agent': 'test'});
      expect(RegExp(r'^muid=[0-9A-F]{32};$').hasMatch(combined['Cookie']!), isTrue);
    });
  });

  group('EdgeTts 協定工具', () {
    test('normalizeVoice 支援雙段、三段地區碼與完整名稱', () {
      expect(
        EdgeTts.normalizeVoice('zh-TW-HsiaoChenNeural'),
        'Microsoft Server Speech Text to Speech Voice (zh-TW, HsiaoChenNeural)',
      );
      expect(
        EdgeTts.normalizeVoice('zh-CN-liaoning-XiaobeiNeural'),
        'Microsoft Server Speech Text to Speech Voice (zh-CN-liaoning, XiaobeiNeural)',
      );
      const full = 'Microsoft Server Speech Text to Speech Voice (zh-HK, HiuMaanNeural)';
      expect(EdgeTts.normalizeVoice(full), full);
      expect(() => EdgeTts.normalizeVoice('bad_voice'), throwsArgumentError);
    });

    test('cleanText 移除不相容控制字元並保留換行與 Tab', () {
      expect(EdgeTts.cleanText('甲\x00乙\x0B丙\x1F丁\n戊\t己'), '甲 乙 丙 丁\n戊\t己');
    });

    test('ssml 正確跳脫 XML、轉換語速 % 與音調 Hz', () {
      final xml = EdgeTts.ssml(
        '他說：<你好> & "再見"\x0B\'！',
        'zh-TW-HsiaoChenNeural',
        speed: 1.5,
        pitch: 1.5,
      );
      expect(xml, contains("name='Microsoft Server Speech Text to Speech Voice (zh-TW, HsiaoChenNeural)'"));
      expect(xml, contains("rate='+50%'"));
      expect(xml, contains("pitch='+25Hz'"));
      expect(xml, contains("volume='+0%'"));
      expect(xml, contains('&lt;你好&gt; &amp; &quot;再見&quot; &apos;！'));

      final lowPitch = EdgeTts.ssml('測試', 'zh-CN-XiaoxiaoNeural', speed: 0.75, pitch: 0.5);
      expect(lowPitch, contains("rate='-25%'"));
      expect(lowPitch, contains("pitch='-25Hz'"));
    });

    test('parseAudioFrame 正確解析 MP3 幀、結尾空幀與異常幀', () {
      final audio = EdgeTts.parseAudioFrame(
        _makeBinaryFrame('X-RequestId:abc\r\nContent-Type:audio/mpeg\r\nPath:audio\r\n', [0x49, 0x44, 0x33]),
      );
      expect(audio, [0x49, 0x44, 0x33]);

      final endFrame = EdgeTts.parseAudioFrame(
        _makeBinaryFrame('X-RequestId:abc\r\nPath:audio\r\n', const []),
      );
      expect(endFrame, isNull);

      expect(() => EdgeTts.parseAudioFrame(Uint8List.fromList([0])), throwsFormatException);
      expect(
        () => EdgeTts.parseAudioFrame(_makeBinaryFrame('Path:other\r\n', [1, 2])),
        throwsFormatException,
      );
      expect(
        () => EdgeTts.parseAudioFrame(_makeBinaryFrame('Path:audio\r\n', [1, 2])),
        throwsFormatException,
      );
      expect(
        () => EdgeTts.parseAudioFrame(_makeBinaryFrame('Content-Type:audio/mpeg\r\nPath:audio\r\n', const [])),
        throwsFormatException,
      );
    });

    test('splitEscapedUtf8 不切斷多位元組 UTF-8 字元與 XML 實體', () {
      expect(EdgeTts.splitEscapedUtf8('中文字', maxBytes: 4), ['中', '文', '字']);
      expect(EdgeTts.splitEscapedUtf8('ab&amp;cd', maxBytes: 5), ['ab', '&amp;', 'cd']);
      expect(EdgeTts.splitEscapedUtf8('hello world', maxBytes: 7), ['hello', 'world']);
    });
  });

  group('EdgeTts 網路層', () {
    tearDown(() {
      EdgeDrm.resetClockSkew();
      AnalyzeUrl.client = http.Client();
    });

    test('voices() 帶驗證參數、過濾中文並在 403 時依 Date 標頭校時重試', () async {
      EdgeDrm.clockSkewSeconds = -600;
      var attempts = 0;
      late http.Request lastReq;
      AnalyzeUrl.client = MockClient((r) async {
        attempts++;
        lastReq = r;
        if (attempts == 1) {
          return http.Response(
            '',
            403,
            headers: {'Date': HttpDate.format(DateTime.now().toUtc())},
          );
        }
        return http.Response.bytes(
          utf8.encode(jsonEncode([
            {'ShortName': 'zh-TW-HsiaoChenNeural', 'Locale': 'zh-TW', 'Gender': 'Female'},
            {'ShortName': 'zh-CN-liaoning-XiaobeiNeural', 'Locale': 'zh-CN-liaoning', 'Gender': 'Female'},
            {'ShortName': 'en-US-AvaNeural', 'Locale': 'en-US', 'Gender': 'Female'},
          ])),
          200,
        );
      });

      final voices = await EdgeTts.voices();
      expect(attempts, 2);
      expect(EdgeDrm.clockSkewSeconds.abs(), lessThan(5));
      expect(lastReq.url.queryParameters['Sec-MS-GEC-Version'], EdgeTts.secMsGecVersion);
      expect(
        RegExp(r'^[0-9A-F]{16}-[0-9A-F]{64}$').hasMatch(lastReq.url.queryParameters['Sec-MS-GEC'] ?? ''),
        isTrue,
      );
      expect(RegExp(r'^muid=[0-9A-F]{32};$').hasMatch(lastReq.headers['Cookie'] ?? ''), isTrue);
      expect(voices.map((v) => v.shortName), ['zh-TW-HsiaoChenNeural', 'zh-CN-liaoning-XiaobeiNeural']);
      expect(voices.first.localName, '曉臻');
      expect(voices.last.localName, '曉北');
    });

    test('synthesize() 完整 WebSocket 握手、組裝 MP3 與 403 校時重試', () => HttpOverrides.runWithHttpOverrides(() async {
      AnalyzeUrl.client = http.Client();
      EdgeDrm.clockSkewSeconds = -600;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      var wsAttempts = 0;
      final receivedTexts = <String>[];
      String? seenOrigin;
      String? seenCookie;
      String? seenSecVersion;
      List<String>? seenUserAgents;
      List<String>? seenCacheControls;
      List<String>? seenAcceptEncodings;

      server.listen((req) async {
        if (req.uri.path == '/sync') {
          req.response.statusCode = 403;
          req.response.headers.set(HttpHeaders.dateHeader, HttpDate.format(DateTime.now().toUtc()));
          await req.response.close();
          return;
        }
        wsAttempts++;
        if (wsAttempts == 1) {
          req.response.statusCode = 403;
          await req.response.close();
          return;
        }
        seenOrigin = req.headers.value('origin');
        seenCookie = req.headers.value('cookie');
        seenSecVersion = req.uri.queryParameters['Sec-MS-GEC-Version'];
        seenUserAgents = req.headers[HttpHeaders.userAgentHeader];
        seenCacheControls = req.headers[HttpHeaders.cacheControlHeader];
        seenAcceptEncodings = req.headers[HttpHeaders.acceptEncodingHeader];
        final ws = await WebSocketTransformer.upgrade(req);
        ws.listen((msg) {
          if (msg is String) {
            receivedTexts.add(msg);
            if (msg.contains('Path:ssml')) {
              ws.add(_makeBinaryFrame('X-RequestId:1\r\nContent-Type:audio/mpeg\r\nPath:audio\r\n', [0x49, 0x44, 0x33]));
              ws.add(_makeBinaryFrame('X-RequestId:1\r\nContent-Type:audio/mpeg\r\nPath:audio\r\n', [0x01, 0x02]));
              ws.add(_makeBinaryFrame('X-RequestId:1\r\nPath:audio\r\n', const []));
              ws.add('X-RequestId:1\r\nContent-Type:application/json\r\nPath:turn.end\r\n\r\n{}');
            }
          }
        });
      });

      final mp3 = await EdgeTts.synthesize(
        '你好，世界',
        'zh-TW-HsiaoChenNeural',
        speed: 1.2,
        pitch: 1.0,
        wsBaseUri: Uri.parse('ws://127.0.0.1:${server.port}/edge/v1?TrustedClientToken=${EdgeTts.trustedClientToken}'),
        timeSyncUri: Uri.parse('http://127.0.0.1:${server.port}/sync'),
      );

      expect(wsAttempts, 2);
      expect(EdgeDrm.clockSkewSeconds.abs(), lessThan(5));
      expect(seenOrigin, EdgeTts.wssHeaders['Origin']);
      expect(RegExp(r'^muid=[0-9A-F]{32};$').hasMatch(seenCookie ?? ''), isTrue);
      expect(seenSecVersion, EdgeTts.secMsGecVersion);
      expect(seenUserAgents, [EdgeTts.userAgent]);
      expect(seenCacheControls, ['no-cache']);
      expect(seenAcceptEncodings, ['gzip']);
      expect(receivedTexts.any((m) => m.contains('Path:speech.config')), isTrue);
      expect(receivedTexts.any((m) => m.contains('你好，世界') && m.contains("rate='+20%'")), isTrue);
      expect(mp3, [0x49, 0x44, 0x33, 0x01, 0x02]);
    }, _DirectHttpOverrides()));

    test('synthesize() 未收音訊前斷線會重試；部分音訊中斷或無音訊則拋錯', () => HttpOverrides.runWithHttpOverrides(() async {
      AnalyzeUrl.client = http.Client();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      var mode = 'retry_then_ok';
      var attempts = 0;

      server.listen((req) async {
        attempts++;
        final ws = await WebSocketTransformer.upgrade(req);
        ws.listen((msg) {
          if (msg is String && msg.contains('Path:ssml')) {
            if (mode == 'retry_then_ok') {
              if (attempts == 1) {
                ws.close();
                return;
              }
              ws.add(_makeBinaryFrame('Content-Type:audio/mpeg\r\nPath:audio\r\n', [0xAA, 0xBB]));
              ws.add('Path:turn.end\r\n\r\n{}');
            } else if (mode == 'partial_cut') {
              ws.add(_makeBinaryFrame('Content-Type:audio/mpeg\r\nPath:audio\r\n', [0xAA]));
              ws.close();
            } else if (mode == 'empty_audio') {
              ws.add('Path:turn.end\r\n\r\n{}');
            }
          }
        });
      });

      final wsUri = Uri.parse('ws://127.0.0.1:${server.port}/edge/v1');

      final ok = await EdgeTts.synthesize(
        '重試測試',
        'zh-CN-XiaoxiaoNeural',
        wsBaseUri: wsUri,
        retryDelay: const Duration(milliseconds: 10),
      );
      expect(attempts, 2);
      expect(ok, [0xAA, 0xBB]);

      mode = 'partial_cut';
      attempts = 0;
      await expectLater(
        EdgeTts.synthesize('中斷測試', 'zh-CN-XiaoxiaoNeural', wsBaseUri: wsUri, retryDelay: const Duration(milliseconds: 10)),
        throwsA(predicate((e) => '$e'.contains('不完整'))),
      );
      expect(attempts, 1);

      mode = 'empty_audio';
      await expectLater(
        EdgeTts.synthesize('無音訊測試', 'zh-CN-XiaoxiaoNeural', wsBaseUri: wsUri),
        throwsA(predicate((e) => '$e'.contains('沒有回傳任何音訊'))),
      );
    }, _DirectHttpOverrides()));
  });

  group('EdgeSpeaker 與介面整合', () {
    test('ReaderSpeaker.create() 對 edge: 前綴建立 EdgeSpeaker', () async {
      SharedPreferences.setMockInitialValues({});
      await AppStore.instance.load();
      await AppStore.instance.set('ttsVoice', 'edge:zh-TW-HsiaoChenNeural');
      final prevFactory = ClipSpeaker.playerFactory;
      ClipSpeaker.playerFactory = _DummyClipPlayer.new;
      addTearDown(() => ClipSpeaker.playerFactory = prevFactory);

      final sp = ReaderSpeaker.create();
      expect(sp, isA<EdgeSpeaker>());
      expect((sp as EdgeSpeaker).voice, 'zh-TW-HsiaoChenNeural');
      sp.dispose();
    });

    testWidgets('TtsVoicesPage 顯示免金鑰 Edge 區塊與使用中的 Edge 聲音', (tester) async {
      PathProviderPlatform.instance = _FakePaths();
      SharedPreferences.setMockInitialValues({});
      await AppStore.instance.load();
      await AppStore.instance.set('ttsVoice', 'edge:zh-TW-HsiaoChenNeural');

      await tester.pumpWidget(const MaterialApp(home: TtsVoicesPage()));
      await tester.pump();

      expect(find.text('微軟 Edge 語音（免金鑰）'), findsOneWidget);
      expect(find.text('選擇 Edge 聲音'), findsOneWidget);
      expect(find.text('Edge 曉臻（台灣）'), findsOneWidget);
    });
  });
}
