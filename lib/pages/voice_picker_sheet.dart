// 「聲音」選擇面板：本機離線（Kokoro 與其他模型）→ 我的（複刻一個聲音＋已複刻列表）→ 雲端（微軟 Edge）→ 更多聲音來源。

import 'package:flutter/material.dart';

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
import 'tts_sources_page.dart' show CloudTtsPage, HttpTtsPage, SystemVoicesPage, previewVoice;
import 'voice_clone_page.dart';

/// 開啟聲音選擇底部面板；切換聲音後自動套用並重新整理朗讀引擎
Future<String?> showVoicePickerSheet(BuildContext context) => showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const _VoicePickerSheet(),
    );

class _VoicePickerSheet extends StatefulWidget {
  const _VoicePickerSheet();

  @override
  State<_VoicePickerSheet> createState() => _VoicePickerSheetState();
}

class _VoicePickerSheetState extends State<_VoicePickerSheet> {
  final _store = AppStore.instance;
  final _offline = OfflineVoiceManager.instance;
  final _clones = LocalVoiceCloneManager.instance;
  double? _kokoroProgress;

  @override
  void initState() {
    super.initState();
    _offline.load();
    _clones.load();
  }

  Future<void> _selectVoice(String id, {int? speaker}) async {
    await _store.set('ttsVoice', id);
    if (speaker != null) await _store.set('ttsSpeaker', speaker);
    await ReadAloud.instance.refreshEngine();
    if (mounted) Navigator.pop(context, id);
  }

