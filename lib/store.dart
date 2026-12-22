import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'services/replace_rules.dart';

import 'engine/analyze_url.dart';
import 'engine/cookie_store.dart';
import 'engine/kv_store.dart';
import 'models/book.dart';
import 'services/book_cache.dart';
import 'models/book_source.dart';
import 'models/rss_source.dart';
import 'services/webdav.dart';
import 'services/backup.dart';
import 'ui/theme.dart';

/// 全域狀態：書源、書架、設定，存在 SharedPreferences。
class AppStore extends ChangeNotifier {
  AppStore._();
  static final instance = AppStore._();

  List<BookSource> sources = [];

  /// 訂閱源
  List<RssSource> rssSources = [];
  List<Book> shelf = [];
  Map<String, dynamic> settings = {};

  static const defaults = <String, dynamic>{
    'showContinueCard': true,
    'bookOpenAnim': true, // 從書架開書時封面翻開的動畫
    'fontSize': 19.0,
    'preloadChapters': 1,
    'lineHeight': 1.8,
    'paraSpacing': 0.6, // 段距（字高倍數）
    'padding': 22.0,
    'readerTheme': 0,
    'readerFollowApp': true, // 閱讀器跟著 App 的日夜模式
    'askAddToShelf': true, // 退出不在書架上的書時問要不要加入
    'pageMode': 'slide', // slide / cover / scroll / none
    'autoReadSec': 15.0, // 自動翻頁間隔（秒）
    'autoScrollSpeed': 30.0, // 自動捲動速度（每秒像素）
    'ttsRate': 0.5,
    'ttsPitch': 1.0,
    'ttsVolume': 1.0,
    'ttsVolumeFollowSystem': true, // 朗讀音量跟隨系統
    'ttsSentenceMode': false, // 逐句模式（每句唸完暫停）
    'ttsHighlightStyle': 'text', // text（文字變色）/ box（底色塊）/ off（關閉）
    'ttsHighlightColor': 0, // 0＝跟隨紙色／主題色，否則 ARGB32
    'ttsMixWithOthers': false,
    'ttsRoleMode': false, // 多角色朗讀
    'ttsAiDialogue': false, // AI 配音導演（角色與對白分析）
    'ttsEmotionMode': true, // 情緒演繹（Azure style / OpenAI・MiMo 指令 / 語速音調微調）
    'ttsAutoCast': true, // AI 認出新角色時自動配音
    'ttsPronunciation': '[]', // 讀音替換 [{from,to}]
    'ttsDialogueVoice': '', // 說話者不明的對話用的聲音（空＝旁白）
    'themeMode': 'system', // system / light / dark
    'appLanguage': 'system', // system / zh_Hant / zh_Hans
    'appFont': '',
    'readerFont': '',
    'shelfLayout': 'grid', // grid / list
    'webdavUrl': '',
    'webdavUser': '',
    'webdavPass': '',
    'syncProgress': true,
  };

  double get fontSize => getD('fontSize');

  T get<T>(String k) => (settings[k] ?? defaults[k]) as T;
  double getD(String k) => ((settings[k] ?? defaults[k]) as num).toDouble();
  String getS(String k) => '${settings[k] ?? defaults[k] ?? ''}';
  bool getB(String k) => (settings[k] ?? defaults[k]) == true;

  /// 隱藏的書源（不出現在書源清單和發現頁，但仍可搜尋、閱讀）
  Set<String> get hiddenSources => {...((settings['hiddenSources'] as List?) ?? const []).map((e) => '$e')};
  bool isHidden(BookSource s) => hiddenSources.contains(s.url);
  Future<void> setHidden(Iterable<BookSource> list, bool hidden) {
    final h = hiddenSources;
    for (final s in list) {
      hidden ? h.add(s.url) : h.remove(s.url);
    }
    return set('hiddenSources', h.toList());
  }

  Future<void> set(String k, dynamic v) async {
    settings[k] = v;
    notifyListeners();
    final p = await SharedPreferences.getInstance();
    await p.setString('settings', jsonEncode(settings));
  }

  Future<void> setFontSize(double v) => set('fontSize', v);

  Map<String, dynamic> exportSettings({bool includeSecrets = false}) {
    final m = Map<String, dynamic>.from(settings)..remove('_');
    if (!includeSecrets) m.remove('webdavPass');
    return m;
  }

  Future<void> importSettings(Map<String, dynamic> m, {bool includeSecrets = false}) async {
    final copy = Map<String, dynamic>.from(m)..remove('_');
    if (!includeSecrets) {
      copy.remove('webdavPass');
      copy.remove('webdavUrl');
      copy.remove('webdavUser');
    } else {
      // 舊版備份若不含 WebDAV 憑證（或為空），不要把本機已設好的 WebDAV 蓋掉
      for (final k in const ['webdavUrl', 'webdavUser', 'webdavPass']) {
        if ('${copy[k] ?? ''}'.isEmpty && getS(k).isNotEmpty) {
          copy.remove(k);
        }
      }
    }
    settings.addAll(copy);
    notifyListeners();
    final p = await SharedPreferences.getInstance();
    await p.setString('settings', jsonEncode(settings));
  }

