import 'package:flutter/material.dart';

import '../models/book.dart';
import '../services/reading_stats.dart';
import '../store.dart';
import '../ui/widgets.dart';
import 'book_detail_page.dart';
import 'reader_launcher.dart';

/// 閱讀紀錄：讀過的每本書（包括不在書架上的），依日期分組；和閱讀統計分開管理
class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key});

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  final stats = ReadingStats.instance;
  final store = AppStore.instance;
  String _q = '';
  bool _searching = false;

  @override
  void initState() {
    super.initState();
    stats.load().then((_) {
      if (mounted) setState(() {});
    });
  }

  static String _group(int ms) {
    if (ms == 0) return '更早';
    final t = DateTime.fromMillisecondsSinceEpoch(ms);
    final now = DateTime.now();
    final days = DateTime(now.year, now.month, now.day).difference(DateTime(t.year, t.month, t.day)).inDays;
    if (days <= 0) return '今天';
    if (days == 1) return '昨天';
    if (days < 7) return '這週';
    if (days < 31) return '這個月';
    return '更早';
  }

  static String _time(int ms) {
    if (ms == 0) return '';
    final t = DateTime.fromMillisecondsSinceEpoch(ms);
    final now = DateTime.now();
    final hm = '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    final days = DateTime(now.year, now.month, now.day).difference(DateTime(t.year, t.month, t.day)).inDays;
    if (days <= 1) return hm;
    if (t.year == now.year) return '${t.month}/${t.day} $hm';
    return '${t.year}/${t.month}/${t.day}';
  }

  static String _duration(int secs) {
    final m = secs ~/ 60;
    if (m < 1) return '不到 1 分鐘';
    if (m < 60) return '$m 分鐘';
    return '${m ~/ 60} 小時 ${m % 60} 分';
  }

  Book _bookOf(String url) {
    final onShelf = store.shelf.where((b) => b.bookUrl == url).firstOrNull;
    if (onShelf != null) return onShelf;
    final n = stats.names[url];
    return Book(name: n?.$1 ?? url, author: n?.$2 ?? '', coverUrl: n?.$3 ?? '', origin: n?.$4 ?? '', bookUrl: url);
  }

  Future<void> _clear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('清空閱讀紀錄？'),
        content: const Text('只清除這份清單；閱讀統計、書架和閱讀進度都不受影響。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('清空')),
        ],
      ),
    );
    if (ok == true) await stats.clearHistory();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: Listenable.merge([stats, store]),
      builder: (context, _) {
        final incognito = store.getB('incognito');
        final q = _q.trim().toLowerCase();
        final all = stats.history().where((h) {
          if (q.isEmpty) return true;
          final n = stats.names[h.$1];
          return '${n?.$1} ${n?.$2}'.toLowerCase().contains(q);
        }).toList();
        final groups = <String, List<(String, int, int)>>{};
        for (final h in all) {
          groups.putIfAbsent(_group(h.$3), () => []).add(h);
        }
        return Scaffold(
          appBar: AppBar(
            title: _searching
                ? TextField(
                    autofocus: true,
                    decoration: const InputDecoration(hintText: '搜尋書名或作者', border: InputBorder.none, filled: false),
                    onChanged: (v) => setState(() => _q = v),
                  )
                : const Text('閱讀紀錄'),
            actions: [
              IconButton(
                tooltip: '搜尋',
                icon: Icon(_searching ? Icons.close : Icons.search),
                onPressed: () => setState(() {
                  _searching = !_searching;
                  _q = '';
                }),
              ),
              IconButton(
                tooltip: incognito ? '關閉無痕模式' : '開啟無痕模式',
                icon: Icon(incognito ? Icons.visibility_off : Icons.visibility_outlined, color: incognito ? cs.primary : null),
                onPressed: () => store.set('incognito', !incognito),
              ),
              PopupMenuButton<String>(
                onSelected: (_) => _clear(),
                itemBuilder: (_) => [PopupMenuItem(value: 'clear', enabled: stats.lastRead.isNotEmpty, child: const Text('清空閱讀紀錄'))],
              ),
            ],
          ),
          body: MaxWidth(
            child: ListView(padding: const EdgeInsets.only(bottom: 40), children: [
              if (incognito)
                Card(
                  margin: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                  color: cs.secondaryContainer,
                  child: ListTile(
                    leading: Icon(Icons.visibility_off, color: cs.onSecondaryContainer),
                    title: Text('無痕模式開啟中', style: TextStyle(color: cs.onSecondaryContainer)),
                    subtitle: Text('現在讀的書不會出現在這裡，也不算進閱讀統計；書架上的書仍會記住讀到哪。',
                        style: TextStyle(color: cs.onSecondaryContainer)),
                  ),
                ),
              if (all.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 80),
                  child: EmptyHint(icon: Icons.history, title: q.isEmpty ? '還沒有閱讀紀錄' : '找不到「$_q」'),
                ),
              for (final g in groups.entries) ...[
                SectionTitle(g.key),
                GroupCard(children: [
                  for (final (url, secs, last) in g.value) _tile(cs, url, secs, last),
                ]),
              ],
            ]),
          ),
        );
      },
    );
  }

  Widget _tile(ColorScheme cs, String url, int secs, int last) {
    final b = _bookOf(url);
    final onShelf = store.shelf.contains(b);
    final progress = onShelf && b.durChapterTitle.isNotEmpty ? '讀到 ${b.durChapterTitle}' : (b.author.isEmpty ? '' : b.author);
    return Dismissible(
      key: ValueKey('h-$url'),
      direction: DismissDirection.endToStart,
      background: Container(
        color: cs.error,
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        child: Icon(Icons.delete_outline, color: cs.onError),
      ),
      onDismissed: (_) => stats.removeHistory(url),
      child: ListTile(
        leading: BookCover(book: b, width: 40, radius: 4),
        title: Text(b.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(
          [progress, _time(last), if (secs > 0) '讀了 ${_duration(secs)}'].where((e) => e.isNotEmpty).join('・'),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 12),
        ),
        trailing: onShelf
            ? TextButton(onPressed: () => continueReading(context, b), child: const Text('繼續讀'))
            : Text('不在書架', style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
        onTap: () => onShelf
            ? continueReading(context, b)
            : Navigator.push(context, MaterialPageRoute(builder: (_) => BookDetailPage(book: b))),
      ),
    );
  }
}
