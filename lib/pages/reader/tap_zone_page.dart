import 'package:flutter/material.dart';

import '../../store.dart';

/// 漫畫閱讀頁自己一組點擊區設定
const mangaTapZonesKey = 'mangaTapZones';

/// 閱讀頁的點擊區：上方分左、中、右三欄，下方一整條；每區可設上一頁、下一頁、選單或不動作
class TapZones {
  final double left, right, bottom;
  final String l, c, r, b;
  const TapZones({this.left = 0.3, this.right = 0.7, this.bottom = 0.8, this.l = 'prev', this.c = 'menu', this.r = 'next', this.b = 'next'});

  static const defaults = TapZones();

  /// key：小說用 tapZones，漫畫用 mangaTapZones
  factory TapZones.load([String key = 'tapZones']) {
    final m = AppStore.instance.get<Map?>(key);
    if (m == null) return defaults;
    double d(String k, double def) => (m[k] as num?)?.toDouble() ?? def;
    String s(String k, String def) => m[k] is String ? m[k] as String : def;
    return TapZones(
      left: d('left', 0.3),
      right: d('right', 0.7),
      bottom: d('bottom', 0.8),
      l: s('l', 'prev'),
      c: s('c', 'menu'),
      r: s('r', 'next'),
      b: s('b', 'next'),
    );
  }

  Map<String, dynamic> toJson() => {'left': left, 'right': right, 'bottom': bottom, 'l': l, 'c': c, 'r': r, 'b': b};

  TapZones copyWith({double? left, double? right, double? bottom, String? l, String? c, String? r, String? b}) => TapZones(
        left: left ?? this.left,
        right: right ?? this.right,
        bottom: bottom ?? this.bottom,
        l: l ?? this.l,
        c: c ?? this.c,
        r: r ?? this.r,
        b: b ?? this.b,
      );

  /// 點在 (x, y) 要做什麼
  String actionAt(double x, double y, Size size) {
    if (bottom < 0.995 && y > size.height * bottom) return b;
    if (x < size.width * left) return l;
    if (x > size.width * right) return r;
    return c;
  }

  static const labels = {'prev': '上一頁', 'next': '下一頁', 'menu': '顯示選單', 'none': '不動作'};
}

class TapZonePage extends StatefulWidget {
  final Color bg;
  final Color fg;
  final String storeKey;
  const TapZonePage({super.key, required this.bg, required this.fg, this.storeKey = 'tapZones'});

  @override
  State<TapZonePage> createState() => _TapZonePageState();
}

class _TapZonePageState extends State<TapZonePage> {
  late TapZones z = TapZones.load(widget.storeKey);

  Future<void> _pick(String zone) async {
    final cur = switch (zone) { 'l' => z.l, 'c' => z.c, 'r' => z.r, _ => z.b };
    final v = await showModalBottomSheet<String>(
      context: context,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          for (final e in TapZones.labels.entries)
            ListTile(
              title: Text(e.value),
              trailing: e.key == cur ? const Icon(Icons.check) : null,
              onTap: () => Navigator.pop(c, e.key),
            ),
        ]),
      ),
    );
    if (v == null) return;
    setState(() => z = switch (zone) {
          'l' => z.copyWith(l: v),
          'c' => z.copyWith(c: v),
          'r' => z.copyWith(r: v),
          _ => z.copyWith(b: v),
        });
  }

  @override
  Widget build(BuildContext context) {
    final fg = widget.fg;
    final media = MediaQuery.of(context);
    return Scaffold(
      backgroundColor: widget.bg,
      body: LayoutBuilder(builder: (context, c) {
        final w = c.maxWidth, h = c.maxHeight;
        final hasBottom = z.bottom < 0.995;
        final top = hasBottom ? h * z.bottom : h;
        Widget zone(String key, String action, Rect r, double shade, String hint) => Positioned.fromRect(
              rect: r,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _pick(key),
                child: Container(
                  color: fg.withValues(alpha: shade),
                  alignment: Alignment.center,
                  padding: const EdgeInsets.all(6),
                  child: Text(
                    '點擊\n${TapZones.labels[action]}\n$hint',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: fg, fontSize: 14, height: 1.45),
                  ),
                ),
              ),
            );
        // 可拖曳的分隔線
        Widget vHandle(double x, void Function(double) onMove) => Positioned(
              left: x - 16,
              top: 0,
              width: 32,
              height: top,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onHorizontalDragUpdate: (d) => onMove(d.globalPosition.dx / w),
                child: Center(child: Container(width: 3, color: fg.withValues(alpha: 0.6))),
              ),
            );
        return Stack(children: [
          zone('l', z.l, Rect.fromLTWH(0, 0, w * z.left, top), 0.10, '(左右拖曳邊線\n調整大小)'),
          zone('c', z.c, Rect.fromLTWH(w * z.left, 0, w * (z.right - z.left), top), 0.22, ''),
          zone('r', z.r, Rect.fromLTWH(w * z.right, 0, w * (1 - z.right), top), 0.06, '(左右拖曳邊線\n調整大小)'),
          if (hasBottom) zone('b', z.b, Rect.fromLTWH(0, top, w, h - top), 0.14, '(上下拖曳邊線調整大小)'),
          vHandle(w * z.left, (v) => setState(() => z = z.copyWith(left: v.clamp(0.08, z.right - 0.12)))),
          vHandle(w * z.right, (v) => setState(() => z = z.copyWith(right: v.clamp(z.left + 0.12, 0.92)))),
          // 底部區域的上緣（拖到最下面就沒有底部區域）
          Positioned(
            left: 0,
            right: 0,
            top: top - 16,
            height: 32,
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onVerticalDragUpdate: (d) => setState(() {
                final v = (d.globalPosition.dy / h).clamp(0.5, 1.0);
                z = z.copyWith(bottom: v > 0.97 ? 1.0 : v);
              }),
              child: Center(
                child: hasBottom
                    ? Container(height: 3, color: fg.withValues(alpha: 0.6))
                    : Container(
                        margin: EdgeInsets.only(bottom: media.padding.bottom),
                        width: 60,
                        height: 5,
                        decoration: BoxDecoration(color: fg.withValues(alpha: 0.6), borderRadius: BorderRadius.circular(3)),
                      ),
              ),
            ),
          ),
          if (!hasBottom)
            Positioned(
              left: 0,
              right: 0,
              bottom: media.padding.bottom + 22,
              child: IgnorePointer(
                child: Text('往上拖曳下方的橫條，可以加一個底部點擊區',
                    textAlign: TextAlign.center, style: TextStyle(color: fg.withValues(alpha: 0.75), fontSize: 12.5)),
              ),
            ),
          Positioned(
            left: 8,
            right: 8,
            top: media.padding.top + 4,
            child: Row(children: [
              TextButton(onPressed: () => Navigator.pop(context), child: Text('取消', style: TextStyle(color: fg))),
              Expanded(
                child: Center(
                  child: TextButton(
                    onPressed: () => setState(() => z = TapZones.defaults),
                    child: Text('恢復預設', style: TextStyle(color: fg)),
                  ),
                ),
              ),
              TextButton(
                onPressed: () {
                  AppStore.instance.set(widget.storeKey, z.toJson());
                  Navigator.pop(context);
                },
                child: Text('完成', style: TextStyle(color: fg, fontWeight: FontWeight.w700)),
              ),
            ]),
          ),
        ]);
      }),
    );
  }
}
