// Aidoku 書源的清單、安裝、載入，以及轉成 App 的 Book / BookChapter。

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../engine/analyze_url.dart';
import '../engine/cookie_store.dart';
import '../engine/js_engine.dart';
import '../engine/kv_store.dart';
import '../models/book.dart';
import 'home.dart';
import 'image_provider.dart' show aidokuProcessMark;
import 'models.dart';
import 'runtime.dart';
import 'wasm.dart';

const defaultAidokuRepo = 'https://aidoku-community.github.io/sources/index.min.json';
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
  });

  static AidokuRepoSource fromJson(Map j, String repoUrl) {
    final base = Uri.parse(repoUrl);
    String? rel(String? v, String prefix) {
      if (v == null || v.isEmpty) return null;
      return base.resolve(v.contains('/') || prefix.isEmpty ? v : '$prefix$v').toString();
    }

    final langs = (j['languages'] as List?)?.map((e) => '$e').toList() ?? [if (j['lang'] != null) '${j['lang']}'];
    return AidokuRepoSource(
      id: '${j['id']}',
      name: '${j['name'] ?? j['id']}',
      version: (j['version'] as num?)?.toInt() ?? 0,
      languages: langs,
      repoUrl: repoUrl,
      iconUrl: rel(j['iconURL'] as String?, '') ?? rel(j['icon'] as String?, 'icons/'),
      downloadUrl: rel(j['downloadURL'] as String?, '') ?? rel(j['file'] as String?, 'sources/'),
      baseUrl: j['baseURL'] as String?,
      minAppVersion: j['minAppVersion'] as String?,
      contentRating: (j['contentRating'] as num?)?.toInt() ?? (j['nsfw'] as num?)?.toInt() ?? 0,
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
    if (raw == null) return [defaultAidokuRepo];
    try {
      return (jsonDecode(raw) as List).map((e) => '$e').toList();
    } catch (_) {
      return [defaultAidokuRepo];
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
      return AidokuRepo(u, '${data['name'] ?? u}',
          (data['sources'] as List).whereType<Map>().map((e) => AidokuRepoSource.fromJson(e, u)).toList());
    }
    if (data is List) {
      return AidokuRepo(u, '舊版書源清單', data.whereType<Map>().map((e) => AidokuRepoSource.fromJson(e, u)).toList());
    }
    throw Exception('看不懂這個書源清單');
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
    final rt = AidokuRuntime(id, wasm, settings, log: (m) => JsEngine.instance.log(m));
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
    if (m.title.isNotEmpty) b.name = m.title;
    final authors = <String>{...?m.authors, ...?m.artists}.where((e) => e.trim().isNotEmpty).toList();
    if (authors.isNotEmpty) b.author = authors.join('、');
    if ((m.cover ?? '').isNotEmpty) b.coverUrl = m.cover!;
    if ((m.description ?? '').isNotEmpty) b.intro = m.description!.trim();
    final status = switch (m.status) { 1 => '連載中', 2 => '已完結', 3 => '已停止', 4 => '休刊中', _ => '' };
    final tags = [if (status.isNotEmpty) status, ...?m.tags];
    if (tags.isNotEmpty) b.kind = tags.join(',');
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
      if (p.kind != 0 || p.url == null) continue;
      final (url, headers) = await rt.imageRequest(p.url!, p.context);
      if (process) {
        // 圖片被打亂切片的書源：第三欄標記要交給書源重組
        lines.add('$url\t${jsonEncode(headers)}\t$aidokuProcessMark${jsonEncode(p.context)}');
      } else {
        lines.add(headers.isEmpty ? url : '$url\t${jsonEncode(headers)}');
      }
    }
    if (lines.isEmpty && pages.isNotEmpty) throw Exception('這個書源的圖片需要特殊處理（重組打亂的圖片），目前還不支援');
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
      }
    }
    if (out.isEmpty && pages.isNotEmpty) throw Exception('這個書源的內容格式目前還不支援');
    return out.join('\n');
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
    final ok = rt.has('handle_basic_login') ? await rt.basicLogin(key, username, password) : true;
    if (ok) {
      rt.settings.set('$key.username', username);
      rt.settings.set('$key.password', password);
      if (notification != null && notification.isNotEmpty) await rt.notify(notification);
    }
    return ok;
  }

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

  /// 目前登入的名稱（帳號登入）／「已登入」（網頁登入）；沒登入回傳 null
  Future<String?> loginState(InstalledAidoku s, Map item) async {
    final rt = await runtime(s.id);
    final key = '${item['key'] ?? ''}';
    if ('${item['method']}' == 'basic') {
      final u = rt.settings.get('$key.username');
      return u == null || '$u'.isEmpty ? null : '$u';
    }
    final keys = rt.settings.get('$key.keys');
    if (keys is List && keys.isNotEmpty) return '已登入';
    if (rt.settings.get(key) == true) return '已登入';
    for (final k in (item['localStorageKeys'] as List? ?? const [])) {
      if (rt.settings.get('$key.ls.$k') != null) return '已登入';
    }
    return null;
  }

  Future<void> logout(InstalledAidoku s, Map item) async {
    final rt = await runtime(s.id);
    final key = '${item['key'] ?? ''}';
    for (final k in ['$key.username', '$key.password', '$key.keys', '$key.values', key]) {
      rt.settings.set(k, null);
    }
    for (final k in (item['localStorageKeys'] as List? ?? const [])) {
      rt.settings.set('$key.ls.$k', null);
    }
    final n = '${item['notification'] ?? ''}';
    if (n.isNotEmpty) await rt.notify(n);
  }

  /// 下載圖片（給封面等需要書源標頭的地方用）
  static Future<http.Response> fetch(String url, Map<String, String> headers) =>
      AidokuRuntime.client.get(Uri.parse(url), headers: {
        'User-Agent': VerifiedHosts.uaFor(url) ?? AidokuRuntime.defaultUA,
        ...headers,
        if (_cookieFor(url, headers) != null) 'Cookie': _cookieFor(url, headers)!,
      });

  static String? _cookieFor(String url, Map<String, String> headers) {
    if (headers.keys.any((k) => k.toLowerCase() == 'cookie')) return headers.entries.firstWhere((e) => e.key.toLowerCase() == 'cookie').value;
    final c = CookieStore.instance.getCookie(url);
    return c.isEmpty ? null : c;
  }
}
