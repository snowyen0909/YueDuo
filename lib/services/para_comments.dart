import 'dart:convert';

import 'package:html/parser.dart' as html_parser;

/// 段落評論（段評）資料：掛在某個段落末尾的氣泡按鈕。
class ParaComment {
  final String count;
  final String url;
  final String title;
  const ParaComment({required this.count, required this.url, required this.title});

  /// 顯示用的精簡數量（超過 999 顯示 999+）
  String get displayCount {
    final n = int.tryParse(count.trim());
    if (n == null) return count.trim().isEmpty ? '評' : count.trim();
    return n > 999 ? '999+' : '$n';
  }
}

/// 獨立成行的評論卡片（神評論／本章說）。
class ParaCommentCard {
  final String url;
  final String title;
  final String subtitle;
  final String imageUrl;
  const ParaCommentCard({
    required this.url,
    required this.title,
    this.subtitle = '',
    this.imageUrl = '',
  });
}

/// 小說閱讀器的段評／神評論／本章說解析與標記轉換。
///
/// 支援常見 Legado／源閱（iOS）與改版閱讀書源的段評輸出格式：
/// 1. 源閱 iOS `<comment count="42" onPress="java.showReadingBrowser('url','title')">`
/// 2. 原始 `<comment ident="url" count="42" />`
/// 3. 源閱 iOS 神評論／本章說 `<img onPress="java.showReadingBrowser('url','title')" src="...">`
/// 4. 安卓／改版閱讀 `<img src="...,{\"click\":\"showCmt('url', ...)\"}">` 或 `{"js":"showCmt(...)"}`
///
/// 網址以 Base64URL 編碼放進標記裡，避免被繁簡轉換（ChineseConvert）或淨化規則改壞參數。
class ParaComments {
  static const _inlineStart = '⟦CMT|';
  static const _cardStart = '⟦CMT_CARD|';
  static const _end = '⟧';

  static final _anyMarkerRe = RegExp(r'⟦CMT(?:_CARD)?\|[^⟧]*⟧');
  static final _inlineRe = RegExp(r'⟦CMT\|([^|⟧]*)\|([^|⟧]+)\|([^⟧]*)⟧');
  static final _cardRe = RegExp(r'^[\s　\u00A0]*⟦CMT_CARD\|([^|⟧]+)\|([^|⟧]*)\|([^|⟧]*)\|([^⟧]*)⟧[\s　\u00A0]*$');

  static final _commentTagRe = RegExp(r'<comment\b([^>]*)/?>(?:</comment>)?', caseSensitive: false);
  static final _imgTagRe = RegExp(r'<img\b([^>]*)/?>', caseSensitive: false);

  static String _enc(String s) => s.isEmpty ? '' : base64Url.encode(utf8.encode(s));

  static String _dec(String s) {
    if (s.isEmpty) return '';
    try {
      final raw = utf8.decode(base64Url.decode(base64Url.normalize(s)), allowMalformed: true);
      // 自動修復先前快取中被 HTML5 解析器誤轉成 ¶ (U+00B6) 的 &para 查詢參數
      return raw.contains('¶') ? raw.replaceAll('¶', '&para') : raw;
    } catch (_) {
      return '';
    }
  }

  static String _cleanField(String s) => s.replaceAll('|', ' ').replaceAll(_end, '').replaceAll('\n', ' ').trim();

  static String encodeInline(ParaComment c) =>
      '$_inlineStart${_cleanField(c.count)}|${_enc(c.url)}|${_cleanField(c.title)}$_end';

  static String encodeCard(ParaCommentCard c) =>
      '$_cardStart${_enc(c.url)}|${_cleanField(c.title)}|${_cleanField(c.subtitle)}|${_enc(c.imageUrl)}$_end';

  /// 僅還原標準 HTML 屬性跳脫字元，避免 HTML5 parser 把 URL 裡的 `&para_index` / `&para` 誤轉成 `¶`。
  static String _unescapeAttr(String s) {
    if (!s.contains('&')) return s;
    return s
        .replaceAll('&quot;', '"')
        .replaceAll('&#34;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&apos;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&amp;', '&');
  }

  static String? _attr(String attrs, String name) {
    final dq = RegExp('$name\\s*=\\s*"([^"]*)"', caseSensitive: false).firstMatch(attrs);
    if (dq != null) return _unescapeAttr(dq.group(1)!);
    final sq = RegExp("$name\\s*=\\s*'([^']*)'", caseSensitive: false).firstMatch(attrs);
    if (sq != null) return _unescapeAttr(sq.group(1)!);
    return null;
  }

