import '../services/local_book.dart';
import 'package:file_picker/file_picker.dart';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/web_book.dart';
import '../models/book.dart';
import '../services/book_cache.dart';
import '../services/reading_stats.dart';
import '../store.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'book_detail_page.dart';
import '../services/web_reader.dart';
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

  /// 類型篩選：null = 全部，否則是 [shelfKind] 的值
  String? _kind;

  /// 檢查書架上每本書的新章節
  Future<void> _checkUpdates() async {
    if (_checking) return;
    setState(() => _checking = true);
    final store = AppStore.instance;
    await Future.wait(store.shelf.where((b) => b.type == 0).map((b) async {
      final src = store.sourceOf(b.origin);
      final web = isWebBook(b) && b.tocUrl.isNotEmpty;
      if (src == null && !web) return;
      try {
        final List<BookChapter> toc;
        if (web) {
          toc = await WebReader.tocFrom(b.tocUrl);
        } else {
          final wb = WebBook(src!);
          final info = await wb.getBookInfo(b);
          toc = await wb.getToc(b, preloaded: info);
        }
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

  /// 「12 月 16 日・週三・今日已讀 42 分鐘」
  static String _date() {
    final n = DateTime.now();
    const w = ['一', '二', '三', '四', '五', '六', '日'];
    final sec = ReadingStats.instance.days[ReadingStats.dayKey(n)]?.seconds ?? 0;
    final read = sec < 60 ? '' : '・今日已讀 ${sec ~/ 3600 > 0 ? '${sec ~/ 3600} 小時 ' : ''}${sec % 3600 ~/ 60} 分鐘';
    return '${n.month} 月 ${n.day} 日・週${w[n.weekday - 1]}$read';
  }

  @override
  Widget build(BuildContext context) {
    final store = AppStore.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([store, ShelfSelect.instance]),
      builder: (context, _) {
        final shelf = store.shelf;
        final grid = store.getS('shelfLayout') == 'grid';
        final selecting = ShelfSelect.instance.active;
        return Scaffold(
          body: RefreshIndicator(
            onRefresh: _checkUpdates,
            child: CustomScrollView(
              slivers: [
                if (selecting)
                  SliverPersistentHeader(
                    pinned: true,
                    delegate: _PinnedHeader(
                      height: 56 + MediaQuery.of(context).padding.top,
                      child: Material(
                        color: Theme.of(context).colorScheme.surface,
                        child: SafeArea(bottom: false, child: ShelfSelectHeader(scope: shelf)),
                      ),
                    ),
                  )
                else
                  SliverToBoxAdapter(
                    child: SafeArea(
                      bottom: false,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
                        child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                          Expanded(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text(_date(), style: TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.onSurfaceVariant)),
                              const SizedBox(height: 2),
                              Text('書架', style: serifStyle(size: 30, letterSpacing: 1, color: Theme.of(context).colorScheme.onSurface)),
                            ]),
                          ),
                          _RoundButton(
                            icon: Icons.search,
                            tooltip: '搜尋',
                            onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SearchPage())),
                          ),
                          const SizedBox(width: 8),
                          _RoundButton(icon: Icons.file_download_outlined, tooltip: '匯入本機書籍', onTap: () => importLocalBooks(context)),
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
                      action: Wrap(spacing: 10, runSpacing: 10, alignment: WrapAlignment.center, children: [
                        FilledButton.icon(
                          icon: const Icon(Icons.search),
                          label: const Text('搜尋書籍'),
                          onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SearchPage())),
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
                  if (store.getB('showContinueCard') && !selecting) SliverToBoxAdapter(child: _ContinueCard(book: shelf.first)),
                  if (!selecting) SliverToBoxAdapter(child: _filterBar(context, shelf, grid)),
                  if (_kind == null)
                    ...shelfSlivers(context, store.folders, shelf.where((b) => b.group.isEmpty).toList(), grid, _newChapters)
                  else
                    ...shelfSlivers(context, const [], shelf.where((b) => shelfKind(b) == _kind).toList(), grid, _newChapters),
                ],
                SliverToBoxAdapter(child: SizedBox(height: MediaQuery.of(context).padding.bottom + 96)),
              ],
            ),
          ),
        );
      },
    );
  }

  /// 類型篩選（全部／小說／漫畫／有聲…）＋版面切換、檢查更新
  Widget _filterBar(BuildContext context, List<Book> shelf, bool grid) {
    final cs = Theme.of(context).colorScheme;
    final store = AppStore.instance;
    final kinds = <String>[];
    for (final k in shelfKinds) {
      if (shelf.any((b) => shelfKind(b) == k)) kinds.add(k);
    }
    if (_kind != null && !kinds.contains(_kind)) _kind = null;
    Widget chip(String label, String? kind) {
      final on = _kind == kind;
      return Padding(
        padding: const EdgeInsets.only(right: 8),
        child: Material(
          color: on ? cs.onSurface : cs.surfaceContainerLow,
          shape: StadiumBorder(side: BorderSide(color: on ? cs.onSurface : cs.outlineVariant)),
          child: InkWell(
            customBorder: const StadiumBorder(),
            onTap: () => setState(() => _kind = kind),
            child: Container(
              height: 36,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              alignment: Alignment.center,
              child: Text(label, style: TextStyle(fontSize: 13, color: on ? cs.surface : cs.onSurface, fontWeight: on ? FontWeight.w700 : FontWeight.w500)),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 8, 12),
      child: Row(children: [
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              chip('全部 ${shelf.length}', null),
              if (kinds.length > 1)
                for (final k in kinds) chip(k, k),
            ]),
          ),
        ),
        IconButton(
          tooltip: grid ? '改成清單' : '改成書封',
          icon: Icon(grid ? Icons.view_agenda_outlined : Icons.grid_view_outlined, size: 20, color: cs.onSurfaceVariant),
          onPressed: () => store.set('shelfLayout', grid ? 'list' : 'grid'),
        ),
        IconButton(
          tooltip: '檢查更新',
          icon: _checking
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : Icon(Icons.sync, size: 20, color: cs.onSurfaceVariant),
          onPressed: _checkUpdates,
        ),
      ]),
    );
  }
}

