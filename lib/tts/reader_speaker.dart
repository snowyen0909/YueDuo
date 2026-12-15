// 閱讀器的朗讀引擎：系統語音（AVSpeechSynthesizer）或離線神經語音（Sherpa-ONNX）。

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';

import '../store.dart';
import 'offline_voices.dart';

abstract class ReaderSpeaker {
  /// 一段唸完
  VoidCallback? onDone;

  /// 合成或播放失敗
  void Function(Object error)? onError;

  Future<void> speak(String text);
  Future<void> stop();

  /// 系統語速 0.2~1.0（0.5 為正常）
  Future<void> setRate(double rate);

  /// 預先準備下一段（離線語音會先合成）
  void prepare(String text) {}

  void dispose() {}

  /// 依設定建立：ttsVoice 為空＝系統語音，否則為離線聲音 ID
  static ReaderSpeaker create() {
    final id = AppStore.instance.getS('ttsVoice');
    if (id.isNotEmpty) {
      final v = OfflineVoiceManager.instance.byId(id);
      if (v != null) return OfflineSpeaker(v, sid: AppStore.instance.get<int?>('ttsSpeaker') ?? 0);
    }
    return SystemSpeaker();
  }
}

class SystemSpeaker extends ReaderSpeaker {
  final _tts = FlutterTts();
  bool _ready = false;

  Future<void> _init() async {
    if (_ready) return;
    _ready = true;
    try {
      await _tts.setSharedInstance(true);
      await _tts.setIosAudioCategory(IosTextToSpeechAudioCategory.playback, [
        IosTextToSpeechAudioCategoryOptions.mixWithOthers,
        IosTextToSpeechAudioCategoryOptions.duckOthers,
      ]);
      await _tts.setLanguage('zh-TW');
      await _tts.setSpeechRate(AppStore.instance.getD('ttsRate'));
      await _tts.setPitch(AppStore.instance.getD('ttsPitch'));
    } catch (_) {}
    _tts.setCompletionHandler(() => onDone?.call());
    _tts.setErrorHandler((m) => onError?.call(m));
  }

  @override
  Future<void> speak(String text) async {
    await _init();
    await _tts.speak(text);
  }

  @override
  Future<void> stop() async => _tts.stop();

  @override
  Future<void> setRate(double rate) async => _tts.setSpeechRate(rate);
}

/// 把一段文字切成短句（離線合成時一次合成整段會等太久）
List<String> splitSentences(String text, {int max = 80}) {
  final out = <String>[];
  final re = RegExp(r'[^。！？!?；;…\n]+[。！？!?；;…」』”"）)]*');
  for (final m in re.allMatches(text)) {
    var s = m.group(0)!.trim();
    while (s.length > max) {
      // 太長就在逗號附近切
      final window = s.substring(0, max);
      var cut = window.lastIndexOf(RegExp(r'[，,、：:]'));
      cut = cut >= max ~/ 3 ? cut + 1 : max;
      out.add(s.substring(0, cut).trim());
      s = s.substring(cut).trim();
    }
    if (s.isNotEmpty) out.add(s);
  }
  // 合併太短的句子，減少停頓
  final merged = <String>[];
  for (final s in out) {
    if (merged.isNotEmpty && merged.last.length + s.length <= 24) {
      merged[merged.length - 1] = merged.last + s;
    } else {
      merged.add(s);
    }
  }
  return merged.where((s) => RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(s)).toList();
}

class OfflineSpeaker extends ReaderSpeaker {
  final OfflineVoice voice;
  final int sid;
  double _speed;
  final _player = AudioPlayer();
  final _cache = <String, Future<File>>{};
  int _token = 0;
  int _seq = 0;

  OfflineSpeaker(this.voice, {this.sid = 0}) : _speed = _toSpeed(AppStore.instance.getD('ttsRate'));

  static double _toSpeed(double rate) => (rate / 0.5).clamp(0.5, 2.5);

  Future<File> _synth(String text) => _cache.putIfAbsent('$_speed|$text', () async {
        final (samples, rate) = await OfflineVoiceManager.instance.synthesize(voice, text, sid: sid, speed: _speed);
        final f = File('${(await getTemporaryDirectory()).path}/tts_${identityHashCode(this)}_${_seq++}.wav');
        await f.writeAsBytes(wavBytes(samples, rate));
        return f;
      });

  @override
  void prepare(String text) {
    for (final p in splitSentences(text, max: 60)) {
      _synth(p).ignore();
    }
  }

  @override
  Future<void> speak(String text) async {
    final token = ++_token;
    final parts = splitSentences(text, max: 60);
    unawaited(() async {
      try {
        for (var i = 0; i < parts.length; i++) {
          final f = await _synth(parts[i]);
          if (i + 1 < parts.length) _synth(parts[i + 1]).ignore();
          if (token != _token) return;
          await _player.setFilePath(f.path);
          if (token != _token) return;
          await _player.play();
          // play() 在播完、暫停或停止時結束
          if (token != _token || _player.processingState != ProcessingState.completed) return;
          _cache.remove('$_speed|${parts[i]}');
          f.delete().ignore();
        }
        if (token == _token) onDone?.call();
      } catch (e) {
        if (token == _token) onError?.call(e);
      }
    }());
  }

  @override
  Future<void> stop() async {
    _token++;
    await _player.stop();
  }

  @override
  Future<void> setRate(double rate) async {
    _speed = _toSpeed(rate);
  }

  @override
  void dispose() {
    _token++;
    _player.dispose();
    for (final f in _cache.values) {
      f.then((x) => x.delete()).ignore();
    }
  }
}

/// 把正文切成朗讀用的小段（到逗號為止），回傳 (在正文中的位置, 文字)；位置精確對應正文，用來高亮。
/// 太短的片段（例如「嗯，」）會併到下一段，避免唸起來一頓一頓。
List<(int, String)> sentenceRanges(String content, {int max = 120, int minLen = 4}) {
  final raw = <(int, String)>[];
  final re = RegExp(r'[^。！？!?；;…，,\n]+[。！？!?；;…，,」』”"）)]*');
  for (final m in re.allMatches(content)) {
    var start = m.start;
    var text = m.group(0)!;
    final lead = text.length - text.trimLeft().length;
    start += lead;
    text = text.trim();
    if (text.isEmpty) continue;
    while (text.length > max) {
      out(int cut) {
        raw.add((start, text.substring(0, cut)));
        final rest = text.substring(cut);
        start += cut + (rest.length - rest.trimLeft().length);
        text = rest.trim();
      }

      final window = text.substring(0, max);
      final c = window.lastIndexOf(RegExp(r'[、：:]'));
      out(c >= max ~/ 3 ? c + 1 : max);
    }
    if (text.isNotEmpty) raw.add((start, text));
  }
  // 合併：太短的、或沒有字（只有標點）的，接到後面那段；同一段落內才合併
  final merged = <(int, String)>[];
  (int, String)? carry;
  for (final r in raw) {
    var cur = r;
    if (carry != null) {
      final between = content.substring(carry.$1 + carry.$2.length, cur.$1);
      if (!between.contains('\n')) {
        cur = (carry.$1, content.substring(carry.$1, cur.$1 + cur.$2.length));
      } else {
        merged.add(carry);
      }
      carry = null;
    }
    final letters = RegExp(r'[\p{L}\p{N}]', unicode: true).allMatches(cur.$2).length;
    if (letters < minLen) {
      carry = cur;
    } else {
      merged.add(cur);
    }
  }
  if (carry != null) {
    if (RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(carry.$2)) merged.add(carry);
  }
  return merged;
}
