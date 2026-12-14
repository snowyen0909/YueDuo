import 'package:flutter/material.dart';

import '../store.dart';
import 'book_detail_page.dart';

class BookshelfPage extends StatelessWidget {
  const BookshelfPage({super.key});

  @override
  Widget build(BuildContext context) {
    final store = AppStore.instance;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) => Scaffold(
        appBar: AppBar(title: const Text('書架')),
        body: store.shelf.isEmpty
            ? const Center(child: Text('書架是空的，先到「書源」匯入書源，再去「搜尋」找書。'))
            : ListView.separated(
                itemCount: store.shelf.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (context, i) {
                  final b = store.shelf[i];
                  return ListTile(
                    title: Text(b.name),
                    subtitle: Text(
                      [
                        b.author,
                        if (b.durChapterTitle.isNotEmpty) '讀到：${b.durChapterTitle}',
                        b.originName,
                      ].where((s) => s.isNotEmpty).join('  ·  '),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => BookDetailPage(book: b)),
                    ),
                    onLongPress: () async {
                      final ok = await showDialog<bool>(
                        context: context,
                        builder: (c) => AlertDialog(
                          title: Text('把《${b.name}》移出書架？'),
                          actions: [
                            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('取消')),
                            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('移除')),
                          ],
                        ),
                      );
                      if (ok == true) store.removeFromShelf(b);
                    },
                  );
                },
              ),
      ),
    );
  }
}
