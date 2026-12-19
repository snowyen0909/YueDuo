import 'package:flutter/material.dart';

import '../aidoku/aidoku_manager.dart';
import '../engine/web_book.dart';
import '../models/book.dart';
import '../services/app_locale.dart';
import '../services/chinese_convert.dart';
import '../store.dart';
import '../ui/widgets.dart';

String _normForMatch(String s) {
  final simp = ChineseConvert.instance.convertT2S(s);
  return simp.replaceAll(RegExp(r'[\s\p{P}\p{S}]', unicode: true), '').toLowerCase();
}

/// 判斷候選書籍是否與目標書籍相符（相容繁簡差異與書名標點／副標差異）。
/// 回傳 2＝完全同名、1＝書名高度相符（前綴一致）、0＝不相符。
int changeSourceMatchScore(Book target, Book candidate) {
  final a = _normForMatch(target.name);
  final b = _normForMatch(candidate.name);
  if (a.isEmpty || b.isEmpty) return 0;

  final auA = _normForMatch(target.author);
  final auB = _normForMatch(candidate.author);
  final authorOk = auA.isEmpty || auB.isEmpty || auA == auB || auA.contains(auB) || auB.contains(auA);

  if (a == b) {
    // 漫畫不同來源常把作者寫成日文／含出版社，完全同名時直接放行
    if (target.type == 2 || authorOk) return 2;
    return 0;
  }
  // 漫畫書名常帶「(全彩)」「第2季」等後綴，允許前綴一致（最短至少 2 字）
  if (target.type == 2 && a.length >= 2 && b.length >= 2 && (b.startsWith(a) || a.startsWith(b))) {
    return authorOk ? 1 : 0;
  }
  return 0;
}

/// 換源：在所有啟用的書源（含 Legado 與 Aidoku 書源）中搜尋同名書籍，回傳使用者選的那本。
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
  final _results = <(int, Book)>[];
  final _seenKeys = <String>{};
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
    try {
      await ChineseConvert.instance.ensureT2S();
    } catch (_) {}
    if (!_alive) return;

    final query = b.name.trim();
    final simpQuery = ChineseConvert.instance.convertT2S(query);
    final queries = <String>[query, if (simpQuery.isNotEmpty && simpQuery != query) simpQuery];

    final legadoSources = AppStore.instance.sources
        .where((s) => s.enabled && s.searchUrl.isNotEmpty && s.type == b.type)
        .toList();

    final aidoku = AidokuManager.instance;
    aidoku.load();
    final aidokuSources = (b.type == 2 || b.type == 0)
        ? aidoku.installed.where((s) => s.enabled && (b.type == 2 ? !s.novel : s.novel)).toList()
        : const <InstalledAidoku>[];

    final jobs = <Future<List<Book>> Function(String q)>[
      for (final s in legadoSources) (q) => WebBook(s).search(q),
      for (final s in aidokuSources) (q) async => (await aidoku.search(s, q, 1)).$1,
    ];

    setState(() => _total = jobs.length);
    if (jobs.isEmpty) return;

    var next = 0;
    Future<void> worker() async {
      while (next < jobs.length && _alive) {
        final searchFn = jobs[next++];
        try {
          final matched = <(int, Book)>[];
          for (final q in queries) {
            if (!_alive) break;
            final list = await searchFn(q);
            for (final x in list) {
              final score = changeSourceMatchScore(b, x);
              if (score > 0) matched.add((score, x));
            }
            if (matched.isNotEmpty) break;
          }
          if (_alive && matched.isNotEmpty) {
            setState(() {
              for (final m in matched) {
                final key = '${m.$2.origin}|${m.$2.bookUrl}';
                if (_seenKeys.add(key)) _results.add(m);
              }
              _results.sort((x, y) => y.$1.compareTo(x.$1));
            });
          }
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
          Text(tr('換源'), style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(width: 12),
          Text('$_done/$_total', style: TextStyle(color: cs.onSurfaceVariant)),
          const Spacer(),
          if (_done < _total) const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
        ]),
      ),
      const Divider(),
      Expanded(
        child: _results.isEmpty && _done >= _total
            ? EmptyHint(icon: Icons.swap_horiz, title: tr('沒有找到其他來源'))
            : ListView.builder(
                itemCount: _results.length,
                itemBuilder: (_, i) {
                  final r = _results[i].$2;
                  final current = r.origin == widget.book.origin;
                  final isAidoku = r.origin.startsWith(aidokuOriginPrefix);
                  final sub = r.lastChapter.isNotEmpty
                      ? tr('最新：${r.lastChapter}')
                      : [if (isAidoku) 'Aidoku', if (r.author.isNotEmpty) r.author].join(' · ');
                  return ListTile(
                    leading: Icon(
                      current
                          ? Icons.check_circle
                          : (isAidoku ? Icons.extension_outlined : Icons.source_outlined),
                      color: current ? cs.primary : cs.onSurfaceVariant,
                    ),
                    title: Text(r.originName),
                    subtitle: sub.isEmpty ? null : Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis),
                    onTap: current ? null : () => Navigator.pop(context, r),
                  );
                },
              ),
      ),
    ]);
  }
}
