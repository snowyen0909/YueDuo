import '../services/local_book.dart';
import 'package:file_picker/file_picker.dart';
import 'dart:io';
import 'package:flutter/material.dart';

import '../engine/web_book.dart';
import '../models/book.dart';
import '../services/book_cache.dart';
import '../store.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'book_detail_page.dart';
import 'shelf_manage_page.dart';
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
                      child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(_date(),
                                        style: sectionLabelOf(context)),
                                    const SizedBox(height: 6),
                                    Text(_greeting(), style: t.headlineSmall),
                                  ]),
                            ),
                            _RoundButton(
                                icon: Icons.note_add_outlined,
                                onTap: () => importLocalBooks(context)),
                            const SizedBox(width: 10),
                            _RoundButton(
                              icon: Icons.search,
                              onTap: () => Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                      builder: (_) => const SearchPage())),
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
                      message: '先到「書源」匯入書源，\n再搜尋或從「發現」找書；\n也可以匯入手機裡的 TXT／EPUB。',
                      action: Wrap(
                          spacing: 10,
                          runSpacing: 10,
                          alignment: WrapAlignment.center,
                          children: [
                            FilledButton.icon(
                              icon: const Icon(Icons.search),
                              label: const Text('搜尋書籍'),
                              onPressed: () => Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                      builder: (_) => const SearchPage())),
                            ),
                            OutlinedButton.icon(
                              icon: const Icon(Icons.note_add_outlined),
                              label: const Text('匯入本機書籍'),
                              onPressed: () => importLocalBooks(context),
                            ),
                          ]),
                    ),
                  )
                else ...[
                  if (store.getB('showContinueCard')) SliverToBoxAdapter(child: _ContinueCard(book: shelf.first)),
                  SliverToBoxAdapter(
                    child: SectionTitle(
                      '我的書架　${shelf.length}',
                      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                        IconButton(
                          tooltip: '書架管理',
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.checklist, size: 20),
                          onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const ShelfManagePage())),
                        ),
                        IconButton(
                          tooltip: grid ? '清單' : '書封',
                          visualDensity: VisualDensity.compact,
                          icon: Icon(
                              grid
                                  ? Icons.view_agenda_outlined
                                  : Icons.grid_view_outlined,
                              size: 20),
                          onPressed: () =>
                              store.set('shelfLayout', grid ? 'list' : 'grid'),
                        ),
                        IconButton(
                          tooltip: '檢查更新',
                          visualDensity: VisualDensity.compact,
                          icon: _checking
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2))
                              : const Icon(Icons.sync, size: 20),
                          onPressed: _checkUpdates,
                        ),
                      ]),
                    ),
                  ),
                  ...shelfSlivers(
                      context,
                      store.folders,
                      shelf.where((b) => b.group.isEmpty).toList(),
                      grid,
                      _newChapters),
                ],
                SliverToBoxAdapter(
                    child: SizedBox(
                        height: MediaQuery.of(context).padding.bottom + 24)),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 書架（或資料夾內）的書：格狀或清單，前面先列資料夾
List<Widget> shelfSlivers(BuildContext context, List<String> folders,
    List<Book> books, bool grid, Map<String, int> newChapters) {
  final store = AppStore.instance;
  final count = folders.length + books.length;
  Widget entry(int i, {required bool asGrid}) {
    if (i < folders.length) {
      final f = folders[i];
      return asGrid
          ? _FolderTile(name: f, books: store.booksIn(f))
          : _FolderRow(name: f, books: store.booksIn(f));
    }
    final b = books[i - folders.length];
    final n = newChapters[b.bookUrl] ?? 0;
    return _DragBook(
        book: b,
        child: asGrid
            ? _GridItem(book: b, newCount: n)
            : _ListItem(book: b, newCount: n));
  }

  if (grid) {
    return [
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(22, 4, 22, 0),
        sliver: SliverGrid(
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 124,
            mainAxisSpacing: 22,
            crossAxisSpacing: 18,
            childAspectRatio: 0.48,
          ),
          delegate: SliverChildBuilderDelegate((_, i) => entry(i, asGrid: true),
              childCount: count),
        ),
      ),
    ];
  }
  return [
    SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      sliver: SliverList.separated(
        itemCount: count,
        separatorBuilder: (_, __) => const SizedBox(height: 10),
        itemBuilder: (_, i) => entry(i, asGrid: false),
      ),
    ),
  ];
}

/// 長按拖曳書本：拖到資料夾 = 放進去；拖到另一本書 = 兩本合成新資料夾；原地放開 = 開選單
class _DragBook extends StatefulWidget {
  final Book book;
  final Widget child;
  const _DragBook({required this.book, required this.child});

