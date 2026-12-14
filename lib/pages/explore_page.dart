import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../engine/kv_store.dart';
import '../engine/web_book.dart';
import '../models/book.dart';
import '../models/book_source.dart';
import '../store.dart';
import '../ui/app_host.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'book_detail_page.dart';
import 'search_page.dart';

/// 發現頁：選書源 → 工具列（下拉選單 / 輸入框 / 按鈕）＋分類 → 書單（往下捲自動載入下一頁）。
class ExplorePage extends StatefulWidget {
  const ExplorePage({super.key});

  @override
  State<ExplorePage> createState() => _ExplorePageState();
}

class _ExplorePageState extends State<ExplorePage> {
  BookSource? _source;
  List<ExploreKind> _kinds = [];
  ExploreKind? _kind;
  Map<String, dynamic> _info = {};
  final _books = <Book>[];
  int _page = 1;
  bool _loadingKinds = false;
  bool _loadingBooks = false;
  bool _end = false;
  bool _allCategories = false;
  String? _error;
  int _req = 0;

  List<BookSource> get _sources =>
      AppStore.instance.sources.where((s) => s.enabled && s.enabledExplore && s.exploreUrl.isNotEmpty).toList();

  @override
  void initState() {
    super.initState();
    exploreRefresh.addListener(_onRefreshRequest);
    final last = KvStore.instance.get('exploreSource');
    final list = _sources;
    final s = list.where((x) => x.url == last).firstOrNull ?? list.firstOrNull;
    if (s != null) _selectSource(s);
  }

  @override
  void dispose() {
    exploreRefresh.removeListener(_onRefreshRequest);
    super.dispose();
  }

  void _onRefreshRequest() {
    if (_source != null && exploreRefresh.value.$1 == _source!.url) _loadKinds(keepSelection: true);
  }

  Future<void> _selectSource(BookSource s) async {
    KvStore.instance.put('exploreSource', s.url);
    try {
      _info = Map<String, dynamic>.from(jsonDecode(KvStore.instance.get('exploreInfo_${s.url}') ?? '{}'));
    } catch (_) {
      _info = {};
    }
    setState(() {
      _source = s;
      _kinds = [];
      _kind = null;
      _books.clear();
    });
    await _loadKinds();
  }

  Future<void> _loadKinds({bool keepSelection = false}) async {
    final s = _source;
    if (s == null) return;
    final id = ++_req;
    final keep = keepSelection ? _kind?.title : null;
    setState(() {
      _loadingKinds = true;
      _error = null;
    });
    try {
      final kinds = await WebBook(s).exploreKinds();
      if (id != _req || !mounted) return;
      for (final k in kinds) {
        if (k.type == 'select' || k.type == 'text') _info.putIfAbsent(k.title, () => k.defaultValue);
      }
      final links = kinds.where(_isCategory).toList();
      setState(() {
        _kinds = kinds;
        _loadingKinds = false;
      });
      final pick = links.where((k) => k.title == keep).firstOrNull ?? links.firstOrNull;
      if (pick != null) {
        _selectKind(pick);
      } else {
        setState(() => _books.clear());
      }
    } catch (e) {
      if (id == _req && mounted) {
        setState(() {
          _error = friendlyError(e);
          _loadingKinds = false;
        });
      }
    }
  }

  static bool _isCategory(ExploreKind k) => k.isLink && k.url.trim().isNotEmpty && !k.isScriptLink;

  void _selectKind(ExploreKind k) {
    _req++;
    setState(() {
      _kind = k;
      _books.clear();
      _page = 1;
      _end = false;
      _error = null;
      _loadingBooks = false;
    });
    _loadMore();
  }