  Future<void> _downloadKokoro() async {
    final rv = recommendedVoices.firstWhere((r) => r.id.startsWith('kokoro'));
    setState(() => _kokoroProgress = 0.01);
    try {
      await _offline.download(rv, progress: (p) {
        if (mounted) setState(() => _kokoroProgress = p);
      });
      if (mounted) {
        setState(() => _kokoroProgress = null);
        toast(context, '已下載 Kokoro 離線自然語音');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _kokoroProgress = null);
        toast(context, '下載失敗：${friendlyError(e)}');
      }
    }
  }

  Future<void> _openClone() async {
    final created = await openVoiceClonePage(context);
    if (created == null || !mounted) return;
    await _selectVoice(created.voiceId);
  }

  Widget _avatar(String text, ColorScheme cs, {bool selected = false}) => CircleAvatar(
        radius: 19,
        backgroundColor: selected ? cs.primaryContainer : cs.surfaceContainerHighest,
        child: Text(
          text.isEmpty ? '聲' : text.characters.first,
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            color: selected ? cs.onPrimaryContainer : cs.onSurfaceVariant,
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      height: MediaQuery.of(context).size.height * 0.86,
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: Column(children: [
        const SizedBox(height: 10),
        Container(
          width: 36,
          height: 4,
          decoration: BoxDecoration(color: cs.outlineVariant, borderRadius: BorderRadius.circular(2)),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 16, 6),
          child: Row(children: [
            const Text('聲音', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
            const Spacer(),
            Material(
              color: cs.surfaceContainerHigh,
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: () => Navigator.pop(context),
                child: Padding(
                  padding: const EdgeInsets.all(7),
                  child: Icon(Icons.close, size: 18, color: cs.onSurfaceVariant),
                ),
              ),
            ),
          ]),
        ),
        Expanded(
          child: ListenableBuilder(
            listenable: Listenable.merge([_store, _offline, _clones]),
            builder: (_, __) {
              final cur = _store.getS('ttsVoice');
              final kokoro = _clones.kokoroVoice;
              final clones = _clones.clones;
              final extraOffline = _offline.voices
                  .where((v) => v.kind != 'zipvoice' && (kokoro == null || v.id != kokoro.id))
                  .toList();

              return ListView(padding: const EdgeInsets.fromLTRB(0, 0, 0, 32), children: [
                // ── 本機離線（Kokoro ＋ 其他已安裝模型） ──
                const SectionTitle('本機離線'),
                GroupCard(children: [
                  if (kokoro == null)
                    ListTile(
                      leading: const Icon(Icons.graphic_eq),
                      title: const Text('離線自然語音（Kokoro）'),
                      subtitle: _kokoroProgress != null
                          ? Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: LinearProgressIndicator(value: _kokoroProgress),
                            )
                          : const Text('一鍵下載（140 MB）・斷網暢聽'),
                      trailing: _kokoroProgress != null
                          ? Text('${(_kokoroProgress! * 100).round()}%')
                          : FilledButton.tonal(
                              style: FilledButton.styleFrom(visualDensity: VisualDensity.compact),
                              onPressed: _downloadKokoro,
                              child: const Text('下載'),
                            ),
                    )
                  else
                    for (final preset in kokoroFeaturedVoices)
                      if (preset.sid < kokoro.numSpeakers)
                        ListTile(
                          leading: _avatar(preset.name, cs, selected: cur == '${kokoro.id}#${preset.sid}'),
                          title: Text(preset.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                          subtitle: Text(preset.subtitle, style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                            IconButton(
                              tooltip: '試聽',
                              icon: Icon(Icons.play_arrow_rounded, size: 20, color: cs.onSurfaceVariant),
                              onPressed: () => previewVoice(context, '${kokoro.id}#${preset.sid}'),
                            ),
                            if (cur == '${kokoro.id}#${preset.sid}') Icon(Icons.check, color: cs.primary),
                          ]),
                          onTap: () => _selectVoice('${kokoro.id}#${preset.sid}', speaker: preset.sid),
                        ),
                  for (final v in extraOffline)
                    ListTile(
                      leading: _avatar(v.name, cs, selected: cur == v.id),
                      title: Text(v.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text('${v.kindLabel}・${v.numSpeakers} 種聲音', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                      trailing: cur == v.id ? Icon(Icons.check, color: cs.primary) : null,
                      onTap: () => _selectVoice(v.id),
                    ),
                ]),

                // ── 我的（本機離線聲音複刻） ──
                const SectionTitle('我的'),
                GroupCard(children: [
                  ListTile(
                    leading: CircleAvatar(
                      radius: 19,
                      backgroundColor: cs.primaryContainer.withValues(alpha: 0.7),
                      child: Icon(Icons.add, color: cs.onPrimaryContainer),
                    ),
                    title: Text('複刻一個聲音', style: TextStyle(fontWeight: FontWeight.w700, color: cs.primary)),
                    subtitle: Text(
                      '錄 10 秒自己的聲音・不連網、不花錢',
                      style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
                    ),
                    onTap: _openClone,
                  ),
                  for (final c in clones)
                    ListTile(
                      leading: _avatar(c.name, cs, selected: cur == c.voiceId),
                      title: Row(children: [
                        Expanded(
                          child: Text(c.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                        ),
                        const Tag('本機複刻'),
                      ]),
                      subtitle: Text(
                        _clones.isEngineReady
                            ? '${(c.durationMs / 1000).toStringAsFixed(1)} 秒樣本 · 不連網'
                            : '需先下載離線複刻引擎（155 MB）',
                        style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                      ),
                      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                        IconButton(
                          tooltip: '試聽',
                          icon: Icon(Icons.play_arrow_rounded, size: 20, color: cs.onSurfaceVariant),
                          onPressed: () => previewVoice(context, c.voiceId),
                        ),
                        if (cur == c.voiceId) Icon(Icons.check, color: cs.primary),
                      ]),
                      onTap: () => _selectVoice(c.voiceId),
                      onLongPress: () async {
                        final ok = await showDialog<bool>(
                          context: context,
                          builder: (d) => AlertDialog(
                            title: Text('刪除複刻聲音「${c.name}」？'),
                            actions: [
                              TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('取消')),
                              FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('刪除')),
                            ],
                          ),
                        );
                        if (ok == true) {
                          await _clones.removeClone(c.id);
                          if (cur == c.voiceId) await _store.set('ttsVoice', '');
                        }
                      },
                    ),
                ]),

                // ── 雲端（微軟 Edge 免金鑰） ──
                const SectionTitle('雲端'),
                GroupCard(children: [
                  for (final v in EdgeTts.builtinVoices)
                    ListTile(
                      leading: _avatar(v.localName, cs, selected: cur == 'edge:${v.shortName}'),
                      title: Row(children: [
                        Expanded(
                          child: Text(
                            edgeVoiceStyleLabels[v.shortName] ?? '${v.localName}・${v.localeLabel}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14.5),
                          ),
                        ),
                        const SizedBox(width: 6),
                        const Tag('微軟 Edge'),
                      ]),
                      subtitle: Text('雲端 · 免金鑰', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                        IconButton(
                          tooltip: '試聽',
                          icon: Icon(Icons.play_arrow_rounded, size: 20, color: cs.onSurfaceVariant),
                          onPressed: () => previewVoice(context, 'edge:${v.shortName}'),
                        ),
                        if (cur == 'edge:${v.shortName}') Icon(Icons.check, color: cs.primary),
                      ]),
                      onTap: () => _selectVoice('edge:${v.shortName}'),
                    ),
                ]),

                if (AzureTts.configured) ...[
                  const SectionTitle('微軟 Azure'),
                  GroupCard(children: [
                    for (final v in (AzureTts.cachedVoices.isNotEmpty ? AzureTts.cachedVoices : builtinAzureVoices).take(6))
                      ListTile(
                        leading: _avatar(v.localName, cs, selected: cur == 'azure:${v.shortName}'),
                        title: Text('${v.localName}（${v.localeLabel}）', style: const TextStyle(fontWeight: FontWeight.w600)),
                        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                          IconButton(
                            tooltip: '試聽',
                            icon: Icon(Icons.play_arrow_rounded, size: 20, color: cs.onSurfaceVariant),
                            onPressed: () => previewVoice(context, 'azure:${v.shortName}'),
                          ),
                          if (cur == 'azure:${v.shortName}') Icon(Icons.check, color: cs.primary),
                        ]),
                        onTap: () => _selectVoice('azure:${v.shortName}'),
                      ),
                  ]),
                ],

                // ── 更多聲音來源（精簡導覽列） ──
                const SectionTitle('更多聲音來源'),
                GroupCard(children: [
                  ListTile(
                    leading: const Icon(Icons.phone_iphone_outlined),
                    title: const Text('這台裝置・系統語音'),
                    subtitle: Text(cur.isEmpty || cur.startsWith('sys:') ? voiceDisplayName(cur) : '免下載，直接調用系統語音'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () async {
                      await Navigator.push(context, MaterialPageRoute(builder: (_) => const SystemVoicesPage()));
                      if (mounted) setState(() {});
                    },
                  ),
                  ListTile(
                    leading: const Icon(Icons.cloud_outlined),
                    title: const Text('OpenAI 相容／雲端克隆'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.push(
                        context, MaterialPageRoute(builder: (_) => const CloudTtsPage(service: CloudTtsService.openai))),
                  ),
                  ListTile(
                    leading: const Icon(Icons.auto_awesome_outlined),
                    title: const Text('小米 MiMo 語音'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.push(
                        context, MaterialPageRoute(builder: (_) => const CloudTtsPage(service: CloudTtsService.mimo))),
                  ),
                  ListTile(
                    leading: const Icon(Icons.settings_voice_outlined),
                    title: const Text('Legado 朗讀引擎（httpTTS）'),
                    subtitle: Text('已匯入 ${HttpTtsStore.instance.sources.length} 個'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const HttpTtsPage())),
                  ),
                ]),
              ]);
            },
          ),
        ),
      ]),
    );
  }
}
