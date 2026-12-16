import 'package:flutter/material.dart';

import '../services/backup.dart';
import '../tts/offline_voices.dart';
import 'downloads_page.dart';
import 'stats_page.dart';
import 'tts_voices_page.dart';
import '../version.dart';
import 'palette_editor_page.dart';

import '../services/book_cache.dart';
import '../services/webdav.dart';
import '../services/debug_log.dart';
import '../store.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'cookie_page.dart';
import 'explore_page.dart';
import 'history_page.dart';
import 'web_browser_page.dart';
import 'replace_rules_page.dart';
import 'rss_page.dart';
import 'sources_page.dart';
import '../services/replace_rules.dart';

/// 「我的」：外觀、WebDAV 同步、資料管理
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  Set<int> get _hidden => (AppStore.instance.get<List?>('hiddenTabs') ?? const []).whereType<num>().map((e) => e.toInt()).toSet();

  AppStore get store => AppStore.instance;
  int? _cacheBytes;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    BookCache.totalBytes().then((v) => mounted ? setState(() => _cacheBytes = v) : null);
  }

  String _size(int b) => b > 1 << 20 ? '${(b / (1 << 20)).toStringAsFixed(1)} MB' : '${(b / 1024).toStringAsFixed(0)} KB';

  Future<void> _webdavDialog() async {
    final url = TextEditingController(text: store.getS('webdavUrl'));
    final user = TextEditingController(text: store.getS('webdavUser'));
    final pass = TextEditingController(text: store.getS('webdavPass'));
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('WebDAV 設定'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: url, decoration: const InputDecoration(labelText: '伺服器網址', hintText: 'https://dav.jianguoyun.com/dav/')),
            const SizedBox(height: 10),
            TextField(controller: user, decoration: const InputDecoration(labelText: '帳號')),
            const SizedBox(height: 10),
            TextField(controller: pass, obscureText: true, decoration: const InputDecoration(labelText: '密碼（堅果雲請用應用密碼）')),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('儲存並測試')),
        ],
      ),
    );
    if (ok != true) return;
    await store.set('webdavUrl', url.text.trim());
    await store.set('webdavUser', user.text.trim());
    await store.set('webdavPass', pass.text);
    await _davJob((d) async {
      final err = await d.check();
      return err == null ? '連線成功' : '連線失敗：$err';
    });
  }

  Future<void> _davJob(Future<String> Function(WebDav) job) async {
    final d = WebDav.fromSettings();
    if (d == null) {
      toast(context, '請先設定 WebDAV');
      return;
    }
    setState(() => _busy = true);
    try {
      final msg = await job(d);
      if (mounted) toast(context, msg);
    } catch (e) {
      if (mounted) toast(context, '失敗：$e');
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) => Scaffold(
        appBar: AppBar(toolbarHeight: 64, title: Text('我的', style: Theme.of(context).textTheme.headlineSmall), bottom: _busy ? const PreferredSize(preferredSize: Size.fromHeight(3), child: LinearProgressIndicator(minHeight: 3)) : null),
        body: MaxWidth(child: ListView(padding: EdgeInsets.only(bottom: MediaQuery.of(context).padding.bottom + 24), children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
            child: Row(children: [
              _Stat(label: '書架', value: '${store.shelf.length}'),
              _Stat(label: '書源', value: '${store.sources.length}'),
              _Stat(label: '快取', value: _cacheBytes == null ? '…' : _size(_cacheBytes!)),
            ]),
          ),
          const SizedBox(height: 8),
          GroupCard(children: [
            ListTile(
              leading: const Icon(Icons.history),
              title: const Text('閱讀紀錄'),
              subtitle: const Text('讀過的書，依日期排列；和統計分開管理'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const HistoryPage())),
            ),
            SwitchListTile(
              secondary: const Icon(Icons.visibility_off_outlined),
              title: const Text('無痕模式'),
              subtitle: const Text('不留閱讀紀錄、不算進統計；書架上的書仍會記住讀到哪'),
              value: store.getB('incognito'),
              onChanged: (v) => store.set('incognito', v),
            ),
          ]),
          const SectionTitle('外觀'),
          SizedBox(
            height: 92,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: [
                _PaletteSwatch(
                  palette: palettes.first,
                  selected: !AppTheme.useCustom,
                  dark: Theme.of(context).brightness == Brightness.dark,
                  onTap: () => store.set('useCustomPalette', false),
                ),
                if (store.get<Map?>('customPalette') != null)
                  _PaletteSwatch(
                    palette: paletteFromMap(store.get<Map?>('customPalette')),
                    selected: AppTheme.useCustom,
                    dark: Theme.of(context).brightness == Brightness.dark,
                    onTap: () => AppTheme.useCustom
                        ? Navigator.push(context, MaterialPageRoute(builder: (_) => const PaletteEditorPage()))
                        : store.set('useCustomPalette', true),
                  ),
                GestureDetector(
                  onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const PaletteEditorPage())),
                  child: Column(children: [
                    Container(
                      width: 64,
                      height: 60,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: cs.outlineVariant),
                      ),
                      child: Icon(store.get<Map?>('customPalette') == null ? Icons.add : Icons.palette_outlined, color: cs.onSurfaceVariant),
                    ),
                    const SizedBox(height: 6),
                    Text(store.get<Map?>('customPalette') == null ? '自訂' : '編輯自訂', style: const TextStyle(fontSize: 12)),
                  ]),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: SegmentedButton<String>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: 'system', label: Text('跟隨系統')),
                ButtonSegment(value: 'light', label: Text('日間')),
                ButtonSegment(value: 'dark', label: Text('夜間')),
              ],
              selected: {store.getS('themeMode')},
              onSelectionChanged: (v) => store.set('themeMode', v.first),
            ),
          ),
          const SizedBox(height: 12),
          GroupCard(children: [
            SwitchListTile(
              secondary: const Icon(Icons.play_circle_outline),
              title: const Text('書架顯示「繼續閱讀」卡片'),
              subtitle: const Text('書架最上方的大卡片'),
              value: store.getB('showContinueCard'),
              onChanged: (v) => store.set('showContinueCard', v),
            ),
            ListTile(
              leading: const Icon(Icons.space_bar),
              title: const Text('導覽列文字'),
              subtitle: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: SegmentedButton<String>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: 'selected', label: Text('選中時')),
                    ButtonSegment(value: 'all', label: Text('全部')),
                    ButtonSegment(value: 'none', label: Text('不顯示')),
                  ],
                  selected: {store.getS('navLabels').isEmpty ? 'selected' : store.getS('navLabels')},
                  onSelectionChanged: (v) => store.set('navLabels', v.first),
                ),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.tab_outlined),
              title: const Text('導覽列分頁'),
              subtitle: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Wrap(spacing: 8, children: [
                  for (final (i, name) in const [(6, '瀏覽'), (1, '發現'), (2, '訂閱'), (3, '書源'), (4, '統計')])
                    FilterChip(
                      label: Text(name),
                      selected: !_hidden.contains(i),
                      onSelected: (on) {
                        final h = {..._hidden};
                        on ? h.remove(i) : h.add(i);
                        store.set('hiddenTabs', h.toList()..sort());
                      },
                    ),
                ]),
              ),
            ),
          ]),
          if (_hidden.isNotEmpty)
            GroupCard(children: [
              for (final (i, name, icon, page) in [
                (1, '發現', Icons.explore_outlined, () => const ExplorePage()),
                (2, '訂閱', Icons.rss_feed_outlined, () => const RssPage()),
                (3, '書源', Icons.hub_outlined, () => const SourcesPage()),
                (4, '閱讀統計', Icons.insights_outlined, () => const StatsPage()),
                (6, '閱讀瀏覽器', Icons.travel_explore_outlined, () => const WebBrowserPage()),
              ])
                if (_hidden.contains(i))
                  ListTile(
                    leading: Icon(icon),
                    title: Text(name),
                    subtitle: const Text('已從導覽列隱藏'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => page())),
                  ),
            ]),
          const SectionTitle('閱讀'),
          GroupCard(children: [
            ListTile(
              leading: const Icon(Icons.cleaning_services_outlined),
              title: const Text('淨化規則'),
              subtitle: Text('已啟用 ${ReplaceRules.instance.rules.where((r) => r.isEnabled).length} 條・把正文的廣告、雜訊換掉或刪掉'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const ReplaceRulesPage())),
            ),
          ]),
          const SectionTitle('朗讀'),
          GroupCard(children: [
            ListTile(
              leading: const Icon(Icons.record_voice_over_outlined),
              title: const Text('朗讀聲音'),
              subtitle: Text(() {
                final id = store.getS('ttsVoice');
                if (id.startsWith('edge:')) return 'Edge：${id.substring(5)}';
                if (id.startsWith('azure:')) return '微軟：${id.substring(6)}';
                final v = id.isEmpty ? null : OfflineVoiceManager.instance.byId(id);
                return v == null ? '系統語音' : '離線：${v.name}';
              }()),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const TtsVoicesPage())),
            ),
          ]),
          const SectionTitle('iCloud 雲碟／檔案'),
          GroupCard(children: [
            ListTile(
              leading: const Icon(Icons.cloud_upload_outlined),
              title: const Text('備份到 iCloud 雲碟'),
              subtitle: const Text('跳出「儲存到檔案」後選 iCloud 雲碟'),
              onTap: _busy ? null : () => _fileJob(() async => await Backup.saveToFiles() ? '已儲存備份' : null),
            ),
            ListTile(
              leading: const Icon(Icons.cloud_download_outlined),
              title: const Text('從 iCloud 雲碟還原'),
              subtitle: const Text('選擇備份檔，與目前資料合併'),
              onTap: _busy
                  ? null
                  : () => _fileJob(() async {
                        final r = await Backup.restoreFromFiles();
                        return r == null ? null : '還原 ${r.$1} 個書源、${r.$2} 本書';
                      }),
            ),
            SwitchListTile(
              secondary: const Icon(Icons.save_outlined),
              title: const Text('自動備份'),
              subtitle: const Text('有變動就存一份到 檔案 App →「我的 iPhone」→「閱讀」'),
              value: store.getB('autoBackup'),
              onChanged: (v) async {
                await store.set('autoBackup', v);
                if (v) await Backup.writeAuto();
              },
            ),
          ]),
          const SectionTitle('WebDAV 同步'),
          GroupCard(children: [
            ListTile(
              leading: const Icon(Icons.cloud_outlined),
              title: const Text('伺服器'),
              subtitle: Text(store.getS('webdavUrl').isEmpty ? '尚未設定（堅果雲、Nextcloud…）' : store.getS('webdavUrl'),
                  maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: const Icon(Icons.chevron_right),
              onTap: _webdavDialog,
            ),
            ListTile(
              leading: const Icon(Icons.backup_outlined),
              title: const Text('備份到雲端'),
              subtitle: const Text('書源、書架與設定'),
              onTap: _busy
                  ? null
                  : () => _davJob((d) async {
                        await d.backup();
                        return '備份完成';
                      }),
            ),
            ListTile(
              leading: const Icon(Icons.settings_backup_restore),
              title: const Text('從雲端還原'),
              subtitle: const Text('與目前資料合併'),
              onTap: _busy
                  ? null
                  : () => _davJob((d) async {
                        final (s, b) = await d.restore();
                        return '還原 $s 個書源、$b 本書';
                      }),
            ),
            SwitchListTile(
              secondary: const Icon(Icons.sync),
              title: const Text('同步閱讀進度'),
              value: store.getB('syncProgress'),
              onChanged: (v) => store.set('syncProgress', v),
            ),
          ]),
          const SectionTitle('資料'),
          GroupCard(children: [
            ListTile(
              leading: const Icon(Icons.download_done_outlined),
              title: const Text('下載管理'),
              subtitle: const Text('查看、閱讀、刪除已下載的章節'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const DownloadsPage())),
            ),
            ListTile(
              leading: const Icon(Icons.cookie_outlined),
              title: const Text('Cookie 管理'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const CookiePage())),
            ),
            ListTile(
              leading: const Icon(Icons.cleaning_services_outlined),
              title: const Text('清除離線快取'),
              trailing: Text(_cacheBytes == null ? '' : _size(_cacheBytes!), style: TextStyle(color: cs.onSurfaceVariant)),
              onTap: () async {
                await BookCache.clearAll();
                setState(() => _cacheBytes = 0);
                if (context.mounted) toast(context, '已清除');
              },
            ),
            ListTile(
              leading: const Icon(Icons.receipt_long_outlined),
              title: const Text('日誌'),
              subtitle: const Text('朗讀、聽書、影片、書源 JS 的執行紀錄'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const DebugLogPage())),
            ),
          ]),
          const SectionTitle('關於'),
          GroupCard(children: [
            ListTile(
              leading: Icon(Icons.auto_stories, color: cs.primary),
              title: const Text('閱讀 · Flutter 版'),
              subtitle: const Text('相容 Legado（開源閱讀）書源 · GPL-3.0'),
            ),
            ListTile(
              leading: const Icon(Icons.new_releases_outlined),
              title: const Text('版本'),
              trailing: Text('$appVersion（$appBuild）', style: TextStyle(color: cs.onSurfaceVariant)),
            ),
          ]),
        ])),
      ),
    );
  }

  Future<void> _fileJob(Future<String?> Function() job) async {
    setState(() => _busy = true);
    try {
      final msg = await job();
      if (msg != null && mounted) toast(context, msg);
    } catch (e) {
      if (mounted) toast(context, '失敗：${friendlyError(e)}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

}

class _Stat extends StatelessWidget {
  final String label;
  final String value;
  const _Stat({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Expanded(
      child: Card(
        margin: const EdgeInsets.symmetric(horizontal: 4),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 18),
          child: Column(children: [
            Text(value, style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 2),
            Text(label, style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12)),
          ]),
        ),
      ),
    );
  }
}

