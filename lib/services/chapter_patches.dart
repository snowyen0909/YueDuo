import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../models/book.dart';
import 'book_cache.dart' show md5Key;
import 'chapter_doc_parser.dart';
import 'chinese_convert.dart';

/// 插入至書本目錄的自訂章節網址前綴（不走網路下載、不受清快取影響）
const chapterPatchUrlPrefix = 'patch://';

/// 單筆章節替換或插入紀錄
class ChapterPatch {
  final String id;

  /// `'replace'`（替換原章節）或 `'insert'`（插入為新章節／番外）
  final String mode;
  final String targetUrl;
  final int? targetNum;
  final String targetTitle;
  final String insertAfterUrl;
  final int? insertAfterNum;
  final int? chapterNum;
  final String title;
  final String sourceFile;
  final int updatedAt;

  const ChapterPatch({
    required this.id,
    required this.mode,
    this.targetUrl = '',
    this.targetNum,
    this.targetTitle = '',
    this.insertAfterUrl = '',
    this.insertAfterNum,
    this.chapterNum,
    required this.title,
    this.sourceFile = '',
    required this.updatedAt,
  });

  bool get isReplace => mode == 'replace';
  bool get isInsert => mode == 'insert';

  Map<String, dynamic> toJson() => {
        'id': id,
        'mode': mode,
        if (targetUrl.isNotEmpty) 'targetUrl': targetUrl,
        if (targetNum != null) 'targetNum': targetNum,
        if (targetTitle.isNotEmpty) 'targetTitle': targetTitle,
        if (insertAfterUrl.isNotEmpty) 'insertAfterUrl': insertAfterUrl,
        if (insertAfterNum != null) 'insertAfterNum': insertAfterNum,
        if (chapterNum != null) 'chapterNum': chapterNum,
        'title': title,
        if (sourceFile.isNotEmpty) 'sourceFile': sourceFile,
        'updatedAt': updatedAt,
      };

  factory ChapterPatch.fromJson(Map m) => ChapterPatch(
        id: '${m['id'] ?? ''}',
        mode: '${m['mode'] ?? 'replace'}',
        targetUrl: '${m['targetUrl'] ?? ''}',
        targetNum: (m['targetNum'] as num?)?.toInt(),
        targetTitle: '${m['targetTitle'] ?? ''}',
        insertAfterUrl: '${m['insertAfterUrl'] ?? ''}',
        insertAfterNum: (m['insertAfterNum'] as num?)?.toInt(),
        chapterNum: (m['chapterNum'] as num?)?.toInt(),
        title: '${m['title'] ?? ''}',
        sourceFile: '${m['sourceFile'] ?? ''}',
        updatedAt: (m['updatedAt'] as num?)?.toInt() ?? 0,
      );

  ChapterPatch copyWith({
    String? targetUrl,
    String? insertAfterUrl,
    int? updatedAt,
  }) =>
      ChapterPatch(
        id: id,
        mode: mode,
        targetUrl: targetUrl ?? this.targetUrl,
        targetNum: targetNum,
        targetTitle: targetTitle,
        insertAfterUrl: insertAfterUrl ?? this.insertAfterUrl,
        insertAfterNum: insertAfterNum,
        chapterNum: chapterNum,
        title: title,
        sourceFile: sourceFile,
        updatedAt: updatedAt ?? this.updatedAt,
      );
}

/// 獨立保存使用者匯入的未刪減替換章節與插入番外：
/// 存放在 `ApplicationSupport/chapter_patches/<md5(bookUrl)>/`，
/// 清除離線快取、重載目錄或換源皆不會遺失，並隨完整備份 ZIP 同步。
class ChapterPatchStore extends ChangeNotifier {
  ChapterPatchStore._();
  static final instance = ChapterPatchStore._();

  @visibleForTesting
  static Directory? rootOverride;

  Directory? _root;
  final _cache = <String, List<ChapterPatch>>{};
  int _seq = 0;

