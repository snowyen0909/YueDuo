// 淨化規則（Legado 的「替換淨化」）：把正文或章名裡的廣告、雜訊換掉或刪掉。
// 匯入／匯出格式與 Legado 相同，可以直接用 Legado 的淨化規則 JSON。

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/book.dart';

class ReplaceRule {
  // 匯入多條沒有 id 的規則時，系統時鐘可能連續回傳同一個值。
  static int _lastId = 0;
  static int _nextId() {
    final now = DateTime.now().microsecondsSinceEpoch;
    return _lastId = now > _lastId ? now : _lastId + 1;
  }

  int id;
  String name;
  String group;
  String pattern;
  String replacement;

  /// 作用範圍：空白＝全局；否則是書名或書源網址（可用逗號分隔多個）
  String scope;
  bool scopeTitle;
  bool scopeContent;
  bool isEnabled;
  bool isRegex;
  int order;

  ReplaceRule({
    int? id,
    this.name = '',
    this.group = '',
    this.pattern = '',
    this.replacement = '',
    this.scope = '',
    this.scopeTitle = false,
    this.scopeContent = true,
    this.isEnabled = true,
    this.isRegex = false,
    this.order = 0,
  }) : id = id ?? _nextId();

  factory ReplaceRule.fromJson(Map<String, dynamic> m) {
    bool b(Object? v, bool d) => v == null ? d : (v == true || v == 1 || v == 'true');
    return ReplaceRule(
      id: (m['id'] as num?)?.toInt(),
      name: '${m['name'] ?? ''}',
      group: '${m['group'] ?? ''}',
      pattern: '${m['pattern'] ?? ''}',
      replacement: '${m['replacement'] ?? ''}',
      scope: '${m['scope'] ?? ''}',
      scopeTitle: b(m['scopeTitle'], false),
      scopeContent: b(m['scopeContent'], true),
      isEnabled: b(m['isEnabled'], true),
      isRegex: b(m['isRegex'], false),
      order: (m['order'] as num?)?.toInt() ?? (m['serialNumber'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'group': group,
        'pattern': pattern,
        'replacement': replacement,
        'scope': scope,
        'scopeTitle': scopeTitle,
        'scopeContent': scopeContent,
        'isEnabled': isEnabled,
        'isRegex': isRegex,
        'order': order,
      };

  List<String> get scopes => scope.split(RegExp(r'[,;，；\n]')).map((e) => e.trim()).where((e) => e.isNotEmpty).toList();

  /// 作用範圍的種類：global / book / source
  String get scopeKind {
    final s = scopes;
    if (s.isEmpty) return 'global';
    return s.any((e) => e.contains('://')) ? 'source' : 'book';
  }

  bool appliesTo(Book? b) {
    final s = scopes;
    if (s.isEmpty) return true;
    if (b == null) return false;
    return s.any((e) => e == b.name || e == b.origin || (e.contains('://') && b.origin.startsWith(e)));
  }

  RegExp? _re;
  String? _reFor;

  /// 正則寫錯時回傳 null
  RegExp? get regex {
    if (_reFor != pattern) {
      _reFor = pattern;
      try {
        _re = RegExp(pattern, multiLine: true);
      } catch (_) {
        _re = null;
      }
    }
    return _re;
  }

  String apply(String text) {
    if (pattern.isEmpty) return text;
    if (!isRegex) return text.replaceAll(pattern, replacement);
    final re = regex;
    if (re == null) return text;
    try {
      return text.replaceAllMapped(re, (m) => replacement.replaceAllMapped(RegExp(r'\$(\d+)'), (g) {
            final n = int.parse(g[1]!);
            return n <= m.groupCount ? (m.group(n) ?? '') : g[0]!;
          }));
    } catch (_) {
      return text;
    }
  }
}

class ReplaceRules extends ChangeNotifier {
  ReplaceRules._();
  static final instance = ReplaceRules._();

  List<ReplaceRule> rules = [];

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    try {
      rules = parse(p.getString('replaceRules') ?? '[]');
    } catch (_) {
      rules = [];
    }
    notifyListeners();
  }

  Future<void> save() async {
    rules.sort((a, b) => a.order.compareTo(b.order));
    final p = await SharedPreferences.getInstance();
    await p.setString('replaceRules', jsonEncode(rules.map((e) => e.toJson()).toList()));
    notifyListeners();
  }

  static List<ReplaceRule> parse(String text) {
    final data = jsonDecode(text);
    final list = data is List ? data : [data];
    return list.whereType<Map>().map((m) => ReplaceRule.fromJson(Map<String, dynamic>.from(m))).where((r) => r.pattern.isNotEmpty).toList();
  }

  /// 匯入（同 id 或同名同規則的覆蓋）；回傳匯入幾條
  Future<int> import(String text) async {
    final list = parse(text);
    for (final r in list) {
      final i = rules.indexWhere((e) => e.id == r.id || (e.name == r.name && e.pattern == r.pattern));
      i >= 0 ? rules[i] = r : rules.add(r);
    }
    await save();
    return list.length;
  }

  Future<void> put(ReplaceRule r) async {
    final i = rules.indexWhere((e) => e.id == r.id);
    i >= 0 ? rules[i] = r : rules.add(r);
    await save();
  }

  Future<void> remove(Iterable<ReplaceRule> list) async {
    final ids = list.map((e) => e.id).toSet();
    rules.removeWhere((e) => ids.contains(e.id));
    await save();
  }

  String exportJson([Iterable<ReplaceRule>? list]) =>
      const JsonEncoder.withIndent('  ').convert((list ?? rules).map((e) => e.toJson()).toList());

  Iterable<ReplaceRule> _active(Book? b) => rules.where((r) => r.isEnabled && r.appliesTo(b));

  String applyContent(Book? b, String text) {
    var out = text;
    for (final r in _active(b)) {
      if (r.scopeContent) out = r.apply(out);
    }
    return out;
  }

  String applyTitle(Book? b, String title) {
    var out = title;
    for (final r in _active(b)) {
      if (r.scopeTitle) out = r.apply(out);
    }
    return out;
  }

  List<String> get groups => {
        for (final r in rules)
          for (final g in r.group.split(RegExp(r'[,，]')))
            if (g.trim().isNotEmpty) g.trim(),
      }.toList();
}
