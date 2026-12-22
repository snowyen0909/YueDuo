// Aidoku 書源的清單、安裝、載入，以及轉成 App 的 Book / BookChapter。

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../engine/analyze_url.dart';
import '../engine/cookie_store.dart';
import '../engine/js_engine.dart';
import '../services/debug_log.dart';
import '../engine/kv_store.dart';
import '../models/book.dart';
import 'home.dart';
import 'image_provider.dart' show aidokuProcessMark;
import 'models.dart';
import 'runtime.dart';
import 'wasm.dart';

const aidokuOriginPrefix = 'aidoku:';

/// 讀到的是文字章節（小說書源）。[text] 是已轉好的正文。
class AidokuTextChapter implements Exception {
  final String text;
  AidokuTextChapter(this.text);
  @override
  String toString() => '這是小說章節';
}

/// 把書源送來的 Markdown 轉成閱讀器的正文（一段一行，圖片獨立一行 <img>）
String markdownToText(String md) {
  var s = md.replaceAll('\r\n', '\n').replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n');
  // 圖片獨立一行
  s = s.replaceAllMapped(RegExp(r'!\[[^\]]*\]\(\s*<?([^)\s>]+)>?(?:\s+"[^"]*")?\s*\)'), (m) => '\n<img src="${m[1]}">\n');
  s = s.replaceAllMapped(RegExp(r'<img[^>]*\ssrc="([^"]+)"[^>]*>', caseSensitive: false), (m) => '\n<img src="${m[1]}">\n');
  final out = <String>[];
  for (var line in s.split('\n')) {
    line = line.trim();
    if (line.isEmpty) continue;
    if (line.startsWith('<img src="')) {
      out.add(line);
      continue;
    }
    if (RegExp(r'^([-*_]\s*){3,}$').hasMatch(line)) continue; // 分隔線
    // 跳脫字元（\*）先換成暫存符號，免得被當成粗體／斜體
    final esc = <String>[];
    line = line.replaceAllMapped(RegExp(r'\\([\\`*_{}\[\]()#+\-.!>])'), (m) {
      esc.add(m[1]!);
      return '\uE000${esc.length - 1}\uE001';
    });
    line = line
        .replaceFirst(RegExp(r'^#{1,6}\s+'), '')
        .replaceFirst(RegExp(r'^>\s?'), '')
        .replaceAllMapped(RegExp(r'\[([^\]]*)\]\([^)]*\)'), (m) => m[1]!)
        .replaceAllMapped(RegExp(r'(\*\*|__)(.+?)\1'), (m) => m[2]!)
        .replaceAllMapped(RegExp(r'(?<![\w*])\*(?!\s)(.+?)(?<!\s)\*(?![\w*])'), (m) => m[1]!)
        .replaceAll(RegExp(r'</?[a-zA-Z][^>]*>'), '')
        .replaceAllMapped(RegExp('\uE000(\\d+)\uE001'), (m) => esc[int.parse(m[1]!)])
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&amp;', '&')
        .trim();
    if (line.isNotEmpty) out.add(line);
  }
  return out.join('\n');
}

/// 書源清單裡的一個書源
class AidokuRepoSource {
  final String id, name;
  final int version;
  final String? iconUrl, downloadUrl, baseUrl, minAppVersion;
  final List<String> languages;
  final int contentRating; // 0 安全 1 含暗示 2 成人
  final String repoUrl;
  final bool legacy;

  AidokuRepoSource({
    required this.id,
    required this.name,
    required this.version,
    required this.languages,
    required this.repoUrl,
    this.iconUrl,
    this.downloadUrl,
    this.baseUrl,
    this.minAppVersion,
    this.contentRating = 0,
    this.legacy = false,
  });

  static bool _isLegacyMinApp(String? v) {
    if (v == null || v.isEmpty) return false;
    final m = RegExp(r'^(\d+)\.(\d+)').firstMatch(v.trim());
    if (m == null) return false;
    final major = int.tryParse(m.group(1)!) ?? 0;
    final minor = int.tryParse(m.group(2)!) ?? 0;
    return major == 0 && minor < 7;
  }

  static AidokuRepoSource fromJson(Map j, String repoUrl) {
    final base = Uri.parse(repoUrl);
    String? rel(String? v, String prefix) {
      if (v == null || v.isEmpty) return null;
      return base.resolve(v.contains('/') || prefix.isEmpty ? v : '$prefix$v').toString();
    }

    final langs = (j['languages'] as List?)?.map((e) => '$e').toList() ?? [if (j['lang'] != null) '${j['lang']}'];
    final hasNewDownload = j['downloadURL'] is String && (j['downloadURL'] as String).isNotEmpty;
    final hasLegacyFile = j['file'] is String && (j['file'] as String).isNotEmpty;
    final minVer = j['minAppVersion'] as String?;
    final isLegacy = (!hasNewDownload && hasLegacyFile) || (!hasNewDownload && _isLegacyMinApp(minVer));
    return AidokuRepoSource(
      id: '${j['id']}',
      name: '${j['name'] ?? j['id']}',
      version: (j['version'] as num?)?.toInt() ?? 0,
      languages: langs,
      repoUrl: repoUrl,
      iconUrl: rel(j['iconURL'] as String?, '') ?? rel(j['icon'] as String?, 'icons/'),
      downloadUrl: rel(j['downloadURL'] as String?, '') ?? rel(j['file'] as String?, 'sources/'),
      baseUrl: j['baseURL'] as String?,
      minAppVersion: minVer,
      contentRating: (j['contentRating'] as num?)?.toInt() ?? (j['nsfw'] as num?)?.toInt() ?? 0,
      legacy: isLegacy,
    );
  }
}

