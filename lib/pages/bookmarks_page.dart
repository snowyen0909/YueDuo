// 所有書的書籤，依書分組；點了從那個位置開始讀，左滑刪除。

import 'package:flutter/material.dart';

import '../services/bookmarks.dart';
import '../store.dart';
import '../ui/widgets.dart';
import 'reader_launcher.dart';

class BookmarksPage extends StatelessWidget {
  const BookmarksPage({super.key});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('書籤與劃線')),
      body: ListenableBuilder(
        listenable: Bookmarks.instance,
        builder: (context, _) {
          final all = [...Bookmarks.instance.all]..sort((a, b) => b.time - a.time);
          if (all.isEmpty) {
            return const EmptyHint(icon: Icons.bookmark_border, title: '還沒有書籤', message: '閱讀時點上方的書籤圖示，或選取文字後按「書籤」');
          }
          // 依書分組，最近加的書在前
          final books = <String, List<Bookmark>>{};
          for (final b in all) {
            books.putIfAbsent(b.bookUrl, () => []).add(b);
          }
          return ListView(padding: const EdgeInsets.only(bottom: 32), children: [
            for (final e in books.entries) ...[
              SectionTitle('${e.value.first.bookName}　${e.value.length}'),
              GroupCard(children: [
                for (final b in e.value..sort((a, c) => a.chapter != c.chapter ? a.chapter - c.chapter : a.pos - c.pos))
                  Dismissible(
                    key: ValueKey(b.id),
                    direction: DismissDirection.endToStart,
                    background: Container(
                      color: cs.error,
                      alignment: Alignment.centerRight,
                      padding: const EdgeInsets.only(right: 20),
                      child: Icon(Icons.delete_outline, color: cs.onError),
                    ),
                    onDismissed: (_) => Bookmarks.instance.remove(b),
                    child: ListTile(
                      title: Text(b.text.isEmpty ? b.chapterTitle : b.text, maxLines: 2, overflow: TextOverflow.ellipsis),
                      subtitle: Text(b.chapterTitle, maxLines: 1, overflow: TextOverflow.ellipsis),
                      onTap: () => _open(context, b),
                    ),
                  ),
              ]),
            ],
          ]);
        },
      ),
    );
  }

  void _open(BuildContext context, Bookmark b) {
    final book = AppStore.instance.shelf.where((x) => x.bookUrl == b.bookUrl).firstOrNull;
    if (book == null) {
      toast(context, '這本書已不在書架上');
      return;
    }
    book.durChapterIndex = b.chapter;
    book.durChapterPos = b.pos;
    book.durChapterTitle = b.chapterTitle;
    AppStore.instance.saveShelf();
    continueReading(context, book);
  }
}
