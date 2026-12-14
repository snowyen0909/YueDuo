import 'dart:convert';

/// Legado 3.x 書源格式（只取目前用得到的欄位，其餘原樣保留在 raw 裡，匯出時不會遺失）。
class BookSource {
  final Map<String, dynamic> raw;

  BookSource(this.raw);

  String get url => _s(raw['bookSourceUrl']);
  String get name => _s(raw['bookSourceName']);
  String get group => _s(raw['bookSourceGroup']);
  int get type => (raw['bookSourceType'] as num?)?.toInt() ?? 0;
  String get searchUrl => _s(raw['searchUrl']);
  String get exploreUrl => _s(raw['exploreUrl']);
  String get loginUrl => _s(raw['loginUrl']);
  String get loginUi => _s(raw['loginUi']);
  String get comment => _s(raw['bookSourceComment']);
  int get customOrder => (raw['customOrder'] as num?)?.toInt() ?? 0;

  bool get enabledExplore => raw['enabledExplore'] != false;
  set enabledExplore(bool v) => raw['enabledExplore'] = v;

  bool get enabled => raw['enabled'] != false;
  set enabled(bool v) => raw['enabled'] = v;

  /// 書源自訂的 HTTP 標頭，Legado 存成 JSON 字串。
  Map<String, String> get headers {
    final h = raw['header'];
    try {
      final m = h is String && h.trim().isNotEmpty ? jsonDecode(h) : h;
      if (m is Map) return m.map((k, v) => MapEntry('$k', '$v'));
    } catch (_) {}
    return {};
  }

  Map<String, String> get ruleSearch => _rule('ruleSearch');

  /// 發現頁規則；沒寫的欄位沿用搜尋規則（與 Legado 相同）。
  Map<String, String> get ruleExplore {
    final e = _rule('ruleExplore');
    if ((e['bookList'] ?? '').isEmpty) return ruleSearch;
    return {...ruleSearch, ...e..removeWhere((k, v) => v.isEmpty)};
  }
  Map<String, String> get ruleBookInfo => _rule('ruleBookInfo');
  Map<String, String> get ruleToc => _rule('ruleToc');
  Map<String, String> get ruleContent => _rule('ruleContent');

  Map<String, String> _rule(String key) {
    var r = raw[key];
    if (r is String && r.trim().startsWith('{')) {
      try {
        r = jsonDecode(r);
      } catch (_) {}
    }
    if (r is Map) return r.map((k, v) => MapEntry('$k', v == null ? '' : '$v'));
    return {};
  }

  static String _s(dynamic v) => v == null ? '' : '$v';

  Map<String, dynamic> toJson() => raw;

  /// 支援單一物件或陣列。
  static List<BookSource> parseList(String text) {
    final data = jsonDecode(text.trim());
    final list = data is List ? data : [data];
    return list
        .whereType<Map>()
        .map((m) => BookSource(Map<String, dynamic>.from(m)))
        .where((s) => s.url.isNotEmpty)
        .toList();
  }
}
