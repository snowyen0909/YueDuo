// 閱讀器的朗讀引擎：系統語音（AVSpeechSynthesizer）或離線神經語音（Sherpa-ONNX）。

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';

import '../services/debug_log.dart';
import '../store.dart';
import 'azure_tts.dart';
import 'cloud_tts.dart';
import 'http_tts.dart';
import 'edge_tts.dart';
import 'offline_voices.dart';
import 'tts_delivery.dart';
import 'voice_clone.dart';

abstract class ReaderSpeaker {
  /// 一段唸完
  VoidCallback? onDone;

  /// 合成或播放失敗
  void Function(Object error)? onError;

  Future<void> speak(String text, {TtsDelivery? delivery});
  Future<void> stop();

  /// 系統語速 0.2~1.0（0.5 為正常）
  Future<void> setRate(double rate);

  /// 音量 0~1
  Future<void> setVolume(double volume) async {}

  /// 音調倍率 0.5~2.0（1 為正常）
  Future<void> setPitch(double pitch) async {}

  /// 預先準備下一段（離線語音會先合成）
  void prepare(String text, {TtsDelivery? delivery}) {}

  /// 多角色朗讀：用指定聲音與表演指示唸（[voice] 為 null＝旁白）。
  Future<void> speakAs(String? voice, String text, {TtsDelivery? delivery}) =>
      speak(text, delivery: delivery);
  void prepareAs(String? voice, String text, {TtsDelivery? delivery}) =>
      prepare(text, delivery: delivery);

  /// 換章載入時先撐住聲音（播靜音），避免在背景被 iOS 暫停
  Future<void> hold() async {}

  /// 套用音訊混音設定（例如開關「與背景音樂同時播放」）
  Future<void> applyAudioSession() async {}

  void dispose() {}

  /// 依設定建立：ttsVoice 為空＝系統語音，edge:/azure: 為線上語音，其餘為離線聲音 ID
  static ReaderSpeaker create() {
    final id = AppStore.instance.getS('ttsVoice');
    DebugLog.add('朗讀', '建立引擎：${id.isEmpty ? '系統語音' : id}');
    final base = createFor(id, sid: AppStore.instance.get<int?>('ttsSpeaker'));
    return AppStore.instance.getB('ttsRoleMode') ? RoleSpeaker(base) : base;
  }

  /// 依聲音 ID 建立引擎；離線多說話人模型可寫成 `ID#說話人編號`
  static ReaderSpeaker createFor(String id, {int? sid}) {
    if (id.startsWith('clone:') && id.length > 6) {
      final clone = LocalVoiceCloneManager.instance.byId(id.substring(6));
      if (clone != null) return ClonedOfflineSpeaker(clone);
    }
    if (id.startsWith('edge:') && id.length > 5) return EdgeSpeaker(id.substring(5));
    if (id.startsWith('http:') && HttpTtsStore.instance.byId(id.substring(5)) != null) {
      return HttpTtsSpeaker(id.substring(5));
    }
    if (id.startsWith('openai:') && id.length > 7) return CloudSpeaker(CloudTtsService.openai, id.substring(7));
    if (id.startsWith('mimo:') && id.length > 5) return CloudSpeaker(CloudTtsService.mimo, id.substring(5));
    if (id.startsWith('sys:')) return SystemSpeaker(voiceId: id.substring(4));
    if (id.startsWith('azure:') && AzureTts.configured) return AzureSpeaker(id.substring(6));
    if (id.isNotEmpty) {
      final hash = id.lastIndexOf('#');
      final vid = hash > 0 ? id.substring(0, hash) : id;
      final v = OfflineVoiceManager.instance.byId(vid);
      if (v != null) return OfflineSpeaker(v, sid: hash > 0 ? int.tryParse(id.substring(hash + 1)) ?? 0 : sid ?? 0);
    }
    return SystemSpeaker();
  }
}

class SystemSpeaker extends ReaderSpeaker {
  /// 指定的系統聲音（AVSpeechSynthesisVoice.identifier，含「個人聲音」）；null＝預設中文
  final String? voiceId;
  SystemSpeaker({this.voiceId});

  final _tts = FlutterTts();
  bool _ready = false;

