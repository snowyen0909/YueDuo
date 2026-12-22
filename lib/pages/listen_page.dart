// 朗讀頁（聽書介面）與迷你播放器。

import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';

import '../models/book.dart';
import '../store.dart';
import '../tts/read_aloud.dart';
import '../tts/tts_delivery.dart';
import '../tts/voice_labels.dart';
import '../ui/widgets.dart';
import 'reader_launcher.dart';
import 'reader_listen_sheet.dart';
import 'role_cast_page.dart';
import 'voice_picker_sheet.dart';

/// 目前朗讀聲音的名稱
String voiceLabel() => voiceDisplayName(AppStore.instance.getS('ttsVoice'));

void openListenPage(BuildContext context, {bool fromReader = false}) {
  Navigator.push(
    context,
    PageRouteBuilder(
      opaque: true,
      transitionDuration: const Duration(milliseconds: 320),
      reverseTransitionDuration: const Duration(milliseconds: 260),
      pageBuilder: (_, __, ___) => ListenPage(fromReader: fromReader),
      transitionsBuilder: (_, a, __, child) => SlideTransition(
        position: Tween(begin: const Offset(0, 1), end: Offset.zero).animate(CurvedAnimation(parent: a, curve: Curves.easeOutCubic)),
        child: child,
      ),
    ),
  );
}

class ListenPage extends StatefulWidget {
  /// 從閱讀頁進來：按「原文」直接返回
  final bool fromReader;
  const ListenPage({super.key, this.fromReader = false});

  @override
  State<ListenPage> createState() => _ListenPageState();
}

class _ListenPageState extends State<ListenPage> {
  final aloud = ReadAloud.instance;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    aloud.addListener(_changed);
    // 定時剩餘時間每秒更新
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (aloud.sleepAt != null && mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    aloud.removeListener(_changed);
    _tick?.cancel();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    if (!aloud.active) {
      Navigator.maybePop(context);
      return;
    }
    setState(() {});
  }

