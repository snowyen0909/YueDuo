// 訂閱源的抓取：分類（sortUrl）、文章列表（規則或標準 RSS／Atom）、內文（ruleContent）。

import 'package:xml/xml.dart';

import '../models/rss_source.dart';
import 'analyze_rule.dart';
import 'analyze_url.dart';
import 'js_engine.dart';

class RssEngine {
  final RssSource source;
  RssEngine(this.source);

  /// 分類：(名稱, 網址)。sortUrl 一行一個「名稱::網址」（也可以用 && 分隔，或是 JS 算出來）
  Future<List<(String, String)>> sorts() async {
    var text = source.sortUrl.trim();
    if (text.isNotEmpty) {
      final pieces = AnalyzeRule.splitJs(text);
      if (pieces != null) {
        final v = await JsEngine.run(() {
          dynamic cur = '';
          for (final p in pieces) {
            cur = p.isJs
                ? JsEngine.instance.eval(p.text, result: cur, baseUrl: source.url, source: source.asBookSource)
                : p.text;
          }
          return cur;
        });
        text = v is List ? v.join('\n') : '${v ?? ''}';
      }
    }
    final out = <(String, String)>[];
    for (final line in text.split(RegExp(r'\n|&&'))) {
      final l = line.trim();
      if (l.isEmpty) continue;
      final i = l.indexOf('::');
      if (i < 0) {
        out.add((source.name, l));
      } else {
        out.add((l.substring(0, i).trim(), l.substring(i + 2).trim()));
      }
    }
    if (out.isEmpty) out.add((source.name, source.url));
    return out;
  }

  /// 文章列表；回傳 (文章, 下一頁網址或 null)
  Future<(List<RssArticle>, String?)> articles(String sortUrl, {int page = 1}) async {
    final bs = source.asBookSource;
    final res = await JsEngine.run(() async {
      final au = AnalyzeUrl(sortUrl, baseUrl: source.url, page: page, headers: bs.headers, source: bs);
      return au.getStrResponse();
    });
    var rule = source.ruleArticles.trim();
    if (rule.isEmpty) return (parseFeed(res.body, res.url), null);
    var reverse = false;
    if (rule.startsWith('-')) {
      reverse = true;
      rule = rule.substring(1);
    }
    if (rule.startsWith('+')) rule = rule.substring(1);
    return JsEngine.run(() {
      final ar = AnalyzeRule(res.body, baseUrl: res.url, source: bs);
      final items = ar.getElements(rule);
      final list = <RssArticle>[];
      for (final it in items) {
        final c = ar.child(it);
        final title = c.getString(source.ruleTitle);
        final link = c.getString(source.ruleLink, isUrl: true);
        if (title.isEmpty && link.isEmpty) continue;
        list.add(RssArticle(
          title: title,
          link: link,
          pubDate: source.rulePubDate.isEmpty ? '' : c.getString(source.rulePubDate),
          description: source.ruleDescription.isEmpty ? '' : _plain(c.getString(source.ruleDescription)),
          image: source.ruleImage.isEmpty ? '' : c.getString(source.ruleImage, isUrl: true),
        ));
      }
      String? next;
      final np = source.ruleNextPage.trim();
      if (np.isNotEmpty) {
        if (np.toUpperCase() == 'PAGE') {
          next = sortUrl.contains('{{page') || sortUrl.contains('<') ? sortUrl : null;
        } else {
          final n = ar.getString(np, isUrl: true);
          if (n.isNotEmpty && n != res.url) next = n;
        }
      }
      return (reverse ? list.reversed.toList() : list, next);
    });
  }

  /// 內文 HTML；沒有 ruleContent 時回傳 null（直接開網頁）
  Future<String?> content(RssArticle a) async {
    final rule = source.ruleContent.trim();
    if (rule.isEmpty || a.link.isEmpty) return null;
    final bs = source.asBookSource;
    return JsEngine.run(() async {
      final res = await AnalyzeUrl(a.link, baseUrl: source.url, headers: bs.headers, source: bs).getStrResponse();
      return AnalyzeRule(res.body, baseUrl: res.url, source: bs).getString(rule);
    });
  }

  static String _plain(String html) => html
      .replaceAll(RegExp(r'<[^>]+>'), ' ')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  /// 標準 RSS 2.0／Atom
  static List<RssArticle> parseFeed(String body, String base) {
    final XmlDocument doc;
    try {
      doc = XmlDocument.parse(body.trim());
    } catch (_) {
      return const [];
    }
    String text(XmlElement e, List<String> names) {
      for (final n in names) {
        final c = e.findElements(n).firstOrNull ?? e.descendants.whereType<XmlElement>().where((x) => x.name.qualified == n).firstOrNull;
        if (c != null && c.innerText.trim().isNotEmpty) return c.innerText.trim();
      }
      return '';
    }

    String image(XmlElement e, String desc) {
      for (final x in e.descendants.whereType<XmlElement>()) {
        final n = x.name.qualified;
        if ((n == 'enclosure' && (x.getAttribute('type') ?? '').startsWith('image')) ||
            n == 'media:thumbnail' ||
            (n == 'media:content' && (x.getAttribute('medium') == 'image' || (x.getAttribute('type') ?? '').startsWith('image')))) {
          final u = x.getAttribute('url');
          if (u != null && u.isNotEmpty) return u;
        }
      }
      return RegExp(r'''<img[^>]+src=["']([^"']+)''').firstMatch(desc)?.group(1) ?? '';
    }

    final out = <RssArticle>[];
    final items = doc.findAllElements('item').toList();
    if (items.isNotEmpty) {
      for (final it in items) {
        final desc = text(it, ['content:encoded', 'description']);
        out.add(RssArticle(
          title: _plain(text(it, ['title'])),
          link: AnalyzeRule.absoluteUrl(base, text(it, ['link', 'guid'])),
          pubDate: text(it, ['pubDate', 'dc:date']),
          description: _plain(desc),
          image: image(it, desc),
        ));
      }
      return out;
    }
    for (final en in doc.findAllElements('entry')) {
      final linkEl = en.findElements('link').where((l) => (l.getAttribute('rel') ?? 'alternate') == 'alternate').firstOrNull ??
          en.findElements('link').firstOrNull;
      final desc = text(en, ['content', 'summary']);
      out.add(RssArticle(
        title: _plain(text(en, ['title'])),
        link: AnalyzeRule.absoluteUrl(base, linkEl?.getAttribute('href') ?? ''),
        pubDate: text(en, ['updated', 'published']),
        description: _plain(desc),
        image: image(en, desc),
      ));
    }
    return out;
  }
}
