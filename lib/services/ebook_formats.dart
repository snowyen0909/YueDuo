// 其他本機電子書格式：MOBI／AZW／AZW3（沒有 DRM 的）與 UMD。
// 依各格式公開的檔案結構自行實作；解出文字後沿用 TXT 的拆章規則或書內目錄。

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:html/parser.dart' as html;

import 'local_book.dart';

// ───────────────────────── MOBI / AZW / AZW3 ─────────────────────────

class _Pdb {
  final Uint8List data;
  final List<int> offsets;
  _Pdb(this.data, this.offsets);

  factory _Pdb.parse(Uint8List b) {
    if (b.length < 78) throw Exception('檔案太小，不是 MOBI');
    final bd = ByteData.sublistView(b);
    final n = bd.getUint16(76);
    final offs = [for (var i = 0; i < n; i++) bd.getUint32(78 + i * 8)];
    return _Pdb(b, offs);
  }

  int get count => offsets.length;
  Uint8List record(int i) {
    final start = offsets[i];
    final end = i + 1 < offsets.length ? offsets[i + 1] : data.length;
    return Uint8List.sublistView(data, start, end.clamp(start, data.length));
  }
}

/// PalmDOC（LZ77 變形）解壓縮
Uint8List palmDocDecompress(Uint8List src) {
  final out = BytesBuilder(copy: false);
  final buf = <int>[];
  var i = 0;
  while (i < src.length) {
    final c = src[i++];
    if (c >= 1 && c <= 8) {
      for (var k = 0; k < c && i < src.length; k++) {
        buf.add(src[i++]);
      }
    } else if (c < 0x80) {
      buf.add(c);
    } else if (c >= 0xC0) {
      buf
        ..add(0x20)
        ..add(c ^ 0x80);
    } else {
      if (i >= src.length) break;
      final pair = (c << 8) | src[i++];
      final dist = (pair >> 3) & 0x7FF;
      final len = (pair & 7) + 3;
      if (dist == 0 || dist > buf.length) continue;
      final from = buf.length - dist;
      for (var k = 0; k < len; k++) {
        buf.add(buf[from + k]);
      }
    }
  }
  out.add(buf);
  return out.toBytes();
}

/// HUFF/CDIC 壓縮（Mobipocket 的霍夫曼字典壓縮）
class _HuffCdic {
  final List<(int, bool, int)> _dict1 = []; // (codelen, term, maxcode)
  final List<int> _min = List.filled(33, 0);
  final List<int> _max = List.filled(33, 0);
  final List<(Uint8List, bool)?> _dict = [];

  _HuffCdic(Uint8List huff, List<Uint8List> cdics) {
    final h = ByteData.sublistView(huff);
    if (String.fromCharCodes(huff.sublist(0, 4)) != 'HUFF') throw Exception('HUFF 資料損毀');
    final off1 = h.getUint32(8), off2 = h.getUint32(12);
    for (var i = 0; i < 256; i++) {
      final v = h.getUint32(off1 + i * 4);
      final codelen = v & 0x1F;
      final term = (v & 0x80) != 0;
      final maxcode = (((v >> 8) + 1) << (32 - codelen)) - 1;
      _dict1.add((codelen, term, maxcode));
    }
    for (var len = 1; len <= 32; len++) {
      final mn = h.getUint32(off2 + (len - 1) * 8);
      final mx = h.getUint32(off2 + (len - 1) * 8 + 4);
      _min[len] = mn << (32 - len);
      _max[len] = ((mx + 1) << (32 - len)) - 1;
    }
    for (final c in cdics) {
      final d = ByteData.sublistView(c);
      if (String.fromCharCodes(c.sublist(0, 4)) != 'CDIC') continue;
      final phrases = d.getUint32(8), bits = d.getUint32(12);
      final n = (1 << bits) < (phrases - _dict.length) ? (1 << bits) : phrases - _dict.length;
      for (var i = 0; i < n; i++) {
        final off = d.getUint16(16 + i * 2);
        final blen = d.getUint16(16 + off);
        final start = 18 + off;
        final end = (start + (blen & 0x7FFF)).clamp(start, c.length);
        _dict.add((Uint8List.sublistView(c, start, end), (blen & 0x8000) != 0));
      }
    }
  }

