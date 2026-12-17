// TXT 目錄規則（相容 Legado 的 txtTocRule）：用正則找出章節標題來拆章。
// 匯入 TXT 時自動挑「在這本書裡找到最多標題」的規則；也可以對單本書指定規則重新拆章。

import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;
import 'package:shared_preferences/shared_preferences.dart';

import '../engine/js_engine.dart';

class TxtTocRule {
  int id;
  String name;
  String rule;
  String replacement;
  String example;

  /// 標題處理 JavaScript（可選）：`result` 是找到的標題，回傳新的標題
  String titleJs;
  bool enable;
  int serialNumber;

  TxtTocRule({
    required this.id,
    required this.name,
    required this.rule,
    this.replacement = '',
    this.example = '',
    this.titleJs = '',
    this.enable = true,
    this.serialNumber = 0,
  });

  factory TxtTocRule.fromJson(Map j) => TxtTocRule(
        id: (j['id'] as num?)?.toInt() ?? DateTime.now().millisecondsSinceEpoch,
        name: '${j['name'] ?? ''}',
        rule: '${j['rule'] ?? ''}',
        replacement: '${j['replacement'] ?? ''}',
        example: '${j['example'] ?? ''}',
        titleJs: '${j['titleJs'] ?? ''}',
        enable: j['enable'] != false,
        serialNumber: (j['serialNumber'] as num?)?.toInt() ?? 0,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'rule': rule,
        'replacement': replacement,
        'example': example,
        if (titleJs.isNotEmpty) 'titleJs': titleJs,
        'enable': enable,
        'serialNumber': serialNumber,
      };

  /// 沒有正則的規則（例如「默认分章规则」）：按長度分段
  bool get bySize => rule.trim().isEmpty;

  /// 編譯成 Dart 正則。Java 的行內旗標（開頭的 (?im)）改成參數；一律多行模式
  RegExp? get regex => compile(rule);

  static RegExp? compile(String rule) {
    var r = rule;
    var ci = false, dotAll = false;
    final flag = RegExp(r'^\(\?([imsux]+)\)').firstMatch(r);
    if (flag != null) {
      ci = flag.group(1)!.contains('i');
      dotAll = flag.group(1)!.contains('s');
      r = r.substring(flag.end);
    }
    if (r.trim().isEmpty) return null;
    try {
      return RegExp(r, multiLine: true, caseSensitive: !ci, dotAll: dotAll);
    } catch (_) {
      return null;
    }
  }

  /// 規則能不能用（正則語法對不對）
  bool get valid => bySize || regex != null;

  /// 依 replacement 改寫標題（$1、$2 代表正則的群組）
  String titleOf(RegExpMatch m) {
    final t = m.group(0)!.trim();
    if (replacement.isEmpty) return t;
    return replacement.replaceAllMapped(RegExp(r'\$(\d)'), (g) {
      final i = int.parse(g.group(1)!);
      return i <= m.groupCount ? (m.group(i) ?? '') : '';
    }).trim();
  }
}

class TxtTocRules {
  TxtTocRules._();
  static final instance = TxtTocRules._();

  static const _key = 'txtTocRules';

  /// 內建規則：繁簡通用，認得 第X章／節／回／話、Chapter N、序章、番外…
  static final builtin = TxtTocRule(
    id: 0,
    name: '內建（繁簡通用）',
    rule: r'^[ \t　]*(?:第[0-9０-９零〇一二两兩三四五六七八九十百千万萬]+[章节節回卷集部篇話话幕][^\n]{0,30}'
        r'|(?:chapter|Chapter|CHAPTER)\s*\d+[^\n]{0,30}'
        r'|(?:序章|序言|序|楔子|引子|前言|尾声|尾聲|后记|後記|终章|終章|番外)[^\n]{0,24})[ \t　]*$',
    example: '第一章 起點\n第十二回　終局\nChapter 3 Home',
  );

  List<TxtTocRule> rules = [builtin];
  bool _loaded = false;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_key);
      if (raw != null) {
        rules = parse(raw);
        return;
      }
    } catch (_) {}
    rules = await defaults();
  }

  /// 預設規則：內建規則＋Legado 的預設 TXT 目錄規則
  static Future<List<TxtTocRule>> defaults() async {
    final out = [TxtTocRule.fromJson(builtin.toJson())];
    try {
      out.addAll(parse(await rootBundle.loadString('assets/txt_toc_rules.json')));
    } catch (_) {}
    return out;
  }

  static List<TxtTocRule> parse(String text) {
    final j = jsonDecode(text);
    final list = j is List ? j : (j is Map ? [j] : const []);
    final out = [
      for (final m in list.whereType<Map>())
        if (m['rule'] != null || m['name'] != null) TxtTocRule.fromJson(m),
    ];
    out.sort((a, b) => a.serialNumber.compareTo(b.serialNumber));
    return out;
  }

  Future<void> save() async {
    for (var i = 0; i < rules.length; i++) {
      rules[i].serialNumber = i;
    }
    final p = await SharedPreferences.getInstance();
    await p.setString(_key, jsonEncode(rules.map((e) => e.toJson()).toList()));
  }

  /// 匯入（同名的覆蓋），回傳新增與更新數
  Future<(int, int)> import(String text) async {
    var added = 0, updated = 0;
    for (final r in parse(text)) {
      final i = rules.indexWhere((e) => e.name == r.name);
      if (i >= 0) {
        r.id = rules[i].id;
        rules[i] = r;
        updated++;
      } else {
        r.id = DateTime.now().microsecondsSinceEpoch + added;
        rules.add(r);
        added++;
      }
    }
    await save();
    return (added, updated);
  }

  Future<void> resetDefaults() async {
    rules = await defaults();
    await save();
  }

  TxtTocRule? byId(int id) {
    for (final r in rules) {
      if (r.id == id) return r;
    }
    return null;
  }

  /// 自動挑規則：啟用的規則裡，在書的前段找到最多標題的那條（至少 2 個）
  TxtTocRule? pick(String text) {
    final sample = text.length > 300000 ? text.substring(0, 300000) : text;
    TxtTocRule? best;
    var max = 1;
    for (final r in rules.isEmpty ? [builtin] : rules) {
      if (!r.enable || r.bySize) continue;
      final re = r.regex;
      if (re == null) continue;
      var n = 0;
      try {
        n = re.allMatches(sample).where((m) => m.group(0)!.trim().isNotEmpty).length;
      } catch (_) {}
      if (n > max) {
        max = n;
        best = r;
      }
    }
    return best;
  }

  /// 用 JavaScript 改寫標題
  static Future<List<String>> applyTitleJs(TxtTocRule r, List<String> titles) async {
    if (r.titleJs.trim().isEmpty) return titles;
    final out = <String>[];
    for (final t in titles) {
      try {
        final v = JsEngine.instance.eval(r.titleJs, result: t);
        out.add(v == null || '$v'.trim().isEmpty ? t : '$v'.trim());
      } catch (_) {
        out.add(t);
      }
    }
    return out;
  }
}