/// 書架篩選用的類型
const shelfKinds = ['小說', '漫畫', '有聲', '影片', 'PDF'];
String shelfKind(Book b) => switch (b.type) {
      1 => '有聲',
      2 => '漫畫',
      4 => '影片',
      pdfBookType => 'PDF',
      _ => '小說',
    };

/// 書架（或資料夾內）的書：格狀或清單，前面先列資料夾
List<Widget> shelfSlivers(BuildContext context, List<String> folders, List<Book> books, bool grid, Map<String, int> newChapters) {
  final store = AppStore.instance;
  final count = folders.length + books.length;
  Widget entry(int i, {required bool asGrid}) {
    if (i < folders.length) {
      final f = folders[i];
      return asGrid ? _FolderTile(name: f, books: store.booksIn(f)) : _FolderRow(name: f, books: store.booksIn(f));
    }
    final b = books[i - folders.length];
    final n = newChapters[b.bookUrl] ?? 0;
    return _DragBook(book: b, child: asGrid ? _GridItem(book: b, newCount: n) : _ListItem(book: b, newCount: n));
  }

  if (grid) {
    return [
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
        sliver: SliverGrid(
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 124,
            mainAxisSpacing: 18,
            crossAxisSpacing: 14,
            childAspectRatio: 0.52,
          ),
          delegate: SliverChildBuilderDelegate((_, i) => entry(i, asGrid: true), childCount: count),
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

/// 長按拖曳書本：拖到資料夾 = 放進去；拖到另一本書 = 兩本合成新資料夾；原地放開 = 進入多選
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
    final sel = ShelfSelect.instance;
    return ListenableBuilder(
      listenable: sel,
      builder: (context, _) {
        if (!sel.active) return _drag(context);
        final on = sel.has(widget.book);
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => sel.toggle(widget.book),
          child: Stack(clipBehavior: Clip.none, children: [
            AbsorbPointer(child: AnimatedOpacity(opacity: on ? 1 : 0.75, duration: const Duration(milliseconds: 120), child: widget.child)),
            Positioned(right: 6, top: 6, child: _SelectMark(on)),
          ]),
        );
      },
    );
  }

  Widget _drag(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final b = widget.book;
    return Listener(
      onPointerDown: (e) => _down = e.position,
      child: DragTarget<Book>(
        onWillAcceptWithDetails: (d) => d.data.bookUrl != b.bookUrl && b.group.isEmpty,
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
            child: Opacity(opacity: 0.9, child: Material(color: Colors.transparent, child: BookCover(book: b, width: 80))),
          ),
          childWhenDragging: Opacity(opacity: 0.25, child: widget.child),
          onDraggableCanceled: (_, offset) {
            if ((offset - _down).distance < 24) ShelfSelect.instance.start(b);
          },
          child: AnimatedScale(
            scale: candidates.isNotEmpty ? 1.06 : 1,
            duration: const Duration(milliseconds: 150),
            child: candidates.isNotEmpty
                ? DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      boxShadow: [BoxShadow(color: cs.primary.withValues(alpha: 0.35), blurRadius: 18)],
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
      content: TextField(controller: ctrl, autofocus: true, onSubmitted: (v) => Navigator.pop(c, v.trim().isEmpty ? null : v.trim())),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(c, ctrl.text.trim().isEmpty ? null : ctrl.text.trim()), child: const Text('確定')),
      ],
    ),
  );
}

