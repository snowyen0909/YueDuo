import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';

import '../services/debug_log.dart';
import '../store.dart';
import '../tts/azure_tts.dart';
import '../tts/cloud_tts.dart';
import '../tts/edge_tts.dart';
import '../tts/http_tts.dart';
import '../tts/offline_voices.dart';
import '../tts/read_aloud.dart';
import '../tts/voice_clone.dart';
import '../tts/voice_labels.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'reader_listen_sheet.dart';
import 'tts_sources_page.dart';
import 'voice_clone_page.dart';
import 'voice_picker_sheet.dart';

/// 朗讀設定頁：精簡分組（目前聲音 → 聲音來源 → 語速 → 播放與外觀 → 說書與發音）
class TtsVoicesPage extends StatefulWidget {
  const TtsVoicesPage({super.key});

  @override
  State<TtsVoicesPage> createState() => _TtsVoicesPageState();
}

class _TtsVoicesPageState extends State<TtsVoicesPage> {
  final mgr = OfflineVoiceManager.instance;
  final store = AppStore.instance;
  final clones = LocalVoiceCloneManager.instance;
  final _downloading = <String, double>{};
  bool _importing = false;
  String? _previewing;
  final _player = AudioPlayer();

  List<AzureVoice> _azureVoices = builtinAzureVoices;
  List<AzureVoice> _edgeVoices = EdgeTts.builtinVoices;

  @override
  void initState() {
    super.initState();
    mgr.load();
    clones.load();
  }

  @override
  void dispose() {
    _player.dispose();
    super.dispose();
  }