  Future<Directory> root() async {
    if (rootOverride != null) {
      await rootOverride!.create(recursive: true);
      return rootOverride!;
    }
    final r = _root;
    if (r != null) return r;
    final base = await getApplicationSupportDirectory();
    final d = Directory('${base.path}/chapter_patches');
    await d.create(recursive: true);
    return _root = d;
  }

  static String bookKey(Book b) => md5Key(b.bookUrl);

  static bool isInsertedChapter(BookChapter c) => c.url.startsWith(chapterPatchUrlPrefix);

  static String insertedUrl(String bookHash, String patchId) => '$chapterPatchUrlPrefix$bookHash/$patchId';

  static String? patchIdFromUrl(String url) {
    if (!url.startsWith(chapterPatchUrlPrefix)) return null;
    final parts = url.substring(chapterPatchUrlPrefix.length).split('/');
    return parts.length >= 2 ? parts[1] : null;
  }

  Future<Directory> _bookDir(String hash, {bool create = false}) async {
    final d = Directory('${(await root()).path}/$hash');
    if (create && !await d.exists()) await d.create(recursive: true);
    return d;
  }

  Future<List<ChapterPatch>> loadBook(Book book) => _loadByHash(bookKey(book));

  Future<List<ChapterPatch>> _loadByHash(String hash) async {
    final existing = _cache[hash];
    if (existing != null) return existing;
    try {
      final d = await _bookDir(hash);
      final idx = File('${d.path}/index.json');
      if (!await idx.exists()) return _cache[hash] = <ChapterPatch>[];
      final raw = jsonDecode(await idx.readAsString());
      if (raw is List) {
        return _cache[hash] = raw.whereType<Map>().map(ChapterPatch.fromJson).toList();
      }
    } catch (_) {}
    return _cache[hash] = <ChapterPatch>[];
  }

  /// 同步讀取快取中的清單（需先 loadBook 或 mergeToc）
  List<ChapterPatch> patchesOf(Book book) => List.unmodifiable(_cache[bookKey(book)] ?? const []);

  Future<void> _saveIndex(String hash, List<ChapterPatch> list) async {
    _cache[hash] = list;
    final d = await _bookDir(hash, create: true);
    final idx = File('${d.path}/index.json');
    if (list.isEmpty) {
      try {
        if (await d.exists()) await d.delete(recursive: true);
      } catch (_) {}
    } else {
      await idx.writeAsString(jsonEncode(list.map((e) => e.toJson()).toList()));
    }
    notifyListeners();
  }

  static String _norm(String s) =>
      ChineseConvert.instance.convertT2S(s).replaceAll(RegExp(r'[\s\p{P}\p{S}]', unicode: true), '').toLowerCase();

  ChapterPatch? _matchReplace(List<ChapterPatch> list, BookChapter ch) {
    if (list.isEmpty || isInsertedChapter(ch)) return null;
    // 1. 完全比對章節網址
    for (final p in list) {
      if (p.isReplace && p.targetUrl.isNotEmpty && p.targetUrl == ch.url) return p;
    }
    // 2. 章號比對（換源或目錄網址變動時自動延續）
    final chNum = parseChapterNumber(ch.title);
    if (chNum != null && !isExtraChapterTitle(ch.title)) {
      for (final p in list) {
        if (p.isReplace && p.targetNum == chNum) return p;
      }
    }
    // 3. 標題比對備援
    final normTitle = _norm(ch.title);
    if (normTitle.length >= 2) {
      for (final p in list) {
        if (p.isReplace && p.targetTitle.isNotEmpty && _norm(p.targetTitle) == normTitle) return p;
      }
    }
    return null;
  }

  ChapterPatch? findReplacePatchSync(Book book, BookChapter ch) =>
      _matchReplace(_cache[bookKey(book)] ?? const [], ch);

  bool hasReplacePatchSync(Book book, BookChapter ch) => findReplacePatchSync(book, ch) != null;

