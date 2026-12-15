// 微軟 Edge 線上神經語音（移植自 rany2/edge-tts v7.3+ 協定，含 Sec-MS-GEC v2 驗證）。
// 免 Azure 金鑰；屬非官方介面，微軟若調整握手驗證可能需要更新。

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../engine/analyze_url.dart';
import 'azure_tts.dart';

const int _winEpoch = 11644473600;
const int _u32Mask = 0xFFFFFFFF;

const List<int> _sha256Initial = [
  0x6A09E667,
  0xBB67AE85,
  0x3C6EF372,
  0xA54FF53A,
  0x510E527F,
  0x9B05688C,
  0x1F83D9AB,
  0x5BE0CD19,
];

const List<int> _sha256State = [
  0xFD9FBEA2,
  0x91243CE7,
  0xBE499094,
  0xCD2E1E0A,
  0x6C006F49,
  0x04BD35AB,
  0xFEB0A7E4,
  0x03EFFBD2,
];

const List<int> _sha256Schedule = [
  0xEB24BF9E,
  0x1558691F,
  0xA0C09EE2,
  0x0CFA32BA,
  0xA622EE8C,
  0xD1DD9491,
  0xC0DD25A0,
  0xF9E70AB6,
  0xF0C31573,
  0x7058CE4E,
  0x7188E606,
  0x00E5AB33,
  0xD258B060,
  0x72766564,
];

const List<int> _sha256RoundConstants = [
  0x428A2F98, 0x71374491, 0xB5C0FBCF, 0xE9B5DBA5,
  0x3956C25B, 0x59F111F1, 0x923F82A4, 0xAB1C5ED5,
  0xD807AA98, 0x12835B01, 0x243185BE, 0x550C7DC3,
  0x72BE5D74, 0x80DEB1FE, 0x9BDC06A7, 0xC19BF174,
  0xE49B69C1, 0xEFBE4786, 0x0FC19DC6, 0x240CA1CC,
  0x2DE92C6F, 0x4A7484AA, 0x5CB0A9DC, 0x76F988DA,
  0x983E5152, 0xA831C66D, 0xB00327C8, 0xBF597FC7,
  0xC6E00BF3, 0xD5A79147, 0x06CA6351, 0x14292967,
  0x27B70A85, 0x2E1B2138, 0x4D2C6DFC, 0x53380D13,
  0x650A7354, 0x766A0ABB, 0x81C2C92E, 0x92722C85,
  0xA2BFE8A1, 0xA81A664B, 0xC24B8B70, 0xC76C51A3,
  0xD192E819, 0xD6990624, 0xF40E3585, 0x106AA070,
  0x19A4C116, 0x1E376C08, 0x2748774C, 0x34B0BCB5,
  0x391C0CB3, 0x4ED8AA4A, 0x5B9CCA4F, 0x682E6FF3,
  0x748F82EE, 0x78A5636F, 0x84C87814, 0x8CC70208,
  0x90BEFFFA, 0xA4506CEB, 0xBEF9A3F7, 0xC67178F2,
];

const int _sha256Adjustment = 0xC9DC06A7;
const int _sha256Sigma0Adjustment = 0x059C0B80;
const int _sha256Sigma1Adjustment = 0x000B92C0;

const List<(int, int)> _cs64Coefficients = [
  (0xE82E91B1, 0xB32700D0),
  (0x44DE24C6, 0x88DFF51D),
  (0x3BEB65BC, 0x29514038),
  (0xC89C5933, 0xB328CBDF),
  (0x8D1EC211, 0xD405B4D5),
  (0x314EF5D5, 0x26E55F3C),
  (0xE92491B1, 0x607801C6),
  (0xF0A5B9D5, 0x82B2C1FB),
  (0x06064CF3, 0xFA51A3DA),
  (0xDA79FA60, 0x207CC464),
  (0xBED20560, 0x3C3C74F3),
  (0x89F9C9F8, 0xD2D14B61),
  (0x35FA38C6, 0xBB04A2C1),
  (0xCB49E3C6, 0xC5626167),
];

const int _cs64Factor = 0x82893933;
const int _cs64Adjustment0 = 0xF2F90B1A;
const int _cs64Adjustment1 = 0x0B1A0000;

int _rotr32(int value, int shift) => ((value >> shift) | (value << (32 - shift))) & _u32Mask;

int _rol16(int value) {
  final v = value & _u32Mask;
  return ((v << 16) | (v >> 16)) & _u32Mask;
}

int _sigma0(int value) => (_rotr32(value, 7) ^ _rotr32(value, 18) ^ (value >> 3)) & _u32Mask;

