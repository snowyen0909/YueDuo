import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';

import '../store.dart';
import '../services/debug_log.dart';
import '../tts/azure_tts.dart';
import '../tts/edge_tts.dart';
import '../tts/offline_voices.dart';
import '../tts/cloud_tts.dart';
import '../tts/http_tts.dart';
import '../tts/read_aloud.dart';
import '../tts/voice_clone.dart';
import '../tts/voice_labels.dart';
import 'reader_listen_sheet.dart';
import 'tts_sources_page.dart';
import 'voice_clone_page.dart';
import 'voice_picker_sheet.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';

/// 朗讀聲音：系統語音或匯入的離線神經語音
class TtsVoicesPage extends StatefulWidget {
  const TtsVoicesPage({super.key});

  @override
  State<TtsVoicesPage> createState() => _TtsVoicesPageState();
}

class _TtsVoicesPageState extends State<TtsVoicesPage> {
  final mgr = OfflineVoiceManager.instance;
  final store = AppStore.instance;
  final _downloading = <String, double>{};
  bool _importing = false;
  String? _previewing;
  final _player = AudioPlayer();

  @override
  void initState() {
    super.initState();
    mgr.load();
    LocalVoiceCloneManager.instance.load();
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
      await store.set('ttsVoice', v.id);
      if (mounted) toast(context, '已安裝「${v.name}」');
    } catch (e) {
      if (mounted) toast(context, '下載失敗：${friendlyError(e)}');
    } finally {
      if (mounted) setState(() => _downloading.remove(rv.id));
    }
  }

  Future<void> _preview(OfflineVoice v, int sid) async {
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

  List<AzureVoice> _azureVoices = builtinAzureVoices;
  List<AzureVoice> _edgeVoices = EdgeTts.builtinVoices;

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
                  onChanged: (x) => store.set('ttsVoice', x),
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

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('朗讀聲音'),
        actions: [
          IconButton(
            tooltip: '朗讀紀錄',
            icon: const Icon(Icons.receipt_long_outlined),
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const DebugLogPage())),
          ),
          IconButton(tooltip: '匯入語音模型', icon: const Icon(Icons.file_open_outlined), onPressed: _importing ? null : _import),
        ],
      ),
      body: ListenableBuilder(
        listenable: Listenable.merge([mgr, store, LocalVoiceCloneManager.instance]),
        builder: (context, _) {
          final current = store.getS('ttsVoice');
          final installedIds = mgr.voices.map((v) => v.id).toSet();
          final clones = LocalVoiceCloneManager.instance;
          return ListView(padding: const EdgeInsets.fromLTRB(0, 8, 0, 40), children: [
            if (_importing)
              const Padding(
                padding: EdgeInsets.all(16),
                child: Row(children: [
                  SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.5)),
                  SizedBox(width: 12),
                  Text('解壓縮並載入模型中…大檔案需要一點時間'),
                ]),
              ),
            const SectionTitle('播放模式'),
            GroupCard(children: [
              SwitchListTile(
                title: const Text('與背景音樂同時播放'),
                subtitle: const Text('可邊放音樂邊聽書'),
                value: store.getB('ttsMixWithOthers'),
                onChanged: (v) async {
                  await store.set('ttsMixWithOthers', v);
                  await ReadAloud.instance.applyAudioMix();
                },
              ),
            ]),
            const SectionTitle('使用中的聲音'),
            GroupCard(children: [
              RadioListTile<String>(
                value: '',
                groupValue: current,
                onChanged: (v) => store.set('ttsVoice', ''),
                title: const Text('系統語音'),
                subtitle: const Text('iPhone 內建聲音'),
              ),
              if (current.startsWith('edge:'))
                RadioListTile<String>(
                  value: current,
                  groupValue: current,
                  onChanged: (_) {},
                  title: Text('Edge ${_voiceName(current.substring(5), _edgeVoices)}'),
                  subtitle: const Text('微軟 Edge 線上神經語音（免金鑰）'),
                  secondary: IconButton(
                    icon: const Icon(Icons.play_arrow),
                    onPressed: () => _previewEdge(current.substring(5)),
                  ),
                ),
              if (current.startsWith('azure:'))
                RadioListTile<String>(
                  value: current,
                  groupValue: current,
                  onChanged: (_) {},
                  title: Text('微軟 ${_voiceName(current.substring(6), _azureVoices)}'),
                  subtitle: const Text('Azure 線上神經語音'),
                  secondary: IconButton(
                    icon: const Icon(Icons.play_arrow),
                    onPressed: () => _previewAzure(current.substring(6)),
                  ),
                ),
              if (RegExp(r'^(clone|sys|http|openai|mimo):').hasMatch(current))
                RadioListTile<String>(
                  value: current,
                  groupValue: current,
                  onChanged: (_) {},
                  title: Text(voiceDisplayName(current)),
                  subtitle: Text(voiceOriginSubtitle(current)),
                  secondary: IconButton(icon: const Icon(Icons.play_arrow), onPressed: () => previewVoice(context, current)),
                ),
              for (final v in mgr.voices)
                if (v.kind != 'zipvoice') _voiceTile(v, current == v.id || current.startsWith('${v.id}#'), cs),
            ]),
            const SectionTitle('微軟 Edge 語音（免金鑰）'),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
              child: Text(
                '免費、免金鑰，需要網路。',
                style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant, height: 1.5),
              ),
            ),
            GroupCard(children: [
              ListTile(
                leading: const Icon(Icons.record_voice_over_outlined),
                title: const Text('選擇 Edge 聲音'),
                trailing: const Icon(Icons.chevron_right),
                onTap: _pickEdgeVoice,
              ),
            ]),
            const SectionTitle('微軟神經語音（官方 Azure）'),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
              child: Text(
                '需要自己的 Azure 金鑰（免費方案每月 50 萬字）。',
                style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant, height: 1.5),
              ),
            ),
            GroupCard(children: [
              ListTile(
                leading: const Icon(Icons.key_outlined),
                title: Text(AzureTts.configured ? 'Azure 金鑰已設定（${AzureTts.region}）' : '設定 Azure 金鑰'),
                subtitle: AzureTts.configured ? null : const Text('沒有金鑰？點這裡看申請步驟'),
                trailing: const Icon(Icons.chevron_right),
                onTap: _editAzure,
              ),
              if (AzureTts.configured)
                ListTile(
                  leading: const Icon(Icons.record_voice_over_outlined),
                  title: const Text('選擇微軟聲音'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: _pickAzureVoice,
                ),
            ]),
            const SectionTitle('離線神經語音'),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
              child: Text(
                '不用網路。下載推薦模型，或從右上角匯入 Sherpa-ONNX 模型。',
                style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant, height: 1.5),
              ),
            ),
            GroupCard(children: [
              for (final rv in recommendedVoices)
                ListTile(
                  title: Text(rv.name),
                  subtitle: Text('${rv.desc}・約 ${rv.mb} MB'),
                  trailing: installedIds.contains(rv.id)
                      ? Icon(Icons.check_circle, color: cs.primary)
                      : _downloading.containsKey(rv.id)
                          ? SizedBox(
                              width: 44,
                              height: 44,
                              child: Stack(alignment: Alignment.center, children: [
                                CircularProgressIndicator(value: _downloading[rv.id] == 0 ? null : _downloading[rv.id], strokeWidth: 3),
                                Text('${((_downloading[rv.id] ?? 0) * 100).round()}', style: const TextStyle(fontSize: 11)),
                              ]),
                            )
                          : FilledButton.tonal(onPressed: () => _download(rv), child: const Text('下載')),
                ),
            ]),
            const SectionTitle('本機聲音複刻（不連網・不花錢）'),
            GroupCard(children: [
              ListTile(
                leading: CircleAvatar(
                  radius: 18,
                  backgroundColor: cs.primaryContainer,
                  child: Icon(Icons.add, color: cs.onPrimaryContainer),
                ),
                title: Text('複刻一個聲音', style: TextStyle(fontWeight: FontWeight.w700, color: cs.primary)),
                subtitle: const Text('錄 10 秒自己的聲音或匯入錄音，完全離線使用'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () async {
                  final created = await openVoiceClonePage(context);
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
                    ? LinearProgressIndicator(value: clones.downloadProgress)
                    : Text(clones.isEngineReady ? '已就緒（離線可用）' : '一鍵下載・約 ${LocalVoiceCloneManager.modelMb} MB'),
                trailing: clones.isEngineReady
                    ? Icon(Icons.check_circle, color: cs.primary)
                    : (clones.downloadProgress != null
                        ? Text('${(clones.downloadProgress! * 100).round()}%')
                        : FilledButton.tonal(
                            onPressed: () async {
                              try {
                                await clones.downloadEngine();
                                if (context.mounted) toast(context, '離線聲音複刻引擎已下載完成');
                              } catch (e) {
                                if (context.mounted) toast(context, '下載失敗：${friendlyError(e)}');
                              }
                            },
                            child: const Text('下載'),
                          )),
              ),
              for (final c in clones.clones)
                RadioListTile<String>(
                  value: c.voiceId,
                  groupValue: current,
                  onChanged: (_) async {
                    await store.set('ttsVoice', c.voiceId);
                    await ReadAloud.instance.refreshEngine();
                  },
                  title: Text(c.name),
                  subtitle: Text('${(c.durationMs / 1000).toStringAsFixed(1)} 秒樣本 · 僅留在本裝置'),
                  secondary: Row(mainAxisSize: MainAxisSize.min, children: [
                    IconButton(
                      tooltip: '試聽',
                      icon: const Icon(Icons.play_arrow),
                      onPressed: () => previewVoice(context, c.voiceId),
                    ),
                    IconButton(
                      tooltip: '刪除',
                      icon: const Icon(Icons.delete_outline, size: 20),
                      onPressed: () async {
                        await clones.removeClone(c.id);
                        if (current == c.voiceId) await store.set('ttsVoice', '');
                      },
                    ),
                  ]),
                ),
            ]),
            const SectionTitle('朗讀高亮與外觀'),
            GroupCard(children: [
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
              ListTile(
                leading: const Icon(Icons.graphic_eq),
                title: const Text('開啟聲音挑選面板'),
                subtitle: const Text('一次瀏覽離線、複刻與雲端音色'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => showVoicePickerSheet(context),
              ),
            ]),
            const SectionTitle('更多聲音'),
            GroupCard(children: [
              ListTile(
                leading: const Icon(Icons.phone_iphone_outlined),
                title: const Text('這台裝置・系統語音'),
                subtitle: const Text('免下載，直接調用系統離線語音'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SystemVoicesPage())),
              ),
              ListTile(
                leading: const Icon(Icons.settings_voice_outlined),
                title: const Text('朗讀引擎'),
                subtitle: Text('Legado 格式・已匯入 ${HttpTtsStore.instance.sources.length} 個'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const HttpTtsPage())),
              ),
              ListTile(
                leading: const Icon(Icons.cloud_outlined),
                title: const Text('OpenAI 相容／聲音克隆'),
                subtitle: const Text('支援 OpenAI、CosyVoice、GPT-SoVITS、SiliconFlow 等'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push(
                    context, MaterialPageRoute(builder: (_) => const CloudTtsPage(service: CloudTtsService.openai))),
              ),
              ListTile(
                leading: const Icon(Icons.cloud_outlined),
                title: const Text('小米 MiMo 語音'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push(
                    context, MaterialPageRoute(builder: (_) => const CloudTtsPage(service: CloudTtsService.mimo))),
              ),
              ListTile(
                leading: const Icon(Icons.spellcheck),
                title: const Text('讀音替換'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const PronunciationPage())),
              ),
            ]),
            const SectionTitle('說書演繹'),
            GroupCard(children: [
              SwitchListTile(
                secondary: const Icon(Icons.theater_comedy_outlined),
                title: const Text('多角色朗讀'),
                subtitle: const Text('依角色與 AI 導演切換聲音'),
                value: store.getB('ttsRoleMode'),
                onChanged: (v) async {
                  await store.set('ttsRoleMode', v);
                  await ReadAloud.instance.refreshEngine();
                },
              ),
              SwitchListTile(
                secondary: const Icon(Icons.mood_outlined),
                title: const Text('情緒演繹'),
                subtitle: const Text('依台詞語氣調整風格、表演指示與語調'),
                value: store.getB('ttsEmotionMode'),
                onChanged: (v) async {
                  await store.set('ttsEmotionMode', v);
                  await ReadAloud.instance.refreshEngine();
                },
              ),
            ]),
          ]);
        },
      ),
    );
  }

  Widget _voiceTile(OfflineVoice v, bool selected, ColorScheme cs) {
    final sid = (store.get<int?>('ttsSpeaker') ?? 0).clamp(0, v.numSpeakers - 1);
    return Column(children: [
      RadioListTile<String>(
        value: v.id,
        groupValue: selected ? v.id : store.getS('ttsVoice'),
        onChanged: (_) {
          store.set('ttsVoice', v.id);
          if ((store.get<int?>('ttsSpeaker') ?? 0) >= v.numSpeakers) store.set('ttsSpeaker', 0);
        },
        title: Text(v.name),
        subtitle: Text('${v.kindLabel}・${v.numSpeakers} 種聲音${v.sampleRate > 0 ? '・${v.sampleRate ~/ 1000} kHz' : ''}'),
        secondary: PopupMenuButton<String>(
          onSelected: (a) async {
            if (a == 'remove') {
              if (store.getS('ttsVoice') == v.id) await store.set('ttsVoice', '');
              await mgr.remove(v);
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
              if (name != null && name.isNotEmpty) mgr.rename(v, name);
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
              onPressed: _previewing != null ? null : () => _preview(v, sid),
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