  String get _sleepLabel {
    if (aloud.sleepAtChapterEnd) return '本章結束';
    final at = aloud.sleepAt;
    if (at == null) return '定時';
    final left = at.difference(DateTime.now());
    if (left.isNegative) return '定時';
    final m = left.inMinutes, s = left.inSeconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  Future<void> _sleepSheet() async {
    final options = <(String, Duration?, bool)>[
      ('不開啟', null, false),
      ('15 分鐘', const Duration(minutes: 15), false),
      ('30 分鐘', const Duration(minutes: 30), false),
      ('45 分鐘', const Duration(minutes: 45), false),
      ('60 分鐘', const Duration(minutes: 60), false),
      ('90 分鐘', const Duration(minutes: 90), false),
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

  Future<void> _speedSheet() async {
    final store = AppStore.instance;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (c) => ListenableBuilder(
        listenable: store,
        builder: (c, _) {
          Widget row(String label, IconData icon, double value, double min, double max, String text, ValueChanged<double> onChanged) {
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(children: [
                Icon(icon, size: 20),
                const SizedBox(width: 8),
                SizedBox(width: 36, child: Text(label)),
                Expanded(
                  child: Slider(value: value.clamp(min, max), min: min, max: max, onChanged: onChanged, onChangeEnd: (_) => aloud.applyRate()),
                ),
                SizedBox(width: 44, child: Text(text, textAlign: TextAlign.right)),
              ]),
            );
          }

          final rate = store.getD('ttsRate');
          return SafeArea(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Text('語速與聲音', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              row('語速', Icons.speed, rate, 0.2, 1.0, '${(rate / 0.5).toStringAsFixed(1)}x', (v) => store.set('ttsRate', v)),
              row('音量', Icons.volume_up_outlined, store.getD('ttsVolume'), 0, 1, '${(store.getD('ttsVolume') * 100).round()}',
                  (v) => store.set('ttsVolume', v)),
              row('音調', Icons.music_note_outlined, store.getD('ttsPitch'), 0.5, 2.0, store.getD('ttsPitch').toStringAsFixed(2),
                  (v) => store.set('ttsPitch', v)),
              Wrap(spacing: 8, children: [
                for (final x in [0.75, 1.0, 1.25, 1.5, 2.0])
                  ChoiceChip(
                    label: Text('${x}x'),
                    selected: (rate / 0.5 - x).abs() < 0.01,
                    onSelected: (_) async {
                      await store.set('ttsRate', (x * 0.5).clamp(0.2, 1.0));
                      aloud.applyRate();
                    },
                  ),
              ]),
              SwitchListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                secondary: const Icon(Icons.music_note_outlined),
                title: const Text('與背景音樂同時播放'),
                subtitle: const Text('可邊放音樂邊聽書'),
                value: store.getB('ttsMixWithOthers'),
                onChanged: (v) async {
                  await store.set('ttsMixWithOthers', v);
                  await aloud.applyAudioMix();
                },
              ),
              SwitchListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                secondary: const Icon(Icons.theater_comedy_outlined),
                title: const Text('多角色朗讀'),
                subtitle: const Text('對話依角色換聲音'),
                value: store.getB('ttsRoleMode'),
                onChanged: (v) async {
                  await store.set('ttsRoleMode', v);
                  await aloud.refreshEngine();
                },
              ),
              if (store.getB('ttsRoleMode')) ...[
                SwitchListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                  secondary: const Icon(Icons.mood_outlined),
                  title: const Text('情緒演繹'),
                  value: store.getB('ttsEmotionMode'),
                  onChanged: (v) async {
                    await store.set('ttsEmotionMode', v);
                    await aloud.refreshEngine();
                  },
                ),
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                  leading: const Icon(Icons.people_alt_outlined),
                  title: const Text('角色配音與 AI 導演'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.push(c, MaterialPageRoute(builder: (_) => const RoleCastPage())),
                ),
              ],
              TextButton(
                onPressed: () async {
                  await store.set('ttsRate', 0.5);
                  await store.set('ttsVolume', 1.0);
                  await store.set('ttsPitch', 1.0);
                  aloud.applyRate();
                },
                child: const Text('恢復預設'),
              ),
            ]),
          );
        },
      ),
    );
  }

  Future<void> _chapterSheet() async {
    final chapters = aloud.chapters;
    final ctl = ScrollController(initialScrollOffset: (aloud.ci * 48.0 - 200).clamp(0, double.infinity));
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => SizedBox(
        height: MediaQuery.of(c).size.height * 0.7,
        child: ListView.builder(
          controller: ctl,
          itemExtent: 48,
          itemCount: chapters.length,
          itemBuilder: (_, i) {
            final cur = i == aloud.ci;
            return ListTile(
              dense: true,
              title: Text(chapters[i].title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontWeight: cur ? FontWeight.w700 : null, color: cur ? Theme.of(c).colorScheme.primary : null)),
              trailing: cur ? const Icon(Icons.graphic_eq, size: 18) : null,
              onTap: () {
                Navigator.pop(c);
                aloud.jumpChapter(i);
              },
            );
          },
        ),
      ),
    );
  }

  void _openText() {
    if (widget.fromReader) {
      Navigator.pop(context);
      return;
    }
    final b = aloud.book;
    if (b == null) return;
    Navigator.pop(context);
    openReader(context, b, aloud.chapters, aloud.ci);
  }

  Future<void> _pickVoice() async {
    await showVoicePickerSheet(context);
    await aloud.refreshEngine();
  }

  @override
  Widget build(BuildContext context) {
    final b = aloud.book;
    if (b == null) return const Scaffold(backgroundColor: Colors.black);
    final media = MediaQuery.of(context);
    final wide = media.size.width > 700;
    final coverW = (wide ? 240.0 : media.size.width * 0.52).clamp(140.0, 260.0);
    const fg = Colors.white;
    final dim = Colors.white.withValues(alpha: 0.62);
    final progress = aloud.paras.isEmpty ? 0.0 : (aloud.index / aloud.paras.length).clamp(0.0, 1.0);

    Widget action(IconData icon, String label, VoidCallback onTap) => InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon, color: fg.withValues(alpha: 0.85), size: 26),
              const SizedBox(height: 6),
              Text(label, style: TextStyle(color: dim, fontSize: 12)),
            ]),
          ),
        );

    return Scaffold(
      backgroundColor: const Color(0xFF2B3544),
      body: Stack(children: [
        // 模糊的封面當背景
        Positioned.fill(
          child: ImageFiltered(
            imageFilter: ImageFilter.blur(sigmaX: 40, sigmaY: 40, tileMode: TileMode.decal),
            child: FittedBox(fit: BoxFit.cover, child: BookCover(book: b, width: 300)),
          ),
        ),
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.black.withValues(alpha: 0.45), const Color(0xFF2B3544).withValues(alpha: 0.82), const Color(0xFF1C232E)],
              ),
            ),
          ),
        ),
        SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Column(children: [
                Row(children: [
                  IconButton(
                    tooltip: '收起',
                    icon: const Icon(Icons.keyboard_arrow_down, color: fg, size: 30),
                    onPressed: () => Navigator.pop(context),
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: '聽書設定',
                    icon: const Icon(Icons.tune, color: fg),
                    onPressed: () => showReaderListenSheet(context),
                  ),
                ]),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Text(aloud.chapterTitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: fg, fontSize: 21, fontWeight: FontWeight.w700, height: 1.3)),
                    const SizedBox(height: 4),
                    Text(b.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: dim, fontSize: 14)),
                  ]),
                ),
                const Spacer(flex: 2),
                ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: DecoratedBox(
                    decoration: const BoxDecoration(boxShadow: [BoxShadow(color: Colors.black38, blurRadius: 30, offset: Offset(0, 12))]),
                    child: BookCover(book: b, width: coverW),
                  ),
                ),
                const SizedBox(height: 16),
                if (AppStore.instance.getB('ttsRoleMode') &&
                    (aloud.currentSpeaker != null ||
                        (aloud.currentDelivery != null && aloud.currentDelivery!.emotion != TtsEmotion.neutral)))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(20),
                      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const RoleCastPage())),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          [
                            if (aloud.currentSpeaker != null) aloud.currentSpeaker!,
                            if (aloud.currentDelivery != null && aloud.currentDelivery!.emotion != TtsEmotion.neutral)
                              aloud.currentDelivery!.emotion.label,
                          ].join(' · '),
                          style: const TextStyle(color: fg, fontSize: 12, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                  ),
                // 正在唸的句子
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 32),
                  child: SizedBox(
                    height: 66,
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 250),
                      child: Text(
                        aloud.loading ? '載入下一章…' : aloud.sentence.trim(),
                        key: ValueKey('${aloud.ci}-${aloud.index}-${aloud.loading}'),
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: TextStyle(color: fg.withValues(alpha: 0.85), fontSize: 15, height: 1.45),
                      ),
                    ),
                  ),
                ),
                const Spacer(flex: 3),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 28),
                  child: Row(children: [
                    Expanded(child: ClipRRect(
                      borderRadius: BorderRadius.circular(2),
                      child: LinearProgressIndicator(value: progress, minHeight: 3, color: fg, backgroundColor: fg.withValues(alpha: 0.18)),
                    )),
                    const SizedBox(width: 10),
                    Text('${aloud.ci + 1}/${aloud.chapters.length} 章', style: TextStyle(color: dim, fontSize: 12)),
                  ]),
                ),
                const SizedBox(height: 18),
                Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                  action(Icons.timer_outlined, _sleepLabel, _sleepSheet),
                  action(Icons.speed, '${(AppStore.instance.getD('ttsRate') / 0.5).toStringAsFixed(1)}x', _speedSheet),
                  ListenableBuilder(
                    listenable: AppStore.instance,
                    builder: (_, __) {
                      final mix = AppStore.instance.getB('ttsMixWithOthers');
                      return InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () async {
                          final next = !mix;
                          await AppStore.instance.set('ttsMixWithOthers', next);
                          await aloud.applyAudioMix();
                          if (mounted) toast(context, next ? '已開啟：可與背景音樂同時播放' : '已關閉與背景音樂混音');
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          child: Column(mainAxisSize: MainAxisSize.min, children: [
                            Icon(mix ? Icons.music_note : Icons.music_off_outlined,
                                color: mix ? const Color(0xFF7CB8FF) : fg.withValues(alpha: 0.85), size: 26),
                            const SizedBox(height: 6),
                            Text('背景混音', style: TextStyle(color: mix ? const Color(0xFF7CB8FF) : dim, fontSize: 12)),
                          ]),
                        ),
                      );
                    },
                  ),
                  action(Icons.format_list_bulleted, '章節', _chapterSheet),
                  action(Icons.article_outlined, '原文', _openText),
                ]),
                const SizedBox(height: 22),
                Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  IconButton(
                    tooltip: '上一章',
                    iconSize: 34,
                    color: fg,
                    onPressed: aloud.ci > 0 ? () => aloud.jumpChapter(aloud.ci - 1) : null,
                    icon: const Icon(Icons.skip_previous_rounded),
                  ),
                  const SizedBox(width: 32),
                  SizedBox(
                    width: 78,
                    height: 78,
                    child: Stack(alignment: Alignment.center, children: [
                      Positioned.fill(
                        child: DecoratedBox(
                          decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: fg.withValues(alpha: 0.5), width: 2)),
                        ),
                      ),
                      if (aloud.loading) const SizedBox(width: 74, height: 74, child: CircularProgressIndicator(strokeWidth: 2, color: fg)),
                      IconButton(
                        tooltip: aloud.paused ? '繼續' : '暫停',
                        iconSize: 40,
                        color: fg,
                        onPressed: aloud.toggle,
                        icon: Icon(aloud.paused ? Icons.play_arrow_rounded : Icons.pause_rounded),
                      ),
                    ]),
                  ),
                  const SizedBox(width: 32),
                  IconButton(
                    tooltip: '下一章',
                    iconSize: 34,
                    color: fg,
                    onPressed: aloud.ci + 1 < aloud.chapters.length ? () => aloud.jumpChapter(aloud.ci + 1) : null,
                    icon: const Icon(Icons.skip_next_rounded),
                  ),
                ]),
                const SizedBox(height: 22),
                Material(
                  color: fg.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(20),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(20),
                    onTap: _pickVoice,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Text('朗讀音色・${voiceLabel()}', style: TextStyle(color: fg.withValues(alpha: 0.88), fontSize: 13)),
                        const SizedBox(width: 6),
                        Icon(Icons.swap_horiz, size: 18, color: fg.withValues(alpha: 0.7)),
                      ]),
                    ),
                  ),
                ),
                if (aloud.error != null && aloud.paused)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 10, 24, 0),
                    child: Text(aloud.error!, maxLines: 2, textAlign: TextAlign.center, style: const TextStyle(color: Color(0xFFFFB4A9), fontSize: 12)),
                  ),
                const SizedBox(height: 16),
              ]),
            ),
          ),
        ),
      ]),
    );
  }
}

