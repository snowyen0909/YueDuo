import 'package:flutter/material.dart';

import '../../services/local_book.dart' show imageOfLine;
import '../../services/para_comments.dart';

/// 一頁裡的一段文字（可能是完整段落，也可能是跨頁段落的一部分）。
class PageItem {
  final String text;
  final bool isTitle;
  final double gapAfter;

  /// 這段文字第一個字在正文中的位置（標題為 -1），朗讀高亮用
  final int offset;

  /// 插圖（整頁顯示）
  final String? image;

  /// 段落末尾的段評氣泡
  final ParaComment? comment;

  /// 獨立成行的評論卡片（神評論／本章說）
  final ParaCommentCard? commentCard;

  /// 段落首行縮排兩格（僅套用於該段的第一個片段）
  final bool indent;

  PageItem(
    this.text, {
    this.isTitle = false,
    this.gapAfter = 0,
    this.offset = -1,
    this.image,
    this.comment,
    this.commentCard,
    this.indent = false,
  });
}

class TextPage {
  final List<PageItem> items;

  /// 本頁第一個字在正文中的位置（用來記錄進度、朗讀定位）
  final int start;
  final int end;
  TextPage(this.items, this.start, this.end);
}

class ReaderStyle {
  final double fontSize;
  final double lineHeight;
  final double paraSpacing;
  final Color color;

  /// 量字與畫字必須用同一個字型，否則換行位置不同會溢出
  final String? fontFamily;

  /// 是否對每段首行統一縮排兩格（每本書可獨立開關）
  final bool paraIndent;

  const ReaderStyle({
    required this.fontSize,
    required this.lineHeight,
    required this.paraSpacing,
    required this.color,
    this.fontFamily,
    this.paraIndent = false,
  });

  // inherit: false —— 不吃主題的預設文字樣式（例如 Material 3 的 leadingDistribution），
  // 這樣 TextPainter 量出來的高度和畫面上的 Text 完全一致。
  TextStyle _style(double size, double h, FontWeight w) => TextStyle(
        inherit: false,
        fontSize: size,
        height: h,
        color: color,
        fontWeight: w,
        letterSpacing: w == FontWeight.w400 ? 0.4 : 0,
        fontFamily: fontFamily,
        leadingDistribution: TextLeadingDistribution.even,
        textBaseline: TextBaseline.alphabetic,
      );
  StrutStyle _strut(double size, double h) => StrutStyle(
        fontSize: size,
        height: h,
        forceStrutHeight: true,
        fontFamily: fontFamily,
        leadingDistribution: TextLeadingDistribution.even,
      );

  TextStyle get body => _style(fontSize, lineHeight, FontWeight.w400);
  StrutStyle get bodyStrut => _strut(fontSize, lineHeight);
  TextStyle get title => _style(fontSize * 1.35, 1.5, FontWeight.w700);
  StrutStyle get titleStrut => _strut(fontSize * 1.35, 1.5);
  double get gap => fontSize * paraSpacing;
}

class _PageCacheEntry {
  final String title, content;
  final List<TextPage> pages;
  _PageCacheEntry(this.title, this.content, this.pages);
}

final _pageCache = <String, _PageCacheEntry>{};

/// 排版結果快取：同一章、同樣的版面與字型參數直接拿上次的結果
/// （來回換章、開關選單、回到剛讀過的書都不用重排）。
List<TextPage> paginateCached(String title, String content, Size size, ReaderStyle style) {
  final key = '${Object.hash(title, content)}|${content.length}|${size.width.round()}x${size.height.round()}|'
      '${style.fontSize}|${style.lineHeight}|${style.paraSpacing}|${style.fontFamily}|${style.paraIndent}';
  final hit = _pageCache.remove(key);
  if (hit != null && hit.title == title && hit.content == content) {
    _pageCache[key] = hit;
    return hit.pages;
  }
  final pages = paginate(title, content, size, style);
  _pageCache[key] = _PageCacheEntry(title, content, pages);
  while (_pageCache.length > 24) {
    _pageCache.remove(_pageCache.keys.first);
  }
  return pages;
}

