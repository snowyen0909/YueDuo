import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'engine/analyze_url.dart';
import 'engine/cookie_store.dart';
import 'engine/kv_store.dart';
import 'models/book.dart';
import 'models/book_source.dart';

/// 全域狀態：書源與書架，存在 SharedPreferences。
class AppStore extends ChangeNotifier {
  AppStore._();
  static final instance = AppStore._();

  List<BookSource> sources = [];
  List<Book> shelf = [];
  double fontSize = 19;

  Future<void> load() async {
    await CookieStore.instance.load();
    await KvStore.instance.load();
    final p = await SharedPreferences.getInstance();
    try {
      sources = BookSource.parseList(p.getString('sources') ?? '[]');
    } catch (_) {}
    try {
      final list = jsonDecode(p.getString('shelf') ?? '[]') as List;
      shelf = list.map((e) => Book.fromJson(Map<String, dynamic>.from(e))).toList();
    } catch (_) {}
    fontSize = p.getDouble('fontSize') ?? 19;
    notifyListeners();
  }

  Future<void> saveSources() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('sources', jsonEncode(sources.map((s) => s.toJson()).toList()));
    notifyListeners();
  }

  Future<void> saveShelf() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('shelf', jsonEncode(shelf.map((b) => b.toJson()).toList()));
    notifyListeners();
  }

  Future<void> setFontSize(double v) async {
    fontSize = v;
    final p = await SharedPreferences.getInstance();
    await p.setDouble('fontSize', v);
    notifyListeners();
  }

  BookSource? sourceOf(String url) {
    for (final s in sources) {
      if (s.url == url) return s;
    }
    return null;
  }

  /// 匯入書源：可以是 JSON 文字，也可以是網址。回傳新增/更新的數量。
  Future<int> importSources(String input) async {
    var text = input.trim();
    if (text.startsWith('http://') || text.startsWith('https://')) {
      final res = await http
          .get(Uri.parse(text), headers: {'User-Agent': AnalyzeUrl.defaultUA})
          .timeout(const Duration(seconds: 30));
      text = utf8.decode(res.bodyBytes, allowMalformed: true);
    }
    final list = BookSource.parseList(text);
    for (final s in list) {
      final i = sources.indexWhere((e) => e.url == s.url);
      if (i >= 0) {
        sources[i] = s;
      } else {
        sources.add(s);
      }
    }
    await saveSources();
    return list.length;
  }

  bool inShelf(Book b) => shelf.any((e) => e.bookUrl == b.bookUrl);

  Future<void> addToShelf(Book b) async {
    if (!inShelf(b)) shelf.insert(0, b);
    await saveShelf();
  }

  Future<void> removeFromShelf(Book b) async {
    shelf.removeWhere((e) => e.bookUrl == b.bookUrl);
    await saveShelf();
  }
}