int _sigma1(int value) => (_rotr32(value, 17) ^ _rotr32(value, 19) ^ (value >> 10)) & _u32Mask;

List<int> _wordsLe4Even(Uint8List data) {
  final padLen = (4 - (data.length % 4)) % 4;
  final total = data.length + padLen;
  if (total == 0) return const [];
  final buf = Uint8List(total)..setRange(0, data.length, data);
  final bd = ByteData.sublistView(buf);
  final words = <int>[
    for (var i = 0; i < total; i += 4) bd.getUint32(i, Endian.little),
  ];
  if (words.length.isOdd) words.add(0);
  return words;
}

List<int> _sha256Rounds(List<int> state, List<int> words, {int firstRound = 0}) {
  var a = state[0], b = state[1], c = state[2], d = state[3];
  var e = state[4], f = state[5], g = state[6], h = state[7];
  for (var i = firstRound; i < 64; i++) {
    final k = (firstRound == 14 && i == 14) ? _sha256Adjustment : _sha256RoundConstants[i];
    final s1 = _rotr32(e, 6) ^ _rotr32(e, 11) ^ _rotr32(e, 25);
    final ch = g ^ (e & (f ^ g));
    final t1 = (h + s1 + ch + k + words[i]) & _u32Mask;
    final s0 = _rotr32(a, 2) ^ _rotr32(a, 13) ^ _rotr32(a, 22);
    final maj = (a & b) | (c & (a | b));
    final t2 = (s0 + maj) & _u32Mask;
    h = g;
    g = f;
    f = e;
    e = (d + t1) & _u32Mask;
    d = c;
    c = b;
    b = a;
    a = (t1 + t2) & _u32Mask;
  }
  return [a, b, c, d, e, f, g, h];
}

void _expandSha256Schedule(List<int> words, {int firstWord = 16}) {
  for (var i = firstWord; i < 64; i++) {
    words.add((_sigma1(words[i - 2]) + words[i - 7] + _sigma0(words[i - 15]) + words[i - 16]) & _u32Mask);
  }
}

List<int> _sha256Init(Uint8List prefix7) {
  final words = List<int>.filled(14, 0, growable: true);
  words.add((prefix7[0] << 16) | (prefix7[1] << 8) | prefix7[2]);
  words.add((prefix7[3] << 24) | (prefix7[4] << 16) | (prefix7[5] << 8) | prefix7[6]);
  for (var i = 16; i < 30; i++) {
    var value = _sha256Schedule[i - 16];
    if (i - 2 >= 14) {
      final s1 = _sigma1(words[i - 2]);
      value += (i == 16) ? (s1 ^ _sha256Sigma1Adjustment) : s1;
    }
    if (i - 7 >= 14) {
      value += words[i - 7];
    }
    if (i - 15 >= 14) {
      final s0 = _sigma0(words[i - 15]);
      value += (i == 29) ? (s0 ^ _sha256Sigma0Adjustment) : s0;
    }
    words.add(value & _u32Mask);
  }
  words.add(
    (_sigma1(words[28]) +
            words[23] +
            _sigma0(words[15]) +
            words[14] +
            _sha256Adjustment -
            _sha256RoundConstants[14]) &
        _u32Mask,
  );
  _expandSha256Schedule(words, firstWord: 31);
  final working = _sha256Rounds(_sha256State, words, firstRound: 14);
  return [for (var i = 0; i < 8; i++) (_sha256Initial[i] + working[i]) & _u32Mask];
}

Uint8List _sha256Digest(Uint8List data) {
  if (data.length < 7) {
    throw ArgumentError('Token salt must contain at least seven bytes');
  }
  final length = 57 + data.length;
  final zeroPadLen = ((55 - length) % 64 + 64) % 64;
  final tailLen = data.length - 7;
  final padded = Uint8List(tailLen + 1 + zeroPadLen + 8);
  padded.setRange(0, tailLen, data, 7);
  padded[tailLen] = 0x80;
  final bitLen = length * 8;
  final tailBd = ByteData.sublistView(padded);
  tailBd.setUint32(padded.length - 8, (bitLen >> 32) & _u32Mask, Endian.big);
  tailBd.setUint32(padded.length - 4, bitLen & _u32Mask, Endian.big);

  var state = _sha256Init(Uint8List.sublistView(data, 0, 7));
  for (var offset = 0; offset < padded.length; offset += 64) {
    final words = <int>[
      for (var j = 0; j < 16; j++) tailBd.getUint32(offset + j * 4, Endian.big),
    ];
    _expandSha256Schedule(words);
    final working = _sha256Rounds(state, words);
    state = [for (var i = 0; i < 8; i++) (state[i] + working[i]) & _u32Mask];
  }

  final out = Uint8List(32);
  final outBd = ByteData.sublistView(out);
  for (var i = 0; i < 8; i++) {
    outBd.setUint32(i * 4, state[i], Endian.big);
  }
  return out;
}