  Uint8List unpack(Uint8List data) {
    final out = BytesBuilder(copy: false);
    final padded = Uint8List(data.length + 8)..setAll(0, data);
    final bd = ByteData.sublistView(padded);
    var bitsLeft = data.length * 8;
    var pos = 0;
    var x = bd.getUint64(pos);
    var n = 32;
    while (true) {
      if (n <= 0) {
        pos += 4;
        x = bd.getUint64(pos);
        n += 32;
      }
      final code = (x >>> n) & 0xFFFFFFFF;
      var (codelen, term, maxcode) = _dict1[code >>> 24];
      if (!term) {
        while (codelen < 32 && code < _min[codelen]) {
          codelen++;
        }
        maxcode = _max[codelen];
      }
      n -= codelen;
      bitsLeft -= codelen;
      if (bitsLeft < 0) break;
      final r = (maxcode - code) >>> (32 - codelen);
      if (r >= _dict.length) break;
      var entry = _dict[r];
      if (entry == null) break; // 循環參照，資料損毀
      if (!entry.$2) {
        _dict[r] = null;
        entry = (unpack(entry.$1), true);
        _dict[r] = entry;
      }
      out.add(entry.$1);
    }
    return out.toBytes();
  }
}

/// 每筆文字紀錄後面的附加資料長度（extra data flags）
int _trailing(Uint8List rec, int flags) {
  var size = 0;
  for (var bit = 1; bit < 16; bit++) {
    if (flags & (1 << bit) == 0) continue;
    final end = rec.length - size;
    if (end <= 0) break;
    var v = 0;
    for (var i = (end - 4).clamp(0, end); i < end; i++) {
      final b = rec[i];
      if (b & 0x80 != 0) v = 0;
      v = (v << 7) | (b & 0x7F);
    }
    size += v;
  }
  if (flags & 1 != 0 && rec.length - size - 1 >= 0) size += (rec[rec.length - size - 1] & 3) + 1;
  return size;
}

