// 訂閱：訂閱源清單 → 分類與文章 → 內文（或直接開網頁）

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../engine/analyze_url.dart';
import '../engine/rss.dart';
import '../models/rss_source.dart';
import '../store.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'browser_page.dart';

class RssPage extends StatelessWidget {
  const RssPage({super.key});

  @override
  Widget build(BuildContext context) {
    final store = AppStore.instance;
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final list = store.rssSources.where((s) => s.enabled).toList();
        return Scaffold(
          appBar: AppBar(title: const Text('訂閱'), actions: [
            IconButton(tooltip: '匯入訂閱源', icon: const Icon(Icons.add), onPressed: () => importRssDialog(context)),
            IconButton(
              tooltip: '管理訂閱源',
              icon: const Icon(Icons.tune),
              onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const RssManagePage())),
            ),
          ]),
          body: list.isEmpty
              ? EmptyHint(
                  icon: Icons.rss_feed,
                  title: store.rssSources.isEmpty ? '還沒有訂閱源' : '訂閱源都停用了',
                  message: '按右上角＋貼上訂閱源網址或 JSON，或在書源網站按「一鍵導入」',
                )
              : GridView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 120),
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: 96, mainAxisExtent: 100, crossAxisSpacing: 8, mainAxisSpacing: 12),
                  itemCount: list.length,
                  itemBuilder: (_, i) {
                    final s = list[i];
                    return InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: () => openRss(context, s),
                      onLongPress: () => _sourceMenu(context, s),
                      child: Column(children: [
                        const SizedBox(height: 6),
                        _RssIcon(source: s, size: 52),
                        const SizedBox(height: 6),
                        Text(s.name, maxLines: 2, textAlign: TextAlign.center, overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12, color: cs.onSurface, height: 1.2)),
                      ]),
                    );
                  },
                ),
        );
      },
    );
  }

  static void _sourceMenu(BuildContext context, RssSource s) {
    showModalBottomSheet<void>(
      context: context,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(title: Text(s.name), subtitle: Text(s.url, maxLines: 1, overflow: TextOverflow.ellipsis)),
          ListTile(
            leading: const Icon(Icons.visibility_off_outlined),
            title: const Text('停用'),
            onTap: () {
              s.enabled = false;
              AppStore.instance.saveRssSources();
              Navigator.pop(c);
            },
          ),
          ListTile(
            leading: const Icon(Icons.delete_outline),
            title: const Text('刪除'),
            onTap: () {
              AppStore.instance.rssSources.remove(s);
              AppStore.instance.saveRssSources();
              Navigator.pop(c);
            },
          ),
        ]),
      ),
    );
  }
}

void openRss(BuildContext context, RssSource s) {
  if (s.singleUrl) {
    Navigator.push(context, MaterialPageRoute(builder: (_) => BrowserPage(url: s.url, title: s.name)));
  } else {
    Navigator.push(context, MaterialPageRoute(builder: (_) => RssArticlesPage(source: s)));
  }
}

class _RssIcon extends StatelessWidget {
  final RssSource source;
  final double size;
  const _RssIcon({required this.source, required this.size});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final fallback = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: cs.primaryContainer, borderRadius: BorderRadius.circular(size * 0.28)),
      child: Text(source.name.characters.first, style: TextStyle(fontSize: size * 0.42, color: cs.onPrimaryContainer, fontWeight: FontWeight.w700)),
    );
    if (!source.icon.startsWith('http')) return fallback;
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.28),
      child: Image.network(source.icon, width: size, height: size, fit: BoxFit.cover, errorBuilder: (_, __, ___) => fallback),
    );
  }
}

