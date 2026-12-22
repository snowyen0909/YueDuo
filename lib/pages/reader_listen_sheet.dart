// 閱讀頁內「聽書」底部面板與「朗讀高亮」設定（對齊語閱截圖設計）：
// 頂部聲音卡（試聽／換聲音）、速度 0.8~3.0x（不變調＋本章約剩分鐘）、音量＋跟隨系統、
// 朗讀高亮（文字變色／底色塊＋自訂顏色）、2×2 功能格（人物聲音／逐句模式／只聽或看原文／背景混音）。

import 'package:flutter/material.dart';

import '../store.dart';
import '../tts/read_aloud.dart';
import '../tts/role_voices.dart';
import '../tts/voice_labels.dart';
import '../ui/widgets.dart';
import 'listen_page.dart';
import 'role_cast_page.dart';
import 'tts_sources_page.dart' show previewVoice;
import 'voice_picker_sheet.dart';

/// 朗讀高亮顏色預設
const ttsHighlightColorPresets = <(int value, String label, Color preview)>[
  (0, '跟隨紙色', Color(0xFF2563EB)),
  (0xFF2563EB, '靛藍', Color(0xFF2563EB)),
  (0xFFB45309, '琥珀', Color(0xFFB45309)),
  (0xFF0F766E, '松綠', Color(0xFF0F766E)),
  (0xFFBE123C, '胭脂', Color(0xFFBE123C)),
  (0xFF7C3AED, '紫藤', Color(0xFF7C3AED)),
];

String ttsHighlightSummary() {
  final s = AppStore.instance;
  final style = s.getS('ttsHighlightStyle');
  if (style == 'off') return '關閉';
  final modeText = style == 'box' ? '底色塊' : '文字變色';
  final c = (s.get<int?>('ttsHighlightColor') ?? 0);
  final colorText = ttsHighlightColorPresets.where((e) => e.$1 == c).firstOrNull?.$2 ?? '自訂';
  return '$modeText · $colorText';
}

Color ttsHighlightDotColor(ColorScheme cs) {
  final c = AppStore.instance.get<int?>('ttsHighlightColor') ?? 0;
  return c == 0 ? cs.primary : Color(c);
}

/// 朗讀高亮設定彈窗（閱讀頁聽書面板與「我的 → 朗讀」設定共用）
Future<void> showTtsHighlightSheet(BuildContext context) => showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (c) => ListenableBuilder(
        listenable: AppStore.instance,
        builder: (c, _) {
          final s = AppStore.instance;
          final cs = Theme.of(c).colorScheme;
          final style = s.getS('ttsHighlightStyle');
          final curColor = s.get<int?>('ttsHighlightColor') ?? 0;
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('朗讀高亮', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<String>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: 'text', label: Text('文字變色')),
                      ButtonSegment(value: 'box', label: Text('底色塊')),
                      ButtonSegment(value: 'off', label: Text('關閉')),
                    ],
                    selected: {style.isEmpty ? 'text' : style},
                    onSelectionChanged: (v) => s.set('ttsHighlightStyle', v.first),
                  ),
                ),
                if (style != 'off') ...[
                  const SizedBox(height: 16),
                  Text('高亮顏色', style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
                  const SizedBox(height: 10),
                  Wrap(spacing: 10, runSpacing: 10, children: [
                    for (final (val, label, preview) in ttsHighlightColorPresets)
                      ChoiceChip(
                        avatar: CircleAvatar(
                          radius: 8,
                          backgroundColor: val == 0 ? cs.primary : preview,
                        ),
                        label: Text(label),
                        selected: curColor == val,
                        onSelected: (_) => s.set('ttsHighlightColor', val),
                      ),
                  ]),
                ],
              ]),
            ),
          );
        },
      ),
    );