class MobiBook {
  static ParsedBook parse(Uint8List bytes, String fileName) {
    final pdb = _Pdb.parse(bytes);
    var (name, author) = LocalBook.nameFromFile(fileName);
    final r0 = pdb.record(0);
    final h = ByteData.sublistView(r0);
    final compression = h.getUint16(0);
    final textLen = h.getUint32(4);
    final textRecords = h.getUint16(8);
    final encryption = h.getUint16(12);
    if (encryption != 0) throw Exception('這本書有 DRM 保護，沒辦法開啟');
    if (r0.length < 20 || String.fromCharCodes(r0.sublist(16, 20)) != 'MOBI') throw Exception('不是 MOBI 格式');
    final headerLen = h.getUint32(20);
    final encoding = h.getUint32(28);
    final version = h.getUint32(36);
    final firstImage = r0.length > 112 ? h.getUint32(108) : 0xFFFFFFFF;
    final huffRec = r0.length > 116 ? h.getUint32(112) : 0;
    final huffCount = r0.length > 120 ? h.getUint32(116) : 0;
    final extraFlags = headerLen >= 0xE4 && r0.length > 0xF4 ? h.getUint16(0xF2) : 0;
    final exthFlag = r0.length > 132 ? h.getUint32(128) : 0;

    // 書名、EXTH（作者、簡介、封面）
    final fullOff = h.getUint32(84), fullLen = h.getUint32(88);
    if (fullOff + fullLen <= r0.length && fullLen > 0) {
      final t = utf8.decode(r0.sublist(fullOff, fullOff + fullLen), allowMalformed: true).trim();
      if (t.isNotEmpty) name = t;
    }
    var intro = '';
    int? coverIndex;
    if (exthFlag & 0x40 != 0) {
      final e = 16 + headerLen;
      if (e + 12 <= r0.length && String.fromCharCodes(r0.sublist(e, e + 4)) == 'EXTH') {
        final count = h.getUint32(e + 8);
        var p = e + 12;
        for (var i = 0; i < count && p + 8 <= r0.length; i++) {
          final type = h.getUint32(p), len = h.getUint32(p + 4);
          if (len < 8 || p + len > r0.length) break;
          final data = r0.sublist(p + 8, p + len);
          String str() => utf8.decode(data, allowMalformed: true).trim();
          switch (type) {
            case 100:
              if (str().isNotEmpty) author = str();
            case 103:
              intro = html.parse(str()).body?.text.trim() ?? '';
            case 503:
              if (str().isNotEmpty) name = str();
            case 201:
              if (data.length >= 4) coverIndex = ByteData.sublistView(data).getUint32(0);
          }
          p += len;
        }
      }
    }

    // 文字紀錄
    _HuffCdic? huff;
    if (compression == 17480) {
      if (huffRec == 0 || huffCount == 0) throw Exception('MOBI 壓縮資料不完整');
      huff = _HuffCdic(pdb.record(huffRec), [for (var i = 1; i < huffCount; i++) pdb.record(huffRec + i)]);
    } else if (compression != 1 && compression != 2) {
      throw Exception('不支援的 MOBI 壓縮方式（$compression）');
    }
    final raw = BytesBuilder(copy: false);
    for (var i = 1; i <= textRecords && i < pdb.count; i++) {
      var rec = pdb.record(i);
      final trail = _trailing(rec, extraFlags);
      if (trail > 0 && trail < rec.length) rec = Uint8List.sublistView(rec, 0, rec.length - trail);
      raw.add(switch (compression) {
        2 => palmDocDecompress(rec),
        17480 => huff!.unpack(rec),
        _ => rec,
      });
    }
    var text = raw.toBytes();
    if (text.length > textLen && textLen > 0) text = Uint8List.sublistView(text, 0, textLen);

    Uint8List? cover;
    if (coverIndex != null && firstImage != 0xFFFFFFFF && firstImage + coverIndex < pdb.count) {
      final img = pdb.record(firstImage + coverIndex);
      if (img.length > 4 && ((img[0] == 0xFF && img[1] == 0xD8) || (img[0] == 0x89 && img[1] == 0x50))) cover = Uint8List.fromList(img);
    }

    // 書裡的圖片：MOBI 6 用 recindex，KF8 用 kindle:embed:XXXX（32 進位，從 1 起算）
    final images = <String, Uint8List>{};
    final names = <int, String>{};
    String? img(String src) {
      if (firstImage == 0xFFFFFFFF) return null;
      final m = RegExp(r'kindle:embed:([0-9A-Va-v]+)').firstMatch(src);
      final idx = m != null ? int.tryParse(m.group(1)!, radix: 32) : int.tryParse(src.trim());
      if (idx == null || idx < 1) return null;
      final have = names[idx];
      if (have != null) return have;
      final r = firstImage + idx - 1;
      if (r >= pdb.count) return null;
      final b = pdb.record(r);
      final ext = imageExt(b);
      if (ext.isEmpty) return null;
      final name = '${(images.length + 1).toString().padLeft(4, '0')}.$ext';
      images[name] = Uint8List.fromList(b);
      return names[idx] = name;
    }

    final coverExt = cover != null && cover[0] == 0x89 ? 'png' : 'jpg';
    var chapters = version >= 8 ? _kf8Chapters(text, encoding, img) : _mobi6Chapters(text, encoding, img);
    // 圖片沒被引用到（少數漫畫檔）：依序收所有圖片
    if (images.isEmpty && chapters.fold<int>(0, (a, c) => a + c.$2.trim().length) < 200 && firstImage != 0xFFFFFFFF) {
      final lines = <String>[];
      for (var r = firstImage; r < pdb.count; r++) {
        final n = img('${r - firstImage + 1}');
        if (n == null) break;
        lines.add(imgLine(n));
      }
      if (lines.isNotEmpty) chapters = [(name, lines.join('\n'))];
    }
    final comic = looksLikeComic(chapters, images.length);
    if (chapters.length >= 2 || comic) {
      if (comic && chapters.length > 1) {
        // 漫畫：沒有圖片的章（版權頁之類）略過；一頁一章的就合成一章
        chapters = chapters.where((c) => c.$2.contains('<img')).toList();
        if (images.length < chapters.length * 2) {
          chapters = [(name, chapters.map((c) => c.$2).join('\n'))];
        }
      }
      return ParsedBook(name, author, chapters, intro: intro, cover: cover, coverExt: coverExt, images: images, comic: comic);
    }
    final plain = LocalBook.htmlToText(html.parse(_decode(text, encoding)).body, image: img);
    final split = LocalBook.splitText(plain, name, author, intro: intro, cover: cover, coverExt: coverExt);
    return ParsedBook(split.name, split.author, split.chapters, intro: intro, cover: cover, coverExt: coverExt, images: images);
  }

