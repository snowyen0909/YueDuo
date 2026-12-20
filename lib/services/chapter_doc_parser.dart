import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:fast_gbk/fast_gbk.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:xml/xml.dart';

import '../models/book.dart';
import 'chinese_convert.dart';

/// 解析後的單個匯入章節候選項目
class ImportedDocItem {
  final String sourceFile;
  final String displayTitle;
  final String content;
  final int? chapterNum;
  final int? rangeEndNum;
  final bool isExtra;

  const ImportedDocItem({
    required this.sourceFile,
    required this.displayTitle,
    required this.content,
    this.chapterNum,
    this.rangeEndNum,
    this.isExtra = false,
  });

  bool get isMergedRange =>
      chapterNum != null && rangeEndNum != null && rangeEndNum! > chapterNum!;
}

/// 匯入前配對預覽用的動作類型
enum PatchPlanAction { replace, insert }

/// 匯入配對計畫的一筆項目（供預覽視窗勾選與微調）
class PatchPlanItem {
  final ImportedDocItem doc;
  PatchPlanAction action;
  int? targetIndex;
  int? insertAfterIndex;
  bool selected;
  bool hasConflict;

  PatchPlanItem({
    required this.doc,
    required this.action,
    this.targetIndex,
    this.insertAfterIndex,
    this.selected = true,
    this.hasConflict = false,
  });
}

// ───────────────────────── 章節編號與標題解析 ─────────────────────────

const _zhDigitMap = {
  '零': 0,
  '〇': 0,
  '○': 0,
  '一': 1,
  '二': 2,
  '两': 2,
  '兩': 2,
  '三': 3,
  '四': 4,
  '五': 5,
  '六': 6,
  '七': 7,
  '八': 8,
  '九': 9,
};

/// 把阿拉伯數字或中文數字（含「一百十三」「兩百零五」「十」）轉成整數
int? parseChineseOrArabicInt(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return null;
  final direct = int.tryParse(s);
  if (direct != null) return direct;

  var total = 0;
  var section = 0;
  var number = 0;
  var seenAny = false;
  for (final ch in s.split('')) {
    final d = _zhDigitMap[ch];
    if (d != null) {
      number = d;
      seenAny = true;
      continue;
    }
    int? unit;
    if (ch == '十') {
      unit = 10;
    } else if (ch == '百') {
      unit = 100;
    } else if (ch == '千') {
      unit = 1000;
    } else if (ch == '万' || ch == '萬') {
      section = (section + number) * 10000;
      total += section;
      section = 0;
      number = 0;
      seenAny = true;
      continue;
    } else {
      return null;
    }
    seenAny = true;
    if (number == 0 && unit == 10 && section == 0 && total == 0) {
      // 「十三」＝ 13
      section += 10;
    } else if (number == 0 && unit == 10 && section > 0) {
      // 「一百十三」＝ 113
      section += 10;
    } else {
      section += (number == 0 ? 1 : number) * unit;
    }
    number = 0;
  }
  if (!seenAny) return null;
  return total + section + number;
}

final _reRangeChapter = RegExp(
  r'第\s*([0-9零〇○一二两兩三四五六七八九十百千万千萬]+)\s*章?\s*(?:[-~～至到]+)\s*第?\s*([0-9零〇○一二两兩三四五六七八九十百千万千萬]+)\s*[章节節回話话集]',
);

final _reSingleChapter = RegExp(
  r'第\s*([0-9零〇○一二两兩三四五六七八九十百千万千萬]+)\s*[章节節回話话集]',
);

final _reLeadingNum = RegExp(r'^\s*(\d{1,5})(?:[\s._\-、：:]+|$)');

final _reExtraMarker = RegExp(r'(番外|後記|后记|特別篇|特别篇|彩蛋|外傳|外传|if線|if线)', caseSensitive: false);

/// 解析章節編號；支援「第100章」「第一百十三章」「214-216章」「001 標題」
int? parseChapterNumber(String title) {
  final m1 = _reRangeChapter.firstMatch(title);
  if (m1 != null) return parseChineseOrArabicInt(m1.group(1)!);
  final m2 = _reSingleChapter.firstMatch(title);
  if (m2 != null) return parseChineseOrArabicInt(m2.group(1)!);
  final m3 = _reLeadingNum.firstMatch(title);
  if (m3 != null) return int.tryParse(m3.group(1)!);
  return null;
}