(int, int) _cs64Digest(Uint8List data, Uint8List digest) {
  final digestBd = ByteData.sublistView(digest);
  final keyA = digestBd.getUint32(0, Endian.little) | 1;
  final keyB = digestBd.getUint32(4, Endian.little) | 1;
  final factors = [(keyA * _cs64Factor) & _u32Mask, (keyB * _cs64Factor) & _u32Mask];

  final terms = <int>[
    for (var i = 0; i < _cs64Coefficients.length; i++)
      (_cs64Coefficients[i].$1 * factors[i % 2]) & _u32Mask,
  ];
  final offsets = <int>[
    for (final pair in _cs64Coefficients) pair.$2,
  ];

  final prefixed = Uint8List(data.length + 1)..setRange(1, data.length + 1, data);
  final words = _wordsLe4Even(prefixed);
  for (var i = 0; i < words.length; i++) {
    final word = words[i];
    var term = (word * (i.isEven ? keyA : keyB)) & _u32Mask;
    var offset = (_rol16(word) * (i.isEven ? 0xEF0569FB : 0xC31713DB)) & _u32Mask;
    if (i == 0) {
      term = (term + ((_cs64Adjustment0 * factors[0]) & _u32Mask)) & _u32Mask;
      offset = (offset + _cs64Adjustment1) & _u32Mask;
    }
    terms.add(term);
    offsets.add(offset);
  }

  var swapAcc = 0, swapLast = 0, state = 0, acc = 0;
  for (var i = 0; i < terms.length; i += 2) {
    final x = terms[i], y = terms[i + 1];
    var t = _rol16((offsets[i] + x) & _u32Mask);
    var q = (t * 0x76F50F34) & _u32Mask;
    swapAcc = (swapAcc + ((_rol16(q) * 0xC3EFEA97 + q) & _u32Mask)) & _u32Mask;
    t = _rol16((offsets[i + 1] + y) & _u32Mask);
    q = (t * 0x1881CE3C) & _u32Mask;
    swapLast = (_rol16(q) * 0x35BD1EC9 + q) & _u32Mask;
    swapAcc = (swapAcc + swapLast) & _u32Mask;

    state = (state * keyA + x) & _u32Mask;
    state = (_rol16(state) * 0xCF98B111) & _u32Mask;
    state = (_rol16(state) * 0x87085B9F) & _u32Mask;
    state = (_rol16(state) * 0x12CEB96D) & _u32Mask;
    state = (_rol16(state) * 0x257E1D83) & _u32Mask;
    acc = (acc + state) & _u32Mask;
    t = (state * keyB + y) & _u32Mask;
    t = (_rol16(t) * 0xA27416F5) & _u32Mask;
    t = (_rol16(t) * 0xD38396FF) & _u32Mask;
    state = (_rol16((_rol16(t) * 0x7C932B89) & _u32Mask) * 0xBFA49F69) & _u32Mask;
    acc = (acc + state) & _u32Mask;
  }
  return ((swapLast ^ state) & _u32Mask, (swapAcc ^ acc) & _u32Mask);
}

String _hexUpper(Uint8List bytes) {
  final sb = StringBuffer();
  for (final b in bytes) {
    sb.write(b.toRadixString(16).padLeft(2, '0'));
  }
  return sb.toString().toUpperCase();
}

/// Edge TTS DRM 與時鐘偏差校正（對應 rany2/edge-tts 的 drm.py）。
class EdgeDrm {
  static double clockSkewSeconds = 0.0;
  static final Random _rng = Random.secure();

  static void adjClockSkewSeconds(double seconds) {
    clockSkewSeconds += seconds;
  }

  static void resetClockSkew() {
    clockSkewSeconds = 0.0;
  }

  static double getUnixTimestamp() =>
      DateTime.now().toUtc().millisecondsSinceEpoch / 1000.0 + clockSkewSeconds;

  /// 解析 RFC 2616 HTTP Date 標頭為 Unix 秒數；格式無效回傳 null。
  static double? parseRfc2616Date(String date) {
    final trimmed = date.trim();
    if (trimmed.isEmpty) return null;
    try {
      return HttpDate.parse(trimmed).toUtc().millisecondsSinceEpoch / 1000.0;
    } catch (_) {
      return null;
    }
  }

