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

  static String _greeting() {
    final h = DateTime.now().hour;
    if (h < 5) return '夜深了，再讀一章就睡';
    if (h < 11) return '早安，今天讀點什麼？';
    if (h < 14) return '午安，休息一下';
    if (h < 18) return '午後，適合讀書';
    if (h < 22) return '晚上好，翻開一本書';
    return '夜深了，再讀一章就睡';
  }

  static String _date() {
    final n = DateTime.now();
    const w = ['一', '二', '三', '四', '五', '六', '日'];
    return '${n.month} 月 ${n.day} 日　星期${w[n.weekday - 1]}';
  }

  @override
  Widget build(BuildContext context) {
    final store = AppStore.instance;
    final t = Theme.of(context).textTheme;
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
                SliverToBoxAdapter(
                  child: SafeArea(
                    bottom: false,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(22, 18, 14, 6),
                      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(_date(), style: sectionLabelOf(context)),
                            const SizedBox(height: 6),
                            Text(_greeting(), style: t.headlineSmall),
                          ]),
                        ),
                        _RoundButton(
                          icon: Icons.search,
                          onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SearchPage())),
                        ),
                      ]),
                    ),
                  ),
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
                  SliverToBoxAdapter(
                    child: SectionTitle(
                      '我的書架　${shelf.length}',
                      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                        IconButton(
                          tooltip: grid ? '清單' : '書封',
                          visualDensity: VisualDensity.compact,
                          icon: Icon(grid ? Icons.view_agenda_outlined : Icons.grid_view_outlined, size: 20),
                          onPressed: () => store.set('shelfLayout', grid ? 'list' : 'grid'),
                        ),
                        IconButton(
                          tooltip: '檢查更新',
                          visualDensity: VisualDensity.compact,
                          icon: _checking
                              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                              : const Icon(Icons.sync, size: 20),
                          onPressed: _checkUpdates,
                        ),
                      ]),
                    ),
                  ),
                  if (grid)
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(22, 4, 22, 0),
                      sliver: SliverGrid(
                        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 124,
                          mainAxisSpacing: 22,
                          crossAxisSpacing: 18,
                          childAspectRatio: 0.48,
                        ),
                        delegate: SliverChildBuilderDelegate(
                          (_, i) => _GridItem(book: shelf[i], newCount: _newChapters[shelf[i].bookUrl] ?? 0),
                          childCount: shelf.length,
                        ),
                      ),
                    )
                  else
                    SliverPadding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      sliver: SliverList.separated(
                        itemCount: shelf.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 10),
                        itemBuilder: (_, i) => _ListItem(book: shelf[i], newCount: _newChapters[shelf[i].bookUrl] ?? 0),
                      ),
                    ),
                ],
                SliverToBoxAdapter(child: SizedBox(height: MediaQuery.of(context).padding.bottom + 24)),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _RoundButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;
  const _RoundButton({required this.icon, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: cs.surfaceContainerLow,
      shape: CircleBorder(side: BorderSide(color: cs.outlineVariant)),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Padding(padding: const EdgeInsets.all(11), child: Icon(icon, size: 22, color: cs.onSurface)),
      ),
    );
  }
}

String _pctText(double p) => p > 0 && p < 0.1 ? '${(p * 100).toStringAsFixed(1)}%' : '${(p * 100).round()}%';

double _pct(Book b) => b.totalChapters > 0 ? ((b.durChapterIndex + 1) / b.totalChapters).clamp(0, 1).toDouble() : 0;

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


class _ContinueCard extends StatelessWidget {
  final Book book;
  const _ContinueCard({required this.book});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final bg = cs.inverseSurface;
    final fg = cs.onInverseSurface;
    final pct = _pct(book);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
      child: Material(
        color: bg,
        borderRadius: BorderRadius.circular(26),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => continueReading(context, book),
          onLongPress: () => _bookMenu(context, book),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 18, 18, 18),
            child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              BookCover(book: book, width: 84),
              const SizedBox(width: 18),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('繼續閱讀', style: TextStyle(fontSize: 12, letterSpacing: 2.4, fontWeight: FontWeight.w700, color: cs.primary)),
                  const SizedBox(height: 8),
                  Text(book.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 21, height: 1.25, fontWeight: FontWeight.w800, color: fg)),
                  const SizedBox(height: 4),
                  Text(
                    book.durChapterTitle.isEmpty ? (book.author.isEmpty ? '尚未開始' : book.author) : book.durChapterTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, color: fg.withValues(alpha: 0.65)),
                  ),
                  const SizedBox(height: 16),
                  Row(children: [
                    Expanded(child: ThinProgress(pct, track: fg.withValues(alpha: 0.15))),
                    const SizedBox(width: 10),
                    Text(_pctText(pct), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: fg.withValues(alpha: 0.8))),
                  ]),
                ]),
              ),
              const SizedBox(width: 14),
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(color: cs.primary, shape: BoxShape.circle),
                child: Icon(book.type == 1 ? Icons.headphones : Icons.play_arrow_rounded, color: Colors.white, size: 26),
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
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(color: cs.primary, borderRadius: BorderRadius.circular(10), border: Border.all(color: cs.surface, width: 2)),
      child: Text('+$n', style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w800)),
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
    final pct = _pct(book);
    return GestureDetector(
      onTap: () => continueReading(context, book),
      onLongPress: () => _bookMenu(context, book),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        LayoutBuilder(
          builder: (_, c) => Stack(clipBehavior: Clip.none, children: [
            BookCover(book: book, width: c.maxWidth),
            if (newCount > 0) Positioned(right: -6, top: -6, child: _Badge(newCount)),
            if (book.type != 0)
              Positioned(
                right: 6,
                bottom: 6,
                child: Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.5), shape: BoxShape.circle),
                  child: Icon(book.type == 1 ? Icons.headphones : Icons.photo_library_outlined, size: 13, color: Colors.white),
                ),
              ),
          ]),
        ),
        const SizedBox(height: 10),
        Text(book.name,
            maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5, height: 1.3)),
        const SizedBox(height: 6),
        if (book.durChapterTitle.isEmpty)
          Text('未讀', style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant))
        else
          Row(children: [
            Expanded(child: ThinProgress(pct)),
            const SizedBox(width: 6),
            Text(_pctText(pct), style: TextStyle(fontSize: 10.5, color: cs.onSurfaceVariant, fontWeight: FontWeight.w600)),
          ]),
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
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => continueReading(context, book),
        onLongPress: () => _bookMenu(context, book),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(children: [
            BookCover(book: book, width: 56),
            const SizedBox(width: 16),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(child: Text(book.name, style: Theme.of(context).textTheme.titleMedium, maxLines: 1, overflow: TextOverflow.ellipsis)),
                  if (newCount > 0) _Badge(newCount),
                ]),
                const SizedBox(height: 3),
                Text(book.author, style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12.5)),
                const SizedBox(height: 10),
                Text(book.durChapterTitle.isEmpty ? '尚未開始' : book.durChapterTitle,
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5)),
                const SizedBox(height: 6),
                ThinProgress(_pct(book)),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}