  static String _decode(List<int> b, int encoding) => encoding == 65001 ? utf8.decode(b, allowMalformed: true) : latin1.decode(b, allowInvalid: true);

  /// MOBI 6：依書內目錄（<a filepos=…>）的位置切章；沒有目錄就依分頁符號切
  static List<(String, String)> _mobi6Chapters(Uint8List text, int encoding, String? Function(String) img) {
    final s = latin1.decode(text, allowInvalid: true);
    final links = RegExp(r'''<a[^>]*filepos=["']?0*(\d+)["']?[^>]*>(.*?)</a>''', caseSensitive: false, dotAll: true).allMatches(s);
    final marks = <int, String>{};
    for (final m in links) {
      final pos = int.parse(m.group(1)!);
      final title = html.parse(_decode(latin1.encode(m.group(2)!), encoding)).body?.text.trim() ?? '';
      if (pos > 0 && pos < text.length && title.isNotEmpty && title.length < 60) marks.putIfAbsent(pos, () => title);
    }
    final out = <(String, String)>[];
    if (marks.length >= 2) {
      final keys = marks.keys.toList()..sort();
      for (var i = 0; i < keys.length; i++) {
        final end = i + 1 < keys.length ? keys[i + 1] : text.length;
        final body = LocalBook.htmlToText(html.parse(_decode(text.sublist(keys[i], end), encoding)).body, image: img);
        if (body.trim().isNotEmpty) out.add((marks[keys[i]]!, _dropTitle(body, marks[keys[i]]!)));
      }
      return out;
    }
    final parts = _decode(text, encoding).split(RegExp(r'<mbp:pagebreak\s*/?>', caseSensitive: false));
    for (final p in parts) {
      final doc = html.parse(p);
      final body = LocalBook.htmlToText(doc.body, image: img);
      if (body.trim().isEmpty) continue;
      final head = doc.querySelector('h1, h2, h3')?.text.trim();
      final title = head != null && head.isNotEmpty ? head : _firstText(body, out.length + 1);
      out.add((title.length > 40 ? '${title.substring(0, 40)}…' : title, body));
    }
    return out;
  }

  /// KF8（AZW3）：每個內部 HTML 檔當成一章
  static List<(String, String)> _kf8Chapters(Uint8List text, int encoding, String? Function(String) img) {
    final s = _decode(text, encoding);
    final parts = s.split(RegExp(r'(?=<\?xml|<html)', caseSensitive: false));
    final out = <(String, String)>[];
    for (final p in parts) {
      final doc = html.parse(p);
      final body = LocalBook.htmlToText(doc.body, image: img);
      if (body.trim().length < 2) continue;
      final head = doc.querySelector('h1, h2, h3')?.text.trim();
      final title = head != null && head.isNotEmpty ? head : _firstText(body, out.length + 1);
      out.add((title.length > 40 ? '${title.substring(0, 40)}…' : title, _dropTitle(body, title)));
    }
    return out;
  }

