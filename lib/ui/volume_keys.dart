// 音量鍵翻頁：iOS 沒有音量鍵事件，改成監聽系統音量的變化——
// 音量變大＝上一頁、變小＝下一頁，翻完再把音量調回原本的值。

import 'dart:async';

import 'package:volume_controller/volume_controller.dart';

import '../services/debug_log.dart';
import '../store.dart';

class VolumeKeyPager {
  VolumeKeyPager(this.onTurn);

  /// dir：-1 上一頁、1 下一頁
  final void Function(int dir) onTurn;

  StreamSubscription<double>? _sub;
  double? _base;
  double? _original;
  bool _resetting = false;

  static bool get enabled => AppStore.instance.getB('volumeKeyTurn');

  Future<void> start() async {
    if (_sub != null || !enabled) return;
    final vc = VolumeController.instance;
    vc.showSystemUI = false;
    try {
      final v = await vc.getVolume();
      _original = v;
      // 音量在最大或最小時按了不會變，先往中間挪一點
      final base = v.clamp(0.1, 0.9);
      if (base != v) await vc.setVolume(base);
      _base = base;
      _sub = vc.addListener(_onVolume, fetchInitialVolume: false);
    } catch (e) {
      DebugLog.add('音量鍵', '無法啟用：$e');
    }
  }

  void _onVolume(double v) {
    final b = _base;
    if (b == null || _resetting || (v - b).abs() < 0.01) return;
    onTurn(v > b ? -1 : 1);
    _resetting = true;
    VolumeController.instance.setVolume(b).whenComplete(() {
      Future<void>.delayed(const Duration(milliseconds: 150), () => _resetting = false);
    });
  }

  Future<void> stop({bool restore = true}) async {
    final s = _sub;
    _sub = null;
    if (s == null) return;
    await s.cancel();
    try {
      await VolumeController.instance.removeListener();
      final o = _original;
      if (restore && o != null && _base != null && (o - _base!).abs() > 0.01) {
        await VolumeController.instance.setVolume(o);
      }
    } catch (_) {}
    _base = null;
  }
}
