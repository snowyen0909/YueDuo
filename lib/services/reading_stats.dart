// 閱讀統計：每天讀了多久、幾章、幾頁、哪些書。
// 閱讀器、漫畫、聽書、影片頁面開啟時開始計時；文字書在前景（或正在朗讀）才算，
// 聽書／影片只在播放時算；五分鐘沒翻頁也沒在朗讀就不算（避免開著忘了關）。

import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/book.dart';
import '../store.dart';

class DayStat {
  int seconds;
  int chapters;
  int pages;

  /// 書的網址 → 秒數
  final Map<String, int> books;
  DayStat({this.seconds = 0, this.chapters = 0, this.pages = 0, Map<String, int>? books}) : books = books ?? {};

  factory DayStat.fromJson(Map j) => DayStat(
        seconds: (j['s'] as num?)?.toInt() ?? 0,
        chapters: (j['c'] as num?)?.toInt() ?? 0,
        pages: (j['p'] as num?)?.toInt() ?? 0,
        books: {for (final e in ((j['b'] as Map?) ?? {}).entries) '${e.key}': (e.value as num).toInt()},
      );
  Map<String, dynamic> toJson() => {'s': seconds, 'c': chapters, 'p': pages, 'b': books};
  bool get active => seconds >= 60 || chapters > 0 || pages >= 3;
}

class ReadingStats extends ChangeNotifier {
  ReadingStats._();
  static final instance = ReadingStats._();

  static const _key = 'readStats';
  final days = <String, DayStat>{};

  /// 書的網址 → 書名、作者、封面
  final names = <String, (String, String, String, String)>{};

  /// 書的網址 → 最後閱讀時間（毫秒）
  final lastRead = <String, int>{};
  bool _loaded = false;

  String? _book;
  bool _media = false;
  bool _playing = false;
  DateTime? _last;
  DateTime _lastInteraction = DateTime.now();
  Timer? _timer;

