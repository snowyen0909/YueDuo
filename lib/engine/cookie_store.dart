import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// 依網域保存 Cookie（對應 Legado 的 CookieStore）。
///
/// 網域以「主網域」為鍵，例如 www.a.com 與 m.a.com 共用 a.com 的 Cookie，
/// 與 Legado 的 NetworkUtils.getSubDomain 行為相同。
class CookieStore {
  CookieStore._();
  static final instance = CookieStore._();

  final Map<String, Map<String, String>> _jar = {};
  bool _loaded = false;

  static const _prefsKey = 'cookies';

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final p = await SharedPreferences.getInstance();
      final data = jsonDecode(p.getString(_prefsKey) ?? '{}') as Map;
      data.forEach((k, v) => _jar['$k'] = Map<String, String>.from(v as Map));
    } catch (_) {}
  }

  Future<void> _save() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_prefsKey, jsonEncode(_jar));
    } catch (_) {}
  }

  /// 所有已保存 Cookie 的網域。
  List<String> get domains => _jar.keys.toList()..sort();

  static const _twoLevelTlds = {
    'com.cn', 'net.cn', 'org.cn', 'gov.cn', 'edu.cn', 'com.tw', 'org.tw', 'net.tw', 'idv.tw',
    'com.hk', 'org.hk', 'net.hk', 'co.jp', 'co.uk', 'org.uk', 'co.kr', 'com.au', 'com.sg', 'com.my',
  };

  /// 取主網域：https://m.www.a.com.cn/x → a.com.cn
  static String domainOf(String url) {
    var host = url;
    try {
      final u = Uri.parse(url.contains('://') ? url : 'http://$url');
      if (u.host.isNotEmpty) host = u.host;
    } catch (_) {}
    host = host.toLowerCase();
    if (RegExp(r'^[\d.]+$').hasMatch(host) || !host.contains('.')) return host;
    final parts = host.split('.');
    if (parts.length <= 2) return host;
    final last2 = parts.sublist(parts.length - 2).join('.');
    if (_twoLevelTlds.contains(last2) && parts.length >= 3) {
      return parts.sublist(parts.length - 3).join('.');
    }
    return last2;
  }

  /// 給 HTTP 請求用的 Cookie 字串。
  String getCookie(String url) {
    final m = _jar[domainOf(url)];
    if (m == null || m.isEmpty) return '';
    return m.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }

  String getKey(String url, String key) => _jar[domainOf(url)]?[key] ?? '';

  /// 以 "a=1; b=2" 格式整批設定（會與既有的合併）。
  void setCookie(String url, String cookie) {
    final m = _jar.putIfAbsent(domainOf(url), () => {});
    m.addAll(parseCookieString(cookie));
    _save();
  }

  /// 以 "a=1; b=2" 格式整批取代。
  void replaceCookie(String url, String cookie) {
    _jar[domainOf(url)] = parseCookieString(cookie);
    _save();
  }

  void removeCookie(String url) {
    _jar.remove(domainOf(url));
    _save();
  }

  void clear() {
    _jar.clear();
    _save();
  }

  /// 匯出所有已保存的 Cookie（供完整備份用）。
  Map<String, Map<String, String>> exportAll() => {
        for (final e in _jar.entries)
          if (e.value.isNotEmpty) e.key: Map<String, String>.from(e.value),
      };

  /// 還原備份中的 Cookie；[merge] 為 true 時與既有的 Cookie 合併（備份優先）。
  Future<void> importAll(Map raw, {bool merge = true}) async {
    await load();
    if (!merge) _jar.clear();
    for (final entry in raw.entries) {
      final domain = '${entry.key}'.trim();
      if (domain.isEmpty) continue;
      final v = entry.value;
      Map<String, String> parsed = {};
      if (v is Map) {
        v.forEach((k, val) {
          final ks = '$k'.trim();
          if (ks.isNotEmpty) parsed[ks] = '$val';
        });
      } else if (v is String && v.isNotEmpty) {
        parsed = parseCookieString(v);
      }
      if (parsed.isEmpty) continue;
      final target = _jar.putIfAbsent(domain, () => {});
      target.addAll(parsed);
    }
    await _save();
  }

  /// 把伺服器回傳的 Set-Cookie 存起來。
  /// package:http 會把多個 Set-Cookie 用逗號合併成一個字串，這裡負責拆開。
  void saveResponse(String url, String? setCookieHeader) {
    if (setCookieHeader == null || setCookieHeader.isEmpty) return;
    final m = _jar.putIfAbsent(domainOf(url), () => {});
    for (final one in splitSetCookie(setCookieHeader)) {
      final first = one.split(';').first;
      final i = first.indexOf('=');
      if (i <= 0) continue;
      final name = first.substring(0, i).trim();
      final value = first.substring(i + 1).trim();
      final expired = RegExp(r'max-age\s*=\s*(0|-\d+)', caseSensitive: false).hasMatch(one) ||
          value.isEmpty ||
          value.toLowerCase() == 'deleted';
      if (expired) {
        m.remove(name);
      } else {
        m[name] = value;
      }
    }
    if (m.isEmpty) _jar.remove(domainOf(url));
    _save();
  }

  static List<String> splitSetCookie(String header) =>
      header.split(RegExp(r',(?=\s*[^\s=;,]+=)')).map((s) => s.trim()).where((s) => s.isNotEmpty).toList();

  static Map<String, String> parseCookieString(String cookie) {
    final out = <String, String>{};
    for (final part in cookie.split(';')) {
      final i = part.indexOf('=');
      if (i <= 0) continue;
      final k = part.substring(0, i).trim();
      if (const {'path', 'domain', 'expires', 'max-age', 'samesite'}.contains(k.toLowerCase())) continue;
      out[k] = part.substring(i + 1).trim();
    }
    return out;
  }

  /// 合併兩個 Cookie 字串，後者優先。
  static String merge(String a, String b) {
    final m = parseCookieString(a)..addAll(parseCookieString(b));
    return m.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }
}