/// 點資料夾：多選中就選取（或取消）整個資料夾的書，否則打開
void _openFolder(BuildContext context, String name, List<Book> books) {
  final sel = ShelfSelect.instance;
  if (sel.active) {
    sel.toggleAll(books);
  } else {
    Navigator.push(context, MaterialPageRoute(builder: (_) => FolderPage(name: name)));
  }
}

/// 資料夾在多選時的勾（整個資料夾都選了才打勾）
Widget _folderMark(List<Book> books, Widget child) => ListenableBuilder(
      listenable: ShelfSelect.instance,
      builder: (_, __) => !ShelfSelect.instance.active
          ? child
          : Stack(clipBehavior: Clip.none, children: [
              child,
              Positioned(right: 6, top: 6, child: _SelectMark(ShelfSelect.instance.hasAll(books))),
            ]),
    );

/// 資料夾（格狀）：四格小封面拼成一張
class _FolderTile extends StatelessWidget {
  final String name;
  final List<Book> books;
  const _FolderTile({required this.name, required this.books});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return _folderMark(
        books,
        DragTarget<Book>(
          onWillAcceptWithDetails: (d) => d.data.group != name,
          onAcceptWithDetails: (d) => AppStore.instance.moveToFolder(d.data, name),
          builder: (context, candidates, _) => GestureDetector(
            onTap: () => _openFolder(context, name, books),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              LayoutBuilder(builder: (_, c) {
                final w = c.maxWidth;
                final cell = ((w - 16 - 6) / 2).floorToDouble();
                Widget at(int i) =>
                    i < books.length ? BookCover(book: books[i], width: cell, radius: 4) : SizedBox(width: cell, height: cell * 1.38);
                return AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  width: w,
                  height: w * 1.38,
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: candidates.isNotEmpty ? cs.primaryContainer : cs.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: candidates.isNotEmpty ? cs.primary : Colors.transparent, width: 2),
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
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5))),
              ]),
              const SizedBox(height: 4),
              Text('${books.length} 本', style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
            ]),
          ),
        ));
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
    return _folderMark(
        books,
        DragTarget<Book>(
          onWillAcceptWithDetails: (d) => d.data.group != name,
          onAcceptWithDetails: (d) => AppStore.instance.moveToFolder(d.data, name),
          builder: (context, candidates, _) => Card(
            color: candidates.isNotEmpty ? cs.primaryContainer : null,
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => _openFolder(context, name, books),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Row(children: [
                  SizedBox(
                    width: 56 + 16.0 * (books.take(3).length - 1).clamp(0, 2),
                    height: 78,
                    child: Stack(children: [
                      for (var i = books.take(3).length - 1; i >= 0; i--)
                        Positioned(left: i * 16.0, top: i * 2.0, child: BookCover(book: books[i], width: 52, radius: 4)),
                    ]),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(name, style: Theme.of(context).textTheme.titleMedium),
                      const SizedBox(height: 4),
                      Text('${books.length} 本書', style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12.5)),
                    ]),
                  ),
                  const Icon(Icons.chevron_right),
                ]),
              ),
            ),
          ),
        ));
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
      listenable: Listenable.merge([store, ShelfSelect.instance]),
      builder: (context, _) {
        final books = store.booksIn(name);
        final grid = store.getS('shelfLayout') == 'grid';
        final sel = ShelfSelect.instance;
        return PopScope(
            canPop: !sel.active,
            onPopInvokedWithResult: (did, _) {
              if (!did) sel.end();
            },
            child: Scaffold(
              bottomNavigationBar: sel.active ? const ShelfActionBar() : null,
              appBar: sel.active
                  ? PreferredSize(
                      preferredSize: const Size.fromHeight(56),
                      child: SafeArea(bottom: false, child: ShelfSelectHeader(scope: books, title: name)),
                    )
                  : AppBar(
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
                  ? const EmptyHint(icon: Icons.folder_open_outlined, title: '資料夾是空的')
                  : CustomScrollView(slivers: [
                      ...shelfSlivers(context, const [], books, grid, const {}),
                      const SliverToBoxAdapter(child: SizedBox(height: 40)),
                    ]),
            ));
      },
    );
  }
}

