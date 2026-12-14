import 'package:flutter/material.dart';

import '../engine/web_book.dart';
import '../models/book.dart';
import '../services/book_cache.dart';
import '../store.dart';
import '../ui/widgets.dart';
import 'book_detail_page.dart';
import 'reader_launcher.dart';
import 'search_page.dart';

class BookshelfPage extends StatefulWidget {
  const BookshelfPage({super.key});

  @override
  State<BookshelfPage> createState() => _BookshelfPageState();
}

class _BookshelfPageState extends State<BookshelfPage> {
  final Map<String, int> _newChapters = {};
  bool _checking = false;

  /// 檢查書架上每本書的新章節
  Future<void> _checkUpdates() async {
    if (_checking) return;
    setState(() => _checking = true);
    final store = AppStore.instance;
    await Future.wait(store.shelf.where((b) => b.type == 0).map((b) async {
      final src = store.sourceOf(b.origin);
      if (src == null) return;
      try {
        final wb = WebBook(src);
        final info = await wb.getBookInfo(b);
        final toc = await wb.getToc(b, preloaded: info);
        if (toc.isEmpty) return;
        final added = b.totalChapters > 0 ? toc.length - b.totalChapters : 0;
        if (added > 0) _newChapters[b.bookUrl] = added;
        b.totalChapters = toc.length;
        b.lastChapter = toc.last.title;
        await BookCache.saveToc(b, toc);
      } catch (_) {}
    }));
    await store.saveShelf();
    if (mounted) setState(() => _checking = false);
  }

  @override
  Widget build(BuildContext context) {
    final store = AppStore.instance;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final shelf = store.shelf;
        final grid = store.getS('shelfLayout') == 'grid';
        return Scaffold(
          body: RefreshIndicator(
            onRefresh: _checkUpdates,
            child: CustomScrollView(
              slivers: [
                SliverAppBar.medium(
                  title: const Text('書架'),
                  actions: [
                    IconButton(
                      tooltip: '搜尋',
                      icon: const Icon(Icons.search),
                      onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SearchPage())),
                    ),
                    IconButton(
                      tooltip: grid ? '清單檢視' : '格狀檢視',
                      icon: Icon(grid ? Icons.view_list_outlined : Icons.grid_view_outlined),
                      onPressed: () => store.set('shelfLayout', grid ? 'list' : 'grid'),
                    ),
                    IconButton(
                      tooltip: '檢查更新',
                      icon: _checking
                          ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.sync),
                      onPressed: _checkUpdates,
                    ),
                  ],
                ),
                if (shelf.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: EmptyHint(
                      icon: Icons.menu_book_outlined,
                      title: '書架還是空的',
                      message: '先到「書源」匯入書源，\n再搜尋或從「發現」找書。',
                      action: FilledButton.icon(
                        icon: const Icon(Icons.search),
                        label: const Text('搜尋書籍'),
                        onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SearchPage())),
                      ),
                    ),
                  )
                else ...[
                  SliverToBoxAdapter(child: _ContinueCard(book: shelf.first)),
                  if (grid)
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                      sliver: SliverGrid(
                        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 130,
                          mainAxisSpacing: 18,
                          crossAxisSpacing: 16,
                          childAspectRatio: 0.5,
                        ),
                        delegate: SliverChildBuilderDelegate(
                          (_, i) => _GridItem(book: shelf[i], newCount: _newChapters[shelf[i].bookUrl] ?? 0),
                          childCount: shelf.length,
                        ),
                      ),
                    )
                  else
                    SliverList.separated(
                      itemCount: shelf.length,
                      separatorBuilder: (_, __) => const Divider(indent: 100),
                      itemBuilder: (_, i) => _ListItem(book: shelf[i], newCount: _newChapters[shelf[i].bookUrl] ?? 0),
                    ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

void _openDetail(BuildContext context, Book b) =>
    Navigator.push(context, MaterialPageRoute(builder: (_) => BookDetailPage(book: b)));

Future<void> _bookMenu(BuildContext context, Book b) async {
  final store = AppStore.instance;
  await showModalBottomSheet(
    context: context,
    builder: (c) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(
          leading: BookCover(book: b, width: 36, radius: 4),
          title: Text(b.name),
          subtitle: Text('${b.author}  ·  ${b.originName}'),
        ),
        const Divider(),
        ListTile(
          leading: const Icon(Icons.info_outline),
          title: const Text('書籍詳情'),
          onTap: () {
            Navigator.pop(c);
            _openDetail(context, b);
          },
        ),
        ListTile(
          leading: const Icon(Icons.vertical_align_top),
          title: const Text('移到最前面'),
          onTap: () {
            store.shelf.remove(b);
            store.shelf.insert(0, b);
            store.saveShelf();
            Navigator.pop(c);
          },
        ),
        ListTile(
          leading: const Icon(Icons.cleaning_services_outlined),
          title: const Text('清除離線快取'),
          onTap: () {
            BookCache.clear(b);
            Navigator.pop(c);
            toast(context, '已清除《${b.name}》的快取');
          },
        ),
        ListTile(
          leading: Icon(Icons.delete_outline, color: Theme.of(context).colorScheme.error),
          title: Text('移出書架', style: TextStyle(color: Theme.of(context).colorScheme.error)),
          onTap: () {
            store.removeFromShelf(b);
            Navigator.pop(c);
          },
        ),
      ]),
    ),
  );
}

