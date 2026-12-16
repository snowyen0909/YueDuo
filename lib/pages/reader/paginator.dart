import 'package:flutter/material.dart';

import '../../services/local_book.dart' show imageOfLine;

/// 一頁裡的一段文字（可能是完整段落，也可能是跨頁段落的一部分）。
class PageItem {
  final String text;
  final bool isTitle;
  final double gapAfter;

  /// 這段文字第一個字在正文中的位置（標題為 -1），朗讀高亮用
  final int offset;

  /// 插圖（整頁顯示）
  final String? image;
  PageItem(this.text, {this.isTitle = false, this.gapAfter = 0, this.offset = -1, this.image});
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
  const ReaderStyle({required this.fontSize, required this.lineHeight, required this.paraSpacing, required this.color, this.fontFamily});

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

  void addBlock(String text, TextStyle ts, StrutStyle strut, bool isTitle, double gapAfter, int offset) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: ts),
      textDirection: TextDirection.ltr,
      strutStyle: strut,
      textScaler: TextScaler.noScaling,
    )..layout(maxWidth: size.width);
    final lines = tp.computeLineMetrics();
    if (lines.isEmpty) return;
    // 每一行的起始字元位置
    final starts = <int>[];
    var top = 0.0;
    for (final l in lines) {
      final pos = tp.getPositionForOffset(Offset(0, top + l.height / 2)).offset;
      starts.add(tp.getLineBoundary(TextPosition(offset: pos)).start);
      top += l.height;
    }
    double measure(String frag) {
      final p = TextPainter(
        text: TextSpan(text: frag, style: ts),
        textDirection: TextDirection.ltr,
        strutStyle: strut,
        textScaler: TextScaler.noScaling,
      )..layout(maxWidth: size.width);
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
      late int to;
      late bool complete;
      while (true) {
        final endLine = i + take - 1;
        complete = endLine == lines.length - 1;
        to = complete ? text.length : starts[endLine + 1];
        frag = text.substring(starts[i], to).trimRight();
        h = measure(frag);
        if (used + h <= size.height + 0.5 || take == 1) break;
        take--;
      }
      if (used + h > size.height + 0.5 && items.isNotEmpty) {
        flush();
        continue;
      }
      items.add(PageItem(frag, isTitle: isTitle, gapAfter: complete ? gapAfter : 0, offset: isTitle ? -1 : offset + starts[i]));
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
    } else if (para.trim().isNotEmpty) {
      addBlock(para, style.body, style.bodyStrut, false, style.gap, offset);
    }
    offset += para.length + 1;
  }
  flush();
  if (pages.isEmpty) pages.add(TextPage([PageItem('（本章沒有內容）')], 0, 0));
  return pages;
}

/// 畫出一頁
class PageView2 extends StatelessWidget {
  final TextPage page;
  final ReaderStyle style;

  /// 朗讀中的範圍（正文位置 start, end），畫上底色
  final (int, int)? highlight;
  final Color? highlightColor;

  /// 插圖位址 → 圖片
  final ImageProvider? Function(String src)? image;
  const PageView2({super.key, required this.page, required this.style, this.highlight, this.highlightColor, this.image});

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
          Text.rich(
            highlightSpan(page.items[i].text, page.items[i].offset, highlight, highlightColor),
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
}

/// 把 [text]（正文位置從 [offset] 開始）裡落在 [hl] 範圍的字加上底色；不影響排版
TextSpan highlightSpan(String text, int offset, (int, int)? hl, Color? color) {
  if (hl == null || offset < 0 || color == null) return TextSpan(text: text);
  final a = (hl.$1 - offset).clamp(0, text.length);
  final b = (hl.$2 - offset).clamp(0, text.length);
  if (a >= b) return TextSpan(text: text);
  return TextSpan(children: [
    if (a > 0) TextSpan(text: text.substring(0, a)),
    TextSpan(text: text.substring(a, b), style: TextStyle(backgroundColor: color)),
    if (b < text.length) TextSpan(text: text.substring(b)),
  ]);
}