/// 匯入訂閱源：網址或 JSON
Future<void> importRssDialog(BuildContext context) async {
  final clip = (await Clipboard.getData('text/plain'))?.text?.trim() ?? '';
  if (!context.mounted) return;
  final ctl = TextEditingController(text: clip.startsWith('http') || clip.startsWith('[') || clip.startsWith('{') ? clip : '');
  final text = await showDialog<String>(
    context: context,
    builder: (d) => AlertDialog(
      title: const Text('匯入訂閱源'),
      content: TextField(
        controller: ctl,
        maxLines: 5,
        minLines: 2,
        decoration: const InputDecoration(hintText: '訂閱源網址，或貼上 JSON'),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(d, ctl.text.trim()), child: const Text('匯入')),
      ],
    ),
  );
  if (text == null || text.isEmpty || !context.mounted) return;
  try {
    final list = await fetchRssSources(text);
    final (a, u) = await AppStore.instance.importRssSources(list);
    if (context.mounted) toast(context, '已匯入 ${list.length} 個訂閱源（新增 $a、更新 $u）');
  } catch (e) {
    if (context.mounted) toast(context, '匯入失敗：${friendlyError(e)}');
  }
}

Future<List<RssSource>> fetchRssSources(String input) async {
  var text = input.trim();
  if (text.startsWith('http://') || text.startsWith('https://')) {
    final res = await http.get(Uri.parse(text), headers: {'User-Agent': AnalyzeUrl.defaultUA}).timeout(const Duration(seconds: 30));
    text = AnalyzeUrl.decodeBytes(res.bodyBytes, 'utf-8');
  }
  final list = RssSource.parseList(text.replaceFirst('﻿', ''));
  if (list.isEmpty) throw const FormatException('沒有找到訂閱源（需要閱讀的訂閱源 JSON）');
  return list;
}

/// 管理：啟用／停用、刪除
class RssManagePage extends StatelessWidget {
  const RssManagePage({super.key});
  @override
  Widget build(BuildContext context) {
    final store = AppStore.instance;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) => Scaffold(
        appBar: AppBar(title: const Text('管理訂閱源')),
        body: store.rssSources.isEmpty
            ? const EmptyHint(icon: Icons.rss_feed, title: '還沒有訂閱源')
            : ListView(children: [
                for (final s in store.rssSources)
                  Dismissible(
                    key: ValueKey('rss-${s.url}'),
                    direction: DismissDirection.endToStart,
                    background: Container(
                      color: Theme.of(context).colorScheme.error,
                      alignment: Alignment.centerRight,
                      padding: const EdgeInsets.only(right: 20),
                      child: const Icon(Icons.delete_outline, color: Colors.white),
                    ),
                    onDismissed: (_) {
                      store.rssSources.remove(s);
                      store.saveRssSources();
                    },
                    child: SwitchListTile(
                      secondary: _RssIcon(source: s, size: 36),
                      title: Text(s.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text([if (s.group.isNotEmpty) s.group, s.url].join('・'), maxLines: 1, overflow: TextOverflow.ellipsis),
                      value: s.enabled,
                      onChanged: (v) {
                        s.enabled = v;
                        store.saveRssSources();
                      },
                    ),
                  ),
              ]),
      ),
    );
  }
}

/// 文章列表：上方分類分頁
class RssArticlesPage extends StatefulWidget {
  final RssSource source;
  const RssArticlesPage({super.key, required this.source});
  @override
  State<RssArticlesPage> createState() => _RssArticlesPageState();
}

class _RssArticlesPageState extends State<RssArticlesPage> {
  List<(String, String)>? _sorts;
  String? _error;

  @override
  void initState() {
    super.initState();
    RssEngine(widget.source).sorts().then((v) {
      if (mounted) setState(() => _sorts = v);
    }, onError: (Object e) {
      if (mounted) setState(() => _error = friendlyError(e));
    });
  }

  @override
  Widget build(BuildContext context) {
    final sorts = _sorts;
    if (sorts == null) {
      return Scaffold(
        appBar: AppBar(title: Text(widget.source.name)),
        body: Center(child: _error != null ? Text(_error!) : const CircularProgressIndicator()),
      );
    }
    return DefaultTabController(
      length: sorts.length,
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.source.name),
          bottom: sorts.length < 2
              ? null
              : TabBar(isScrollable: true, tabAlignment: TabAlignment.start, tabs: [for (final s in sorts) Tab(text: s.$1)]),
        ),
        body: TabBarView(children: [for (final s in sorts) _ArticleList(source: widget.source, url: s.$2)]),
      ),
    );
  }
}

