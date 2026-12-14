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
