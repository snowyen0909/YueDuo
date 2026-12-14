import 'package:flutter/material.dart';

import '../engine/web_book.dart';
import '../models/book.dart';
import '../store.dart';
import '../ui/widgets.dart';

/// 換源：在所有啟用的書源中搜尋同名書籍，回傳使用者選的那本。
Future<Book?> showChangeSource(BuildContext context, Book book) => showModalBottomSheet<Book>(
      context: context,
      isScrollControlled: true,
      builder: (_) => SizedBox(height: MediaQuery.of(context).size.height * 0.75, child: _ChangeSource(book: book)),
    );

class _ChangeSource extends StatefulWidget {
  final Book book;
  const _ChangeSource({required this.book});

  @override
  State<_ChangeSource> createState() => _ChangeSourceState();
}

class _ChangeSourceState extends State<_ChangeSource> {
  final _results = <Book>[];
  int _done = 0;
  int _total = 0;
  bool _alive = true;

  @override
  void initState() {
    super.initState();
    _run();
  }

  @override
  void dispose() {
    _alive = false;
    super.dispose();
  }

  Future<void> _run() async {
    final b = widget.book;
    final sources = AppStore.instance.sources
        .where((s) => s.enabled && s.searchUrl.isNotEmpty && s.type == b.type)
        .toList();
    setState(() => _total = sources.length);
    var next = 0;
    Future<void> worker() async {
      while (next < sources.length && _alive) {
        final s = sources[next++];
        try {
          final list = await WebBook(s).search(b.name);
          final hits = list.where((x) => x.name == b.name && (b.author.isEmpty || x.author.isEmpty || x.author == b.author));
          if (_alive) setState(() => _results.addAll(hits));
        } catch (_) {}
        if (_alive) setState(() => _done++);
      }
    }

    await Future.wait(List.generate(8, (_) => worker()));
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
        child: Row(children: [
          Text('換源', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(width: 12),
          Text('$_done/$_total', style: TextStyle(color: cs.onSurfaceVariant)),
          const Spacer(),
          if (_done < _total) const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
        ]),
      ),
      const Divider(),
      Expanded(
        child: _results.isEmpty && _done >= _total
            ? const EmptyHint(icon: Icons.swap_horiz, title: '沒有找到其他來源')
            : ListView.builder(
                itemCount: _results.length,
                itemBuilder: (_, i) {
                  final r = _results[i];
                  final current = r.origin == widget.book.origin;
                  return ListTile(
                    leading: Icon(current ? Icons.check_circle : Icons.source_outlined,
                        color: current ? cs.primary : cs.onSurfaceVariant),
                    title: Text(r.originName),
                    subtitle: Text(r.lastChapter.isEmpty ? r.author : '最新：${r.lastChapter}',
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                    onTap: current ? null : () => Navigator.pop(context, r),
                  );
                },
              ),
      ),
    ]);
  }
}
