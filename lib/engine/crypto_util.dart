import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hash;
import 'package:pointycastle/export.dart';

/// 對稱加解密（對應 Legado 用的 hutool SymmetricCrypto）。
///
/// transformation 格式同 Java：`AES/CBC/PKCS5Padding`、`DES/ECB/PKCS5Padding`、
/// `DESede/CBC/PKCS7Padding`、`AES/CFB/NoPadding`、`AES/CTR/NoPadding`、`AES/ECB/ZeroPadding`…
class SymmetricCrypto {
  final String algorithm; // AES / DES / DESede
  final String mode; // CBC / ECB / CFB / OFB / CTR
  final String padding; // PKCS5Padding / PKCS7Padding / NoPadding / ZeroPadding / ISO10126Padding
  final Uint8List key;
  final Uint8List? iv;

  SymmetricCrypto(String transformation, List<int> key, [List<int>? iv])
      : algorithm = _part(transformation, 0, 'AES').toUpperCase(),
        mode = _part(transformation, 1, 'ECB').toUpperCase(),
        padding = _part(transformation, 2, 'PKCS5Padding').toUpperCase(),
        key = Uint8List.fromList(key),
        iv = iv == null || iv.isEmpty ? null : Uint8List.fromList(iv);

  static String _part(String t, int i, String d) {
    final p = t.split('/');
    return i < p.length && p[i].trim().isNotEmpty ? p[i].trim() : d;
  }

  BlockCipher _engine() {
    switch (algorithm) {
      case 'DES': // 單 DES = 三把相同金鑰的 3DES
      case 'DESEDE':
      case 'TRIPLEDES':
      case '3DES':
        return DESedeEngine();
      default:
        return AESEngine();
    }
  }

  Uint8List _fixKey(int blockSize) {
    var k = key;
    switch (algorithm) {
      case 'DES':
        final k8 = _fit(k, 8);
        return Uint8List.fromList([...k8, ...k8, ...k8]);
      case 'DESEDE':
      case 'TRIPLEDES':
      case '3DES':
        if (k.length == 16) k = Uint8List.fromList([...k, ...k.sublist(0, 8)]);
        return _fit(k, 24);
      default:
        if (k.length <= 16) return _fit(k, 16);
        if (k.length <= 24) return _fit(k, 24);
        return _fit(k, 32);
    }
  }

  static Uint8List _fit(Uint8List b, int n) {
    if (b.length == n) return b;
    final out = Uint8List(n);
    out.setRange(0, b.length < n ? b.length : n, b);
    return out;
  }

  Uint8List encrypt(List<int> data) => _process(true, Uint8List.fromList(data));
  Uint8List decrypt(List<int> data) => _process(false, Uint8List.fromList(data));

  /// 解密：字串會自動判斷 Hex 或 Base64（與 hutool 相同）。
  String decryptStr(dynamic data, [String charset = 'utf-8']) =>
      utf8.decode(decrypt(decodeInput(data)), allowMalformed: true);

  String encryptBase64(dynamic data) => base64.encode(encrypt(_bytesOf(data)));
  String encryptHex(dynamic data) => hex(encrypt(_bytesOf(data)));

  static List<int> _bytesOf(dynamic data) =>
      data is List ? data.map((e) => (e as num).toInt() & 0xff).toList() : utf8.encode('$data');

  static List<int> decodeInput(dynamic data) {
    if (data is List) return data.map((e) => (e as num).toInt() & 0xff).toList();
    final s = '$data'.trim();
    if (s.length.isEven && RegExp(r'^[0-9a-fA-F]+$').hasMatch(s)) return unhex(s);
    return base64Decode(s);
  }

