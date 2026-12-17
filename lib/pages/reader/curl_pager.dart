import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// 仿真翻頁：手指拖曳時頁面像實體書頁一樣捲起並投下立體光影。
///
/// 與 PageView 用法類似：itemCount / itemBuilder / onPageChanged。
/// 頁面以裝置實際解析度截圖給 GLSL 著色器，文字銳利；著色器載入失敗時退回備用模式。
class CurlPager extends StatefulWidget {
  final int itemCount;
  final int initialPage;
  final IndexedWidgetBuilder itemBuilder;
  final ValueChanged<int> onPageChanged;

  /// 雙頁並排（iPad 橫放）：像真的書一樣，書頁裝訂在中間書脊並繞書脊翻過去
  final bool book;
  const CurlPager({
    super.key,
    required this.itemCount,
    required this.initialPage,
    required this.itemBuilder,
    required this.onPageChanged,
    this.book = false,
  });

  @override
  State<CurlPager> createState() => CurlPagerState();
}

class CurlPagerState extends State<CurlPager> with SingleTickerProviderStateMixin {
  static ui.FragmentProgram? _program;
  static bool _programFailed = false;

  late int _page = widget.initialPage.clamp(0, math.max(0, widget.itemCount - 1));
  ui.FragmentShader? _shader;
  final Map<int, GlobalKey> _keys = {};
  final Map<int, ui.Image> _images = {};
  final Set<int> _capturing = {};