  /// 已經交給系統、還沒唸完的句子（依序）。
  /// 先把下一兩句排進系統的佇列，句子之間就沒有空檔：
  /// 在背景或鎖定螢幕時，App 只要一停下聲音就可能被 iOS 暫停，排好佇列才能一直唸下去。
  final _queued = <String>[];

  @override
  Future<void> applyAudioSession() async {
    if (!Platform.isIOS) return;
    try {
      final mix = AppStore.instance.getB('ttsMixWithOthers');
      await _tts.setIosAudioCategory(
        IosTextToSpeechAudioCategory.playback,
        [
          if (mix) IosTextToSpeechAudioCategoryOptions.mixWithOthers,
          IosTextToSpeechAudioCategoryOptions.allowBluetoothA2DP,
          IosTextToSpeechAudioCategoryOptions.allowAirPlay,
        ],
        IosTextToSpeechAudioMode.spokenAudio,
      );
    } catch (e) {
      DebugLog.add('系統語音', '套用音訊分類失敗：$e');
    }
  }

  Future<void> _init() async {
    if (_ready) return;
    _ready = true;
    try {
      if (Platform.isIOS) {
        await _tts.setSharedInstance(true);
        // 避免 iOS 在句子之間關掉音訊工作階段。
        await _tts.autoStopSharedSession(false);
        await applyAudioSession();
      } else if (Platform.isAndroid) {
        // QUEUE_ADD 讓 prepare 預排的下一句不會打斷當前句。
        await _tts.setQueueMode(1);
      }
      await _tts.setLanguage('zh-TW');
      final vid = voiceId;
      if (vid != null && vid.isNotEmpty) {
        if (Platform.isAndroid) {
          final split = vid.indexOf('|');
          if (split > 0) {
            await _tts.setVoice({'locale': vid.substring(0, split), 'name': vid.substring(split + 1)});
          }
        } else {
          await _tts.setVoice({'identifier': vid, 'name': '', 'locale': ''});
        }
      }
      await _tts.setSpeechRate(AppStore.instance.getD('ttsRate'));
      await _tts.setPitch(AppStore.instance.getD('ttsPitch'));
      await _tts.setVolume(AppStore.instance.getD('ttsVolume'));
      DebugLog.add('系統語音', '初始化完成');
    } catch (e) {
      DebugLog.add('系統語音', '初始化失敗：$e');
    }
    _tts.setCompletionHandler(() {
      DebugLog.add('系統語音', '唸完一句（佇列 ${_queued.length}）');
      if (_queued.isNotEmpty) _queued.removeAt(0);
      onDone?.call();
    });
    _tts.setCancelHandler(() => DebugLog.add('系統語音', '被取消'));
    _tts.setPauseHandler(() => DebugLog.add('系統語音', '被暫停'));
    _tts.setErrorHandler((m) {
      DebugLog.add('系統語音', '錯誤：$m');
      onError?.call(m);
    });
  }

  @override
  Future<void> speak(String text, {TtsDelivery? delivery}) async {
    await _init();
    if (_queued.isNotEmpty && _queued.first == text) return; // 已經在唸
    if (_queued.isNotEmpty) {
      _queued.clear();
      await _tts.stop();
    }
    final p = TtsProsody.approximating(delivery);
    if (!p.isZero) {
      await _tts.setSpeechRate((AppStore.instance.getD('ttsRate') * p.rateFactor).clamp(0.15, 1.0));
      await _tts.setPitch((AppStore.instance.getD('ttsPitch') * p.pitchFactor).clamp(0.5, 2.0));
      await _tts.setVolume((AppStore.instance.getD('ttsVolume') * p.volumeFactor).clamp(0.1, 1.0));
    } else {
      await _tts.setSpeechRate(AppStore.instance.getD('ttsRate'));
      await _tts.setPitch(AppStore.instance.getD('ttsPitch'));
      await _tts.setVolume(AppStore.instance.getD('ttsVolume'));
    }
    _queued.add(text);
    DebugLog.add('系統語音', '開始：${_short(text)}');
    await _tts.speak(text);
  }

  @override
  void prepare(String text, {TtsDelivery? delivery}) {
    if (delivery != null && !delivery.isNeutral) return;
    if (!_ready || _queued.isEmpty || _queued.contains(text) || _queued.length >= 3) return;
    _queued.add(text);
    _tts.speak(text).ignore();
  }