/// 依可用區域大小把章節排成多頁。
/// 每一段用 TextPainter 量出換行位置，一行一行塞進頁面，頁面塞滿就換頁；
/// 畫面上用同樣的字型與行高顯示，所以換行位置一致。
List<TextPage> paginate(String title, String content, Size size, ReaderStyle style) {
  final pages = <TextPage>[];
  var items = <PageItem>[];
  var used = 0.0;
  var pageStart = 0;
  var lastEnd = 0;

  void flush() {
    if (items.isEmpty) return;
    pages.add(TextPage(items, pageStart, lastEnd));
    items = [];
    used = 0;
    pageStart = lastEnd;
  }

  void addBlock(String text, TextStyle ts, StrutStyle strut, bool isTitle, double gapAfter, int offset,
      {ParaComment? comment, bool indent = false}) {
    final badgeW = comment == null ? 0.0 : commentBadgeWidth(comment, style.fontSize);
    final badgeH = comment == null ? 0.0 : commentBadgeHeight(style.fontSize);
    final badgeSpanSize = Size(badgeW + 6, badgeH);
    final indentW = style.fontSize * 2;

    InlineSpan buildSpan(String s, {required bool withIndent, required bool withBadge}) {
      if (!withIndent && (!withBadge || comment == null)) return TextSpan(text: s, style: ts);
      return TextSpan(style: ts, children: [
        if (withIndent)
          WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            child: SizedBox(width: indentW, height: 1),
          ),
        if (s.isNotEmpty) TextSpan(text: s),
        if (withBadge && comment != null)
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: SizedBox(width: badgeSpanSize.width, height: badgeSpanSize.height),
          ),
      ]);
    }

    List<PlaceholderDimensions> placeholdersFor({required bool withIndent, required bool withBadge}) => [
          if (withIndent)
            PlaceholderDimensions(
              size: Size(indentW, 1),
              alignment: PlaceholderAlignment.baseline,
              baseline: TextBaseline.alphabetic,
            ),
          if (withBadge && comment != null)
            PlaceholderDimensions(size: badgeSpanSize, alignment: PlaceholderAlignment.middle),
        ];

    final tp = TextPainter(
      text: buildSpan(text, withIndent: indent, withBadge: comment != null),
      textDirection: TextDirection.ltr,
      strutStyle: strut,
      textScaler: TextScaler.noScaling,
    );
    final initPh = placeholdersFor(withIndent: indent, withBadge: comment != null);
    if (initPh.isNotEmpty) tp.setPlaceholderDimensions(initPh);
    tp.layout(maxWidth: size.width);
    final lines = tp.computeLineMetrics();
    if (lines.isEmpty) {
      tp.dispose();
      return;
    }
    // 每一行的起始字元位置（若含首行縮排 WidgetSpan，原始偏移多 1）；
    // 用到才算：整段放得下時只需要第一行，省掉逐行查詢
    final starts = <int>[];
    var top = 0.0;
    int startOf(int k) {
      while (starts.length <= k) {
        final l = lines[starts.length];
        final pos = tp.getPositionForOffset(Offset(0, top + l.height / 2)).offset;
        starts.add(tp.getLineBoundary(TextPosition(offset: pos)).start);
        top += l.height;
      }
      return starts[k];
    }

    int toTextIdx(int raw) => (indent ? raw - 1 : raw).clamp(0, text.length);

    double measure(String frag, {required bool withIndent, required bool withBadge}) {
      final p = TextPainter(
        text: buildSpan(frag, withIndent: withIndent, withBadge: withBadge),
        textDirection: TextDirection.ltr,
        strutStyle: strut,
        textScaler: TextScaler.noScaling,
      );
      final ph = placeholdersFor(withIndent: withIndent, withBadge: withBadge);
      if (ph.isNotEmpty) p.setPlaceholderDimensions(ph);
      p.layout(maxWidth: size.width);
      final h = p.height;
      p.dispose();
      return h;
    }

    var i = 0;
    while (i < lines.length) {
      final avail = size.height - used;
      var take = 0;
      var h = 0.0;
      while (i + take < lines.length && h + lines[i + take].height <= avail + 0.5) {
        h += lines[i + take].height;
        take++;
      }
      if (take == 0 && items.isNotEmpty) {
        flush();
        continue;
      }
      if (take == 0) take = 1; // 單行就比整頁高（極端字級），硬塞
      // 逐行加總的高度會比實際排版略小（行距的上下留白），用實際排版高度再確認一次
      late String frag;
      late int lineStart;
      late int to;
      late bool complete;
      final fragIndent = indent && i == 0;
      while (true) {
        final endLine = i + take - 1;
        complete = endLine == lines.length - 1;
        lineStart = toTextIdx(startOf(i));
        to = complete ? text.length : toTextIdx(startOf(endLine + 1));
        frag = lineStart <= to ? text.substring(lineStart, to).trimRight() : '';
        // 整段一次放得下（最常見）：跟上面排過的完全一樣，直接用整段高度，省掉第二次排版
        h = (i == 0 && complete && lineStart == 0 && frag.length == text.length)
            ? tp.height
            : measure(frag, withIndent: fragIndent, withBadge: complete);
        if (used + h <= size.height + 0.5 || take == 1) break;
        take--;
      }
      if (used + h > size.height + 0.5 && items.isNotEmpty) {
        flush();
        continue;
      }
      items.add(PageItem(
        frag,
        isTitle: isTitle,
        gapAfter: complete ? gapAfter : 0,
        offset: isTitle ? -1 : offset + lineStart,
        comment: complete ? comment : null,
        indent: fragIndent,
      ));
      if (!isTitle) lastEnd = offset + to;
      used += h + (complete ? gapAfter : 0);
      i += take;
      if (!complete) flush();
    }
    tp.dispose();
  }

  if (title.isNotEmpty) {
    addBlock(title, style.title, style.titleStrut, true, style.gap * 2, 0);
  }
  var offset = 0;
  for (final para in content.split('\n')) {
    final img = imageOfLine(para);
    if (img != null) {
      // 插圖自己一頁
      flush();
      pageStart = offset;
      items.add(PageItem('', image: img, offset: offset));
      lastEnd = offset + para.length;
      flush();
    } else if (ParaComments.parseCardLine(para) case final card?) {
      final cardH = commentCardHeight(card);
      if (used + cardH > size.height + 0.5 && items.isNotEmpty) {
        flush();
      }
      items.add(PageItem('', commentCard: card, gapAfter: style.gap, offset: offset));
      lastEnd = offset + para.length;
      used += cardH + style.gap;
    } else if (para.trim().isNotEmpty) {
      final (clean, cmt) = ParaComments.extractInline(para);
      if (clean.trim().isNotEmpty || cmt != null) {
        if (style.paraIndent && clean.trim().isNotEmpty) {
          final lead = leadingIndentLength(clean);
          addBlock(
            clean.substring(lead),
            style.body,
            style.bodyStrut,
            false,
            style.gap,
            offset + lead,
            comment: cmt,
            indent: true,
          );
        } else {
          addBlock(clean, style.body, style.bodyStrut, false, style.gap, offset, comment: cmt);
        }
      }
    }
    offset += para.length + 1;
  }
  flush();
  if (pages.isEmpty) pages.add(TextPage([PageItem('（本章沒有內容）')], 0, 0));
  return pages;
}

