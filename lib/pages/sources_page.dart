import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import 'aidoku_page.dart';
import 'source_editor_page.dart';
import 'package:flutter/services.dart';

import '../models/book_source.dart';
import '../services/app_locale.dart';
import '../services/backup.dart';
import '../services/deep_link.dart' show showImportPreview;
import '../store.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'cookie_page.dart';
import 'login_page.dart';

class SourcesPage extends StatefulWidget {
  const SourcesPage({super.key});

  @override
  State<SourcesPage> createState() => _SourcesPageState();
}

class _SourcesPageState extends State<SourcesPage> {
  String _query = '';
  String _group = '';

  /// 多選模式：選到的書源網址（null = 沒有在多選）
  Set<String>? _sel;

  void _toggle(BookSource s) => setState(() {
        final sel = _sel ??= {};
        sel.contains(s.url) ? sel.remove(s.url) : sel.add(s.url);
      });

  List<BookSource> get _selected => store.sources.where((s) => _sel?.contains(s.url) ?? false).toList();

  Future<void> _bulk(String action) async {
    final targets = _selected;
    if (targets.isEmpty) {
      toast(context, '還沒有選書源');
      return;
    }
    switch (action) {
      case 'on':
      case 'off':
        for (final s in targets) {
          s.enabled = action == 'on';
        }
      case 'group':
        final name = await _askGroup(targets);
        if (name == null) return;
        for (final s in targets) {
          s.raw['bookSourceGroup'] = name;
        }
      case 'hide':
      case 'unhide':
        await store.setHidden(targets, action == 'hide');
        if (mounted) {
          toast(context, action == 'hide' ? '已隱藏 ${targets.length} 個書源（仍可搜尋、閱讀）' : '已取消隱藏 ${targets.length} 個書源');
          setState(() => _sel = null);
        }
        return;
      case 'save':
        await _saveFile(targets);
        return;
      case 'export':
        await Clipboard.setData(ClipboardData(text: const JsonEncoder.withIndent('  ').convert(targets.map((e) => e.toJson()).toList())));
        if (mounted) toast(context, '已複製 ${targets.length} 個書源的 JSON');
        return;
      case 'delete':
        final ok = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            title: Text('刪除 ${targets.length} 個書源？'),
            content: const Text('刪除後無法復原（可以重新匯入）。'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('取消')),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: Theme.of(c).colorScheme.error),
                onPressed: () => Navigator.pop(c, true),
                child: const Text('刪除'),
              ),
            ],
          ),
        );
        if (ok != true) return;
        final urls = targets.map((e) => e.url).toSet();
        store.sources.removeWhere((e) => urls.contains(e.url));
        _sel = {};
    }
    await store.saveSources();
    if (mounted) toast(context, '已處理 ${targets.length} 個書源');
  }

  /// 書源匯出成 JSON 檔（Legado 可以直接匯入）
  Future<void> _saveFile(List<BookSource> targets) async {
    if (targets.isEmpty) return;
    final n = DateTime.now();
    final name = '書源_${targets.length}個_${n.year}${n.month.toString().padLeft(2, '0')}${n.day.toString().padLeft(2, '0')}.json';
    final ok = await Backup.saveText(name, const JsonEncoder.withIndent('  ').convert(targets.map((e) => e.toJson()).toList()), title: '匯出書源');
    if (ok && mounted) toast(context, '已匯出 ${targets.length} 個書源');
  }

  Future<String?> _askGroup(List<BookSource> targets) {
    final c = TextEditingController(text: targets.first.group);
    return showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('設定 ${targets.length} 個書源的分組'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          TextField(controller: c, autofocus: true, decoration: const InputDecoration(hintText: '多個分組用逗號分隔，留空＝不分組')),
          const SizedBox(height: 12),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final g in store.groups) ActionChip(label: Text(g), onPressed: () => c.text = g),
          ]),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(d, c.text.trim()), child: const Text('確定')),
        ],
      ),
    );
  }

  AppStore get store => AppStore.instance;

  /// 顯示隱藏的書源（只在這次瀏覽有效）
  bool _showHidden = false;

  List<BookSource> get _filtered {
    final hidden = store.hiddenSources;
    return store.sources.where((s) {
        if (!_showHidden && hidden.contains(s.url)) return false;
        if (_group == '__off') return !s.enabled;
        if (_group.isNotEmpty && !s.group.contains(_group)) return false;
        if (_query.isEmpty) return true;
        final q = _query.toLowerCase();
        return s.name.toLowerCase().contains(q) || s.url.toLowerCase().contains(q) || s.group.toLowerCase().contains(q);
      }).toList();
  }

  // ───────────────────────── 匯入 ─────────────────────────

  Future<void> _confirmAndImport(Future<List<BookSource>> Function() load) async {
    showDialog(context: context, barrierDismissible: false, builder: (_) => const Center(child: CircularProgressIndicator()));
    List<BookSource> list;
    try {
      list = await load();
    } catch (e) {
      if (mounted) {
        Navigator.pop(context);
        toast(context, '匯入失敗：${friendlyError(e)}');
      }
      return;
    }
    if (!mounted) return;
    Navigator.pop(context);
    if (list.isEmpty) {
      toast(context, '沒有找到書源');
      return;
    }
    final ok = await showImportPreview(context, list, const []);
    if (ok != true || !mounted) return;
    try {
      final n = await store.importBookSources(list);
      if (mounted) toast(context, '匯入 $n 個書源');
    } catch (e) {
      if (mounted) toast(context, '匯入失敗：${friendlyError(e)}');
    }
  }

  Future<void> _importFile() async {
    final r = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['json', 'txt'],
      withData: true,
      allowMultiple: true,
    );
    if (r == null || r.files.isEmpty) return;
    await _confirmAndImport(() async {
      final out = <BookSource>[];
      for (final f in r.files) {
        final bytes = f.bytes;
        if (bytes == null) continue;
        final text = utf8.decode(bytes, allowMalformed: true).replaceFirst('﻿', '');
        out.addAll(BookSource.parseList(text));
      }
      if (out.isEmpty) throw const FormatException('檔案裡沒有找到書源（需要 Legado 書源 JSON）');
      return out;
    });
  }

  Future<void> _importUrl() async {
    final ctrl = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('從網址匯入'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'https://… 或 legado://import/…'),
          minLines: 1,
          maxLines: 3,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(c, ctrl.text), child: const Text('下一步')),
        ],
      ),
    );
    if (text != null && text.trim().isNotEmpty) {
      await _confirmAndImport(() => store.parseSourceInput(text));
    }
  }

  Future<void> _importClipboard() async {
    final data = await Clipboard.getData('text/plain');
    final text = data?.text ?? '';
    if (text.trim().isEmpty) {
      if (mounted) toast(context, '剪貼簿是空的');
      return;
    }
    await _confirmAndImport(() => store.parseSourceInput(text));
  }

  void _importMenu() {
    showModalBottomSheet(
      context: context,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const Icon(Icons.folder_open_outlined),
            title: const Text('本機檔案'),
            subtitle: const Text('選擇 .json / .txt 書源檔（可多選）'),
            onTap: () {
              Navigator.pop(c);
              _importFile();
            },
          ),
          ListTile(
            leading: const Icon(Icons.link),
            title: const Text('網址'),
            subtitle: const Text('書源訂閱網址或 legado:// 匯入連結'),
            onTap: () {
              Navigator.pop(c);
              _importUrl();
            },
          ),
          ListTile(
            leading: const Icon(Icons.content_paste),
            title: const Text('剪貼簿'),
            subtitle: const Text('已複製的書源 JSON 或網址'),
            onTap: () {
              Navigator.pop(c);
              _importClipboard();
            },
          ),
          ListTile(
            leading: const Icon(Icons.extension_outlined),
            title: const Text('Aidoku 漫畫源'),
            subtitle: const Text('安裝 Aidoku 社群書源（.aix）'),
            onTap: () {
              Navigator.pop(c);
              Navigator.push(context, MaterialPageRoute(builder: (_) => const AidokuSourcesPage()));
            },
          ),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.post_add),
            title: const Text('新建書源'),
            subtitle: const Text('自己寫規則，可邊寫邊除錯'),
            onTap: () {
              Navigator.pop(c);
              Navigator.push(context, MaterialPageRoute(builder: (_) => const SourceEditorPage()));
            },
          ),
        ]),
      ),
    );
  }

  // ───────────────────────── 單一書源 ─────────────────────────

  void _sourceMenu(BookSource s) {
    final kind = loginKindOf(s);
    showModalBottomSheet(
      context: context,
      builder: (c) => SafeArea(
        child: StatefulBuilder(
          builder: (c, setSheet) => Column(mainAxisSize: MainAxisSize.min, children: [
            ListTile(
              title: Text(s.name, style: const TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text([s.url, if (s.comment.isNotEmpty) s.comment].join('\n'), maxLines: 3, overflow: TextOverflow.ellipsis),
            ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.edit_note),
              title: const Text('編輯書源'),
              onTap: () {
                Navigator.pop(c);
                Navigator.push(context, MaterialPageRoute(builder: (_) => SourceEditorPage(source: s)));
              },
            ),
            if (kind != LoginKind.none)
              ListTile(
                leading: const Icon(Icons.login),
                title: Text(kind == LoginKind.web ? '網頁登入' : '帳號登入'),
                onTap: () {
                  Navigator.pop(c);
                  openLogin(context, s);
                },
              ),
            ListTile(
              leading: const Icon(Icons.cookie_outlined),
              title: const Text('編輯 Cookie'),
              onTap: () {
                Navigator.pop(c);
                editCookieDialog(context, s.url);
              },
            ),
            if (s.exploreUrl.isNotEmpty)
              SwitchListTile(
                secondary: const Icon(Icons.explore_outlined),
                title: const Text('顯示在發現頁'),
                value: s.enabledExplore,
                onChanged: (v) {
                  s.enabledExplore = v;
                  store.saveSources();
                  setSheet(() {});
                },
              ),
            ListTile(
              leading: const Icon(Icons.copy),
              title: const Text('複製書源 JSON'),
              onTap: () {
                Clipboard.setData(ClipboardData(text: const JsonEncoder.withIndent('  ').convert(s.toJson())));
                Navigator.pop(c);
                toast(context, '已複製');
              },
            ),
            ListTile(
              leading: Icon(Icons.delete_outline, color: Theme.of(context).colorScheme.error),
              title: Text('刪除', style: TextStyle(color: Theme.of(context).colorScheme.error)),
              onTap: () {
                store.sources.removeWhere((e) => e.url == s.url);
                store.saveSources();
                Navigator.pop(c);
              },
            ),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final list = _filtered;
        final enabled = store.sources.where((s) => s.enabled).length;
        return Scaffold(
          appBar: _sel != null
              ? AppBar(
                  toolbarHeight: 64,
                  leading: IconButton(icon: const Icon(Icons.close), onPressed: () => setState(() => _sel = null)),
                  title: Text(tr('已選 ${_sel!.length}')),
                  actions: [
                    IconButton(
                      tooltip: tr('全選／取消全選'),
                      icon: const Icon(Icons.select_all),
                      onPressed: () => setState(() {
                        final urls = list.map((e) => e.url).toSet();
                        _sel!.containsAll(urls) ? _sel!.removeAll(urls) : _sel!.addAll(urls);
                      }),
                    ),
                    IconButton(tooltip: tr('刪除'), icon: Icon(Icons.delete_outline, color: cs.error), onPressed: () => _bulk('delete')),
                    PopupMenuButton<String>(
                      icon: const Icon(Icons.more_vert),
                      onSelected: _bulk,
                      itemBuilder: (_) => [
                        PopupMenuItem(value: 'on', child: ListTile(leading: const Icon(Icons.toggle_on_outlined), title: Text(tr('啟用')))),
                        PopupMenuItem(value: 'off', child: ListTile(leading: const Icon(Icons.toggle_off_outlined), title: Text(tr('停用')))),
                        PopupMenuItem(value: 'group', child: ListTile(leading: const Icon(Icons.label_outline), title: Text(tr('設定分組')))),
                        PopupMenuItem(value: 'hide', child: ListTile(leading: const Icon(Icons.visibility_off_outlined), title: Text(tr('隱藏')))),
                        PopupMenuItem(value: 'unhide', child: ListTile(leading: const Icon(Icons.visibility_outlined), title: Text(tr('取消隱藏')))),
                        PopupMenuItem(value: 'save', child: ListTile(leading: const Icon(Icons.file_download_outlined), title: Text(tr('匯出成檔案')))),
                        PopupMenuItem(value: 'export', child: ListTile(leading: const Icon(Icons.copy), title: Text(tr('複製 JSON')))),
                      ],
                    ),
                  ],
                )
              : AppBar(
                  toolbarHeight: 64,
                  title: Text(tr('書源'), style: Theme.of(context).textTheme.headlineSmall),
                  actions: [
                    IconButton(
                      tooltip: tr('Aidoku 漫畫源'),
                      icon: const Icon(Icons.extension_outlined),
                      onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const AidokuSourcesPage())),
                    ),
                    IconButton(
                      tooltip: tr('多選整理'),
                      icon: const Icon(Icons.checklist),
                      onPressed: store.sources.isEmpty ? null : () => setState(() => _sel = {}),
                    ),
                    PopupMenuButton<String>(
                      icon: const Icon(Icons.more_vert),
                      onSelected: (v) async {
                        final targets = list;
                        if (v == 'delOff' || v == 'clear') {
                          final n = v == 'clear' ? store.sources.length : store.sources.where((s) => !s.enabled).length;
                          final ok = await showDialog<bool>(
                            context: context,
                            builder: (c) => AlertDialog(
                              title: Text('刪除 $n 個書源？'),
                              actions: [
                                TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('取消')),
                                FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('刪除')),
                              ],
                            ),
                          );
                          if (ok != true) return;
                        }
                        switch (v) {
                          case 'on':
                            for (final s in targets) {
                              s.enabled = true;
                            }
                          case 'off':
                            for (final s in targets) {
                              s.enabled = false;
                            }
                          case 'save':
                            await _saveFile(targets);
                            return;
                          case 'showHidden':
                            setState(() => _showHidden = !_showHidden);
                            return;
                          case 'delOff':
                            store.sources.removeWhere((s) => !s.enabled);
                          case 'clear':
                            store.sources.clear();
                        }
                        await store.saveSources();
                      },
                      itemBuilder: (_) => [
                        if (store.hiddenSources.isNotEmpty)
                          PopupMenuItem(
                            value: 'showHidden',
                            child: Text(_showHidden ? '不顯示隱藏的書源' : '顯示隱藏的書源（${store.hiddenSources.length}）'),
                          ),
                        const PopupMenuItem(value: 'on', child: Text('啟用目前清單')),
                        const PopupMenuItem(value: 'off', child: Text('停用目前清單')),
                        const PopupMenuItem(value: 'save', child: Text('匯出目前清單成檔案')),
                        const PopupMenuDivider(),
                        const PopupMenuItem(value: 'delOff', child: Text('刪除所有停用的書源')),
                        const PopupMenuItem(value: 'clear', child: Text('清空所有書源')),
                      ],
                    ),
                  ],
                ),
          floatingActionButton: _sel != null
              ? null
              : Padding(
                  padding: EdgeInsets.only(bottom: MediaQuery.of(context).padding.bottom),
                  child: FloatingActionButton.extended(
                    backgroundColor: cs.inverseSurface,
                    foregroundColor: cs.onInverseSurface,
                    elevation: 2,
                    onPressed: _importMenu,
                    icon: const Icon(Icons.add),
                    label: const Text('匯入書源'),
                  ),
                ),
          body: store.sources.isEmpty
              ? EmptyHint(
                  icon: Icons.hub_outlined,
                  title: '還沒有書源',
                  message: '書源決定能從哪些網站找書。',
                  action: FilledButton.icon(icon: const Icon(Icons.add), label: const Text('匯入書源'), onPressed: _importMenu),
                )
              : Column(children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: TextField(
                      onChanged: (v) => setState(() => _query = v.trim()),
                      decoration: InputDecoration(
                        hintText: '搜尋 ${store.sources.length} 個書源（啟用 $enabled）',
                        prefixIcon: const Icon(Icons.search),
                        isDense: true,
                      ),
                    ),
                  ),
                  SizedBox(
                    height: 42,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      children: [
                        for (final g in ['', ...store.groups, '__off'])
                          Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: ChoiceChip(
                              label: Text(g.isEmpty ? '全部' : (g == '__off' ? '已停用' : g)),
                              selected: _group == g,
                              showCheckmark: false,
                              onSelected: (_) => setState(() => _group = g),
                            ),
                          ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: ListView(
                      padding: EdgeInsets.fromLTRB(0, 8, 0, MediaQuery.of(context).padding.bottom + 90),
                      children: [
                        if (list.isNotEmpty)
                          GroupCard(children: [
                            for (final s in list)
                              ListTile(
                                onTap: () => _sel != null ? _toggle(s) : _sourceMenu(s),
                                onLongPress: () => _toggle(s),
                                leading: _sel == null ? null : Checkbox(value: _sel!.contains(s.url), onChanged: (_) => _toggle(s)),
                                contentPadding: const EdgeInsets.fromLTRB(18, 6, 10, 6),
                                title: Text(s.name.isEmpty ? s.url : s.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                                subtitle: Padding(
                                  padding: const EdgeInsets.only(top: 6),
                                  child: Wrap(spacing: 4, runSpacing: 4, children: [
                                    if (_showHidden && store.isHidden(s)) Tag('已隱藏', color: cs.tertiaryContainer),
                                    if (s.group.isNotEmpty) Tag(_groupLabel(s.group)),
                                    if (s.type == 1 && !s.group.contains('有聲')) const Tag('有聲'),
                                    if (s.type == 2 && !s.group.contains('漫畫')) const Tag('漫畫'),
                                    if (s.type == 3) const Tag('檔案（不支援）'),
                                    if (s.exploreUrl.isNotEmpty) const Tag('發現'),
                                    if (loginKindOf(s) != LoginKind.none) Tag('需登入', color: cs.primaryContainer),
                                  ]),
                                ),
                                trailing: _sel != null
                                    ? null
                                    : Switch(
                                        value: s.enabled,
                                        onChanged: (v) {
                                          s.enabled = v;
                                          store.saveSources();
                                        },
                                      ),
                              ),
                          ]),
                      ],
                    ),
                  ),
                ]),
        );
      },
    );
  }

  static String _groupLabel(String g) {
    final parts = g.split(RegExp(r'[,;，；]')).map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    if (parts.length <= 2) return parts.join('、');
    return '${parts.take(2).join('、')} +${parts.length - 2}';
  }
}
