// 開書動畫：從書架上的封面放大成整頁，封面像書皮一樣往左翻開；返回時反向合上。
// 可在「設定 → 外觀」關閉（bookOpenAnim）。

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../models/book.dart';
import 'widgets.dart' show BookCover;

/// 在 [root] 底下找這本書的封面，回傳它在螢幕上的位置；找不到回傳 null。
Rect? findCoverRect(BuildContext root, String bookUrl) {
  if (root is! Element || !root.mounted) return null;
  Rect? found;
  void visit(Element e) {
    if (found != null) return;
    final w = e.widget;
    if (w is BookCover && w.book.bookUrl == bookUrl) {
      final ro = e.renderObject;
      if (ro is RenderBox && ro.attached && ro.hasSize && ro.size.width > 0) {
        found = ro.localToGlobal(Offset.zero) & ro.size;
      }
      return;
    }
    e.visitChildren(visit);
  }

  try {
    if (root.widget is BookCover) {
      visit(root);
    } else {
      root.visitChildren(visit);
    }
  } catch (_) {
    return null;
  }
  return found;
}

class BookOpenRoute<T> extends PageRoute<T> {
  BookOpenRoute({
    required this.builder,
    required this.book,
    required Rect from,
    this.anchors = const [],
    super.settings,
  }) : _from = from;

  final WidgetBuilder builder;
  final Book book;

  /// 返回時用來重新找封面位置（書架可能已經重新排序）；依序嘗試
  final List<BuildContext> anchors;
  Rect _from;

  @override
  bool get opaque => true;
  @override
  bool get maintainState => true;
  @override
  Color? get barrierColor => null;
  @override
  String? get barrierLabel => null;
  @override
  Duration get transitionDuration => const Duration(milliseconds: 520);
  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 460);

  void _refreshFrom() {
    for (final a in anchors) {
      final r = findCoverRect(a, book.bookUrl);
      if (r != null) {
        _from = r;
        return;
      }
    }
  }

  @override
  bool didPop(T? result) {
    _refreshFrom();
    // 下面的書架這一幀才重新排版，排好後再對一次位置
    SchedulerBinding.instance.addPostFrameCallback((_) => _refreshFrom());
    return super.didPop(result);
  }

  @override
  Widget buildPage(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation) =>
      builder(context);

  @override
  Widget buildTransitions(
      BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation, Widget child) {
    return _BookOpenTransition(
      animation: animation,
      from: () => _from,
      book: book,
      backSwipe: _BackSwipe(this),
      child: child,
    );
  }

  // ── 左緣右滑返回（跟手合上書）──
  bool _dragging = false;

  /// 左緣滑動區：停在本頁、或正在跟手拖曳時才有（拖曳中不能拿掉，否則手勢會被取消）
  bool get _showSwipeArea => isActive && isCurrent && !isFirst && (_dragging || !(navigator?.userGestureInProgress ?? true));

  void _dragStart() {
    if (_dragging) return;
    _dragging = true;
    navigator?.didStartUserGesture();
  }

  void _dragUpdate(double dx, double width) {
    final c = controller;
    if (c == null || width <= 0) return;
    c.value = (c.value - dx / width).clamp(0.0, 1.0);
  }

  void _dragEnd(double velocity, double width) {
    if (!_dragging) return;
    _dragging = false;
    final c = controller;
    final nav = navigator;
    if (c == null || nav == null) return;
    final v = width <= 0 ? 0.0 : velocity / width; // 每秒幾個螢幕寬
    final pop = v.abs() >= 1.0 ? v > 0 : c.value < 0.6;
    if (pop) {
      nav.pop();
    } else if (c.value < 1.0) {
      c.forward();
    }
    if (c.isAnimating) {
      late AnimationStatusListener l;
      l = (s) {
        if (s == AnimationStatus.completed || s == AnimationStatus.dismissed) {
          c.removeStatusListener(l);
          nav.didStopUserGesture();
        }
      };
      c.addStatusListener(l);
    } else {
      nav.didStopUserGesture();
    }
  }
}

class _BackSwipe {
  final BookOpenRoute route;
  const _BackSwipe(this.route);
}

class _BookOpenTransition extends StatelessWidget {
  final Animation<double> animation;
  final Rect Function() from;
  final Book book;
  final _BackSwipe backSwipe;
  final Widget child;

  const _BookOpenTransition({
    required this.animation,
    required this.from,
    required this.book,
    required this.backSwipe,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final edge = 20.0 + MediaQuery.paddingOf(context).left;
    final route = backSwipe.route;
    return AnimatedBuilder(
      animation: animation,
      child: child,
      builder: (context, page) {
        final v = animation.value;
        final moving = v < 1.0;
        final t = Curves.easeInOutCubic.transform(v.clamp(0.0, 1.0));
        final full = Offset.zero & size;
        final src = from();
        final rect = moving ? Rect.lerp(src, full, t)! : full;
        final sx = size.width <= 0 ? 1.0 : rect.width / size.width;
        final sy = size.height <= 0 ? 1.0 : rect.height / size.height;
        final radius = moving ? 6 * (1 - t) / math.max(sx, 0.05) : 0.0;

        // 封面翻到 90 度（側面）就看不見了
        final angle = (math.pi / 2) * (t / 0.88).clamp(0.0, 1.0);
        final showCover = moving && angle < math.pi / 2 - 0.01;

        // 結構固定（頁面永遠是第一個、帶 key），動畫結束時只換成單位矩陣，閱讀頁狀態不會重建
        return Stack(fit: StackFit.expand, children: [
          Transform(
            key: const ValueKey('book-open-page'),
            transform: moving
                ? Matrix4.translationValues(rect.left, rect.top, 0).multiplied(Matrix4.diagonal3Values(sx, sy, 1))
                : Matrix4.identity(),
            child: ClipRRect(
              clipBehavior: moving ? Clip.antiAlias : Clip.none,
              borderRadius: BorderRadius.circular(radius),
              child: page,
            ),
          ),
          if (showCover)
            Positioned.fromRect(
              key: const ValueKey('book-open-cover'),
              rect: rect,
              child: IgnorePointer(
                child: Transform(
                  alignment: Alignment.centerLeft,
                  transform: Matrix4.identity()
                    ..setEntry(3, 2, 0.5 / math.max(rect.width, 1))
                    ..rotateY(angle),
                  child: Stack(fit: StackFit.expand, children: [
                    FittedBox(
                      fit: BoxFit.fill,
                      child: BookCover(book: book, width: math.max(src.width, 1)),
                    ),
                    ColoredBox(color: Colors.black.withValues(alpha: 0.28 * (angle / (math.pi / 2)))),
                  ]),
                ),
              ),
            ),
          if ((!moving || route._dragging) && route._showSwipeArea)
            Positioned(
              key: const ValueKey('book-open-swipe'),
              left: 0,
              top: 0,
              bottom: 0,
              width: edge,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onHorizontalDragStart: (_) => route._dragStart(),
                onHorizontalDragUpdate: (d) => route._dragUpdate(d.delta.dx, size.width),
                onHorizontalDragEnd: (d) => route._dragEnd(d.velocity.pixelsPerSecond.dx, size.width),
                onHorizontalDragCancel: () => route._dragEnd(0, size.width),
              ),
            ),
        ]);
      },
    );
  }
}