class AidokuRepo {
  final String url, name;
  final List<AidokuRepoSource> sources;
  AidokuRepo(this.url, this.name, this.sources);
}

/// 已安裝的書源
class InstalledAidoku {
  final String id, name;
  final int version;
  final List<String> languages;
  final List<String> urls;
  final int contentRating;
  bool enabled;

  /// 小說書源（章節是文字）。安裝時依書源名稱猜，讀到文字章節時也會自動標上
  bool novel;

  /// 書源資料夾。iOS 每次更新 App，App 的資料夾路徑都會變，所以不存絕對路徑、每次用目前的根目錄組出來
  String get dir => '${AidokuManager.rootPath ?? ''}/$id';

  InstalledAidoku({
    required this.id,
    required this.name,
    required this.version,
    required this.languages,
    required this.urls,
    required this.contentRating,
    this.enabled = true,
    bool? novel,
  }) : novel = novel ?? guessNovel(id, name);

  /// 依書源 ID／名稱猜是不是小說書源
  static bool guessNovel(String id, String name) {
    final s = '$id $name'.toLowerCase();
    return const ['novel', 'ranobe', 'wenku', 'suduguu', '小说', '小說'].any(s.contains);
  }

  bool get isWenku8 => id == 'zh.wenku8';
  bool matchesSearchKind(String kind) => kind == 'all' || kind == (novel ? 'text' : 'comic');

  String get origin => '$aidokuOriginPrefix$id';
  String get iconPath => '$dir/icon.png';

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'version': version,
        'languages': languages,
        'urls': urls,
        'contentRating': contentRating,
        'enabled': enabled,
        'novel': novel,
      };

  static InstalledAidoku fromJson(Map j) => InstalledAidoku(
        id: '${j['id']}',
        name: '${j['name']}',
        version: (j['version'] as num?)?.toInt() ?? 0,
        languages: (j['languages'] as List? ?? []).map((e) => '$e').toList(),
        urls: (j['urls'] as List? ?? []).map((e) => '$e').toList(),
        contentRating: (j['contentRating'] as num?)?.toInt() ?? 0,
        enabled: j['enabled'] != false,
        novel: j['novel'] as bool?,
      );
}

class AidokuManager extends ChangeNotifier {
  static final instance = AidokuManager._();
  AidokuManager._();

  /// 測試時可以指定資料夾
  static String? rootOverride;

  /// 目前的根目錄（App 啟動時由 [init] 設定）
  static String? rootPath;

  /// App 啟動時呼叫：先算好根目錄，圖示等同步讀取的地方才找得到檔案
  Future<void> init() async {
    await _root();
    load();
  }

  final installed = <InstalledAidoku>[];
  final _runtimes = <String, Future<AidokuRuntime>>{};
  bool _loaded = false;

  List<String> get repos {
    final raw = KvStore.instance.get('aidoku.repos');
    // 預設沒有清單：由使用者自己加入（網址、或在書源網站按「Add Repository」）
    if (raw == null) return [];
    try {
      return (jsonDecode(raw) as List).map((e) => '$e').toList();
    } catch (_) {
      return [];
    }
  }

  void setRepos(List<String> v) {
    KvStore.instance.put('aidoku.repos', jsonEncode(v));
    notifyListeners();
  }

  Future<String> _root() async {
    final o = rootOverride;
    final base = o ?? '${(await getApplicationSupportDirectory()).path}/aidoku';
    await Directory(base).create(recursive: true);
    rootPath = base;
    return base;
  }

  void load() {
    if (_loaded) return;
    _loaded = true;
    final raw = KvStore.instance.get('aidoku.installed');
    if (raw == null) return;
    try {
      installed
        ..clear()
        ..addAll((jsonDecode(raw) as List).whereType<Map>().map(InstalledAidoku.fromJson));
    } catch (_) {}
  }

  void _save() {
    KvStore.instance.put('aidoku.installed', jsonEncode(installed.map((e) => e.toJson()).toList()));
    notifyListeners();
  }

  InstalledAidoku? byId(String id) {
    load();
    for (final s in installed) {
      if (s.id == id) return s;
    }
    return null;
  }

  InstalledAidoku? byOrigin(String origin) =>
      origin.startsWith(aidokuOriginPrefix) ? byId(origin.substring(aidokuOriginPrefix.length)) : null;

  void setEnabled(InstalledAidoku s, bool v) {
    s.enabled = v;
    _save();
  }

  // ───────────────────────── 書源清單 ─────────────────────────

