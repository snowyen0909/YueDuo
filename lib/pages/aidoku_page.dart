import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../aidoku/aidoku_manager.dart';
import '../models/book.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'book_detail_page.dart';

/// Aidoku 漫畫源：已安裝／從書源清單安裝
class AidokuSourcesPage extends StatefulWidget {
  const AidokuSourcesPage({super.key});

  @override
  State<AidokuSourcesPage> createState() => _AidokuSourcesPageState();
}

class _AidokuSourcesPageState extends State<AidokuSourcesPage> {
  final mgr = AidokuManager.instance;
  Future<List<AidokuRepo>>? _repos;
  String _lang = 'zh';
  String _query = '';
  bool _nsfw = false;
  final _installing = <String>{};

  @override
  void initState() {
    super.initState();
    mgr.load();
    _loadRepos();
  }

  void _loadRepos() {
    setState(() {
      _repos = Future.wait(mgr.repos.map((u) => mgr.fetchRepo(u).catchError((e) => AidokuRepo(u, '讀取失敗：${friendlyError(e)}', []))));
    });
  }

  Future<void> _install(AidokuRepoSource s) async {
    final url = s.downloadUrl;
    if (url == null) return;
    setState(() => _installing.add(s.id));
    try {
      final r = await mgr.installFromUrl(url);
      if (mounted) toast(context, '已安裝「${r.name}」');
    } catch (e) {
      if (mounted) toast(context, '安裝失敗：${friendlyError(e)}');
    } finally {
      if (mounted) setState(() => _installing.remove(s.id));
    }
  }

  Future<void> _installFile() async {
    final r = await FilePicker.pickFiles(type: FileType.any, withData: true);
    final f = r?.files.firstOrNull;
    if (f == null) return;
    try {
      final bytes = f.bytes ?? await File(f.path!).readAsBytes();
      final s = await mgr.installBytes(bytes);
      if (mounted) toast(context, '已安裝「${s.name}」');
    } catch (e) {
      if (mounted) toast(context, '安裝失敗：${friendlyError(e)}');
    }
  }

