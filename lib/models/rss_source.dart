// 閱讀（Legado）的訂閱源：sourceUrl、sortUrl（分類）、ruleArticles 等規則；
// 沒寫 ruleArticles 的就是一般 RSS／Atom。

import 'dart:convert';

import 'book_source.dart';

class RssSource {
  final Map<String, dynamic> raw;
  RssSource(this.raw);

  String _s(String k) => raw[k] == null ? '' : '${raw[k]}';

  String get url => _s('sourceUrl');
  String get name => _s('sourceName').isEmpty ? url : _s('sourceName');
  String get icon => _s('sourceIcon');
  String get group => _s('sourceGroup');
  String get comment => _s('sourceComment');
  bool get enabled => raw['enabled'] != false;
  set enabled(bool v) => raw['enabled'] = v;
  bool get singleUrl => raw['singleUrl'] == true;
  String get sortUrl => _s('sortUrl');
  String get ruleArticles => _s('ruleArticles');
  String get ruleNextPage => _s('ruleNextPage');
  String get ruleTitle => _s('ruleTitle');
  String get rulePubDate => _s('rulePubDate');
  String get ruleDescription => _s('ruleDescription');
  String get ruleImage => _s('ruleImage');
  String get ruleLink => _s('ruleLink');
  String get ruleContent => _s('ruleContent');
  int get articleStyle => (raw['articleStyle'] as num?)?.toInt() ?? 0;

  /// 用書源的引擎（網址、規則、JS 的 source 物件）來跑訂閱源
  late final BookSource asBookSource = BookSource({
    'bookSourceUrl': url,
    'bookSourceName': name,
    'bookSourceGroup': group,
    if (raw['header'] != null) 'header': raw['header'],
    if (raw['jsLib'] != null) 'jsLib': raw['jsLib'],
    if (raw['loginUrl'] != null) 'loginUrl': raw['loginUrl'],
    if (raw['loginUi'] != null) 'loginUi': raw['loginUi'],
    if (raw['loginCheckJs'] != null) 'loginCheckJs': raw['loginCheckJs'],
    'enabledCookieJar': raw['enabledCookieJar'] ?? true,
  });

  Map<String, dynamic> toJson() => raw;

  /// 判斷一段 JSON 是不是訂閱源（有 sourceUrl、沒有 bookSourceUrl）
  static bool looksLike(Map m) => m.containsKey('sourceUrl') && !m.containsKey('bookSourceUrl');

  static List<RssSource> parseList(String text) {
    final data = jsonDecode(text.trim());
    final list = data is List ? data : [data];
    return list
        .whereType<Map>()
        .where(looksLike)
        .map((m) => RssSource(Map<String, dynamic>.from(m)))
        .where((s) => s.url.isNotEmpty)
        .toList();
  }
}

class RssArticle {
  final String title, link, pubDate, description, image;
  RssArticle({required this.title, required this.link, this.pubDate = '', this.description = '', this.image = ''});
}