  @override
  State<_DragBook> createState() => _DragBookState();
}

class _DragBookState extends State<_DragBook> {
  Offset _down = Offset.zero;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final b = widget.book;
    return Listener(
      onPointerDown: (e) => _down = e.position,
      child: DragTarget<Book>(
        onWillAcceptWithDetails: (d) =>
            d.data.bookUrl != b.bookUrl && b.group.isEmpty,
        onAcceptWithDetails: (d) async {
          final name = await askFolderName(context, '新資料夾');
          if (name == null) return;
          await AppStore.instance.moveToFolder(b, name);
          await AppStore.instance.moveToFolder(d.data, name);
        },
        builder: (context, candidates, _) => LongPressDraggable<Book>(
          data: b,
          dragAnchorStrategy: pointerDragAnchorStrategy,
          hapticFeedbackOnStart: true,
          feedback: Transform.translate(
            offset: const Offset(-40, -60),
            child: Opacity(
                opacity: 0.9,
                child: Material(
                    color: Colors.transparent,
                    child: BookCover(book: b, width: 80))),
          ),
          childWhenDragging: Opacity(opacity: 0.25, child: widget.child),
          onDraggableCanceled: (_, offset) {
            if ((offset - _down).distance < 24) _bookMenu(context, b);
          },
          child: AnimatedScale(
            scale: candidates.isNotEmpty ? 1.06 : 1,
            duration: const Duration(milliseconds: 150),
            child: candidates.isNotEmpty
                ? DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      boxShadow: [
                        BoxShadow(
                            color: cs.primary.withValues(alpha: 0.35),
                            blurRadius: 18)
                      ],
                    ),
                    child: widget.child,
                  )
                : widget.child,
          ),
        ),
      ),
    );
  }
}

Future<String?> askFolderName(BuildContext context, String initial) {
  final ctrl = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('資料夾名稱'),
      content: TextField(
          controller: ctrl,
          autofocus: true,
          onSubmitted: (v) =>
              Navigator.pop(c, v.trim().isEmpty ? null : v.trim())),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('取消')),
        FilledButton(
            onPressed: () => Navigator.pop(
                c, ctrl.text.trim().isEmpty ? null : ctrl.text.trim()),
            child: const Text('確定')),
      ],
    ),
  );
}

/// 資料夾（格狀）：四格小封面拼成一張
class _FolderTile extends StatelessWidget {
  final String name;
  final List<Book> books;
  const _FolderTile({required this.name, required this.books});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return DragTarget<Book>(
      onWillAcceptWithDetails: (d) => d.data.group != name,
      onAcceptWithDetails: (d) => AppStore.instance.moveToFolder(d.data, name),
      builder: (context, candidates, _) => GestureDetector(
        onTap: () => Navigator.push(
            context, MaterialPageRoute(builder: (_) => FolderPage(name: name))),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          LayoutBuilder(builder: (_, c) {
            final w = c.maxWidth;
            final cell = ((w - 16 - 6) / 2).floorToDouble();
            Widget at(int i) => i < books.length
                ? BookCover(book: books[i], width: cell, radius: 4)
                : SizedBox(width: cell, height: cell * 1.38);
            return AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              width: w,
              height: w * 1.38,
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: candidates.isNotEmpty
                    ? cs.primaryContainer
                    : cs.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                    color:
                        candidates.isNotEmpty ? cs.primary : Colors.transparent,
                    width: 2),
              ),
              child: Column(children: [
                Row(children: [at(0), const SizedBox(width: 6), at(1)]),
                const SizedBox(height: 6),
                Row(children: [at(2), const SizedBox(width: 6), at(3)]),
              ]),
            );
          }),
          const SizedBox(height: 10),
          Row(children: [
            Icon(Icons.folder_outlined, size: 15, color: cs.onSurfaceVariant),
            const SizedBox(width: 4),
            Expanded(
                child: Text(name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontWeight: FontWeight.w700, fontSize: 13.5))),
          ]),
          const SizedBox(height: 4),
          Text('${books.length} 本',
              style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
        ]),
      ),
    );
  }
}

