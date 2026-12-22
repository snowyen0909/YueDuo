// 音量鍵翻頁：iOS 沒有音量鍵事件，改成監聽系統音量的變化——
// 音量變大＝上一頁、變小＝下一頁，翻完再把音量調回原本的值。
//
// 系統只有一個音量監聽，所以所有閱讀頁共用一個：最後打開的那頁接收翻頁，
// 關掉後交回給下面那頁（例如從小說閱讀器切到漫畫、或漫畫換成小說時不會互相關掉）。

import 'dart:async';
import 'dart:io';

import 'package:volume_controller/volume_controller.dart';

import '../services/android_controls.dart';
import '../services/debug_log.dart';
import '../store.dart';

class VolumeKeyPager {
  VolumeKeyPager(this.onTurn);

  /// dir：-1 上一頁、1 下一頁
  final void Function(int dir) onTurn;

  static bool get enabled => AppStore.instance.getB('volumeKeyTurn');

  /// 目前開著的閱讀頁（最後一個接收翻頁）
  static final List<VolumeKeyPager> _active = [];
  static StreamSubscription<double>? _sub;
  static double? _base;
  static double? _original;
  static bool _resetting = false;
  static Future<void> _busy = Future.value();

  bool get running => _active.contains(this);

  Future<void> start() {
    if (!enabled || _active.contains(this)) return Future.value();
    _active.add(this);
    if (Platform.isAndroid) {
      return AndroidControls.volumeKeys((dir) {
        if (_active.isNotEmpty && enabled) _active.last.onTurn(dir);
      });
    }
    return _busy = _busy.then((_) async {
        if (_sub != null || _active.isEmpty) return;
        final vc = VolumeController.instance;
        vc.showSystemUI = false;
        try {
          final v = await vc.getVolume();
          _original = v;
          // 音量在最大或最小時按了不會變，先往中間挪一點
          final base = v.clamp(0.1, 0.9);
          // 一定設一次：這樣才會在畫面上放好隱藏的音量元件，
          // 之後按音量鍵不會跳出系統音量框，調回音量也才調得動
          await vc.setVolume(base);
          _base = base;
          _sub = vc.addListener(_onVolume, fetchInitialVolume: false);
        } catch (e) {
          DebugLog.add('音量鍵', '無法啟用：$e');
        }
      });
  }

  static void _onVolume(double v) {
    final b = _base;
    if (b == null || _resetting || (v - b).abs() < 0.01 || _active.isEmpty) return;
    _active.last.onTurn(v > b ? -1 : 1);
    _resetting = true;
    VolumeController.instance.setVolume(b).whenComplete(() {
      Future<void>.delayed(const Duration(milliseconds: 150), () => _resetting = false);
    });
  }

  Future<void> stop({bool restore = true}) {
    // 不是開著的（或還有別頁在用）就馬上回傳，不要等系統音量
    if (!_active.remove(this) || _active.isNotEmpty) return Future.value();
    if (Platform.isAndroid) return AndroidControls.volumeKeys(null);
    return _busy = _busy.then((_) async {
        if (_active.isNotEmpty) return;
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
      });
  }
}