  static String _firstText(String body, int n) =>
      body.split('\n').map((l) => l.trim()).firstWhere((l) => l.isNotEmpty && imageOfLine(l) == null, orElse: () => '第 $n 部分');

  static String _dropTitle(String body, String title) {
    final t = body.trimLeft();
    return t.startsWith(title) ? t.substring(title.length).trimLeft() : t;
  }
}

// ───────────────────────── UMD ─────────────────────────

class UmdBook {
  static ParsedBook parse(Uint8List b, String fileName) {
    if (b.length < 9 || b[0] != 0x89 || b[1] != 0x9B || b[2] != 0x9A || b[3] != 0xDE) throw Exception('不是 UMD 格式');
    final bd = ByteData.sublistView(b);
    var (name, author) = LocalBook.nameFromFile(fileName);
    var i = 4;
    var lastId = 0;
    var type = 1;
    final offsets = <int>[];
    final titles = <String>[];
    final content = BytesBuilder(copy: false);
    Uint8List? cover;
    String u16(Uint8List d) {
      final units = <int>[];
      for (var k = 0; k + 1 < d.length; k += 2) {
        units.add(d[k] | (d[k + 1] << 8));
      }
      return String.fromCharCodes(units);
    }

    while (i < b.length) {
      final tag = b[i];
      if (tag == 0x23) {
        // '#' 區段：id(2) flag(1) len(1) 資料
        if (i + 5 > b.length) break;
        final id = bd.getUint16(i + 1, Endian.little);
        final len = b[i + 4];
        final data = Uint8List.sublistView(b, i + 5, (i + len).clamp(i + 5, b.length));
        switch (id) {
          case 1:
            if (data.isNotEmpty) type = data[0];
          case 2:
            name = u16(data).trim().isEmpty ? name : u16(data).trim();
          case 3:
            author = u16(data).trim();
        }
        lastId = id;
        i += len < 5 ? 5 : len;
      } else if (tag == 0x24) {
        // '$' 附加資料：check(4) len(4) 資料
        if (i + 9 > b.length) break;
        final len = bd.getUint32(i + 5, Endian.little);
        final end = (i + len).clamp(i + 9, b.length);
        final data = Uint8List.sublistView(b, i + 9, end);
        switch (lastId) {
          case 0x83:
            for (var k = 0; k + 3 < data.length; k += 4) {
              offsets.add(ByteData.sublistView(data).getUint32(k, Endian.little));
            }
          case 0x84:
            var k = 0;
            while (k < data.length) {
              final l = data[k];
              titles.add(u16(Uint8List.sublistView(data, k + 1, (k + 1 + l).clamp(k + 1, data.length))).trim());
              k += 1 + l;
            }
          case 0x82:
            cover ??= Uint8List.fromList(data);
          default:
            if (data.length > 2 && data[0] == 0x78) {
              try {
                content.add(const ZLibDecoder().decodeBytes(data));
              } catch (_) {}
            }
        }
        if (lastId == 0x83 || lastId == 0x84 || lastId == 0x82) lastId = -1;
        i = end;
      } else {
        i++;
      }
    }
    if (type != 1) throw Exception('只支援文字版 UMD（漫畫版 UMD 不支援）');
    final all = u16(content.toBytes()).replaceAll(' ', '\n').replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    if (all.trim().isEmpty) throw Exception('讀不到 UMD 的內容');
    final chapters = <(String, String)>[];
    if (offsets.length >= 2 && offsets.length == titles.length) {
      for (var k = 0; k < offsets.length; k++) {
        final a = (offsets[k] ~/ 2).clamp(0, all.length);
        final e = k + 1 < offsets.length ? (offsets[k + 1] ~/ 2).clamp(a, all.length) : all.length;
        final body = all.substring(a, e).trim();
        if (body.isNotEmpty) chapters.add((titles[k].isEmpty ? '第 ${k + 1} 章' : titles[k], body));
      }
    }
    if (chapters.length >= 2) return ParsedBook(name, author, chapters, cover: cover);
    return LocalBook.splitText(all, name, author, cover: cover);
  }
}
