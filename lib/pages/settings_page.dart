import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/app_locale.dart';
import '../services/backup.dart';
import '../services/cover_cache.dart';
import '../services/custom_fonts.dart';
import '../services/manga_translator.dart';
import 'manga_translate_settings_page.dart';
import 'downloads_page.dart';
import 'stats_page.dart';
import 'txt_toc_rules_page.dart';
import 'tts_voices_page.dart';
import '../version.dart';
import 'palette_editor_page.dart';

import '../services/book_cache.dart';
import '../services/bookmarks.dart';
import '../services/reading_stats.dart';
import 'bookmarks_page.dart';
import 'browser_page.dart';
import '../services/webdav.dart';
import '../services/debug_log.dart';
import '../store.dart';
import '../tts/voice_labels.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'cookie_page.dart';
import 'disclaimer_page.dart';
import 'explore_page.dart';
import 'history_page.dart';
import '../ui/nav_tabs.dart';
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
  Set<int> get _hidden => hiddenTabs().where((i) => !notInNav.contains(i)).toSet();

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
        appBar: AppBar(toolbarHeight: 64, title: Text(tr('我的'), style: serifStyle(size: 30, letterSpacing: 1, color: cs.onSurface)), bottom: _busy ? const PreferredSize(preferredSize: Size.fromHeight(3), child: LinearProgressIndicator(minHeight: 3)) : null),
        body: MaxWidth(child: ListView(padding: EdgeInsets.only(bottom: MediaQuery.of(context).padding.bottom + 96), children: [
          const _WeekCard(),
          const SizedBox(height: 14),
          _group([
            _row(Icons.schedule, '閱讀紀錄', '${ReadingStats.instance.history().length} 本',
                () => Navigator.push(context, MaterialPageRoute(builder: (_) => const HistoryPage()))),
            _row(Icons.bookmark_border, '書籤與劃線', '${Bookmarks.instance.all.length}',
                () => Navigator.push(context, MaterialPageRoute(builder: (_) => const BookmarksPage()))),
            _row(Icons.download_outlined, '下載管理', _cacheBytes == null ? '' : _size(_cacheBytes!),
                () => Navigator.push(context, MaterialPageRoute(builder: (_) => const DownloadsPage()))),
          ]),
          _group([
            _row(Icons.contrast, '外觀與配色', const {'light': '日間', 'dark': '夜間'}[store.getS('themeMode')] ?? '跟隨系統',
                () => _sub('外觀與配色', _appearance)),
            _row(Icons.font_download_outlined, '字體設定', _fontSummary(),
                () => _sub('字體設定', _fontSettings)),
            _row(Icons.translate_outlined, '介面語言', AppLocale.displayLabel,
                _pickLanguage),
            _row(Icons.auto_fix_high_outlined, '漫畫翻譯', MangaTranslateConfig.summaryLabel(),
                () => Navigator.push(context, MaterialPageRoute(builder: (_) => const MangaTranslateSettingsPage()))),
            _row(Icons.headphones_outlined, '朗讀聲音', _voiceName(),
                () => Navigator.push(context, MaterialPageRoute(builder: (_) => const TtsVoicesPage()))),
            _row(Icons.notes, '淨化規則', '${ReplaceRules.instance.rules.where((r) => r.isEnabled).length} 條',
                () => Navigator.push(context, MaterialPageRoute(builder: (_) => const ReplaceRulesPage()))),
            _row(Icons.format_list_numbered, 'TXT 目錄規則', '', () => Navigator.push(context, MaterialPageRoute(builder: (_) => const TxtTocRulesPage()))),
            _row(Icons.space_dashboard_outlined, '調整導覽列', '',
                () => Navigator.push(context, MaterialPageRoute(builder: (_) => const NavTabsPage()))),
          ]),
          _group([
            _row(Icons.cloud_outlined, Platform.isIOS ? '備份與 iCloud 同步' : '備份與同步', store.getB('autoBackup') ? '自動備份' : '', () => _sub('備份與同步', _backup)),
            _row(Icons.info_outline, '關於・日誌', 'v$appVersion', () => _sub('關於・日誌', _about)),
          ]),
          if (_hidden.isNotEmpty) ...[
            const SectionTitle('已從導覽列隱藏'),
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
                    title: Text(tr(name)),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => page())),
                  ),
            ]),
          ],
        ])),
      ),
    );
  }

  /// 「我的」上的一組（白色圓角卡片）
  Widget _group(List<Widget> rows) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
      child: Material(
        color: cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: Column(children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) Divider(height: 1, indent: 52, color: cs.outlineVariant.withValues(alpha: 0.6)),
            rows[i],
          ],
        ]),
      ),
    );
  }

  /// 一列：主色圖示、名稱、右邊的值、箭頭
  Widget _row(IconData icon, String title, String value, VoidCallback onTap) {
    final cs = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      child: SizedBox(
        height: 50,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(children: [
            Icon(icon, size: 21, color: cs.primary),
            const SizedBox(width: 15),
            Expanded(child: Text(tr(title), style: const TextStyle(fontSize: 15))),
            if (value.isNotEmpty)
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 140),
                child: Text(tr(value), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
              ),
            const SizedBox(width: 6),
            Icon(Icons.chevron_right, size: 20, color: cs.onSurfaceVariant.withValues(alpha: 0.6)),
          ]),
        ),
      ),
    );
  }

  String _voiceName() => voiceDisplayName(store.getS('ttsVoice'));

  String _fontSummary() {
    final cur = store.getS('readerFont');
    if (cur.isEmpty) return '系統字體';
    for (final f in CustomFonts.instance.fonts) {
      if (f.family == cur) return f.name;
    }
    return '系統字體';
  }

  Future<void> _pickLanguage() async {
    await showModalBottomSheet<void>(
      context: context,
      builder: (c) {
        final cur = AppLocale.code;
        final primary = Theme.of(c).colorScheme.primary;
        Widget item(String value, String label) {
          final sel = cur == value;
          return ListTile(
            leading: Icon(sel ? Icons.radio_button_checked : Icons.radio_button_unchecked, color: sel ? primary : null),
            title: Text(label),
            onTap: () async {
              Navigator.pop(c);
              await AppLocale.instance.setLanguage(value);
            },
          );
        }

        return SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            item(AppLocale.system, tr('跟隨系統')),
            item(AppLocale.zhHant, '繁體中文'),
            item(AppLocale.zhHans, '简体中文'),
            const SizedBox(height: 8),
          ]),
        );
      },
    );
  }

  List<Widget> _fontSettings(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final fonts = CustomFonts.instance.fonts;
    final curReader = store.getS('readerFont');
    final curApp = store.getS('appFont');
    final readerValid = curReader.isNotEmpty && fonts.any((f) => f.family == curReader);
    final appValid = curApp.isNotEmpty && fonts.any((f) => f.family == curApp);
    final previewFamily = (readerValid && CustomFonts.instance.isLoaded(curReader)) ? curReader : null;
    final fs = store.getD('fontSize');
    final lh = store.getD('lineHeight');

    Future<void> importFont() async {
      try {
        final name = await CustomFonts.instance.import();
        if (name != null && context.mounted) {
          final f = CustomFonts.instance.fonts.last;
          await store.set('readerFont', f.family);
          if (context.mounted) toast(context, '已匯入字體「$name」');
        }
      } catch (_) {
        if (context.mounted) toast(context, '匯入失敗：不是可用的字體檔');
      }
    }

    Future<void> deleteFont(CustomFont f) async {
      final ok = await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: Text(tr('刪除字體「${f.name}」？')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d, false), child: Text(tr('取消'))),
            FilledButton(onPressed: () => Navigator.pop(d, true), child: Text(tr('刪除'))),
          ],
        ),
      );
      if (ok == true) await CustomFonts.instance.remove(f);
    }

    return [
      const SectionTitle('字體預覽'),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Text(
              tr('春眠不覺曉，處處聞啼鳥。夜來風雨聲，花落知多少。'),
              style: TextStyle(fontFamily: previewFamily, fontSize: fs.clamp(14, 28), height: lh),
            ),
          ),
        ),
      ),
      const SectionTitle('閱讀字體'),
      GroupCard(children: [
        ListTile(
          leading: Icon(!readerValid ? Icons.radio_button_checked : Icons.radio_button_unchecked,
              color: !readerValid ? cs.primary : null),
          title: Text(tr('系統字體')),
          onTap: () => store.set('readerFont', ''),
        ),
        for (final f in fonts)
          ListTile(
            leading: Icon(curReader == f.family ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                color: curReader == f.family ? cs.primary : null),
            title: Text(f.name, style: TextStyle(fontFamily: CustomFonts.instance.isLoaded(f.family) ? f.family : null)),
            trailing: IconButton(
              icon: const Icon(Icons.delete_outline, size: 20),
              tooltip: tr('刪除'),
              onPressed: () => deleteFont(f),
            ),
            onTap: () => store.set('readerFont', f.family),
          ),
        ListTile(
          leading: Icon(Icons.add_circle_outline, color: cs.primary),
          title: Text(tr('匯入自訂字體'), style: TextStyle(color: cs.primary, fontWeight: FontWeight.w600)),
          subtitle: Text(tr('支援 TTF／OTF／TTC 字體檔')),
          onTap: importFont,
        ),
      ]),
      if (fonts.isNotEmpty) ...[
        const SectionTitle('介面字體'),
        GroupCard(children: [
          ListTile(
            leading: Icon(!appValid ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                color: !appValid ? cs.primary : null),
            title: Text(tr('系統預設')),
            onTap: () => store.set('appFont', ''),
          ),
          for (final f in fonts)
            ListTile(
              leading: Icon(curApp == f.family ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                  color: curApp == f.family ? cs.primary : null),
              title: Text(f.name, style: TextStyle(fontFamily: CustomFonts.instance.isLoaded(f.family) ? f.family : null)),
              onTap: () => store.set('appFont', f.family),
            ),
        ]),
      ],
      const SectionTitle('預設閱讀排版'),
      GroupCard(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 4),
          child: Row(children: [
            SizedBox(width: 48, child: Text(tr('字級'))),
            Expanded(
              child: Slider(
                value: fs.clamp(12, 36),
                min: 12,
                max: 36,
                divisions: 24,
                onChanged: (v) => store.set('fontSize', v),
              ),
            ),
            SizedBox(width: 36, child: Text('${fs.round()}', textAlign: TextAlign.end)),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 4, 18, 12),
          child: Row(children: [
            SizedBox(width: 48, child: Text(tr('行距'))),
            Expanded(
              child: Slider(
                value: lh.clamp(1.2, 2.8),
                min: 1.2,
                max: 2.8,
                divisions: 16,
                onChanged: (v) => store.set('lineHeight', double.parse(v.toStringAsFixed(1))),
              ),
            ),
            SizedBox(width: 36, child: Text(lh.toStringAsFixed(1), textAlign: TextAlign.end)),
          ]),
        ),
      ]),
    ];
  }

  /// 子頁：內容由 [build] 產生，設定改了會即時更新
  void _sub(String title, List<Widget> Function(BuildContext) build) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ListenableBuilder(
          listenable: store,
          builder: (c, _) => Scaffold(
            appBar: AppBar(title: Text(tr(title))),
            body: MaxWidth(
              child: ListView(
                padding: EdgeInsets.only(top: 4, bottom: MediaQuery.of(c).padding.bottom + 24),
                children: build(c),
              ),
            ),
          ),
        ),
      ),
    ).then((_) {
      if (mounted) setState(() {});
    });
  }

  List<Widget> _appearance(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return [
          const SectionTitle('配色'),
          SizedBox(
            height: 92,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: [
                _PaletteSwatch(
                  palette: paperPalette,
                  selected: !AppTheme.useCustom && !AppTheme.plain,
                  dark: Theme.of(context).brightness == Brightness.dark,
                  onTap: () async {
                    await store.set('basePalette', 'paper');
                    await store.set('useCustomPalette', false);
                  },
                ),
                _PaletteSwatch(
                  palette: palettes.first,
                  selected: !AppTheme.useCustom && AppTheme.plain,
                  dark: Theme.of(context).brightness == Brightness.dark,
                  onTap: () async {
                    await store.set('basePalette', 'plain');
                    await store.set('useCustomPalette', false);
                  },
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
                    Text(tr(store.get<Map?>('customPalette') == null ? '自訂' : '編輯自訂'), style: const TextStyle(fontSize: 12)),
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
              segments: [
                ButtonSegment(value: 'system', label: Text(tr('跟隨系統'))),
                ButtonSegment(value: 'light', label: Text(tr('日間'))),
                ButtonSegment(value: 'dark', label: Text(tr('夜間'))),
              ],
              selected: {store.getS('themeMode')},
              onSelectionChanged: (v) => store.set('themeMode', v.first),
            ),
          ),
          const SizedBox(height: 12),
          GroupCard(children: [
            SwitchListTile(
              secondary: const Icon(Icons.play_circle_outline),
              title: Text(tr('書架顯示「繼續閱讀」卡片')),
              subtitle: Text(tr('書架最上方的大卡片')),
              value: store.getB('showContinueCard'),
              onChanged: (v) => store.set('showContinueCard', v),
            ),
            SwitchListTile(
              secondary: const Icon(Icons.auto_stories_outlined),
              title: Text(tr('開書動畫')),
              subtitle: Text(tr('從書架打開時，封面像書一樣翻開')),
              value: store.getB('bookOpenAnim'),
              onChanged: (v) => store.set('bookOpenAnim', v),
            ),
          ]),
          const SectionTitle('閱讀紀錄與書架'),
          GroupCard(children: [
            SwitchListTile(
              secondary: const Icon(Icons.library_add_outlined),
              title: Text(tr('退出時詢問加入書架')),
              value: store.getB('askAddToShelf'),
              onChanged: (v) => store.set('askAddToShelf', v),
            ),
            SwitchListTile(
              secondary: const Icon(Icons.visibility_off_outlined),
              title: Text(tr('無痕模式')),
              subtitle: Text(tr('不留閱讀紀錄、不算進統計')),
              value: store.getB('incognito'),
              onChanged: (v) => store.set('incognito', v),
            ),
          ]),
    ];
  }

  List<Widget> _backup(BuildContext context) => [
          SectionTitle(Platform.isIOS ? 'iCloud 雲碟／檔案' : '備份檔案'),
          GroupCard(children: [
            ListTile(
              leading: const Icon(Icons.cloud_upload_outlined),
              title: Text(tr(Platform.isIOS ? '完整備份到 iCloud 雲碟' : '匯出完整備份')),
              subtitle: Text(tr('ZIP 壓縮封裝：含書源、書架、登入資訊、Cookie、設定與已替換章節，請勿公開分享')),
              onTap: _busy ? null : () => _fileJob(() async => await Backup.saveToFiles() ? '已儲存備份' : null),
            ),
            ListTile(
              leading: const Icon(Icons.cloud_download_outlined),
              title: Text(tr(Platform.isIOS ? '從 iCloud 雲碟還原' : '從檔案還原')),
              subtitle: Text(tr('選擇 .zip 或舊版 .json 備份檔，與目前資料合併')),
              onTap: _busy
                  ? null
                  : () => _fileJob(() async {
                        final r = await Backup.restoreFromFiles();
                        return r == null ? null : '還原 ${r.$1} 個書源、${r.$2} 本書';
                      }),
            ),
            SwitchListTile(
              secondary: const Icon(Icons.save_outlined),
              title: Text(tr('自動備份')),
              subtitle: Text(tr(Platform.isIOS
                  ? '完整備份至 檔案 App →「我的 iPhone」→「$appName」'
                  : '儲存在 App 內，解除安裝前請先匯出備份')),
              value: store.getB('autoBackup'),
              onChanged: (v) async {
                await store.set('autoBackup', v);
                if (v) await Backup.writeAuto();
              },
            ),
            if (Platform.isAndroid)
              ListTile(
                leading: const Icon(Icons.restore),
                title: Text(tr('還原上次自動備份')),
                onTap: _busy ? null : () => _fileJob(() async {
                  final file = await Backup.autoFile();
                  if (!await file.exists()) return '尚無自動備份';
                  final (s, b) = await Backup.restoreBytes(await file.readAsBytes());
                  return '還原 $s 個書源、$b 本書';
                }),
              ),
          ]),
          const SectionTitle('WebDAV 同步'),
          GroupCard(children: [
            ListTile(
              leading: const Icon(Icons.cloud_outlined),
              title: Text(tr('伺服器')),
              subtitle: Text(store.getS('webdavUrl').isEmpty ? tr('尚未設定（堅果雲、Nextcloud…）') : store.getS('webdavUrl'),
                  maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: const Icon(Icons.chevron_right),
              onTap: _webdavDialog,
            ),
            ListTile(
              leading: const Icon(Icons.backup_outlined),
              title: Text(tr('完整備份到雲端')),
              subtitle: Text(tr('ZIP 壓縮：含書源、書架、登入資訊、Cookie、設定與已替換章節')),
              onTap: _busy
                  ? null
                  : () => _davJob((d) async {
                        await d.backup();
                        return '備份完成';
                      }),
            ),
            ListTile(
              leading: const Icon(Icons.settings_backup_restore),
              title: Text(tr('從雲端還原')),
              subtitle: Text(tr('與目前資料合併')),
              onTap: _busy
                  ? null
                  : () => _davJob((d) async {
                        final (s, b) = await d.restore();
                        return '還原 $s 個書源、$b 本書';
                      }),
            ),
            SwitchListTile(
              secondary: const Icon(Icons.sync),
              title: Text(tr('同步閱讀進度')),
              value: store.getB('syncProgress'),
              onChanged: (v) => store.set('syncProgress', v),
            ),
          ]),
      ];

  List<Widget> _about(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return [
          const SectionTitle('資料'),
          GroupCard(children: [
            ListTile(
              leading: const Icon(Icons.cookie_outlined),
              title: Text(tr('Cookie 管理')),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const CookiePage())),
            ),
            ListTile(
              leading: const Icon(Icons.cleaning_services_outlined),
              title: Text(tr('清除離線快取')),
              trailing: Text(_cacheBytes == null ? '' : _size(_cacheBytes!), style: TextStyle(color: cs.onSurfaceVariant)),
              onTap: () async {
                await BookCache.clearAll();
                await CoverCache.instance.clear();
                await MangaTranslationService.instance.clearCache();
                setState(() => _cacheBytes = 0);
                if (context.mounted) toast(context, '已清除');
              },
            ),
            ListTile(
              leading: const Icon(Icons.receipt_long_outlined),
              title: Text(tr('日誌')),
              subtitle: Text(tr('朗讀、聽書、影片、書源 JS 的執行紀錄')),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const DebugLogPage())),
            ),
          ]),
          const SectionTitle('關於'),
          GroupCard(children: [
            ListTile(
              leading: Icon(Icons.auto_stories, color: cs.primary),
              title: Text(tr('$appName（$appEnglishName）')),
              subtitle: Text(tr('相容 Legado 與 Aidoku 書源 · GPL-3.0')),
              trailing: const Icon(Icons.open_in_new, size: 18),
              onTap: () => _openExternalRepo(context),
            ),
            ListTile(
              leading: const Icon(Icons.new_releases_outlined),
              title: Text(tr('版本')),
              trailing: Text('$appVersion（$appBuild）', style: TextStyle(color: cs.onSurfaceVariant)),
            ),
            ListTile(
              leading: const Icon(Icons.code_outlined),
              title: Text(tr('開源專案與參考致謝')),
              subtitle: Text(tr('Legado、legado-ios、Aidoku、VeneraX 等')),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => showCredits(context),
            ),
            ListTile(
              leading: const Icon(Icons.balance_outlined),
              title: Text(tr('開源協議')),
              subtitle: Text(tr('GNU GPL-3.0 與第三方套件授權')),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => showLicenseInfo(context),
            ),
            ListTile(
              leading: const Icon(Icons.gavel_outlined),
              title: Text(tr('免責協議')),
              subtitle: Text(tr('協議版本：$disclaimerVersion · 更新日期：$disclaimerUpdatedAt')),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => showDisclaimer(context),
            ),
          ]),
    ];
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

