// 漫畫即時翻譯設定頁：
// - 辨識方式：日漫離線 OCR（可選下載 ONNX）／系統 OCR／VLM 看圖
// - 翻譯引擎：本機離線 AI（可選下載 GGUF）／免費翻譯／自訂 AI
// - 離線模型管理（下載進度、取消、刪除、匯入自備 .gguf、HF 鏡像切換）
// - 語言、API 範本與連線測試、單本漫畫名詞表、快取與預翻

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
  final _urlCtl = TextEditingController();
  final _keyCtl = TextEditingController();
  final _modelCtl = TextEditingController();
  final _promptCtl = TextEditingController();
  bool _hideKey = true;
  bool _testing = false;
  int? _cacheBytes;

  AppStore get store => AppStore.instance;
  LocalMangaModels get models => LocalMangaModels.instance;

  @override
  void initState() {
    super.initState();
    _syncFields();
    _loadCacheSize();
    models.refreshInstalled();
  }

  void _syncFields() {
    _urlCtl.text = MangaTranslateConfig.llmBaseUrl;
    _keyCtl.text = MangaTranslateConfig.llmApiKey;
    _modelCtl.text = MangaTranslateConfig.llmModel;
    _promptCtl.text = MangaTranslateConfig.llmPrompt;
  }

  Future<void> _loadCacheSize() async {
    final sz = await MangaTranslationService.instance.cacheSizeBytes();
    if (mounted) setState(() => _cacheBytes = sz);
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
      await store.set('mangaLlmModel', MangaTranslateConfig.ocrEngine == 'vlm' ? p.vlmModel : p.defaultModel);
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
      final res = await FilePicker.platform.pickFiles(type: FileType.any);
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

  Future<void> _addGlossaryEntry() async {
    final url = widget.bookUrl;
    if (url == null) return;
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
      final cur = Map<String, String>.from(MangaTranslationService.instance.glossaryOf(url));
      cur[k] = v;
      await MangaTranslationService.instance.saveGlossary(url, cur);
      if (mounted) setState(() {});
    }
  }

  static String _fmtBytes(int b) {
    if (b < 1024) return '$b B';
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(1)} KB';
    return '${(b / 1024 / 1024).toStringAsFixed(1)} MB';
  }

  static String _fmtSizeMb(int mb) => mb >= 1024 ? '${(mb / 1024).toStringAsFixed(2)} GB' : '$mb MB';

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
        final ocr = MangaTranslateConfig.ocrEngine;
        final trans = MangaTranslateConfig.translatorEngine;
        final needRemoteLlm = ocr == 'vlm' || trans == 'llm';
        final customPath = LocalMangaModels.customGgufPath;
        final selLlm = LocalMangaModels.selectedLlmId;
        final glossary = widget.bookUrl != null ? MangaTranslationService.instance.glossaryOf(widget.bookUrl!) : const <String, String>{};

        return Scaffold(
          appBar: AppBar(title: Text(tr('漫畫翻譯'))),
          body: MaxWidth(
            child: ListView(
              padding: EdgeInsets.only(bottom: MediaQuery.of(context).padding.bottom + 32),
              children: [
                const SectionTitle('辨識方式'),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: SegmentedButton<String>(
                    showSelectedIcon: false,
                    segments: [
                      ButtonSegment(value: 'manga_ocr', label: Text(tr('日漫離線'))),
                      ButtonSegment(value: 'vision', label: Text(tr('系統 OCR'))),
                      ButtonSegment(value: 'vlm', label: Text(tr('VLM 看圖'))),
                    ],
                    selected: {ocr},
                    onSelectionChanged: (v) async {
                      await store.set('mangaOcrEngine', v.first);
                      _syncFields();
                    },
                  ),
                ),
                if (ocr != 'vlm') ...[
                  const SectionTitle('翻譯引擎'),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: SegmentedButton<String>(
                      showSelectedIcon: false,
                      segments: [
                        ButtonSegment(value: 'local_llm', label: Text(tr('本機模型'))),
                        ButtonSegment(value: 'free', label: Text(tr('免費翻譯'))),
                        ButtonSegment(value: 'llm', label: Text(tr('自訂 AI'))),
                      ],
                      selected: {trans},
                      onSelectionChanged: (v) => store.set('mangaTransEngine', v.first),
                    ),
                  ),
                ],
                const SectionTitle('離線模型（自選下載）'),
                GroupCard(children: [
                  _modelTile(
                    context,
                    mangaOcrModelPack,
                    selected: ocr == 'manga_ocr',
                    onSelect: () => store.set('mangaOcrEngine', 'manga_ocr'),
                  ),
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
                        : const Icon(Icons.chevron_right),
                    onTap: _importCustomGguf,
                  ),
                  SwitchListTile(
                    secondary: const Icon(Icons.public_outlined),
                    title: Text(tr('使用 HF 鏡像下載')),
                    value: LocalMangaModels.useHfMirror,
                    onChanged: (v) => store.set('mangaUseHfMirror', v),
                  ),
                ]),
                const SectionTitle('語言'),
                GroupCard(children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(tr('來源語言'), style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
                      const SizedBox(height: 8),
                      Wrap(spacing: 8, runSpacing: 6, children: [
                        for (final (v, label) in const [
                          ('auto', '自動'),
                          ('ja', '日文'),
                          ('ko', '韓文'),
                          ('en', '英文'),
                        ])
                          ChoiceChip(
                            label: Text(tr(label)),
                            selected: MangaTranslateConfig.sourceLang == v,
                            onSelected: (_) => store.set('mangaTransSrc', v),
                          ),
                      ]),
                    ]),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(tr('目標語言'), style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: SegmentedButton<String>(
                          showSelectedIcon: false,
                          segments: [
                            ButtonSegment(value: 'auto', label: Text(tr('跟隨介面'))),
                            ButtonSegment(value: 'zh_Hant', label: const Text('繁體中文')),
                            ButtonSegment(value: 'zh_Hans', label: const Text('简体中文')),
                          ],
                          selected: {MangaTranslateConfig.targetLangPref},
                          onSelectionChanged: (v) => store.set('mangaTransDst', v.first),
                        ),
                      ),
                    ]),
                  ),
                ]),
                if (needRemoteLlm) ...[
                  const SectionTitle('AI 模型設定'),
                  GroupCard(children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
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
                if (widget.bookUrl != null) ...[
                  SectionTitle(
                    '本書名詞表',
                    trailing: TextButton.icon(
                      onPressed: _addGlossaryEntry,
                      icon: const Icon(Icons.add, size: 18),
                      label: Text(tr('新增')),
                    ),
                  ),
                  GroupCard(children: [
                    if (glossary.isEmpty)
                      ListTile(title: Text(tr('尚無名詞對照'), style: TextStyle(color: cs.onSurfaceVariant)))
                    else
                      for (final e in glossary.entries)
                        ListTile(
                          title: Text('${e.key}  →  ${e.value}'),
                          trailing: IconButton(
                            icon: const Icon(Icons.close, size: 18),
                            onPressed: () async {
                              final next = Map<String, String>.from(glossary)..remove(e.key);
                              await MangaTranslationService.instance.saveGlossary(widget.bookUrl!, next);
                              if (mounted) setState(() {});
                            },
                          ),
                        ),
                  ]),
                ],
                const SectionTitle('快取與預翻'),
                GroupCard(children: [
                  SwitchListTile(
                    secondary: const Icon(Icons.auto_awesome_outlined),
                    title: Text(tr('自動預翻後面兩頁')),
                    value: MangaTranslateConfig.autoPreload,
                    onChanged: (v) => store.set('mangaTransPreload', v),
                  ),
                  ListTile(
                    leading: const Icon(Icons.cleaning_services_outlined),
                    title: Text(tr('清除翻譯快取')),
                    trailing: Text(_cacheBytes == null ? '' : _fmtBytes(_cacheBytes!), style: TextStyle(color: cs.onSurfaceVariant)),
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
