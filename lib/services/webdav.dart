import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../engine/analyze_url.dart';
import '../models/book.dart';
import '../store.dart';
import 'backup.dart';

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

  Future<http.Response> _send(String method, String path, {String? body, Uint8List? bodyBytes, Map<String, String>? headers}) async {
    final req = http.Request(method, Uri.parse('$url$path'))..headers.addAll({..._auth, ...?headers});
    if (bodyBytes != null) {
      req.bodyBytes = bodyBytes;
    } else if (body != null) {
      req.bodyBytes = utf8.encode(body);
    }
    final streamed = await AnalyzeUrl.client.send(req).timeout(const Duration(seconds: 30));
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

  Future<void> _putBytes(String path, Uint8List bytes, String contentType) async {
    final r = await _send('PUT', path, bodyBytes: bytes, headers: {'Content-Type': contentType});
    if (r.statusCode >= 400) throw Exception('上傳失敗：HTTP ${r.statusCode}');
  }

  Future<String?> _get(String path) async {
    final r = await _send('GET', path);
    if (r.statusCode == 404) return null;
    if (r.statusCode >= 400) throw Exception('下載失敗：HTTP ${r.statusCode}');
    return utf8.decode(r.bodyBytes, allowMalformed: true);
  }

  Future<Uint8List?> _getBytes(String path) async {
    final r = await _send('GET', path);
    if (r.statusCode == 404) return null;
    if (r.statusCode >= 400) throw Exception('下載失敗：HTTP ${r.statusCode}');
    return r.bodyBytes;
  }

  // ───────────────────────── 備份 / 還原 ─────────────────────────

  Future<void> backup() async {
    await _mkdirs();
    await _putBytes('${dir}backup.zip', await Backup.encodeZipBytes(), 'application/zip');
  }

  /// 回傳 (書源數, 書架數)；優先讀取新版 backup.zip，若無則相容讀取舊版 backup.json
  Future<(int, int)> restore() async {
    final bytes = await _getBytes('${dir}backup.zip') ?? await _getBytes('${dir}backup.json');
    if (bytes == null) throw Exception('伺服器上還沒有備份');
    return Backup.restoreBytes(bytes);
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
