// Aidoku canvas 的繪圖：變形（set_transform）、填色（fill）、描邊（stroke）、文字（draw_text）。
// 原版用 CoreGraphics；這裡用 package:image 自己畫，座標一樣是左上角為原點、往下為正。

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'postcard.dart';

/// 2D 仿射變換：x' = a·x + c·y + e，y' = b·x + d·y + f
class Affine {
  final double a, b, c, d, e, f;
  const Affine(this.a, this.b, this.c, this.d, this.e, this.f);
  static const identity = Affine(1, 0, 0, 1, 0, 0);

  /// 同 CoreGraphics：先平移、再縮放、再旋轉（套到點上是反過來）
  factory Affine.fromCanvas(double tx, double ty, double sx, double sy, double angle) {
    final cs = math.cos(angle), sn = math.sin(angle);
    // T · S · R
    return Affine(sx * cs, sy * sn, -sx * sn, sy * cs, tx, ty);
  }

  bool get isIdentity => a == 1 && b == 0 && c == 0 && d == 1 && e == 0 && f == 0;
  bool get axisAligned => b.abs() < 1e-9 && c.abs() < 1e-9;

  (double, double) apply(double x, double y) => (a * x + c * y + e, b * x + d * y + f);

  Affine? inverse() {
    final det = a * d - b * c;
    if (det.abs() < 1e-12) return null;
    return Affine(d / det, -b / det, -c / det, a / det, (c * f - d * e) / det, (b * e - a * f) / det);
  }
}

typedef Pt = (double, double);

/// 一段子路徑（已經把曲線切成折線）
class SubPath {
  final List<Pt> points;
  bool closed;
  SubPath(this.points, {this.closed = false});
}

/// 解出書源傳來的 Path（postcard：`Vec<PathOp>`），曲線切成折線，並套上變換
List<SubPath> parsePath(Uint8List data, Affine t) {
  final r = PostcardReader(data);
  final out = <SubPath>[];
  SubPath? cur;
  Pt last = (0, 0);
  Pt start = (0, 0);
  Pt p() => (r.f32(), r.f32());
  void add(Pt q) {
    cur ??= SubPath([t.apply(last.$1, last.$2)]);
    cur!.points.add(t.apply(q.$1, q.$2));
    last = q;
  }

  final n = r.varint();
  for (var k = 0; k < n; k++) {
    switch (r.varint()) {
      case 0: // moveTo
        final q = p();
        if (cur != null && cur!.points.length > 1) out.add(cur!);
        cur = SubPath([t.apply(q.$1, q.$2)]);
        last = q;
        start = q;
      case 1: // lineTo
        add(p());
      case 2: // quadTo(終點, 控制點)
        final to = p(), ctl = p();
        final from = last;
        for (var i = 1; i <= 16; i++) {
          final s = i / 16, u = 1 - s;
          add((u * u * from.$1 + 2 * u * s * ctl.$1 + s * s * to.$1, u * u * from.$2 + 2 * u * s * ctl.$2 + s * s * to.$2));
        }
      case 3: // cubicTo(終點, 控制點 1, 控制點 2)
        final to = p(), c1 = p(), c2 = p();
        final from = last;
        for (var i = 1; i <= 24; i++) {
          final s = i / 24, u = 1 - s;
          add((
            u * u * u * from.$1 + 3 * u * u * s * c1.$1 + 3 * u * s * s * c2.$1 + s * s * s * to.$1,
            u * u * u * from.$2 + 3 * u * u * s * c1.$2 + 3 * u * s * s * c2.$2 + s * s * s * to.$2,
          ));
        }
      case 4: // arc(圓心, 半徑, 起始角, 掃過角)：同原版，終止角是掃過角的絕對值，正的順時針
        final c = p();
        final radius = r.f32(), a0 = r.f32(), sweep = r.f32();
        final cw = sweep >= 0;
        var a1 = sweep.abs();
        // 順時針（在使用者座標裡角度遞減）
        if (cw) {
          while (a1 > a0) {
            a1 -= 2 * math.pi;
          }
        } else {
          while (a1 < a0) {
            a1 += 2 * math.pi;
          }
        }
        final steps = math.max(8, ((a1 - a0).abs() / (math.pi / 32)).ceil());
        final first = (c.$1 + radius * math.cos(a0), c.$2 + radius * math.sin(a0));
        if (cur == null) {
          cur = SubPath([t.apply(first.$1, first.$2)]);
          last = first;
          start = first;
        } else {
          add(first);
        }
        for (var i = 1; i <= steps; i++) {
          final ang = a0 + (a1 - a0) * i / steps;
          add((c.$1 + radius * math.cos(ang), c.$2 + radius * math.sin(ang)));
        }
      case 5: // close
        if (cur != null) {
          cur!.closed = true;
          out.add(cur!);
        }
        cur = null;
        last = start;
      default:
        throw const FormatException('路徑格式錯誤');
    }
  }
  if (cur != null && cur!.points.length > 1) out.add(cur!);
  return out;
}

