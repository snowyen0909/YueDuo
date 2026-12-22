// 一鍵導入：書源網站的「一鍵導入」會打開 yuedu:// 或 legado:// 連結，
// 這裡接到後下載內容、先顯示要導入哪些書源／訂閱源，使用者按確定才導入。
//
//   yuedu://booksource/importonline?src=<網址>
//   yuedu://rsssource/importonline?src=<網址>
//   legado://import/bookSource?src=<網址>   legado://import/rssSource?src=   legado://import/auto?src=

import 'dart:async';
import 'dart:convert';

import 'package:app_links/app_links.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../aidoku/aidoku_manager.dart';
import '../engine/analyze_url.dart';
import '../pages/aidoku_page.dart' show AidokuSourcesPage;
import '../models/book_source.dart';
import '../models/rss_source.dart';
import '../store.dart';
import '../ui/theme.dart';
import 'debug_log.dart';

/// 從連結判斷要導入的類型與內容網址；不是導入連結回傳 null
(String, String)? parseImportLink(Uri uri) {
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'yuedu' && scheme != 'legado' && scheme != 'yueduo') return null;
  final src = uri.queryParameters['src'];
  if (src == null || src.isEmpty) return null;
  final where = '${uri.host}${uri.path}'.toLowerCase();
  final kind = where.contains('rss')
      ? 'rss'
      : where.contains('booksource')
          ? 'book'
          : 'auto';
  return (kind, src);
}

class DeepLinks {
  static StreamSubscription<Uri>? _sub;
  static String? _last;
  static DateTime _lastAt = DateTime(0);

  static void init(GlobalKey<NavigatorState> nav) {
    _nav = nav;
    try {
      _sub ??= AppLinks().uriLinkStream.listen((uri) {
        // 同一個連結短時間內只處理一次（啟動時可能收到兩次）
        final s = uri.toString();
        if (s == _last && DateTime.now().difference(_lastAt) < const Duration(seconds: 3)) return;
        _last = s;
        _lastAt = DateTime.now();
        DebugLog.add('連結', s);
        // 冷啟動時 app_links 可能比 Navigator 更早送出第一個連結。
        if (nav.currentContext == null) {
          WidgetsBinding.instance.addPostFrameCallback((_) => handleFromWeb(s));
        } else {
          handleFromWeb(s);
        }
      }, onError: (_) {});
    } catch (e) {
      DebugLog.add('連結', '無法監聽：$e');
    }
  }

  /// 正在處理的（瀏覽器裡點到的連結也交給這裡）
  static GlobalKey<NavigatorState>? _nav;

  /// 從 App 內的網頁點到的匯入連結
  static void handleFromWeb(String url) {
    final ctx = _nav?.currentContext;
    final uri = Uri.tryParse(url);
    if (ctx != null && ctx.mounted && uri != null) handle(ctx, uri);
  }

  static Future<void> handle(BuildContext context, Uri uri) async {
    if (uri.scheme.toLowerCase() == 'aidoku') return _aidoku(context, uri);
    final link = parseImportLink(uri);
    if (link == null) return;
    final (kind, src) = link;
    showDialog<void>(context: context, barrierDismissible: false, builder: (_) => const Center(child: CircularProgressIndicator()));
    String text;
    try {
      text = await _download(src);
    } catch (e) {
      if (context.mounted) {
        Navigator.pop(context);
        toastOn(context, '下載失敗：${friendlyError(e)}');
      }
      return;
    }
    if (!context.mounted) return;
    Navigator.pop(context);
    List<BookSource> books = const [];
    List<RssSource> rss = const [];
    try {
      if (kind != 'rss') books = BookSource.parseList(text);
      if (kind != 'book') rss = RssSource.parseList(text);
    } catch (_) {}
    if (books.isEmpty && rss.isEmpty) {
      toastOn(context, '這個連結裡沒有找到書源或訂閱源');
      return;
    }
    final ok = await showImportPreview(context, books, rss);
    if (ok != true || !context.mounted) return;
    try {
      if (books.isNotEmpty) await AppStore.instance.importSourceText(text);
      if (rss.isNotEmpty) await AppStore.instance.importRssSources(rss);
      if (context.mounted) {
        toastOn(context, [
          if (books.isNotEmpty) '已導入 ${books.length} 個書源',
          if (rss.isNotEmpty) '已導入 ${rss.length} 個訂閱源',
        ].join('，'));
      }
    } catch (e) {
      if (context.mounted) toastOn(context, '導入失敗：${friendlyError(e)}');
    }
  }

