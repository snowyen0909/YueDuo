// 無模型純 Dart 漫畫文字筆畫消字修復（靈感來自 VeneraX TextInpainter）：
// 針對每個氣泡區域偵測文字筆畫遮罩並由周圍背景像素向內擴散重建，
// 盡量保留原始氣泡形狀、網點與漸層，零額外模型下載、可在記憶體即時運算。

import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

class InpaintedPatch {
  final int left;
  final int top;
  final int width;
  final int height;
  final Uint8List rgba;

  const InpaintedPatch({
    required this.left,
    required this.top,
    required this.width,
    required this.height,
    required this.rgba,
  });
}

abstract final class MangaTextInpainter {
  /// 從原圖 [srcRgba]（[imgW] × [imgH]）擷取標準化區域 [(x, y, w, h)] 並抹除文字筆畫重建背景。
  /// 同時支援白底黑字、黑底白字與彩色／網點氣泡。
  static InpaintedPatch? eraseRegion(
    Uint8List srcRgba,
    int imgW,
    int imgH, {
    required double x,
    required double y,
    required double w,
    required double h,
  }) {
    if (imgW <= 0 || imgH <= 0 || srcRgba.length < imgW * imgH * 4) return null;

    // 外擴一圈取樣安全邊界（供背景色判斷與向內重建種子點使用）
    final padX = math.max(w * 0.08, 0.008);
    final padY = math.max(h * 0.08, 0.006);
    final left = ((x - padX).clamp(0.0, 1.0) * imgW).floor().clamp(0, imgW - 1);
    final top = ((y - padY).clamp(0.0, 1.0) * imgH).floor().clamp(0, imgH - 1);
    final right = ((x + w + padX).clamp(0.0, 1.0) * imgW).ceil().clamp(left + 1, imgW);
    final bottom = ((y + h + padY).clamp(0.0, 1.0) * imgH).ceil().clamp(top + 1, imgH);
    final rw = right - left;
    final rh = bottom - top;
    if (rw < 6 || rh < 6) return null;

    // 1. 複製區域 RGBA 並計算灰階亮度
    final patch = Uint8List(rw * rh * 4);
    final lum = Uint8List(rw * rh);
    for (var py = 0; py < rh; py++) {
      final srcRow = (top + py) * imgW + left;
      final dstRow = py * rw;
      for (var px = 0; px < rw; px++) {
        final sOff = (srcRow + px) * 4;
        final dIdx = dstRow + px;
        final dOff = dIdx * 4;
        final r = srcRgba[sOff];
        final g = srcRgba[sOff + 1];
        final b = srcRgba[sOff + 2];
        patch[dOff] = r;
        patch[dOff + 1] = g;
        patch[dOff + 2] = b;
        patch[dOff + 3] = 255;
        lum[dIdx] = ((77 * r + 150 * g + 29 * b) >> 8).clamp(0, 255);
      }
    }

    // 2. 統計外框像素亮度分佈，判斷氣泡是亮底還是暗底
    final borderLums = <int>[];
    for (var px = 0; px < rw; px++) {
      borderLums.add(lum[px]);
      borderLums.add(lum[(rh - 1) * rw + px]);
    }
    for (var py = 1; py < rh - 1; py++) {
      borderLums.add(lum[py * rw]);
      borderLums.add(lum[py * rw + rw - 1]);
    }
    borderLums.sort();
    final bgLum = borderLums[borderLums.length ~/ 2];
    final isLightBg = bgLum >= 120;

    // 計算背景 RGB 中位數（作為極端全黑遮罩時的兜底色）
    final rs = <int>[], gs = <int>[], bs = <int>[];
    for (var px = 0; px < rw; px += math.max(1, rw ~/ 16)) {
      for (final py in [0, rh - 1]) {
        final o = (py * rw + px) * 4;
        rs.add(patch[o]);
        gs.add(patch[o + 1]);
        bs.add(patch[o + 2]);
      }
    }
    rs.sort();
    gs.sort();
    bs.sort();
    final bgR = rs[rs.length ~/ 2];
    final bgG = gs[gs.length ~/ 2];
    final bgB = bs[bs.length ~/ 2];

    // 3. 在核心文字框內偵測筆畫像素（與背景亮度差明顯者標記為 1）
    final innerL = math.max(1, (rw * 0.06).floor());
    final innerT = math.max(1, (rh * 0.06).floor());
    final innerR = math.min(rw - 1, rw - innerL);
    final innerB = math.min(rh - 1, rh - innerT);
    final mask = Uint8List(rw * rh);
    const thresh = 38;
    var maskedCount = 0;
    for (var py = innerT; py < innerB; py++) {
      final row = py * rw;
      for (var px = innerL; px < innerR; px++) {
        final idx = row + px;
        final l = lum[idx];
        final isStroke = isLightBg ? (bgLum - l > thresh) : (l - bgLum > thresh);
        if (isStroke) {
          mask[idx] = 1;
          maskedCount++;
        }
      }
    }
    if (maskedCount == 0) {
      return InpaintedPatch(left: left, top: top, width: rw, height: rh, rgba: patch);
    }

    // 4. 形態學膨脹 2 像素（吞掉抗鋸齒灰邊與細微振假名外緣）
    final dilated = Uint8List.fromList(mask);
    for (var pass = 0; pass < 2; pass++) {
      final srcM = pass == 0 ? mask : Uint8List.fromList(dilated);
      for (var py = 1; py < rh - 1; py++) {
        final row = py * rw;
        for (var px = 1; px < rw - 1; px++) {
          if (srcM[row + px] == 1) continue;
          if (srcM[row + px - 1] == 1 ||
              srcM[row + px + 1] == 1 ||
              srcM[row - rw + px] == 1 ||
              srcM[row + rw + px] == 1) {
            dilated[row + px] = 1;
          }
        }
      }
    }

    // 5. 由外向內 BFS 邊界像素擴散重建被遮罩區域（保留漸層與氣泡外框）
    final known = Uint8List(rw * rh);
    final queue = Queue<int>();
    for (var i = 0; i < rw * rh; i++) {
      if (dilated[i] == 0) {
        known[i] = 1;
      }
    }
    // 找出緊貼已知像素的待填邊界像素入佇列
    final queued = Uint8List(rw * rh);
    for (var py = 0; py < rh; py++) {
      final row = py * rw;
      for (var px = 0; px < rw; px++) {
        final idx = row + px;
        if (known[idx] == 1) continue;
        if ((px > 0 && known[idx - 1] == 1) ||
            (px + 1 < rw && known[idx + 1] == 1) ||
            (py > 0 && known[idx - rw] == 1) ||
            (py + 1 < rh && known[idx + rw] == 1)) {
          queued[idx] = 1;
          queue.add(idx);
        }
      }
    }

    while (queue.isNotEmpty) {
      final idx = queue.removeFirst();
      final px = idx % rw;
      final py = idx ~/ rw;
      var sr = 0, sg = 0, sb = 0, cnt = 0;
      void accum(int nIdx) {
        if (known[nIdx] == 1) {
          final o = nIdx * 4;
          sr += patch[o];
          sg += patch[o + 1];
          sb += patch[o + 2];
          cnt++;
        } else if (queued[nIdx] == 0) {
          queued[nIdx] = 1;
          queue.add(nIdx);
        }
      }

      if (px > 0) accum(idx - 1);
      if (px + 1 < rw) accum(idx + 1);
      if (py > 0) accum(idx - rw);
      if (py + 1 < rh) accum(idx + rw);

      final o = idx * 4;
      if (cnt > 0) {
        patch[o] = sr ~/ cnt;
        patch[o + 1] = sg ~/ cnt;
        patch[o + 2] = sb ~/ cnt;
      } else {
        patch[o] = bgR;
        patch[o + 1] = bgG;
        patch[o + 2] = bgB;
      }
      known[idx] = 1;
    }

    // 兜底：若存在未連通孤島像素，填入背景中位色
    for (var i = 0; i < rw * rh; i++) {
      if (known[i] == 0) {
        final o = i * 4;
        patch[o] = bgR;
        patch[o + 1] = bgG;
        patch[o + 2] = bgB;
      }
    }

    return InpaintedPatch(left: left, top: top, width: rw, height: rh, rgba: patch);
  }
}