class _WeekCard extends StatelessWidget {
  const _WeekCard();

  @override
  Widget build(BuildContext context) {
    final sf = AppSurfaces.of(context);
    final bg = sf.heroBg, fg = sf.heroFg;
    final hot = bg.computeLuminance() < 0.3 ? amber : Theme.of(context).colorScheme.primary;
    return ListenableBuilder(
      listenable: ReadingStats.instance,
      builder: (context, _) {
        final stats = ReadingStats.instance;
        final now = DateTime.now();
        final today = DateTime(now.year, now.month, now.day);
        final monday = today.subtract(Duration(days: today.weekday - 1));
        final secs = [for (var i = 0; i < 7; i++) stats.days[ReadingStats.dayKey(monday.add(Duration(days: i)))]?.seconds ?? 0];
        final total = secs.fold<int>(0, (a, b) => a + b);
        final maxS = secs.fold<int>(1, (a, b) => b > a ? b : a);
        final streak = stats.currentStreak;
        final h = total ~/ 3600, m = total % 3600 ~/ 60;
        const days = '一二三四五六日';
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
          child: Material(
            color: bg,
            borderRadius: BorderRadius.circular(20),
            child: InkWell(
              borderRadius: BorderRadius.circular(20),
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const StatsPage())),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(tr('本週閱讀'), style: TextStyle(fontSize: 12, letterSpacing: 2, color: fg.withValues(alpha: 0.72))),
                        const SizedBox(height: 2),
                        Text(tr(h > 0 ? '$h 小時 $m 分' : '$m 分鐘'), style: serifStyle(size: 24, color: fg)),
                      ]),
                    ),
                    if (streak > 0)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(color: hot.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(14)),
                        child: Text(tr('連續 $streak 天'), style: TextStyle(fontSize: 12, color: hot, fontWeight: FontWeight.w600)),
                      ),
                  ]),
                  const SizedBox(height: 12),
                  SizedBox(
                    height: 76,
                    child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                      for (var i = 0; i < 7; i++)
                        Expanded(
                          child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                            Container(
                              width: 22,
                              height: 6 + 46 * secs[i] / maxS,
                              decoration: BoxDecoration(
                                color: i == today.weekday - 1 ? hot : fg.withValues(alpha: 0.28),
                                borderRadius: BorderRadius.circular(6),
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(days[i], style: TextStyle(fontSize: 10, color: fg.withValues(alpha: 0.75))),
                          ]),
                        ),
                    ]),
                  ),
                ]),
              ),
            ),
          ),
        );
      },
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
          Text(tr(p.name), style: TextStyle(fontSize: 12, fontWeight: selected ? FontWeight.w800 : FontWeight.w500)),
        ]),
      ),
    );
  }
}