class _PinnedHeader extends SliverPersistentHeaderDelegate {
  final double height;
  final Widget child;
  _PinnedHeader({required this.height, required this.child});

  @override
  double get minExtent => height;
  @override
  double get maxExtent => height;
  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) => child;
  @override
  bool shouldRebuild(_PinnedHeader old) => true;
}

class _RoundButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;
  final String? tooltip;
  const _RoundButton({required this.icon, required this.onTap, this.tooltip});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final b = Material(
      color: cs.surfaceContainerLow,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: SizedBox(width: 44, height: 44, child: Icon(icon, size: 21, color: cs.onSurface)),
      ),
    );
    return tooltip == null ? b : Tooltip(message: tooltip!, child: b);
  }
}

/// 書架上書名下面那行：有更新 > 讀到第幾章 > 未開始
String _shelfStatus(Book b, int newCount, double pct) {
  if (newCount > 0) return '$newCount ${b.type == 2 ? '話' : '章'}更新';
  if (b.durChapterTitle.isEmpty) return '未開始';
  final unit = b.type == 2 ? '話' : '章';
  if (b.totalChapters > 0) return '讀到 ${b.durChapterIndex + 1} / ${b.totalChapters} $unit';
  return '讀到 ${_pctText(pct)}';
}

/// 「有更新」用的磚紅色
const updateColor = Color(0xFFB4532A);

String _pctText(double p) => p > 0 && p < 0.1 ? '${(p * 100).toStringAsFixed(1)}%' : '${(p * 100).round()}%';

double _pct(Book b) => b.totalChapters > 0 ? ((b.durChapterIndex + 1) / b.totalChapters).clamp(0, 1).toDouble() : 0;

void _openDetail(BuildContext context, Book b) => Navigator.push(context, MaterialPageRoute(builder: (_) => BookDetailPage(book: b)));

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
                    ListTile(leading: const Icon(Icons.folder_outlined), title: Text(f), onTap: () => Navigator.pop(c2, f)),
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
    final sf = AppSurfaces.of(context);
    final bg = sf.heroBg;
    final fg = sf.heroFg;
    // 深色卡片上用琥珀色當重點；淺色卡片（自訂配色）用主色
    final hot = bg.computeLuminance() < 0.3 ? amber : Theme.of(context).colorScheme.primary;
    final pct = _pct(book);
    final left = book.totalChapters > 0 ? book.totalChapters - book.durChapterIndex - 1 : 0;
    final status = [
      if (book.durChapterTitle.isNotEmpty) _pctText(pct),
      if (book.durChapterTitle.isNotEmpty && left > 0) '還有 $left ${book.type == 2 ? '話' : '章'}',
      if (book.durChapterTitle.isEmpty) '還沒開始讀',
    ].join('・');
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
      child: Material(
        color: bg,
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => continueReading(context, book),
          onLongPress: () => ShelfSelect.instance.start(book),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              BookCover(book: book, width: 76),
              const SizedBox(width: 16),
              Expanded(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 105),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(book.type == 1 ? '繼續收聽' : '繼續閱讀',
                        style: TextStyle(fontSize: 12, letterSpacing: 2, color: fg.withValues(alpha: 0.72))),
                    const SizedBox(height: 4),
                    Text(book.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: serifStyle(size: 20, color: fg)),
                    const SizedBox(height: 2),
                    Text(
                      book.durChapterTitle.isEmpty ? (book.author.isEmpty ? book.originName : book.author) : book.durChapterTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 13, color: fg.withValues(alpha: 0.82)),
                    ),
                    const SizedBox(height: 10),
                    Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          ThinProgress(pct, color: hot, track: fg.withValues(alpha: 0.18)),
                          const SizedBox(height: 6),
                          Text(status, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: fg.withValues(alpha: 0.82))),
                        ]),
                      ),
                      const SizedBox(width: 12),
                      FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: hot,
                          foregroundColor: AppSurfaces.onColor(hot),
                          minimumSize: const Size(0, 44),
                          padding: const EdgeInsets.symmetric(horizontal: 18),
                          shape: const StadiumBorder(),
                        ),
                        onPressed: () => continueReading(context, book),
                        child: Text(book.durChapterTitle.isEmpty ? '開始' : '繼續'),
                      ),
                    ]),
                  ]),
                ),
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
      constraints: const BoxConstraints(minWidth: 22),
      height: 22,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      alignment: Alignment.center,
      decoration: BoxDecoration(color: updateColor, borderRadius: BorderRadius.circular(11), border: Border.all(color: cs.surface, width: 1.5)),
      child: Text('$n', style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w800)),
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
        const SizedBox(height: 8),
        Text(book.name,
            maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5, height: 1.3)),
        const SizedBox(height: 3),
        Text(_shelfStatus(book, newCount, pct),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11, color: newCount > 0 ? updateColor : cs.onSurfaceVariant, fontWeight: newCount > 0 ? FontWeight.w700 : FontWeight.w400)),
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
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(
                      child: Text(book.name, style: Theme.of(context).textTheme.titleMedium, maxLines: 1, overflow: TextOverflow.ellipsis)),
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

