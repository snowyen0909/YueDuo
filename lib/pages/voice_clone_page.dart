// 「複刻一個聲音」：錄 8–10 秒自己的聲音或匯入一段錄音，完全離線、不連網、不花錢。

import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';

import '../tts/tts_delivery.dart';
import '../tts/voice_clone.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';

Future<LocalClonedVoice?> openVoiceClonePage(BuildContext context) => showModalBottomSheet<LocalClonedVoice>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const VoiceCloneSheet(),
    );

class VoiceCloneSheet extends StatefulWidget {
  const VoiceCloneSheet({super.key});

  @override
  State<VoiceCloneSheet> createState() => _VoiceCloneSheetState();
}

class _VoiceCloneSheetState extends State<VoiceCloneSheet> {
  final _mgr = LocalVoiceCloneManager.instance;
  final _player = AudioPlayer();
  final _nameCtrl = TextEditingController();
  late final TextEditingController _promptCtrl;

  bool _agreed = false;
  bool _recording = false;
  bool _importing = false;
  bool _saving = false;
  bool _playingPreview = false;
  int _promptIndex = 0;

  String? _wavPath;
  int _durationMs = 0;
  int _elapsedMs = 0;
  double _level = 0;
  final List<double> _bars = List.filled(10, 0.15);
  Timer? _pollTimer;

  TtsVoiceGender _gender = TtsVoiceGender.unknown;
  TtsVoiceAge _age = TtsVoiceAge.unknown;
  String? _downloadStage;

  @override
  void initState() {
    super.initState();
    _mgr.load();
    _promptCtrl = TextEditingController(text: LocalVoiceCloneManager.samplePrompts.first);
    _nameCtrl.text = '我的聲音 ${_mgr.clones.length + 1}';
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    if (_recording) VoiceCloneRecorder.stopRecording().ignore();
    _player.dispose();
    _nameCtrl.dispose();
    _promptCtrl.dispose();
    super.dispose();
  }

  void _cyclePrompt() {
    setState(() {
      _promptIndex = (_promptIndex + 1) % LocalVoiceCloneManager.samplePrompts.length;
      _promptCtrl.text = LocalVoiceCloneManager.samplePrompts[_promptIndex];
    });
  }

  Future<void> _toggleRecord() async {
    if (!_agreed) {
      toast(context, '請先勾選本人同意聲明');
      return;
    }
    if (_recording) {
      await _finishRecord();
      return;
    }
    try {
      await _player.stop();
      final tmp = '${(await getTemporaryDirectory()).path}/clone_rec_${DateTime.now().millisecondsSinceEpoch}.wav';
      final ok = await VoiceCloneRecorder.startRecording(tmp);
      if (!ok) return;
      if (!mounted) {
        await VoiceCloneRecorder.stopRecording();
        return;
      }
      setState(() {
        _recording = true;
        _wavPath = null;
        _durationMs = 0;
        _elapsedMs = 0;
        _level = 0;
      });
      _pollTimer?.cancel();
      _pollTimer = Timer.periodic(const Duration(milliseconds: 90), (_) => _poll());
    } catch (e) {
      if (mounted) toast(context, '無法錄音：${friendlyError(e)}');
    }
  }

  Future<void> _poll() async {
    if (!_recording || !mounted) return;
    try {
      final m = await VoiceCloneRecorder.pollMeter();
      if (!mounted || !_recording) return;
      setState(() {
        _level = m.level;
        _elapsedMs = m.elapsedMs;
        for (var i = 0; i < _bars.length - 1; i++) {
          _bars[i] = _bars[i + 1];
        }
        _bars[_bars.length - 1] = (0.15 + m.level * 0.85).clamp(0.15, 1.0);
      });
      // 唸完停頓超過 1.1 秒自動結束（需已錄滿 2.5 秒且偵測到說過話），或達 15 秒上限自動結束
      if (!m.recording || (m.hasSpeech && m.elapsedMs >= 2500 && m.silentMs >= 1100) || m.elapsedMs >= 15000) {
        await _finishRecord();
      }
    } catch (_) {}
  }

  Future<void> _finishRecord() async {
    _pollTimer?.cancel();
    _pollTimer = null;
    if (!_recording) return;
    final ({String path, int durationMs}) res;
    try {
      res = await VoiceCloneRecorder.stopRecording();
    } catch (e) {
      if (mounted) {
        setState(() => _recording = false);
        toast(context, '錄音失敗：$e');
      }
      return;
    }
    if (!mounted) return;
    setState(() {
      _recording = false;
      _wavPath = res.path.isNotEmpty ? res.path : null;
      _durationMs = res.durationMs;
    });
    if (res.durationMs < 1500) {
      toast(context, '錄音太短，建議唸完約 6–10 秒效果較佳');
    }
  }