/// 閱讀頁與全螢幕聽書頁共用的「聽書」底部面板
Future<void> showReaderListenSheet(
  BuildContext context, {
  bool inListenPage = false,
  VoidCallback? onOpenText,
}) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _ReaderListenSheet(inListenPage: inListenPage, onOpenText: onOpenText),
    );

class _ReaderListenSheet extends StatelessWidget {
  final bool inListenPage;
  final VoidCallback? onOpenText;
  const _ReaderListenSheet({this.inListenPage = false, this.onOpenText});

  Future<void> _sleepSheet(BuildContext context) async {
    final aloud = ReadAloud.instance;
    final options = <(String, Duration?, bool)>[
      ('不開啟', null, false),
      ('15 分鐘', const Duration(minutes: 15), false),
      ('30 分鐘', const Duration(minutes: 30), false),
      ('45 分鐘', const Duration(minutes: 45), false),
      ('60 分鐘', const Duration(minutes: 60), false),
      ('唸完這一章', null, true),
    ];
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Text('定時關閉', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
          ),
          for (final (label, d, chapterEnd) in options)
            ListTile(
              title: Text(label),
              trailing: (chapterEnd && aloud.sleepAtChapterEnd) ||
                      (!chapterEnd && d == null && aloud.sleepAt == null && !aloud.sleepAtChapterEnd)
                  ? const Icon(Icons.check)
                  : null,
              onTap: () {
                if (d == null && !chapterEnd) {
                  aloud.cancelSleep();
                } else {
                  aloud.setSleep(d, chapterEnd: chapterEnd);
                }
                Navigator.pop(c);
              },
            ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final store = AppStore.instance;
    final aloud = ReadAloud.instance;
    final cs = Theme.of(context).colorScheme;
    final tileBg = cs.surfaceContainerLow;
    final maxH = MediaQuery.of(context).size.height * 0.86;

    return ListenableBuilder(
      listenable: Listenable.merge([store, aloud]),
      builder: (context, _) {
        final voiceId = store.getS('ttsVoice');
        final speedMult = (store.getD('ttsRate') / 0.5).clamp(0.8, 3.0);
        final followSysVol = store.getB('ttsVolumeFollowSystem');
        final vol = store.getD('ttsVolume');
        final roleOn = store.getB('ttsRoleMode');
        final bookUrl = aloud.book?.bookUrl ?? '';
        final roleCount = bookUrl.isEmpty ? 0 : RoleCast.load(bookUrl).length;
        final sentenceMode = store.getB('ttsSentenceMode');
        final mix = store.getB('ttsMixWithOthers');
        final remain = aloud.remainingMinutes;
        final sleepOn = aloud.sleepAt != null || aloud.sleepAtChapterEnd;

        Widget gridCard({
          required IconData icon,
          required String title,
          required String subtitle,
          bool active = false,
          required VoidCallback onTap,
        }) =>
            Expanded(
              child: Material(
                color: active ? cs.primary.withValues(alpha: 0.13) : tileBg,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: active ? BorderSide(color: cs.primary.withValues(alpha: 0.32)) : BorderSide.none,
                ),
                child: InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: onTap,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
                    child: Row(children: [
                      Icon(icon, size: 21, color: active ? cs.primary : cs.onSurface),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: active ? cs.primary : cs.onSurface,
                              )),
                          const SizedBox(height: 1),
                          Text(subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                        ]),
                      ),
                    ]),
                  ),
                ),
              ),
            );

        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxH),
          child: Container(
            decoration: BoxDecoration(
              color: cs.surface,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            ),
            child: SafeArea(
              top: false,
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 10, 20, 18),
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 10),
                      decoration: BoxDecoration(
                        color: cs.outlineVariant,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  // 頂部標題「聽書」＋精簡控制鈕＋定時圓鈕
                  Row(children: [
                    const Text('聽書', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
                    const Spacer(),
                    if (aloud.active && !inListenPage) ...[
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: aloud.paused ? '繼續' : '暫停',
                        icon: Icon(aloud.paused ? Icons.play_arrow_rounded : Icons.pause_rounded),
                        onPressed: aloud.toggle,
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: '停止朗讀',
                        icon: const Icon(Icons.stop_circle_outlined),
                        onPressed: () async {
                          await aloud.stop();
                          if (context.mounted) Navigator.pop(context);
                        },
                      ),
                      const SizedBox(width: 4),
                    ],
                    Material(
                      color: sleepOn ? cs.primaryContainer : tileBg,
                      shape: const CircleBorder(),
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: () => _sleepSheet(context),
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: Icon(
                            Icons.timer_outlined,
                            size: 20,
                            color: sleepOn ? cs.primary : cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  ]),
                  const SizedBox(height: 12),
                  // 聲音卡（整張可點換聲音，右側精巧試聽膠囊不壓縮聲名）
                  Material(
                    color: tileBg,
                    borderRadius: BorderRadius.circular(16),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(16),
                      onTap: () => showVoicePickerSheet(context),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                        child: Row(children: [
                          Container(
                            width: 38,
                            height: 38,
                            decoration: BoxDecoration(
                              color: cs.surface,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Icon(Icons.graphic_eq, size: 20, color: cs.primary),
                          ),
                          const SizedBox(width: 11),
                          Expanded(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text(voiceDisplayName(voiceId),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                              const SizedBox(height: 2),
                              Text(voiceOriginSubtitle(voiceId),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                            ]),
                          ),
                          const SizedBox(width: 8),
                          Material(
                            color: cs.surface,
                            borderRadius: BorderRadius.circular(16),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(16),
                              onTap: () => previewVoice(context, voiceId),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                child: Row(mainAxisSize: MainAxisSize.min, children: [
                                  Icon(Icons.play_arrow_rounded, size: 16, color: cs.onSurface),
                                  const SizedBox(width: 2),
                                  const Text('試聽', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                                ]),
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text('換聲音', style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
                          Icon(Icons.chevron_right, size: 17, color: cs.onSurfaceVariant),
                        ]),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  // 速度 0.8x ~ 3.0x ＋ 不變調 ＋ 本章約剩 X 分鐘
                  Row(children: [
                    const Text('速度', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                    const SizedBox(width: 8),
                    Text('${speedMult.toStringAsFixed(1)}×',
                        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                    const SizedBox(width: 8),
                    const Tag('不變調'),
                    const Spacer(),
                    if (remain > 0)
                      Text('本章約剩 $remain 分鐘', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                  ]),
                  SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 4,
                      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 9),
                      overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
                    ),
                    child: Slider(
                      value: speedMult,
                      min: 0.8,
                      max: 3.0,
                      divisions: 22,
                      onChanged: (v) => store.set('ttsRate', (v * 0.5).clamp(0.2, 1.5)),
                      onChangeEnd: (_) => aloud.applyRate(),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        for (final x in [0.8, 1.0, 1.5, 2.0, 2.5, 3.0])
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () async {
                              await store.set('ttsRate', (x * 0.5).clamp(0.2, 1.5));
                              await aloud.applyRate();
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                              child: Text(
                                '$x',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: (speedMult - x).abs() < 0.06 ? FontWeight.w700 : FontWeight.w400,
                                  color: (speedMult - x).abs() < 0.06 ? cs.onSurface : cs.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  // 音量＋跟隨系統（精巧膠囊條）
                  Row(children: [
                    const Text('音量', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                    const Spacer(),
                    Text('跟隨系統', style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
                    const SizedBox(width: 6),
                    Transform.scale(
                      scale: 0.86,
                      alignment: Alignment.centerRight,
                      child: Switch.adaptive(
                        value: followSysVol,
                        onChanged: (v) async {
                          await store.set('ttsVolumeFollowSystem', v);
                          if (v) {
                            await store.set('ttsVolume', 1.0);
                            await aloud.applyRate();
                          }
                        },
                      ),
                    ),
                  ]),
                  const SizedBox(height: 4),
                  Container(
                    height: 42,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    decoration: BoxDecoration(color: tileBg, borderRadius: BorderRadius.circular(21)),
                    child: Row(children: [
                      Icon(
                        followSysVol
                            ? Icons.volume_mute_outlined
                            : (vol <= 0.01 ? Icons.volume_off_outlined : Icons.volume_up_outlined),
                        size: 19,
                        color: cs.onSurfaceVariant,
                      ),
                      Expanded(
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: 4,
                            thumbShape: RoundSliderThumbShape(enabledThumbRadius: followSysVol ? 0 : 8),
                            overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
                          ),
                          child: Slider(
                            value: followSysVol ? 1.0 : vol.clamp(0.0, 1.0),
                            min: 0,
                            max: 1,
                            onChanged: followSysVol ? null : (v) => store.set('ttsVolume', v),
                            onChangeEnd: followSysVol ? null : (_) => aloud.applyRate(),
                          ),
                        ),
                      ),
                    ]),
                  ),
                  const SizedBox(height: 10),
                  // 朗讀高亮列（精簡單行）
                  InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => showTtsHighlightSheet(context),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
                      child: Row(children: [
                        Icon(Icons.edit_outlined, size: 19, color: cs.onSurface),
                        const SizedBox(width: 10),
                        const Text('朗讀高亮', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600)),
                        const Spacer(),
                        CircleAvatar(radius: 5, backgroundColor: ttsHighlightDotColor(cs)),
                        const SizedBox(width: 6),
                        Text(ttsHighlightSummary(), style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
                        const SizedBox(width: 2),
                        Icon(Icons.chevron_right, size: 18, color: cs.onSurfaceVariant),
                      ]),
                    ),
                  ),
                  const SizedBox(height: 8),
                  // 2×2 兩欄功能格
                  Row(children: [
                    gridCard(
                      icon: Icons.people_outline,
                      title: '人物聲音',
                      subtitle: !roleOn ? '全部跟隨旁白' : (roleCount > 0 ? '已配 $roleCount 位角色' : '已開啟多角色'),
                      active: roleOn,
                      onTap: () async {
                        if (!roleOn) {
                          await store.set('ttsRoleMode', true);
                          await aloud.refreshEngine();
                        }
                        if (context.mounted) {
                          Navigator.push(context, MaterialPageRoute(builder: (_) => const RoleCastPage()));
                        }
                      },
                    ),
                    const SizedBox(width: 10),
                    gridCard(
                      icon: Icons.arrow_downward_rounded,
                      title: '逐句模式',
                      subtitle: sentenceMode ? '每句唸完暫停' : '關',
                      active: sentenceMode,
                      onTap: () => store.set('ttsSentenceMode', !sentenceMode),
                    ),
                  ]),
                  const SizedBox(height: 10),
                  Row(children: [
                    if (inListenPage)
                      gridCard(
                        icon: Icons.article_outlined,
                        title: '看原文',
                        subtitle: '返回閱讀頁',
                        onTap: () {
                          Navigator.pop(context);
                          onOpenText?.call();
                        },
                      )
                    else
                      gridCard(
                        icon: Icons.visibility_off_outlined,
                        title: '只聽',
                        subtitle: '隱藏原文',
                        onTap: () {
                          Navigator.pop(context);
                          openListenPage(context, fromReader: true);
                        },
                      ),
                    const SizedBox(width: 10),
                    gridCard(
                      icon: mix ? Icons.music_note : Icons.music_off_outlined,
                      title: '背景混音',
                      subtitle: mix ? '與音樂同播中' : '關',
                      active: mix,
                      onTap: () async {
                        await store.set('ttsMixWithOthers', !mix);
                        await aloud.applyAudioMix();
                      },
                    ),
                  ]),
                ]),
              ),
            ),
          ),
        );
      },
    );
  }
}