  @override
  Future<void> stop() async {
    DebugLog.add('系統語音', '停止');
    _queued.clear();
    await _tts.stop();
  }

  @override
  Future<void> setRate(double rate) async => _tts.setSpeechRate(rate);

  @override
  Future<void> setVolume(double volume) async => _tts.setVolume(volume);

  @override
  Future<void> setPitch(double pitch) async => _tts.setPitch(pitch);
}

String _short(String s) => s.length > 12 ? '${s.substring(0, 12)}…' : s;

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

/// 背景朗讀保活：用獨立播放器循環播放靜音 WAV，確保 iOS 在切句、等待網路合成或換章時
/// 音訊引擎始終維持運作，不會因短暫無聲而被系統暫停 App。
abstract class BackgroundAudioKeeper {
  static BackgroundAudioKeeper Function() create = JustAudioBackgroundKeeper.new;

  Future<void> start();
  Future<void> stop();
  void dispose();
}

class JustAudioBackgroundKeeper implements BackgroundAudioKeeper {
  AudioPlayer? _player;
  bool _running = false;

  @override
  Future<void> start() async {
    if (_running) return;
    _running = true;
    try {
      final f = File('${(await getTemporaryDirectory()).path}/tts_bg_keepalive.wav');
      if (!f.existsSync() || f.lengthSync() < 100) {
        await f.writeAsBytes(wavBytes(Float32List(16000), 16000));
      }
      final p = _player ??= AudioPlayer(
        handleAudioSessionActivation: false,
        handleInterruptions: false,
      );
      await p.setLoopMode(LoopMode.one);
      // 不可設 0.0：iOS 16+ 會把音量為 0 的播放器視為閒置而在背景暫停 App；
      // 音檔本身為全 0 靜音取樣，搭配極低非零音量完全無聲但可持續保活。
      await p.setVolume(0.01);
      await p.setFilePath(f.path);
      if (!_running) return;
      unawaited(p.play().catchError((Object e) => DebugLog.add('背景保活', '播放錯誤：$e')));
      DebugLog.add('背景保活', '已啟動');
    } catch (e) {
      _running = false;
      DebugLog.add('背景保活', '啟動失敗：$e');
    }
  }

  @override
  Future<void> stop() async {
    if (!_running) return;
    _running = false;
    try {
      await _player?.pause();
      DebugLog.add('背景保活', '已停止');
    } catch (_) {}
  }

  @override
  void dispose() {
    _running = false;
    _player?.dispose();
    _player = null;
  }
}

/// 播放一個音檔直到播完（可替換，方便測試）
abstract class ClipPlayer {
  /// 播完回傳 true；被 [stop] 打斷回傳 false
  Future<bool> playToEnd(String path);
  Future<void> stop();
  void dispose();

  /// 趁目前這句還在播時，預先將下一句音檔載入備用播放器，切句時幾乎無停頓
  void preload(String path) {}

  /// 等下一段合成時先播靜音（現由 [BackgroundAudioKeeper] 持續保活，保留介面供相容）
  Future<void> keepAlive() async {}
  Future<void> setVolume(double v) async {}
}

class JustAudioClipPlayer implements ClipPlayer {
  // 雙播放器輪流（ping-pong）：一個正在播目前句子，另一個預先載入下一句，
  // 切句時直接 play()，省去 pause → setFilePath → 預緩衝的 ~220 ms 停頓。
  // 關閉 just_audio 自動啟用 AudioSession：前景已由 ReaderPage 統一啟用並由
  // BackgroundAudioKeeper 持續保活，避免在背景每句重複呼叫 setActive(true) 遭拒而卡住。
  final List<AudioPlayer> _players = [
    AudioPlayer(handleAudioSessionActivation: false, handleInterruptions: false),
    AudioPlayer(handleAudioSessionActivation: false, handleInterruptions: false),
  ];
  int _active = 0;
  double _volume = 1.0;
  String? _preloadedPath;
  Future<Duration?>? _preloadFuture;
  int _preloadGen = 0;

  JustAudioClipPlayer() {
    for (final p in _players) {
      p.playbackEventStream.listen((_) {}, onError: (Object e) => DebugLog.add('播放器', '錯誤：$e'));
    }
  }
  Completer<bool>? _cur;