/// 解析範圍章號，例如「第214-216章」→ (214, 216)
(int, int)? parseChapterRange(String title) {
  final m = _reRangeChapter.firstMatch(title);
  if (m == null) return null;
  final a = parseChineseOrArabicInt(m.group(1)!);
  final b = parseChineseOrArabicInt(m.group(2)!);
  if (a != null && b != null && b > a) return (a, b);
  return null;
}

bool isExtraChapterTitle(String title) => _reExtraMarker.hasMatch(title);

String _stripExtension(String name) {
  final base = name.split(RegExp(r'[/\\]')).last;
  return base.replaceFirst(RegExp(r'\.(docx?|txt|md|rtf|zip)$', caseSensitive: false), '').trim();
}

String _cleanFileTitle(String name) {
  var t = _stripExtension(name);
  t = t.replaceFirst(RegExp(r'\s*\(\d+\)\s*$'), '').trim();
  return t;
}

String _normMatchText(String s) {
  final simp = ChineseConvert.instance.convertT2S(s);
  return simp.replaceAll(RegExp(r'[\s\p{P}\p{S}]', unicode: true), '').toLowerCase();
}

// ───────────────────────── 文字提取（DOC / DOCX / TXT / RTF / ZIP） ─────────────────────────

/// 從單個檔案（支援 .doc / .docx / .txt / .md / .rtf / .zip，含巢狀 zip 與合章自動拆分）解析出所有章節項目
List<ImportedDocItem> extractChapterDocs(String fileName, Uint8List bytes, {String? outerHint}) {
  final lower = fileName.toLowerCase();
  final isZipMagic = bytes.length >= 4 &&
      bytes[0] == 0x50 &&
      bytes[1] == 0x4B &&
      bytes[2] == 0x03 &&
      bytes[3] == 0x04;

  // .zip 壓縮包（注意 .docx 也是 zip，須先排除 .docx 與含 word/document.xml 的檔案）
  if (lower.endsWith('.zip') && isZipMagic) {
    return _extractZipArchive(fileName, bytes);
  }
  if (!lower.endsWith('.docx') && isZipMagic) {
    final archive = ZipDecoder().decodeBytes(bytes);
    final isDocx = archive.files.any((f) => f.name.toLowerCase() == 'word/document.xml');
    if (!isDocx) {
      return _extractZipArchive(fileName, bytes, decoded: archive);
    }
  }

  final rawText = extractPlainTextFromBytes(fileName, bytes);
  final cleaned = _normalizeChapterText(rawText);
  if (cleaned.isEmpty) return const [];

  final baseTitle = _cleanFileTitle(fileName);
  final hintTitle = outerHint != null ? _cleanFileTitle(outerHint) : '';
  // 若壓縮包內檔名沒有章號（例如「洛绫玥...doc」包在「第279章 至第281章...zip」內），優先採用外層檔名作章節提示
  final titleForMatch = (parseChapterNumber(baseTitle) != null || hintTitle.isEmpty)
      ? baseTitle
      : hintTitle;

  final range = parseChapterRange(titleForMatch);
  final split = _trySplitMergedChapters(cleaned, fileName, titleForMatch, expectMulti: range != null);
  if (split != null && split.length > 1) return split;

  final num = parseChapterNumber(titleForMatch) ?? _firstHeadingChapterNum(cleaned);
  final extra = isExtraChapterTitle(titleForMatch) ||
      (hintTitle.isNotEmpty && isExtraChapterTitle(hintTitle));
  return [
    ImportedDocItem(
      sourceFile: outerHint != null ? '$outerHint / ${fileName.split(RegExp(r'[/\\]')).last}' : fileName.split(RegExp(r'[/\\]')).last,
      displayTitle: titleForMatch.isNotEmpty ? titleForMatch : baseTitle,
      content: cleaned,
      chapterNum: num,
      rangeEndNum: range?.$2,
      isExtra: extra,
    ),
  ];
}

