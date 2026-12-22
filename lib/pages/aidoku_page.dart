import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';

import 'package:flutter_inappwebview/flutter_inappwebview.dart' show CookieManager, WebUri;

import '../aidoku/aidoku_manager.dart';
import '../aidoku/runtime.dart' show AidokuChallenge, AidokuRuntime, VerifiedHosts;
import '../engine/cookie_store.dart';
import 'browser_page.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'aidoku_discover.dart';
import 'aidoku_verify.dart';

/// Aidoku 漫畫源：已安裝／從書源清單安裝
class AidokuSourcesPage extends StatefulWidget {
  /// 0 = 已安裝、1 = 可安裝（從「Add Repository」連結進來時直接看可安裝）
  final int initialTab;
  const AidokuSourcesPage({super.key, this.initialTab = 0});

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
    final inst = mgr.byId(s.id);
    final action = inst == null ? '安裝' : '更新';
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('$action書源？'),
        content: Text('確定要$action「${s.name}」（v${s.version}）？'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: Text(action)),
        ],
      ),
    );
    if (ok != true || !mounted) return;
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
    if (f == null || !mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('導入書源？'),
        content: Text('確定要導入「${f.name}」？'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('導入')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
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
          const Text('一行一個書源清單網址。', style: TextStyle(fontSize: 13)),
          const SizedBox(height: 10),
          TextField(
            controller: c,
            maxLines: 5,
            minLines: 3,
            keyboardType: TextInputType.url,
            style: const TextStyle(fontSize: 13),
            decoration: const InputDecoration(hintText: 'https://…/index.min.json'),
          ),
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
      initialIndex: widget.initialTab,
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
        message: '到「可安裝」挑選書源，安裝後就能搜尋、看漫畫。',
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
        if (repos.isEmpty) {
          return EmptyHint(
            icon: Icons.playlist_add,
            title: '還沒有書源清單',
            message: '加入清單網址後，這裡會列出可安裝的書源。',
            action: FilledButton.icon(icon: const Icon(Icons.add), label: const Text('加入清單'), onPressed: _editRepos),
          );
        }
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
  final _discover = GlobalKey<AidokuDiscoverViewState>();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.source.name),
        actions: [
          IconButton(tooltip: '在這個書源搜尋', icon: const Icon(Icons.search), onPressed: () => _discover.currentState?.startSearch()),
          IconButton(
            tooltip: '書源設定（登入、驗證）',
            icon: const Icon(Icons.tune),
            onPressed: () async {
              await Navigator.push(context, MaterialPageRoute(builder: (_) => AidokuSettingsPage(source: widget.source)));
              _discover.currentState?.reload();
            },
          ),
        ],
      ),
      body: AidokuDiscoverView(key: _discover, source: widget.source),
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
  bool _checkingAccount = false;
  String? _accountMessage;
  bool get _wenkuAndroid => widget.source.isWenku8 && defaultTargetPlatform == TargetPlatform.android;
  static const _wenkuLoginUrl = 'https://www.wenku8.net/login.php';

  @override
  void initState() {
    super.initState();
    AidokuManager.instance.settingsOf(widget.source.id).then((v) {
      if (mounted) setState(() => _items = v);
    });
  }

  Future<Object?> _get(String key) async => (await AidokuManager.instance.runtime(widget.source.id)).settings.get(key);

  Future<void> _set(String key, Object? v, [Map? it]) async {
    final rt = await AidokuManager.instance.runtime(widget.source.id);
    rt.settings.set(key, v);
    if (mounted) setState(() {});
    // 設定改了要通知書源（同原版 Aidoku）
    final n = '${it?['notification'] ?? ''}';
    if (n.isNotEmpty) {
      try {
        await rt.notify(n);
      } catch (_) {}
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = _items;
    return Scaffold(
      appBar: AppBar(title: Text('${widget.source.name} 設定')),
      body: items == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.fromLTRB(0, 8, 0, 40), children: [
              for (final it in items) _item(it),
              if (items.isNotEmpty) const Divider(height: 24),
              if (_wenkuAndroid)
                ListTile(
                  leading: const Icon(Icons.sync),
                  title: const Text('檢查登入狀態'),
                  subtitle: Text(_accountMessage ?? '已在官網登入？讀取「今日熱榜」確認書源能否使用。'),
                  enabled: !_checkingAccount,
                  trailing: _checkingAccount
                      ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
                      : null,
                  onTap: _checkWenkuAccount,
                )
              else
                _verifyTile(),
              if (items.isEmpty)
                const Padding(
                  padding: EdgeInsets.only(top: 60),
                  child: EmptyHint(icon: Icons.tune, title: '這個書源沒有其他設定'),
                ),
            ]),
    );
  }

  Widget _item(Map it) {
    final type = '${it['type']}';
    final key = '${it['key'] ?? ''}';
    final title = '${it['title'] ?? key}';
    if (type == 'header') return SectionTitle(title);
    if (type == 'footer') {
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 2, 20, 10),
        child: Text(title, style: TextStyle(fontSize: 12.5, color: Theme.of(context).colorScheme.onSurfaceVariant, height: 1.45)),
      );
    }
    if (type == 'login') return _login(it, key, title);
    final req = it['requires'];
    if (req is String && req.isNotEmpty) {
      // 要先登入（或先開某個開關）才能用的設定
      return FutureBuilder<bool>(
        future: _met(req),
        builder: (context, snap) {
          final child = _plainItem(it, type, key, title);
          if (snap.data != false) return child;
          return Opacity(opacity: 0.45, child: IgnorePointer(child: child));
        },
      );
    }
    return _plainItem(it, type, key, title);
  }

  Future<bool> _met(String key) async {
    final rt = await AidokuManager.instance.runtime(widget.source.id);
    final v = rt.settings.get(key);
    if (v == true || (v is String && v.isNotEmpty)) return true;
    final u = rt.settings.get('$key.username');
    if (u != null && '$u'.isNotEmpty) return true;
    final k = rt.settings.get('$key.keys');
    return k is List && k.isNotEmpty;
  }

  Widget _plainItem(Map it, String type, String key, String title) {
    return FutureBuilder<Object?>(
      future: key.isEmpty ? Future.value(null) : _get(key),
      builder: (context, snap) {
        final v = snap.data;
        List<String> list(String k) => ((it[k] as List?) ?? const []).map((e) => '$e').toList();
        switch (type) {
          case 'switch' || 'toggle':
            return SwitchListTile(title: Text(title), subtitle: _sub(it), value: v == true, onChanged: (x) => _set(key, x, it));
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
                onChanged: (x) => _set(key, x, it),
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
                  onSelectionChanged: (x) => _set(key, x.first, it),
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
                      onSelected: (on) => _set(key, on ? [...sel, values[i]] : sel.where((e) => e != values[i]).toList(), it),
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
                if (r != null) _set(key, r, it);
              },
            );
          case 'stepper':
            final cur = (v is num ? v : (it['minimumValue'] as num? ?? 0)).toDouble();
            final step = (it['stepValue'] as num? ?? 1).toDouble();
            return ListTile(
              title: Text(title),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                IconButton(icon: const Icon(Icons.remove), onPressed: () => _set(key, cur - step, it)),
                Text(cur == cur.roundToDouble() ? '${cur.toInt()}' : '$cur'),
                IconButton(icon: const Icon(Icons.add), onPressed: () => _set(key, cur + step, it)),
              ]),
            );
          case 'editable-list':
            return _editableList(it, key, title, v);
          case 'button':
            return ListTile(
              title: Text(title, style: TextStyle(color: it['destructive'] == true ? Theme.of(context).colorScheme.error : null)),
              subtitle: _sub(it),
              onTap: () async {
                if (it['confirmTitle'] != null || it['confirmText'] != null) {
                  final ok = await showDialog<bool>(
                    context: context,
                    builder: (d) => AlertDialog(
                      title: it['confirmTitle'] == null ? null : Text('${it['confirmTitle']}'),
                      content: it['confirmText'] == null ? null : Text('${it['confirmText']}'),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('取消')),
                        FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('確定')),
                      ],
                    ),
                  );
                  if (ok != true) return;
                }
                final rt = await AidokuManager.instance.runtime(widget.source.id);
                try {
                  await rt.notify('${it['notification'] ?? key}');
                  if (mounted) toast(this.context, '已執行：$title');
                } catch (e) {
                  if (mounted) toast(this.context, '執行失敗：$e');
                }
              },
            );
          case 'link':
            final url = '${it['url'] ?? ''}';
            return ListTile(
              title: Text(title),
              subtitle: _sub(it),
              trailing: const Icon(Icons.open_in_new, size: 18),
              enabled: url.startsWith('http'),
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => BrowserPage(url: url, title: title))),
            );
          default:
            return ListTile(title: Text(title), subtitle: _sub(it), enabled: false);
        }
      },
    );
  }

  /// 可編輯清單（例如封鎖關鍵字）：一行一個，可新增、刪除
  Widget _editableList(Map it, String key, String title, Object? v) {
    final items = v is List ? v.map((e) => '$e').toList() : <String>[];
    final cs = Theme.of(context).colorScheme;
    Future<void> add() async {
      final c = TextEditingController();
      final r = await showDialog<String>(
        context: context,
        builder: (d) => AlertDialog(
          title: Text(title),
          content: TextField(
            controller: c,
            autofocus: true,
            decoration: InputDecoration(hintText: '${it['placeholder'] ?? ''}'),
            onSubmitted: (x) => Navigator.pop(d, x),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(d, c.text), child: const Text('新增')),
          ],
        ),
      );
      final t = r?.trim() ?? '';
      if (t.isEmpty || items.contains(t)) return;
      await _set(key, [...items, t], it);
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text(title, style: const TextStyle(fontWeight: FontWeight.w600))),
          TextButton.icon(onPressed: add, icon: const Icon(Icons.add, size: 18), label: const Text('新增')),
        ]),
        if (items.isEmpty)
          Text('（空的）', style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant))
        else
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final e in items)
              InputChip(
                label: Text(e, maxLines: 1, overflow: TextOverflow.ellipsis),
                onDeleted: () => _set(key, items.where((x) => x != e).toList(), it),
              ),
          ]),
      ]),
    );
  }

  // ───────── 登入（帳號密碼／網頁登入／真人驗證）─────────

  Future<void> _checkWenkuAccount() async {
    if (_checkingAccount || !mounted) return;
    setState(() {
      _checkingAccount = true;
      _accountMessage = '正在確認書源能否讀取今日熱榜…';
    });
    String message;
    try {
      final confirmed = await AidokuManager.instance.confirmWenkuLogin(widget.source);
      message = confirmed ? '已登入，書源可讀取今日熱榜。' : '書源尚未登入。請在官網完成登入後再檢查。';
    } on AidokuChallenge {
      message = '網站仍要求書源進行驗證，尚未確認登入。無需重送帳密，可稍後再檢查。';
    } catch (e) {
      message = '無法確認登入狀態。${friendlyError(e)}';
    }
    if (!mounted) return;
    setState(() {
      _checkingAccount = false;
      _accountMessage = message;
    });
    toast(context, message);
  }

  Future<void> _openWenkuAccount() async {
    if (_checkingAccount) return;
    final result = await Navigator.of(context, rootNavigator: true).push<String>(
      MaterialPageRoute(builder: (_) => const BrowserPage(
        url: _wenkuLoginUrl,
        title: '輕小說文庫官網登入',
        hint: '請在官網完成驗證和登入。看到登入成功或已登入的首頁後，按下方按鈕。閱多不會再要求輸入帳密。',
        manualVerification: true,
        returnToLogin: true,
        accountLogin: true,
      )),
    );
    if (!mounted || result != 'retry') return;
    await _checkWenkuAccount();
  }

  Widget _login(Map it, String key, String title) {
    final method = '${it['method'] ?? 'basic'}';
    final wenku = _wenkuAndroid && key == 'login';
    final mgr = AidokuManager.instance;
    return FutureBuilder<String?>(
      future: mgr.loginState(widget.source, it),
      builder: (context, snap) {
        final state = snap.data;
        final logged = state != null;
        final verify = RegExp(r'verif|cloudflare|captcha|human', caseSensitive: false).hasMatch('$key $title');
        return ListTile(
          leading: Icon(verify ? Icons.verified_user_outlined : (logged ? Icons.account_circle : Icons.login)),
          enabled: !wenku || !_checkingAccount,
          title: Text(logged ? '${it['logoutTitle'] ?? '登出'}' : (wenku ? '官網登入' : title)),
          subtitle: Text(logged
              ? (method == 'basic' ? '已登入：$state' : (verify ? '已驗證；網站又擋下時再按一次' : '已登入'))
              : wenku ? '在 www.wenku8.net 完成登入和真人驗證' : (method == 'basic' ? '用帳號密碼登入' : (verify ? '在網頁裡完成真人驗證' : '在網頁裡登入'))),
          trailing: const Icon(Icons.chevron_right),
          onTap: () async {
            if (logged) {
              final ok = await showDialog<bool>(
                context: context,
                builder: (d) => AlertDialog(
                  title: Text('${it['logoutTitle'] ?? '登出'}？'),
                  content: Text(verify ? '會清除驗證紀錄，接著重新驗證。' : '會清除這個書源存的登入資料。'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('取消')),
                    FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('確定')),
                  ],
                ),
              );
              if (ok != true) return;
              await mgr.logout(widget.source, it);
              if (wenku) {
                await _clearCookies(const {'url': _wenkuLoginUrl});
                _accountMessage = null;
              } else if (it['clearCookiesOnLogOut'] == true) {
                await _clearCookies(it);
              }
              if (!mounted) return;
              setState(() {});
              if (!verify) return;
            }
            if (wenku) {
              await _openWenkuAccount();
            } else if (method == 'basic') {
              await _basicLogin(it, key, title);
            } else if (method == 'oauth') {
              await _oauthLogin(it, title);
            } else {
              await _webLogin(it, key, title, verify);
            }
            if (mounted) setState(() {});
          },
        );
      },
    );
  }

  Future<void> _oauthLogin(Map it, String title) async {
    try {
      final ok = await AidokuManager.instance.oauthLogin(
        widget.source,
        it,
        (url, scheme) => Navigator.push<String>(
            context, MaterialPageRoute(builder: (_) => BrowserPage(url: url, title: title, callbackScheme: scheme))),
      );
      if (mounted && ok) toast(context, '已登入');
    } catch (e) {
      if (mounted) toast(context, '登入失敗：$e');
    }
  }

  Future<void> _basicLogin(Map it, String key, String title) async {
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AidokuLoginDialog(
        title: title,
        sourceName: widget.source.name,
        email: it['useEmail'] == true,
        submit: (user, password) => AidokuManager.instance.basicLogin(
          widget.source, key, user, password, notification: '${it['notification'] ?? ''}',
        ),
        verify: (ctx, challenge) => solveChallenge(ctx, challenge, login: true),
      ),
    );
    if (mounted && ok == true) toast(context, '登入成功');
  }

  /// 不管書源有沒有寫「驗證」選項，都可以手動開瀏覽器過網站的真人驗證
  Widget _verifyTile() {
    final url = widget.source.urls.firstOrNull ?? '';
    if (!url.startsWith('http')) return const SizedBox.shrink();
    return ListTile(
      leading: const Icon(Icons.verified_user_outlined),
      title: const Text('網站真人驗證'),
      subtitle: Text('${Uri.tryParse(url)?.host ?? url}・被擋或登入失敗時用'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () async {
        if (await solveChallenge(context, AidokuChallenge(url, AidokuRuntime.defaultUA)) && mounted) setState(() {});
      },
    );
  }

  Future<void> _webLogin(Map it, String key, String title, bool verify) async {
    if (!BrowserPage.supported) {
      toast(context, '這個平台沒有內建瀏覽器，無法網頁登入');
      return;
    }
    var url = '${it['url'] ?? ''}';
    final urlKey = '${it['urlKey'] ?? ''}';
    if (urlKey.isNotEmpty) {
      final v = await _get(urlKey);
      if (v != null && '$v'.startsWith('http')) url = '$v';
    }
    if (url.isEmpty && widget.source.urls.isNotEmpty) url = widget.source.urls.first;
    if (url.isEmpty || !mounted) return;
    final lsKeys = ((it['localStorageKeys'] as List?) ?? const []).map((e) => '$e').toList();
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => BrowserPage(
          url: url,
          title: title,
          localStorageKeys: lsKeys,
          userAgent: verify ? AidokuRuntime.defaultUA : null,
          hint: verify ? '完成網頁上的驗證後，按左上角 ✕ 回到 App。' : '登入成功後按左上角 ✕ 回到 App。',
        ),
      ),
    );
    if (!mounted) return;
    final cookies = {...BrowserPage.lastCookies};
    final ls = {...BrowserPage.lastLocalStorage};
    try {
      bool ok;
      try {
        ok = await AidokuManager.instance
            .webLogin(widget.source, key, cookies, localStorage: ls, notification: '${it['notification'] ?? ''}');
      } on AidokuChallenge catch (e) {
        if (!mounted) return;
        toast(context, '還要先通過網站的真人驗證');
        if (!await solveChallenge(context, e) || !mounted) return;
        ok = await AidokuManager.instance
            .webLogin(widget.source, key, cookies, localStorage: ls, notification: '${it['notification'] ?? ''}');
      }
      if (ok && verify) {
        final host = Uri.tryParse(url)?.host ?? '';
        if (host.isNotEmpty) VerifiedHosts.set(host, AidokuRuntime.defaultUA);
      }
      if (mounted) toast(context, ok ? (verify ? '驗證完成' : '登入成功') : (verify ? '還沒通過驗證，請再試一次' : '還沒登入成功，請再試一次'));
    } catch (e) {
      if (mounted) toast(context, '登入失敗：${friendlyError(e)}');
    }
  }

  Future<void> _clearCookies(Map it) async {
    final url = '${it['url'] ?? (widget.source.urls.isEmpty ? '' : widget.source.urls.first)}';
    if (!url.startsWith('http')) return;
    CookieStore.instance.removeCookie(url);
    try {
      await CookieManager.instance().deleteCookies(url: WebUri(url));
    } catch (_) {}
  }

  Widget? _sub(Map it) => (it['subtitle'] ?? '').toString().isEmpty ? null : Text('${it['subtitle']}');
}