  Future<AidokuRepo> fetchRepo(String url) async {
    var u = url.trim();
    if (!u.endsWith('.json')) u = '${u.endsWith('/') ? u : '$u/'}index.min.json';
    final resp = await AnalyzeUrl.client.get(Uri.parse(u), headers: {'User-Agent': AnalyzeUrl.defaultUA});
    if (resp.statusCode != 200) throw Exception('讀取書源清單失敗（HTTP ${resp.statusCode}）');
    final data = jsonDecode(utf8.decode(resp.bodyBytes));
    if (data is Map && data['sources'] is List) {
      final list = (data['sources'] as List)
          .whereType<Map>()
          .map((e) => AidokuRepoSource.fromJson(e, u))
          .where((s) => !s.legacy)
          .toList();
      return AidokuRepo(u, '${data['name'] ?? u}', list);
    }
    if (data is List) {
      throw Exception('這是舊版（Aidoku 0.6 以前）的書源清單，已不支援導入');
    }
    throw Exception('看不懂這個書源清單');
  }

  // ───────────────────────── 備份 ─────────────────────────

  /// 不放進備份的設定（密碼、登入暫存）
  static bool _secret(String k) => k.endsWith('.password') || k.endsWith('.codeVerifier');

  String? _blobKey;
  Map<String, String>? _blobs;

  /// 備份：清單網址、已安裝的書源（連同書源檔，換手機也能直接用）和書源設定。
  /// [includeSecrets] 為 true 時一併包含帳號密碼與登入憑證（供完整備份用）。
  Future<Map<String, dynamic>> backupData({bool includeSecrets = false}) async {
    load();
    await _root();
    final key = installed.map((e) => '${e.id}@${e.version}').join(',');
    if (_blobKey != key || _blobs == null) {
      final blobs = <String, String>{};
      for (final s in installed) {
        final arc = Archive();
        for (final name in ['main.wasm', 'source.json', 'filters.json', 'settings.json', 'icon.png']) {
          final f = File('${s.dir}/$name');
          if (await f.exists()) {
            final b = await f.readAsBytes();
            arc.addFile(ArchiveFile('Payload/$name', b.length, b));
          }
        }
        final zip = ZipEncoder().encode(arc);
        blobs[s.id] = base64Encode(zip);
      }
      _blobs = blobs;
      _blobKey = key;
    }
    final settings = KvStore.instance.withPrefix('aidoku.')
      ..remove('aidoku.installed')
      ..remove('aidoku.repos');
    if (!includeSecrets) {
      settings.removeWhere((k, _) => _secret(k));
    }
    return {
      'repos': repos,
      'installed': [for (final s in installed) s.toJson()],
      'files': _blobs,
      'settings': settings,
    };
  }

  /// 還原：補上沒有的清單網址和書源（版本較新的才覆蓋），設定只補本機沒有的（[includeSecrets] 為 true 時一併還原登入憑證）
  Future<int> restoreBackup(Map j, {bool includeSecrets = false}) async {
    load();
    final have = repos;
    final more = ((j['repos'] as List?) ?? const []).map((e) => '$e').where((e) => !have.contains(e)).toList();
    if (more.isNotEmpty) setRepos([...have, ...more]);
    var n = 0;
    final meta = {for (final m in ((j['installed'] as List?) ?? const []).whereType<Map>()) '${m['id']}': m};
    for (final e in ((j['files'] as Map?) ?? const {}).entries) {
      final id = '${e.key}';
      final cur = byId(id);
      final ver = (meta[id]?['version'] as num?)?.toInt() ?? 0;
      if (cur != null && cur.version >= ver) continue;
      try {
        final s = await installBytes(base64Decode('${e.value}'));
        final m = meta[id];
        if (m != null) {
          s.enabled = m['enabled'] != false;
          if (m['novel'] is bool) s.novel = m['novel'] as bool;
        }
        n++;
      } catch (_) {}
    }
    _save();
    for (final e in ((j['settings'] as Map?) ?? const {}).entries) {
      final k = '${e.key}';
      if (!k.startsWith('aidoku.') || (!includeSecrets && _secret(k)) || KvStore.instance.get(k) != null) continue;
      KvStore.instance.put(k, '${e.value}');
    }
    notifyListeners();
    return n;
  }

  // ───────────────────────── 安裝 ─────────────────────────

  Future<InstalledAidoku> installFromUrl(String url) async {
    final resp = await AnalyzeUrl.client.get(Uri.parse(url), headers: {'User-Agent': AnalyzeUrl.defaultUA});
    if (resp.statusCode != 200) throw Exception('下載失敗（HTTP ${resp.statusCode}）');
    return installBytes(resp.bodyBytes);
  }

