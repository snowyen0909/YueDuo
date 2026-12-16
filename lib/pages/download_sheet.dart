// 下載章節（離線快取）的選單：書籍詳情頁和閱讀器上方的下載鍵共用。

import 'package:flutter/material.dart';

import '../services/web_reader.dart';
import '../models/book.dart';
import '../services/book_cache.dart';
import '../services/notifier.dart';
import '../store.dart';
import '../ui/widgets.dart';

/// 打開下載選單。[from] 是「目前章節」的索引；[onChanged] 在下載完或清除快取後呼叫。
Future<void> showDownloadSheet(BuildContext context, Book book, List<BookChapter> chapters,
    {required int from, VoidCallback? onChanged}) async {
  final source = AppStore.instance.sourceOf(book.origin);
  // 網頁書沒有書源，用網頁閱讀模式抓；Aidoku 書有自己的執行環境
  if (source == null && !isWebBook(book) && !book.origin.startsWith('aidoku:')) {
    toast(context, '這本書沒有可用的書源，無法下載');
    return;
  }
  if (chapters.isEmpty) return;
  final dl = CacheDownloader.instance;
  final cached = await BookCache.cachedKeys(book);
  if (!context.mounted) return;
  final done = chapters.where((x) => cached.contains(md5Key(x.url))).length;
  final cur = from.clamp(0, chapters.length - 1);

  void start(BuildContext sheet, int start, int? count) {
    Navigator.pop(sheet);
    if (!AppStore.instance.inShelf(book)) AppStore.instance.addToShelf(book);
    Notifier.instance.askPermission();
    dl.download(book, source, chapters, from: start, count: count).then((_) => onChanged?.call());
    toast(context, '開始下載，完成後會通知你；可以繼續閱讀');
  }

  await showModalBottomSheet(
    context: context,
    builder: (c) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(title: Text('離線快取（已快取 $done/${chapters.length} 章）')),
        if (dl.isRunning(book))
          ListTile(
            leading: const Icon(Icons.stop_circle_outlined),
            title: const Text('停止下載'),
            onTap: () {
              dl.cancel(book);
              Navigator.pop(c);
            },
          )
        else ...[
          ListTile(
            leading: const Icon(Icons.download_outlined),
            title: const Text('從目前章節往後 50 章'),
            onTap: () => start(c, cur, 50),
          ),
          ListTile(
            leading: const Icon(Icons.tune),
            title: const Text('自訂下載章數…'),
            onTap: () async {
              final r = await _customRange(c, chapters.length, cur);
              if (r != null && c.mounted) start(c, r.$1, r.$2);
            },
          ),
          ListTile(
            leading: const Icon(Icons.download_for_offline_outlined),
            title: const Text('從目前章節到最後'),
            onTap: () => start(c, cur, null),
          ),
          ListTile(
            leading: const Icon(Icons.library_books_outlined),
            title: const Text('全部章節'),
            onTap: () => start(c, 0, null),
          ),
        ],
        ListTile(
          leading: const Icon(Icons.delete_sweep_outlined),
          title: const Text('清除本書快取'),
          onTap: () async {
            Navigator.pop(c);
            await BookCache.clear(book);
            await BookCache.saveToc(book, chapters);
            onChanged?.call();
          },
        ),
      ]),
    ),
  );
}

/// 自訂從第幾章開始、下載幾章；回傳（起始索引, 章數）
Future<(int, int)?> _customRange(BuildContext context, int total, int cur) async {
  final startCtl = TextEditingController(text: '${(cur + 1).clamp(1, total)}');
  final countCtl = TextEditingController(text: '${(total - cur).clamp(1, 100)}');
  final ok = await showDialog<bool>(
    context: context,
    builder: (d) => StatefulBuilder(builder: (d, set) {
      final s = int.tryParse(startCtl.text) ?? 0;
      final n = int.tryParse(countCtl.text) ?? 0;
      final valid = s >= 1 && s <= total && n >= 1;
      final end = (s + n - 1).clamp(1, total);
      return AlertDialog(
        title: const Text('自訂下載'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          TextField(
            controller: startCtl,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(labelText: '從第幾章開始（1～$total）'),
            onChanged: (_) => set(() {}),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: countCtl,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: '下載幾章'),
            onChanged: (_) => set(() {}),
          ),
          const SizedBox(height: 8),
          Wrap(spacing: 8, children: [
            for (final k in [10, 50, 100, 200]) ActionChip(label: Text('$k 章'), onPressed: () => set(() => countCtl.text = '$k')),
            ActionChip(label: const Text('到最後'), onPressed: () => set(() => countCtl.text = '${total - s + 1}')),
          ]),
          const SizedBox(height: 8),
          Text(valid ? '第 $s 章到第 $end 章，共 ${end - s + 1} 章；下載完會通知你' : '請輸入正確的章數',
              style: TextStyle(fontSize: 13, color: Theme.of(d).colorScheme.onSurfaceVariant)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('取消')),
          FilledButton(onPressed: valid ? () => Navigator.pop(d, true) : null, child: const Text('開始下載')),
        ],
      );
    }),
  );
  if (ok != true) return null;
  return (int.parse(startCtl.text) - 1, int.parse(countCtl.text));
}