  /// 讀取該章對應的替換／插入正文；若該章無替換則回傳 null
  Future<String?> readContent(Book book, BookChapter ch) async {
    final hash = bookKey(book);
    final list = await _loadByHash(hash);
    if (list.isEmpty) return null;

    String? patchId;
    if (isInsertedChapter(ch)) {
      patchId = patchIdFromUrl(ch.url);
    } else {
      patchId = _matchReplace(list, ch)?.id;
    }
    if (patchId == null || patchId.isEmpty) return null;

    try {
      final f = File('${(await _bookDir(hash)).path}/$patchId.txt');
      if (await f.exists()) return await f.readAsString();
    } catch (_) {}
    return null;
  }

  /// 把「插入目錄」的自訂章節合併進書本目錄（冪等，不會重複插入）
  Future<List<BookChapter>> mergeToc(Book book, List<BookChapter> rawToc) async {
    final hash = bookKey(book);
    final list = await _loadByHash(hash);
    final base = rawToc.where((c) => !isInsertedChapter(c)).toList();
    final inserts = list.where((p) => p.isInsert).toList();
    if (inserts.isEmpty) {
      return [for (var i = 0; i < base.length; i++) BookChapter(base[i].title, base[i].url, i)];
    }

    // 依章號與建立順序排序插入項，確保 298、300、301 照順序接在後面
    inserts.sort((a, b) {
      final na = a.chapterNum ?? a.insertAfterNum ?? (1 << 30);
      final nb = b.chapterNum ?? b.insertAfterNum ?? (1 << 30);
      if (na != nb) return na.compareTo(nb);
      return a.updatedAt.compareTo(b.updatedAt);
    });

    final baseNums = <int, int>{};
    for (var i = 0; i < base.length; i++) {
      final n = parseChapterNumber(base[i].title);
      if (n != null && !isExtraChapterTitle(base[i].title)) baseNums[i] = n;
    }

    final afterBuckets = <int, List<ChapterPatch>>{}; // baseIndex -> patches inserted after it
    final tail = <ChapterPatch>[];

    for (final p in inserts) {
      int? anchor;
      if (p.insertAfterUrl.isNotEmpty) {
        final i = base.indexWhere((c) => c.url == p.insertAfterUrl);
        if (i >= 0) anchor = i;
      }
      if (anchor == null && p.insertAfterNum != null) {
        for (final e in baseNums.entries) {
          if (e.value == p.insertAfterNum) {
            anchor = e.key;
            break;
          }
        }
      }
      if (anchor == null && (p.chapterNum != null || p.insertAfterNum != null)) {
        final refNum = p.insertAfterNum ?? p.chapterNum!;
        int? bestIdx;
        int? bestNum;
        for (final e in baseNums.entries) {
          if (e.value <= refNum && (bestNum == null || e.value > bestNum)) {
            bestNum = e.value;
            bestIdx = e.key;
          }
        }
        anchor = bestIdx;
      }
      if (anchor != null) {
        afterBuckets.putIfAbsent(anchor, () => []).add(p);
      } else {
        tail.add(p);
      }
    }

    final merged = <BookChapter>[];
    for (var i = 0; i < base.length; i++) {
      merged.add(BookChapter(base[i].title, base[i].url, merged.length));
      final bucket = afterBuckets[i];
      if (bucket != null) {
        for (final p in bucket) {
          merged.add(BookChapter(p.title, insertedUrl(hash, p.id), merged.length));
        }
      }
    }
    for (final p in tail) {
      merged.add(BookChapter(p.title, insertedUrl(hash, p.id), merged.length));
    }
    return merged;
  }

  String _nextId() => 'p_${DateTime.now().millisecondsSinceEpoch}_${_seq++}';