  /// 安裝 .aix（zip，內含 Payload/main.wasm、source.json…）
  Future<InstalledAidoku> installBytes(Uint8List aix) async {
    final zip = ZipDecoder().decodeBytes(aix);
    ArchiveFile? f(String name) =>
        zip.files.where((e) => e.isFile && (e.name == 'Payload/$name' || e.name.endsWith('/Payload/$name'))).firstOrNull;
    final wasmFile = f('main.wasm'), infoFile = f('source.json');
    if (wasmFile == null || infoFile == null) throw Exception('不是 Aidoku 書源檔（缺少 main.wasm 或 source.json）');
    final wasm = Uint8List.fromList(wasmFile.content);
    final info = jsonDecode(utf8.decode(infoFile.content)) as Map;
    final module = WasmModule(wasm);
    if (module.imports.any((i) => i.module == 'aidoku') || !module.exports.containsKey('get_search_manga_list')) {
      throw Exception('這是舊版（Aidoku 0.6 以前）格式的書源，目前只支援新版書源');
    }
    final meta = (info['info'] as Map?) ?? info;
    final id = '${meta['id'] ?? ''}';
    if (id.isEmpty || id.contains('/') || id.contains('..')) throw Exception('書源 ID 不正確');
    final urls = <String>[
      if (meta['url'] != null) '${meta['url']}',
      ...((meta['urls'] as List?) ?? const []).map((e) => '$e'),
    ];
    final dir = '${await _root()}/$id';
    final d = Directory(dir);
    if (await d.exists()) await d.delete(recursive: true);
    await d.create(recursive: true);
    for (final name in ['main.wasm', 'source.json', 'filters.json', 'settings.json', 'icon.png']) {
      final file = f(name);
      if (file != null) await File('$dir/$name').writeAsBytes(file.content);
    }
    final s = InstalledAidoku(
      id: id,
      name: '${meta['name'] ?? id}',
      version: (meta['version'] as num?)?.toInt() ?? 0,
      languages: ((meta['languages'] as List?) ?? [if (meta['lang'] != null) meta['lang']]).map((e) => '$e').toList(),
      urls: urls,
      contentRating: (meta['contentRating'] as num?)?.toInt() ?? 0,
    );
    load();
    installed.removeWhere((e) => e.id == id);
    installed.add(s);
    _runtimes.remove(id);
    _save();
    return s;
  }

  Future<void> uninstall(InstalledAidoku s) async {
    installed.removeWhere((e) => e.id == s.id);
    final rt = _runtimes.remove(s.id);
    rt?.then((r) => r.dispose()).ignore();
    try {
      await _root();
      await Directory(s.dir).delete(recursive: true);
    } catch (_) {}
    _save();
  }

  // ───────────────────────── 執行 ─────────────────────────

  Future<AidokuRuntime> runtime(String id) {
    load();
    return _runtimes.putIfAbsent(id, () async {
      try {
        return await _open(id);
      } catch (e) {
        _runtimes.remove(id);
        rethrow;
      }
    });
  }

  /// 丟掉快取的執行環境重新載入（測試與設定變更用）
  Future<AidokuRuntime> runtimeReload(String id) {
    _runtimes.remove(id);
    return runtime(id);
  }

  Future<AidokuRuntime> _open(String id) async {
    final s = byId(id);
    if (s == null) throw Exception('沒有安裝 Aidoku 書源 $id');
    await _root();
    final wasmFile = File('${s.dir}/main.wasm');
    if (!await wasmFile.exists()) throw Exception('「${s.name}」的檔案不見了，請到 Aidoku 漫畫源頁面移除後重新安裝');
    final wasm = await wasmFile.readAsBytes();
    final settings = AidokuSettings(id);
    final info = jsonDecode(await File('${s.dir}/source.json').readAsString()) as Map;
    final config = (info['config'] as Map?) ?? const {};
    // 多語言書源：預設用手機的語言（沒有就全部）
    if (s.languages.length > 1) {
      final pref = PlatformDispatcher.instance.locales.map((l) => l.languageCode).toSet();
      final match = s.languages.where((l) => pref.contains(l.split('-').first)).toList();
      if ('${config['languageSelectType']}' == 'single') {
        settings.defaults['language'] = match.isNotEmpty ? match.first : s.languages.first;
      } else {
        settings.defaults['languages'] = match.isNotEmpty ? match : [s.languages.first];
      }
    }
    if (config['allowsBaseUrlSelect'] == true && s.urls.length > 1) {
      settings.defaults['url'] = s.urls.first;
    }
    final settingsFile = File('${s.dir}/settings.json');
    if (await settingsFile.exists()) {
      try {
        settings.registerDefaults(jsonDecode(await settingsFile.readAsString()) as List);
      } catch (_) {}
    }
    final rt = AidokuRuntime(id, wasm, settings, log: (m) {
      JsEngine.instance.log(m);
      DebugLog.add('Aidoku', m);
    });
    await rt.init();
    return rt;
  }

  /// 書源的設定項目（settings.json＋自動加的語言／網址）
  Future<List<Map>> settingsOf(String id) async {
    final s = byId(id);
    if (s == null) return [];
    await _root();
    final out = <Map>[];
    final info = jsonDecode(await File('${s.dir}/source.json').readAsString()) as Map;
    final config = (info['config'] as Map?) ?? const {};
    if (s.languages.length > 1) {
      final single = '${config['languageSelectType']}' == 'single';
      out.add({
        'type': single ? 'select' : 'multi-select',
        'key': single ? 'language' : 'languages',
        'title': '語言',
        'values': s.languages,
      });
    }
    if (config['allowsBaseUrlSelect'] == true && s.urls.length > 1) {
      out.add({'type': 'select', 'key': 'url', 'title': '網站網址', 'values': s.urls});
    }
    final f = File('${s.dir}/settings.json');
    if (await f.exists()) {
      try {
        void flatten(List items) {
          for (final it in items.whereType<Map>()) {
            if (it['type'] == 'group' || it['type'] == 'page') {
              if ((it['title'] ?? '').toString().isNotEmpty) out.add({'type': 'header', 'title': it['title']});
              flatten((it['items'] as List?) ?? const []);
              if ((it['footer'] ?? '').toString().isNotEmpty) out.add({'type': 'footer', 'title': it['footer']});
            } else {
              out.add(it);
            }
          }
        }

        flatten(jsonDecode(await f.readAsString()) as List);
      } catch (_) {}
    }
    return out;
  }