/// 解析某本書實際是否套用「段首縮排兩格」（單本設定優先，未設定時跟隨全域開關）
bool resolveBookParaIndent(Map<String, dynamic> settings, String bookUrl) {
  final map = settings['bookParaIndentMap'];
  if (map is Map && map.containsKey(bookUrl)) {
    return map[bookUrl] == true;
  }
  final legacy = settings['bookParaIndent'];
  if (legacy is List && legacy.any((e) => '$e' == bookUrl)) {
    return true;
  }
  return settings['globalParaIndent'] == true;
}

/// 計算段落開頭既有空白字元數（半形／全形空格、Tab、不換行空格），避免套用縮排時重複變四格
int leadingIndentLength(String s) {
  var i = 0;
  while (i < s.length) {
    final c = s.codeUnitAt(i);
    if (c == 0x20 || c == 0x09 || c == 0x3000 || c == 0x00A0) {
      i++;
    } else {
      break;
    }
  }
  return i;
}

/// 段評氣泡寬度（分頁計算與實際繪製共用）
double commentBadgeWidth(ParaComment c, double fontSize) {
  final chars = c.displayCount.length;
  return (fontSize * 0.9 + chars * fontSize * 0.44 + 14.0).clamp(36.0, 80.0);
}

/// 段評氣泡高度（分頁計算與實際繪製共用）
double commentBadgeHeight(double fontSize) => (fontSize * 1.05).clamp(20.0, 32.0);