/// 從檔案 App 選 TXT / EPUB 匯入書架
Future<void> importLocalBooks(BuildContext context) async {
  final res = await FilePicker.pickFiles(
    type: FileType.custom,
    allowedExtensions: localBookExtensions,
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
      final bytes = f.bytes ?? (f.path != null ? await File(f.path!).readAsBytes() : null);
      if (bytes == null) throw Exception('讀不到檔案');
      final book = await LocalBook.import(f.name, bytes);
      final store = AppStore.instance;
      final old = store.shelf.where((b) => b.bookUrl == book.bookUrl).firstOrNull;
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
  toast(context, [if (ok.isNotEmpty) '已匯入 ${ok.join('、')}', if (failed.isNotEmpty) '失敗 ${failed.join('、')}'].join('\n'));
}

// ───────────────────────── 書架多選 ─────────────────────────

/// 長按書本放開就進入多選；書架和資料夾頁共用
class ShelfSelect extends ChangeNotifier {
  ShelfSelect._();
  static final instance = ShelfSelect._();

  Set<String>? _sel;
  bool get active => _sel != null;
  int get count => _sel?.length ?? 0;
  bool has(Book b) => _sel?.contains(b.bookUrl) ?? false;
  bool hasAll(Iterable<Book> bs) => bs.isNotEmpty && bs.every(has);

  List<Book> get books => AppStore.instance.shelf.where(has).toList();

  void start(Book b) {
    _sel = {b.bookUrl};
    HapticFeedback.selectionClick();
    notifyListeners();
  }

  void toggle(Book b) {
    final s = _sel;
    if (s == null) return;
    s.contains(b.bookUrl) ? s.remove(b.bookUrl) : s.add(b.bookUrl);
    notifyListeners();
  }

  /// 全部選了就全部取消，否則全選
  void toggleAll(Iterable<Book> bs) {
    final s = _sel;
    if (s == null) return;
    if (hasAll(bs)) {
      s.removeAll(bs.map((b) => b.bookUrl));
    } else {
      s.addAll(bs.map((b) => b.bookUrl));
    }
    notifyListeners();
  }

  void end() {
    if (_sel == null) return;
    _sel = null;
    notifyListeners();
  }
}

/// 多選時書封右上角的勾
class _SelectMark extends StatelessWidget {
  final bool on;
  const _SelectMark(this.on);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      width: 24,
      height: 24,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: on ? cs.primary : Colors.black.withValues(alpha: 0.28),
        border: Border.all(color: Colors.white, width: 1.6),
      ),
      child: on ? Icon(Icons.check, size: 15, color: cs.onPrimary) : null,
    );
  }
}

/// 多選時的頂部：全選／已選幾本／完成
class ShelfSelectHeader extends StatelessWidget {
  final List<Book> scope;
  final String title;
  const ShelfSelectHeader({super.key, required this.scope, this.title = '全部書籍'});