  // ───────────────────────── 轉成 App 的書 ─────────────────────────

  static String bookUrlOf(String id, String key) => 'aidoku://$id/${Uri.encodeComponent(key)}';

  static String mangaKeyOf(Book b) {
    final p = b.bookUrl.indexOf('/', 'aidoku://'.length);
    return Uri.decodeComponent(b.bookUrl.substring(p + 1));
  }

  Book toBook(InstalledAidoku s, AManga m, {Book? into}) {
    final b = into ??
        Book(
          name: m.title,
          bookUrl: bookUrlOf(s.id, m.key),
          origin: s.origin,
          originName: s.name,
          type: s.novel ? 0 : 2,
        );
    if (m.title.isNotEmpty && !b.isCustom('name')) b.name = m.title;
    final authors = <String>{...?m.authors, ...?m.artists}.where((e) => e.trim().isNotEmpty).toList();
    if (authors.isNotEmpty && !b.isCustom('author')) b.author = authors.join('、');
    if ((m.cover ?? '').isNotEmpty && !b.isCustom('coverUrl')) b.coverUrl = m.cover!;
    if ((m.description ?? '').isNotEmpty && !b.isCustom('intro')) b.intro = m.description!.trim();
    final status = switch (m.status) { 1 => '連載中', 2 => '已完結', 3 => '已停止', 4 => '休刊中', _ => '' };
    final tags = [if (status.isNotEmpty) status, ...?m.tags];
    if (tags.isNotEmpty && !b.isCustom('kind')) b.kind = tags.join(',');
    b.tocUrl = jsonEncode(m.toJson());
    return b;
  }

  AManga mangaOf(Book b) {
    try {
      final j = jsonDecode(b.tocUrl);
      if (j is Map) return AManga.fromJson(j);
    } catch (_) {}
    return AManga(key: mangaKeyOf(b), title: b.name, cover: b.coverUrl.isEmpty ? null : b.coverUrl);
  }

  static String chapterUrlOf(AChapter c) => 'aidoku-ch:${jsonEncode(c.toJson())}';

  static AChapter chapterOf(BookChapter c) {
    if (c.url.startsWith('aidoku-ch:')) {
      try {
        return AChapter.fromJson(jsonDecode(c.url.substring('aidoku-ch:'.length)) as Map);
      } catch (_) {}
    }
    return AChapter(key: c.url, title: c.title);
  }

  Future<(List<Book>, bool)> search(InstalledAidoku s, String query, int page) async {
    final rt = await runtime(s.id);
    final r = await rt.search(query, page);
    return ([for (final m in r.entries) toBook(s, m)], r.hasNextPage);
  }

  /// 更新詳情並取得章節（Aidoku 的章節是新的在前，這裡反轉成從第一章開始）
  Future<List<BookChapter>> toc(Book b) async {
    final s = byOrigin(b.origin);
    if (s == null) throw Exception('沒有安裝這個 Aidoku 書源：${b.originName}');
    final rt = await runtime(s.id);
    final m = await rt.mangaUpdate(mangaOf(b));
    toBook(s, m..chapters = m.chapters, into: b);
    final chapters = (m.chapters ?? const <AChapter>[]).reversed.toList();
    final toc = [
      for (var i = 0; i < chapters.length; i++) BookChapter(chapters[i].displayTitle, chapterUrlOf(chapters[i]), i),
    ];
    if (toc.isNotEmpty) {
      b.totalChapters = toc.length;
      b.lastChapter = toc.last.title;
    }
    final copy = AManga.fromJson(m.toJson());
    b.tocUrl = jsonEncode(copy.toJson());
    return toc;
  }

  /// 章節圖片：每行「網址」或「網址\t{標頭 JSON}」。
  /// 讀到文字章節（小說書源）時把書改成小說、存好正文，丟出 [AidokuTextChapter]。
  Future<String> pages(Book b, BookChapter c) async {
    final s = byOrigin(b.origin);
    if (s == null) throw Exception('沒有安裝這個 Aidoku 書源：${b.originName}');
    final rt = await runtime(s.id);
    final pages = await rt.pageList(mangaOf(b), chapterOf(c));
    if (pages.any((p) => p.kind == 1)) {
      final text = await _toText(rt, s, pages);
      markNovel(s, b);
      throw AidokuTextChapter(text);
    }
    final lines = <String>[];
    final process = rt.has('process_page_image');
    for (final p in pages) {
      if (p.kind == 2 || p.kind == 3) {
        final f = await _pageFile(s, p);
        if (f != null) lines.add(f);
        continue;
      }
      if (p.kind != 0 || p.url == null) continue;
      final (url, headers) = await rt.imageRequest(p.url!, p.context);
      if (process) {
        // 圖片被打亂切片的書源：第三欄標記要交給書源重組
        lines.add('$url\t${jsonEncode(headers)}\t$aidokuProcessMark${jsonEncode(p.context)}');
      } else {
        lines.add(headers.isEmpty ? url : '$url\t${jsonEncode(headers)}');
      }
    }
    if (lines.isEmpty && pages.isNotEmpty) throw Exception('這一話沒有可顯示的圖片');
    return lines.join('\n');
  }

