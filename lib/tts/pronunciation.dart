// 讀音替換：只改「唸出來的字」，畫面上的正文、高亮與進度都不動。
// 例如 長老→掌老、重慶→蟲慶，或把縮寫唸成全名。
// 概念參考 Yuedu-reader 的 TTSPronunciationSpeechText（只替換朗讀文字，原文位置不變）。

import 'dart:convert';

import '../store.dart';

class Pronunciation {
  static String _cacheKey = '';
  static List<(String, String)> _rules = const [];

  static List<(String, String)> get rules {
    final raw = AppStore.instance.getS('ttsPronunciation');
    if (raw == _cacheKey) return _rules;
    _cacheKey = raw;
    try {
      final list = jsonDecode(raw.isEmpty ? '[]' : raw) as List;
      _rules = [
        for (final e in list)
          if (e is Map && '${e['from'] ?? ''}'.isNotEmpty) ('${e['from']}', '${e['to'] ?? ''}')
      ]..sort((a, b) => b.$1.length.compareTo(a.$1.length));
    } catch (_) {
      _rules = const [];
    }
    return _rules;
  }

  static Future<void> save(List<(String, String)> list) => AppStore.instance.set(
      'ttsPronunciation', jsonEncode([for (final (f, t) in list) {'from': f, 'to': t}]));

  /// 套用替換（長的詞優先，同一位置只換一次）
  static String apply(String text) {
    final rs = rules;
    if (rs.isEmpty || text.isEmpty) return text;
    final out = StringBuffer();
    var i = 0;
    outer:
    while (i < text.length) {
      for (final (f, t) in rs) {
        if (text.startsWith(f, i)) {
          out.write(t);
          i += f.length;
          continue outer;
        }
      }
      out.writeCharCode(text.codeUnitAt(i));
      i++;
    }
    return out.toString();
  }
}
