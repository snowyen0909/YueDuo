import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show compute, Uint8List;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../aidoku/aidoku_manager.dart';
import '../engine/cookie_store.dart';
import '../engine/kv_store.dart';
import '../models/book.dart';
import '../models/book_source.dart';
import '../models/rss_source.dart';
import '../store.dart';
import 'bookmarks.dart';
import 'book_cache.dart';
import 'chapter_patches.dart';
import 'reading_stats.dart';
import 'replace_rules.dart';
import 'txt_toc_rules.dart';
import 'web_reader.dart';

/// 完整備份檔（書源、書架、登入資訊與書源變數、Cookie、完整設定含 WebDAV 與翻譯金鑰、
/// 書籤、淨化規則、TXT 目錄規則、瀏覽器、訂閱源、閱讀統計、Aidoku 書源與登入設定）。
/// WebDAV、iCloud 雲碟／檔案 App 共用同一種格式。
class Backup {
  static Future<Map<String, dynamic>> data() async {
    final s = AppStore.instance;
    await CookieStore.instance.load();
    await KvStore.instance.load();
    await ReadingStats.instance.load();
    await TxtTocRules.instance.load();
    Map<String, dynamic>? aidoku;
    try {
      aidoku = await AidokuManager.instance.backupData(includeSecrets: true);
    } catch (_) {}
    return {
      'app': 'legado_flutter',
      'version': 3,
      'time': DateTime.now().millisecondsSinceEpoch,
      'sources': s.sources.map((e) => e.toJson()).toList(),
      'shelf': s.shelf.map((e) => e.toJson()).toList(),
      'settings': s.exportSettings(includeSecrets: true),
      'cookies': CookieStore.instance.exportAll(),
      'kv': KvStore.instance.exportAll(),
      'replaceRules': ReplaceRules.instance.rules.map((e) => e.toJson()).toList(),
      'txtTocRules': TxtTocRules.instance.rules.map((e) => e.toJson()).toList(),
      'webData': WebBlocks.instance.toJson(),
      'bookmarks': Bookmarks.instance.all.map((e) => e.toJson()).toList(),
      'rssSources': s.rssSources.map((e) => e.toJson()).toList(),
      'readingStats': ReadingStats.instance.toJson(),
      if (aidoku != null) 'aidoku': aidoku,
    };
  }

  static Future<String> encode() async => jsonEncode(await data());

  /// 產生完整備份 ZIP（內含 backup.json、自訂章節與自訂本機封面）
  static Future<Uint8List> encodeZipBytes() async {
    final payload = await data();
    Map<String, Uint8List> patches = const {};
    Map<String, Uint8List> covers = const {};
    try {
      patches = await ChapterPatchStore.instance.exportAllFiles();
    } catch (_) {}
    try {
      covers = await BookCache.exportCustomCovers();
    } catch (_) {}
    return compute(_encodeBackupZip, <String, dynamic>{
      'payload': payload,
      'patches': {...patches, ...covers},
    });
  }

  /// 自動判斷 ZIP 或舊版 JSON 備份並合併還原；回傳 (書源數, 書架數)
  static Future<(int, int)> restoreBytes(Uint8List bytes) async {
    final isZip = bytes.length >= 4 &&
        bytes[0] == 0x50 &&
        bytes[1] == 0x4B &&
        bytes[2] == 0x03 &&
        bytes[3] == 0x04;
    if (!isZip) {
      return restore(utf8.decode(bytes, allowMalformed: true));
    }
    final archive = ZipDecoder().decodeBytes(bytes);
    ArchiveFile? jsonEntry;
    final patchFiles = <String, Uint8List>{};
    final coverFiles = <String, Uint8List>{};
    for (final f in archive.files) {
      if (!f.isFile) continue;
      final name = f.name.replaceAll('\\', '/');
      if (name == 'backup.json' || (jsonEntry == null && !name.contains('/') && name.toLowerCase().endsWith('.json'))) {
        jsonEntry = f;
      } else if (name.startsWith('chapter_patches/')) {
        final raw = f.content is Uint8List ? f.content as Uint8List : Uint8List.fromList(f.content as List<int>);
        patchFiles[name] = raw;
      } else if (name.startsWith('custom_covers/')) {
        final raw = f.content is Uint8List ? f.content as Uint8List : Uint8List.fromList(f.content as List<int>);
        coverFiles[name] = raw;
      }
    }
    if (jsonEntry == null) {
      throw Exception('備份壓縮包裡找不到 backup.json');
    }
    final jsonBytes = jsonEntry.content is Uint8List
        ? jsonEntry.content as Uint8List
        : Uint8List.fromList(jsonEntry.content as List<int>);
    final res = await restore(utf8.decode(jsonBytes, allowMalformed: true));
    if (patchFiles.isNotEmpty) {
      try {
        await ChapterPatchStore.instance.importAllFiles(patchFiles);
      } catch (_) {}
    }
    if (coverFiles.isNotEmpty) {
      try {
        await BookCache.importCustomCovers(coverFiles);
      } catch (_) {}
    }
    return res;
  }

