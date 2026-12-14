import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../engine/analyze_url.dart';
import '../models/book.dart';
import '../models/book_source.dart';
import '../store.dart';

/// WebDAV 備份與進度同步（例如堅果雲：https://dav.jianguoyun.com/dav/ ，密碼用「應用密碼」）。
///
/// 檔案放在伺服器的 `legado_flutter/` 資料夾：
///  - backup.json：書源、書架、設定
///  - `progress/md5(書名|作者).json`：每本書的閱讀進度
class WebDav {
  final String url;
  final String user;
  final String pass;

  WebDav(String url, this.user, this.pass) : url = url.endsWith('/') ? url : '$url/';

  static WebDav? fromSettings() {
    final s = AppStore.instance;
    final u = s.getS('webdavUrl');
    if (u.isEmpty) return null;
    return WebDav(u, s.getS('webdavUser'), s.getS('webdavPass'));
  }

  static const dir = 'legado_flutter/';

  Map<String, String> get _auth => {
        'Authorization': 'Basic ${base64.encode(utf8.encode('$user:$pass'))}',
        'User-Agent': 'legado_flutter',
      };

  Future<http.Response> _send(String method, String path, {String? body, Map<String, String>? headers}) async {
    final req = http.Request(method, Uri.parse('$url$path'))..headers.addAll({..._auth, ...?headers});
    if (body != null) req.bodyBytes = utf8.encode(body);
    final streamed = await AnalyzeUrl.client.send(req).timeout(const Duration(seconds: 20));
    return http.Response.fromStream(streamed);
  }

  /// 測試連線；回傳 null 表示成功，否則為錯誤訊息。
  Future<String?> check() async {
    try {
      final r = await _send('PROPFIND', '', headers: {'Depth': '0'});
      if (r.statusCode == 401) return '帳號或密碼錯誤（401）';
      if (r.statusCode >= 400) return 'HTTP ${r.statusCode}';
      await _mkdirs();
      return null;
    } catch (e) {
      return '$e';
    }
  }

  Future<void> _mkdirs() async {
    for (final d in [dir, '${dir}progress/']) {
      final r = await _send('MKCOL', d);
      // 201 建立成功、405 已存在
      if (r.statusCode >= 400 && r.statusCode != 405) {
        throw Exception('建立資料夾失敗 $d：HTTP ${r.statusCode}');
      }
    }
  }

  Future<void> _put(String path, String body) async {
    final r = await _send('PUT', path, body: body, headers: {'Content-Type': 'application/json; charset=utf-8'});
    if (r.statusCode >= 400) throw Exception('上傳失敗：HTTP ${r.statusCode}');
  }

  Future<String?> _get(String path) async {
    final r = await _send('GET', path);
    if (r.statusCode == 404) return null;
    if (r.statusCode >= 400) throw Exception('下載失敗：HTTP ${r.statusCode}');
    return utf8.decode(r.bodyBytes, allowMalformed: true);
  }

  // ───────────────────────── 備份 / 還原 ─────────────────────────

  Future<void> backup() async {
    await _mkdirs();
    final s = AppStore.instance;
    final data = {
      'app': 'legado_flutter',
      'version': 1,
      'time': DateTime.now().millisecondsSinceEpoch,
      'sources': s.sources.map((e) => e.toJson()).toList(),
      'shelf': s.shelf.map((e) => e.toJson()).toList(),
      'settings': s.exportSettings(),
    };
    await _put('${dir}backup.json', jsonEncode(data));
  }

  /// 回傳 (書源數, 書架數)
  Future<(int, int)> restore() async {
    final text = await _get('${dir}backup.json');
    if (text == null) throw Exception('伺服器上還沒有備份');
    final data = jsonDecode(text) as Map;
    final s = AppStore.instance;
    final sources = (data['sources'] as List? ?? []).whereType<Map>().map((m) => BookSource(Map<String, dynamic>.from(m)));
    for (final src in sources) {
      final i = s.sources.indexWhere((e) => e.url == src.url);
      i >= 0 ? s.sources[i] = src : s.sources.add(src);
    }
    final books = (data['shelf'] as List? ?? []).whereType<Map>().map((m) => Book.fromJson(Map<String, dynamic>.from(m)));
    for (final b in books) {
      final i = s.shelf.indexWhere((e) => e.bookUrl == b.bookUrl);
      if (i < 0) {
        s.shelf.add(b);
      } else if (b.lastReadTime > s.shelf[i].lastReadTime) {
        s.shelf[i] = b;
      }
    }
    if (data['settings'] is Map) s.importSettings(Map<String, dynamic>.from(data['settings']));
    await s.saveSources();
    await s.saveShelf();
    return (sources.length, books.length);
  }

  // ───────────────────────── 進度同步 ─────────────────────────

  static String _progressPath(Book b) => '${dir}progress/${md5.convert(utf8.encode(b.identity))}.json';

  Future<void> uploadProgress(Book b) => _put(
      _progressPath(b),
      jsonEncode({
        'name': b.name,
        'author': b.author,
        'durChapterIndex': b.durChapterIndex,
        'durChapterTitle': b.durChapterTitle,
        'durChapterPos': b.durChapterPos,
        'time': b.lastReadTime,
      }));

  /// 若雲端進度比較新，更新 [b] 並回傳 true。
  Future<bool> pullProgress(Book b) async {
    final text = await _get(_progressPath(b));
    if (text == null) return false;
    final m = jsonDecode(text) as Map;
    final t = (m['time'] as num?)?.toInt() ?? 0;
    if (t <= b.lastReadTime) return false;
    b.durChapterIndex = (m['durChapterIndex'] as num?)?.toInt() ?? b.durChapterIndex;
    b.durChapterTitle = '${m['durChapterTitle'] ?? b.durChapterTitle}';
    b.durChapterPos = (m['durChapterPos'] as num?)?.toInt() ?? 0;
    b.lastReadTime = t;
    return true;
  }
}