  Future<void> load() async {

    await CookieStore.instance.load();
    await KvStore.instance.load();
    await ReplaceRules.instance.load();
    final p = await SharedPreferences.getInstance();
    try {
      sources = BookSource.parseList(p.getString('sources') ?? '[]');
      try {
        rssSources = RssSource.parseList(p.getString('rssSources') ?? '[]');
      } catch (_) {}
    } catch (_) {}
    try {
      final list = jsonDecode(p.getString('shelf') ?? '[]') as List;
      shelf =
          list.map((e) => Book.fromJson(Map<String, dynamic>.from(e))).toList();
    } catch (_) {}
    try {
      settings = Map<String, dynamic>.from(
          jsonDecode(p.getString('settings') ?? '{}'));
    } catch (_) {}
    // 舊版只存了字體大小
    final fs = p.getDouble('fontSize');
    if (fs != null && !settings.containsKey('fontSize')) {
      settings['fontSize'] = fs;
    }
    _migratePalette();
    notifyListeners();
  }

  /// 舊版有 5 套預設配色（palette = 0..4，5 = 自訂）。
  /// 新版只有「簡白」與「自訂」：選過其他預設配色的人，轉成同色系的自訂配色，看起來不會突然變掉。
  void _migratePalette() {
    if (settings.containsKey('useCustomPalette')) return;
    final old = (settings['palette'] as num?)?.toInt() ?? 0;
    if (old == 5) {
      settings['useCustomPalette'] = true;
    } else if (old >= 1 && old <= 4 && old < palettes.length) {
      final pal = palettes[old];
      settings['customPalette'] ??= {
        'accent': pal.accent.toARGB32(),
        'bg': pal.bg.toARGB32(),
        'card': pal.card.toARGB32(),
        'ink': pal.ink.toARGB32(),
      };
      settings['useCustomPalette'] = true;
    }
    settings.remove('palette');
  }

  Future<void> saveSources() async {
    Backup.schedule();
    final p = await SharedPreferences.getInstance();
    await p.setString(
        'sources', jsonEncode(sources.map((s) => s.toJson()).toList()));
    notifyListeners();
  }