  static String dayKey(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final p = await SharedPreferences.getInstance();
      final j = jsonDecode(p.getString(_key) ?? '{}') as Map;
      for (final e in ((j['days'] as Map?) ?? {}).entries) {
        days['${e.key}'] = DayStat.fromJson(e.value as Map);
      }
      for (final e in ((j['last'] as Map?) ?? {}).entries) {
        lastRead['${e.key}'] = (e.value as num).toInt();
      }
      for (final e in ((j['names'] as Map?) ?? {}).entries) {
        final v = e.value as List;
        String at(int i) => v.length > i ? '${v[i]}' : '';
        names['${e.key}'] = (at(0), at(1), at(2), at(3));
      }
    } catch (_) {}
  }

  /// 備份用
  Map<String, dynamic> toJson() => {
        'days': {for (final e in days.entries) e.key: e.value.toJson()},
        'names': {for (final e in names.entries) e.key: [e.value.$1, e.value.$2, e.value.$3, e.value.$4]},
        'last': lastRead,
      };

  /// 還原備份：每天取較多的那份，書名與最後閱讀時間補上沒有的
  Future<void> merge(Map j) async {
    await load();
    for (final e in ((j['days'] as Map?) ?? {}).entries) {
      final d = DayStat.fromJson(e.value as Map);
      final cur = days['${e.key}'];
      if (cur == null || d.seconds > cur.seconds) days['${e.key}'] = d;
    }
    for (final e in ((j['names'] as Map?) ?? {}).entries) {
      final v = e.value as List;
      String at(int i) => v.length > i ? '${v[i]}' : '';
      names.putIfAbsent('${e.key}', () => (at(0), at(1), at(2), at(3)));
    }
    for (final e in ((j['last'] as Map?) ?? {}).entries) {
      final t = (e.value as num).toInt();
      if ((lastRead['${e.key}'] ?? 0) < t) lastRead['${e.key}'] = t;
    }
    await _save();
    notifyListeners();
  }

  Future<void> _save() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(
          _key,
          jsonEncode({
            'days': {for (final e in days.entries) e.key: e.value.toJson()},
            'names': {for (final e in names.entries) e.key: [e.value.$1, e.value.$2, e.value.$3, e.value.$4]},
            'last': lastRead,
          }));
    } catch (_) {}
  }

  DayStat _today() => days.putIfAbsent(dayKey(DateTime.now()), DayStat.new);

  /// 打開閱讀頁面時呼叫；[media] 表示聽書／影片（只在播放時計時）
  void start(Book b, {bool media = false}) {
    load();
    _tick();
    // 無痕模式：不留閱讀紀錄，也不算進統計
    if (AppStore.instance.getB('incognito')) {
      _timer?.cancel();
      _timer = null;
      _book = null;
      return;
    }
    _book = b.bookUrl;
    _media = media;
    _playing = false;
    _last = DateTime.now();
    _lastInteraction = DateTime.now();
    names[b.bookUrl] = (b.name, b.author, b.coverUrl, b.origin);
    lastRead[b.bookUrl] = DateTime.now().millisecondsSinceEpoch;
    _today().books.putIfAbsent(b.bookUrl, () => 0);
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 15), (_) => _tick());
  }

  void stop() {
    _tick();
    _timer?.cancel();
    _timer = null;
    _book = null;
    _save();
    notifyListeners();
  }

  /// 朗讀、聽書或影片是否正在播放
  void setPlaying(bool v) {
    if (v == _playing) return;
    _tick();
    _playing = v;
    _lastInteraction = DateTime.now();
  }

  void page() {
    _tick();
    _lastInteraction = DateTime.now();
    if (_book != null) _today().pages++;
  }

  void chapter() {
    _tick();
    _lastInteraction = DateTime.now();
    if (_book != null) _today().chapters++;
    _save();
  }

  void _tick() {
    final now = DateTime.now();
    final last = _last;
    _last = now;
    final book = _book;
    if (book == null || last == null) return;
    // iOS 剛啟動時 lifecycleState 可能還是 null（要切過一次背景才有值），當成在前景
    final st = WidgetsBinding.instance.lifecycleState;
    final fg = st == null || st == AppLifecycleState.resumed;
    final counting = _media
        ? _playing
        : _playing || (fg && now.difference(_lastInteraction) < const Duration(minutes: 5));
    if (!counting) return;
    // 手機睡著時計時器不會跑：一次最多算 1 分鐘
    final secs = now.difference(last).inSeconds.clamp(0, 60);
    if (secs == 0) return;
    final d = _today();
    d.seconds += secs;
    d.books[book] = (d.books[book] ?? 0) + secs;
    _save();
  }

  // ───────────────────────── 閱讀紀錄 ─────────────────────────

  /// 閱讀紀錄（和統計分開）：每本書 (網址, 總秒數, 最後閱讀時間)，最近讀的在前
  List<(String, int, int)> history() {
    final total = <String, int>{};
    for (final d in days.values) {
      d.books.forEach((k, v) => total[k] = (total[k] ?? 0) + v);
    }
    final out = [for (final e in lastRead.entries) (e.key, total[e.key] ?? 0, e.value)];
    out.sort((a, b) => b.$3 - a.$3);
    return out;
  }

  /// 從閱讀紀錄拿掉一本書（統計不受影響）
  Future<void> removeHistory(String url) async {
    lastRead.remove(url);
    await _save();
    notifyListeners();
  }

  /// 清空閱讀紀錄（統計不受影響）
  Future<void> clearHistory() async {
    lastRead.clear();
    await _save();
    notifyListeners();
  }

  /// 清除統計（閱讀紀錄保留）
  Future<void> clearStats() async {
    days.clear();
    await _save();
    notifyListeners();
  }

  /// 刪掉一本書的閱讀紀錄（連同它在每天統計裡的時間）
  Future<void> removeBook(String url) async {
    for (final d in days.values) {
      final secs = d.books.remove(url);
      if (secs != null) d.seconds = (d.seconds - secs).clamp(0, 1 << 31);
    }
    days.removeWhere((_, d) => d.seconds == 0 && d.chapters == 0 && d.pages == 0 && d.books.isEmpty);
    names.remove(url);
    lastRead.remove(url);
    await _save();
    notifyListeners();
  }

  /// 全部清除
  Future<void> clearAll() async {
    days.clear();
    names.clear();
    lastRead.clear();
    await _save();
    notifyListeners();
  }

  // ───────────────────────── 統計 ─────────────────────────

  /// 目前連續天數（今天還沒讀的話從昨天算起）
  int get currentStreak {
    var d = DateTime.now();
    if (!(days[dayKey(d)]?.active ?? false)) d = d.subtract(const Duration(days: 1));
    var n = 0;
    while (days[dayKey(d)]?.active ?? false) {
      n++;
      d = d.subtract(const Duration(days: 1));
    }
    return n;
  }

  int get longestStreak {
    final active = days.entries.where((e) => e.value.active).map((e) => DateTime.parse(e.key)).toList()..sort();
    var best = 0, cur = 0;
    DateTime? prev;
    for (final d in active) {
      cur = prev != null && d.difference(prev).inDays == 1 ? cur + 1 : 1;
      if (cur > best) best = cur;
      prev = d;
    }
    return best;
  }

  Iterable<MapEntry<String, DayStat>> year(int y) => days.entries.where((e) => e.key.startsWith('$y-'));
}