  bool _curling = false;
  bool _reverse = false;
  double _progress = 0;
  double _touchY = 0.65;
  double _touchDy = 0;
  Offset _touchStart = Offset.zero;
  double _dragSpan = 0.7;
  int? _pendingDir; // 拖曳開始但方向未定

  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 380),
  );
  double _animFromProgress = 0;
  double _animToProgress = 0;
  double _animFromY = 0.65;
  double _animToY = 0.65;
  double _animFromDy = 0;
  double _animToDy = 0;
  Curve _animCurve = Curves.easeOutCubic;
  bool _animCommit = false;

  int get page => _page;
  bool get hasNext => _page < widget.itemCount - 1;
  bool get hasPrev => _page > 0;

  @override
  void initState() {
    super.initState();
    _anim.addListener(() {
      final t = _animCurve.transform(_anim.value);
      setState(() {
        _progress = ui.lerpDouble(_animFromProgress, _animToProgress, t)!.clamp(0.0, 1.0);
        _touchY = ui.lerpDouble(_animFromY, _animToY, t)!.clamp(0.05, 0.95);
        _touchDy = ui.lerpDouble(_animFromDy, _animToDy, t)!;
      });
    });
    _anim.addStatusListener((s) {
      if (s == AnimationStatus.completed) _finish();
    });
    _loadShader();
    _scheduleCapture();
  }

  @override
  void didUpdateWidget(covariant CurlPager oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.itemCount > 0 && _page >= widget.itemCount) {
      _page = widget.itemCount - 1;
    }
    if (oldWidget.book != widget.book) {
      _clearImages();
      _scheduleCapture();
    }
  }

  @override
  void dispose() {
    _anim.dispose();
    _clearImages();
    super.dispose();
  }

  Future<void> _loadShader() async {
    if (_program == null && !_programFailed) {
      try {
        _program = await ui.FragmentProgram.fromAsset('shaders/page_curl.frag');
      } catch (_) {
        _programFailed = true;
      }
    }
    if (_program != null && mounted) {
      setState(() => _shader = _program!.fragmentShader());
    }
  }

  GlobalKey _key(int i) => _keys.putIfAbsent(i, () => GlobalKey());

  /// 目前頁與左右兩頁先截好圖，開始翻頁時零延遲
  void _scheduleCapture() {
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || _curling) return;
      final dpr = MediaQuery.of(context).devicePixelRatio;
      var changed = false;
      for (final i in [_page, _page + 1, _page - 1]) {
        if (i < 0 || i >= widget.itemCount || _images.containsKey(i) || _capturing.contains(i)) {
          continue;
        }
        final b = _keys[i]?.currentContext?.findRenderObject() as RenderRepaintBoundary?;
        if (b == null || !b.hasSize || b.debugNeedsPaint) continue;
        _capturing.add(i);
        try {
          final img = await b.toImage(pixelRatio: dpr);
          if (!mounted) {
            img.dispose();
            return;
          }
          // 若期間已經翻走太遠，直接釋放
          if ((i - _page).abs() > 1) {
            img.dispose();
          } else {
            _images[i]?.dispose();
            _images[i] = img;
            changed = true;
          }
        } catch (_) {
        } finally {
          _capturing.remove(i);
        }
      }
      if (mounted && changed) setState(() {});
    });
  }

  void _clearImages() {
    for (final i in _images.values) {
      i.dispose();
    }
    _images.clear();
  }

  /// 翻頁後保留相鄰頁面的截圖，只清掉超出 [_page-1, _page+1] 的舊圖，讓連翻保持流暢
  void _pruneImages() {
    final stale = _images.keys.where((k) => (k - _page).abs() > 1).toList();
    for (final k in stale) {
      _images.remove(k)?.dispose();
    }
  }

  // ───────────────────────── 翻頁物理與狀態 ─────────────────────────

  static double _smooth(double t) {
    final x = t.clamp(0.0, 1.0);
    return x * x * (3.0 - 2.0 * x);
  }

  void _begin(bool reverse, Offset startNorm) {
    _curling = true;
    _reverse = reverse;
    _touchStart = startNorm;
    _touchY = startNorm.dy.clamp(0.08, 0.92);
    _touchDy = 0;
    _progress = 0;

    // 依起滑位置計算拖曳跨度：靠邊起滑貼指尖，中間起滑也不會突然跳躍
    final distToEdge = reverse ? (1.0 - startNorm.dx) : startNorm.dx;
    _dragSpan = distToEdge.clamp(0.45, 0.85);
  }

  void _updateDrag(Offset posNorm) {
    final dx = _reverse ? (posNorm.dx - _touchStart.dx) : (_touchStart.dx - posNorm.dx);
    _progress = (dx / _dragSpan).clamp(0.0, 1.0);
    _touchY = posNorm.dy.clamp(0.05, 0.95);
    _touchDy = (posNorm.dy - _touchStart.dy).clamp(-0.45, 0.45);
    setState(() {});
  }

  void _animateEnd(bool commit, {bool programmatic = false, double velocityX = 0}) {
    _animCommit = commit;
    _animFromProgress = _progress;
    _animToProgress = commit ? 1.0 : 0.0;
    _animFromY = _touchY;
    _animToY = commit ? (_touchY * 0.65 + 0.175) : _touchStart.dy.clamp(0.08, 0.92);
    _animFromDy = _touchDy;
    _animToDy = commit ? (_touchDy * 0.35) : 0.0;
    _animCurve = programmatic ? Curves.easeInOutCubic : Curves.easeOutCubic;

    final dist = (_animToProgress - _animFromProgress).abs();
    int ms;
    if (programmatic) {
      ms = widget.book ? 420 : 380;
    } else {
      final speedBoost = (velocityX.abs() / 2200.0).clamp(0.0, 0.45);
      ms = ((190 + dist * 230) * (1.0 - speedBoost)).round().clamp(160, 420);
    }
    _anim.duration = Duration(milliseconds: ms);
    _anim.forward(from: 0);
  }

  /// 快速連翻時立即結算上一段動畫，避免吃掉下一次點擊或拖曳
  void _completeImmediately() {
    if (!_curling) return;
    _anim.stop();
    final commit = _animCommit;
    setState(() {
      _curling = false;
      if (commit) {
        _page = _reverse ? _page - 1 : _page + 1;
        _pruneImages();
      }
    });
    if (commit) widget.onPageChanged(_page);
    _scheduleCapture();
  }

  void _finish() {
    final commit = _animCommit;
    setState(() {
      _curling = false;
      if (commit) {
        _page = _reverse ? _page - 1 : _page + 1;
        _pruneImages();
      }
    });
    if (commit) widget.onPageChanged(_page);
    _scheduleCapture();
  }

  /// 點擊翻頁（有動畫）
  void next() => _programmatic(false);
  void previous() => _programmatic(true);

  void _programmatic(bool reverse) {
    if (_curling || _anim.isAnimating) {
      _completeImmediately();
    }
    if (reverse ? !hasPrev : !hasNext) return;
    final target = reverse ? _page - 1 : _page + 1;
    if (widget.book && _shader == null) {
      _begin(reverse, Offset(reverse ? 0.0 : 1.0, 0.5));
      _animateEnd(true, programmatic: true);
      return;
    }
    if (_shader == null || !_images.containsKey(_page) || !_images.containsKey(target)) {
      setState(() => _page = target);
      _pruneImages();
      widget.onPageChanged(_page);
      _scheduleCapture();
      return;
    }
    // 優雅的微斜角自動翻頁（類似 Apple Books 點擊翻頁）
    _begin(reverse, Offset(reverse ? 0.0 : 1.0, 0.72));
    _touchDy = -0.08;
    _animateEnd(true, programmatic: true);
  }

  /// 某頁內容變了（例如漫畫圖片載入完成），重新截圖
  void invalidate(int i) {
    if (_curling) return;
    _images.remove(i)?.dispose();
    _scheduleCapture();
  }

  /// 不動畫直接跳頁
  void jumpTo(int i) {
    _anim.stop();
    setState(() {
      _curling = false;
      _page = i.clamp(0, math.max(0, widget.itemCount - 1));
      _clearImages();
    });
    _scheduleCapture();
  }

  /// 依目前進度與手指位置，計算給著色器的捲曲軸、方向、圓柱半徑。
  ///
  /// 雙頁模式：捲曲軸從右緣移動到中間書脊（0.5）後錨定在書脊，
  /// 接著圓柱半徑平滑歸零並回正角度，讓背面紙張無縫平鋪到左半頁，書脊絕不撕裂。
  ({Offset pos, Offset dir, double radius}) _computeCurl(Size size) {
    final asp = size.height / math.max(size.width, 1.0);
    final p = _progress.clamp(0.0, 1.0);

    double cx;
    double radius;
    double angle;

    if (widget.book) {
      // 雙頁書脊裝訂模式（uSpine = 0.5）
      // p ∈ [0, 0.78]：捲曲軸從右緣 1.0 平滑滾到書脊 0.5
      // p ∈ [0.78, 1.0]：捲曲軸錨定在書脊 0.5，圓柱展開攤平到左頁
      final moveT = (p / 0.78).clamp(0.0, 1.0);
      cx = 1.0 - 0.5 * moveT;

      final rampIn = _smooth(p / 0.14);
      final rampOut = _smooth((1.0 - p) / 0.42);
      radius = 0.0012 + 0.072 * rampIn * rampOut;

      // 雙頁斜角收斂，且越接近書脊自動回正為垂直，避免扯裂書脊
      final rawAngle = ((_touchY - 0.5) * 0.24 - _touchDy * 0.45).clamp(-0.22, 0.22);
      final spineFade = _smooth((0.86 - p) / 0.36);
      angle = rawAngle * spineFade;
    } else {
      // 單頁模式（uSpine = 0.0）：整張紙捲出左邊界
      cx = 1.0 - 1.16 * p;

      final rampIn = _smooth(p / 0.12);
      final rampOut = _smooth((1.0 - p) / 0.22);
      radius = 0.004 + 0.112 * rampIn * rampOut;

      final rawAngle = ((_touchY - 0.5) * 0.34 - _touchDy * 0.65).clamp(-0.40, 0.40);
      final endFade = 0.35 + 0.65 * _smooth((1.0 - p) / 0.22);
      angle = rawAngle * endFade;
    }

    // 在統一「右→左」空間裡 dir = (cos(a), sin(a) / asp)，傳入 shader 後剛好是視覺角度 a
    final dx = math.cos(angle);
    final dy = math.sin(angle) / math.max(asp, 0.1);

    final pos = Offset(_reverse ? 1.0 - cx : cx, _touchY);
    final dir = Offset(_reverse ? -dx : dx, dy);
    return (pos: pos, dir: dir, radius: radius);
  }

  // ───────────────────────── 畫面 ─────────────────────────

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final size = c.biggest;
      Offset norm(Offset g) {
        final box = context.findRenderObject() as RenderBox;
        final l = box.globalToLocal(g);
        return Offset(
          (l.dx / math.max(size.width, 1.0)).clamp(0.0, 1.0),
          (l.dy / math.max(size.height, 1.0)).clamp(0.0, 1.0),
        );
      }

      final target = _reverse ? _page - 1 : _page + 1;
      final shaderReady = _curling &&
          _shader != null &&
          _images[_page] != null &&
          _images[target] != null;
      final showCurl = shaderReady || (widget.book && _shader == null);

      Widget pageAt(int i) => RepaintBoundary(key: _key(i), child: widget.itemBuilder(context, i));

      final curl = shaderReady ? _computeCurl(size) : null;

      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: (d) {
          if (_anim.isAnimating) {
            _completeImmediately();
          }
          _pendingDir = 0;
          _touchStart = norm(d.globalPosition);
        },
        onHorizontalDragUpdate: (d) {
          if (_pendingDir == 0) {
            if (d.delta.dx.abs() < 0.5) return;
            final reverse = d.delta.dx > 0;
            if (reverse ? !hasPrev : !hasNext) {
              _pendingDir = null;
              return;
            }
            _pendingDir = reverse ? -1 : 1;
            _begin(reverse, _touchStart);
          }
          if (_curling && !_anim.isAnimating) {
            _updateDrag(norm(d.globalPosition));
          }
        },
        onHorizontalDragEnd: (d) {
          _pendingDir = null;
          if (!_curling || _anim.isAnimating) return;
          final v = d.velocity.pixelsPerSecond.dx;
          final commit = _progress > 0.22 || (_reverse ? v > 480 : v < -480);
          if (!showCurl) {
            _curling = false;
            if (commit) {
              _animCommit = true;
              _finishInstant();
            } else {
              setState(() {});
            }
            return;
          }
          _animateEnd(commit, velocityX: v);
        },
        onHorizontalDragCancel: () {
          _pendingDir = null;
          if (_curling && !_anim.isAnimating) {
            _animateEnd(false);
          }
        },
        child: widget.book && _shader == null
            ? _bookView(context, size)
            : Stack(fit: StackFit.expand, children: [
                if (_page > 0) pageAt(_page - 1),
                if (_page < widget.itemCount - 1) pageAt(_page + 1),
                Opacity(opacity: shaderReady ? 0 : 1, child: pageAt(_page)),
                if (shaderReady && curl != null)
                  CustomPaint(
                    size: size,
                    painter: _CurlPainter(
                      shader: _shader!,
                      current: _images[_page]!,
                      next: _images[target]!,
                      pos: curl.pos,
                      dir: curl.dir,
                      radius: curl.radius,
                      reverse: _reverse,
                      spine: widget.book ? 0.5 : 0.0,
                    ),
                  ),
              ]),
      );
    });
  }

  /// 雙頁翻書備用模式（著色器不可用時）：下層是翻開後看得到的兩半，上面一張紙繞書脊旋轉
  Widget _bookView(BuildContext context, Size size) {
    final w = size.width, half = w / 2;
    Widget halfOf(int i, bool left) => SizedBox(
          width: half,
          height: size.height,
          child: ClipRect(
            child: OverflowBox(
              alignment: left ? Alignment.centerLeft : Alignment.centerRight,
              minWidth: w,
              maxWidth: w,
              minHeight: size.height,
              maxHeight: size.height,
              child: widget.itemBuilder(context, i),
            ),
          ),
        );
    if (!_curling) return widget.itemBuilder(context, _page);
    final target = _reverse ? _page - 1 : _page + 1;
    final p = _progress.clamp(0.0, 1.0);
    final angle = p * math.pi;
    final firstHalf = angle < math.pi / 2;
    final under = _reverse
        ? Row(children: [halfOf(target, true), halfOf(_page, false)])
        : Row(children: [halfOf(_page, true), halfOf(target, false)]);
    final turningOnRight = _reverse ? !firstHalf : firstHalf;
    final leaf = _reverse
        ? (firstHalf ? halfOf(_page, true) : halfOf(target, false))
        : (firstHalf ? halfOf(_page, false) : halfOf(target, true));
    final a = firstHalf ? angle : math.pi - angle;
    final rot = turningOnRight ? -a : a;
    final shade = math.sin(angle) * 0.35;
    return Stack(children: [
      under,
      Positioned(
        left: turningOnRight ? half : 0,
        width: half,
        top: 0,
        bottom: 0,
        child: IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: turningOnRight ? Alignment.centerLeft : Alignment.centerRight,
                end: turningOnRight ? Alignment.centerRight : Alignment.centerLeft,
                colors: [Colors.black.withValues(alpha: shade * 0.6), Colors.transparent],
                stops: [0, (1 - math.cos(a)).clamp(0.05, 1.0)],
              ),
            ),
          ),
        ),
      ),
      Positioned(
        left: turningOnRight ? half : 0,
        width: half,
        top: 0,
        bottom: 0,
        child: Transform(
          alignment: turningOnRight ? Alignment.centerLeft : Alignment.centerRight,
          transform: Matrix4.identity()
            ..setEntry(3, 2, 0.0006)
            ..rotateY(rot),
          child: Stack(children: [
            leaf,
            Positioned.fill(
              child: IgnorePointer(
                child: ColoredBox(color: Colors.black.withValues(alpha: (1 - math.cos(a)) * 0.25)),
              ),
            ),
          ]),
        ),
      ),
    ]);
  }

  void _finishInstant() {
    setState(() {
      _page = _reverse ? _page - 1 : _page + 1;
      _pruneImages();
    });
    widget.onPageChanged(_page);
    _scheduleCapture();
  }
}