List<ImportedDocItem> _extractZipArchive(String zipName, Uint8List bytes, {Archive? decoded}) {
  final archive = decoded ?? ZipDecoder().decodeBytes(bytes);
  final out = <ImportedDocItem>[];
  final validFiles = archive.files.where((f) {
    if (!f.isFile) return false;
    final name = _decodeZipEntryName(f.name);
    if (name.startsWith('__MACOSX/') || name.split('/').last.startsWith('._')) return false;
    final lower = name.toLowerCase();
    return lower.endsWith('.doc') ||
        lower.endsWith('.docx') ||
        lower.endsWith('.txt') ||
        lower.endsWith('.md') ||
        lower.endsWith('.rtf') ||
        lower.endsWith('.zip');
  }).toList();

  final outerHint = validFiles.length == 1 ? zipName : null;
  for (final f in validFiles) {
    final entryName = _decodeZipEntryName(f.name);
    final data = f.content is Uint8List ? f.content as Uint8List : Uint8List.fromList(f.content as List<int>);
    if (data.isEmpty) continue;
    try {
      out.addAll(extractChapterDocs(entryName, data, outerHint: outerHint));
    } catch (_) {
      // 略過損壞的單一子檔案，繼續解析其餘章節
    }
  }
  return out;
}

/// 修復 Windows 中文環境打包的 ZIP 內非 UTF-8（GBK）檔名亂碼
String _decodeZipEntryName(String raw) {
  // 若已含有效 UTF-8 中文且不含高位 Latin1 亂碼（常見 UTF-8 flag 有設），直接回傳
  final hasHighLatin = raw.codeUnits.any((c) => c >= 0x80 && c <= 0xFF);
  if (!hasHighLatin) return raw;
  final bytes = raw.codeUnits;
  if (bytes.every((c) => c <= 0xFF)) {
    try {
      return utf8.decode(bytes);
    } catch (_) {}
    try {
      return gbk.decode(bytes);
    } catch (_) {}
  }
  return raw;
}

final _reHeadingLine = RegExp(
  r'^\s*(第\s*[0-9零〇○一二两兩三四五六七八九十百千万千萬]+\s*[章节節回話话集][^\n]{0,48})\s*$',
);

int? _firstHeadingChapterNum(String text) {
  final firstLine = text.split('\n').firstWhere((l) => l.trim().isNotEmpty, orElse: () => '');
  return parseChapterNumber(firstLine);
}

List<ImportedDocItem>? _trySplitMergedChapters(
  String text,
  String sourceFile,
  String titleHint, {
  required bool expectMulti,
}) {
  final lines = text.split('\n');
  final splits = <(int lineIndex, String heading, int num)>[];
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i].trim();
    if (line.isEmpty || line.length > 52) continue;
    final m = _reHeadingLine.firstMatch(line);
    if (m != null) {
      final n = parseChapterNumber(m.group(1)!);
      if (n != null) {
        splits.add((i, line, n));
      }
    }
  }
  if (splits.length < 2) return null;
  if (!expectMulti && splits.length == 2 && splits[0].$3 == splits[1].$3) return null;

  final baseName = sourceFile.split(RegExp(r'[/\\]')).last;
  final out = <ImportedDocItem>[];
  for (var k = 0; k < splits.length; k++) {
    final startLine = splits[k].$1;
    final endLine = k + 1 < splits.length ? splits[k + 1].$1 : lines.length;
    final body = lines.sublist(startLine + 1, endLine).join('\n').trim();
    if (body.length < 20) continue;
    final heading = splits[k].$2;
    out.add(ImportedDocItem(
      sourceFile: '$baseName（自動拆章）',
      displayTitle: heading,
      content: _normalizeChapterText(body),
      chapterNum: splits[k].$3,
      isExtra: isExtraChapterTitle(heading),
    ));
  }
  return out.length >= 2 ? out : null;
}