  Future<void> _importAudio() async {
    if (!_agreed) {
      toast(context, '請先勾選本人同意聲明');
      return;
    }
    if (_recording || _importing) return;
    setState(() => _importing = true);
    try {
      final res = await FilePicker.pickFiles(
        type: Platform.isAndroid ? FileType.custom : FileType.any,
        allowedExtensions: Platform.isAndroid ? ['wav'] : null,
        withData: !Platform.isAndroid,
      );
      final f = res?.files.firstOrNull;
      if (f == null) return;
      final srcPath = f.path ??
          await () async {
            final bytes = f.bytes;
            if (bytes == null || bytes.isEmpty) throw Exception('讀不到音檔');
            final tmp = File('${(await getTemporaryDirectory()).path}/${f.name}');
            await tmp.writeAsBytes(bytes);
            return tmp.path;
          }();
      final outPath = '${(await getTemporaryDirectory()).path}/clone_imp_${DateTime.now().millisecondsSinceEpoch}.wav';
      String finalPath = srcPath;
      int durMs = 0;
      if (Platform.isAndroid) {
        durMs = await VoiceCloneRecorder.wavDuration(File(srcPath));
      } else {
        try {
          final conv = await VoiceCloneRecorder.convertToWav(srcPath, outPath);
          finalPath = conv.path;
          durMs = conv.durationMs;
        } catch (_) {
          if (!srcPath.toLowerCase().endsWith('.wav')) rethrow;
        }
      }
      if (!mounted) return;
      setState(() {
        _wavPath = finalPath;
        _durationMs = durMs;
      });
      toast(context, '已匯入錄音，請確認上方對應台詞與這段錄音一致');
    } catch (e) {
      if (mounted) toast(context, '匯入失敗：${friendlyError(e)}');
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _playRaw() async {
    final p = _wavPath;
    if (p == null) return;
    try {
      if (_playingPreview) {
        await _player.stop();
        if (mounted) setState(() => _playingPreview = false);
        return;
      }
      setState(() => _playingPreview = true);
      await _player.setFilePath(p);
      await _player.play();
      if (mounted) setState(() => _playingPreview = false);
    } catch (e) {
      if (mounted) {
        setState(() => _playingPreview = false);
        toast(context, '播放失敗：${friendlyError(e)}');
      }
    }
  }

  Future<void> _downloadEngine() async {
    try {
      await _mgr.downloadEngine(onProgress: (p, stage) {
        if (mounted) setState(() => _downloadStage = stage);
      });
      if (mounted) {
        setState(() => _downloadStage = null);
        toast(context, '離線聲音複刻引擎已就緒');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _downloadStage = null);
        toast(context, '下載失敗：${friendlyError(e)}');
      }
    }
  }

  Future<void> _saveClone() async {
    final p = _wavPath;
    if (p == null || _saving) return;
    if (_promptCtrl.text.trim().isEmpty) {
      toast(context, '請填寫錄音中唸的文字');
      return;
    }
    setState(() => _saving = true);
    try {
      final voice = await _mgr.addClone(
        name: _nameCtrl.text.trim(),
        wavSourcePath: p,
        refText: _promptCtrl.text.trim(),
        durationMs: _durationMs,
        gender: _gender,
        age: _age,
      );
      if (mounted) Navigator.pop(context, voice);
    } catch (e) {
      if (mounted) toast(context, '儲存失敗：${friendlyError(e)}');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final cardColor = cs.surfaceContainerLow;
    final enabled = _agreed && !_importing && !_saving;

    return Container(
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              // 頂部標題列：複刻一個聲音 / 取消
              Row(children: [
                const Text('複刻一個聲音', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                const Spacer(),
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text('取消', style: TextStyle(color: cs.onSurfaceVariant, fontSize: 15)),
                ),
              ]),
              const SizedBox(height: 10),
              // 同意聲明卡
              InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: () => setState(() => _agreed = !_agreed),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  decoration: BoxDecoration(color: cardColor, borderRadius: BorderRadius.circular(16)),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Icon(
                        _agreed ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded,
                        color: _agreed ? cs.primary : cs.onSurfaceVariant,
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        const Text('這是我的聲音，或者我已取得本人同意', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600)),
                        const SizedBox(height: 2),
                        Text('先勾上這一項才能開始錄音或匯入音訊',
                            style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                      ]),
                    ),
                  ]),
                ),
              ),
              const SizedBox(height: 14),
              // 朗讀提示卡
              Container(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                decoration: BoxDecoration(color: cardColor, borderRadius: BorderRadius.circular(16)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Text('請用平常自然的語氣唸這一句', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                    const Spacer(),
                    InkWell(
                      onTap: _cyclePrompt,
                      child: Text('約 8 秒 · 換一句', style: TextStyle(fontSize: 12.5, color: cs.primary)),
                    ),
                  ]),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _promptCtrl,
                    maxLines: 3,
                    minLines: 2,
                    style: const TextStyle(fontSize: 16.5, height: 1.65, fontWeight: FontWeight.w500),
                    decoration: const InputDecoration(
                      isDense: true,
                      border: InputBorder.none,
                      contentPadding: EdgeInsets.zero,
                      hintText: '輸入與錄音相符的文字',
                    ),
                  ),
                ]),
              ),
              const SizedBox(height: 28),
              // 中央大麥克風按鈕＋10 點動態指示條
              Center(
                child: GestureDetector(
                  onTap: enabled ? _toggleRecord : () => toast(context, '請先勾選本人同意聲明'),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    width: 82,
                    height: 82,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: _recording ? cs.errorContainer : cardColor,
                      border: Border.all(
                        color: _recording
                            ? cs.error
                            : (enabled ? cs.primary.withValues(alpha: 0.45) : cs.outlineVariant),
                        width: _recording ? 2.5 : 1.5,
                      ),
                    ),
                    child: Icon(
                      _recording ? Icons.stop_rounded : Icons.mic_none_rounded,
                      size: 36,
                      color: _recording ? cs.error : (enabled ? cs.primary : cs.onSurfaceVariant.withValues(alpha: 0.4)),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              // 10 點音量波形指示條
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < _bars.length; i++)
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 80),
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      width: 5,
                      height: _recording ? (6 + _bars[i] * 18) : 5,
                      decoration: BoxDecoration(
                        color: _recording
                            ? cs.primary.withValues(alpha: (0.35 + _level * 0.65).clamp(0.35, 1.0))
                            : cs.outlineVariant,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                _recording
                    ? '錄音中 ${(_elapsedMs / 1000).toStringAsFixed(1)} 秒，唸完停頓一秒自動結束'
                    : (_wavPath != null
                        ? '已取得聲音樣本（${(_durationMs / 1000).toStringAsFixed(1)} 秒），點上方麥克風可重錄'
                        : '點一下開始錄，唸完停頓一秒自動結束'),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13.5, color: cs.onSurfaceVariant),
              ),
              // 錄完或匯入後：命名、試聽、離線引擎狀態與儲存
              if (_wavPath != null) ...[
                const SizedBox(height: 18),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(color: cardColor, borderRadius: BorderRadius.circular(16)),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Row(children: [
                      Expanded(
                        child: TextField(
                          controller: _nameCtrl,
                          decoration: const InputDecoration(
                            labelText: '聲音名稱',
                            isDense: true,
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      FilledButton.tonalIcon(
                        icon: Icon(_playingPreview ? Icons.stop : Icons.play_arrow, size: 18),
                        label: Text(_playingPreview ? '停止' : '試聽錄音'),
                        onPressed: _playRaw,
                      ),
                    ]),
                    const SizedBox(height: 10),
                    Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                      Text('標籤', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                      for (final g in [TtsVoiceGender.unknown, TtsVoiceGender.female, TtsVoiceGender.male])
                        ChoiceChip(
                          visualDensity: VisualDensity.compact,
                          label: Text(g == TtsVoiceGender.unknown ? '性別不限' : g.label),
                          selected: _gender == g,
                          onSelected: (_) => setState(() => _gender = g),
                        ),
                      for (final a in [TtsVoiceAge.young, TtsVoiceAge.adult, TtsVoiceAge.elder])
                        ChoiceChip(
                          visualDensity: VisualDensity.compact,
                          label: Text(a.label),
                          selected: _age == a,
                          onSelected: (_) => setState(() => _age = _age == a ? TtsVoiceAge.unknown : a),
                        ),
                    ]),
                    const SizedBox(height: 12),
                    ListenableBuilder(
                      listenable: _mgr,
                      builder: (_, __) {
                        if (_mgr.isEngineReady) {
                          return FilledButton(
                            onPressed: _saving ? null : _saveClone,
                            child: Text(_saving ? '儲存中…' : '完成並使用這個聲音'),
                          );
                        }
                        final prog = _mgr.downloadProgress;
                        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          if (prog != null) ...[
                            LinearProgressIndicator(value: prog),
                            const SizedBox(height: 6),
                            Text('${_downloadStage ?? '下載離線複刻引擎…'} ${(prog * 100).round()}%',
                                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                          ] else
                            Row(children: [
                              Expanded(
                                child: OutlinedButton.icon(
                                  icon: const Icon(Icons.download_outlined, size: 18),
                                  label: const Text('下載離線引擎（155 MB）'),
                                  onPressed: _downloadEngine,
                                ),
                              ),
                              const SizedBox(width: 8),
                              FilledButton(
                                onPressed: _saving ? null : _saveClone,
                                child: const Text('先儲存樣本'),
                              ),
                            ]),
                        ]);
                      },
                    ),
                  ]),
                ),
              ],
              const SizedBox(height: 22),
              const Divider(height: 1),
              const SizedBox(height: 12),
              // 底部左右資訊列
              Row(children: [
                Text('不連網，錄音只留在這台裝置', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                const Spacer(),
                InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: enabled ? _importAudio : () => toast(context, '請先勾選本人同意聲明'),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Text(
                        _importing ? '轉檔中…' : (Platform.isAndroid ? '匯入 WAV 錄音' : '匯入一段錄音'),
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: enabled ? cs.primary : cs.onSurfaceVariant.withValues(alpha: 0.45),
                        ),
                      ),
                      const SizedBox(width: 2),
                      Icon(
                        Icons.north_east,
                        size: 14,
                        color: enabled ? cs.primary : cs.onSurfaceVariant.withValues(alpha: 0.45),
                      ),
                    ]),
                  ),
                ),
              ]),
            ]),
          ),
        ),
      ),
    );
  }
}