  Future<void> _import() async {
    final r = await FilePicker.pickFiles(type: FileType.any);
    final path = r?.files.firstOrNull?.path;
    if (path == null) return;
    setState(() => _importing = true);
    try {
      final v = await mgr.importArchive(path);
      await store.set('ttsVoice', v.id);
      if (mounted) toast(context, '已匯入「${v.name}」（${v.numSpeakers} 種聲音）');
    } catch (e) {
      if (mounted) toast(context, '匯入失敗：${friendlyError(e)}');
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _download(RecommendedVoice rv) async {
    setState(() => _downloading[rv.id] = 0);
    try {
      final v = await mgr.download(rv, progress: (p) {
        if (mounted) setState(() => _downloading[rv.id] = p);
      });
      if (rv.id.startsWith('kokoro') && v.numSpeakers > 0) {
        await store.set('ttsVoice', '${v.id}#${kokoroFeaturedVoices.first.sid}');
        await store.set('ttsSpeaker', kokoroFeaturedVoices.first.sid);
      } else {
        await store.set('ttsVoice', v.id);
      }
      await ReadAloud.instance.refreshEngine();
      if (mounted) toast(context, '已安裝「${v.name}」');
    } catch (e) {
      if (mounted) toast(context, '下載失敗：${friendlyError(e)}');
    } finally {
      if (mounted) setState(() => _downloading.remove(rv.id));
    }
  }

  Future<void> _previewOffline(OfflineVoice v, int sid) async {
    setState(() => _previewing = v.id);
    try {
      final (samples, rate) = await mgr.synthesize(v, '天色漸暗，街燈一盞一盞亮起來。他翻開書，紙頁發出細微的聲響。', sid: sid);
      final f = File('${(await getTemporaryDirectory()).path}/tts_preview.wav');
      await f.writeAsBytes(wavBytes(samples, rate));
      await _player.setFilePath(f.path);
      await _player.play();
    } catch (e) {
      if (mounted) toast(context, '試聽失敗：${friendlyError(e)}');
    } finally {
      if (mounted) setState(() => _previewing = null);
    }
  }

  String _voiceName(String shortName, List<AzureVoice> list) {
    for (final v in list) {
      if (v.shortName == shortName) return '${v.localName}（${v.localeLabel}）';
    }
    return shortName;
  }

  Future<void> _previewEdge(String voice) async {
    try {
      final mp3 = await EdgeTts.synthesize('天色漸暗，街燈一盞一盞亮起來。他翻開書，紙頁發出細微的聲響。', voice);
      final f = File('${(await getTemporaryDirectory()).path}/edge_preview.mp3');
      await f.writeAsBytes(mp3);
      await _player.setFilePath(f.path);
      await _player.play();
    } catch (e) {
      if (mounted) toast(context, '試聽失敗：${friendlyError(e)}');
    }
  }

  Future<void> _previewAzure(String voice) async {
    try {
      final mp3 = await AzureTts.synthesize('天色漸暗，街燈一盞一盞亮起來。他翻開書，紙頁發出細微的聲響。', voice);
      final f = File('${(await getTemporaryDirectory()).path}/azure_preview.mp3');
      await f.writeAsBytes(mp3);
      await _player.setFilePath(f.path);
      await _player.play();
    } catch (e) {
      if (mounted) toast(context, '試聽失敗：${friendlyError(e)}');
    }
  }

  Future<void> _editAzure() async {
    final key = TextEditingController(text: AzureTts.key);
    final region = TextEditingController(text: AzureTts.region.isEmpty ? 'eastasia' : AzureTts.region);
    String? error;
    var testing = false;
    await showDialog<void>(
      context: context,
      builder: (d) => StatefulBuilder(
        builder: (d, setD) => AlertDialog(
          title: const Text('Azure 語音服務'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text(
                '申請步驟：\n'
                '1. 到 portal.azure.com 註冊（可用免費帳戶）\n'
                '2. 建立資源，搜尋「語音服務」（Speech），定價層選「Free F0」\n'
                '3. 建好後到「金鑰與端點」，複製「金鑰 1」和「位置／區域」',
                style: TextStyle(fontSize: 13, height: 1.5),
              ),
              const SizedBox(height: 12),
              TextField(controller: key, decoration: const InputDecoration(labelText: '金鑰'), autocorrect: false),
              const SizedBox(height: 8),
              TextField(controller: region, decoration: const InputDecoration(labelText: '區域（例如 eastasia、japaneast）'), autocorrect: false),
              if (error != null) ...[
                const SizedBox(height: 8),
                Text(error!, style: TextStyle(color: Theme.of(d).colorScheme.error, fontSize: 13)),
              ],
            ]),
          ),
          actions: [
            if (AzureTts.configured)
              TextButton(
                onPressed: () async {
                  await store.set('azureKey', '');
                  if (store.getS('ttsVoice').startsWith('azure:')) await store.set('ttsVoice', '');
                  if (d.mounted) Navigator.pop(d);
                },
                child: const Text('清除'),
              ),
            TextButton(onPressed: () => Navigator.pop(d), child: const Text('取消')),
            FilledButton(
              onPressed: testing
                  ? null
                  : () async {
                      setD(() {
                        testing = true;
                        error = null;
                      });
                      try {
                        final list = await AzureTts.voices(key: key.text.trim(), region: region.text.trim().toLowerCase());
                        await store.set('azureKey', key.text.trim());
                        await store.set('azureRegion', region.text.trim().toLowerCase());
                        _azureVoices = list.isEmpty ? builtinAzureVoices : list;
                        if (d.mounted) Navigator.pop(d);
                      } catch (e) {
                        setD(() {
                          testing = false;
                          error = friendlyError(e);
                        });
                      }
                    },
              child: Text(testing ? '測試中…' : '儲存'),
            ),
          ],
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _showVoicePicker({
    required List<AzureVoice> voices,
    required String prefix,
    required Future<void> Function(String) onPreview,
  }) async {
    final groups = <String, List<AzureVoice>>{};
    for (final v in voices) {
      groups.putIfAbsent(v.localeLabel, () => []).add(v);
    }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => FractionallySizedBox(
        heightFactor: 0.8,
        child: ListenableBuilder(
          listenable: store,
          builder: (c, _) => ListView(children: [
            for (final g in groups.entries) ...[
              SectionTitle(g.key),
              for (final v in g.value)
                RadioListTile<String>(
                  value: '$prefix${v.shortName}',
                  groupValue: store.getS('ttsVoice'),
                  onChanged: (x) async {
                    if (x == null) return;
                    await store.set('ttsVoice', x);
                    await ReadAloud.instance.refreshEngine();
                  },
                  title: Text('${v.localName}　${v.gender == 'Female' ? '女聲' : '男聲'}'),
                  subtitle: Text(v.styles.isEmpty ? v.shortName : '${v.shortName}・${v.styles.length} 種情緒風格',
                      style: const TextStyle(fontSize: 12)),
                  secondary: IconButton(icon: const Icon(Icons.play_arrow), onPressed: () => onPreview(v.shortName)),
                ),
            ],
          ]),
        ),
      ),
    );
  }

  Future<void> _pickEdgeVoice() async {
    try {
      final list = await EdgeTts.voices();
      if (list.isNotEmpty) _edgeVoices = list;
    } catch (_) {}
    if (!mounted) return;
    await _showVoicePicker(voices: _edgeVoices, prefix: 'edge:', onPreview: _previewEdge);
  }

  Future<void> _pickAzureVoice() async {
    try {
      final list = await AzureTts.voices();
      if (list.isNotEmpty) _azureVoices = list;
    } catch (_) {}
    if (!mounted) return;
    await _showVoicePicker(voices: _azureVoices, prefix: 'azure:', onPreview: _previewAzure);
  }

  /// 本機聲音複刻管理面板（錄音複刻、引擎下載、管理已複刻列表）
  Future<void> _showLocalCloneSheet() => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (c) => FractionallySizedBox(
          heightFactor: 0.72,
          child: ListenableBuilder(
            listenable: Listenable.merge([store, clones]),
            builder: (c, _) {
              final cs = Theme.of(c).colorScheme;
              final cur = store.getS('ttsVoice');
              return ListView(padding: const EdgeInsets.fromLTRB(0, 0, 0, 28), children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(20, 0, 20, 10),
                  child: Text('本機聲音複刻', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
                ),
                GroupCard(children: [
                  ListTile(
                    leading: CircleAvatar(
                      radius: 18,
                      backgroundColor: cs.primaryContainer,
                      child: Icon(Icons.add, color: cs.onPrimaryContainer),
                    ),
                    title: Text('複刻一個聲音', style: TextStyle(fontWeight: FontWeight.w700, color: cs.primary)),
                    subtitle: const Text('錄 10 秒自己的聲音或匯入錄音・不連網不花錢'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () async {
                      final created = await openVoiceClonePage(c);
                      if (created != null) {
                        await store.set('ttsVoice', created.voiceId);
                        await ReadAloud.instance.refreshEngine();
                      }
                    },
                  ),
                  ListTile(
                    leading: const Icon(Icons.memory_outlined),
                    title: const Text('離線複刻引擎（ZipVoice 中英）'),
                    subtitle: clones.downloadProgress != null
                        ? Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: LinearProgressIndicator(value: clones.downloadProgress),
                          )
                        : Text(clones.isEngineReady ? '已就緒（離線可用）' : '一鍵下載・約 ${LocalVoiceCloneManager.modelMb} MB'),
                    trailing: clones.isEngineReady
                        ? Icon(Icons.check_circle, color: cs.primary)
                        : (clones.downloadProgress != null
                            ? Text('${(clones.downloadProgress! * 100).round()}%')
                            : FilledButton.tonal(
                                onPressed: () async {
                                  try {
                                    await clones.downloadEngine();
                                    if (c.mounted) toast(c, '離線複刻引擎已下載完成');
                                  } catch (e) {
                                    if (c.mounted) toast(c, '下載失敗：${friendlyError(e)}');
                                  }
                                },
                                child: const Text('下載'),
                              )),
                  ),
                ]),
                if (clones.clones.isNotEmpty) ...[
                  const SectionTitle('我的複刻聲音'),
                  GroupCard(children: [
                    for (final item in clones.clones)
                      RadioListTile<String>(
                        value: item.voiceId,
                        groupValue: cur,
                        onChanged: (_) async {
                          await store.set('ttsVoice', item.voiceId);
                          await ReadAloud.instance.refreshEngine();
                        },
                        title: Text(item.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: Text('${(item.durationMs / 1000).toStringAsFixed(1)} 秒樣本 · 僅留在本裝置'),
                        secondary: Row(mainAxisSize: MainAxisSize.min, children: [
                          IconButton(
                            tooltip: '試聽',
                            icon: const Icon(Icons.play_arrow_rounded),
                            onPressed: () => previewVoice(c, item.voiceId),
                          ),
                          IconButton(
                            tooltip: '刪除',
                            icon: const Icon(Icons.delete_outline, size: 20),
                            onPressed: () async {
                              await clones.removeClone(item.id);
                              if (cur == item.voiceId) await store.set('ttsVoice', '');
                            },
                          ),
                        ]),
                      ),
                  ]),
                ],
              ]);
            },
          ),
        ),
      );

  /// 新增聲音來源／進階模型管理（Azure、OpenAI、MiMo、Legado httpTTS、更多離線模型與自訂匯入）
  Future<void> _openMoreSources() => Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => StatefulBuilder(
            builder: (c, setInner) => Scaffold(
              appBar: AppBar(
                title: const Text('新增聲音來源'),
                actions: [
                  IconButton(
                    tooltip: '匯入 Sherpa-ONNX 模型',
                    icon: const Icon(Icons.file_open_outlined),
                    onPressed: _importing
                        ? null
                        : () async {
                            await _import();
                            setInner(() {});
                          },
                  ),
                ],
              ),
              body: ListenableBuilder(
                listenable: Listenable.merge([mgr, store]),
                builder: (c, _) {
                  final cs = Theme.of(c).colorScheme;
                  final cur = store.getS('ttsVoice');
                  final installedIds = mgr.voices.map((v) => v.id).toSet();
                  final otherInstalled = mgr.voices.where((v) => v.kind != 'zipvoice').toList();
                  return ListView(padding: const EdgeInsets.fromLTRB(0, 8, 0, 40), children: [
                    if (_importing)
                      const Padding(
                        padding: EdgeInsets.all(16),
                        child: Row(children: [
                          SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.5)),
                          SizedBox(width: 12),
                          Text('解壓縮並載入模型中…'),
                        ]),
                      ),
                    const SectionTitle('雲端與第三方朗讀'),
                    GroupCard(children: [
                      ListTile(
                        leading: _sourceIcon(Icons.key_outlined, cs),
                        title: Text(AzureTts.configured ? '微軟 Azure（${AzureTts.region}）' : '微軟 Azure 神經語音'),
                        subtitle: Text(AzureTts.configured ? '已設定金鑰・點此更改或清除' : '需自備 Azure 金鑰（免費層每月 50 萬字）'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () async {
                          await _editAzure();
                          setInner(() {});
                        },
                      ),
                      if (AzureTts.configured)
                        ListTile(
                          leading: _sourceIcon(Icons.record_voice_over_outlined, cs),
                          title: const Text('選擇 Azure 聲音'),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: _pickAzureVoice,
                        ),
                      ListTile(
                        leading: _sourceIcon(Icons.cloud_outlined, cs),
                        title: const Text('OpenAI 相容／雲端聲音克隆'),
                        subtitle: const Text('OpenAI、CosyVoice、GPT-SoVITS、SiliconFlow'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => Navigator.push(
                            c, MaterialPageRoute(builder: (_) => const CloudTtsPage(service: CloudTtsService.openai))),
                      ),
                      ListTile(
                        leading: _sourceIcon(Icons.auto_awesome_outlined, cs),
                        title: const Text('小米 MiMo 語音'),
                        subtitle: const Text('支援自然語言表演指示'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => Navigator.push(
                            c, MaterialPageRoute(builder: (_) => const CloudTtsPage(service: CloudTtsService.mimo))),
                      ),
                      ListTile(
                        leading: _sourceIcon(Icons.settings_voice_outlined, cs),
                        title: const Text('Legado 朗讀引擎（httpTTS）'),
                        subtitle: Text('已匯入 ${HttpTtsStore.instance.sources.length} 個'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => Navigator.push(c, MaterialPageRoute(builder: (_) => const HttpTtsPage())),
                      ),
                    ]),
                    const SectionTitle('下載更多離線模型'),
                    GroupCard(children: [
                      for (final rv in recommendedVoices)
                        ListTile(
                          title: Text(rv.name),
                          subtitle: Text('${rv.desc}・約 ${rv.mb} MB'),
                          trailing: installedIds.contains(rv.id)
                              ? Icon(Icons.check_circle, color: cs.primary)
                              : _downloading.containsKey(rv.id)
                                  ? SizedBox(
                                      width: 40,
                                      height: 40,
                                      child: Stack(alignment: Alignment.center, children: [
                                        CircularProgressIndicator(
                                            value: _downloading[rv.id] == 0 ? null : _downloading[rv.id], strokeWidth: 2.8),
                                        Text('${((_downloading[rv.id] ?? 0) * 100).round()}', style: const TextStyle(fontSize: 10.5)),
                                      ]),
                                    )
                                  : FilledButton.tonal(
                                      onPressed: () async {
                                        await _download(rv);
                                        setInner(() {});
                                      },
                                      child: const Text('下載'),
                                    ),
                        ),
                      ListTile(
                        leading: const Icon(Icons.file_open_outlined),
                        title: const Text('匯入本機 Sherpa-ONNX 模型'),
                        subtitle: const Text('支援 .tar.bz2 / .zip 模型壓縮檔'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: _importing
                            ? null
                            : () async {
                                await _import();
                                setInner(() {});
                              },
                      ),
                    ]),
                    if (otherInstalled.isNotEmpty) ...[
                      const SectionTitle('已安裝的離線模型'),
                      GroupCard(children: [
                        for (final v in otherInstalled)
                          _voiceTile(v, cur == v.id || cur.startsWith('${v.id}#'), cs, onRefresh: () => setInner(() {})),
                      ]),
                    ],
                  ]);
                },
              ),
            ),
          ),
        ),
      );

  Widget _sourceIcon(IconData icon, ColorScheme cs, {Color? color}) => Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: cs.surfaceContainerHighest.withValues(alpha: 0.7),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(icon, size: 20, color: color ?? cs.onSurface),
      );

  String _activeVoiceTitle(String current) {
    if (current.startsWith('edge:')) return 'Edge ${_voiceName(current.substring(5), _edgeVoices)}';
    if (current.startsWith('azure:')) return '微軟 ${_voiceName(current.substring(6), _azureVoices)}';
    return voiceDisplayName(current);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final kokoroRv = recommendedVoices.firstWhere((r) => r.id.startsWith('kokoro'));

    return Scaffold(
      appBar: AppBar(
        title: const Text('朗讀'),
        actions: [
          IconButton(
            tooltip: '朗讀紀錄',
            icon: const Icon(Icons.receipt_long_outlined),
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const DebugLogPage())),
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: Listenable.merge([mgr, store, clones]),
        builder: (context, _) {
          final current = store.getS('ttsVoice');
          final kokoro = clones.kokoroVoice;
          final kokoroProg = _downloading[kokoroRv.id];
          final speedMult = (store.getD('ttsRate') / 0.5).clamp(0.8, 3.0);

          return ListView(padding: const EdgeInsets.fromLTRB(0, 8, 0, 40), children: [
            // ── 目前使用的聲音（點一下開聲音挑選面板，右側可試聽） ──
            GroupCard(children: [
              InkWell(
                onTap: () => showVoicePickerSheet(context),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
                  child: Row(children: [
                    _sourceIcon(Icons.graphic_eq, cs, color: cs.primary),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(
                          _activeVoiceTitle(current),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          voiceOriginSubtitle(current),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
                        ),
                      ]),
                    ),
                    IconButton(
                      tooltip: '試聽',
                      icon: const Icon(Icons.play_arrow_rounded),
                      onPressed: () => previewVoice(context, current),
                    ),
                    Text('換聲音', style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
                    Icon(Icons.chevron_right, size: 18, color: cs.onSurfaceVariant),
                  ]),
                ),
              ),
            ]),

            // ── 聲音來源（對齊語閱單一精簡卡片） ──
            const SectionTitle('聲音來源'),
            GroupCard(children: [
              ListTile(
                leading: _sourceIcon(Icons.graphic_eq, cs),
                title: Row(children: [
                  const Flexible(child: Text('離線自然語音（Kokoro）', maxLines: 1, overflow: TextOverflow.ellipsis)),
                  const SizedBox(width: 6),
                  const Tag('本機離線'),
                ]),
                subtitle: kokoroProg != null
                    ? Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: LinearProgressIndicator(value: kokoroProg == 0 ? null : kokoroProg),
                      )
                    : Text(kokoro != null ? '已安裝・${kokoroFeaturedVoices.length} 個精選自然音色' : '一鍵下載（${kokoroRv.mb} MB）・斷網暢聽'),
                trailing: kokoroProg != null
                    ? Text('${(kokoroProg * 100).round()}%', style: const TextStyle(fontSize: 12.5))
                    : (kokoro == null
                        ? FilledButton.tonal(
                            style: FilledButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(horizontal: 12),
                            ),
                            onPressed: () => _download(kokoroRv),
                            child: const Text('下載'),
                          )
                        : const Icon(Icons.chevron_right)),
                onTap: () => kokoro != null ? showVoicePickerSheet(context) : _download(kokoroRv),
              ),
              ListTile(
                leading: _sourceIcon(Icons.mic_none_rounded, cs),
                title: Row(children: [
                  const Flexible(child: Text('本機聲音複刻', maxLines: 1, overflow: TextOverflow.ellipsis)),
                  const SizedBox(width: 6),
                  const Tag('不連網'),
                ]),
                subtitle: Text(
                  clones.clones.isNotEmpty
                      ? '已複刻 ${clones.clones.length} 個聲音・${clones.isEngineReady ? '離線可用' : '需下載引擎'}'
                      : '錄 10 秒自己的聲音・不連網、不花錢',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: _showLocalCloneSheet,
              ),
              ListTile(
                leading: _sourceIcon(Icons.public_rounded, cs),
                title: Row(children: [
                  const Flexible(child: Text('微軟 Edge 語音（免金鑰）', maxLines: 1, overflow: TextOverflow.ellipsis)),
                  const SizedBox(width: 6),
                  const Tag('免金鑰'),
                ]),
                subtitle: const Text('選擇 Edge 聲音'),
                trailing: const Icon(Icons.chevron_right),
                onTap: _pickEdgeVoice,
              ),
              ListTile(
                leading: _sourceIcon(Icons.phone_iphone_outlined, cs),
                title: Row(children: [
                  const Flexible(child: Text('這台裝置・系統語音', maxLines: 1, overflow: TextOverflow.ellipsis)),
                  const SizedBox(width: 6),
                  const Tag('本機離線'),
                ]),
                subtitle: const Text('免下載，直接調用系統語音'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SystemVoicesPage())),
              ),
              ListTile(
                leading: _sourceIcon(Icons.add, cs),
                title: const Text('新增聲音來源'),
                subtitle: const Text('Azure、OpenAI、小米 MiMo、Legado、自訂模型'),
                trailing: const Icon(Icons.chevron_right),
                onTap: _openMoreSources,
              ),
            ]),

            // ── 語速（與閱讀頁聽書面板同步） ──
            const SectionTitle('語速'),
            GroupCard(children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                child: Row(children: [
                  Text('慢', style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
                  Expanded(
                    child: Slider(
                      value: speedMult,
                      min: 0.8,
                      max: 3.0,
                      divisions: 22,
                      onChanged: (v) => store.set('ttsRate', (v * 0.5).clamp(0.2, 1.5)),
                      onChangeEnd: (_) => ReadAloud.instance.applyRate(),
                    ),
                  ),
                  Text('快', style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
                  const SizedBox(width: 10),
                  SizedBox(
                    width: 42,
                    child: Text(
                      '${speedMult.toStringAsFixed(1)}×',
                      textAlign: TextAlign.right,
                      style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
                    ),
                  ),
                ]),
              ),
            ]),

            // ── 播放與高亮 ──
            const SectionTitle('播放與高亮'),
            GroupCard(children: [
              SwitchListTile(
                title: const Text('與背景音樂同時播放'),
                subtitle: const Text('開啟後聽歌切歌不會打斷聽書朗讀'),
                value: store.getB('ttsMixWithOthers'),
                onChanged: (v) async {
                  await store.set('ttsMixWithOthers', v);
                  await ReadAloud.instance.applyAudioMix();
                },
              ),
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: const Text('朗讀高亮'),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  CircleAvatar(radius: 5, backgroundColor: ttsHighlightDotColor(cs)),
                  const SizedBox(width: 6),
                  Text(ttsHighlightSummary(), style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
                  const Icon(Icons.chevron_right),
                ]),
                onTap: () => showTtsHighlightSheet(context),
              ),
            ]),

            // ── 說書與發音 ──
            const SectionTitle('說書與發音'),
            GroupCard(children: [
              SwitchListTile(
                title: const Text('多角色朗讀'),
                subtitle: const Text('依角色與 AI 導演自動分配聲音'),
                value: store.getB('ttsRoleMode'),
                onChanged: (v) async {
                  await store.set('ttsRoleMode', v);
                  await ReadAloud.instance.refreshEngine();
                },
              ),
              SwitchListTile(
                title: const Text('情緒演繹'),
                subtitle: const Text('依台詞語氣調整風格與語調'),
                value: store.getB('ttsEmotionMode'),
                onChanged: (v) async {
                  await store.set('ttsEmotionMode', v);
                  await ReadAloud.instance.refreshEngine();
                },
              ),
              ListTile(
                title: const Text('讀音替換'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const PronunciationPage())),
              ),
            ]),
          ]);
        },
      ),
    );
  }

  Widget _voiceTile(OfflineVoice v, bool selected, ColorScheme cs, {VoidCallback? onRefresh}) {
    final sid = (store.get<int?>('ttsSpeaker') ?? 0).clamp(0, v.numSpeakers - 1);
    return Column(children: [
      RadioListTile<String>(
        value: v.id,
        groupValue: selected ? v.id : store.getS('ttsVoice'),
        onChanged: (_) async {
          await store.set('ttsVoice', v.id);
          if ((store.get<int?>('ttsSpeaker') ?? 0) >= v.numSpeakers) await store.set('ttsSpeaker', 0);
          await ReadAloud.instance.refreshEngine();
          onRefresh?.call();
        },
        title: Text(v.name),
        subtitle: Text('${v.kindLabel}・${v.numSpeakers} 種聲音${v.sampleRate > 0 ? '・${v.sampleRate ~/ 1000} kHz' : ''}'),
        secondary: PopupMenuButton<String>(
          onSelected: (a) async {
            if (a == 'remove') {
              if (store.getS('ttsVoice') == v.id || store.getS('ttsVoice').startsWith('${v.id}#')) {
                await store.set('ttsVoice', '');
              }
              await mgr.remove(v);
              onRefresh?.call();
            } else if (a == 'rename') {
              final c = TextEditingController(text: v.name);
              final name = await showDialog<String>(
                context: context,
                builder: (d) => AlertDialog(
                  title: const Text('重新命名'),
                  content: TextField(controller: c, autofocus: true),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(d), child: const Text('取消')),
                    FilledButton(onPressed: () => Navigator.pop(d, c.text.trim()), child: const Text('確定')),
                  ],
                ),
              );
              if (name != null && name.isNotEmpty) {
                mgr.rename(v, name);
                onRefresh?.call();
              }
            }
          },
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'rename', child: Text('重新命名')),
            PopupMenuItem(value: 'remove', child: Text('刪除')),
          ],
        ),
      ),
      if (selected)
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 16, 12),
          child: Row(children: [
            if (v.numSpeakers > 1) ...[
              const Text('聲音編號'),
              IconButton(
                icon: const Icon(Icons.remove_circle_outline),
                onPressed: sid > 0 ? () => store.set('ttsSpeaker', sid - 1) : null,
              ),
              SizedBox(width: 36, child: Text('$sid', textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w700))),
              IconButton(
                icon: const Icon(Icons.add_circle_outline),
                onPressed: sid < v.numSpeakers - 1 ? () => store.set('ttsSpeaker', sid + 1) : null,
              ),
            ],
            const Spacer(),
            FilledButton.tonalIcon(
              onPressed: _previewing != null ? null : () => _previewOffline(v, sid),
              icon: _previewing == v.id
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.play_arrow),
              label: const Text('試聽'),
            ),
          ]),
        ),
    ]);
  }
}
