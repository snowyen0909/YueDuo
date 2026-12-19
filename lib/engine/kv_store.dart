import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// 簡單的持久化鍵值表：書源變數（source.setVariable）、登入標頭、cache.put 都存在這裡。
class KvStore {
  KvStore._();
  static final instance = KvStore._();

  final Map<String, String> _data = {};
  final Map<String, int> _expire = {};
  bool _loaded = false;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final p = await SharedPreferences.getInstance();
      final m = jsonDecode(p.getString('kv') ?? '{}') as Map;
      (m['data'] as Map? ?? {}).forEach((k, v) => _data['$k'] = '$v');
      (m['expire'] as Map? ?? {}).forEach((k, v) => _expire['$k'] = (v as num).toInt());
    } catch (_) {}
  }

  Future<void> _save() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('kv', jsonEncode({'data': _data, 'expire': _expire}));
    } catch (_) {}
  }

  String? get(String key) {
    final exp = _expire[key];
    if (exp != null && exp > 0 && DateTime.now().millisecondsSinceEpoch > exp) {
      _data.remove(key);
      _expire.remove(key);
      _save();
      return null;
    }
    return _data[key];
  }

  /// 某個前綴開頭的所有鍵（備份用）
  Map<String, String> withPrefix(String prefix) => {for (final e in _data.entries) if (e.key.startsWith(prefix)) e.key: e.value};

  /// 匯出所有未過期的鍵值（含書源登入資訊、變數、裝置 ID、快取設定等，供完整備份用）。
  Map<String, dynamic> exportAll() {
    final now = DateTime.now().millisecondsSinceEpoch;
    final data = <String, String>{};
    final expire = <String, int>{};
    for (final e in _data.entries) {
      final exp = _expire[e.key];
      if (exp != null && exp > 0 && now > exp) continue;
      data[e.key] = e.value;
      if (exp != null && exp > 0) expire[e.key] = exp;
    }
    return {'data': data, 'expire': expire};
  }

  /// 還原備份中的鍵值表；[skipKeys] 可跳過由其他模組專門合併的鍵（例如 aidoku.installed）。
  Future<void> importAll(Map raw, {bool merge = true, Set<String> skipKeys = const {}}) async {
    await load();
    if (!merge) {
      _data.clear();
      _expire.clear();
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final rawData = raw['data'] is Map ? (raw['data'] as Map) : raw;
    final rawExpire = raw['expire'] is Map ? (raw['expire'] as Map) : const <dynamic, dynamic>{};
    for (final e in rawData.entries) {
      final k = '${e.key}';
      if (skipKeys.contains(k) || e.value == null) continue;
      final expVal = rawExpire[k];
      final exp = expVal is num ? expVal.toInt() : null;
      if (exp != null && exp > 0 && now > exp) continue;
      _data[k] = '${e.value}';
      if (exp != null && exp > 0) {
        _expire[k] = exp;
      } else {
        _expire.remove(k);
      }
    }
    await _save();
  }

  /// [seconds] 為 0 表示永久保存。
  void put(String key, String? value, {int seconds = 0}) {
    if (value == null) {
      _data.remove(key);
      _expire.remove(key);
    } else {
      _data[key] = value;
      if (seconds > 0) {
        _expire[key] = DateTime.now().millisecondsSinceEpoch + seconds * 1000;
      } else {
        _expire.remove(key);
      }
    }
    _save();
  }
}
