// 漫畫即時翻譯設定頁（分層精簡版）：
// 主頁只保留清爽設定列（辨識方式、翻譯服務、離線模型管理、語言、名詞表與快取），
// 詳細模型下載與 AI API 設定拆到各自子頁，畫面乾淨不雜亂。

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../services/app_locale.dart';
import '../services/local_manga_models.dart';
import '../services/manga_translator.dart';
import '../store.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';

class MangaTranslateSettingsPage extends StatefulWidget {
  /// 若從漫畫閱讀器進入，帶入 bookUrl 可管理該本漫畫的專有名詞表
  final String? bookUrl;
  final String? bookName;
  const MangaTranslateSettingsPage({super.key, this.bookUrl, this.bookName});

  @override
  State<MangaTranslateSettingsPage> createState() => _MangaTranslateSettingsPageState();
}

class _MangaTranslateSettingsPageState extends State<MangaTranslateSettingsPage> {
  int? _cacheBytes;

  AppStore get store => AppStore.instance;
  LocalMangaModels get models => LocalMangaModels.instance;

  @override
  void initState() {
    super.initState();
    _loadCacheSize();
    models.refreshInstalled();
  }

  Future<void> _loadCacheSize() async {
    final sz = await MangaTranslationService.instance.cacheSizeBytes();
    if (mounted) setState(() => _cacheBytes = sz);
  }