/// 神評論／本章說卡片高度
double commentCardHeight(ParaCommentCard card) => card.subtitle.isNotEmpty ? 64.0 : 48.0;

/// 段落末尾的段評氣泡按鈕
class CommentBadge extends StatelessWidget {
  final ParaComment comment;
  final double fontSize;
  final Color color;
  final VoidCallback? onPointerDown;
  final void Function(String url, String title)? onTap;
  const CommentBadge({
    super.key,
    required this.comment,
    required this.fontSize,
    required this.color,
    this.onPointerDown,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final w = commentBadgeWidth(comment, fontSize);
    final h = commentBadgeHeight(fontSize);
    final fs = (fontSize * 0.58).clamp(10.0, 15.0);
    return SelectionContainer.disabled(
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (_) => onPointerDown?.call(),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => onTap?.call(comment.url, comment.title),
          child: Padding(
            padding: const EdgeInsets.only(left: 6),
            child: Container(
              width: w,
              height: h,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(h / 2),
                border: Border.all(color: color.withValues(alpha: 0.28), width: 0.9),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.chat_bubble_outline_rounded, size: fs, color: color.withValues(alpha: 0.72)),
                  const SizedBox(width: 3),
                  Text(
                    comment.displayCount,
                    maxLines: 1,
                    style: TextStyle(
                      inherit: false,
                      fontSize: fs,
                      fontWeight: FontWeight.w600,
                      color: color.withValues(alpha: 0.8),
                      height: 1,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 獨立成行的評論卡片（神評論／本章說）
class CommentCardTile extends StatelessWidget {
  final ParaCommentCard card;
  final Color color;
  final VoidCallback? onPointerDown;
  final void Function(String url, String title)? onTap;
  const CommentCardTile({
    super.key,
    required this.card,
    required this.color,
    this.onPointerDown,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isReview = card.title.contains('本章') || card.url.contains('get_review');
    final label = card.title == '段评' || card.title == '段評' ? '查看神評論' : card.title;
    final h = commentCardHeight(card);
    return SelectionContainer.disabled(
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (_) => onPointerDown?.call(),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => onTap?.call(card.url, card.title),
          child: Container(
            height: h,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.07),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: color.withValues(alpha: 0.2)),
            ),
            child: Row(children: [
              Icon(
                isReview ? Icons.forum_outlined : Icons.auto_awesome_outlined,
                size: 19,
                color: color.withValues(alpha: 0.78),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        inherit: false,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: color.withValues(alpha: 0.88),
                      ),
                    ),
                    if (card.subtitle.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          card.subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            inherit: false,
                            fontSize: 12,
                            color: color.withValues(alpha: 0.62),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right, size: 18, color: color.withValues(alpha: 0.55)),
            ]),
          ),
        ),
      ),
    );
  }
}

/// 畫出一頁
class PageView2 extends StatelessWidget {
  final TextPage page;
  final ReaderStyle style;

  /// 朗讀中的範圍（正文位置 start, end），畫上高亮（文字變色或底色塊）
  final (int, int)? highlight;
  final Color? highlightColor;
  final bool highlightTextOnly;

  /// 插圖位址 → 圖片
  final ImageProvider? Function(String src)? image;

  /// 點擊段評／神評論／本章說時的回呼
  final void Function(String url, String title)? onCommentTap;
  final VoidCallback? onCommentPointerDown;

  const PageView2({
    super.key,
    required this.page,
    required this.style,
    this.highlight,
    this.highlightColor,
    this.highlightTextOnly = false,
    this.image,
    this.onCommentTap,
    this.onCommentPointerDown,
  });

  @override
  Widget build(BuildContext context) {
    final img = page.items.length == 1 ? page.items.first.image : null;
    if (img != null) {
      final provider = image?.call(img);
      return Center(
        child: provider == null
            ? Icon(Icons.image_not_supported_outlined, color: style.color.withValues(alpha: 0.4))
            : Image(
                image: provider,
                width: double.infinity,
                height: double.infinity,
                fit: BoxFit.contain,
                errorBuilder: (_, __, ___) => Icon(Icons.broken_image_outlined, color: style.color.withValues(alpha: 0.4)),
              ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < page.items.length; i++) ...[
          if (page.items[i].commentCard case final card?)
            CommentCardTile(
              card: card,
              color: style.color,
              onPointerDown: onCommentPointerDown,
              onTap: onCommentTap,
            )
          else
            Text.rich(
              _itemSpan(page.items[i]),
              style: page.items[i].isTitle ? style.title : style.body,
              strutStyle: page.items[i].isTitle ? style.titleStrut : style.bodyStrut,
              textScaler: TextScaler.noScaling,
            ),
          // 頁尾最後一段後面的段距不用畫（分頁時允許它超出頁面）
          if (page.items[i].gapAfter > 0 && i < page.items.length - 1) SizedBox(height: page.items[i].gapAfter),
        ],
      ],
    );
  }

  InlineSpan _itemSpan(PageItem item) {
    final base = highlightSpan(
      item.text,
      item.offset,
      highlight,
      highlightColor,
      textOnly: highlightTextOnly,
    );
    final cmt = item.comment;
    if (!item.indent && cmt == null) return base;
    return TextSpan(children: [
      if (item.indent)
        WidgetSpan(
          alignment: PlaceholderAlignment.baseline,
          baseline: TextBaseline.alphabetic,
          child: SizedBox(width: style.fontSize * 2, height: 1),
        ),
      if (item.text.isNotEmpty) base,
      if (cmt != null)
        WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: CommentBadge(
            comment: cmt,
            fontSize: style.fontSize,
            color: style.color,
            onPointerDown: onCommentPointerDown,
            onTap: onCommentTap,
          ),
        ),
    ]);
  }
}

/// 把 [text]（正文位置從 [offset] 開始）裡落在 [hl] 範圍的字加上高亮（文字變色或底色塊）；不影響排版
TextSpan highlightSpan(String text, int offset, (int, int)? hl, Color? color, {bool textOnly = false}) {
  if (hl == null || offset < 0 || color == null) return TextSpan(text: text);
  final a = (hl.$1 - offset).clamp(0, text.length);
  final b = (hl.$2 - offset).clamp(0, text.length);
  if (a >= b) return TextSpan(text: text);
  return TextSpan(children: [
    if (a > 0) TextSpan(text: text.substring(0, a)),
    TextSpan(
      text: text.substring(a, b),
      style: textOnly ? TextStyle(color: color) : TextStyle(backgroundColor: color),
    ),
    if (b < text.length) TextSpan(text: text.substring(b)),
  ]);
}