/// 依魔術數與副檔名從位元組提取純文字（支援 .doc / .docx / .rtf / .html / .txt）
String extractPlainTextFromBytes(String fileName, Uint8List bytes) {
  if (bytes.isEmpty) return '';

  // 1. ZIP / DOCX (PK\x03\x04)
  if (bytes.length >= 4 &&
      bytes[0] == 0x50 &&
      bytes[1] == 0x4B &&
      bytes[2] == 0x03 &&
      bytes[3] == 0x04) {
    return _extractDocxText(bytes);
  }

  // 2. OLE2 Binary .doc (D0 CF 11 E0 A1 B1 1A E1)
  if (bytes.length >= 512 &&
      bytes[0] == 0xD0 &&
      bytes[1] == 0xCF &&
      bytes[2] == 0x11 &&
      bytes[3] == 0xE0 &&
      bytes[4] == 0xA1 &&
      bytes[5] == 0xB1 &&
      bytes[6] == 0x1A &&
      bytes[7] == 0xE1) {
    return extractWord97DocText(bytes);
  }

  // 3. RTF ({\rtf)
  if (bytes.length >= 5 &&
      bytes[0] == 0x7B &&
      bytes[1] == 0x5C &&
      bytes[2] == 0x72 &&
      bytes[3] == 0x74 &&
      bytes[4] == 0x66) {
    return _extractRtfText(bytes);
  }

  // 4. Plain text / HTML (UTF-16 BOM / UTF-8 / GBK)
  final text = _decodeTextBytes(bytes);
  final head = text.trimLeft().toLowerCase();
  if (head.startsWith('<!doctype html') || head.startsWith('<html') || head.startsWith('<body')) {
    final doc = html_parser.parse(text);
    doc.querySelectorAll('script,style').forEach((e) => e.remove());
    return doc.body?.text ?? text;
  }
  return text;
}

String _decodeTextBytes(Uint8List bytes) {
  if (bytes.length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) {
    return utf8.decode(bytes.sublist(3), allowMalformed: true);
  }
  if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
    return _decodeUtf16Le(bytes, 2, bytes.length - 2);
  }
  if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
    final out = StringBuffer();
    for (var i = 2; i + 1 < bytes.length; i += 2) {
      out.writeCharCode((bytes[i] << 8) | bytes[i + 1]);
    }
    return out.toString();
  }
  try {
    return utf8.decode(bytes, allowMalformed: false);
  } catch (_) {}
  try {
    return gbk.decode(bytes);
  } catch (_) {}
  return utf8.decode(bytes, allowMalformed: true);
}

String _extractDocxText(Uint8List bytes) {
  final archive = ZipDecoder().decodeBytes(bytes);
  final docFile = archive.files.where((f) => f.name.toLowerCase() == 'word/document.xml').firstOrNull;
  if (docFile == null) return '';
  final raw = docFile.content is Uint8List
      ? docFile.content as Uint8List
      : Uint8List.fromList(docFile.content as List<int>);
  final xmlDoc = XmlDocument.parse(utf8.decode(raw, allowMalformed: true));
  final paras = <String>[];

  void collect(XmlNode node, StringBuffer buf) {
    if (node is XmlElement) {
      final name = node.name.local;
      if (name == 't') {
        buf.write(node.innerText);
        return;
      }
      if (name == 'tab') {
        buf.write('\t');
        return;
      }
      if (name == 'br' || name == 'cr') {
        buf.write('\n');
        return;
      }
      for (final c in node.children) {
        collect(c, buf);
      }
    }
  }

  for (final p in xmlDoc.descendants.whereType<XmlElement>().where((e) => e.name.local == 'p')) {
    final buf = StringBuffer();
    collect(p, buf);
    paras.add(buf.toString());
  }
  return paras.join('\n');
}

// ───────────────────────── 純 Dart Word 97–2003 (.doc) OLE2 + FIB/CLX 解析器 ─────────────────────────