  /// 依伺服器回應的 Date 標頭校正時鐘偏差，成功回傳 true。
  static bool adjustFromDateHeader(String? dateHeader) {
    if (dateHeader == null) return false;
    final serverSeconds = parseRfc2616Date(dateHeader);
    if (serverSeconds == null) return false;
    final clientSeconds = getUnixTimestamp();
    adjClockSkewSeconds(serverSeconds - clientSeconds);
    return true;
  }

  /// 產生 Sec-MS-GEC v2 權杖（格式：`<16 hex>-<64 hex>`）。
  static String generateSecMsGecV2([double? unixTimestamp]) {
    final ts = unixTimestamp ?? getUnixTimestamp();
    var ticks = ts.floor() + _winEpoch;
    ticks -= ticks % 300;
    final ticks100ns = ticks * 10000000;
    final data = Uint8List.fromList(ascii.encode('$ticks100ns${EdgeTts.trustedClientToken}'));
    final sha256 = _sha256Digest(data);
    final (w0, w1) = _cs64Digest(data, sha256);
    final cs64Bytes = Uint8List(8);
    final cs64Bd = ByteData.sublistView(cs64Bytes);
    cs64Bd.setUint32(0, w0, Endian.little);
    cs64Bd.setUint32(4, w1, Endian.little);
    return '${_hexUpper(cs64Bytes)}-${_hexUpper(sha256)}';
  }

  static String generateMuid() {
    final bytes = Uint8List(16);
    for (var i = 0; i < 16; i++) {
      bytes[i] = _rng.nextInt(256);
    }
    return _hexUpper(bytes);
  }

  static Map<String, String> headersWithMuid(Map<String, String> headers) {
    final out = Map<String, String>.from(headers);
    out['Cookie'] = 'muid=${generateMuid()};';
    return out;
  }
}

/// 微軟 Edge 線上朗讀協定工具與合成介面。
class EdgeTts {
  static const baseHost = 'speech.platform.bing.com';
  static const basePath = '/consumer/speech/synthesize/readaloud';
  static const trustedClientToken = '6A5AA1D4EAFF4E9FB37E23D68491D6F4';
  static const chromiumFullVersion = '143.0.3650.75';
  static const chromiumMajorVersion = '143';
  static const secMsGecVersion = '2-$chromiumFullVersion';

  static const String userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36'
      ' (KHTML, like Gecko) Chrome/$chromiumMajorVersion.0.0.0 Safari/537.36'
      ' Edg/$chromiumMajorVersion.0.0.0';

  static const Map<String, String> wssHeaders = {
    'Pragma': 'no-cache',
    'Origin': 'chrome-extension://jdiccldimpdaibmpdkjnbmckianbfold',
    'User-Agent': userAgent,
    'Accept-Language': 'en-US,en;q=0.9',
  };

  static const Map<String, String> voiceHeaders = {
    'Sec-CH-UA':
        '" Not;A Brand";v="99", "Microsoft Edge";v="$chromiumMajorVersion", "Chromium";v="$chromiumMajorVersion"',
    'Sec-CH-UA-Mobile': '?0',
    'Accept': '*/*',
    'Sec-Fetch-Site': 'none',
    'Sec-Fetch-Mode': 'cors',
    'Sec-Fetch-Dest': 'empty',
    'User-Agent': userAgent,
    'Accept-Encoding': 'gzip, deflate',
    'Accept-Language': 'en-US,en;q=0.9',
  };

  static final RegExp _shortVoiceRe =
      RegExp(r'^([a-z]{2,}(?:-[A-Z][a-z]{3})?)-([A-Z]{2,})-(.+Neural)$');

  static final RegExp _fullVoiceRe =
      RegExp(r'^Microsoft Server Speech Text to Speech Voice \(.+,.+\)$');

  /// 將短名稱（例如 `zh-TW-HsiaoChenNeural`、`zh-CN-liaoning-XiaobeiNeural`）
  /// 轉為 Edge 服務要求的完整名稱。
  static String normalizeVoice(String voice) {
    final trimmed = voice.trim();
    final m = _shortVoiceRe.firstMatch(trimmed);
    if (m != null) {
      final lang = m.group(1)!;
      var region = m.group(2)!;
      var name = m.group(3)!;
      final dash = name.indexOf('-');
      if (dash != -1) {
        region = '$region-${name.substring(0, dash)}';
        name = name.substring(dash + 1);
      }
      return 'Microsoft Server Speech Text to Speech Voice ($lang-$region, $name)';
    }
    if (_fullVoiceRe.hasMatch(trimmed)) return trimmed;
    throw ArgumentError('無效的 Edge 語音名稱：$voice');
  }