  Uint8List _process(bool enc, Uint8List data) {
    final engine = _engine();
    final bs = engine.blockSize;
    final k = KeyParameter(_fixKey(bs));
    final ivb = _fit(iv ?? Uint8List(bs), bs);

    // 串流模式：不需要補位
    if (mode == 'CFB' || mode == 'OFB' || mode == 'CTR') {
      return _stream(engine, k, ivb, data, enc);
    }

    var input = data;
    if (enc) input = _pad(input, bs);
    if (input.length % bs != 0) {
      if (enc) throw ArgumentError('資料長度不是區塊大小的倍數');
      input = _fit(input, (input.length ~/ bs + 1) * bs);
    }
    final BlockCipher cipher = mode == 'CBC' ? CBCBlockCipher(engine) : ECBBlockCipher(engine);
    cipher.init(enc, mode == 'CBC' ? ParametersWithIV(k, ivb) : k);
    final out = Uint8List(input.length);
    for (var off = 0; off < input.length; off += bs) {
      cipher.processBlock(input, off, out, off);
    }
    return enc ? out : _unpad(out);
  }

  Uint8List _stream(BlockCipher engine, KeyParameter k, Uint8List iv, Uint8List data, bool enc) {
    final bs = engine.blockSize;
    engine.init(true, k);
    final out = Uint8List(data.length);
    var reg = Uint8List.fromList(iv);
    final ks = Uint8List(bs);
    for (var off = 0; off < data.length; off += bs) {
      engine.processBlock(reg, 0, ks, 0);
      final n = (data.length - off) < bs ? data.length - off : bs;
      for (var i = 0; i < n; i++) {
        out[off + i] = data[off + i] ^ ks[i];
      }
      switch (mode) {
        case 'CFB':
          final c = enc ? out : data;
          reg = Uint8List(bs)..setRange(0, n, c, off);
          if (n < bs) reg.setRange(n, bs, ks, n);
          break;
        case 'OFB':
          reg = Uint8List.fromList(ks);
          break;
        default: // CTR：計數器 +1
          reg = Uint8List.fromList(reg);
          for (var i = bs - 1; i >= 0; i--) {
            reg[i] = (reg[i] + 1) & 0xff;
            if (reg[i] != 0) break;
          }
      }
    }
    return out;
  }

  Uint8List _pad(Uint8List d, int bs) {
    if (padding.startsWith('NOPADDING')) return d;
    final n = bs - d.length % bs;
    if (padding.startsWith('ZERO')) {
      if (d.length % bs == 0) return d;
      return Uint8List.fromList([...d, ...List.filled(n, 0)]);
    }
    return Uint8List.fromList([...d, ...List.filled(n, n)]); // PKCS5 / PKCS7 / ISO10126
  }

  Uint8List _unpad(Uint8List d) {
    if (d.isEmpty || padding.startsWith('NOPADDING')) return d;
    if (padding.startsWith('ZERO')) {
      var end = d.length;
      while (end > 0 && d[end - 1] == 0) {
        end--;
      }
      return d.sublist(0, end);
    }
    final n = d.last;
    if (n < 1 || n > d.length) return d;
    return d.sublist(0, d.length - n);
  }

  // ───────────────────────── 工具 ─────────────────────────

  static String hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

  static List<int> unhex(String s) =>
      [for (var i = 0; i + 1 < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)];

  static Uint8List base64Decode(String s) {
    s = s.trim().replaceAll(RegExp(r'\s'), '').replaceAll('-', '+').replaceAll('_', '/');
    return base64.decode(s.padRight((s.length + 3) ~/ 4 * 4, '='));
  }

  /// HMAC，algorithm 例如 HmacSHA256 / HmacMD5 / HmacSHA1。
  static List<int> hmac(String algorithm, List<int> key, List<int> data) {
    final a = algorithm.toUpperCase().replaceAll('HMAC', '').replaceAll('-', '');
    final h = switch (a) {
      'MD5' => hash.md5,
      'SHA1' => hash.sha1,
      'SHA224' => hash.sha224,
      'SHA384' => hash.sha384,
      'SHA512' => hash.sha512,
      _ => hash.sha256,
    };
    return hash.Hmac(h, key).convert(data).bytes;
  }
}