  @override
  Widget build(BuildContext context) {
    final sel = ShelfSelect.instance;
    final cs = Theme.of(context).colorScheme;
    return SizedBox(
      height: 56,
      child: Row(children: [
        TextButton(
          onPressed: () => sel.toggleAll(scope),
          child: Text(sel.hasAll(scope) ? '取消全選' : '全選'),
        ),
        Expanded(
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            Text('已選擇 ${sel.count} 本書', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
          ]),
        ),
        TextButton(onPressed: sel.end, child: const Text('完成')),
      ]),
    );
  }
}

/// 多選時取代底部導覽列的操作列
class ShelfActionBar extends StatelessWidget {
  const ShelfActionBar({super.key});

  Future<void> _move(BuildContext context) async {
    final store = AppStore.instance;
    final books = ShelfSelect.instance.books;
    final picked = await showModalBottomSheet<String>(
      context: context,
      builder: (c) => SafeArea(
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            for (final f in store.folders)
              ListTile(leading: const Icon(Icons.folder_outlined), title: Text(f), onTap: () => Navigator.pop(c, f)),
            ListTile(
              leading: const Icon(Icons.create_new_folder_outlined),
              title: const Text('新資料夾'),
              onTap: () async {
                final name = await askFolderName(c, '新資料夾');
                if (c.mounted) Navigator.pop(c, name);
              },
            ),
            if (books.any((b) => b.group.isNotEmpty))
              ListTile(leading: const Icon(Icons.outbox_outlined), title: const Text('移出資料夾'), onTap: () => Navigator.pop(c, '')),
          ]),
        ),
      ),
    );
    if (picked == null) return;
    for (final b in books) {
      await store.moveToFolder(b, picked);
    }
    ShelfSelect.instance.end();
    if (context.mounted) toast(context, picked.isEmpty ? '已移出資料夾' : '已移到「$picked」');
  }

  Future<void> _top(BuildContext context) async {
    final store = AppStore.instance;
    final books = ShelfSelect.instance.books;
    store.shelf.removeWhere(ShelfSelect.instance.has);
    store.shelf.insertAll(0, books);
    await store.saveShelf();
    ShelfSelect.instance.end();
  }

  Future<void> _clearCache(BuildContext context) async {
    final books = ShelfSelect.instance.books.where((b) => b.origin != localOrigin).toList();
    for (final b in books) {
      await BookCache.clear(b);
    }
    ShelfSelect.instance.end();
    if (context.mounted) toast(context, '已清除 ${books.length} 本書的離線快取');
  }

  Future<void> _remove(BuildContext context) async {
    final books = ShelfSelect.instance.books;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(books.length == 1 ? '把《${books.first.name}》移出書架？' : '把 ${books.length} 本書移出書架？'),
        content: const Text('閱讀進度會一起刪除。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(c).colorScheme.error),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('移出'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    for (final b in books) {
      await AppStore.instance.removeFromShelf(b);
    }
    ShelfSelect.instance.end();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: ShelfSelect.instance,
      builder: (context, _) {
        final n = ShelfSelect.instance.count;
        Widget action(IconData icon, String label, Future<void> Function(BuildContext)? onTap, {Color? color}) {
          final enabled = onTap != null && n > 0;
          final c = enabled ? (color ?? cs.onSurface) : Theme.of(context).disabledColor;
          return Expanded(
            child: InkWell(
              onTap: enabled ? () => onTap(context) : null,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Icon(icon, color: c),
                  const SizedBox(height: 4),
                  Text(label, style: TextStyle(fontSize: 12, color: c)),
                ]),
              ),
            ),
          );
        }

        return Material(
          color: cs.surfaceContainerLow,
          child: SafeArea(
            top: false,
            child: Container(
              decoration: BoxDecoration(border: Border(top: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.5)))),
              child: Row(children: [
                action(Icons.info_outline, '詳情', n == 1 ? (c) async => _bookMenu(c, ShelfSelect.instance.books.first) : null),
                action(Icons.drive_file_move_outline, '移到資料夾', _move),
                action(Icons.vertical_align_top, '置頂', _top),
                action(Icons.cleaning_services_outlined, '清快取', _clearCache),
                action(Icons.delete_outline, '移出書架', _remove, color: cs.error),
              ]),
            ),
          ),
        );
      },
    );
  }
}