  /// 合併還原；回傳 (書源數, 書架數)
  static Future<(int, int)> restore(String text) async {
    final data = jsonDecode(text);
    if (data is! Map || (data['sources'] == null && data['shelf'] == null)) {
      throw Exception('這不是「閱多」的備份檔');
    }
    final s = AppStore.instance;
    final sources = (data['sources'] as List? ?? []).whereType<Map>().map((m) => BookSource(Map<String, dynamic>.from(m))).toList();
    for (final src in sources) {
      final i = s.sources.indexWhere((e) => e.url == src.url);
      i >= 0 ? s.sources[i] = src : s.sources.add(src);
    }
    final books = (data['shelf'] as List? ?? []).whereType<Map>().map((m) => Book.fromJson(Map<String, dynamic>.from(m))).toList();
    for (final b in books) {
      final i = s.shelf.indexWhere((e) => e.bookUrl == b.bookUrl);
      if (i < 0) {
        s.shelf.add(b);
      } else if (b.lastReadTime > s.shelf[i].lastReadTime) {
        s.shelf[i] = b;
      }
    }
    if (data['settings'] is Map) {
      await s.importSettings(Map<String, dynamic>.from(data['settings']), includeSecrets: true);
    }
    if (data['cookies'] is Map) {
      await CookieStore.instance.importAll(data['cookies'] as Map, merge: true);
    }
    if (data['kv'] is Map) {
      await KvStore.instance.importAll(
        data['kv'] as Map,
        merge: true,
        skipKeys: const {'aidoku.installed', 'aidoku.repos'},
      );
    }
    if (data['replaceRules'] is List) await ReplaceRules.instance.import(jsonEncode(data['replaceRules']));
    if (data['txtTocRules'] is List) {
      await TxtTocRules.instance.load();
      await TxtTocRules.instance.import(jsonEncode(data['txtTocRules']));
    }
    if (data['webData'] is Map) {
      final p = await SharedPreferences.getInstance();
      await p.setString('webData', jsonEncode(data['webData']));
      await WebBlocks.instance.reload();
    }
    if (data['bookmarks'] is List) {
      final have = Bookmarks.instance.all.map((e) => e.id).toSet();
      Bookmarks.instance.all.addAll((data['bookmarks'] as List).whereType<Map>().map(Bookmark.fromJson).where((b) => !have.contains(b.id)));
      await Bookmarks.instance.save();
    }
    if (data['rssSources'] is List) {
      await s.importRssSources((data['rssSources'] as List).whereType<Map>().map((m) => RssSource(Map<String, dynamic>.from(m))).toList());
    }
    if (data['readingStats'] is Map) await ReadingStats.instance.merge(data['readingStats'] as Map);
    if (data['aidoku'] is Map) {
      await AidokuManager.instance.restoreBackup(data['aidoku'] as Map, includeSecrets: true);
    }
    await s.saveSources();
    await s.saveShelf();
    return (sources.length, books.length);
  }

  static String fileName() {
    final n = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    return '閱多備份_${n.year}${two(n.month)}${two(n.day)}_${two(n.hour)}${two(n.minute)}.zip';
  }

  /// 存到使用者選的位置（iPhone 會跳出「儲存到檔案」，可以選 iCloud 雲碟）。回傳 false 代表取消。
  static Future<bool> saveToFiles() async => saveBytes(
        fileName(),
        await encodeZipBytes(),
        title: '儲存完整備份',
        allowedExtensions: const ['zip'],
      );

  /// 把位元組存成檔案；回傳 false 代表取消。
  static Future<bool> saveBytes(
    String name,
    Uint8List bytes, {
    String title = '儲存檔案',
    List<String> allowedExtensions = const ['zip'],
  }) async {
    final path = await FilePicker.saveFile(
      dialogTitle: title,
      fileName: name,
      type: FileType.custom,
      allowedExtensions: allowedExtensions,
      bytes: bytes,
    );
    if (path == null) return false;
    // 桌面平台只回傳路徑、不會自己寫檔
    if (!Platform.isIOS && !Platform.isAndroid) await File(path).writeAsBytes(bytes);
    return true;
  }

  /// 把一段文字存成檔案（書源、淨化規則匯出共用）。回傳 false 代表取消。
  static Future<bool> saveText(String name, String text, {String title = '儲存檔案'}) async =>
      saveBytes(name, Uint8List.fromList(utf8.encode(text)), title: title, allowedExtensions: const ['json']);

  /// 從檔案 App／iCloud 雲碟選備份檔還原（同時相容新版 .zip 與舊版 .json）；取消回傳 null
  static Future<(int, int)?> restoreFromFiles() async {
    final res = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['zip', 'json'],
      withData: true,
    );
    final f = res?.files.firstOrNull;
    if (f == null) return null;
    final bytes = f.bytes ?? (f.path != null ? await File(f.path!).readAsBytes() : null);
    if (bytes == null) throw Exception('讀不到檔案');
    return restoreBytes(bytes);
  }

  // ───────── 自動備份：寫到 App 的「文件」資料夾（檔案 App →「我的 iPhone」→「閱多」） ─────────

  static const autoName = '閱多自動備份.zip';
  static Timer? _timer;

  static Future<File> autoFile() async => File('${(await getApplicationDocumentsDirectory()).path}/$autoName');

  /// 資料有變動時呼叫；12 秒內的變動合併成一次寫入，避免剛退出閱讀切換分頁時搶佔主執行緒
  static void schedule() {
    if (!AppStore.instance.getB('autoBackup')) return;
    _timer?.cancel();
    _timer = Timer(const Duration(seconds: 12), writeAuto);
  }

  static Future<void> writeAuto() async {
    try {
      final zipBytes = await encodeZipBytes();
      await (await autoFile()).writeAsBytes(zipBytes);
      AppStore.instance.settings['autoBackupTime'] = DateTime.now().millisecondsSinceEpoch;
    } catch (_) {}
  }
}

Uint8List _encodeBackupZip(Map<String, dynamic> args) {
  final payload = args['payload'] as Map<String, dynamic>;
  final patches = args['patches'] as Map<String, Uint8List>;
  final archive = Archive();
  final jsonBytes = utf8.encode(jsonEncode(payload));
  archive.addFile(ArchiveFile('backup.json', jsonBytes.length, jsonBytes));
  for (final e in patches.entries) {
    archive.addFile(ArchiveFile(e.key, e.value.length, e.value));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive)!);
}