Future<void> showDisclaimer(BuildContext context) => Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => const DisclaimerPage(blocking: false)),
    );

const _repoUrl = 'https://github.com/snowyen0909/YueDuo';

Future<void> _openExternalRepo(BuildContext context) async {
  try {
    final ok = await launchUrl(Uri.parse(_repoUrl), mode: LaunchMode.externalApplication);
    if (ok) return;
  } catch (_) {}
  if (context.mounted) {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => BrowserPage(url: _repoUrl, title: tr('$appName（$appEnglishName）'))),
    );
  }
}

Future<void> showCredits(BuildContext context) => showDialog<void>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(tr('開源專案與參考致謝')),
        content: SingleChildScrollView(
          child: SelectableText(
            tr(
              '專案位址：\n$_repoUrl\n\n'
              '參考項目：\n'
              '・gedoor/legado（GPL-3.0）\n  https://github.com/gedoor/legado\n'
              '・Aminark/legado-ios\n  https://github.com/Aminark/legado-ios\n'
              '・Aidoku/Aidoku（MIT）\n  https://github.com/Aidoku/Aidoku\n'
              '・Kyosee/VeneraX\n  https://github.com/Kyosee/VeneraX\n'
              '・CHANG-JUI-LIN/Yuedu-reader（MPL-2.0）\n  https://github.com/CHANG-JUI-LIN/Yuedu-reader\n'
              '・autobcb/read\n  https://github.com/autobcb/read\n'
              '・autobcb/qysg\n  https://github.com/autobcb/qysg\n\n'
              '第三方開源元件：\n'
              '・OpenCC（Apache-2.0）\n'
              '・Sherpa-ONNX（Apache-2.0）\n'
              '・ONNX Runtime（MIT）\n'
              '・llama.cpp / llamadart（MIT）\n'
              '・flutter_page_curl（MIT）\n'
              '・Flutter 及相關社群套件',
            ),
            style: const TextStyle(fontSize: 13, height: 1.55),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(const ClipboardData(text: _repoUrl));
              Navigator.pop(d);
              toast(context, '已複製專案網址');
            },
            child: Text(tr('複製網址')),
          ),
          FilledButton(onPressed: () => Navigator.pop(d), child: Text(tr('關閉'))),
        ],
      ),
    );

Future<void> showLicenseInfo(BuildContext context) => showDialog<void>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(tr('開源協議（GPL-3.0）')),
        content: SingleChildScrollView(
          child: Text(
            tr(
              '本專案依 GNU General Public License v3.0（GPL-3.0）授權開源。\n\n'
              '・可自由使用、研究、修改與散布原始碼。\n'
              '・公開散布修改後的衍生版本時，須維持 GPL-3.0 授權並保留原始版權聲明。\n'
              '・本軟體按「現狀」提供，不附帶任何擔保。\n\n'
              '完整授權全文請見專案根目錄 LICENSE 檔案。',
            ),
            style: const TextStyle(height: 1.55),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(d);
              showLicensePage(
                context: context,
                applicationName: tr('$appName（$appEnglishName）'),
                applicationVersion: '$appVersion（$appBuild）',
                applicationLegalese: 'GPL-3.0 · $_repoUrl',
              );
            },
            child: Text(tr('第三方授權')),
          ),
          FilledButton(onPressed: () => Navigator.pop(d), child: Text(tr('關閉'))),
        ],
      ),
    );