class _ArticleList extends StatefulWidget {
  final RssSource source;
  final String url;
  const _ArticleList({required this.source, required this.url});
  @override
  State<_ArticleList> createState() => _ArticleListState();
}

class _ArticleListState extends State<_ArticleList> with AutomaticKeepAliveClientMixin {
  final _items = <RssArticle>[];
  String? _next;
  int _page = 1;
  bool _loading = false, _end = false;
  String? _error;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool refresh = false}) async {
    if (_loading) return;
    if (refresh) {
      _items.clear();
      _page = 1;
      _next = null;
      _end = false;
    }
    if (_end) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final (list, next) = await RssEngine(widget.source).articles(_next ?? widget.url, page: _page);
      final fresh = list.where((a) => !_items.any((b) => b.link == a.link && b.title == a.title)).toList();
      _items.addAll(fresh);
      _page++;
      _next = next;
      if (next == null || fresh.isEmpty) _end = true;
    } catch (e) {
      _error = friendlyError(e);
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _open(RssArticle a) async {
    final s = widget.source;
    if (s.ruleContent.trim().isEmpty) {
      if (a.link.isEmpty) return;
      await Navigator.push(context, MaterialPageRoute(builder: (_) => BrowserPage(url: a.link, title: a.title)));
      return;
    }
    showDialog<void>(context: context, barrierDismissible: false, builder: (_) => const Center(child: CircularProgressIndicator()));
    String? html;
    Object? err;
    try {
      html = await RssEngine(s).content(a);
    } catch (e) {
      err = e;
    }
    if (!mounted) return;
    Navigator.pop(context);
    if (err != null) {
      toast(context, '載入失敗：${friendlyError(err)}');
      return;
    }
    final page = '<html><head><meta name="viewport" content="width=device-width,initial-scale=1">'
        '<style>body{font:17px/1.7 -apple-system,sans-serif;padding:16px;margin:0;word-break:break-word}'
        'img,video{max-width:100%;height:auto}h1{font-size:22px;line-height:1.4}</style></head>'
        '<body><h1>${_esc(a.title)}</h1>${html ?? ''}</body></html>';
    await Navigator.push(context, MaterialPageRoute(builder: (_) => BrowserPage(url: a.link, title: a.title, html: page, baseUrl: a.link)));
  }

  static String _esc(String s) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final cs = Theme.of(context).colorScheme;
    if (_items.isEmpty) {
      if (_loading) return const Center(child: CircularProgressIndicator());
      return EmptyHint(
        icon: _error != null ? Icons.cloud_off : Icons.inbox_outlined,
        title: _error != null ? '載入失敗' : '沒有文章',
        message: _error,
        action: TextButton(onPressed: () => _load(refresh: true), child: const Text('重試')),
      );
    }
    return RefreshIndicator(
      onRefresh: () => _load(refresh: true),
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) {
          if (n.metrics.pixels > n.metrics.maxScrollExtent - 400) _load();
          return false;
        },
        child: ListView.separated(
          padding: const EdgeInsets.only(bottom: 32),
          itemCount: _items.length + 1,
          separatorBuilder: (_, __) => const Divider(height: 1, indent: 16),
          itemBuilder: (_, i) {
            if (i == _items.length) {
              return Padding(
                padding: const EdgeInsets.all(16),
                child: Center(
                  child: _loading
                      ? const CircularProgressIndicator()
                      : Text(_error ?? (_end ? '沒有更多了' : ''), style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12)),
                ),
              );
            }
            final a = _items[i];
            return InkWell(
              onTap: () => _open(a),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(a.title, maxLines: 2, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600, height: 1.35)),
                      if (a.description.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(a.description, maxLines: 2, overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant, height: 1.4)),
                      ],
                      if (a.pubDate.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(a.pubDate, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
                      ],
                    ]),
                  ),
                  if (a.image.startsWith('http')) ...[
                    const SizedBox(width: 12),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.network(a.image, width: 96, height: 72, fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => const SizedBox(width: 96, height: 72)),
                    ),
                  ],
                ]),
              ),
            );
          },
        ),
      ),
    );
  }
}