  /// 移除 Edge 服務不支援的控制字元（0..8, 11..12, 14..31），替換為空白。
  static String cleanText(String text) {
    final sb = StringBuffer();
    for (var i = 0; i < text.length; i++) {
      final code = text.codeUnitAt(i);
      if ((code >= 0 && code <= 8) || (code >= 11 && code <= 12) || (code >= 14 && code <= 31)) {
        sb.write(' ');
      } else {
        sb.writeCharCode(code);
      }
    }
    return sb.toString();
  }

  static String _escapeXml(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');

  static String _formatRate(double speed) {
    final v = ((speed.clamp(0.5, 2.5) - 1.0) * 100).round();
    return '${v >= 0 ? '+' : ''}$v%';
  }

  static String _formatPitchHz(double pitch) {
    final v = ((pitch.clamp(0.5, 1.5) - 1.0) * 50).round();
    return '${v >= 0 ? '+' : ''}${v}Hz';
  }

  /// 產生 Edge WebSocket 用的 SSML 內容（語速為 `%`，音調為 `Hz`）。
  static String ssml(String text, String voice, {double speed = 1.0, double pitch = 1.0}) {
    final fullVoice = normalizeVoice(voice);
    final escaped = _escapeXml(cleanText(text));
    return _buildSsmlFromEscaped(escaped, fullVoice, speed: speed, pitch: pitch);
  }

  static String _buildSsmlFromEscaped(
    String escaped,
    String fullVoice, {
    double speed = 1.0,
    double pitch = 1.0,
  }) =>
      "<speak version='1.0' xmlns='http://www.w3.org/2001/10/synthesis' xml:lang='en-US'>"
      "<voice name='$fullVoice'>"
      "<prosody pitch='${_formatPitchHz(pitch)}' rate='${_formatRate(speed)}' volume='+0%'>"
      '$escaped'
      '</prosody></voice></speak>';

  /// 依 UTF-8 位元組上限切分已 XML 跳脫的文字，不切斷多位元組字元與 XML 實體（如 `&amp;`）。
  static List<String> splitEscapedUtf8(String escaped, {int maxBytes = 4096}) {
    if (maxBytes <= 0) throw ArgumentError('maxBytes must be positive');
    var remaining = Uint8List.fromList(utf8.encode(escaped));
    final chunks = <String>[];
    while (remaining.length > maxBytes) {
      var splitAt = -1;
      for (var i = maxBytes - 1; i >= 0; i--) {
        if (remaining[i] == 0x0A) {
          splitAt = i;
          break;
        }
      }
      if (splitAt < 0) {
        for (var i = maxBytes - 1; i >= 0; i--) {
          if (remaining[i] == 0x20) {
            splitAt = i;
            break;
          }
        }
      }
      if (splitAt < 0) {
        splitAt = maxBytes;
        while (splitAt > 0 && (remaining[splitAt] & 0xC0) == 0x80) {
          splitAt--;
        }
      }
      while (splitAt > 0) {
        var amp = -1;
        for (var i = splitAt - 1; i >= 0; i--) {
          if (remaining[i] == 0x26) {
            amp = i;
            break;
          }
          if (remaining[i] == 0x3B) {
            break;
          }
        }
        if (amp < 0) break;
        splitAt = amp;
      }
      if (splitAt <= 0) {
        if (remaining[0] == 0x20 || remaining[0] == 0x0A || remaining[0] == 0x0D || remaining[0] == 0x09) {
          remaining = Uint8List.sublistView(remaining, 1);
          continue;
        }
        throw ArgumentError('無法在 $maxBytes 位元組內安全切分文字');
      }
      final chunk = utf8.decode(Uint8List.sublistView(remaining, 0, splitAt)).trim();
      if (chunk.isNotEmpty) chunks.add(chunk);
      remaining = Uint8List.sublistView(remaining, splitAt);
    }
    final tail = utf8.decode(remaining).trim();
    if (tail.isNotEmpty) chunks.add(tail);
    return chunks;
  }

  /// 解析 WebSocket 二進位音訊幀：
  /// 回傳 MP3 位元組；若為結尾無資料幀（無 Content-Type 且空資料）則回傳 null。
  static Uint8List? parseAudioFrame(Uint8List frame) {
    if (frame.length < 2) {
      throw const FormatException('二進位音訊幀長度不足');
    }
    final headerLen = (frame[0] << 8) | frame[1];
    if (2 + headerLen > frame.length) {
      throw const FormatException('二進位音訊幀標頭長度超出資料範圍');
    }
    final headerStr = utf8.decode(Uint8List.sublistView(frame, 2, 2 + headerLen), allowMalformed: true);
    final headers = <String, String>{};
    for (final line in headerStr.split('\r\n')) {
      final sep = line.indexOf(':');
      if (sep <= 0) continue;
      headers[line.substring(0, sep).trim()] = line.substring(sep + 1).trim();
    }
    if (headers['Path'] != 'audio') {
      throw FormatException('非預期的二進位幀 Path：${headers['Path']}');
    }
    final contentType = headers['Content-Type'];
    final payload = Uint8List.sublistView(frame, 2 + headerLen);
    if (contentType == null) {
      if (payload.isEmpty) return null;
      throw const FormatException('二進位幀缺少 Content-Type 但包含資料');
    }
    if (contentType != 'audio/mpeg') {
      throw FormatException('非預期的音訊格式：$contentType');
    }
    if (payload.isEmpty) {
      throw const FormatException('二進位音訊幀缺少音訊資料');
    }
    return payload;
  }

  static final Uri _defaultWssUri =
      Uri.parse('wss://$baseHost:443$basePath/edge/v1?TrustedClientToken=$trustedClientToken');

  static final Uri _defaultVoiceListUri =
      Uri.parse('https://$baseHost$basePath/voices/list?trustedclienttoken=$trustedClientToken');

  /// 內建 14 個常用中文 Edge 神經語音（無網路或清單載入前也能直接選）
  static final List<AzureVoice> builtinVoices = [
    AzureVoice('zh-CN-XiaoxiaoNeural', '曉曉', 'zh-CN', 'Female', const []),
    AzureVoice('zh-CN-XiaoyiNeural', '曉伊', 'zh-CN', 'Female', const []),
    AzureVoice('zh-CN-YunjianNeural', '雲健', 'zh-CN', 'Male', const []),
    AzureVoice('zh-CN-YunxiNeural', '雲希', 'zh-CN', 'Male', const []),
    AzureVoice('zh-CN-YunxiaNeural', '雲夏', 'zh-CN', 'Male', const []),
    AzureVoice('zh-CN-YunyangNeural', '雲揚', 'zh-CN', 'Male', const []),
    AzureVoice('zh-CN-liaoning-XiaobeiNeural', '曉北', 'zh-CN-liaoning', 'Female', const []),
    AzureVoice('zh-CN-shaanxi-XiaoniNeural', '曉妮', 'zh-CN-shaanxi', 'Female', const []),
    AzureVoice('zh-HK-HiuGaaiNeural', '曉佳', 'zh-HK', 'Female', const []),
    AzureVoice('zh-HK-HiuMaanNeural', '曉曼', 'zh-HK', 'Female', const []),
    AzureVoice('zh-HK-WanLungNeural', '雲龍', 'zh-HK', 'Male', const []),
    AzureVoice('zh-TW-HsiaoChenNeural', '曉臻', 'zh-TW', 'Female', const []),
    AzureVoice('zh-TW-HsiaoYuNeural', '曉雨', 'zh-TW', 'Female', const []),
    AzureVoice('zh-TW-YunJheNeural', '雲哲', 'zh-TW', 'Male', const []),
  ];

  static const Map<String, String> _localNames = {
    'zh-CN-XiaoxiaoNeural': '曉曉',
    'zh-CN-XiaoyiNeural': '曉伊',
    'zh-CN-YunxiNeural': '雲希',
    'zh-CN-YunjianNeural': '雲健',
    'zh-CN-YunyangNeural': '雲揚',
    'zh-CN-YunxiaNeural': '雲夏',
    'zh-CN-liaoning-XiaobeiNeural': '曉北',
    'zh-CN-shaanxi-XiaoniNeural': '曉妮',
    'zh-TW-HsiaoChenNeural': '曉臻',
    'zh-TW-HsiaoYuNeural': '曉雨',
    'zh-TW-YunJheNeural': '雲哲',
    'zh-HK-HiuMaanNeural': '曉曼',
    'zh-HK-HiuGaaiNeural': '曉佳',
    'zh-HK-WanLungNeural': '雲龍',
  };

  static const List<String> _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  static const List<String> _months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];