/// 解析 MS Word 97–2003 二進位 `.doc`（OLE2 Compound File Binary + FIB / CLX Piece Table）
String extractWord97DocText(Uint8List data) {
  final streams = _readOle2Streams(data);
  final wd = streams['WordDocument'];
  if (wd == null || wd.length < 0x1AA) return '';

  final bd = ByteData.sublistView(wd);
  final flags = bd.getUint16(0x0A, Endian.little);
  final tableName = (flags & 0x0200) != 0 ? '1Table' : '0Table';
  final tbl = streams[tableName] ?? streams['1Table'] ?? streams['0Table'];
  final ccpText = bd.getUint32(0x4C, Endian.little);
  final fcClx = bd.getUint32(0x1A2, Endian.little);
  final lcbClx = bd.getUint32(0x1A6, Endian.little);

  if (tbl != null && lcbClx > 0 && fcClx + lcbClx <= tbl.length) {
    final clx = Uint8List.sublistView(tbl, fcClx, fcClx + lcbClx);
    final clxBd = ByteData.sublistView(clx);
    var pos = 0;
    while (pos < clx.length && clx[pos] == 0x01) {
      if (pos + 3 > clx.length) break;
      final cb = clxBd.getUint16(pos + 1, Endian.little);
      pos += 3 + cb;
    }
    if (pos + 5 <= clx.length && clx[pos] == 0x02) {
      final lcb = clxBd.getUint32(pos + 1, Endian.little);
      final plcStart = pos + 5;
      if (lcb >= 16 && plcStart + lcb <= clx.length) {
        final n = (lcb - 4) ~/ 12;
        final cps = List<int>.generate(
          n + 1,
          (i) => clxBd.getUint32(plcStart + i * 4, Endian.little),
        );
        final out = StringBuffer();
        for (var i = 0; i < n; i++) {
          final cnt = cps[i + 1] - cps[i];
          if (cnt <= 0) continue;
          final pcdOff = plcStart + (n + 1) * 4 + i * 8;
          if (pcdOff + 6 > clx.length) break;
          final fc = clxBd.getUint32(pcdOff + 2, Endian.little);
          final compressed = (fc & 0x40000000) != 0;
          if (compressed) {
            final byteOff = (fc & 0x3FFFFFFF) >> 1;
            if (byteOff >= wd.length) continue;
            final len = cnt.clamp(0, wd.length - byteOff);
            out.write(_decodeCp1252(wd, byteOff, len));
          } else {
            final byteOff = fc & 0x3FFFFFFF;
            if (byteOff >= wd.length) continue;
            final byteLen = (cnt * 2).clamp(0, wd.length - byteOff);
            out.write(_decodeUtf16Le(wd, byteOff, byteLen));
          }
        }
        var text = out.toString();
        if (ccpText > 0 && text.length > ccpText) {
          text = text.substring(0, ccpText);
        }
        return _cleanWordControls(text);
      }
    }
  }

  // 極少數無 Piece Table 的舊檔備援：依 fcMin..fcMac 掃描正文
  final fcMin = bd.getUint32(0x18, Endian.little);
  final fcMac = bd.getUint32(0x1C, Endian.little);
  if (fcMac > fcMin && fcMac <= wd.length) {
    final sliceLen = fcMac - fcMin;
    final utf16 = _decodeUtf16Le(wd, fcMin, sliceLen);
    return _cleanWordControls(utf16);
  }
  return '';
}