/// 網站驗證是另一個頁面。原本的帳密只留在此視窗，返回後由使用者決定是否送出。
class AidokuLoginDialog extends StatefulWidget {
  const AidokuLoginDialog({
    super.key,
    required this.title,
    required this.sourceName,
    required this.email,
    required this.submit,
    required this.verify,
  });

  final String title;
  final String sourceName;
  final bool email;
  final Future<bool> Function(String username, String password) submit;
  final Future<bool> Function(BuildContext context, AidokuChallenge challenge) verify;

  @override
  State<AidokuLoginDialog> createState() => _AidokuLoginDialogState();
}

class _AidokuLoginDialogState extends State<AidokuLoginDialog> {
  final _user = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  bool _visible = false;
  bool _returned = false;
  String? _error;
  String? _notice;
  AidokuChallenge? _challenge;

  @override
  void dispose() {
    _user.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    if (_user.text.trim().isEmpty || _password.text.isEmpty) {
      setState(() => _error = '請輸入帳號和密碼');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _visible = false;
      _error = null;
      _notice = null;
      _challenge = null;
    });
    try {
      final ok = await widget.submit(_user.text.trim(), _password.text);
      if (!mounted) return;
      if (ok) {
        Navigator.pop(context, true);
        return;
      }
      _error = '書源未確認登入成功，請檢查帳密或稍後再試。';
    } on AidokuChallenge catch (e) {
      _challenge = e;
      _error = _returned
          ? '網站仍要求驗證，這次沒有登入。若持續出現，請稍後再試。'
          : Platform.isAndroid
              ? '網站需要真人驗證。看到網站登入頁時按「返回閱多」。'
              : '請先完成網站要求的真人驗證。';
    } catch (e) {
      _error = friendlyError(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _verify() async {
    final challenge = _challenge;
    if (_busy || challenge == null) return;
    setState(() => _busy = true);
    try {
      final returned = await widget.verify(context, challenge);
      if (!mounted || !returned) return;
      _challenge = null;
      _error = null;
      _returned = true;
      _notice = '已返回閱多，請按「登入」送出。';
    } catch (_) {
      _error = '無法開啟驗證頁，請稍後再試。';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text('${widget.sourceName} · ${widget.title}'),
      scrollable: true,
      content: AutofillGroup(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          TextField(
            controller: _user,
            enabled: !_busy,
            autofocus: true,
            autocorrect: false,
            keyboardType: widget.email ? TextInputType.emailAddress : TextInputType.text,
            textInputAction: TextInputAction.next,
            autofillHints: [widget.email ? AutofillHints.email : AutofillHints.username],
            decoration: InputDecoration(labelText: widget.email ? '電子郵件' : '帳號'),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _password,
            enabled: !_busy,
            obscureText: !_visible,
            autocorrect: false,
            enableSuggestions: false,
            autofillHints: const [AutofillHints.password],
            decoration: InputDecoration(
              labelText: '密碼',
              suffixIcon: IconButton(
                tooltip: _visible ? '隱藏密碼' : '顯示密碼',
                onPressed: _busy ? null : () => setState(() => _visible = !_visible),
                icon: Icon(_visible ? Icons.visibility_off_outlined : Icons.visibility_outlined),
              ),
            ),
            onSubmitted: (_) {
              if (_challenge == null) _submit();
            },
          ),
          const SizedBox(height: 12),
          if (_busy)
            const LinearProgressIndicator()
          else if (_error != null)
            Text(_error!, style: TextStyle(color: cs.error))
          else if (_notice != null)
            Text(_notice!, style: TextStyle(color: cs.primary))
          else
            Text('請使用此書源的網站帳號。', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
        ]),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('取消')),
        if (_challenge != null)
          FilledButton(onPressed: _busy ? null : _verify, child: const Text('真人驗證'))
        else
          FilledButton(onPressed: _busy ? null : _submit, child: Text(_busy ? '登入中…' : '登入')),
      ],
    );
  }
}