  static String _dateToString([DateTime? now]) {
    final t = (now ?? DateTime.now()).toUtc();
    String p2(int n) => n.toString().padLeft(2, '0');
    return '${_weekdays[t.weekday - 1]} ${_months[t.month - 1]} ${p2(t.day)} ${t.year} '
        '${p2(t.hour)}:${p2(t.minute)}:${p2(t.second)} GMT+0000 (Coordinated Universal Time)';
  }

  static String _connectId() => EdgeDrm.generateMuid().toLowerCase();

  static Uri _withSecParams(Uri base, {String? connectionId}) => base.replace(
        queryParameters: {
          ...base.queryParameters,
          if (connectionId != null) 'ConnectionId': connectionId,
          'Sec-MS-GEC': EdgeDrm.generateSecMsGecV2(),
          'Sec-MS-GEC-Version': secMsGecVersion,
        },
      );

  static String? _parseTextPath(String msg) {
    final sep = msg.indexOf('\r\n\r\n');
    final headerPart = sep == -1 ? msg : msg.substring(0, sep);
    for (final line in headerPart.split('\r\n')) {
      final idx = line.indexOf(':');
      if (idx <= 0) continue;
      if (line.substring(0, idx).trim() == 'Path') {
        return line.substring(idx + 1).trim();
      }
    }
    return null;
  }