Map<String, Uint8List> _readOle2Streams(Uint8List data) {
  if (data.length < 512) return const {};
  final hdr = ByteData.sublistView(data, 0, 512);
  final secShift = hdr.getUint16(30, Endian.little);
  final miniShift = hdr.getUint16(32, Endian.little);
  if (secShift < 7 || secShift > 16 || miniShift < 4 || miniShift > secShift) return const {};
  final secSize = 1 << secShift;
  final miniSize = 1 << miniShift;
  final firstDir = hdr.getUint32(48, Endian.little);
  final miniCutoff = hdr.getUint32(56, Endian.little);
  final firstMiniFat = hdr.getUint32(60, Endian.little);
  final firstDifat = hdr.getUint32(68, Endian.little);
  final numDifat = hdr.getUint32(72, Endian.little);

  const endOfChain = 0xFFFFFFFA;
  final difat = <int>[];
  for (var i = 0; i < 109; i++) {
    difat.add(hdr.getUint32(76 + i * 4, Endian.little));
  }
  var ds = firstDifat;
  final seenDifat = <int>{};
  for (var k = 0; k < numDifat && ds < endOfChain && seenDifat.add(ds); k++) {
    final off = (ds + 1) * secSize;
    if (off + secSize > data.length) break;
    final sbd = ByteData.sublistView(data, off, off + secSize);
    final cnt = secSize ~/ 4 - 1;
    for (var i = 0; i < cnt; i++) {
      difat.add(sbd.getUint32(i * 4, Endian.little));
    }
    ds = sbd.getUint32(cnt * 4, Endian.little);
  }

  final fat = <int>[];
  for (final s in difat) {
    if (s >= endOfChain) continue;
    final off = (s + 1) * secSize;
    if (off + secSize > data.length) continue;
    final sbd = ByteData.sublistView(data, off, off + secSize);
    final cnt = secSize ~/ 4;
    for (var i = 0; i < cnt; i++) {
      fat.add(sbd.getUint32(i * 4, Endian.little));
    }
  }

  Uint8List readChain(int start, [int? size]) {
    final bb = BytesBuilder(copy: false);
    var s = start;
    final seen = <int>{};
    var collected = 0;
    while (s < endOfChain && s < fat.length && seen.add(s)) {
      final off = (s + 1) * secSize;
      if (off >= data.length) break;
      final end = (off + secSize).clamp(0, data.length);
      bb.add(Uint8List.sublistView(data, off, end));
      collected += end - off;
      if (size != null && collected >= size) break;
      s = fat[s];
    }
    final all = bb.toBytes();
    if (size != null && all.length > size) {
      return Uint8List.sublistView(all, 0, size);
    }
    return all;
  }

  final miniFatBytes = firstMiniFat < endOfChain ? readChain(firstMiniFat) : Uint8List(0);
  final miniFat = <int>[];
  if (miniFatBytes.length >= 4) {
    final mbd = ByteData.sublistView(miniFatBytes);
    for (var i = 0; i + 4 <= miniFatBytes.length; i += 4) {
      miniFat.add(mbd.getUint32(i, Endian.little));
    }
  }

  final dirBytes = readChain(firstDir);
  final entries = <(String name, int type, int start, int size)>[];
  for (var i = 0; i + 128 <= dirBytes.length; i += 128) {
    final ebd = ByteData.sublistView(dirBytes, i, i + 128);
    final nameLen = ebd.getUint16(64, Endian.little);
    final type = dirBytes[i + 66];
    if (type == 0 || nameLen < 2 || nameLen > 64) continue;
    final name = _decodeUtf16Le(dirBytes, i, nameLen - 2);
    final start = ebd.getUint32(116, Endian.little);
    final size = ebd.getUint32(120, Endian.little);
    entries.add((name, type, start, size));
  }

  final root = entries.where((e) => e.$2 == 5).firstOrNull;
  final miniStream = root != null ? readChain(root.$3, root.$4) : Uint8List(0);

  Uint8List readMini(int start, int size) {
    final bb = BytesBuilder(copy: false);
    var s = start;
    final seen = <int>{};
    var collected = 0;
    while (s < endOfChain && s < miniFat.length && seen.add(s) && collected < size) {
      final off = s * miniSize;
      if (off >= miniStream.length) break;
      final end = (off + miniSize).clamp(0, miniStream.length);
      bb.add(Uint8List.sublistView(miniStream, off, end));
      collected += end - off;
      s = miniFat[s];
    }
    final all = bb.toBytes();
    return all.length > size ? Uint8List.sublistView(all, 0, size) : all;
  }

  final out = <String, Uint8List>{};
  for (final (name, type, start, size) in entries) {
    if (type == 2) {
      out[name] = size < miniCutoff ? readMini(start, size) : readChain(start, size);
    }
  }
  return out;
}

String _decodeUtf16Le(Uint8List bytes, int offset, int byteLen) {
  final count = byteLen ~/ 2;
  final units = Uint16List(count);
  for (var i = 0; i < count; i++) {
    final p = offset + i * 2;
    units[i] = bytes[p] | (bytes[p + 1] << 8);
  }
  return String.fromCharCodes(units);
}

const _cp1252Extra = <int, int>{
  0x80: 0x20AC,
  0x82: 0x201A,
  0x83: 0x0192,
  0x84: 0x201E,
  0x85: 0x2026,
  0x86: 0x2020,
  0x87: 0x2021,
  0x88: 0x02C6,
  0x89: 0x2030,
  0x8A: 0x0160,
  0x8B: 0x2039,
  0x8C: 0x0152,
  0x8E: 0x017D,
  0x91: 0x2018,
  0x92: 0x2019,
  0x93: 0x201C,
  0x94: 0x201D,
  0x95: 0x2022,
  0x96: 0x2013,
  0x97: 0x2014,
  0x98: 0x02DC,
  0x99: 0x2122,
  0x9A: 0x0161,
  0x9B: 0x203A,
  0x9C: 0x0153,
  0x9E: 0x017E,
  0x9F: 0x0178,
};

String _decodeCp1252(Uint8List bytes, int offset, int len) {
  final out = StringBuffer();
  for (var i = 0; i < len; i++) {
    final b = bytes[offset + i];
    out.writeCharCode(_cp1252Extra[b] ?? b);
  }
  return out.toString();
}