  @override
  void preload(String path) {
    if (_preloadedPath == path) return;
    _preloadedPath = path;
    final gen = ++_preloadGen;
    final standby = _players[1 - _active];
    _preloadFuture = () async {
      try {
        if (standby.playing) await standby.pause();
        await standby.setLoopMode(LoopMode.off);
        await standby.setVolume(_volume);
        final d = await standby.setFilePath(path);
        if (_preloadGen != gen) return null;
        return d;
      } catch (_) {
        if (_preloadGen == gen) _preloadedPath = null;
        return null;
      }
    }();
  }

  @override
  Future<void> keepAlive() async {}

  @override
  Future<void> setVolume(double v) async {
    _volume = v;
    await Future.wait([_players[0].setVolume(v), _players[1].setVolume(v)]);
  }

  @override
  Future<bool> playToEnd(String path) async {
    final c = _cur = Completer<bool>();
    late AudioPlayer p;
    Duration? duration;
    var usePreloaded = false;

    // 同步認領已預載的備用播放器並立刻切換 _active：
    // 這樣緊接著呼叫 preload(下一句) 時，會載入另一台剛退下的播放器，不會互踩覆蓋。
    if (_preloadedPath == path && _preloadFuture != null) {
      final claimedFuture = _preloadFuture!;
      final prev = _players[_active];
      _active = 1 - _active;
      p = _players[_active];
      _preloadedPath = null;
      _preloadFuture = null;
      // 讓前一個播放器在背景停下，不阻塞新句子立刻開播
      if (prev.playing) unawaited(prev.pause().catchError((_) {}));
      duration = await claimedFuture;
      if (c.isCompleted) return c.future;
      if (duration != null) {
        usePreloaded = true;
      }
    }
    if (!usePreloaded) {
      p = _players[_active];
      if (p.playing) await p.pause();
      await p.setLoopMode(LoopMode.off);
      await p.setVolume(_volume);
      duration = await p.setFilePath(path);
      if (c.isCompleted) return c.future;
    }

    // 只認這次 play() 之後的「播完」：播放器的狀態串流會先送出上一段留下的舊狀態
    var started = false;
    final sub = p.playerStateStream.listen(
      (s) {
        final st = s.processingState;
        if (s.playing && (st == ProcessingState.ready || st == ProcessingState.buffering)) started = true;
        if (started && st == ProcessingState.completed && !c.isCompleted) c.complete(true);
      },
      onError: (Object e) {
        if (!c.isCompleted) c.completeError(e);
      },
    );
    // 保險：萬一漏掉「播完」事件，播放位置到尾端也算播完（被來電等中斷暫停時不會誤判）
    final guard = Timer.periodic(const Duration(milliseconds: 150), (_) {
      final d = duration ?? p.duration;
      if (d != null && started && p.position >= d - const Duration(milliseconds: 60) && !c.isCompleted) {
        c.complete(true);
      }
    });
    unawaited(p.play().catchError((Object e) {
      if (!c.isCompleted) c.completeError(e);
    }));
    final ok = await c.future;
    DebugLog.add('播放器', ok ? '播完（${duration?.inMilliseconds ?? '?'} ms）' : '被停止');
    guard.cancel();
    await sub.cancel();
    return ok;
  }

  @override
  Future<void> stop() async {
    _preloadGen++;
    _preloadedPath = null;
    _preloadFuture = null;
    final c = _cur;
    if (c != null && !c.isCompleted) c.complete(false);
    await Future.wait([_players[0].stop(), _players[1].stop()]);
  }

  @override
  void dispose() {
    _preloadGen++;
    _preloadedPath = null;
    _preloadFuture = null;
    final c = _cur;
    if (c != null && !c.isCompleted) c.complete(false);
    _players[0].dispose();
    _players[1].dispose();
  }
}

/// 先把文字合成成音檔、再用播放器播放的朗讀引擎（離線語音、微軟線上語音共用）
/// 多角色朗讀：旁白用 [narrator]，角色台詞交給各自聲音的引擎（用到才建立）。
class RoleSpeaker extends ReaderSpeaker {
  final ReaderSpeaker narrator;
  final _voices = <String, ReaderSpeaker>{};
  ReaderSpeaker? _current;
  double _rate = 0.5, _volume = 1, _pitch = 1;