  static String _friendlyName(Map j) {
    final shortName = '${j['ShortName'] ?? ''}';
    final mapped = _localNames[shortName];
    if (mapped != null) return mapped;
    final raw = j['LocalName'] ?? j['DisplayName'];
    if (raw != null && '$raw'.trim().isNotEmpty) return '$raw';
    final parts = shortName.split('-');
    if (parts.length >= 3) {
      return parts.last.replaceFirst(RegExp(r'Neural$'), '');
    }
    return shortName;
  }

  static Exception _httpError(int code, String body) => Exception(switch (code) {
        403 => 'Edge 語音驗證被拒絕（HTTP 403，可能是系統時間偏差或微軟改版）',
        429 => 'Edge 語音請求過於頻繁，請稍後再試（HTTP 429）',
        _ => 'Edge 語音服務錯誤（HTTP $code）${body.length > 120 ? body.substring(0, 120) : body}',
      });

  static String? _headerIgnoreCase(Map<String, String> headers, String name) {
    final target = name.toLowerCase();
    for (final e in headers.entries) {
      if (e.key.toLowerCase() == target) return e.value;
    }
    return null;
  }

  static Future<bool> _syncClockSkew(Uri syncUri) async {
    try {
      final resp = await AnalyzeUrl.client
          .get(
            _withSecParams(syncUri),
            headers: EdgeDrm.headersWithMuid(voiceHeaders),
          )
          .timeout(const Duration(seconds: 10));
      return EdgeDrm.adjustFromDateHeader(_headerIgnoreCase(resp.headers, 'date'));
    } catch (_) {
      return false;
    }
  }

  /// 取得微軟 Edge 可用的中文語音清單。
  static Future<List<AzureVoice>> voices({Uri? endpoint}) async {
    final base = endpoint ?? _defaultVoiceListUri;
    var drmRetried = false;
    while (true) {
      final resp = await AnalyzeUrl.client
          .get(
            _withSecParams(base),
            headers: EdgeDrm.headersWithMuid(voiceHeaders),
          )
          .timeout(const Duration(seconds: 20));
      if (resp.statusCode == 403 && !drmRetried) {
        drmRetried = true;
        if (EdgeDrm.adjustFromDateHeader(_headerIgnoreCase(resp.headers, 'date'))) continue;
      }
      if (resp.statusCode != 200) {
        throw _httpError(resp.statusCode, resp.body);
      }
      final list = (jsonDecode(utf8.decode(resp.bodyBytes)) as List)
          .whereType<Map>()
          .where((j) {
            final loc = '${j['Locale'] ?? ''}';
            return loc.startsWith('zh') || loc.startsWith('wuu') || loc.startsWith('yue');
          })
          .map((j) => AzureVoice(
                '${j['ShortName']}',
                _friendlyName(j),
                '${j['Locale']}',
                '${j['Gender'] ?? 'Female'}',
                const [],
              ))
          .toList();
      return list;
    }
  }

