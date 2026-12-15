// 下載管理：正在下載的進度，以及每本書已下載的章節、佔用空間；可以打開閱讀或刪除。

import 'package:flutter/material.dart';

import '../models/book.dart';
import '../services/book_cache.dart';
import '../store.dart';
import '../ui/widgets.dart';
import 'reader_launcher.dart';

class DownloadsPage extends StatefulWidget {
  const DownloadsPage({super.key});
  @override
  State<DownloadsPage> createState() => _DownloadsPageState();
}

class _DownloadsPageState extends State<DownloadsPage> {
  List<(Book, int, int, int)>? _items;

  @override
  void initState() {
    super.initState();
    _load();
    CacheDownloader.instance.progress.addListener(_onProgress);
  }

  @override
  void dispose() {
    CacheDownloader.instance.progress.removeListener(_onProgress);
    super.dispose();
  }

  int _running = 0;
  void _onProgress() {
    final n = CacheDownloader.instance.progress.value.length;
    // 有下載結束時重新統計
    if (n < _running) _load();
    _running = n;
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    final out = <(Book, int, int, int)>[];
    for (final b in AppStore.instance.shelf) {
      if (b.origin == 'local') continue;
      final s = await BookCache.stat(b);
      if (s != null) out.add((b, s.$1, s.$2, s.$3));
    }
    out.sort((a, b) => b.$4 - a.$4);
    if (mounted) setState(() => _items = out);
  }

  String _size(int bytes) {
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final items = _items;
    final running = CacheDownloader.instance.progress.value;
    final total = items?.fold<int>(0, (a, e) => a + e.$4) ?? 0;
    return Scaffold(
      appBar: AppBar(title: const Text('下載管理')),
      body: items == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.only(bottom: 32), children: [
              if (running.isNotEmpty) ...[
                const SectionTitle('正在下載'),
                GroupCard(children: [
                  for (final e in running.entries)
                    Builder(builder: (_) {
                      final book = AppStore.instance.shelf.where((b) => b.bookUrl == e.key).firstOrNull;
                      final (done, all) = e.value;
                      return ListTile(
                        title: Text(book?.name ?? e.key, maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            LinearProgressIndicator(value: all == 0 ? null : done / all),
                            const SizedBox(height: 4),
                            Text('$done / $all 章', style: const TextStyle(fontSize: 12)),
                          ]),
                        ),
                        trailing: book == null
                            ? null
                            : IconButton(
                                tooltip: '停止',
                                icon: const Icon(Icons.stop_circle_outlined),
                                onPressed: () => CacheDownloader.instance.cancel(book),
                              ),
                      );
                    }),
                ]),
              ],
              SectionTitle('已下載', trailing: Text(_size(total), style: TextStyle(color: cs.onSurfaceVariant))),
              if (items.isEmpty)
                const Padding(
                  padding: EdgeInsets.only(top: 40),
                  child: EmptyHint(icon: Icons.download_outlined, title: '還沒有下載', message: '在書籍詳情頁按「離線」下載章節'),
                )
              else
                GroupCard(children: [
                  for (final (b, n, all, bytes) in items)
                    ListTile(
                      leading: BookCover(book: b, width: 40, radius: 4),
                      title: Text(b.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('${b.originName}・${_size(bytes)}', maxLines: 1, style: const TextStyle(fontSize: 12)),
                        const SizedBox(height: 4),
                        Row(children: [
                          Expanded(child: LinearProgressIndicator(value: all == 0 ? 0 : n / all, minHeight: 3)),
                          const SizedBox(width: 8),
                          Text('$n / $all 章', style: const TextStyle(fontSize: 12)),
                        ]),
                      ]),
                      onTap: () => _open(b),
                    ),
                ]),
            ]),
    );
  }

  Future<void> _open(Book b) async {
    final toc = await BookCache.loadToc(b) ?? const <BookChapter>[];
    final keys = await BookCache.cachedKeys(b);
    final cached = [for (final c in toc) if (keys.contains(md5Key(c.url))) c];
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => SizedBox(
        height: MediaQuery.of(context).size.height * 0.7,
        child: Column(children: [
          ListTile(
            title: Text(b.name, style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Text('已下載 ${cached.length} / ${toc.length} 章'),
          ),
          Row(children: [
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton.icon(
                icon: const Icon(Icons.menu_book_outlined),
                label: const Text('繼續閱讀'),
                onPressed: toc.isEmpty
                    ? null
                    : () {
                        Navigator.pop(c);
                        openReader(context, b, toc, b.durChapterIndex);
                      },
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                icon: const Icon(Icons.delete_outline),
                label: const Text('刪除下載'),
                onPressed: () async {
                  final ok = await showDialog<bool>(
                    context: c,
                    builder: (d) => AlertDialog(
                      title: Text('刪除「${b.name}」已下載的章節？'),
                      content: const Text('書架與閱讀進度不受影響，之後閱讀會重新上網抓。'),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('取消')),
                        FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('刪除')),
                      ],
                    ),
                  );
                  if (ok != true) return;
                  await BookCache.clear(b);
                  if (toc.isNotEmpty) await BookCache.saveToc(b, toc);
                  if (c.mounted) Navigator.pop(c);
                  _load();
                },
              ),
            ),
            const SizedBox(width: 12),
          ]),
          const SizedBox(height: 8),
          const Divider(height: 1),
          Expanded(
            child: ListView.builder(
              itemCount: cached.length,
              itemBuilder: (_, i) => ListTile(
                dense: true,
                title: Text(cached[i].title, maxLines: 1, overflow: TextOverflow.ellipsis),
                trailing: cached[i].index == b.durChapterIndex ? const Icon(Icons.bookmark, size: 18) : null,
                onTap: () {
                  Navigator.pop(c);
                  openReader(context, b, toc, cached[i].index);
                },
              ),
            ),
          ),
        ]),
      ),
    );
  }
}
