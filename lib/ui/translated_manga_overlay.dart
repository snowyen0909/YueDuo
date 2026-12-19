// 漫畫即時翻譯覆蓋層（B4 輕量穩定版）：
// 純 Canvas 氣泡底色羽化消字＋自適應中文排版（直排／橫排），零原圖 clone、零主執行緒像素掃描、
// 不監聽全域 AppStore，確保捲動 60fps 與低記憶體占用，並支援「譯文／原文」0ms 秒切。

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../services/app_locale.dart';
import '../services/manga_translator.dart';

class TranslatedMangaOverlay extends StatefulWidget {
  final String bookUrl;
  final String pageUrl;
  final ImageProvider provider;
  final bool enabled;
  final bool showTranslated;
  final BoxFit fit;
  final VoidCallback? onReady;
  final Widget child;

  const TranslatedMangaOverlay({
    super.key,
    required this.bookUrl,
    required this.pageUrl,
    required this.provider,
    required this.enabled,
    required this.showTranslated,
    required this.fit,
    required this.child,
    this.onReady,
  });

  @override
  State<TranslatedMangaOverlay> createState() => _TranslatedMangaOverlayState();
}

class _TranslatedMangaOverlayState extends State<TranslatedMangaOverlay> {
  Size? _imgSize;
  ImageStream? _stream;
  ImageStreamListener? _listener;
  String? _triggeredKey;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(covariant TranslatedMangaOverlay old) {
    super.didUpdateWidget(old);
    if (old.pageUrl != widget.pageUrl || old.provider != widget.provider) {
      _detach();
      _imgSize = null;
      _triggeredKey = null;
    }
    _sync();
  }

  @override
  void dispose() {
    _detach();
    super.dispose();
  }

  void _detach() {
    if (_stream != null && _listener != null) {
      _stream!.removeListener(_listener!);
    }
    _stream = null;
    _listener = null;
  }

  void _sync() {
    if (!widget.enabled) {
      _triggeredKey = null;
      return;
    }
    if (_stream == null) {
      final stream = widget.provider.resolve(ImageConfiguration.empty);
      final listener = ImageStreamListener((info, syncCall) {
        final sz = Size(info.image.width.toDouble(), info.image.height.toDouble());
        if (_imgSize == sz) return;
        if (syncCall) {
          _imgSize = sz;
        } else if (mounted) {
          setState(() => _imgSize = sz);
        }
      }, onError: (_, __) {});
      stream.addListener(listener);
      _stream = stream;
      _listener = listener;
    }
    final svc = MangaTranslationService.instance;
    final key = svc.cacheKey(widget.bookUrl, widget.pageUrl);
    if (_triggeredKey != key) {
      _triggeredKey = key;
      if (svc.peek(widget.bookUrl, widget.pageUrl) == null && !svc.isTranslating(widget.bookUrl, widget.pageUrl)) {
        final bookUrl = widget.bookUrl;
        final pageUrl = widget.pageUrl;
        final provider = widget.provider;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !widget.enabled) return;
          if (svc.peek(bookUrl, pageUrl) != null || svc.isTranslating(bookUrl, pageUrl)) return;
          svc.translatePage(bookUrl: bookUrl, pageUrl: pageUrl, provider: provider).then((_) {
            if (mounted) widget.onReady?.call();
          }).catchError((_) {});
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    final svc = MangaTranslationService.instance;
    return ListenableBuilder(
      listenable: svc,
      builder: (context, _) {
        final data = svc.peek(widget.bookUrl, widget.pageUrl);
        final busy = svc.isTranslating(widget.bookUrl, widget.pageUrl);
        final err = svc.lastError(widget.bookUrl, widget.pageUrl);
        return Stack(fit: StackFit.passthrough, children: [
          widget.child,
          if (widget.showTranslated && data != null && data.regions.isNotEmpty)
            Positioned.fill(
              child: IgnorePointer(
                child: CustomPaint(
                  painter: _MangaBubblePainter(
                    regions: data.regions,
                    imageSize: _imgSize,
                    fit: widget.fit,
                  ),
                ),
              ),
            ),
          if (busy)
            Positioned(
              right: 10,
              top: 10,
              child: IgnorePointer(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.65),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    const SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    ),
                    const SizedBox(width: 6),
                    Text(tr('翻譯中…'), style: const TextStyle(color: Colors.white, fontSize: 11.5)),
                  ]),
                ),
              ),
            )
          else if (err != null && data == null)
            Positioned(
              right: 10,
              top: 10,
              child: GestureDetector(
                onTap: () {
                  ScaffoldMessenger.maybeOf(context)
                    ?..hideCurrentSnackBar()
                    ..showSnackBar(SnackBar(content: Text(tr(err))));
                  svc
                      .translatePage(
                        bookUrl: widget.bookUrl,
                        pageUrl: widget.pageUrl,
                        provider: widget.provider,
                        force: true,
                      )
                      .catchError((_) => const MangaPageTranslation(regions: [], targetLang: '', engine: '', timestamp: 0));
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: Colors.red.shade900.withValues(alpha: 0.8),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.refresh, size: 13, color: Colors.white),
                    const SizedBox(width: 4),
                    Text(tr('翻譯失敗，點此重試'), style: const TextStyle(color: Colors.white, fontSize: 11.5)),
                  ]),
                ),
              ),
            ),
        ]);
      },
    );
  }
}

