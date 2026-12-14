import 'package:flutter/material.dart';

import '../engine/web_book.dart';
import '../models/book.dart';
import '../models/book_source.dart';
import '../store.dart';
import '../ui/widgets.dart';
import 'book_detail_page.dart';
import 'search_page.dart';

/// 發現頁：選書源 → 選分類 → 書單（往下捲自動載入下一頁）。
class ExplorePage extends StatefulWidget {
  const ExplorePage({super.key});

  @override
  State<ExplorePage> createState() => _ExplorePageState();
}

class _ExplorePageState extends State<ExplorePage> {
  BookSource? _source;
  List<ExploreKind> _kinds = [];
  ExploreKind? _kind;
  final _books = <Book>[];
  int _page = 1;
  bool _loading = false;
  bool _end = false;
  String? _error;
  int _req = 0;

  List<BookSource> get _sources =>
      AppStore.instance.sources.where((s) => s.enabled && s.enabledExplore && s.exploreUrl.isNotEmpty).toList();

  Future<void> _selectSource(BookSource s) async {
    final id = ++_req;
    setState(() {
      _source = s;
      _kinds = [];
      _kind = null;
      _books.clear();
      _error = null;
      _loading = true;
    });
    try {
      final kinds = (await WebBook(s).exploreKinds()).where((k) => k.url.isNotEmpty).toList();
      if (id != _req || !mounted) return;
      setState(() {
        _kinds = kinds;
        _loading = false;
      });
      if (kinds.isNotEmpty) _selectKind(kinds.first);
    } catch (e) {
      if (id == _req && mounted) {
        setState(() {
          _error = '$e';
          _loading = false;
        });
      }
    }
  }

  void _selectKind(ExploreKind k) {
    _req++;
    setState(() {
      _kind = k;
      _books.clear();
      _page = 1;
      _end = false;
      _error = null;
    });
    _loadMore();
  }

  Future<void> _loadMore() async {
    final s = _source, k = _kind;
    if (s == null || k == null || _loading || _end) return;
    final id = _req;
    setState(() => _loading = true);
    try {
      final list = await WebBook(s).explore(k.url, page: _page);
      if (id != _req || !mounted) return;
      final known = _books.map((b) => b.bookUrl).toSet();
      final fresh = list.where((b) => !known.contains(b.bookUrl)).toList();
      setState(() {
        _books.addAll(fresh);
        _page++;
        // 網址沒有 {{page}} 或沒有新資料就視為最後一頁
        _end = fresh.isEmpty || !k.url.contains('page');
        _loading = false;
      });
    } catch (e) {
      if (id == _req && mounted) {
        setState(() {
          _error = '$e';
          _loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AppStore.instance,
      builder: (context, _) {
        final sources = _sources;
        if (_source != null && !sources.any((s) => s.url == _source!.url)) _source = null;
        if (_source == null && sources.isNotEmpty) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _source == null) _selectSource(sources.first);
          });
        }
        return Scaffold(
          appBar: AppBar(
            title: const Text('發現'),
            actions: [
              IconButton(
                icon: const Icon(Icons.search),
                onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SearchPage())),
              ),
            ],
          ),
          body: sources.isEmpty
              ? const EmptyHint(
                  icon: Icons.explore_off_outlined,
                  title: '沒有可用的發現頁',
                  message: '匯入含有「發現」(exploreUrl) 的書源後，這裡會出現分類書單。',
                )
              : Column(children: [
                  _SourcePicker(sources: sources, current: _source, onPick: _selectSource),
                  if (_kinds.isNotEmpty)
                    SizedBox(
                      height: 46,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                        children: [
                          for (final k in _kinds)
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: ChoiceChip(label: Text(k.title), selected: _kind == k, onSelected: (_) => _selectKind(k)),
                            ),
                        ],
                      ),
                    ),
                  Expanded(child: _buildList()),
                ]),
        );
      },
    );
  }

  Widget _buildList() {
    if (_error != null && _books.isEmpty) {
      return EmptyHint(
        icon: Icons.cloud_off,
        title: '載入失敗',
        message: _error,
        action: OutlinedButton(onPressed: () => _kind != null ? _selectKind(_kind!) : _selectSource(_source!), child: const Text('重試')),
      );
    }
    if (_books.isEmpty) {
      return _loading ? const Center(child: CircularProgressIndicator()) : const EmptyHint(icon: Icons.inbox_outlined, title: '這個分類沒有內容');
    }
    return NotificationListener<ScrollNotification>(
      onNotification: (n) {
        if (n.metrics.pixels > n.metrics.maxScrollExtent - 400) _loadMore();
        return false;
      },
      child: GridView.builder(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 120,
          mainAxisSpacing: 16,
          crossAxisSpacing: 14,
          childAspectRatio: 0.52,
        ),
        itemCount: _books.length + (_end ? 0 : 1),
        itemBuilder: (_, i) {
          if (i >= _books.length) return const Center(child: CircularProgressIndicator(strokeWidth: 2));
          final b = _books[i];
          return GestureDetector(
            onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => BookDetailPage(book: b))),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              LayoutBuilder(builder: (_, c) => BookCover(book: b, width: c.maxWidth)),
              const SizedBox(height: 6),
              Text(b.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
              Text(b.author, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant)),
            ]),
          );
        },
      ),
    );
  }
}

class _SourcePicker extends StatelessWidget {
  final List<BookSource> sources;
  final BookSource? current;
  final ValueChanged<BookSource> onPick;
  const _SourcePicker({required this.sources, required this.current, required this.onPick});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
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
                      subtitle: s.group.isEmpty ? null : Text(s.group),
                      onTap: () => Navigator.pop(c, s),
                    ),
                ]),
              ),
            );
            if (s != null) onPick(s);
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Row(children: [
              Icon(Icons.hub_outlined, size: 20, color: cs.primary),
              const SizedBox(width: 12),
              Expanded(child: Text(current?.name ?? '選擇書源', style: const TextStyle(fontWeight: FontWeight.w600))),
              Text('${sources.length} 個', style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12)),
              const Icon(Icons.expand_more),
            ]),
          ),
        ),
      ),
    );
  }
}