  Future<void> _editRepos() async {
    final c = TextEditingController(text: mgr.repos.join('\n'));
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('書源清單網址'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('一行一個，和 Aidoku App 的「Source Lists」相同。', style: TextStyle(fontSize: 13)),
          const SizedBox(height: 10),
          TextField(controller: c, maxLines: 5, minLines: 3, style: const TextStyle(fontSize: 13)),
          TextButton(onPressed: () => c.text = defaultAidokuRepo, child: const Text('還原成社群書源')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('儲存')),
        ],
      ),
    );
    if (ok == true) {
      mgr.setRepos(c.text.split('\n').map((e) => e.trim()).where((e) => e.isNotEmpty).toList());
      _loadRepos();
    }
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Aidoku 漫畫源'),
          actions: [
            IconButton(tooltip: '從檔案安裝 .aix', icon: const Icon(Icons.file_open_outlined), onPressed: _installFile),
            IconButton(tooltip: '書源清單', icon: const Icon(Icons.playlist_add), onPressed: _editRepos),
          ],
          bottom: const TabBar(tabs: [Tab(text: '已安裝'), Tab(text: '可安裝')]),
        ),
        body: ListenableBuilder(
          listenable: mgr,
          builder: (context, _) => TabBarView(children: [_installedTab(), _availableTab()]),
        ),
      ),
    );
  }

  Widget _installedTab() {
    final list = mgr.installed;
    if (list.isEmpty) {
      return const EmptyHint(
        icon: Icons.extension_outlined,
        title: '還沒有安裝 Aidoku 漫畫源',
        message: '到「可安裝」挑選書源，安裝後就能搜尋、看漫畫。\n搜尋頁選「漫畫」也會一起搜這些書源。',
      );
    }
    return ListView(padding: const EdgeInsets.fromLTRB(0, 8, 0, 40), children: [
      GroupCard(children: [
        for (final s in list)
          ListTile(
            leading: _icon(file: s.iconPath),
            title: Text(s.name),
            subtitle: Text('${s.languages.map(_langName).join('、')}　v${s.version}'),
            onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => AidokuBrowsePage(source: s))),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              Switch(value: s.enabled, onChanged: (v) => mgr.setEnabled(s, v)),
              PopupMenuButton<String>(
                onSelected: (v) async {
                  if (v == 'settings') {
                    Navigator.push(context, MaterialPageRoute(builder: (_) => AidokuSettingsPage(source: s)));
                  } else if (v == 'remove') {
                    await mgr.uninstall(s);
                  }
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'settings', child: Text('書源設定')),
                  PopupMenuItem(value: 'remove', child: Text('移除')),
                ],
              ),
            ]),
          ),
      ]),
    ]);
  }

  Widget _availableTab() {
    return FutureBuilder<List<AidokuRepo>>(
      future: _repos,
      builder: (context, snap) {
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        final repos = snap.data!;
        final all = [for (final r in repos) ...r.sources];
        const preferred = ['zh', 'zh-Hant', 'zh-Hans', 'en', 'ja', 'ko'];
        final langs = <String>{for (final s in all) ...s.languages}.toList()
          ..sort((a, b) {
            final ia = preferred.indexOf(a), ib = preferred.indexOf(b);
            if (ia >= 0 || ib >= 0) return (ia < 0 ? 99 : ia) - (ib < 0 ? 99 : ib);
            return a.compareTo(b);
          });
        final q = _query.toLowerCase();
        final shown = all.where((s) {
          if (!_nsfw && s.contentRating >= 2) return false;
          if (_lang.isNotEmpty && !s.languages.any((l) => l == _lang || l.startsWith('$_lang-')) && !s.languages.contains('multi')) {
            return false;
          }
          return q.isEmpty || s.name.toLowerCase().contains(q) || s.id.contains(q);
        }).toList()
          ..sort((a, b) => a.name.compareTo(b.name));
        final cs = Theme.of(context).colorScheme;
        return Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
            child: TextField(
              decoration: const InputDecoration(hintText: '搜尋書源名稱', prefixIcon: Icon(Icons.search), isDense: true),
              onChanged: (v) => setState(() => _query = v.trim()),
            ),
          ),
          SizedBox(
            height: 46,
            child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6), children: [
              FilterChip(
                label: const Text('18+'),
                selected: _nsfw,
                showCheckmark: false,
                onSelected: (v) => setState(() => _nsfw = v),
              ),
              const SizedBox(width: 8),
              for (final l in ['', ...langs.where((l) => l != 'multi')])
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(l.isEmpty ? '全部' : _langName(l)),
                    selected: _lang == l,
                    showCheckmark: false,
                    onSelected: (_) => setState(() => _lang = l),
                  ),
                ),
            ]),
          ),
          for (final r in repos.where((r) => r.sources.isEmpty))
            Padding(padding: const EdgeInsets.all(12), child: Text(r.name, style: TextStyle(color: cs.error))),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () async => _loadRepos(),
              child: ListView.builder(
                padding: const EdgeInsets.fromLTRB(8, 4, 8, 40),
                itemCount: shown.length,
                itemBuilder: (_, i) {
                  final s = shown[i];
                  final inst = mgr.byId(s.id);
                  final busy = _installing.contains(s.id);
                  final label = inst == null ? '安裝' : (inst.version < s.version ? '更新' : '已安裝');
                  return ListTile(
                    leading: _icon(url: s.iconUrl),
                    title: Text(s.name),
                    subtitle: Wrap(spacing: 4, runSpacing: 4, children: [
                      Tag(s.languages.length > 3
                          ? '${s.languages.take(3).map(_langName).join('、')} 等 ${s.languages.length} 種'
                          : s.languages.map(_langName).join('、')),
                      Tag('v${s.version}'),
                      if (s.contentRating >= 2) Tag('18+', color: cs.errorContainer) else if (s.contentRating == 1) const Tag('含暗示內容'),
                    ]),
                    trailing: busy
                        ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2.5))
                        : FilledButton.tonal(
                            onPressed: label == '已安裝' ? null : () => _install(s),
                            child: Text(label),
                          ),
                  );
                },
              ),
            ),
          ),
        ]);
      },
    );
  }

  static Widget _icon({String? url, String? file}) {
    Widget fallback = const Icon(Icons.extension_outlined);
    Widget img = fallback;
    if (file != null && File(file).existsSync()) {
      img = Image.file(File(file), width: 40, height: 40, errorBuilder: (_, __, ___) => fallback);
    } else if (url != null) {
      img = Image.network(url, width: 40, height: 40, errorBuilder: (_, __, ___) => fallback);
    }
    return ClipRRect(borderRadius: BorderRadius.circular(10), child: SizedBox(width: 40, height: 40, child: img));
  }
}