  RoleSpeaker(this.narrator) {
    _wire(narrator);
  }

  void _wire(ReaderSpeaker s) {
    s.onDone = () {
      if (identical(_current, s)) onDone?.call();
    };
    s.onError = (e) {
      if (identical(_current, s)) onError?.call(e);
    };
  }

  Future<ReaderSpeaker> _engine(String? voice) async {
    if (voice == null) return narrator;
    final have = _voices[voice];
    if (have != null) return have;
    final s = ReaderSpeaker.createFor(voice);
    _wire(s);
    await s.setRate(_rate);
    await s.setVolume(_volume);
    await s.setPitch(_pitch);
    return _voices[voice] = s;
  }

  Iterable<ReaderSpeaker> get _all => [narrator, ..._voices.values];

  @override
  Future<void> speak(String text, {TtsDelivery? delivery}) => speakAs(null, text, delivery: delivery);

  @override
  Future<void> speakAs(String? voice, String text, {TtsDelivery? delivery}) async {
    final s = await _engine(voice);
    _current = s;
    await s.speak(text, delivery: delivery);
  }

  @override
  void prepare(String text, {TtsDelivery? delivery}) => narrator.prepare(text, delivery: delivery);

  @override
  void prepareAs(String? voice, String text, {TtsDelivery? delivery}) {
    _engine(voice).then((s) => s.prepare(text, delivery: delivery)).ignore();
  }

  @override
  Future<void> stop() async {
    _current = null;
    for (final s in _all) {
      await s.stop();
    }
  }

  @override
  Future<void> setRate(double rate) async {
    _rate = rate;
    for (final s in _all) {
      await s.setRate(rate);
    }
  }

  @override
  Future<void> setVolume(double volume) async {
    _volume = volume;
    for (final s in _all) {
      await s.setVolume(volume);
    }
  }

  @override
  Future<void> setPitch(double pitch) async {
    _pitch = pitch;
    for (final s in _all) {
      await s.setPitch(pitch);
    }
  }

  @override
  Future<void> hold() => (_current ?? narrator).hold();

  @override
  Future<void> applyAudioSession() async {
    for (final s in _all) {
      await s.applyAudioSession();
    }
  }

  @override
  void dispose() {
    for (final s in _all) {
      s.dispose();
    }
    _voices.clear();
  }
}

abstract class ClipSpeaker extends ReaderSpeaker {
  double _speed;

  /// 測試時可以換成假的播放器
  static ClipPlayer Function() playerFactory = JustAudioClipPlayer.new;
  final ClipPlayer _player = playerFactory();
  final _cache = <String, Future<File>>{};
  int _token = 0;
  int _seq = 0;

  double _pitch = AppStore.instance.getD('ttsPitch');
  double _baseVolume = AppStore.instance.getD('ttsVolume');

  ClipSpeaker() : _speed = _toSpeed(AppStore.instance.getD('ttsRate')) {
    _player.setVolume(_baseVolume).ignore();
  }

  static double _toSpeed(double rate) => (rate / 0.5).clamp(0.5, 2.5);

  double get speed => _speed;

  /// 是否原生支援情緒演繹（true 時不再額外套用音量近似縮放）
  bool get nativeEmotion => false;

  /// 單次合成最大字數（離線語音維持較短降低 CPU 延遲；線上語音可送完整句子）
  int get maxPartLen => 60;

  /// 合成一小段，回傳音檔（副檔名決定格式）
  Future<(Uint8List, String)> makeClip(String text, double speed, double pitch, {TtsDelivery? delivery});

  String _key(String text, TtsDelivery? delivery) => '$_speed|$_pitch|${delivery?.cacheTag ?? ''}|$text';

  String? _nextPreparedPart;
  String? _pendingPreloadPath;
  bool _playStarted = false;

  Future<File> _synth(String text, TtsDelivery? delivery) {
    final key = _key(text, delivery);
    final speed = _speed, pitch = _pitch;
    return _cache.putIfAbsent(key, () async {
      try {
        final sw = Stopwatch()..start();
        final (bytes, ext) = await makeClip(text, speed, pitch, delivery: delivery);
        DebugLog.add('合成', '${sw.elapsedMilliseconds} ms：${_short(text)}');
        final f = File('${(await getTemporaryDirectory()).path}/tts_${identityHashCode(this)}_${_seq++}.$ext');
        await f.writeAsBytes(bytes);
        return f;
      } catch (e) {
        _cache.remove(key); // 失敗的不要留著，下次重試
        rethrow;
      }
    });
  }