img.Color rgba(double r, double g, double b, double a) =>
    img.ColorRgba8((r.clamp(0, 1) * 255).round(), (g.clamp(0, 1) * 255).round(), (b.clamp(0, 1) * 255).round(),
        (a.clamp(0, 1) * 255).round());

/// 填滿多邊形（非零環繞規則），每像素取中心點判斷
void fillPolygons(img.Image im, List<List<Pt>> polys, img.Color color) {
  final edges = <(double, double, double, double, int)>[];
  var minY = double.infinity, maxY = -double.infinity;
  for (final poly in polys) {
    if (poly.length < 3) continue;
    for (var i = 0; i < poly.length; i++) {
      final p = poly[i], q = poly[(i + 1) % poly.length];
      if (p.$2 == q.$2) continue;
      final dir = q.$2 > p.$2 ? 1 : -1;
      edges.add(dir > 0 ? (p.$1, p.$2, q.$1, q.$2, 1) : (q.$1, q.$2, p.$1, p.$2, -1));
      minY = math.min(minY, math.min(p.$2, q.$2));
      maxY = math.max(maxY, math.max(p.$2, q.$2));
    }
  }
  if (edges.isEmpty) return;
  final y0 = math.max(0, minY.floor()), y1 = math.min(im.height - 1, maxY.ceil());
  final xs = <(double, int)>[];
  for (var y = y0; y <= y1; y++) {
    final sy = y + 0.5;
    xs.clear();
    for (final e in edges) {
      if (sy < e.$2 || sy >= e.$4) continue;
      final x = e.$1 + (sy - e.$2) * (e.$3 - e.$1) / (e.$4 - e.$2);
      xs.add((x, e.$5));
    }
    if (xs.isEmpty) continue;
    xs.sort((p, q) => p.$1.compareTo(q.$1));
    var wind = 0;
    for (var i = 0; i < xs.length - 1; i++) {
      wind += xs[i].$2;
      if (wind == 0) continue;
      final xa = math.max(0, (xs[i].$1 - 0.5).ceil()), xb = math.min(im.width - 1, (xs[i + 1].$1 - 0.5).ceil() - 1);
      for (var x = xa; x <= xb; x++) {
        _blend(im, x, y, color);
      }
    }
  }
}

void _blend(img.Image im, int x, int y, img.Color c) {
  final a = c.a / 255;
  if (a >= 0.999) {
    im.setPixel(x, y, c);
    return;
  }
  if (a <= 0) return;
  final p = im.getPixel(x, y);
  im.setPixelRgba(x, y, (c.r * a + p.r * (1 - a)).round(), (c.g * a + p.g * (1 - a)).round(), (c.b * a + p.b * (1 - a)).round(),
      math.max(p.a.toInt(), c.a.toInt()));
}

/// 描邊：每段畫成有寬度的四邊形，圓角／圓頭在端點補圓；有虛線就先切段
void strokePaths(img.Image im, List<SubPath> paths, Uint8List styleData, double scale) {
  final r = PostcardReader(styleData);
  final color = rgba(r.f32(), r.f32(), r.f32(), r.f32());
  final width = math.max(0.5, r.f32() * scale);
  final cap = r.u8(), join = r.u8();
  r.f32(); // miterLimit
  final dash = r.list(() => r.f32() * scale);
  final dashOffset = r.f32() * scale;
  final hw = width / 2;
  final polys = <List<Pt>>[];
  void segment(Pt p, Pt q) {
    final dx = q.$1 - p.$1, dy = q.$2 - p.$2;
    final len = math.sqrt(dx * dx + dy * dy);
    if (len < 1e-6) return;
    final nx = -dy / len * hw, ny = dx / len * hw;
    // 方頭延伸半個線寬
    final ex = cap == 1 ? dx / len * hw : 0.0, ey = cap == 1 ? dy / len * hw : 0.0;
    polys.add([
      (p.$1 + nx - ex, p.$2 + ny - ey),
      (q.$1 + nx + ex, q.$2 + ny + ey),
      (q.$1 - nx + ex, q.$2 - ny + ey),
      (p.$1 - nx - ex, p.$2 - ny - ey),
    ]);
  }

  List<Pt> circle(Pt c) => [for (var i = 0; i < 16; i++) (c.$1 + hw * math.cos(i * math.pi / 8), c.$2 + hw * math.sin(i * math.pi / 8))];

  for (final sp in paths) {
    final pts = [...sp.points, if (sp.closed) sp.points.first];
    if (dash.isEmpty || dash.every((d) => d <= 0)) {
      for (var i = 0; i < pts.length - 1; i++) {
        segment(pts[i], pts[i + 1]);
      }
      if (width > 2 && (join == 0 || cap == 0)) {
        for (final p in pts) {
          polys.add(circle(p));
        }
      }
      continue;
    }
    // 虛線
    var di = 0;
    var left = dash[0] - dashOffset % dash.fold(0.0, (s, d) => s + d);
    while (left <= 0) {
      di = (di + 1) % dash.length;
      left += dash[di];
    }
    for (var i = 0; i < pts.length - 1; i++) {
      var p = pts[i];
      final q = pts[i + 1];
      var segLen = math.sqrt(math.pow(q.$1 - p.$1, 2) + math.pow(q.$2 - p.$2, 2));
      while (segLen > 0) {
        final take = math.min(left, segLen);
        final t = take / segLen;
        final m = (p.$1 + (q.$1 - p.$1) * t, p.$2 + (q.$2 - p.$2) * t);
        if (di.isEven) segment(p, m);
        p = m;
        segLen -= take;
        left -= take;
        if (left <= 1e-6) {
          di = (di + 1) % dash.length;
          left = dash[di];
        }
      }
    }
  }
  for (final poly in polys) {
    fillPolygons(im, [poly], color);
  }
}