/// 清除 Word 欄位代碼（0x13..0x14..0x15）與控制字元，保留可見文字與分段
String _cleanWordControls(String raw) {
  final out = StringBuffer();
  var fieldDepth = 0;
  var inResult = false;
  for (var i = 0; i < raw.length; i++) {
    final c = raw.codeUnitAt(i);
    if (c == 0x13) {
      fieldDepth++;
      inResult = false;
      continue;
    }
    if (c == 0x14) {
      if (fieldDepth > 0) inResult = true;
      continue;
    }
    if (c == 0x15) {
      if (fieldDepth > 0) fieldDepth--;
      if (fieldDepth == 0) inResult = false;
      continue;
    }
    if (fieldDepth > 0 && !inResult) continue;

    if (c == 0x0D || c == 0x0B) {
      out.write('\n');
    } else if (c == 0x07) {
      out.write('\n');
    } else if (c == 0x09) {
      out.write('  ');
    } else if (c >= 0x20 || c == 0x0A) {
      out.writeCharCode(c);
    }
  }
  return out.toString();
}

/// 簡易 RTF 文字提取（處理常見 \par、\uN、\'hh）
String _extractRtfText(Uint8List bytes) {
  final s = latin1.decode(bytes);
  final out = StringBuffer();
  final hexBuf = <int>[];
  void flushHex() {
    if (hexBuf.isEmpty) return;
    try {
      out.write(gbk.decode(hexBuf));
    } catch (_) {
      out.write(utf8.decode(hexBuf, allowMalformed: true));
    }
    hexBuf.clear();
  }

  var i = 0;
  var skipDepth = 0;
  var depth = 0;
  while (i < s.length) {
    final ch = s[i];
    if (ch == '{') {
      flushHex();
      depth++;
      if (s.startsWith(r'{\*', i) ||
          s.startsWith(r'{\fonttbl', i) ||
          s.startsWith(r'{\colortbl', i) ||
          s.startsWith(r'{\stylesheet', i) ||
          s.startsWith(r'{\info', i)) {
        if (skipDepth == 0) skipDepth = depth;
      }
      i++;
      continue;
    }
    if (ch == '}') {
      flushHex();
      if (skipDepth == depth) skipDepth = 0;
      depth = (depth - 1).clamp(0, 9999);
      i++;
      continue;
    }
    if (skipDepth > 0) {
      i++;
      continue;
    }
    if (ch == r'\') {
      i++;
      if (i >= s.length) break;
      final next = s[i];
      if (next == "'" && i + 2 < s.length) {
        final v = int.tryParse(s.substring(i + 1, i + 3), radix: 16);
        if (v != null) hexBuf.add(v);
        i += 3;
        continue;
      }
      flushHex();
      if (next == r'\' || next == '{' || next == '}') {
        out.write(next);
        i++;
        continue;
      }
      if (next == '\n' || next == '\r') {
        out.write('\n');
        i++;
        continue;
      }
      final start = i;
      while (i < s.length && RegExp(r'[a-zA-Z]').hasMatch(s[i])) {
        i++;
      }
      final word = s.substring(start, i);
      final numStart = i;
      if (i < s.length && s[i] == '-') i++;
      while (i < s.length && RegExp(r'[0-9]').hasMatch(s[i])) {
        i++;
      }
      final numStr = s.substring(numStart, i);
      if (i < s.length && s[i] == ' ') i++;
      if (word == 'par' || word == 'line') {
        out.write('\n');
      } else if (word == 'tab') {
        out.write('  ');
      } else if (word == 'u' && numStr.isNotEmpty) {
        var code = int.tryParse(numStr) ?? 0;
        if (code < 0) code += 65536;
        out.writeCharCode(code);
        // 跳過 \uN 後的替代字元（通常是 ?）
        if (i < s.length && s[i] == '?') i++;
      }
      continue;
    }
    if (ch == '\r' || ch == '\n') {
      i++;
      continue;
    }
    flushHex();
    out.write(ch);
    i++;
  }
  flushHex();
  return out.toString();
}

String _normalizeChapterText(String raw) {
  final lines = raw
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .split('\n')
      .map((l) => l.trimRight())
      .toList();
  final out = <String>[];
  var blankRun = 0;
  for (final l in lines) {
    if (l.trim().isEmpty) {
      blankRun++;
      if (blankRun <= 1 && out.isNotEmpty) out.add('');
    } else {
      blankRun = 0;
      out.add(l);
    }
  }
  while (out.isNotEmpty && out.last.isEmpty) {
    out.removeLast();
  }
  return out.join('\n').trim();
}

// ───────────────────────── 自動比對目錄產生配對計畫 ─────────────────────────

