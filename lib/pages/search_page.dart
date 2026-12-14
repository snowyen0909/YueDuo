import 'package:flutter/material.dart';

import '../engine/web_book.dart';
import '../models/book.dart';
import '../store.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'book_detail_page.dart';

/// 多書源並行搜尋，同名同作者的結果合併成一筆。
class SearchPage extends StatefulWidget {
  final String? initial;

  /// 只用這個書源搜尋（書源自己的搜尋按鈕會指定）
  final String? onlySource;
  const SearchPage({super.key, this.initial, this.onlySource});

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _Group {
  final List<Book> books = [];
  Book get best => books.firstWhere((b) => b.coverUrl.isNotEmpty, orElse: () => books.first);
}

class _SearchPageState extends State<SearchPage> {
  late final _ctrl = TextEditingController(text: widget.initial);
  final _groups = <String, _Group>{};
  final _errors = <String, String>{};
  int _done = 0;
  int _total = 0;
  int _searchId = 0;
  String _group = '';

  @override
  void initState() {
    super.initState();
    if ((widget.initial ?? '').isNotEmpty) WidgetsBinding.instance.addPostFrameCallback((_) => _search());
  }

  @override
  void dispose() {
    _searchId++;
    super.dispose();
  }

  Future<void> _search() async {
    final key = _ctrl.text.trim();
    if (key.isEmpty) return;
    FocusScope.of(context).unfocus();
    final id = ++_searchId;
    final only = widget.onlySource;
    final sources = AppStore.instance.sources
        .where((s) => only != null
            ? s.url == only
            : s.enabled && s.searchUrl.isNotEmpty && (_group.isEmpty || s.group.contains(_group)))
        .toList();
    setState(() {
      _groups.clear();
      _errors.clear();
      _done = 0;
      _total = sources.length;
    });
    var next = 0;
    Future<void> worker() async {
      while (next < sources.length && id == _searchId) {
        final s = sources[next++];
        try {
          final list = await WebBook(s).search(key);
          if (id != _searchId || !mounted) return;
          setState(() {
            for (final b in list) {
              _groups.putIfAbsent('${b.name}|${b.author}', () => _Group()).books.add(b);
            }
          });
        } catch (e) {
          _errors[s.name] = friendlyError(e);
        }
        if (id == _searchId && mounted) setState(() => _done++);
      }
    }

    await Future.wait(List.generate(8, (_) => worker()));
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final searching = _total > 0 && _done < _total;
    // 精準符合書名的排前面、來源多的排前面
    final key = _ctrl.text.trim();
    final groups = _groups.values.toList()
      ..sort((a, b) {
        final ea = a.best.name == key ? 0 : 1, eb = b.best.name == key ? 0 : 1;
        if (ea != eb) return ea - eb;
        return b.books.length - a.books.length;
      });
    final allGroups = AppStore.instance.groups;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Padding(
          padding: const EdgeInsets.only(right: 12),
          child: TextField(
            controller: _ctrl,
            autofocus: (widget.initial ?? '').isEmpty,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _search(),
            decoration: InputDecoration(
              hintText: '書名或作者',
              prefixIcon: const Icon(Icons.search),
              isDense: true,
              suffixIcon: searching
                  ? IconButton(icon: const Icon(Icons.stop_circle_outlined), onPressed: () => setState(() => _searchId++))
                  : null,
            ),
          ),
        ),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(4),
          child: searching ? LinearProgressIndicator(value: _done / _total, minHeight: 3) : const SizedBox(height: 3),
        ),
      ),
      body: Column(children: [
        if (allGroups.isNotEmpty && widget.onlySource == null)
          SizedBox(
            height: 48,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              children: [
                for (final g in ['', ...allGroups])
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(g.isEmpty ? '全部書源' : g),
                      selected: _group == g,
                      onSelected: (_) => setState(() => _group = g),
                    ),
                  ),
              ],
            ),
          ),
        if (_total > 0)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 12, 4),
            child: Row(children: [
              Text('$_done/$_total 個書源 · ${groups.length} 本書', style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13)),
              const Spacer(),
              if (_errors.isNotEmpty)
                TextButton.icon(
                  icon: const Icon(Icons.error_outline, size: 16),
                  label: Text('${_errors.length} 個失敗'),
                  onPressed: _showErrors,
                ),
            ]),
          ),
        Expanded(
          child: groups.isEmpty && !searching
              ? (_total == 0
                  ? const EmptyHint(icon: Icons.travel_explore, title: '輸入書名或作者開始搜尋')
                  : const EmptyHint(icon: Icons.search_off, title: '沒有找到', message: '試試別的關鍵字，或到書源頁啟用更多書源'))
              : ListView.separated(
                  padding: const EdgeInsets.only(bottom: 24),
                  itemCount: groups.length,
                  separatorBuilder: (_, __) => const Divider(indent: 108),
                  itemBuilder: (_, i) => _ResultTile(group: groups[i]),
                ),
        ),
      ]),
    );
  }

  void _showErrors() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) => SizedBox(
        height: MediaQuery.of(context).size.height * 0.6,
        child: ListView(
          children: _errors.entries
              .map((e) => ListTile(title: Text(e.key), subtitle: Text(e.value, maxLines: 4)))
              .toList(),
        ),
      ),
    );
  }
}

class _ResultTile extends StatelessWidget {
  final _Group group;
  const _ResultTile({required this.group});

  @override
  Widget build(BuildContext context) {
    final b = group.best;
    final cs = Theme.of(context).colorScheme;
    final kinds = b.kind.split(RegExp(r'[,，\s]+')).where((k) => k.isNotEmpty).take(3);
    return InkWell(
      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => BookDetailPage(book: b))),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          BookCover(book: b, width: 72),
          const SizedBox(width: 16),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(b.name, style: Theme.of(context).textTheme.titleMedium, maxLines: 1, overflow: TextOverflow.ellipsis),
              const SizedBox(height: 4),
              Row(children: [
                Flexible(
                  child: Text(b.author.isEmpty ? '佚名' : b.author,
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: cs.primary, fontSize: 13)),
                ),
                const SizedBox(width: 8),
                Tag('${group.books.length} 個來源'),
                if (b.type == 1) ...[const SizedBox(width: 4), const Tag('有聲')],
                if (b.type == 2) ...[const SizedBox(width: 4), const Tag('漫畫')],
              ]),
              if (kinds.isNotEmpty) ...[
                const SizedBox(height: 6),
                Wrap(spacing: 4, runSpacing: 4, children: kinds.map((k) => Tag(k, color: cs.tertiaryContainer)).toList()),
              ],
              if (b.intro.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(b.intro.replaceAll(RegExp(r'\s+'), ' '),
                    maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant, height: 1.4)),
              ],
              if (b.lastChapter.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text('最新：${b.lastChapter}', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: cs.outline)),
              ],
            ]),
          ),
        ]),
      ),
    );
  }
}