  @override
  void prepare(String text, {TtsDelivery? delivery}) {
    final parts = splitSentences(text, max: maxPartLen);
    if (parts.isEmpty) return;
    final token = _token;
    final firstKey = _key(parts.first, delivery);
    final shouldPreloadFirst = _nextPreparedPart == null;
    if (shouldPreloadFirst) _nextPreparedPart = firstKey;
    for (var i = 0; i < parts.length; i++) {
      final fut = _synth(parts[i], delivery);
      if (i == 0 && shouldPreloadFirst) {
        fut.then((f) {
          if (token == _token && _nextPreparedPart == firstKey) {
            // 等目前這句進入播放器並切換完 active 後再預載，避免蓋掉正在起播的句子
            if (_playStarted) {
              _player.preload(f.path);
            } else {
              _pendingPreloadPath = f.path;
            }
          }
        }, onError: (_) {});
      } else {
        fut.ignore();
      }
    }
  }

  /// 播放一個音檔，播完回傳 true；被停止或換段回傳 false
  Future<bool> _playFile(File f, int token) async {
    final ok = await _player.playToEnd(f.path);
    return ok && token == _token;
  }

  @override
  Future<void> speak(String text, {TtsDelivery? delivery}) async {
    final token = ++_token;
    _nextPreparedPart = null;
    _pendingPreloadPath = null;
    _playStarted = false;
    final parts = splitSentences(text, max: maxPartLen);
    final volFactor = nativeEmotion ? 1.0 : TtsProsody.approximating(delivery).volumeFactor;
    final targetVol = (_baseVolume * volFactor).clamp(0.1, 1.0);
    unawaited(() async {
      try {
        await _player.setVolume(targetVol);
        for (var i = 0; i < parts.length; i++) {
          final pending = _synth(parts[i], delivery);
          final isLast = i == parts.length - 1;
          final f = await pending;
          if (token != _token) return;
          final playFut = _playFile(f, token);
          if (!isLast) {
            _synth(parts[i + 1], delivery).then((nf) {
              if (token == _token) _player.preload(nf.path);
            }, onError: (_) {});
          } else {
            _playStarted = true;
            final nextPath = _pendingPreloadPath;
            if (nextPath != null) {
              _pendingPreloadPath = null;
              _player.preload(nextPath);
            }
          }
          if (!await playFut) return;
          _cache.remove(_key(parts[i], delivery));
          f.delete().ignore();
        }
        if (token == _token) onDone?.call();
      } catch (e) {
        DebugLog.add('朗讀', '失敗：$e');
        if (token == _token) onError?.call(e);
      }
    }());
  }

  @override
  Future<void> stop() async {
    _token++;
    _nextPreparedPart = null;
    _pendingPreloadPath = null;
    _playStarted = false;
    await _player.stop();
  }

  @override
  Future<void> setRate(double rate) async {
    _speed = _toSpeed(rate);
  }

  @override
  Future<void> setPitch(double pitch) async {
    _pitch = pitch;
  }

  @override
  Future<void> hold() => _player.keepAlive();

