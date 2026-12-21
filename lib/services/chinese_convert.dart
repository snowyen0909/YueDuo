// 簡繁轉換：用 OpenCC 的字典（Apache-2.0，見 assets/opencc/LICENSE-OpenCC.txt），
// 先比對詞組（最長優先），比對不到再逐字轉。

import 'package:flutter/services.dart';

import '../store.dart';

class ChineseConvert {
  ChineseConvert._();
  static final instance = ChineseConvert._();

  /// 模式：'' 不轉換、's2t' 轉繁體、's2tw' 轉繁體（台灣用語）、't2s' 轉簡體
  static String get mode {
    final m = AppStore.instance.getS('chineseConvert');
    return m == 's2t' ? 's2tw' : m; // 舊版的「繁體」併進台灣繁體
  }

  /// 選項只有繁體（台灣用字）與簡體；都不選就不轉換
  static const modes = {'s2tw': '繁體', 't2s': '簡體'};

  final _dicts = <String, _Dict>{};

  Future<_Dict> _load(String chars, String phrases) async {
    final key = '$chars|$phrases';
    final have = _dicts[key];
    if (have != null) return have;
    final d = _Dict();
    Future<void> read(String name, Map<String, String> into) async {
      if (name.isEmpty) return;
      final text = await rootBundle.loadString('assets/opencc/$name.txt');
      for (final line in text.split('\n')) {
        final tab = line.indexOf('\t');
        if (tab <= 0) continue;
        final k = line.substring(0, tab);
        var v = line.substring(tab + 1).trim();
        final sp = v.indexOf(' ');
        if (sp > 0) v = v.substring(0, sp);
        into[k] = v;
      }
    }

    await read(chars, d.chars);
    await read(phrases, d.phrases);
    for (final k in d.phrases.keys) {
      if (k.length > d.maxLen) d.maxLen = k.length;
      // 記下每個開頭字（UTF-16 單位）最長的詞組長度，轉換時不必每個位置都試 12 種長度
      if (k.length >= 2) {
        final c = k.codeUnitAt(0);
        final have = d.firstMax[c] ?? 0;
        if (k.length > have) d.firstMax[c] = k.length;
      }
    }
    if (d.maxLen > 12) d.maxLen = 12;
    return _dicts[key] = d;
  }

  Future<List<_Dict>> _chain(String m) async => switch (m) {
        's2t' => [await _load('STCharacters', 'STPhrases')],
        's2tw' => [await _load('STCharacters', 'STPhrases'), await _load('TWVariants', 'TWPhrases')],
        't2s' => [await _load('TSCharacters', 'TSPhrases')],
        _ => const [],
      };

  List<_Dict>? _ready;
  String? _readyMode;

  /// 讀進目前模式的字典（切換模式或啟動時呼叫）
  Future<void> ensure([String? m]) async {
    final want = m ?? mode;
    if (_readyMode == want && _ready != null) return;
    _ready = await _chain(want);
    _readyMode = want;
  }

  /// 依目前設定轉換；字典還沒讀進來時原樣回傳（章名之類同步呼叫的地方用）
  String convert(String text) {
    final m = mode;
    if (m.isEmpty || text.isEmpty || _readyMode != m || _ready == null) return text;
    var out = text;
    for (final d in _ready!) {
      out = d.apply(out);
    }
    return out;
  }

  /// 讀好字典再轉（正文用）
  Future<String> convertAsync(String text) async {
    if (mode.isEmpty) return text;
    await ensure();
    return convert(text);
  }

  List<_Dict>? _t2sDicts;

  /// 載入繁→簡字典（供介面語言切換獨立使用，不影響閱讀器的簡繁轉換設定）
  Future<void> ensureT2S() async {
    _t2sDicts ??= await _chain('t2s');
  }

  /// 同步執行繁→簡（需先呼叫 ensureT2S）
  String convertT2S(String text) {
    final ds = _t2sDicts;
    if (text.isEmpty || ds == null) return text;
    var out = text;
    for (final d in ds) {
      out = d.apply(out);
    }
    return out;
  }

  /// 將任意文字明確轉為繁體（台灣用字）或簡體（供本機翻譯模型輸出後處理，不影響閱讀器設定）
  Future<String> convertTo(String text, {required bool simplified}) async {
    if (text.isEmpty) return text;
    final ds = await _chain(simplified ? 't2s' : 's2tw');
    var out = text;
    for (final d in ds) {
      out = d.apply(out);
    }
    return out;
  }
}

class _Dict {
  final chars = <String, String>{};
  final phrases = <String, String>{};
  int maxLen = 1;

  /// 開頭字 → 以它開頭的詞組最長長度
  final firstMax = <int, int>{};

  String apply(String s) {
    final sb = StringBuffer();
    var i = 0;
    final n = s.length;
    while (i < n) {
      var matched = false;
      var top = (n - i) < maxLen ? n - i : maxLen;
      final fm = firstMax[s.codeUnitAt(i)] ?? 0;
      if (fm < top) top = fm;
      for (var len = top; len >= 2; len--) {
        final v = phrases[s.substring(i, i + len)];
        if (v != null) {
          sb.write(v);
          i += len;
          matched = true;
          break;
        }
      }
      if (matched) continue;
      // 字元可能是兩個 UTF-16 單位（擴充區漢字）
      final cu = s.codeUnitAt(i);
      final w = (cu >= 0xD800 && cu <= 0xDBFF && i + 1 < n) ? 2 : 1;
      final ch = s.substring(i, i + w);
      sb.write(chars[ch] ?? phrases[ch] ?? ch);
      i += w;
    }
    return sb.toString();
  }
}

/// 簡繁轉換的捷徑
String zh(String s) => ChineseConvert.instance.convert(s);
