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
