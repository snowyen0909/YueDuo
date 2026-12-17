import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// 仿真翻頁：手指拖曳時頁面像紙一樣捲起（GLSL 著色器，來自 flutter_page_curl，MIT）。
///
/// 與 PageView 用法類似：itemCount / itemBuilder / onPageChanged。
/// 頁面以裝置實際解析度截圖給著色器，文字不會糊；著色器載入失敗時退回直接換頁。
class CurlPager extends StatefulWidget {
  final int itemCount;
  final int initialPage;
  final IndexedWidgetBuilder itemBuilder;
  final ValueChanged<int> onPageChanged;

  /// 雙頁並排（iPad 橫放）：像真的書一樣，右半頁繞著書脊翻到左邊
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

  late int _page = widget.initialPage.clamp(0, widget.itemCount - 1);
  ui.FragmentShader? _shader;
  final Map<int, GlobalKey> _keys = {};
  final Map<int, ui.Image> _images = {};

  bool _curling = false;
  bool _reverse = false;
  Offset _start = Offset.zero;
  Offset _pos = Offset.zero;
  Offset _dir = const Offset(1, 0);
  double _progress = 0;
  int? _pendingDir; // 拖曳開始但方向未定

  late final AnimationController _anim = AnimationController(vsync: this, duration: const Duration(milliseconds: 380));
  Offset _animFrom = Offset.zero, _animTo = Offset.zero;
  bool _animCommit = false;

  int get page => _page;
  bool get hasNext => _page < widget.itemCount - 1;
  bool get hasPrev => _page > 0;

  @override
  void initState() {
    super.initState();
    _anim.addListener(() {
      final t = Curves.easeOut.transform(_anim.value);
      _update(Offset.lerp(_animFrom, _animTo, t)!);
    });
    _anim.addStatusListener((s) {
      if (s == AnimationStatus.completed) _finish();
    });
    _loadShader();
    _scheduleCapture();
  }

  @override
  void dispose() {
    _anim.dispose();
    for (final i in _images.values) {
      i.dispose();
    }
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
    if (_program != null && mounted) setState(() => _shader = _program!.fragmentShader());
  }

  GlobalKey _key(int i) => _keys.putIfAbsent(i, () => GlobalKey());