  /// 透過 Edge WebSocket 合成語音，回傳 MP3 位元組。
  /// 長文會自動依 4096 位元組安全分段合成並合併。
  static Future<Uint8List> synthesize(
    String text,
    String voice, {
    double speed = 1.0,
    double pitch = 1.0,
    Uri? wsBaseUri,
    Uri? timeSyncUri,
    int maxRetries = 2,
    Duration retryDelay = const Duration(milliseconds: 500),
  }) async {
    final fullVoice = normalizeVoice(voice);
    final chunks = splitEscapedUtf8(_escapeXml(cleanText(text)));
    if (chunks.isEmpty) {
      throw Exception('Edge 語音沒有可朗讀的文字');
    }
    final wsBase = wsBaseUri ?? _defaultWssUri;
    final syncBase = timeSyncUri ?? _defaultVoiceListUri;
    final total = BytesBuilder(copy: false);

    for (final escapedChunk in chunks) {
      final ssmlBody = _buildSsmlFromEscaped(escapedChunk, fullVoice, speed: speed, pitch: pitch);
      final part = await _synthesizeChunk(
        ssmlBody,
        wsBase: wsBase,
        syncBase: syncBase,
        maxRetries: maxRetries,
        retryDelay: retryDelay,
      );
      total.add(part);
    }
    return total.takeBytes();
  }

  static Future<Uint8List> _synthesizeChunk(
    String ssmlBody, {
    required Uri wsBase,
    required Uri syncBase,
    required int maxRetries,
    required Duration retryDelay,
  }) async {
    var drmRetried = false;
    var retries = 0;

    while (true) {
      HttpClient? client;
      WebSocket? ws;
      final audio = BytesBuilder(copy: false);
      var turnEnded = false;
      try {
        final connId = _connectId();
        final uri = _withSecParams(wsBase, connectionId: connId);
        // dart:io HttpClient.openUrl 會先加上預設 User-Agent（Dart/x.y (dart:io)）與 Accept-Encoding: gzip，
        // WebSocket.connect 再用 add() 附加 headers，導致送出複合 User-Agent 被微軟回傳 HTTP 403；
        // 清掉預設 userAgent 並省略重複的 Accept-Encoding / Cache-Control 即可送出乾淨的 Edge 標頭。
        client = HttpClient()..userAgent = null;
        ws = await WebSocket.connect(
          uri.toString(),
          headers: EdgeDrm.headersWithMuid(wssHeaders),
          customClient: client,
        ).timeout(const Duration(seconds: 15));

        final ts = _dateToString();
        ws.add(
          'X-Timestamp:$ts\r\n'
          'Content-Type:application/json; charset=utf-8\r\n'
          'Path:speech.config\r\n\r\n'
          '{"context":{"synthesis":{"audio":{"metadataoptions":{'
          '"sentenceBoundaryEnabled":"true","wordBoundaryEnabled":"false"'
          '},'
          '"outputFormat":"audio-24khz-48kbitrate-mono-mp3"'
          '}}}}\r\n',
        );
        ws.add(
          'X-RequestId:${_connectId()}\r\n'
          'Content-Type:application/ssml+xml\r\n'
          'X-Timestamp:${ts}Z\r\n'
          'Path:ssml\r\n\r\n'
          '$ssmlBody',
        );

        await for (final msg in ws.timeout(const Duration(seconds: 30))) {
          if (msg is String) {
            final path = _parseTextPath(msg);
            if (path == 'turn.end') {
              turnEnded = true;
              break;
            }
          } else if (msg is List<int>) {
            final frame = msg is Uint8List ? msg : Uint8List.fromList(msg);
            final chunk = parseAudioFrame(frame);
            if (chunk != null) audio.add(chunk);
          }
        }

        if (!turnEnded) {
          if (audio.isNotEmpty) {
            throw Exception('Edge 語音連線提早中斷，音訊不完整');
          }
          throw const _ClosedBeforeAudioException();
        }
        if (audio.isEmpty) {
          throw Exception('Edge 語音沒有回傳任何音訊（可能是文字無法朗讀或暫時不可用）');
        }
        return audio.takeBytes();
      } on WebSocketException catch (e) {
        if (!drmRetried) {
          drmRetried = true;
          final adjusted = await _syncClockSkew(syncBase);
          if (adjusted) continue;
        }
        throw Exception('Edge 語音連線被拒絕（可能是系統時間偏差或微軟調整了驗證）：$e');
      } on _ClosedBeforeAudioException {
        if (retries < maxRetries) {
          await Future<void>.delayed(retryDelay * (1 << retries));
          retries++;
          continue;
        }
        throw Exception('Edge 語音連線在送出音訊前中斷，請稍後再試');
      } finally {
        try {
          await ws?.close().timeout(const Duration(seconds: 2));
        } catch (_) {}
        client?.close(force: true);
      }
    }
  }
}

class _ClosedBeforeAudioException implements Exception {
  const _ClosedBeforeAudioException();
}