  Future<void> _loadMore() async {
    final s = _source, k = _kind;
    if (s == null || k == null || _loadingBooks || _end) return;
    final id = _req;
    setState(() => _loadingBooks = true);
    try {
      final list = await WebBook(s).explore(k.url, page: _page);
      if (id != _req || !mounted) return;
      final known = _books.map((b) => b.bookUrl).toSet();
      final fresh = list.where((b) => !known.contains(b.bookUrl)).toList();
      setState(() {
        _books.addAll(fresh);
        _page++;
        _end = fresh.isEmpty || !k.url.contains('page');
        _loadingBooks = false;
      });
    } catch (e) {
      if (id == _req && mounted) {
        setState(() {
          _error = friendlyError(e);
          _loadingBooks = false;
        });
      }
    }
  }

  /// 執行按鈕 / 選單 / 文字框 / {{js}} 連結的動作
  Future<void> _run(String action) async {
    final s = _source;
    if (s == null || action.trim().isEmpty) return;
    KvStore.instance.put('exploreInfo_${s.url}', jsonEncode(_info));
    try {
      await WebBook(s).exploreAction(action, Map.of(_info));
    } catch (e) {
      if (mounted) toast(context, '執行失敗：${friendlyError(e)}');
    }
  }

  // ───────────────────────── 畫面 ─────────────────────────

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AppStore.instance,
      builder: (context, _) {
        final sources = _sources;
        if (_source != null && !sources.any((s) => s.url == _source!.url)) {
          _source = null;
          if (sources.isNotEmpty) scheduleMicrotask(() => _selectSource(sources.first));
        }
        final cs = Theme.of(context).colorScheme;
        return Scaffold(
          body: sources.isEmpty
              ? const SafeArea(
                  child: EmptyHint(
                    icon: Icons.explore_off_outlined,
                    title: '沒有可用的發現頁',
                    message: '匯入含有「發現」(exploreUrl) 的書源後，這裡會出現分類書單。',
                  ),
                )
              : NotificationListener<ScrollNotification>(
                  onNotification: (n) {
                    if (n.metrics.pixels > n.metrics.maxScrollExtent - 500) _loadMore();
                    return false;
                  },
                  child: RefreshIndicator(
                    onRefresh: () => _loadKinds(keepSelection: true),
                    child: CustomScrollView(slivers: [
                      SliverAppBar(
                        floating: true,
                        toolbarHeight: 64,
                        title: Text('發現', style: Theme.of(context).textTheme.headlineSmall),
                        actions: [
                          IconButton(
                            tooltip: '切換版面',
                            icon: Icon(AppStore.instance.getS('exploreLayout') == 'list' ? Icons.grid_view_outlined : Icons.view_agenda_outlined),
                            onPressed: () => AppStore.instance
                                .set('exploreLayout', AppStore.instance.getS('exploreLayout') == 'list' ? 'grid' : 'list'),
                          ),
                          IconButton(
                            icon: const Icon(Icons.search),
                            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SearchPage())),
                          ),
                        ],
                        bottom: PreferredSize(
                          preferredSize: const Size.fromHeight(56),
                          child: _SourcePicker(sources: sources, current: _source, onPick: _selectSource, loading: _loadingKinds),
                        ),
                      ),
                      ..._controls(cs),
                      ..._categories(cs),
                      ..._bookGrid(cs),
                    ]),
                  ),
                ),
        );
      },
    );
  }

  /// 工具列：下拉選單、輸入框、按鈕、{{js}} 連結、分隔標題
  List<Widget> _controls(ColorScheme cs) {
    final items = _kinds.where((k) => !_isCategory(k) && k.title.trim() != '--' && k.title.trim().isNotEmpty).toList();
    if (items.isEmpty) return const [];
    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: LayoutBuilder(builder: (context, c) {
                const gap = 8.0;
                double widthOf(ExploreKind k, double natural) {
                  if (k.basis <= 0) return natural;
                  final cols = (1 / k.basis).floor().clamp(1, 4);
                  return (c.maxWidth - gap * (cols - 1)) / cols;
                }

                return Wrap(spacing: gap, runSpacing: gap, children: [
                  for (final k in items) SizedBox(width: widthOf(k, k.type == 'button' || k.isScriptLink ? (c.maxWidth - gap) / 2 : c.maxWidth), child: _control(k, cs)),
                ]);
              }),
            ),
          ),
        ),
      ),
    ];
  }

  Widget _control(ExploreKind k, ColorScheme cs) {
    final label = k.viewName.isNotEmpty ? k.viewName : k.title;
    switch (k.type) {
      case 'select':
        final value = '${_info[k.title] ?? k.defaultValue}';
        final options = {...k.chars, if (value.isNotEmpty) value}.toList();
        return _Field(
          label: k.title,
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              value: options.contains(value) ? value : null,
              isExpanded: true,
              isDense: true,
              hint: Text(label),
              borderRadius: BorderRadius.circular(12),
              items: [for (final o in options) DropdownMenuItem(value: o, child: Text(o, overflow: TextOverflow.ellipsis))],
              onChanged: (v) {
                if (v == null) return;
                setState(() => _info[k.title] = v);
                _run(k.action);
              },
            ),
          ),
        );
      case 'text':
        return TextField(
          controller: TextEditingController(text: '${_info[k.title] ?? ''}'),
          textInputAction: TextInputAction.done,
          decoration: InputDecoration(hintText: label, isDense: true, prefixIcon: const Icon(Icons.edit_outlined, size: 18)),
          onChanged: (v) => _info[k.title] = v,
          onSubmitted: (v) {
            _info[k.title] = v;
            _run(k.action);
          },
        );
      case 'button':
      case 'toggle':
        return FilledButton(
          style: neutralButton(cs, height: 42),
          onPressed: () => _run(k.action),
          child: Text(k.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        );
      default:
        if (k.isScriptLink) {
          return OutlinedButton.icon(
            style: OutlinedButton.styleFrom(minimumSize: const Size(0, 42), padding: const EdgeInsets.symmetric(horizontal: 8)),
            icon: const Icon(Icons.open_in_new, size: 16),
            label: Text(k.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            onPressed: () => _run(k.url),
          );
        }
        // 沒有網址的項目當作小標題
        return Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(k.title, style: TextStyle(fontWeight: FontWeight.w700, color: cs.primary)),
        );
    }
  }

  /// 分類（可點選的書單連結）
  List<Widget> _categories(ColorScheme cs) {
    final cats = _kinds.where(_isCategory).toList();
    if (cats.isEmpty) return const [];
    const limit = 18;
    final shown = _allCategories || cats.length <= limit ? cats : cats.take(limit).toList();
    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: Wrap(spacing: 8, runSpacing: 8, children: [
            for (final k in shown)
              ChoiceChip(
                label: Text(k.title),
                selected: _kind?.title == k.title && _kind?.url == k.url,
                showCheckmark: false,
                visualDensity: VisualDensity.compact,
                onSelected: (_) => _selectKind(k),
              ),
            if (cats.length > limit)
              ActionChip(
                avatar: Icon(_allCategories ? Icons.expand_less : Icons.expand_more, size: 18),
                label: Text(_allCategories ? '收起' : '全部 ${cats.length} 個'),
                visualDensity: VisualDensity.compact,
                onPressed: () => setState(() => _allCategories = !_allCategories),
              ),
          ]),
        ),
      ),
    ];
  }

  List<Widget> _bookGrid(ColorScheme cs) {
    if (_error != null && _books.isEmpty) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: EmptyHint(
            icon: Icons.cloud_off,
            title: '載入失敗',
            message: _error,
            action: OutlinedButton(onPressed: () => _kind != null ? _selectKind(_kind!) : _loadKinds(), child: const Text('重試')),
          ),
        ),
      ];
    }
    if (_books.isEmpty) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: _loadingBooks || _loadingKinds
              ? const Center(child: CircularProgressIndicator())
              : EmptyHint(
                  icon: Icons.inbox_outlined,
                  title: _kind == null ? '選一個分類開始' : '這個分類沒有內容',
                  message: _kind == null && _kinds.isNotEmpty ? '有些書源需要先登入或在上方設定後才有書單。' : null,
                ),
        ),
      ];
    }
    return [
      if (_kind != null)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
            child: Text(_kind!.title, style: Theme.of(context).textTheme.titleMedium),
          ),
        ),
      if (AppStore.instance.getS('exploreLayout') == 'list')
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          sliver: SliverList.separated(
            itemCount: _books.length,
            separatorBuilder: (_, __) => const SizedBox(height: 10),
            itemBuilder: (_, i) {
              final b = _books[i];
              final kinds = b.kind.split(RegExp(r'[,，\s]+')).where((k) => k.isNotEmpty).take(3);
              return Card(
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => BookDetailPage(book: b))),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      BookCover(book: b, width: 70),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(b.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.titleMedium),
                          const SizedBox(height: 3),
                          Text(b.author, maxLines: 1, style: TextStyle(fontSize: 12.5, color: cs.primary, fontWeight: FontWeight.w600)),
                          if (kinds.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            Wrap(spacing: 4, runSpacing: 4, children: kinds.map((k) => Tag(k)).toList()),
                          ],
                          if (b.intro.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            Text(b.intro.replaceAll(RegExp(r'\s+'), ' '),
                                maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, height: 1.45, color: cs.onSurfaceVariant)),
                          ],
                        ]),
                      ),
                    ]),
                  ),
                ),
              );
            },
          ),
        )
      else
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
        sliver: SliverGrid(
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 116,
            mainAxisSpacing: 18,
            crossAxisSpacing: 14,
            childAspectRatio: 0.5,
          ),
          delegate: SliverChildBuilderDelegate(
            (_, i) {
              final b = _books[i];
              return GestureDetector(
                onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => BookDetailPage(book: b))),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  LayoutBuilder(builder: (_, c) => BookCover(book: b, width: c.maxWidth)),
                  const SizedBox(height: 8),
                  Text(b.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, height: 1.3)),
                  const SizedBox(height: 2),
                  Text(b.author, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
                ]),
              );
            },
            childCount: _books.length,
          ),
        ),
      ),
      if (!_end)
        const SliverToBoxAdapter(
          child: Padding(padding: EdgeInsets.only(bottom: 32), child: Center(child: CircularProgressIndicator(strokeWidth: 2))),
        ),
      SliverToBoxAdapter(child: SizedBox(height: MediaQuery.of(context).padding.bottom + 16)),
    ];
  }
}

