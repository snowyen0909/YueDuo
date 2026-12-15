import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_flutter/tts/edge_tts.dart';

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
  });
}