  Future<void> saveRssSources() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('rssSources', jsonEncode(rssSources.map((s) => s.toJson()).toList()));
    notifyListeners();
  }

  /// 匯入訂閱源（同網址的會覆蓋），回傳新增與更新的數量
  Future<(int, int)> importRssSources(List<RssSource> list) async {
    var added = 0, updated = 0;
    for (final s in list) {
      final i = rssSources.indexWhere((x) => x.url == s.url);
      if (i >= 0) {
        rssSources[i] = s;
        updated++;
      } else {
        rssSources.add(s);
        added++;
      }
    }
    await saveRssSources();
    return (added, updated);
  }

  Future<void> saveShelf() async {
    Backup.schedule();
    final p = await SharedPreferences.getInstance();
    await p.setString(
        'shelf', jsonEncode(shelf.map((b) => b.toJson()).toList()));
    notifyListeners();
  }

  BookSource? sourceOf(String url) {
    for (final s in sources) {
      if (s.url == url) return s;
    }
    return null;
  }

  List<String> get groups {
    final g = <String>{};
    for (final s in sources) {
      for (final x in s.group.split(RegExp(r'[,;，；]'))) {
        if (x.trim().isNotEmpty) g.add(x.trim());
      }
    }
    return g.toList()..sort();
  }

  // ───────────────────────── 匯入書源 ─────────────────────────

  /// 僅解析書源輸入（JSON 文字、網址或 legado:// 連結），不直接寫入，供導入前確認預覽用。
  Future<List<BookSource>> parseSourceInput(String input) async {
    var text = input.trim();
    if (text.startsWith('legado://') || text.startsWith('yuedu://')) {
      final src = Uri.tryParse(text)?.queryParameters['src'];
      if (src != null && src.isNotEmpty) text = src;
    }
    if (text.startsWith('http://') || text.startsWith('https://')) {
      final res = await http.get(Uri.parse(text), headers: {
        'User-Agent': AnalyzeUrl.defaultUA
      }).timeout(const Duration(seconds: 30));
      text = utf8.decode(res.bodyBytes, allowMalformed: true);
    }
    final list = BookSource.parseList(text);
    if (list.isEmpty) {
      throw const FormatException('檔案裡沒有找到書源（需要 Legado 書源 JSON）');
    }
    return list;
  }

  /// 直接寫入已解析的書源清單（同網址覆蓋）。
  Future<int> importBookSources(List<BookSource> list) async {
    if (list.isEmpty) {
      throw const FormatException('檔案裡沒有找到書源（需要 Legado 書源 JSON）');
    }
    for (final s in list) {
      final i = sources.indexWhere((e) => e.url == s.url);
      i >= 0 ? sources[i] = s : sources.add(s);
    }
    await saveSources();
    return list.length;
  }

  /// 匯入書源：可以是 JSON 文字、網址或 legado:// 匯入連結。回傳新增/更新的數量。
  Future<int> importSources(String input) async => importBookSources(await parseSourceInput(input));

  /// 從本機檔案內容匯入（.json / .txt，可含 BOM）。
  Future<int> importSourceBytes(List<int> bytes) => importSourceText(
      utf8.decode(bytes, allowMalformed: true).replaceFirst('﻿', ''));

  Future<int> importSourceText(String text) async {
    final list = BookSource.parseList(text);
    if (list.isEmpty) {
      throw const FormatException('檔案裡沒有找到書源（需要 Legado 書源 JSON）');
    }
    for (final s in list) {
      final i = sources.indexWhere((e) => e.url == s.url);
      i >= 0 ? sources[i] = s : sources.add(s);
    }
    await saveSources();
    return list.length;
  }

  // ───────────────────────── 書架 ─────────────────────────

  bool inShelf(Book b) => shelf.any((e) => e.bookUrl == b.bookUrl);

  // ───────────────────────── 資料夾 ─────────────────────────

  /// 書架上的資料夾（依書架順序，最近讀的資料夾在前）
  List<String> get folders {
    final out = <String>[];
    for (final b in shelf) {
      if (b.group.isNotEmpty && !out.contains(b.group)) out.add(b.group);
    }
    return out;
  }

  List<Book> booksIn(String folder) =>
      shelf.where((b) => b.group == folder).toList();

  Future<void> moveToFolder(Book b, String folder) async {
    for (final e in shelf) {
      if (e.bookUrl == b.bookUrl) e.group = folder;
    }
    b.group = folder;
    await saveShelf();
  }

  Future<void> renameFolder(String from, String to) async {
    for (final e in shelf) {
      if (e.group == from) e.group = to;
    }
    await saveShelf();
  }

  /// 解散資料夾：書回到書架
  Future<void> dissolveFolder(String folder) => renameFolder(folder, '');

  Future<void> addToShelf(Book b) async {
    if (!inShelf(b)) shelf.insert(0, b);
    await saveShelf();
  }

  Future<void> removeFromShelf(Book b) async {
    if (b.origin == 'local') BookCache.clear(b, removeLocal: true);
    shelf.removeWhere((e) => e.bookUrl == b.bookUrl);
    await saveShelf();
  }

  /// 換源後用新書取代舊書。
  Future<void> replaceBook(Book old, Book neu) async {
    final i = shelf.indexWhere((e) => e.bookUrl == old.bookUrl);
    if (i >= 0) {
      shelf[i] = neu;
      await saveShelf();
    }
  }

  /// 更新書架內對應書籍的編輯資訊（若在書架上則立即存檔並通知書架更新）
  Future<void> updateBook(Book b) async {
    final i = shelf.indexWhere((e) => e.bookUrl == b.bookUrl);
    if (i >= 0) {
      final target = shelf[i];
      if (!identical(target, b)) {
        target
          ..name = b.name
          ..author = b.author
          ..coverUrl = b.coverUrl
          ..intro = b.intro
          ..kind = b.kind
          ..type = b.type
          ..group = b.group
          ..customFields = Set<String>.from(b.customFields);
      }
      await saveShelf();
    }
  }

  Timer? _syncTimer;

  /// 記錄閱讀進度（存在本機，並在停止翻頁 5 秒後同步到 WebDAV）。
  /// 僅在換章或書架順序改變時通知全域 UI；不對每次翻頁觸發完整自動備份，避免退出閱讀後切分頁卡頓。
  void saveProgress(Book b) {
    b.lastReadTime = DateTime.now().millisecondsSinceEpoch;
    final i = shelf.indexWhere((e) => e.bookUrl == b.bookUrl);
    if (i < 0) return;
    final target = shelf[i];
    final chapterChanged = target.durChapterIndex != b.durChapterIndex || target.durChapterTitle != b.durChapterTitle;
    if (!identical(target, b)) {
      target
        ..durChapterIndex = b.durChapterIndex
        ..durChapterTitle = b.durChapterTitle
        ..durChapterPos = b.durChapterPos
        ..totalChapters = b.totalChapters
        ..lastReadTime = b.lastReadTime;
    }
    final moved = i > 0;
    if (moved) {
      shelf.removeAt(i);
      shelf.insert(0, target);
    }
    if (moved || chapterChanged) {
      notifyListeners();
    }
    SharedPreferences.getInstance()
        .then((p) => p.setString('shelf', jsonEncode(shelf.map((e) => e.toJson()).toList())))
        .catchError((_) => false);
    final dav = getB('syncProgress') ? WebDav.fromSettings() : null;
    if (dav != null) {
      _syncTimer?.cancel();
      _syncTimer = Timer(const Duration(seconds: 5), () {
        dav.uploadProgress(target).catchError((_) {});
      });
    }
  }
}