  /// 章節正文（給小說閱讀器）：文字照排，圖片變成 <img> 行
  Future<String> text(Book b, BookChapter c) async {
    final s = byOrigin(b.origin);
    if (s == null) throw Exception('沒有安裝這個 Aidoku 書源：${b.originName}');
    final rt = await runtime(s.id);
    final pages = await rt.pageList(mangaOf(b), chapterOf(c));
    if (pages.any((p) => p.kind == 1)) markNovel(s, b);
    return _toText(rt, s, pages);
  }

  Future<String> _toText(AidokuRuntime rt, InstalledAidoku s, List<APage> pages) async {
    final out = <String>[];
    for (final p in pages) {
      if (p.kind == 1 && p.text != null) {
        out.add(markdownToText(p.text!));
      } else if (p.kind == 0 && p.url != null) {
        final (url, headers) = await rt.imageRequest(p.url!, p.context);
        if (headers.isNotEmpty) imageHeaders[url] = headers;
        out.add('<img src="$url">');
      } else if (p.kind == 2 || p.kind == 3) {
        final f = await _pageFile(s, p);
        if (f != null) out.add('<img src="$f">');
      }
    }
    if (out.isEmpty && pages.isNotEmpty) throw Exception('這一章沒有可顯示的內容');
    return out.join('\n');
  }

  /// 書源直接給的圖片（kind 2）或壓縮檔裡的圖片（kind 3）：存成檔案，回傳 file:// 網址
  final _zipCache = <String, Archive>{};

  Future<String?> _pageFile(InstalledAidoku s, APage p) async {
    Uint8List? bytes = p.bytes;
    var key = '';
    if (p.kind == 3 && p.url != null && p.zipPath != null) {
      key = '${p.url}#${p.zipPath}';
      var zip = _zipCache[p.url!];
      if (zip == null) {
        final resp = await fetch(p.url!, const {});
        if (resp.statusCode >= 400) throw Exception('壓縮檔下載失敗（HTTP ${resp.statusCode}）');
        zip = ZipDecoder().decodeBytes(resp.bodyBytes);
        _zipCache
          ..clear()
          ..[p.url!] = zip;
      }
      final entry = zip.findFile(p.zipPath!);
      bytes = entry == null ? null : Uint8List.fromList(entry.content as List<int>);
    } else if (bytes != null) {
      key = '${s.id}:${bytes.length}:${bytes.take(64).join(',')}:${bytes.skip(bytes.length ~/ 2).take(64).join(',')}';
    }
    if (bytes == null) return null;
    final dir = Directory('${await _root()}/page_cache/${s.id}');
    await dir.create(recursive: true);
    final ext = p.zipPath?.split('.').last.toLowerCase() ?? 'jpg';
    final f = File('${dir.path}/${key.hashCode.toUnsigned(32).toRadixString(16)}.$ext');
    if (!await f.exists()) await f.writeAsBytes(bytes);
    return Uri.file(f.path).toString();
  }

  /// 把書源和書標成小說（之後從這個書源打開的書都用小說閱讀器）
  void markNovel(InstalledAidoku s, Book b) {
    if (!s.novel) {
      s.novel = true;
      _save();
    }
    b.type = 0;
  }

  /// 圖片要帶的標頭（小說裡的插圖用）
  static final imageHeaders = <String, Map<String, String>>{};

  /// 書源圖片的預設標頭：書源指定的，不然帶 Referer
  Map<String, String> headersFor(Book b, String url) {
    final h = imageHeaders[url];
    if (h != null) return h;
    final s = byOrigin(b.origin);
    return s != null && s.urls.isNotEmpty ? {'Referer': s.urls.first} : const {};
  }

  // ───────────────────────── 發現：首頁、清單 ─────────────────────────

  /// 書源有首頁版面（get_home）
  Future<bool> hasHome(InstalledAidoku s) async => (await runtime(s.id)).has('get_home');

  Future<AHomeLayout> home(InstalledAidoku s, {void Function(AHomeLayout)? onPartial}) async =>
      (await runtime(s.id)).home(onPartial: onPartial);

  /// 書源的清單（source.json 裡寫的＋書源動態提供的）
  Future<List<AListing>> listingsOf(InstalledAidoku s) async {
    final out = <AListing>[];
    try {
      final f = File('${s.dir}/source.json');
      if (await f.exists()) {
        final j = jsonDecode(await f.readAsString());
        for (final l in ((j is Map ? j['listings'] : null) as List? ?? const []).whereType<Map>()) {
          out.add(AListing('${l['id']}', '${l['name'] ?? l['id']}', (l['kind'] as num?)?.toInt() ?? 0));
        }
      }
    } catch (_) {}
    final rt = await runtime(s.id);
    if (rt.has('get_listings')) {
      try {
        final ids = out.map((e) => e.id).toSet();
        out.addAll((await rt.listings()).where((l) => ids.add(l.id)));
      } catch (_) {}
    }
    return out;
  }

  Future<(List<Book>, bool)> mangaList(InstalledAidoku s, AListing l, int page) async {
    final r = await (await runtime(s.id)).mangaList(l, page);
    return ([for (final m in r.entries) toBook(s, m)], r.hasNextPage);
  }