  @override
  Future<void> setVolume(double volume) {
    _baseVolume = volume;
    return _player.setVolume(volume);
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

class OfflineSpeaker extends ClipSpeaker {
  final OfflineVoice voice;
  final int sid;
  OfflineSpeaker(this.voice, {this.sid = 0});

  @override
  Future<(Uint8List, String)> makeClip(String text, double speed, double pitch, {TtsDelivery? delivery}) async {
    final pr = TtsProsody.approximating(delivery);
    final p = (pitch * pr.pitchFactor).clamp(0.6, 1.6);
    final effSpeed = (speed * pr.rateFactor).clamp(0.3, 3.0);
    final (samples, rate) = await OfflineVoiceManager.instance
        .synthesize(voice, text, sid: sid, speed: (effSpeed / p).clamp(0.3, 3.0));
    return (wavBytes(samples, (rate * p).round()), 'wav');
  }
}

/// 本機離線零樣本複刻聲音（ZipVoice）：完全不連網、不花錢
class ClonedOfflineSpeaker extends ClipSpeaker {
  final LocalClonedVoice clone;
  ClonedOfflineSpeaker(this.clone);

  @override
  int get maxPartLen => 45;

  @override
  Future<(Uint8List, String)> makeClip(String text, double speed, double pitch, {TtsDelivery? delivery}) async {
    final pr = TtsProsody.approximating(delivery);
    final p = (pitch * pr.pitchFactor).clamp(0.6, 1.6);
    final effSpeed = (speed * pr.rateFactor).clamp(0.5, 2.5);
    final (samples, rate) = await LocalVoiceCloneManager.instance
        .synthesize(clone, text, speed: (effSpeed / p).clamp(0.5, 2.5));
    return (wavBytes(samples, (rate * p).round()), 'wav');
  }
}

class AzureSpeaker extends ClipSpeaker {
  final String voice;
  AzureSpeaker(this.voice);

  @override
  bool get nativeEmotion => true;

  @override
  int get maxPartLen => 120;

  @override
  Future<(Uint8List, String)> makeClip(String text, double speed, double pitch, {TtsDelivery? delivery}) async =>
      (await AzureTts.synthesize(text, voice, speed: speed, pitch: pitch, delivery: delivery), 'mp3');
}

/// 匯入的朗讀引擎（Legado httpTTS）
class HttpTtsSpeaker extends ClipSpeaker {
  final String sourceId;
  HttpTtsSpeaker(this.sourceId);

  @override
  bool get nativeEmotion => true;

  @override
  int get maxPartLen => 120;

  @override
  Future<(Uint8List, String)> makeClip(String text, double speed, double pitch, {TtsDelivery? delivery}) async {
    final src = HttpTtsStore.instance.byId(sourceId);
    if (src == null) throw Exception('找不到這個朗讀引擎');
    return HttpTts.synthesize(src, text, speed, delivery: delivery);
  }
}

/// OpenAI 相容／小米 MiMo 雲端語音
class CloudSpeaker extends ClipSpeaker {
  final CloudTtsService service;
  final String voice;
  CloudSpeaker(this.service, this.voice);

  @override
  bool get nativeEmotion => true;

  @override
  int get maxPartLen => 200;

  @override
  Future<(Uint8List, String)> makeClip(String text, double speed, double pitch, {TtsDelivery? delivery}) =>
      CloudTts.synthesize(service, voice, text, speed: speed, delivery: delivery);
}

class EdgeSpeaker extends ClipSpeaker {
  final String voice;
  EdgeSpeaker(this.voice);

  @override
  int get maxPartLen => 120;

  @override
  Future<(Uint8List, String)> makeClip(String text, double speed, double pitch, {TtsDelivery? delivery}) async {
    final pr = TtsProsody.approximating(delivery);
    final effSpeed = (speed * pr.rateFactor).clamp(0.4, 2.5);
    final effPitch = (pitch * pr.pitchFactor).clamp(0.5, 1.5);
    return (await EdgeTts.synthesize(text, voice, speed: effSpeed, pitch: effPitch), 'mp3');
  }
}

/// 把正文切成朗讀用的小段，回傳 (在正文中的位置, 文字)；位置精確對應正文，用來高亮。
/// [splitComma] 為 true 時在逗號就切分（離線語音較快）；為 false 時按完整句號／問號／驚嘆號切分
/// （線上神經語音可自然停頓，避免每個逗號都重新連線與停頓）。
/// 太短的片段會併到下一段，避免唸起來一頓一頓。
List<(int, String)> sentenceRanges(
  String content, {
  int max = 120,
  int minLen = 4,
  bool splitComma = true,
}) {
  final raw = <(int, String)>[];
  final re = splitComma
      ? RegExp(r'[^。！？!?；;…，,\n]+[。！？!?；;…，,」』”"）)]*')
      : RegExp(r'[^。！？!?；;…\n]+[。！？!?；;…」』”"）)]*');
  final softBreak = splitComma ? RegExp(r'[、：:]') : RegExp(r'[，,、：:]');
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
      final c = window.lastIndexOf(softBreak);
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
