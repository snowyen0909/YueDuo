// 書籤：每本書可以有很多個，記章節與章內位置，加上一小段文字方便辨認。

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class Bookmark {
  final int id;
  final String bookUrl;
  final String bookName;
  final int chapter;
  final String chapterTitle;
  final int pos;
  final String text;
  final int time;
  const Bookmark({
    required this.id,
    required this.bookUrl,
    required this.bookName,
    required this.chapter,
    required this.chapterTitle,
    required this.pos,
    required this.text,
    required this.time,
  });

  Map<String, dynamic> toJson() =>
      {'id': id, 'b': bookUrl, 'n': bookName, 'c': chapter, 'ct': chapterTitle, 'p': pos, 't': text, 'at': time};
  factory Bookmark.fromJson(Map m) => Bookmark(
        id: (m['id'] as num?)?.toInt() ?? 0,
        bookUrl: '${m['b'] ?? ''}',
        bookName: '${m['n'] ?? ''}',
        chapter: (m['c'] as num?)?.toInt() ?? 0,
        chapterTitle: '${m['ct'] ?? ''}',
        pos: (m['p'] as num?)?.toInt() ?? 0,
        text: '${m['t'] ?? ''}',
        time: (m['at'] as num?)?.toInt() ?? 0,
      );
}

class Bookmarks extends ChangeNotifier {
  Bookmarks._();
  static final instance = Bookmarks._();

  static const _key = 'bookmarks';
  List<Bookmark> all = [];
  bool _loaded = false;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final p = await SharedPreferences.getInstance();
      all = ((jsonDecode(p.getString(_key) ?? '[]') as List).whereType<Map>()).map(Bookmark.fromJson).toList();
    } catch (_) {}
    notifyListeners();
  }

  Future<void> save() => _save();

  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_key, jsonEncode(all.map((e) => e.toJson()).toList()));
    notifyListeners();
  }

  /// 一本書的書籤，依章節與位置排序
  List<Bookmark> of(String bookUrl) =>
      all.where((b) => b.bookUrl == bookUrl).toList()..sort((a, b) => a.chapter != b.chapter ? a.chapter - b.chapter : a.pos - b.pos);

  /// 這個範圍（章節內 [from, to)）裡的書籤
  Bookmark? inRange(String bookUrl, int chapter, int from, int to) =>
      all.where((b) => b.bookUrl == bookUrl && b.chapter == chapter && b.pos >= from && b.pos < to).firstOrNull;

  Future<Bookmark> add(String bookUrl, String bookName, int chapter, String chapterTitle, int pos, String text) async {
    final t = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    final b = Bookmark(
      id: DateTime.now().microsecondsSinceEpoch,
      bookUrl: bookUrl,
      bookName: bookName,
      chapter: chapter,
      chapterTitle: chapterTitle,
      pos: pos,
      text: t.length > 80 ? '${t.substring(0, 80)}…' : t,
      time: DateTime.now().millisecondsSinceEpoch,
    );
    all.add(b);
    await _save();
    return b;
  }

  Future<void> remove(Bookmark b) async {
    all.removeWhere((e) => e.id == b.id);
    await _save();
  }

  Future<void> removeBook(String bookUrl) async {
    all.removeWhere((e) => e.bookUrl == bookUrl);
    await _save();
  }
}