  Future<(List<Book>, bool)> searchFiltered(InstalledAidoku s, String query, int page, List<FilterValue> filters) async {
    final r = await (await runtime(s.id)).search(query, page, filters);
    return ([for (final m in r.entries) toBook(s, m)], r.hasNextPage);
  }

  /// 網址 → 書（書源支援深層連結時）
  Future<Book?> bookFromUrl(InstalledAidoku s, String url) async {
    final rt = await runtime(s.id);
    if (!rt.has('handle_deep_link')) return null;
    final r = await rt.deepLink(url);
    if (r?.mangaKey == null) return null;
    return toBook(s, AManga(key: r!.mangaKey!));
  }

  // ───────────────────────── 登入 ─────────────────────────

  Future<bool> basicLogin(InstalledAidoku s, String key, String username, String password, {String? notification}) async {
    final rt = await runtime(s.id);
    if (username.trim().isEmpty || password.isEmpty) throw AidokuError('請輸入帳號和密碼');
    if (s.id == 'zh.wenku8' && !rt.has('handle_basic_login')) {
      throw AidokuError('目前安裝的輕小說文庫不支援帳號登入，請更新書源。');
    }
    final ok = rt.has('handle_basic_login') ? await rt.basicLogin(key, username, password) : true;
    if (ok) {
      rt.settings.set('$key.username', username);
      // 輕小說文庫只在送出表單時需要密碼，不寫入一般偏好設定與備份。
      rt.settings.set('$key.password', s.id == 'zh.wenku8' ? null : password);
      await _commitBasicLogin(rt, key, notification);
    }
    return ok;
  }

  // Aidoku 在登入成功後另寫入設定主鍵，通知書源時就能讀到完整狀態。
  Future<void> _commitBasicLogin(AidokuRuntime rt, String key, String? notification) async {
    rt.settings.set(key, 'logged_in');
    if (notification != null && notification.isNotEmpty) {
      try {
        await rt.notify(notification);
      } catch (_) {
        DebugLog.add('Aidoku', '登入已完成，但書源沒有接收設定更新。');
      }
    }
    notifyListeners();
  }

  /// 輕小說文庫 v1 的查詢可匿名使用，今日熱榜則需要登入。
  /// 回到 App 只表示關閉網頁，須由擴充套件讀到書單才記錄登入。
  Future<bool> confirmWenkuLogin(InstalledAidoku source) async {
    if (!source.isWenku8) throw ArgumentError.value(source.id, 'source');
    final rt = await runtime(source.id);
    final revision = _accountRevision;
    final listings = await listingsOf(source);
    final daily = listings.where((l) => l.id == 'dayvisit').firstOrNull;
    if (daily == null) throw AidokuError('找不到「今日熱榜」，請更新輕小說文庫書源。');
    final MangaPageResult response;
    try {
      response = await rt.mangaList(daily, 1);
    } on AidokuError catch (e) {
      if (!e.message.contains('列表页需要登录')) rethrow;
      if (revision == _accountRevision && byId(source.id) == source) {
        await logout(source, const {'key': 'login', 'notification': 'login'});
      }
      return false;
    }
    if (response.entries.isEmpty) throw AidokuError('書單沒有內容，暫時無法確認登入狀態。');
    if (revision != _accountRevision || byId(source.id) != source) {
      throw AidokuError('書源或帳號已變更，請重新檢查。');
    }
    // 網頁可能使用另一個帳號，不沿用先前填過的名稱。
    rt.settings.set('login.username', null);
    rt.settings.set('login.password', null);
    await _commitBasicLogin(rt, 'login', 'login');
    return true;
  }

  int _accountRevision = 0;

  Future<bool> webLogin(InstalledAidoku s, String key, Map<String, String> cookies,
      {Map<String, String> localStorage = const {}, String? notification}) async {
    final rt = await runtime(s.id);
    final ok = rt.has('handle_web_login') ? await rt.webLogin(key, cookies) : cookies.isNotEmpty || localStorage.isNotEmpty;
    if (ok) {
      rt.settings.set('$key.keys', cookies.keys.toList());
      rt.settings.set('$key.values', cookies.values.toList());
      for (final e in localStorage.entries) {
        rt.settings.set('$key.ls.${e.key}', e.value);
      }
      rt.settings.set(key, true);
      if (notification != null && notification.isNotEmpty) await rt.notify(notification);
    }
    return ok;
  }