/// 有標題的小欄位（給下拉選單用）
class _Field extends StatelessWidget {
  final String label;
  final Widget child;
  const _Field({required this.label, required this.child});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
      decoration: BoxDecoration(color: cs.surfaceContainerHigh, borderRadius: BorderRadius.circular(12)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Text(label, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
        child,
      ]),
    );
  }
}

class _SourcePicker extends StatelessWidget {
  final List<BookSource> sources;
  final BookSource? current;
  final ValueChanged<BookSource> onPick;
  final bool loading;
  const _SourcePicker({required this.sources, required this.current, required this.onPick, required this.loading});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Material(
        color: cs.surfaceContainer,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () async {
            final s = await showModalBottomSheet<BookSource>(
              context: context,
              isScrollControlled: true,
              builder: (c) => SizedBox(
                height: MediaQuery.of(context).size.height * 0.6,
                child: ListView(children: [
                  for (final s in sources)
                    ListTile(
                      leading: Icon(s.url == current?.url ? Icons.radio_button_checked : Icons.radio_button_off, color: cs.primary),
                      title: Text(s.name),
                      subtitle: s.group.isEmpty ? null : Text(s.group, maxLines: 1, overflow: TextOverflow.ellipsis),
                      onTap: () => Navigator.pop(c, s),
                    ),
                ]),
              ),
            );
            if (s != null) onPick(s);
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(children: [
              Icon(Icons.hub_outlined, size: 20, color: cs.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(current?.name ?? '選擇書源',
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
              if (loading) const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
              const SizedBox(width: 8),
              Text('${sources.length} 個書源', style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12)),
              const Icon(Icons.expand_more),
            ]),
          ),
        ),
      ),
    );
  }
}