/// 資料夾（清單）
class _FolderRow extends StatelessWidget {
  final String name;
  final List<Book> books;
  const _FolderRow({required this.name, required this.books});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return DragTarget<Book>(
      onWillAcceptWithDetails: (d) => d.data.group != name,
      onAcceptWithDetails: (d) => AppStore.instance.moveToFolder(d.data, name),
      builder: (context, candidates, _) => Card(
        color: candidates.isNotEmpty ? cs.primaryContainer : null,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => Navigator.push(context,
              MaterialPageRoute(builder: (_) => FolderPage(name: name))),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(children: [
              SizedBox(
                width: 56 + 16.0 * (books.take(3).length - 1).clamp(0, 2),
                height: 78,
                child: Stack(children: [
                  for (var i = books.take(3).length - 1; i >= 0; i--)
                    Positioned(
                        left: i * 16.0,
                        top: i * 2.0,
                        child: BookCover(book: books[i], width: 52, radius: 4)),
                ]),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(name,
                          style: Theme.of(context).textTheme.titleMedium),
                      const SizedBox(height: 4),
                      Text('${books.length} 本書',
                          style: TextStyle(
                              color: cs.onSurfaceVariant, fontSize: 12.5)),
                    ]),
              ),
              const Icon(Icons.chevron_right),
            ]),
          ),
        ),
      ),
    );
  }
}

/// 資料夾內容
class FolderPage extends StatelessWidget {
  final String name;
  const FolderPage({super.key, required this.name});

  @override
  Widget build(BuildContext context) {
    final store = AppStore.instance;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final books = store.booksIn(name);
        final grid = store.getS('shelfLayout') == 'grid';
        return Scaffold(
          appBar: AppBar(
            title: Text(name),
            actions: [
              PopupMenuButton<String>(
                onSelected: (v) async {
                  if (v == 'rename') {
                    final to = await askFolderName(context, name);
                    if (to != null && to != name) {
                      await store.renameFolder(name, to);
                      if (context.mounted) Navigator.pop(context);
                    }
                  } else if (v == 'dissolve') {
                    await store.dissolveFolder(name);
                    if (context.mounted) Navigator.pop(context);
                  }
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'rename', child: Text('重新命名')),
                  PopupMenuItem(value: 'dissolve', child: Text('解散資料夾（書回到書架）')),
                ],
              ),
            ],
          ),
          body: books.isEmpty
              ? const EmptyHint(
                  icon: Icons.folder_open_outlined, title: '資料夾是空的')
              : CustomScrollView(slivers: [
                  ...shelfSlivers(context, const [], books, grid, const {}),
                  const SliverToBoxAdapter(child: SizedBox(height: 40)),
                ]),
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
        child: Padding(
            padding: const EdgeInsets.all(11),
            child: Icon(icon, size: 22, color: cs.onSurface)),
      ),
    );
  }
}

String _pctText(double p) => p > 0 && p < 0.1
    ? '${(p * 100).toStringAsFixed(1)}%'
    : '${(p * 100).round()}%';

double _pct(Book b) => b.totalChapters > 0
    ? ((b.durChapterIndex + 1) / b.totalChapters).clamp(0, 1).toDouble()
    : 0;