  /// Aidoku 的「Add Repository」：aidoku://addSourceList?url=<書源清單網址>
  /// 先讀清單給使用者看有幾個書源，確定後加入，打開可安裝的書源列表。
  static Future<void> _aidoku(BuildContext context, Uri uri) async {
    final action = '${uri.host}${uri.path}'.toLowerCase();
    final url = uri.queryParameters['url'] ?? '';
    if (!action.contains('addsourcelist') || !url.startsWith('http')) {
      toastOn(context, '看不懂這個 Aidoku 連結');
      return;
    }
    final mgr = AidokuManager.instance;
    showDialog<void>(context: context, barrierDismissible: false, builder: (_) => const Center(child: CircularProgressIndicator()));
    AidokuRepo repo;
    try {
      repo = await mgr.fetchRepo(url);
    } catch (e) {
      if (context.mounted) {
        Navigator.pop(context);
        toastOn(context, '讀取書源清單失敗：${friendlyError(e)}');
      }
      return;
    }
    if (!context.mounted) return;
    Navigator.pop(context);
    final already = mgr.repos.contains(repo.url);
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('加入 Aidoku 書源清單'),
        content: Text('${repo.name}\n${repo.url}\n\n裡面有 ${repo.sources.length} 個書源。${already ? '\n（這個清單已經加過了）' : '加入後就能在「Aidoku 書源」裡挑選安裝。'}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: Text(already ? '打開清單' : '加入')),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    if (!already) mgr.setRepos([...mgr.repos, repo.url]);
    toastOn(context, already ? '已打開 Aidoku 書源' : '已加入「${repo.name}」');
    Navigator.push(context, MaterialPageRoute(builder: (_) => const AidokuSourcesPage(initialTab: 1)));
  }

  static Future<String> _download(String src) async {
    if (src.trim().startsWith('[') || src.trim().startsWith('{')) return src;
    final res = await http.get(Uri.parse(src), headers: {'User-Agent': AnalyzeUrl.defaultUA}).timeout(const Duration(seconds: 30));
    if (res.statusCode >= 400) throw Exception('HTTP ${res.statusCode}');
    return utf8.decode(res.bodyBytes, allowMalformed: true).replaceFirst('﻿', '');
  }
}

void toastOn(BuildContext context, String msg) =>
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 3)));

/// 導入前的確認：列出名稱、分組，標出新的或會更新的
Future<bool?> showImportPreview(BuildContext context, List<BookSource> books, List<RssSource> rss) {
  final store = AppStore.instance;
  final rows = <(String, String, bool, bool)>[
    for (final b in books) (b.name, b.group.isEmpty ? b.url : b.group, store.sources.any((s) => s.url == b.url), false),
    for (final r in rss) (r.name, r.group.isEmpty ? r.url : r.group, store.rssSources.any((s) => s.url == r.url), true),
  ];
  final updates = rows.where((r) => r.$3).length;
  return showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (c) {
      final cs = Theme.of(c).colorScheme;
      return SizedBox(
        height: MediaQuery.of(c).size.height * (rows.length > 4 ? 0.7 : 0.45),
        child: Column(children: [
          ListTile(
            title: Text(
              [if (books.isNotEmpty) '${books.length} 個書源', if (rss.isNotEmpty) '${rss.length} 個訂閱源'].join('、'),
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
            ),
            subtitle: Text(updates == 0 ? '全部都是新的' : '其中 $updates 個已經有了，會更新成這個版本'),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView.builder(
              itemCount: rows.length,
              itemBuilder: (_, i) {
                final (name, sub, exists, isRss) = rows[i];
                return ListTile(
                  dense: true,
                  leading: Icon(isRss ? Icons.rss_feed : Icons.menu_book_outlined, size: 20),
                  title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: Text(exists ? '更新' : '新增', style: TextStyle(color: exists ? cs.onSurfaceVariant : cs.primary)),
                );
              },
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Row(children: [
                Expanded(child: OutlinedButton(onPressed: () => Navigator.pop(c, false), child: const Text('取消'))),
                const SizedBox(width: 12),
                Expanded(child: FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('導入'))),
              ]),
            ),
          ),
        ]),
      );
    },
  );
}