/// 把來源圖的一塊（src 矩形）畫到畫布的 dst 矩形，套上變換（有旋轉時逐點反算，取最近的像素）
void drawTransformed(img.Image canvas, img.Image src, int sx, int sy, int sw, int sh, double dx, double dy, double dw, double dh,
    Affine t, {bool blend = false}) {
  if (sw <= 0 || sh <= 0 || dw <= 0 || dh <= 0) return;
  // dst 矩形 → 畫布座標
  final corners = [t.apply(dx, dy), t.apply(dx + dw, dy), t.apply(dx, dy + dh), t.apply(dx + dw, dy + dh)];
  if (t.axisAligned) {
    final x0 = corners.map((c) => c.$1).reduce(math.min), x1 = corners.map((c) => c.$1).reduce(math.max);
    final y0 = corners.map((c) => c.$2).reduce(math.min), y1 = corners.map((c) => c.$2).reduce(math.max);
    var part = img.copyCrop(src, x: sx, y: sy, width: sw, height: sh);
    if (t.a < 0) part = img.flipHorizontal(part);
    if (t.d < 0) part = img.flipVertical(part);
    img.compositeImage(canvas, part,
        dstX: x0.round(), dstY: y0.round(), dstW: (x1 - x0).round(), dstH: (y1 - y0).round(),
        blend: blend ? img.BlendMode.alpha : img.BlendMode.direct);
    return;
  }
  final inv = t.inverse();
  if (inv == null) return;
  final bx0 = math.max(0, corners.map((c) => c.$1).reduce(math.min).floor());
  final bx1 = math.min(canvas.width - 1, corners.map((c) => c.$1).reduce(math.max).ceil());
  final by0 = math.max(0, corners.map((c) => c.$2).reduce(math.min).floor());
  final by1 = math.min(canvas.height - 1, corners.map((c) => c.$2).reduce(math.max).ceil());
  for (var y = by0; y <= by1; y++) {
    for (var x = bx0; x <= bx1; x++) {
      final (ux, uy) = inv.apply(x + 0.5, y + 0.5);
      final fx = (ux - dx) / dw, fy = (uy - dy) / dh;
      if (fx < 0 || fx >= 1 || fy < 0 || fy >= 1) continue;
      final px = src.getPixel(sx + (fx * sw).floor(), sy + (fy * sh).floor());
      if (blend) {
        _blend(canvas, x, y, img.ColorRgba8(px.r.toInt(), px.g.toInt(), px.b.toInt(), px.a.toInt()));
      } else {
        canvas.setPixel(x, y, px);
      }
    }
  }
}

/// 文字：用內建的點陣字型（只有英數字和符號），挑最接近的大小
void drawText(img.Image im, String text, double size, double x, double y, img.Color color, Affine t) {
  final font = size >= 36 ? img.arial48 : (size >= 19 ? img.arial24 : img.arial14);
  final ascii = text.runes.where((c) => c >= 32 && c < 127).map(String.fromCharCode).join();
  if (ascii.isEmpty) return;
  final (px, py) = t.apply(x, y);
  img.drawString(im, ascii, font: font, x: px.round(), y: py.round(), color: color);
}