/// 將解析出的一批未刪減章節自動比對到原書目錄，產出供使用者確認的配對計畫
List<PatchPlanItem> buildPatchPlan(List<ImportedDocItem> docs, List<BookChapter> rawToc) {
  // 建立章號 → 目錄索引對照表（排除番外與已插入章節）
  final numToIdx = <int, int>{};
  final tocNums = <int, int>{}; // idx -> num
  for (var i = 0; i < rawToc.length; i++) {
    final t = rawToc[i].title;
    final n = parseChapterNumber(t);
    if (n != null) {
      tocNums[i] = n;
      if (!isExtraChapterTitle(t) && !numToIdx.containsKey(n)) {
        numToIdx[n] = i;
      }
    }
  }

  int? findInsertAnchor(int? num) {
    if (rawToc.isEmpty) return null;
    if (num == null) return rawToc.length - 1;
    if (numToIdx.containsKey(num)) return numToIdx[num];
    // 找最大且 <= num 的章節，讓第298~310章依序接在第297章之後
    int? bestIdx;
    int? bestNum;
    for (final e in tocNums.entries) {
      if (e.value <= num && (bestNum == null || e.value > bestNum)) {
        bestNum = e.value;
        bestIdx = e.key;
      }
    }
    return bestIdx ?? rawToc.length - 1;
  }

  final items = <PatchPlanItem>[];
  for (final doc in docs) {
    if (doc.isExtra) {
      items.add(PatchPlanItem(
        doc: doc,
        action: PatchPlanAction.insert,
        insertAfterIndex: findInsertAnchor(doc.chapterNum),
      ));
      continue;
    }

    int? matchedIdx;
    if (doc.chapterNum != null) {
      matchedIdx = numToIdx[doc.chapterNum!];
    }
    if (matchedIdx == null) {
      final normDoc = _normMatchText(doc.displayTitle);
      if (normDoc.length >= 2) {
        for (var i = 0; i < rawToc.length; i++) {
          final normToc = _normMatchText(rawToc[i].title);
          if (normToc.isNotEmpty && (normToc == normDoc || normToc.contains(normDoc) || normDoc.contains(normToc))) {
            matchedIdx = i;
            break;
          }
        }
      }
    }

    if (matchedIdx != null) {
      items.add(PatchPlanItem(
        doc: doc,
        action: PatchPlanAction.replace,
        targetIndex: matchedIdx,
      ));
    } else {
      items.add(PatchPlanItem(
        doc: doc,
        action: PatchPlanAction.insert,
        insertAfterIndex: findInsertAnchor(doc.chapterNum),
      ));
    }
  }

  // 依章節順序排序，讓預覽清單好核對
  items.sort((a, b) {
    final na = a.doc.chapterNum ?? 1 << 30;
    final nb = b.doc.chapterNum ?? 1 << 30;
    if (na != nb) return na.compareTo(nb);
    if (a.doc.isExtra != b.doc.isExtra) return a.doc.isExtra ? 1 : -1;
    return a.doc.sourceFile.compareTo(b.doc.sourceFile);
  });

  // 偵測同章衝突（例如第164章有兩個檔案、第179章有 (1) 重複檔）：預設保留最佳一筆，其餘標紅並取消勾選
  final byTarget = <int, List<PatchPlanItem>>{};
  for (final it in items) {
    if (it.action == PatchPlanAction.replace && it.targetIndex != null) {
      byTarget.putIfAbsent(it.targetIndex!, () => []).add(it);
    }
  }
  for (final group in byTarget.values) {
    if (group.length <= 1) continue;
    // 優先選非 (1) 副本、非合章、字數較完整者
    group.sort((a, b) {
      final dupA = RegExp(r'\(\d+\)').hasMatch(a.doc.sourceFile) ? 1 : 0;
      final dupB = RegExp(r'\(\d+\)').hasMatch(b.doc.sourceFile) ? 1 : 0;
      if (dupA != dupB) return dupA.compareTo(dupB);
      final mA = a.doc.isMergedRange ? 1 : 0;
      final mB = b.doc.isMergedRange ? 1 : 0;
      if (mA != mB) return mA.compareTo(mB);
      return b.doc.content.length.compareTo(a.doc.content.length);
    });
    for (var i = 0; i < group.length; i++) {
      group[i].hasConflict = true;
      group[i].selected = i == 0;
    }
  }
  return items;
}
