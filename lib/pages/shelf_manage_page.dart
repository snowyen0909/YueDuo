import 'package:flutter/material.dart';

import '../models/book.dart';
import '../services/book_cache.dart';
import '../store.dart';
import '../ui/widgets.dart';
import 'bookshelf_page.dart' show askFolderName;

/// 書架管理：多選書本，一次移到資料夾、置頂、清快取或移出書架；也可以拖曳排序
class ShelfManagePage extends StatefulWidget {
  const ShelfManagePage({super.key});

  @override
  State<ShelfManagePage> createState() => _ShelfManagePageState();
}

class _ShelfManagePageState extends State<ShelfManagePage> {
  final store = AppStore.instance;
  final _sel = <String>{};

  /// 篩選：'' 全部、'__none' 沒有資料夾、其他是資料夾名
  String _folder = '';

  List<Book> get _list => store.shelf.where((b) {
        if (_folder.isEmpty) return true;
        if (_folder == '__none') return b.group.isEmpty;
        return b.group == _folder;
      }).toList();

  List<Book> get _selected => store.shelf.where((b) => _sel.contains(b.bookUrl)).toList();

  Future<void> _move() async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      builder: (c) => SafeArea(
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
          ListTile(leading: const Icon(Icons.outbox_outlined), title: const Text('不放資料夾'), onTap: () => Navigator.pop(c, '')),
        ]),
      ),
    );
    if (picked == null) return;
    for (final b in _selected) {
      await store.moveToFolder(b, picked);
    }
    _done(picked.isEmpty ? '已移出資料夾' : '已移到「$picked」');
  }

  Future<void> _top() async {
    final picked = _selected;
    store.shelf.removeWhere((b) => _sel.contains(b.bookUrl));
    store.shelf.insertAll(0, picked);
    await store.saveShelf();
    _done('已移到最前面');
  }

  Future<void> _clearCache() async {
    final list = _selected.where((b) => b.origin != 'local').toList();
    for (final b in list) {
      await BookCache.clear(b);
    }
    _done('已清除 ${list.length} 本書的快取');
  }

  Future<void> _remove() async {
    final list = _selected;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('把 ${list.length} 本書移出書架？'),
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
    for (final b in list) {
      await store.removeFromShelf(b);
    }
    _sel.clear();
    _done('已移出 ${list.length} 本');
  }

  void _done(String msg) {
    if (!mounted) return;
    setState(() {});
    toast(context, msg);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final list = _list;
        final all = list.isNotEmpty && list.every((b) => _sel.contains(b.bookUrl));
        final none = _sel.isEmpty;
        // 只有「全部」而且沒有篩選時才能拖曳排序
        final canReorder = _folder.isEmpty;
        Widget tile(Book b, int i) => ListTile(
              key: ValueKey(b.bookUrl),
              leading: Row(mainAxisSize: MainAxisSize.min, children: [
                Checkbox(value: _sel.contains(b.bookUrl), onChanged: (_) => setState(() => _toggle(b))),
                BookCover(book: b, width: 34, radius: 4),
              ]),
              title: Text(b.name, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                [b.author, if (b.group.isNotEmpty) '資料夾：${b.group}', b.originName].where((e) => e.isNotEmpty).join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: canReorder ? ReorderableDragStartListener(index: i, child: const Icon(Icons.drag_handle)) : null,
              onTap: () => setState(() => _toggle(b)),
            );
        return Scaffold(
          appBar: AppBar(
            title: Text(none ? '書架管理' : '已選 ${_sel.length} 本'),
            actions: [
              TextButton(
                onPressed: list.isEmpty
                    ? null
                    : () => setState(() {
                          if (all) {
                            _sel.removeAll(list.map((b) => b.bookUrl));
                          } else {
                            _sel.addAll(list.map((b) => b.bookUrl));
                          }
                        }),
                child: Text(all ? '取消全選' : '全選'),
              ),
              TextButton(
                onPressed: list.isEmpty
                    ? null
                    : () => setState(() {
                          for (final b in list) {
                            _toggle(b);
                          }
                        }),
                child: const Text('反選'),
              ),
            ],
          ),
          body: MaxWidth(
            child: Column(children: [
              SizedBox(
                height: 48,
                child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12), children: [
                  for (final (v, l) in [('', '全部 ${store.shelf.length}'), ('__none', '未分類'), for (final f in store.folders) (f, f)])
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(label: Text(l), selected: _folder == v, onSelected: (_) => setState(() => _folder = v)),
                    ),
                ]),
              ),
              Expanded(
                child: canReorder
                    ? ReorderableListView.builder(
                        buildDefaultDragHandles: false,
                        itemCount: list.length,
                        onReorder: (from, to) {
                          if (to > from) to--;
                          final b = store.shelf.removeAt(from);
                          store.shelf.insert(to, b);
                          store.saveShelf();
                        },
                        itemBuilder: (_, i) => tile(list[i], i),
                      )
                    : ListView.builder(itemCount: list.length, itemBuilder: (_, i) => tile(list[i], i)),
              ),
            ]),
          ),
          bottomNavigationBar: SafeArea(
            child: Container(
              decoration: BoxDecoration(border: Border(top: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.5)))),
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
                _Action(icon: Icons.drive_file_move_outline, label: '移到資料夾', onTap: none ? null : _move),
                _Action(icon: Icons.vertical_align_top, label: '置頂', onTap: none ? null : _top),
                _Action(icon: Icons.cleaning_services_outlined, label: '清快取', onTap: none ? null : _clearCache),
                _Action(icon: Icons.delete_outline, label: '移出書架', onTap: none ? null : _remove, color: cs.error),
              ]),
            ),
          ),
        );
      },
    );
  }

  void _toggle(Book b) => _sel.contains(b.bookUrl) ? _sel.remove(b.bookUrl) : _sel.add(b.bookUrl);
}

class _Action extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final Color? color;
  const _Action({required this.icon, required this.label, this.onTap, this.color});

  @override
  Widget build(BuildContext context) {
    final c = onTap == null ? Theme.of(context).disabledColor : (color ?? Theme.of(context).colorScheme.onSurface);
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, color: c),
          const SizedBox(height: 3),
          Text(label, style: TextStyle(fontSize: 12, color: c)),
        ]),
      ),
    );
  }
}