void _openDetail(BuildContext context, Book b) => Navigator.push(
    context, MaterialPageRoute(builder: (_) => BookDetailPage(book: b)));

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
          leading: const Icon(Icons.drive_file_move_outline),
          title: const Text('移到資料夾…'),
          onTap: () async {
            Navigator.pop(c);
            final folders = store.folders.where((f) => f != b.group).toList();
            final picked = await showModalBottomSheet<String>(
              context: context,
              builder: (c2) => SafeArea(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  for (final f in folders)
                    ListTile(
                        leading: const Icon(Icons.folder_outlined),
                        title: Text(f),
                        onTap: () => Navigator.pop(c2, f)),
                  ListTile(
                    leading: const Icon(Icons.create_new_folder_outlined),
                    title: const Text('新資料夾'),
                    onTap: () async {
                      final name = await askFolderName(c2, '新資料夾');
                      if (c2.mounted) Navigator.pop(c2, name);
                    },
                  ),
                ]),
              ),
            );
            if (picked != null) await store.moveToFolder(b, picked);
          },
        ),
        if (b.group.isNotEmpty)
          ListTile(
            leading: const Icon(Icons.outbox_outlined),
            title: Text('移出「${b.group}」'),
            onTap: () {
              store.moveToFolder(b, '');
              Navigator.pop(c);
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
        if (b.origin != localOrigin)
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
          leading: Icon(Icons.delete_outline,
              color: Theme.of(context).colorScheme.error),
          title: Text('移出書架',
              style: TextStyle(color: Theme.of(context).colorScheme.error)),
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
    final sf = AppSurfaces.of(context);
    final bg = sf.heroBg;
    final fg = sf.heroFg;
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
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('繼續閱讀',
                          style: TextStyle(
                              fontSize: 12,
                              letterSpacing: 2.4,
                              fontWeight: FontWeight.w700,
                              color: cs.primary)),
                      const SizedBox(height: 8),
                      Text(book.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 21,
                              height: 1.25,
                              fontWeight: FontWeight.w800,
                              color: fg)),
                      const SizedBox(height: 4),
                      Text(
                        book.durChapterTitle.isEmpty
                            ? (book.author.isEmpty ? '尚未開始' : book.author)
                            : book.durChapterTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 13, color: fg.withValues(alpha: 0.65)),
                      ),
                      const SizedBox(height: 16),
                      Row(children: [
                        Expanded(
                            child: ThinProgress(pct,
                                track: fg.withValues(alpha: 0.15))),
                        const SizedBox(width: 10),
                        Text(_pctText(pct),
                            style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: fg.withValues(alpha: 0.8))),
                      ]),
                    ]),
              ),
              const SizedBox(width: 14),
              Container(
                width: 46,
                height: 46,
                decoration:
                    BoxDecoration(color: cs.primary, shape: BoxShape.circle),
                child: Icon(
                    book.type == 1
                        ? Icons.headphones
                        : Icons.play_arrow_rounded,
                    color: Colors.white,
                    size: 26),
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
      decoration: BoxDecoration(
          color: cs.primary,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: cs.surface, width: 2)),
      child: Text('+$n',
          style: const TextStyle(
              color: Colors.white, fontSize: 10, fontWeight: FontWeight.w800)),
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
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        LayoutBuilder(
          builder: (_, c) => Stack(clipBehavior: Clip.none, children: [
            BookCover(book: book, width: c.maxWidth),
            if (newCount > 0)
              Positioned(right: -6, top: -6, child: _Badge(newCount)),
            if (book.type != 0)
              Positioned(
                right: 6,
                bottom: 6,
                child: Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.5),
                      shape: BoxShape.circle),
                  child: Icon(
                      book.type == 1
                          ? Icons.headphones
                          : Icons.photo_library_outlined,
                      size: 13,
                      color: Colors.white),
                ),
              ),
          ]),
        ),
        const SizedBox(height: 10),
        Text(book.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
                fontWeight: FontWeight.w700, fontSize: 13.5, height: 1.3)),
        const SizedBox(height: 6),
        if (book.durChapterTitle.isEmpty)
          Text('未讀', style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant))
        else
          Row(children: [
            Expanded(child: ThinProgress(pct)),
            const SizedBox(width: 6),
            Text(_pctText(pct),
                style: TextStyle(
                    fontSize: 10.5,
                    color: cs.onSurfaceVariant,
                    fontWeight: FontWeight.w600)),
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
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(children: [
            BookCover(book: book, width: 56),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      Expanded(
                          child: Text(book.name,
                              style: Theme.of(context).textTheme.titleMedium,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis)),
                      if (newCount > 0) _Badge(newCount),
                    ]),
                    const SizedBox(height: 3),
                    Text(book.author,
                        style: TextStyle(
                            color: cs.onSurfaceVariant, fontSize: 12.5)),
                    const SizedBox(height: 10),
                    Text(
                        book.durChapterTitle.isEmpty
                            ? '尚未開始'
                            : book.durChapterTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12.5)),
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

/// 從檔案 App 選 TXT / EPUB 匯入書架
Future<void> importLocalBooks(BuildContext context) async {
  final res = await FilePicker.pickFiles(
    type: FileType.custom,
    allowedExtensions: const ['txt', 'epub'],
    allowMultiple: true,
    withData: true,
  );
  if (res == null || res.files.isEmpty || !context.mounted) return;
  showDialog(
    context: context,
    barrierDismissible: false,
    builder: (_) => const Center(child: CircularProgressIndicator()),
  );
  final ok = <String>[], failed = <String>[];
  for (final f in res.files) {
    try {
      final bytes = f.bytes ??
          (f.path != null ? await File(f.path!).readAsBytes() : null);
      if (bytes == null) throw Exception('讀不到檔案');
      final book = await LocalBook.import(f.name, bytes);
      final store = AppStore.instance;
      final old =
          store.shelf.where((b) => b.bookUrl == book.bookUrl).firstOrNull;
      if (old != null) {
        book
          ..durChapterIndex = old.durChapterIndex
          ..durChapterTitle = old.durChapterTitle
          ..durChapterPos = old.durChapterPos
          ..group = old.group;
        store.shelf.remove(old);
      }
      book.lastReadTime = DateTime.now().millisecondsSinceEpoch;
      store.shelf.insert(0, book);
      await store.saveShelf();
      ok.add('${book.name}（${book.totalChapters} 章）');
    } catch (e) {
      failed.add('${f.name}：${friendlyError(e)}');
    }
  }
  if (!context.mounted) return;
  Navigator.of(context).pop();
  toast(
      context,
      [
        if (ok.isNotEmpty) '已匯入 ${ok.join('、')}',
        if (failed.isNotEmpty) '失敗 ${failed.join('、')}'
      ].join('\n'));
}
