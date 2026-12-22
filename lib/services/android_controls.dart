import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'debug_log.dart';

/// 閱讀頁攔截音量鍵，朗讀與有聲書共用一個前景服務。
class AndroidControls {
  static const _channel = MethodChannel('yueduo/controls');
  static final _players = <Object, Future<void> Function()>{};
  static void Function(int)? _turn;
  static bool _initialized = false;

  static Future<void> _set(String method, bool enabled) async {
    if (!_initialized) {
      _initialized = true;
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'turn') {
          _turn?.call(call.arguments as int);
        } else if (call.method == 'pause') {
          await Future.wait(_players.values.toList().map((pause) => pause()));
        }
      });
    }
    try {
      await _channel.invokeMethod<void>(method, enabled);
    } catch (e) {
      DebugLog.add('Android', '$method：$e');
    }
  }

  static Future<void> volumeKeys(void Function(int)? turn) {
    _turn = turn;
    return _set('volumeKeys', turn != null);
  }

  static Future<void> playback(Object owner, Future<void> Function()? pause) async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    final wasPlaying = _players.isNotEmpty;
    if (pause == null) {
      _players.remove(owner);
    } else {
      _players[owner] = pause;
    }
    if (_players.isNotEmpty != wasPlaying) {
      await _set('playback', _players.isNotEmpty);
    }
  }
}