  /// 從 `java.showReadingBrowser('url','title')` / `showCmt('url','src','title')` 等動作取出 (url, title)。
  static (String, String)? _extractActionUrlAndTitle(String action) {
    final s = _unescapeAttr(action);
    // 支援 showReadingBrowser / startBrowser / startBrowserDp / showBrowser / showCmt 等呼叫
    final call = RegExp(
      r'''(?:showReadingBrowser|startBrowserDp|startBrowser|showBrowser|showCmt)\s*\(([^)]*)\)''',
      caseSensitive: false,
    ).firstMatch(s);
    final argsStr = call != null ? call.group(1)! : s;
    final args = <String>[];
    for (final m in RegExp(r'''['"]([^'"]*)['"]''').allMatches(argsStr)) {
      args.add((m.group(1) ?? '').trim());
    }
    if (args.isEmpty) return null;
    final url = args.first;
    if (!url.startsWith('http://') && !url.startsWith('https://')) return null;
    final title = args.length >= 3
        ? '${args[1]}${args[2]}'.trim()
        : (args.length >= 2 ? args[1].trim() : '');
    return (url, title);
  }

  /// 若 `src` 是 `data:image/svg+xml;base64,...`，嘗試取出裡面的文字標籤作為副標或計數。
  static String _svgText(String src) {
    final idx = src.indexOf('base64,');
    if (!src.startsWith('data:image/svg+xml') || idx < 0) return '';
    try {
      final b64 = src.substring(idx + 7).split(',').first.trim();
      final xml = utf8.decode(base64.decode(base64.normalize(b64)), allowMalformed: true);
      final texts = <String>[];
      for (final m in RegExp(r'<text\b[^>]*>([\s\S]*?)</text>', caseSensitive: false).allMatches(xml)) {
        final t = (html_parser.parseFragment(m.group(1) ?? '').text ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
        if (t.isNotEmpty) texts.add(t);
      }
      return texts.join(' · ');
    } catch (_) {
      return '';
    }
  }

  static bool _isRasterHttpUrl(String src) {
    final s = src.trim().toLowerCase();
    if (!s.startsWith('http://') && !s.startsWith('https://')) return false;
    final path = Uri.tryParse(s)?.path.toLowerCase() ?? s;
    if (path.endsWith('.svg') || path.contains('review_svg')) return false;
    return true;
  }

  /// 在 [HtmlFormatter.format] 移除 HTML 標籤之前呼叫，把段評／神評論／本章說轉成純文字標記保留下來。
  static String preprocessHtml(String html) {
    if (!html.contains('<comment') && !html.contains('<img') && !html.contains('<IMG')) {
      return html;
    }
    var out = html;

    // 1. <comment count="42" onPress="java.showReadingBrowser('...','番茄段评')">
    //    或 <comment ident="https://..." count="42" />
    out = out.replaceAllMapped(_commentTagRe, (m) {
      final attrs = m.group(1) ?? '';
      final count = (_attr(attrs, 'count') ?? '').trim();
      final onPress = _attr(attrs, 'onPress');
      final ident = _attr(attrs, 'ident');
      String url = '';
      String title = '段評';
      if (onPress != null && onPress.isNotEmpty) {
        final parsed = _extractActionUrlAndTitle(onPress);
        if (parsed != null) {
          url = parsed.$1;
          if (parsed.$2.isNotEmpty) title = parsed.$2;
        }
      }
      if (url.isEmpty && ident != null && (ident.startsWith('http://') || ident.startsWith('https://'))) {
        url = ident;
      }
      if (url.isEmpty) return '';
      return encodeInline(ParaComment(count: count.isEmpty ? '評' : count, url: url, title: title));
    });

    // 2. <img onPress="java.showReadingBrowser('...','番茄本章说')" src="...">
    //    或安卓／改版閱讀 <img src="data:image/svg+xml;base64,...,{&quot;click&quot;:&quot;showCmt('url','番茄','段评')&quot;,&quot;style&quot;:&quot;text&quot;}">
    out = out.replaceAllMapped(_imgTagRe, (m) {
      final attrs = m.group(1) ?? '';
      final onPress = _attr(attrs, 'onPress');
      final src = (_attr(attrs, 'src') ?? '').trim();

      // 2a. iOS rs-native onPress 圖片（神評論／本章說）
      if (onPress != null && onPress.isNotEmpty) {
        final parsed = _extractActionUrlAndTitle(onPress);
        if (parsed != null) {
          final url = parsed.$1;
          final rawTitle = parsed.$2;
          final svgTxt = _svgText(src);
          final isChapterReview = rawTitle.contains('本章') || url.contains('get_review');
          final title = rawTitle.isNotEmpty ? rawTitle : (isChapterReview ? '本章說' : '神評論');
          final imgUrl = _isRasterHttpUrl(src) ? src : '';
          return '\n${encodeCard(ParaCommentCard(url: url, title: title, subtitle: svgTxt, imageUrl: imgUrl))}\n';
        }
      }

      // 2b. 安卓／改版閱讀：src 尾端附帶 ,{"click":"showCmt(...)"} 或 ,{"js":"showCmt(...)"}
      // 某些書源會在雙引號屬性裡直接夾未跳脫的雙引號，因此同時檢查完整 attrs
      final fallbackSrc = (src.contains('showCmt(') ||
              src.contains('showReadingBrowser(') ||
              src.contains('startBrowser('))
          ? src
          : attrs;
      if (fallbackSrc.contains('showCmt(') ||
          fallbackSrc.contains('showReadingBrowser(') ||
          fallbackSrc.contains('startBrowser(')) {
        final parsed = _extractActionUrlAndTitle(fallbackSrc);
        if (parsed != null) {
          final url = parsed.$1;
          final title = parsed.$2.isNotEmpty ? parsed.$2 : '段評';
          final isInlineStyle = RegExp(r'''['"]style['"]\s*:\s*['"]text['"]''', caseSensitive: false).hasMatch(fallbackSrc);
          final svgTxt = _svgText(src);
          if (isInlineStyle) {
            final cnt = svgTxt.isNotEmpty ? svgTxt : '評';
            return encodeInline(ParaComment(count: cnt, url: url, title: title));
          }
          final cleanImg = src.split(',{').first.trim();
          final imgUrl = _isRasterHttpUrl(cleanImg) ? cleanImg : '';
          return '\n${encodeCard(ParaCommentCard(url: url, title: title, subtitle: svgTxt, imageUrl: imgUrl))}\n';
        }
      }

      return m.group(0)!;
    });

    return out;
  }

  /// 若整行是獨立評論卡片（神評論／本章說），回傳 [ParaCommentCard]；否則 null。
  static ParaCommentCard? parseCardLine(String line) {
    if (!line.contains(_cardStart)) return null;
    final m = _cardRe.firstMatch(line);
    if (m == null) return null;
    final url = _dec(m.group(1) ?? '');
    if (url.isEmpty) return null;
    final title = (m.group(2) ?? '').trim();
    final subtitle = (m.group(3) ?? '').trim();
    final imgUrl = _dec(m.group(4) ?? '');
    return ParaCommentCard(
      url: url,
      title: title.isEmpty ? '評論' : title,
      subtitle: subtitle,
      imageUrl: imgUrl,
    );
  }

  /// 從一般段落拆出乾淨正文與末尾的段評氣泡（若無則 comment 為 null）。
  /// 乾淨正文是原字串的前綴，因此字元索引與正文 offset 完全對齊（供朗讀高亮使用）。
  static (String, ParaComment?) extractInline(String line) {
    if (!line.contains(_inlineStart)) return (line, null);
    final m = _inlineRe.firstMatch(line);
    if (m == null) return (line, null);
    final url = _dec(m.group(2) ?? '');
    final count = (m.group(1) ?? '').trim();
    final title = (m.group(3) ?? '').trim();
    final clean = line.replaceAll(_inlineRe, '').trimRight();
    if (url.isEmpty) return (clean, null);
    return (
      clean,
      ParaComment(
        count: count.isEmpty ? '評' : count,
        url: url,
        title: title.isEmpty ? '段評' : title,
      ),
    );
  }

  /// 移除所有段評／卡片標記（供書籤摘要、複製、顯示純文字使用）。
  static String strip(String text) {
    if (!text.contains('⟦CMT')) return text;
    return text.replaceAll(_anyMarkerRe, '');
  }

  /// 以等長空白取代所有標記（供朗讀斷句使用：跳過標記不唸出，同時保留與原文完全一致的字元偏移量）。
  static String maskForTts(String text) {
    if (!text.contains('⟦CMT')) return text;
    return text.replaceAllMapped(_anyMarkerRe, (m) => ' ' * (m.end - m.start));
  }
}