  /// OAuth 登入（同原版 Aidoku）：開登入網頁，等網頁導回 callbackScheme；
  /// 有 PKCE 和 tokenUrl 時用授權碼換 token，存的是 token 回應，否則存導回的網址。
  Future<bool> oauthLogin(InstalledAidoku s, Map item, Future<String?> Function(String url, String scheme) open) async {
    final rt = await runtime(s.id);
    final key = '${item['key'] ?? ''}';
    var url = item['url'] is String ? item['url'] as String : '';
    if (url.isEmpty && item['urlKey'] is String) url = '${rt.settings.get(item['urlKey'] as String) ?? ''}';
    if (url.isEmpty) throw Exception('書源沒有提供登入網址');
    var uri = Uri.parse(url);
    final pkce = item['pkce'] == true;
    String? verifier;
    final clientId = uri.queryParameters['client_id'], redirect = uri.queryParameters['redirect_uri'];
    if (pkce) {
      final rnd = Random.secure();
      verifier = base64Url.encode([for (var i = 0; i < 32; i++) rnd.nextInt(256)]).replaceAll('=', '');
      rt.settings.set('$key.codeVerifier', verifier);
      final challenge = base64Url.encode(sha256.convert(ascii.encode(verifier)).bytes).replaceAll('=', '');
      uri = uri.replace(queryParameters: {
        ...uri.queryParameters,
        'code_challenge': challenge,
        'code_challenge_method': 'S256',
        'response_type': 'code',
      });
    }
    final callback = await open(uri.toString(), '${item['callbackScheme'] ?? 'aidoku'}');
    if (callback == null || callback.isEmpty) return false;
    final tokenUrl = item['tokenUrl'];
    if (pkce && tokenUrl is String && tokenUrl.isNotEmpty) {
      final code = Uri.tryParse(callback)?.queryParameters['code'];
      if (code == null) throw Exception('登入網頁沒有回傳授權碼');
      final resp = await AidokuRuntime.client.post(Uri.parse(tokenUrl), headers: {
        'Content-Type': 'application/x-www-form-urlencoded',
      }, body: {
        'grant_type': 'authorization_code',
        'code': code,
        'code_verifier': verifier!,
        if (redirect != null) 'redirect_uri': redirect,
        if (clientId != null) 'client_id': clientId,
      });
      if (resp.statusCode >= 400) throw Exception('取得登入憑證失敗（HTTP ${resp.statusCode}）');
      rt.settings.set(key, utf8.decode(resp.bodyBytes, allowMalformed: true));
    } else {
      rt.settings.set(key, callback);
    }
    final n = '${item['notification'] ?? ''}';
    if (n.isNotEmpty) await rt.notify(n);
    return true;
  }

  /// 目前登入的名稱（帳號登入）／「已登入」（網頁登入）；沒登入回傳 null
  Future<String?> loginState(InstalledAidoku s, Map item) async {
    final rt = await runtime(s.id);
    final key = '${item['key'] ?? ''}';
    if ((item['method'] ?? 'basic') == 'basic') {
      final u = rt.settings.get('$key.username');
      if (rt.settings.get(key) == 'logged_in') {
        return u == null || '$u'.isEmpty ? '官網帳號' : '$u';
      }
      // 舊版的備份可能只有帳號名稱，不能據此判定輕小說文庫仍已登入。
      if (s.isWenku8) return null;
      return u == null || '$u'.isEmpty ? null : '$u';
    }
    final keys = rt.settings.get('$key.keys');
    if (keys is List && keys.isNotEmpty) return '已登入';
    final v = rt.settings.get(key);
    if (v == true || (v is String && v.isNotEmpty)) return '已登入';
    for (final k in (item['localStorageKeys'] as List? ?? const [])) {
      if (rt.settings.get('$key.ls.$k') != null) return '已登入';
    }
    return null;
  }

  Future<void> logout(InstalledAidoku s, Map item) async {
    if (s.isWenku8) _accountRevision++;
    final rt = await runtime(s.id);
    final key = '${item['key'] ?? ''}';
    for (final k in ['$key.username', '$key.password', '$key.keys', '$key.values', '$key.codeVerifier', key]) {
      rt.settings.set(k, null);
    }
    for (final k in (item['localStorageKeys'] as List? ?? const [])) {
      rt.settings.set('$key.ls.$k', null);
    }
    final n = '${item['notification'] ?? ''}';
    if (n.isNotEmpty) {
      try {
        await rt.notify(n);
      } catch (_) {
        DebugLog.add('Aidoku', '已登出，但書源沒有接收設定更新。');
      }
    }
    notifyListeners();
  }

  /// 下載圖片（給封面等需要書源標頭的地方用）
  static Future<http.Response> fetch(String url, Map<String, String> headers) =>
      AidokuRuntime.client.get(Uri.parse(url), headers: {
        'User-Agent': VerifiedHosts.uaFor(url) ?? AidokuRuntime.defaultUA,
        ...headers,
        if (_cookieFor(url, headers) != null) 'Cookie': _cookieFor(url, headers)!,
      });

  /// 下載並回報進度（漫畫圖片的進度圈用）
  static Future<http.Response> fetchProgress(String url, Map<String, String> headers, void Function(int got, int? total) onProgress) async {
    final rq = http.Request('GET', Uri.parse(url))
      ..headers.addAll({
        'User-Agent': VerifiedHosts.uaFor(url) ?? AidokuRuntime.defaultUA,
        ...headers,
        if (_cookieFor(url, headers) != null) 'Cookie': _cookieFor(url, headers)!,
      });
    final resp = await AidokuRuntime.client.send(rq);
    final total = resp.contentLength;
    final buf = BytesBuilder(copy: false);
    await for (final chunk in resp.stream) {
      buf.add(chunk);
      onProgress(buf.length, total);
    }
    return http.Response.bytes(buf.takeBytes(), resp.statusCode, headers: resp.headers, request: rq);
  }

  static String? _cookieFor(String url, Map<String, String> headers) {
    if (headers.keys.any((k) => k.toLowerCase() == 'cookie')) return headers.entries.firstWhere((e) => e.key.toLowerCase() == 'cookie').value;
    final c = CookieStore.instance.getCookie(url);
    return c.isEmpty ? null : c;
  }
}
