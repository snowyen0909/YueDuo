import 'package:flutter/material.dart';

/// 一頁裡的一段文字（可能是完整段落，也可能是跨頁段落的一部分）。
class PageItem {
  final String text;
  final bool isTitle;
  final double gapAfter;
  PageItem(this.text, {this.isTitle = false, this.gapAfter = 0});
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
  const ReaderStyle({required this.fontSize, required this.lineHeight, required this.paraSpacing, required this.color});

  TextStyle get body => TextStyle(fontSize: fontSize, height: lineHeight, color: color, letterSpacing: 0.4);
  StrutStyle get bodyStrut => StrutStyle(fontSize: fontSize, height: lineHeight, forceStrutHeight: true);
  TextStyle get title => TextStyle(fontSize: fontSize * 1.35, height: 1.5, color: color, fontWeight: FontWeight.w700);
  StrutStyle get titleStrut => StrutStyle(fontSize: fontSize * 1.35, height: 1.5, forceStrutHeight: true);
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
    var i = 0;
    while (i < lines.length) {
      final avail = size.height - used;
      var take = 0;
      var h = 0.0;
      while (i + take < lines.length && h + lines[i + take].height <= avail + 0.5) {
        h += lines[i + take].height;
        take++;
      }
      if (take == 0) {
        if (items.isEmpty) {
          take = 1; // 單行就比整頁高（極端字級），硬塞
          h = lines[i].height;
        } else {
          flush();
          continue;
        }
      }
      final endLine = i + take - 1;
      final complete = endLine == lines.length - 1;
      final from = starts[i];
      final to = complete ? text.length : starts[endLine + 1];
      items.add(PageItem(text.substring(from, to).trimRight(), isTitle: isTitle, gapAfter: complete ? gapAfter : 0));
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
    if (para.trim().isNotEmpty) {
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
  const PageView2({super.key, required this.page, required this.style});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final it in page.items) ...[
          Text(
            it.text,
            style: it.isTitle ? style.title : style.body,
            strutStyle: it.isTitle ? style.titleStrut : style.bodyStrut,
            textScaler: TextScaler.noScaling,
          ),
          if (it.gapAfter > 0) SizedBox(height: it.gapAfter),
        ],
      ],
    );
  }
}