String _progressText(Book b) {
  if (b.durChapterTitle.isEmpty) return '尚未開始';
  if (b.totalChapters > 0) return '${b.durChapterIndex + 1}/${b.totalChapters} 章';
  return b.durChapterTitle;
}

class _ContinueCard extends StatelessWidget {
  final Book book;
  const _ContinueCard({required this.book});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final pct = book.totalChapters > 0 ? (book.durChapterIndex + 1) / book.totalChapters : 0.0;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
      child: Material(
        color: cs.primaryContainer.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(20),
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () => continueReading(context, book),
          onLongPress: () => _bookMenu(context, book),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(children: [
              BookCover(book: book, width: 64),
              const SizedBox(width: 16),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('繼續閱讀', style: t.labelMedium?.copyWith(color: cs.primary, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  Text(book.name, style: t.titleMedium, maxLines: 1, overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 2),
                  Text(
                    book.durChapterTitle.isEmpty ? book.author : book.durChapterTitle,
                    style: t.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 10),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(value: pct, minHeight: 5, backgroundColor: cs.surface.withValues(alpha: 0.6)),
                  ),
                ]),
              ),
              const SizedBox(width: 12),
              CircleAvatar(
                radius: 22,
                backgroundColor: cs.primary,
                child: Icon(book.type == 1 ? Icons.headphones : Icons.play_arrow_rounded, color: cs.onPrimary),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  final int n;
  const _Badge(this.n);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(color: cs.error, borderRadius: BorderRadius.circular(10)),
      child: Text('+$n', style: TextStyle(color: cs.onError, fontSize: 10, fontWeight: FontWeight.w700)),
    );
  }
}

class _GridItem extends StatelessWidget {
  final Book book;
  final int newCount;
  const _GridItem({required this.book, required this.newCount});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return GestureDetector(
      onTap: () => continueReading(context, book),
      onLongPress: () => _bookMenu(context, book),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        LayoutBuilder(
          builder: (_, c) => Stack(clipBehavior: Clip.none, children: [
            BookCover(book: book, width: c.maxWidth),
            if (newCount > 0) Positioned(right: -4, top: -4, child: _Badge(newCount)),
            if (book.type != 0)
              Positioned(
                left: 6,
                bottom: 6,
                child: Icon(book.type == 1 ? Icons.headphones : Icons.photo_library_outlined, size: 16, color: Colors.white),
              ),
          ]),
        ),
        const SizedBox(height: 8),
        Text(book.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13, height: 1.3)),
        const SizedBox(height: 2),
        Text(_progressText(book), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
      ]),
    );
  }
}

class _ListItem extends StatelessWidget {
  final Book book;
  final int newCount;
  const _ListItem({required this.book, required this.newCount});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return InkWell(
      onTap: () => continueReading(context, book),
      onLongPress: () => _bookMenu(context, book),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
        child: Row(children: [
          BookCover(book: book, width: 60),
          const SizedBox(width: 16),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Text(book.name, style: Theme.of(context).textTheme.titleMedium, maxLines: 1, overflow: TextOverflow.ellipsis)),
                if (newCount > 0) _Badge(newCount),
              ]),
              const SizedBox(height: 4),
              Text(book.author, style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13)),
              const SizedBox(height: 6),
              Text('讀到：${book.durChapterTitle.isEmpty ? '尚未開始' : book.durChapterTitle}',
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
              if (book.lastChapter.isNotEmpty)
                Text('最新：${book.lastChapter}',
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
            ]),
          ),
        ]),
      ),
    );
  }
}