class _CurlPainter extends CustomPainter {
  final ui.FragmentShader shader;
  final ui.Image current;
  final ui.Image next;
  final Offset pos;
  final Offset dir;
  final double radius;
  final bool reverse;
  final double spine;
  _CurlPainter({
    required this.shader,
    required this.current,
    required this.next,
    required this.pos,
    required this.dir,
    required this.radius,
    required this.reverse,
    this.spine = 0,
  });

  @override
  void paint(Canvas canvas, Size size) {
    var i = 0;
    shader
      ..setFloat(i++, size.width)
      ..setFloat(i++, size.height)
      ..setFloat(i++, pos.dx)
      ..setFloat(i++, pos.dy)
      ..setFloat(i++, dir.dx)
      ..setFloat(i++, dir.dy)
      ..setFloat(i++, radius)
      ..setFloat(i++, 1.0) // 陰影強度係數
      ..setFloat(i++, 0.82) // 單頁背面：透出約兩成淡反字
      ..setFloat(i++, reverse ? 1.0 : 0.0)
      ..setFloat(i++, spine)
      ..setImageSampler(0, current)
      ..setImageSampler(1, next);
    canvas.drawRect(Offset.zero & size, Paint()..shader = shader);
  }

  @override
  bool shouldRepaint(covariant _CurlPainter old) => true;
}