  /// 目前頁與左右兩頁先截好圖，開始翻頁時就不會延遲
  void _scheduleCapture() {
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || _curling) return;
      final dpr = MediaQuery.of(context).devicePixelRatio;
      for (final i in [_page, _page + 1, _page - 1]) {
        if (i < 0 || i >= widget.itemCount || _images.containsKey(i)) continue;
        final b = _keys[i]?.currentContext?.findRenderObject() as RenderRepaintBoundary?;
        if (b == null || !b.hasSize || b.debugNeedsPaint) continue;
        try {
          _images[i] = await b.toImage(pixelRatio: dpr);
        } catch (_) {}
      }
      if (mounted) setState(() {});
    });
  }

  void _clearImages() {
    for (final i in _images.values) {
      i.dispose();
    }
    _images.clear();
  }

  // ───────────────────────── 翻頁狀態 ─────────────────────────

  void _begin(bool reverse, double y) {
    _curling = true;
    _reverse = reverse;
    _start = Offset(reverse ? 0.0 : 1.0, y.clamp(0.05, 0.95));
    _pos = _start;
    _progress = 0;
    _dir = reverse ? const Offset(-1, 0) : const Offset(1, 0);
  }

  void _update(Offset p) {
    _pos = Offset(p.dx, p.dy.clamp(0.0, 1.0));
    final d = _start - _pos;
    if (d.distance > 0.001) {
      // 雙頁：紙繞書脊翻，捲曲軸不要斜太多
      final v = widget.book ? Offset(d.dx, d.dy * 0.35) : d;
      _dir = v / v.distance;
    }
    _progress = (_reverse ? _pos.dx - _start.dx : _start.dx - _pos.dx).clamp(0.0, 1.0);
    setState(() {});
  }

  void _animateEnd(bool commit) {
    _animCommit = commit;
    _animFrom = _pos;
    _animTo = commit ? (_reverse ? Offset(1.2, _start.dy) : Offset(-0.6, _start.dy * 0.6 + 0.2)) : _start;
    _anim.forward(from: 0);
  }

  void _finish() {
    final commit = _animCommit;
    setState(() {
      _curling = false;
      if (commit) {
        _page = _reverse ? _page - 1 : _page + 1;
        _clearImages();
      }
    });
    if (commit) widget.onPageChanged(_page);
    _scheduleCapture();
  }

  /// 點擊翻頁（有動畫）
  void next() => _programmatic(false);
  void previous() => _programmatic(true);

  void _programmatic(bool reverse) {
    if (_curling || _anim.isAnimating) return;
    if (reverse ? !hasPrev : !hasNext) return;
    final target = reverse ? _page - 1 : _page + 1;
    if (widget.book && _shader == null) {
      _begin(reverse, 0.5);
      _animateEnd(true);
      return;
    }
    if (_shader == null || !_images.containsKey(_page) || !_images.containsKey(target)) {
      setState(() => _page = target);
      _clearImages();
      widget.onPageChanged(_page);
      _scheduleCapture();
      return;
    }
    _begin(reverse, 0.88);
    _animateEnd(true);
  }

  /// 某頁內容變了（例如圖片載入完成），重新截圖
  void invalidate(int i) {
    if (_curling) return;
    _images.remove(i)?.dispose();
    _scheduleCapture();
  }

  /// 不動畫直接跳頁
  void jumpTo(int i) {
    setState(() {
      _curling = false;
      _page = i.clamp(0, widget.itemCount - 1);
      _clearImages();
    });
    _scheduleCapture();
  }

  // ───────────────────────── 畫面 ─────────────────────────

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final size = c.biggest;
      Offset norm(Offset g) {
        final box = context.findRenderObject() as RenderBox;
        final l = box.globalToLocal(g);
        return Offset(l.dx / size.width, l.dy / size.height);
      }

      final target = _reverse ? _page - 1 : _page + 1;
      final shaderReady = _curling && _shader != null && _images[_page] != null && _images[target] != null;
      // 雙頁：有著色器就用和單頁一樣的捲曲（只捲右半頁），沒有才退回轉動的紙
      final showCurl = shaderReady || (widget.book && _shader == null);

      Widget pageAt(int i) => RepaintBoundary(key: _key(i), child: widget.itemBuilder(context, i));

      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: (d) {
          if (_anim.isAnimating) return;
          _pendingDir = 0;
          _start = norm(d.globalPosition);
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
            _begin(reverse, _start.dy);
          }
          if (_curling && !_anim.isAnimating) _update(norm(d.globalPosition));
        },
        onHorizontalDragEnd: (d) {
          _pendingDir = null;
          if (!_curling || _anim.isAnimating) return;
          final v = d.velocity.pixelsPerSecond.dx;
          final commit = _progress > 0.25 || (_reverse ? v > 600 : v < -600);
          if (!showCurl) {
            // 沒有著色器：直接換頁
            _curling = false;
            if (commit) {
              _animCommit = true;
              _finishInstant();
            } else {
              setState(() {});
            }
            return;
          }
          _animateEnd(commit);
        },
        child: widget.book && _shader == null ? _bookView(context, size) : Stack(fit: StackFit.expand, children: [
          if (_page > 0) pageAt(_page - 1),
          if (_page < widget.itemCount - 1) pageAt(_page + 1),
          // 翻頁中把被捲走的那頁換到最上層的著色器畫面
          Opacity(opacity: shaderReady ? 0 : 1, child: pageAt(_page)),
          if (shaderReady)
            CustomPaint(
              size: size,
              painter: _CurlPainter(
                shader: _shader!,
                current: _images[_page]!,
                next: _images[target]!,
                pos: _pos,
                dir: _dir,
                reverse: _reverse,
                spine: widget.book ? 0.5 : 0,
              ),
            ),
        ]),
      );
    });
  }

  /// 雙頁翻書：下層是「翻開後」看得到的兩半，上面一張紙繞書脊旋轉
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
    // 往後翻：右半頁（目前）翻到左邊，背面是下一面的左半；往前翻反過來
    final under = _reverse
        ? Row(children: [halfOf(target, true), halfOf(_page, false)])
        : Row(children: [halfOf(_page, true), halfOf(target, false)]);
    final turningOnRight = _reverse ? !firstHalf : firstHalf;
    final leaf = _reverse
        ? (firstHalf ? halfOf(_page, true) : halfOf(target, false))
        : (firstHalf ? halfOf(_page, false) : halfOf(target, true));
    // 紙張在右半時以左緣（書脊）為軸，在左半時以右緣為軸
    final a = firstHalf ? angle : math.pi - angle;
    final rot = turningOnRight ? -a : a;
    final shade = math.sin(angle) * 0.35;
    return Stack(children: [
      under,
      // 翻起來的紙在下面那頁投下的陰影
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
            // 紙張轉到側面時變暗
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
      _clearImages();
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
  final bool reverse;
  final double spine;
  _CurlPainter(
      {required this.shader, required this.current, required this.next, required this.pos, required this.dir, required this.reverse, this.spine = 0});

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
      // 半徑：約一頁寬的 10%（雙頁時一頁只有一半寬）
      ..setFloat(i++, 0.1 * (1 - spine))
      ..setFloat(i++, 0.2) // 陰影
      ..setFloat(i++, 0.8) // 單頁背面：反字只透出兩成
      ..setFloat(i++, reverse ? 1.0 : 0.0)
      ..setFloat(i++, spine)
      ..setImageSampler(0, current)
      ..setImageSampler(1, next);
    canvas.drawRect(Offset.zero & size, Paint()..shader = shader);
  }

  @override
  bool shouldRepaint(covariant _CurlPainter old) => true;
}
