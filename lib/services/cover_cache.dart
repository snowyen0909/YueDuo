// 書架封面本機快取：下載後存在 App 文件目錄的 cover_cache/，
// 下次打開書架直接從本機秒開，離線也能顯示封面。

import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../aidoku/aidoku_manager.dart';
import '../engine/analyze_url.dart';
import 'book_cache.dart' show md5Key;

class CoverCache {
  CoverCache._();
  static final instance = CoverCache._();

  final Map<String, File> _mem = {};
  final Map<String, Future<File?>> _inflight = {};
  Directory? _dir;

  Future<Directory?> _cacheDir() async {
    if (_dir != null) return _dir;
    try {
      final root = await getApplicationDocumentsDirectory();
      final d = Directory('${root.path}/cover_cache');
      if (!await d.exists()) await d.create(recursive: true);
      return _dir = d;
    } catch (_) {
      return null;
    }
  }

  /// 同步查詢已在記憶體記錄的快取檔（命中時零延遲）
  File? peek(String url) {
    final f = _mem[url];
    if (f != null && f.existsSync()) return f;
    return null;
  }

  /// 讀取本機快取封面；尚未快取時下載並存到磁碟。
  Future<File?> getOrFetch(
    String url, {
    Map<String, String> headers = const {},
    String? aidokuId,
  }) {
    final hit = peek(url);
    if (hit != null) return Future.value(hit);
    return _inflight.putIfAbsent(url, () async {
      try {
        final dir = await _cacheDir();
        if (dir == null) return null;
        final file = File('${dir.path}/${md5Key(url)}.img');
        if (await file.exists() && await file.length() > 100) {
          _mem[url] = file;
          return file;
        }
        final bytes = await _download(url, headers: headers, aidokuId: aidokuId);
        if (bytes == null || bytes.length <= 100) return null;
        final tmp = File('${file.path}.part');
        await tmp.writeAsBytes(bytes, flush: true);
        await tmp.rename(file.path);
        _mem[url] = file;
        return file;
      } catch (_) {
        return null;
      } finally {
        _inflight.remove(url);
      }
    });
  }

  Future<List<int>?> _download(
    String url, {
    required Map<String, String> headers,
    String? aidokuId,
  }) async {
    if (aidokuId != null) {
      var h = headers;
      try {
        final rt = await AidokuManager.instance.runtime(aidokuId);
        if (rt.has('get_image_request')) {
          final (_, hh) = await rt.imageRequest(url, null);
          h = {...hh, ...headers};
        }
      } catch (_) {}
      if (!h.keys.any((k) => k.toLowerCase() == 'referer')) {
        final s = AidokuManager.instance.byId(aidokuId);
        if (s != null && s.urls.isNotEmpty) h = {...h, 'Referer': '${s.urls.first}/'};
      }
      final resp = await AidokuManager.fetch(url, h).timeout(const Duration(seconds: 20));
      if (resp.statusCode >= 400 || resp.bodyBytes.isEmpty) return null;
      return resp.bodyBytes;
    }
    final resp = await AnalyzeUrl.client
        .get(Uri.parse(url), headers: {'User-Agent': AnalyzeUrl.defaultUA, ...headers})
        .timeout(const Duration(seconds: 20));
    if (resp.statusCode >= 400 || resp.bodyBytes.isEmpty) return null;
    return resp.bodyBytes;
  }

  Future<void> clear() async {
    _mem.clear();
    final dir = await _cacheDir();
    if (dir != null && await dir.exists()) {
      try {
        await dir.delete(recursive: true);
        _dir = null;
      } catch (_) {}
    }
  }
}