/// 迷你播放器：封面、圓形進度＋播放／暫停、關閉。點一下打開朗讀頁。
class MiniPlayer extends StatelessWidget {
  final bool fromReader;
  const MiniPlayer({super.key, this.fromReader = false});

  @override
  Widget build(BuildContext context) {
    final aloud = ReadAloud.instance;
    return ListenableBuilder(
      listenable: aloud,
      builder: (context, _) {
        final b = aloud.book;
        if (!aloud.active || b == null) return const SizedBox.shrink();
        final progress = aloud.paras.isEmpty ? 0.0 : (aloud.index / aloud.paras.length).clamp(0.0, 1.0);
        const fg = Colors.white;
        return SizedBox(
          width: 170,
          height: 64,
          child: Stack(clipBehavior: Clip.none, children: [
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: 52,
              child: Material(
                color: const Color(0xEE2A2D33),
                borderRadius: BorderRadius.circular(26),
                elevation: 3,
                shadowColor: Colors.black26,
                child: InkWell(
                  borderRadius: BorderRadius.circular(26),
                  onTap: () => fromReader ? showReaderListenSheet(context) : openListenPage(context),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    const SizedBox(width: 64),
                    SizedBox(
                      width: 40,
                      height: 40,
                      child: Stack(alignment: Alignment.center, children: [
                        CircularProgressIndicator(
                          value: aloud.loading ? null : progress,
                          strokeWidth: 2.2,
                          color: fg,
                          backgroundColor: fg.withValues(alpha: 0.2),
                        ),
                        IconButton(
                          padding: EdgeInsets.zero,
                          tooltip: aloud.paused ? '繼續朗讀' : '暫停朗讀',
                          icon: Icon(aloud.paused ? Icons.play_arrow : Icons.pause, color: fg, size: 22),
                          onPressed: aloud.toggle,
                        ),
                      ]),
                    ),
                    IconButton(
                      tooltip: '停止朗讀',
                      icon: Icon(Icons.close, color: fg.withValues(alpha: 0.7), size: 20),
                      onPressed: aloud.stop,
                    ),
                  ]),
                ),
              ),
            ),
            // 封面稍微凸出卡片上緣
            Positioned(
              left: 8,
              bottom: 6,
              child: GestureDetector(
                onTap: () => fromReader ? showReaderListenSheet(context) : openListenPage(context),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: BookCover(book: b, width: 46),
                ),
              ),
            ),
          ]),
        );
      },
    );
  }
}

/// 書籍是否正在被朗讀（書架上可以顯示標記）
bool isReadingAloud(Book b) => ReadAloud.instance.isBook(b);