  static String _fmtBytes(int b) {
    if (b < 1024) return '$b B';
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(1)} KB';
    return '${(b / 1024 / 1024).toStringAsFixed(1)} MB';
  }

  String _ocrLabel(String v) => switch (v) {
        'manga_ocr' => '日漫離線 OCR',
        'vlm' => 'VLM 看圖',
        _ => '系統 OCR',
      };

  String _serviceSummary() {
    switch (MangaTranslateConfig.translatorEngine) {
      case 'local_llm':
        final id = LocalMangaModels.selectedLlmId;
        if (id == 'custom') {
          final p = LocalMangaModels.customGgufPath;
          return p.isEmpty ? '本機模型' : p.split(RegExp(r'[/\\]')).last;
        }
        final m = localLlmModels.firstWhere((e) => e.id == id, orElse: () => localLlmModels.first);
        return m.name.split('（').first;
      case 'llm':
        final p = llmPresets.firstWhere((e) => e.id == MangaTranslateConfig.llmPreset, orElse: () => llmPresets.first);
        return p.id == 'custom'
            ? (MangaTranslateConfig.llmModel.isEmpty ? '自訂 AI' : MangaTranslateConfig.llmModel)
            : p.label;
      default:
        return 'Google 翻譯';
    }
  }

  String _modelsSummary() {
    var count = models.isInstalledSync(mangaOcrModelPack.id) ? 1 : 0;
    for (final m in localLlmModels) {
      if (models.isInstalledSync(m.id)) count++;
    }
    if (LocalMangaModels.customGgufPath.isNotEmpty) count++;
    if (count == 0) return '未下載';
    return '已下載 $count 個';
  }

  String _srcLangLabel(String v) => switch (v) {
        'ja' => '日文',
        'ko' => '韓文',
        'en' => '英文',
        _ => '自動',
      };

  String _dstLangLabel(String v) => switch (v) {
        'zh_Hant' => '繁體中文',
        'zh_Hans' => '简体中文',
        _ => '跟隨介面',
      };

  void _pickOption({
    required String title,
    required String current,
    required List<(String value, String label)> items,
    required Future<void> Function(String value) onPick,
    bool translateLabels = true,
  }) {
    showModalBottomSheet(
      context: context,
      builder: (c) {
        final primary = Theme.of(c).colorScheme.primary;
        return SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(tr(title), style: Theme.of(c).textTheme.titleMedium),
              ),
            ),
            for (final (value, label) in items)
              ListTile(
                leading: Icon(
                  current == value ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                  color: current == value ? primary : null,
                ),
                title: Text(translateLabels ? tr(label) : label),
                onTap: () async {
                  Navigator.pop(c);
                  await onPick(value);
                },
              ),
            const SizedBox(height: 8),
          ]),
        );
      },
    );
  }

  Widget _navTile(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String value,
    required VoidCallback onTap,
    bool translateValue = true,
  }) {
    final cs = Theme.of(context).colorScheme;
    return ListTile(
      leading: Icon(icon),
      title: Text(tr(title)),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 140),
          child: Text(
            translateValue ? tr(value) : value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13.5),
          ),
        ),
        const SizedBox(width: 4),
        Icon(Icons.chevron_right, size: 18, color: cs.onSurfaceVariant),
      ]),
      onTap: onTap,
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: Listenable.merge([store, models]),
      builder: (context, _) {
        final ocr = MangaTranslateConfig.ocrEngine;
        final glossaryCount =
            widget.bookUrl != null ? MangaTranslationService.instance.glossaryOf(widget.bookUrl!).length : 0;

        return Scaffold(
          appBar: AppBar(title: Text(tr('漫畫翻譯'))),
          body: MaxWidth(
            child: ListView(
              padding: EdgeInsets.only(bottom: MediaQuery.of(context).padding.bottom + 32),
              children: [
                const SectionTitle('引擎'),
                GroupCard(children: [
                  _navTile(
                    context,
                    icon: Icons.document_scanner_outlined,
                    title: '辨識方式',
                    value: _ocrLabel(ocr),
                    onTap: () => _pickOption(
                      title: '辨識方式',
                      current: ocr,
                      items: const [
                        ('manga_ocr', '日漫離線 OCR'),
                        ('vision', '系統 OCR'),
                        ('vlm', 'VLM 看圖'),
                      ],
                      onPick: (v) => store.set('mangaOcrEngine', v),
                    ),
                  ),
                  if (ocr != 'vlm')
                    _navTile(
                      context,
                      icon: Icons.translate,
                      title: '翻譯服務',
                      value: _serviceSummary(),
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(builder: (_) => const _TranslationServicePage()),
                      ),
                    )
                  else
                    _navTile(
                      context,
                      icon: Icons.auto_awesome_outlined,
                      title: 'VLM 模型設定',
                      value: MangaTranslateConfig.llmModel.isEmpty ? '未設定' : MangaTranslateConfig.llmModel,
                      translateValue: false,
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(builder: (_) => const _TranslationServicePage(vlmOnly: true)),
                      ),
                    ),
                  _navTile(
                    context,
                    icon: Icons.download_for_offline_outlined,
                    title: '離線模型管理',
                    value: _modelsSummary(),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const _OfflineModelsPage()),
                    ),
                  ),
                ]),
                const SectionTitle('語言'),
                GroupCard(children: [
                  _navTile(
                    context,
                    icon: Icons.record_voice_over_outlined,
                    title: '來源語言',
                    value: _srcLangLabel(MangaTranslateConfig.sourceLang),
                    onTap: () => _pickOption(
                      title: '來源語言',
                      current: MangaTranslateConfig.sourceLang,
                      items: const [
                        ('auto', '自動'),
                        ('ja', '日文'),
                        ('ko', '韓文'),
                        ('en', '英文'),
                      ],
                      onPick: (v) => store.set('mangaTransSrc', v),
                    ),
                  ),
                  _navTile(
                    context,
                    icon: Icons.language_outlined,
                    title: '目標語言',
                    value: _dstLangLabel(MangaTranslateConfig.targetLangPref),
                    translateValue: MangaTranslateConfig.targetLangPref == 'auto',
                    onTap: () => _pickOption(
                      title: '目標語言',
                      current: MangaTranslateConfig.targetLangPref,
                      items: [
                        ('auto', tr('跟隨介面')),
                        ('zh_Hant', '繁體中文'),
                        ('zh_Hans', '简体中文'),
                      ],
                      translateLabels: false,
                      onPick: (v) => store.set('mangaTransDst', v),
                    ),
                  ),
                ]),
                const SectionTitle('閱讀與快取'),
                GroupCard(children: [
                  if (widget.bookUrl != null)
                    _navTile(
                      context,
                      icon: Icons.menu_book_outlined,
                      title: '本書名詞表',
                      value: glossaryCount == 0 ? '未設定' : '$glossaryCount 條',
                      onTap: () async {
                        await Navigator.push(
                          context,
                          MaterialPageRoute(builder: (_) => _GlossaryPage(bookUrl: widget.bookUrl!)),
                        );
                        if (mounted) setState(() {});
                      },
                    ),
                  SwitchListTile(
                    secondary: const Icon(Icons.bolt_outlined),
                    title: Text(tr('自動預翻後面兩頁')),
                    value: MangaTranslateConfig.autoPreload,
                    onChanged: (v) => store.set('mangaTransPreload', v),
                  ),
                  ListTile(
                    leading: const Icon(Icons.cleaning_services_outlined),
                    title: Text(tr('清除翻譯快取')),
                    trailing: Text(
                      _cacheBytes == null ? '' : _fmtBytes(_cacheBytes!),
                      style: TextStyle(color: cs.onSurfaceVariant),
                    ),
                    onTap: () async {
                      await MangaTranslationService.instance.clearCache();
                      setState(() => _cacheBytes = 0);
                      if (context.mounted) toast(context, '已清除');
                    },
                  ),
                ]),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 子頁 1：翻譯服務（Google 翻譯／本機離線模型／自訂 AI API）
class _TranslationServicePage extends StatefulWidget {
  final bool vlmOnly;
  const _TranslationServicePage({this.vlmOnly = false});

  @override
  State<_TranslationServicePage> createState() => _TranslationServicePageState();
}

class _TranslationServicePageState extends State<_TranslationServicePage> {
  final _urlCtl = TextEditingController();
  final _keyCtl = TextEditingController();
  final _modelCtl = TextEditingController();
  final _promptCtl = TextEditingController();
  bool _hideKey = true;
  bool _testing = false;

  AppStore get store => AppStore.instance;
  LocalMangaModels get models => LocalMangaModels.instance;

  @override
  void initState() {
    super.initState();
    _syncFields();
  }

  void _syncFields() {
    _urlCtl.text = MangaTranslateConfig.llmBaseUrl;
    _keyCtl.text = MangaTranslateConfig.llmApiKey;
    _modelCtl.text = MangaTranslateConfig.llmModel;
    _promptCtl.text = MangaTranslateConfig.llmPrompt;
  }

  @override
  void dispose() {
    _urlCtl.dispose();
    _keyCtl.dispose();
    _modelCtl.dispose();
    _promptCtl.dispose();
    super.dispose();
  }

  Future<void> _applyPreset(LlmPreset p) async {
    await store.set('mangaLlmPreset', p.id);
    if (p.id != 'custom') {
      await store.set('mangaLlmBaseUrl', p.baseUrl);
      await store.set('mangaLlmModel', widget.vlmOnly ? p.vlmModel : p.defaultModel);
      _urlCtl.text = p.baseUrl;
      _modelCtl.text = MangaTranslateConfig.llmModel;
    }
    if (mounted) setState(() {});
  }

  Future<void> _saveApiFields() async {
    await store.set('mangaLlmBaseUrl', _urlCtl.text.trim());
    await store.set('mangaLlmApiKey', _keyCtl.text.trim());
    await store.set('mangaLlmModel', _modelCtl.text.trim());
    await store.set('mangaLlmPrompt', _promptCtl.text.trim());
  }

  Future<void> _testApi() async {
    await _saveApiFields();
    setState(() => _testing = true);
    try {
      final out = await MangaTextTranslator.testConnection(
        baseUrl: _urlCtl.text.trim(),
        apiKey: _keyCtl.text.trim(),
        model: _modelCtl.text.trim(),
      );
      if (mounted) toast(context, '連線成功（こんにちは → $out）');
    } catch (e) {
      if (mounted) toast(context, '連線失敗：${friendlyError(e)}');
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: Listenable.merge([store, models]),
      builder: (context, _) {
        final trans = MangaTranslateConfig.translatorEngine;
        final showApi = widget.vlmOnly || trans == 'llm';
        final showLocal = !widget.vlmOnly && trans == 'local_llm';

        Widget radio(String value, String label) {
          final sel = trans == value;
          return ListTile(
            leading: Icon(sel ? Icons.radio_button_checked : Icons.radio_button_unchecked, color: sel ? cs.primary : null),
            title: Text(tr(label)),
            onTap: () => store.set('mangaTransEngine', value),
          );
        }

        return Scaffold(
          appBar: AppBar(title: Text(tr(widget.vlmOnly ? 'VLM 模型設定' : '翻譯服務'))),
          body: MaxWidth(
            child: ListView(
              padding: EdgeInsets.only(bottom: MediaQuery.of(context).padding.bottom + 32),
              children: [
                if (!widget.vlmOnly) ...[
                  const SectionTitle('服務類型'),
                  GroupCard(children: [
                    radio('free', 'Google 翻譯'),
                    radio('local_llm', '本機離線模型'),
                    radio('llm', '自訂 AI'),
                  ]),
                ],
                if (showLocal) ...[
                  const SectionTitle('目前本機模型'),
                  GroupCard(children: [
                    ListTile(
                      leading: const Icon(Icons.memory_outlined),
                      title: Text(tr(_selectedLocalName())),
                      trailing: const Icon(Icons.chevron_right, size: 18),
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(builder: (_) => const _OfflineModelsPage()),
                      ),
                    ),
                  ]),
                ],
                if (showApi) ...[
                  const SectionTitle('AI 介面設定'),
                  GroupCard(children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                      child: Wrap(spacing: 8, runSpacing: 6, children: [
                        for (final p in llmPresets)
                          ChoiceChip(
                            label: Text(tr(p.label)),
                            selected: MangaTranslateConfig.llmPreset == p.id,
                            onSelected: (_) => _applyPreset(p),
                          ),
                      ]),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 6, 16, 14),
                      child: Column(children: [
                        TextField(
                          controller: _urlCtl,
                          decoration: InputDecoration(labelText: tr('API 網址（Base URL）'), hintText: 'https://api.deepseek.com/v1'),
                          onChanged: (v) => store.set('mangaLlmBaseUrl', v.trim()),
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          controller: _keyCtl,
                          obscureText: _hideKey,
                          decoration: InputDecoration(
                            labelText: 'API Key',
                            suffixIcon: IconButton(
                              icon: Icon(_hideKey ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                              onPressed: () => setState(() => _hideKey = !_hideKey),
                            ),
                          ),
                          onChanged: (v) => store.set('mangaLlmApiKey', v.trim()),
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          controller: _modelCtl,
                          decoration: InputDecoration(labelText: tr('模型名稱'), hintText: 'deepseek-chat / gemini-2.5-flash'),
                          onChanged: (v) => store.set('mangaLlmModel', v.trim()),
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          controller: _promptCtl,
                          maxLines: 2,
                          decoration: InputDecoration(labelText: tr('補充提示詞（選填）')),
                          onChanged: (v) => store.set('mangaLlmPrompt', v.trim()),
                        ),
                        const SizedBox(height: 12),
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            onPressed: _testing ? null : _testApi,
                            icon: _testing
                                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                                : const Icon(Icons.bolt_outlined, size: 18),
                            label: Text(tr(_testing ? '測試中…' : '測試連線')),
                          ),
                        ),
                      ]),
                    ),
                  ]),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  String _selectedLocalName() {
    final id = LocalMangaModels.selectedLlmId;
    if (id == 'custom') {
      final p = LocalMangaModels.customGgufPath;
      return p.isEmpty ? '前往下載或匯入模型' : p.split(RegExp(r'[/\\]')).last;
    }
    final spec = localLlmModels.firstWhere((e) => e.id == id, orElse: () => localLlmModels.first);
    final ok = models.isInstalledSync(spec.id);
    return ok ? spec.name : '${spec.name}（未下載）';
  }
}

/// 子頁 2：離線模型管理（OCR 模型包 + GGUF 翻譯模型 + 匯入 + HF 鏡像）
class _OfflineModelsPage extends StatefulWidget {
  const _OfflineModelsPage();

  @override
  State<_OfflineModelsPage> createState() => _OfflineModelsPageState();
}

class _OfflineModelsPageState extends State<_OfflineModelsPage> {
  AppStore get store => AppStore.instance;
  LocalMangaModels get models => LocalMangaModels.instance;

  @override
  void initState() {
    super.initState();
    models.refreshInstalled();
  }

  static String _fmtBytes(int b) {
    if (b < 1024) return '$b B';
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(1)} KB';
    return '${(b / 1024 / 1024).toStringAsFixed(1)} MB';
  }

  static String _fmtSizeMb(int mb) => mb >= 1024 ? '${(mb / 1024).toStringAsFixed(2)} GB' : '$mb MB';

  Future<void> _downloadModel(LocalModelSpec spec) async {
    try {
      await models.download(spec);
      if (!mounted) return;
      if (spec.kind == 'ocr') {
        await store.set('mangaOcrEngine', 'manga_ocr');
      } else {
        await store.set('mangaLocalLlmId', spec.id);
        await store.set('mangaTransEngine', 'local_llm');
      }
      if (mounted) toast(context, '已下載 ${spec.name}');
    } catch (e) {
      if (mounted && !'$e'.contains('取消')) {
        toast(context, '下載失敗：${friendlyError(e)}');
      }
    }
  }

  Future<void> _importCustomGguf() async {
    try {
      final res = await FilePicker.pickFiles(type: FileType.any);
      final path = res?.files.single.path;
      if (path == null) return;
      if (!path.toLowerCase().endsWith('.gguf')) {
        if (mounted) toast(context, '請選擇 .gguf 模型檔');
        return;
      }
      await models.setCustomGguf(path);
      await store.set('mangaTransEngine', 'local_llm');
      if (mounted) toast(context, '已匯入本機模型');
    } catch (e) {
      if (mounted) toast(context, '匯入失敗：${friendlyError(e)}');
    }
  }

  Widget _modelTile(BuildContext context, LocalModelSpec spec, {required bool selected, VoidCallback? onSelect}) {
    final cs = Theme.of(context).colorScheme;
    final installed = models.isInstalledSync(spec.id);
    final prog = models.downloadProgress(spec.id);
    final ratio = prog == null || prog.total <= 0 ? null : (prog.received / prog.total).clamp(0.0, 1.0);

    return ListTile(
      leading: spec.kind == 'llm'
          ? Icon(
              selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
              color: selected ? cs.primary : cs.onSurfaceVariant,
            )
          : Icon(
              installed ? Icons.check_circle : Icons.document_scanner_outlined,
              color: installed ? cs.primary : cs.onSurfaceVariant,
            ),
      title: Text(tr(spec.name)),
      subtitle: prog != null
          ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const SizedBox(height: 6),
              ThinProgress(ratio ?? 0),
              const SizedBox(height: 4),
              Text('${_fmtBytes(prog.received)} / ${_fmtBytes(prog.total)}', style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
            ])
          : Text(
              installed ? '${_fmtSizeMb(spec.approxMb)} · ${tr('已下載')}' : _fmtSizeMb(spec.approxMb),
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
            ),
      trailing: prog != null
          ? IconButton(
              tooltip: tr('取消'),
              icon: const Icon(Icons.close, size: 20),
              onPressed: () => models.cancelDownload(spec.id),
            )
          : installed
              ? IconButton(
                  tooltip: tr('刪除模型'),
                  icon: const Icon(Icons.delete_outline, size: 20),
                  onPressed: () async {
                    await models.deleteModel(spec);
                    if (context.mounted) toast(context, '已刪除');
                  },
                )
              : TextButton(
                  onPressed: () => _downloadModel(spec),
                  child: Text(tr('下載')),
                ),
      onTap: installed ? onSelect : (prog == null ? () => _downloadModel(spec) : null),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: Listenable.merge([store, models]),
      builder: (context, _) {
        final selLlm = LocalMangaModels.selectedLlmId;
        final customPath = LocalMangaModels.customGgufPath;
        return Scaffold(
          appBar: AppBar(title: Text(tr('離線模型管理'))),
          body: MaxWidth(
            child: ListView(
              padding: EdgeInsets.only(bottom: MediaQuery.of(context).padding.bottom + 32),
              children: [
                const SectionTitle('辨識模型（日漫直排）'),
                GroupCard(children: [
                  _modelTile(
                    context,
                    mangaOcrModelPack,
                    selected: MangaTranslateConfig.ocrEngine == 'manga_ocr',
                    onSelect: () => store.set('mangaOcrEngine', 'manga_ocr'),
                  ),
                ]),
                const SectionTitle('翻譯模型（GGUF）'),
                GroupCard(children: [
                  for (final m in localLlmModels)
                    _modelTile(
                      context,
                      m,
                      selected: selLlm == m.id,
                      onSelect: () async {
                        await store.set('mangaLocalLlmId', m.id);
                        await store.set('mangaTransEngine', 'local_llm');
                      },
                    ),
                  ListTile(
                    leading: Icon(
                      selLlm == 'custom' && customPath.isNotEmpty ? Icons.radio_button_checked : Icons.folder_open_outlined,
                      color: selLlm == 'custom' && customPath.isNotEmpty ? cs.primary : cs.onSurfaceVariant,
                    ),
                    title: Text(customPath.isEmpty ? tr('匯入本機 .gguf 模型') : customPath.split(RegExp(r'[/\\]')).last),
                    trailing: customPath.isNotEmpty
                        ? IconButton(
                            tooltip: tr('移除'),
                            icon: const Icon(Icons.close, size: 20),
                            onPressed: () => models.removeCustomGguf(),
                          )
                        : const Icon(Icons.chevron_right, size: 18),
                    onTap: _importCustomGguf,
                  ),
                ]),
                const SectionTitle('下載來源'),
                GroupCard(children: [
                  SwitchListTile(
                    secondary: const Icon(Icons.public_outlined),
                    title: Text(tr('使用 HF 鏡像下載')),
                    value: LocalMangaModels.useHfMirror,
                    onChanged: (v) => store.set('mangaUseHfMirror', v),
                  ),
                ]),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 子頁 3：單本漫畫專有名詞表
class _GlossaryPage extends StatefulWidget {
  final String bookUrl;
  const _GlossaryPage({required this.bookUrl});

  @override
  State<_GlossaryPage> createState() => _GlossaryPageState();
}

class _GlossaryPageState extends State<_GlossaryPage> {
  Future<void> _add() async {
    final src = TextEditingController();
    final dst = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(tr('新增名詞對照')),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: src, autofocus: true, decoration: InputDecoration(labelText: tr('原文（角色名／專詞）'))),
          const SizedBox(height: 10),
          TextField(controller: dst, decoration: InputDecoration(labelText: tr('固定譯名'))),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: Text(tr('取消'))),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: Text(tr('加入'))),
        ],
      ),
    );
    final k = src.text.trim(), v = dst.text.trim();
    src.dispose();
    dst.dispose();
    if (ok == true && k.isNotEmpty && v.isNotEmpty) {
      final cur = Map<String, String>.from(MangaTranslationService.instance.glossaryOf(widget.bookUrl));
      cur[k] = v;
      await MangaTranslationService.instance.saveGlossary(widget.bookUrl, cur);
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final glossary = MangaTranslationService.instance.glossaryOf(widget.bookUrl);
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('本書名詞表')),
        actions: [
          IconButton(tooltip: tr('新增'), icon: const Icon(Icons.add), onPressed: _add),
        ],
      ),
      body: MaxWidth(
        child: glossary.isEmpty
            ? EmptyHint(
                icon: Icons.menu_book_outlined,
                title: '尚無名詞對照',
                action: FilledButton.icon(onPressed: _add, icon: const Icon(Icons.add), label: Text(tr('新增名詞對照'))),
              )
            : ListView(
                padding: EdgeInsets.only(top: 12, bottom: MediaQuery.of(context).padding.bottom + 32),
                children: [
                  GroupCard(children: [
                    for (final e in glossary.entries)
                      ListTile(
                        title: Text('${e.key}  →  ${e.value}'),
                        trailing: IconButton(
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: () async {
                            final next = Map<String, String>.from(glossary)..remove(e.key);
                            await MangaTranslationService.instance.saveGlossary(widget.bookUrl, next);
                            if (mounted) setState(() {});
                          },
                        ),
                      ),
                  ]),
                ],
              ),
      ),
    );
  }
}