String _langName(String l) => switch (l) {
      'zh' => '中文',
      'zh-hans' || 'zh-Hans' => '簡體中文',
      'zh-hant' || 'zh-Hant' => '繁體中文',
      'en' => '英文',
      'ja' => '日文',
      'ko' => '韓文',
      'multi' => '多語',
      'es' => '西班牙文',
      'fr' => '法文',
      'de' => '德文',
      'pt' || 'pt-br' || 'pt-BR' => '葡萄牙文',
      'ru' => '俄文',
      'vi' => '越南文',
      'id' => '印尼文',
      'th' => '泰文',
      'it' => '義大利文',
      'ar' => '阿拉伯文',
      'tr' => '土耳其文',
      'pl' => '波蘭文',
      _ => l,
    };

// ───────────────────────── 瀏覽一個書源 ─────────────────────────

class AidokuBrowsePage extends StatefulWidget {
  final InstalledAidoku source;
  const AidokuBrowsePage({super.key, required this.source});

  @override
  State<AidokuBrowsePage> createState() => _AidokuBrowsePageState();
}

class _AidokuBrowsePageState extends State<AidokuBrowsePage> {
  final _books = <Book>[];
  String _query = '';
  int _page = 1;
  bool _more = true, _loading = false;
  String? _error;
  int _req = 0;

  @override
  void initState() {
    super.initState();
    _load(reset: true);
  }

  Future<void> _load({bool reset = false}) async {
    if (reset) {
      _req++;
      _books.clear();
      _page = 1;
      _more = true;
      _error = null;
      _loading = false;
    }
    if (_loading || !_more) return;
    final id = _req;
    setState(() => _loading = true);
    try {
      final (list, more) = await AidokuManager.instance.search(widget.source, _query, _page);
      if (id != _req || !mounted) return;
      final known = _books.map((b) => b.bookUrl).toSet();
      setState(() {
        _books.addAll(list.where((b) => known.add(b.bookUrl)));
        _page++;
        _more = more && list.isNotEmpty;
        _loading = false;
      });
    } catch (e) {
      if (id != _req || !mounted) return;
      setState(() {
        _error = friendlyError(e);
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.source.name),
        actions: [
          IconButton(
            tooltip: '書源設定',
            icon: const Icon(Icons.tune),
            onPressed: () async {
              await Navigator.push(context, MaterialPageRoute(builder: (_) => AidokuSettingsPage(source: widget.source)));
              _load(reset: true);
            },
          ),
        ],
      ),
      body: NotificationListener<ScrollNotification>(
        onNotification: (n) {
          if (n.metrics.pixels > n.metrics.maxScrollExtent - 600) _load();
          return false;
        },
        child: CustomScrollView(slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: TextField(
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(hintText: '在「${widget.source.name}」搜尋', prefixIcon: const Icon(Icons.search), isDense: true),
                onSubmitted: (v) {
                  _query = v.trim();
                  _load(reset: true);
                },
              ),
            ),
          ),
          if (_error != null && _books.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: EmptyHint(
                icon: Icons.error_outline,
                title: '讀取失敗',
                message: _error!,
                action: FilledButton(onPressed: () => _load(reset: true), child: const Text('重試')),
              ),
            ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
            sliver: SliverGrid(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 130,
                mainAxisSpacing: 16,
                crossAxisSpacing: 14,
                childAspectRatio: 0.52,
              ),
              delegate: SliverChildBuilderDelegate(
                (context, i) {
                  final b = _books[i];
                  return GestureDetector(
                    onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => BookDetailPage(book: b))),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      LayoutBuilder(builder: (_, c) => BookCover(book: b, width: c.maxWidth)),
                      const SizedBox(height: 8),
                      Text(b.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                    ]),
                  );
                },
                childCount: _books.length,
              ),
            ),
          ),
          if (_loading)
            const SliverToBoxAdapter(child: Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))),
          if (!_loading && !_more && _books.isNotEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(bottom: 40),
                child: Center(child: Text('沒有更多了', style: TextStyle(color: cs.onSurfaceVariant))),
              ),
            ),
        ]),
      ),
    );
  }
}

// ───────────────────────── 書源設定 ─────────────────────────

class AidokuSettingsPage extends StatefulWidget {
  final InstalledAidoku source;
  const AidokuSettingsPage({super.key, required this.source});

  @override
  State<AidokuSettingsPage> createState() => _AidokuSettingsPageState();
}

class _AidokuSettingsPageState extends State<AidokuSettingsPage> {
  List<Map>? _items;

  @override
  void initState() {
    super.initState();
    AidokuManager.instance.settingsOf(widget.source.id).then((v) {
      if (mounted) setState(() => _items = v);
    });
  }

  Future<Object?> _get(String key) async => (await AidokuManager.instance.runtime(widget.source.id)).settings.get(key);