  /// 套用單章替換（同目標章節會自動覆蓋舊替換檔）
  Future<ChapterPatch> applyReplace(
    Book book,
    BookChapter target,
    String content, {
    String sourceFile = '',
  }) async {
    final hash = bookKey(book);
    final list = List<ChapterPatch>.from(await _loadByHash(hash));
    final d = await _bookDir(hash, create: true);

    final old = _matchReplace(list, target);
    final id = old?.id ?? _nextId();
    final patch = ChapterPatch(
      id: id,
      mode: 'replace',
      targetUrl: target.url,
      targetNum: parseChapterNumber(target.title),
      targetTitle: target.title,
      chapterNum: parseChapterNumber(target.title),
      title: target.title,
      sourceFile: sourceFile,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    await File('${d.path}/$id.txt').writeAsString(content);
    if (old != null) {
      final i = list.indexWhere((e) => e.id == old.id);
      if (i >= 0) {
        list[i] = patch;
      } else {
        list.add(patch);
      }
    } else {
      list.add(patch);
    }
    await _saveIndex(hash, list);
    return patch;
  }

  /// 插入新章節／番外到目錄（同標題與相同掛載點重複匯入時自動覆蓋更新）
  Future<ChapterPatch> applyInsert(
    Book book, {
    required String title,
    required String content,
    BookChapter? afterChapter,
    int? chapterNum,
    String sourceFile = '',
  }) async {
    final hash = bookKey(book);
    final list = List<ChapterPatch>.from(await _loadByHash(hash));
    final d = await _bookDir(hash, create: true);

    final normT = _norm(title);
    final oldIdx = list.indexWhere((p) => p.isInsert && _norm(p.title) == normT);
    final id = oldIdx >= 0 ? list[oldIdx].id : _nextId();
    final patch = ChapterPatch(
      id: id,
      mode: 'insert',
      insertAfterUrl: afterChapter?.url ?? '',
      insertAfterNum: afterChapter != null ? parseChapterNumber(afterChapter.title) : null,
      chapterNum: chapterNum ?? parseChapterNumber(title),
      title: title.trim().isEmpty ? '自訂章節' : title.trim(),
      sourceFile: sourceFile,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    await File('${d.path}/$id.txt').writeAsString(content);
    if (oldIdx >= 0) {
      list[oldIdx] = patch;
    } else {
      list.add(patch);
    }
    await _saveIndex(hash, list);
    return patch;
  }

  /// 批次套用已確認的匯入配對計畫；回傳 (替換章數, 插入章數)
  Future<(int, int)> applyPlan(Book book, List<PatchPlanItem> plan, List<BookChapter> rawToc) async {
    var replaced = 0, inserted = 0;
    for (final it in plan) {
      if (!it.selected || it.doc.content.trim().isEmpty) continue;
      if (it.action == PatchPlanAction.replace &&
          it.targetIndex != null &&
          it.targetIndex! >= 0 &&
          it.targetIndex! < rawToc.length) {
        await applyReplace(book, rawToc[it.targetIndex!], it.doc.content, sourceFile: it.doc.sourceFile);
        replaced++;
      } else {
        final after = (it.insertAfterIndex != null &&
                it.insertAfterIndex! >= 0 &&
                it.insertAfterIndex! < rawToc.length)
            ? rawToc[it.insertAfterIndex!]
            : null;
        await applyInsert(
          book,
          title: it.doc.displayTitle,
          content: it.doc.content,
          afterChapter: after,
          chapterNum: it.doc.chapterNum,
          sourceFile: it.doc.sourceFile,
        );
        inserted++;
      }
    }
    return (replaced, inserted);
  }

  /// 移除單筆替換／插入（還原原版或刪除插入章）
  Future<void> removePatch(Book book, String patchId) async {
    final hash = bookKey(book);
    final list = List<ChapterPatch>.from(await _loadByHash(hash));
    list.removeWhere((p) => p.id == patchId);
    try {
      final f = File('${(await _bookDir(hash)).path}/$patchId.txt');
      if (await f.exists()) await f.delete();
    } catch (_) {}
    await _saveIndex(hash, list);
  }

  /// 清除本書全部替換與插入章節
  Future<void> clearBook(Book book) async {
    final hash = bookKey(book);
    await _saveIndex(hash, <ChapterPatch>[]);
  }

  /// 換源時把舊書的替換／插入章節無縫轉移到新書（依章號與標題自動對上新目錄）
  Future<void> migrateBook(Book oldBook, Book newBook) async {
    final oldHash = bookKey(oldBook);
    final newHash = bookKey(newBook);
    if (oldHash == newHash) return;
    final oldList = await _loadByHash(oldHash);
    if (oldList.isEmpty) return;

    final oldDir = await _bookDir(oldHash);
    final newDir = await _bookDir(newHash, create: true);
    final newList = List<ChapterPatch>.from(await _loadByHash(newHash));
    final haveIds = newList.map((e) => e.id).toSet();

    for (final p in oldList) {
      if (haveIds.contains(p.id)) continue;
      final src = File('${oldDir.path}/${p.id}.txt');
      if (!await src.exists()) continue;
      await src.copy('${newDir.path}/${p.id}.txt');
      // 清除舊書源專屬 URL，讓新書源改依章號／標題重新比對
      newList.add(p.copyWith(targetUrl: '', insertAfterUrl: ''));
    }
    await _saveIndex(newHash, newList);
  }

  /// 匯出所有替換章節檔案給完整備份 ZIP 使用（路徑格式：`chapter_patches/<hash>/<file>`）
  Future<Map<String, Uint8List>> exportAllFiles() async {
    final r = await root();
    if (!await r.exists()) return const {};
    final out = <String, Uint8List>{};
    await for (final entity in r.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final rel = entity.path.substring(r.path.length).replaceAll('\\', '/').replaceFirst(RegExp(r'^/+'), '');
      if (rel.isEmpty) continue;
      try {
        out['chapter_patches/$rel'] = await entity.readAsBytes();
      } catch (_) {}
    }
    return out;
  }

  /// 從完整備份 ZIP 還原替換章節（合併寫入，不清除本機其他書既有的替換）
  Future<int> importAllFiles(Map<String, Uint8List> files) async {
    if (files.isEmpty) return 0;
    final r = await root();
    final touchedHashes = <String>{};
    final incomingIndices = <String, List<ChapterPatch>>{};

    for (final e in files.entries) {
      final path = e.key.replaceAll('\\', '/');
      if (!path.startsWith('chapter_patches/')) continue;
      final parts = path.substring('chapter_patches/'.length).split('/');
      if (parts.length != 2) continue;
      final hash = parts[0];
      final file = parts[1];
      if (hash.isEmpty || hash.contains('..') || file.contains('..')) continue;
      touchedHashes.add(hash);

      if (file == 'index.json') {
        try {
          final raw = jsonDecode(utf8.decode(e.value, allowMalformed: true));
          if (raw is List) {
            incomingIndices[hash] = raw.whereType<Map>().map(ChapterPatch.fromJson).toList();
          }
        } catch (_) {}
      } else if (file.endsWith('.txt')) {
        final d = Directory('${r.path}/$hash');
        await d.create(recursive: true);
        await File('${d.path}/$file').writeAsBytes(e.value);
      }
    }

    var restored = 0;
    for (final hash in touchedHashes) {
      final incoming = incomingIndices[hash];
      if (incoming == null) continue;
      final cur = List<ChapterPatch>.from(await _loadByHash(hash));
      final byId = {for (final p in cur) p.id: p};
      for (final p in incoming) {
        final existing = byId[p.id];
        if (existing == null || p.updatedAt >= existing.updatedAt) {
          byId[p.id] = p;
          restored++;
        }
      }
      await _saveIndex(hash, byId.values.toList());
    }
    return restored;
  }

  @visibleForTesting
  void clearMemoryCache() => _cache.clear();
}