class _PaletteSwatch extends StatelessWidget {
  final Palette palette;
  final bool selected;
  final bool dark;
  final VoidCallback onTap;
  const _PaletteSwatch({required this.palette, required this.selected, required this.dark, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = palette;
    final bg = dark ? p.nBg : p.bg, card = dark ? p.nCard : p.card, ink = dark ? p.nInk : p.ink, accent = dark ? p.nAccent : p.accent;
    final cs = Theme.of(context).colorScheme;
    return GestureDetector(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.only(right: 12),
        child: Column(children: [
          Container(
            width: 64,
            height: 60,
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: selected ? cs.primary : cs.outlineVariant, width: selected ? 2.5 : 1),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Container(height: 8, width: 34, decoration: BoxDecoration(color: ink, borderRadius: BorderRadius.circular(4))),
              const SizedBox(height: 5),
              Expanded(child: Container(decoration: BoxDecoration(color: card, borderRadius: BorderRadius.circular(6)))),
              const SizedBox(height: 5),
              Container(height: 8, width: 20, decoration: BoxDecoration(color: accent, borderRadius: BorderRadius.circular(4))),
            ]),
          ),
          const SizedBox(height: 6),
          Text(p.name, style: TextStyle(fontSize: 12, fontWeight: selected ? FontWeight.w800 : FontWeight.w500)),
        ]),
      ),
    );
  }
}