  Future<void> _set(String key, Object? v) async {
    (await AidokuManager.instance.runtime(widget.source.id)).settings.set(key, v);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final items = _items;
    return Scaffold(
      appBar: AppBar(title: Text('${widget.source.name} 設定')),
      body: items == null
          ? const Center(child: CircularProgressIndicator())
          : items.isEmpty
              ? const EmptyHint(icon: Icons.tune, title: '這個書源沒有設定')
              : ListView(padding: const EdgeInsets.fromLTRB(0, 8, 0, 40), children: [
                  for (final it in items) _item(it),
                ]),
    );
  }

  Widget _item(Map it) {
    final type = '${it['type']}';
    final key = '${it['key'] ?? ''}';
    final title = '${it['title'] ?? key}';
    if (type == 'header') return SectionTitle(title);
    return FutureBuilder<Object?>(
      future: key.isEmpty ? Future.value(null) : _get(key),
      builder: (context, snap) {
        final v = snap.data;
        List<String> list(String k) => ((it[k] as List?) ?? const []).map((e) => '$e').toList();
        switch (type) {
          case 'switch':
            return SwitchListTile(title: Text(title), subtitle: _sub(it), value: v == true, onChanged: (x) => _set(key, x));
          case 'select' || 'picker':
            final values = list('values');
            final titles = list('titles');
            return ListTile(
              title: Text(title),
              subtitle: _sub(it),
              trailing: DropdownButton<String>(
                value: values.contains('$v') ? '$v' : null,
                underline: const SizedBox(),
                items: [
                  for (var i = 0; i < values.length; i++)
                    DropdownMenuItem(value: values[i], child: Text(i < titles.length ? titles[i] : values[i], overflow: TextOverflow.ellipsis)),
                ],
                onChanged: (x) => _set(key, x),
              ),
            );
          case 'segment':
            final options = list('options');
            final cur = v is int ? v : 0;
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 8),
                SegmentedButton<int>(
                  showSelectedIcon: false,
                  segments: [for (var i = 0; i < options.length; i++) ButtonSegment(value: i, label: Text(options[i]))],
                  selected: {cur.clamp(0, options.isEmpty ? 0 : options.length - 1)},
                  onSelectionChanged: (x) => _set(key, x.first),
                ),
              ]),
            );
          case 'multi-select':
            final values = list('values');
            final titles = list('titles');
            final sel = (v is List ? v.map((e) => '$e') : const <String>[]).toSet();
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 8),
                Wrap(spacing: 6, runSpacing: 6, children: [
                  for (var i = 0; i < values.length; i++)
                    FilterChip(
                      label: Text(i < titles.length ? titles[i] : _langName(values[i])),
                      selected: sel.contains(values[i]),
                      onSelected: (on) => _set(key, on ? [...sel, values[i]] : sel.where((e) => e != values[i]).toList()),
                    ),
                ]),
              ]),
            );
          case 'text':
            return ListTile(
              title: Text(title),
              subtitle: Text(v == null || '$v'.isEmpty ? '${it['placeholder'] ?? '未設定'}' : (it['secure'] == true ? '••••••' : '$v')),
              trailing: const Icon(Icons.edit_outlined),
              onTap: () async {
                final c = TextEditingController(text: v == null ? '' : '$v');
                final r = await showDialog<String>(
                  context: context,
                  builder: (d) => AlertDialog(
                    title: Text(title),
                    content: TextField(controller: c, obscureText: it['secure'] == true, autofocus: true),
                    actions: [
                      TextButton(onPressed: () => Navigator.pop(d), child: const Text('取消')),
                      FilledButton(onPressed: () => Navigator.pop(d, c.text), child: const Text('確定')),
                    ],
                  ),
                );
                if (r != null) _set(key, r);
              },
            );
          case 'stepper':
            final cur = (v is num ? v : (it['minimumValue'] as num? ?? 0)).toDouble();
            final step = (it['stepValue'] as num? ?? 1).toDouble();
            return ListTile(
              title: Text(title),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                IconButton(icon: const Icon(Icons.remove), onPressed: () => _set(key, cur - step)),
                Text(cur == cur.roundToDouble() ? '${cur.toInt()}' : '$cur'),
                IconButton(icon: const Icon(Icons.add), onPressed: () => _set(key, cur + step)),
              ]),
            );
          default:
            return ListTile(title: Text(title), subtitle: Text('（這種設定「$type」目前還不支援）'), enabled: false);
        }
      },
    );
  }

  Widget? _sub(Map it) => (it['subtitle'] ?? '').toString().isEmpty ? null : Text('${it['subtitle']}');
}