class _MangaBubblePainter extends CustomPainter {
  final List<MangaTextRegion> regions;
  final Size? imageSize;
  final BoxFit fit;

  const _MangaBubblePainter({required this.regions, required this.imageSize, required this.fit});

  @override
  void paint(Canvas canvas, Size size) {
    final dst = _fittedRect(size);
    if (dst.isEmpty) return;

    for (final r in regions) {
      if (r.translated.trim().isEmpty) continue;
      final padX = math.max(r.w * 0.08, 0.006);
      final padY = math.max(r.h * 0.08, 0.005);
      final rx = (r.x - padX).clamp(0.0, 1.0);
      final ry = (r.y - padY).clamp(0.0, 1.0);
      final rr = (r.x + r.w + padX).clamp(0.0, 1.0);
      final rb = (r.y + r.h + padY).clamp(0.0, 1.0);

      final rect = Rect.fromLTRB(
        dst.left + rx * dst.width,
        dst.top + ry * dst.height,
        dst.left + rr * dst.width,
        dst.top + rb * dst.height,
      );
      if (rect.width < 10 || rect.height < 10) continue;

      final bgColor = Color(r.bgColor);
      final fgColor = Color(r.fgColor);
      final radius = Radius.circular(math.min(rect.width, rect.height) * 0.24);
      final rrect = RRect.fromRectAndRadius(rect, radius);

      // 柔和邊緣羽化＋實心填色消字
      canvas.drawRRect(
        rrect.inflate(1.5),
        Paint()
          ..color = bgColor.withValues(alpha: 0.72)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.5),
      );
      canvas.drawRRect(rrect, Paint()..color = bgColor);

      final inner = rect.deflate(math.min(rect.width, rect.height) * 0.07);
      if (inner.width < 6 || inner.height < 6) continue;

      if (r.vertical && inner.height > inner.width * 1.25) {
        _paintVertical(canvas, inner, r.translated, fgColor, bgColor);
      } else {
        _paintHorizontal(canvas, inner, r.translated, fgColor, bgColor);
      }
    }
  }

  Rect _fittedRect(Size container) {
    final src = imageSize;
    if (src == null || src.width <= 0 || src.height <= 0) {
      return Offset.zero & container;
    }
    final fitted = applyBoxFit(fit, src, container);
    return Alignment.center.inscribe(fitted.destination, Offset.zero & container);
  }

  void _paintHorizontal(Canvas canvas, Rect box, String text, Color fg, Color bg) {
    double lo = 8.0, hi = math.min(26.0, box.height * 0.85);
    double best = lo;
    for (var step = 0; step < 8; step++) {
      final mid = (lo + hi) / 2;
      final tp = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(fontSize: mid, height: 1.18, fontWeight: FontWeight.w600, color: fg),
        ),
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.center,
      )..layout(maxWidth: box.width);
      if (tp.height <= box.height && tp.width <= box.width + 1) {
        best = mid;
        lo = mid;
      } else {
        hi = mid;
      }
    }
    final strokePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0
      ..color = bg.withValues(alpha: 0.85);
    final outline = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(fontSize: best, height: 1.18, fontWeight: FontWeight.w600, foreground: strokePaint),
      ),
      textDirection: TextDirection.ltr,
      textAlign: TextAlign.center,
    )..layout(maxWidth: box.width);
    final fill = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(fontSize: best, height: 1.18, fontWeight: FontWeight.w600, color: fg),
      ),
      textDirection: TextDirection.ltr,
      textAlign: TextAlign.center,
    )..layout(maxWidth: box.width);

    final dx = box.left + (box.width - fill.width) / 2;
    final dy = box.top + (box.height - fill.height) / 2;
    canvas.save();
    canvas.clipRect(box.inflate(2));
    outline.paint(canvas, Offset(dx, dy));
    fill.paint(canvas, Offset(dx, dy));
    canvas.restore();
  }

  /// 直排右→左漫畫氣泡嵌字（自動計算欄數與字級）
  void _paintVertical(Canvas canvas, Rect box, String text, Color fg, Color bg) {
    final chars = text.replaceAll('\n', '').runes.map(String.fromCharCode).where((c) => c.trim().isNotEmpty).toList();
    if (chars.isEmpty) return;

    double lo = 8.0, hi = math.min(24.0, box.width * 0.85);
    double best = lo;
    int bestRows = 1;
    int bestCols = 1;

    for (var step = 0; step < 8; step++) {
      final mid = (lo + hi) / 2;
      final cellH = mid * 1.12;
      final cellW = mid * 1.18;
      final rows = math.max(1, (box.height / cellH).floor());
      final cols = (chars.length / rows).ceil();
      if (cols * cellW <= box.width + 1) {
        best = mid;
        bestRows = rows;
        bestCols = cols;
        lo = mid;
      } else {
        hi = mid;
      }
    }

    final cellH = best * 1.12;
    final cellW = best * 1.18;
    final totalW = bestCols * cellW;
    final startRight = box.left + (box.width + totalW) / 2 - cellW;
    final strokePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0
      ..color = bg.withValues(alpha: 0.85);

    canvas.save();
    canvas.clipRect(box.inflate(2));
    for (var i = 0; i < chars.length; i++) {
      final col = i ~/ bestRows;
      final row = i % bestRows;
      final colLen = math.min(bestRows, chars.length - col * bestRows);
      final colTop = box.top + (box.height - colLen * cellH) / 2;
      final cx = startRight - col * cellW;
      final cy = colTop + row * cellH;
      final ch = _verticalChar(chars[i]);

      final outline = TextPainter(
        text: TextSpan(
          text: ch,
          style: TextStyle(fontSize: best, height: 1.0, fontWeight: FontWeight.w600, foreground: strokePaint),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final fill = TextPainter(
        text: TextSpan(
          text: ch,
          style: TextStyle(fontSize: best, height: 1.0, fontWeight: FontWeight.w600, color: fg),
        ),
        textDirection: TextDirection.ltr,
      )..layout();

      final ox = cx + (cellW - fill.width) / 2;
      final oy = cy + (cellH - fill.height) / 2;
      outline.paint(canvas, Offset(ox, oy));
      fill.paint(canvas, Offset(ox, oy));
    }
    canvas.restore();
  }

  static String _verticalChar(String c) => switch (c) {
        '—' || '-' || '─' => '｜',
        '…' => '⋮',
        '（' || '(' => '︵',
        '）' || ')' => '︶',
        '「' => '﹁',
        '」' => '﹂',
        '『' => '﹃',
        '』' => '﹄',
        _ => c,
      };

  @override
  bool shouldRepaint(covariant _MangaBubblePainter old) =>
      old.regions != regions || old.imageSize != imageSize || old.fit != fit;
}
