// 小說朗讀：整個 App 共用一個。離開閱讀頁也會繼續唸（書架等頁面有迷你播放器），
// 閱讀頁只負責顯示高亮與跟著翻頁。

import 'dart:async';
import 'dart:io';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';

import '../models/book.dart';
import '../services/android_controls.dart';
import '../services/chapter_loader.dart';
import '../services/debug_log.dart';
import '../services/para_comments.dart';
import '../services/reading_stats.dart';
import '../store.dart';
import 'ai_dialogue_cast.dart';
import 'pronunciation.dart';
import 'reader_speaker.dart';
import 'role_voices.dart';
import 'tts_delivery.dart';

class ReadAloud extends ChangeNotifier {
  ReadAloud._();
  static final instance = ReadAloud._();

  Book? book;
  List<BookChapter> chapters = const [];
  int ci = 0;
  String content = '';
  List<(int, String)> paras = const [];
  int index = 0;

  /// 有朗讀工作（播放中或暫停中）
  bool active = false;
  bool paused = false;

  /// 換章載入中
  bool loading = false;
  String? error;

  /// 最近一句開始的時間（偵測背景停住用）
  DateTime progressAt = DateTime.now();

  ReaderSpeaker? _tts;
  String? _voice;
  BackgroundAudioKeeper? _keeper;
  BackgroundAudioKeeper Function()? _keeperFactory;
  StreamSubscription<AudioInterruptionEvent>? _interruptSub;
  bool _interrupted = false;
  int _sinceSave = 0;
  int? _prefetchedChapter;

  /// 定時關閉
  DateTime? sleepAt;
  bool sleepAtChapterEnd = false;
  Timer? _sleepTimer;

  /// 開著的閱讀頁數量（沒有閱讀頁時，閱讀統計的工作階段由朗讀負責）
  int readersOpen = 0;

  bool isBook(Book b) => active && book?.bookUrl == b.bookUrl;

  /// 目前句子在正文中的範圍
  (int, int)? get highlight {
    if (!active || index >= paras.length) return null;
    final (o, t) = paras[index];
    return (o, o + t.length);
  }

  String get sentence => active && index < paras.length ? paras[index].$2 : '';
  String get chapterTitle => ci < chapters.length ? chapters[ci].title : '';

  /// 估算本章剩餘朗讀分鐘數（中文常速約 260 字／分鐘 × 語速倍率）
  int get remainingMinutes {
    if (!active || paras.isEmpty || index >= paras.length) return 0;
    var chars = 0;
    for (var i = index; i < paras.length; i++) {
      chars += paras[i].$2.length;
    }
    final mult = (AppStore.instance.getD('ttsRate') / 0.5).clamp(0.5, 3.0);
    final mins = (chars / (260.0 * mult)).ceil();
    return mins < 1 ? 1 : mins;
  }

  /// 目前這句的說話角色名（旁白為 null）與情緒表演指示
  String? currentSpeaker;
  TtsDelivery? currentDelivery;

  /// 這一段解析出的（聲音 ID, 角色名, 表演指示）
  ({String? voice, String? speaker, TtsDelivery? delivery}) _segmentOf(String text, (int, String) r) {
    final b = book;
    if (b == null) return (voice: null, speaker: null, delivery: null);
    return RoleCast.resolveSegment(b.bookUrl, text, r.$1, r.$1 + r.$2.length);
  }

  /// 啟動或換章時若開啟「AI 角色分析」，背景分析本章（快取命中時零耗時）
  void _triggerAiAnalyze(Book b, int chapterIdx, String text, {String? prevText}) {
    if (!RoleCast.enabled || !AiDialogueCastService.enabled || !AiDialogueCastService.isConfigured) return;
    if (AiDialogueCastService.instance.cachedChapter(b.bookUrl, text) != null) return;
    AiDialogueCastService.instance
        .analyzeChapter(bookUrl: b.bookUrl, chapterIndex: chapterIdx, content: text, prevChapterContent: prevText)
        .then((_) {
      if (active && book?.bookUrl == b.bookUrl && ci == chapterIdx) notifyListeners();
    }).catchError((Object e) {
      DebugLog.add('AI說書', '背景分析略過：$e');
    });
  }

  static bool get _online {
    final id = AppStore.instance.getS('ttsVoice');
    return id.startsWith('edge:') || id.startsWith('azure:') || id.startsWith('http:') || id.startsWith('openai:') || id.startsWith('mimo:');
  }

  /// 線上神經語音（Edge／Azure）按整句切，離線與系統語音到逗號就切
  static List<(int, String)> split(String text) {
    final masked = ParaComments.maskForTts(text);
    var ranges = sentenceRanges(masked, minLen: _online ? 12 : 4, splitComma: !_online)
        .where((r) => !r.$2.trimLeft().startsWith('<img'))
        .toList();
    // 多角色朗讀：在對話邊界切開，每一段只用一個聲音
    if (RoleCast.enabled) ranges = DialogueScript.splitAtDialogue(text, ranges);
    return ranges;
  }

  // ───────────────────────── 控制 ─────────────────────────

  /// 從 [chapter] 的第 [from] 個字開始唸
  Future<void> start(Book b, List<BookChapter> chs, int chapter, String text, int from) async {
    if (active) await _tts?.stop();
    book = b;
    chapters = chs;
    ci = chapter;
    content = text;
    paras = split(text);
    index = paras.indexWhere((p) => p.$1 + p.$2.length > from);
    if (index < 0) index = 0;
    active = true;
    paused = false;
    error = null;
    _interrupted = false;
    _prefetchedChapter = null;
    await _ensureEngine();
    await _activate();
    _listenInterruptions();
    ReadingStats.instance.setPlaying(true);
    _triggerAiAnalyze(b, chapter, text);
    notifyListeners();
    _speakCurrent();
  }

  Future<void> pause() async {
    if (!active || paused) return;
    paused = true;
    await AndroidControls.playback(this, null);
    await _tts?.stop();
    await _keeper?.stop();
    ReadingStats.instance.setPlaying(false);
    _save();
    notifyListeners();
  }

  Future<void> resume() async {
    if (!active || !paused) return;
    paused = false;
    _interrupted = false;
    await _ensureEngine();
    await _activate();
    ReadingStats.instance.setPlaying(true);
    notifyListeners();
    _speakCurrent();
  }

  Future<void> toggle() => paused ? resume() : pause();

  Future<void> stop() async {
    if (!active) return;
    _save();
    active = false;
    paused = false;
    currentSpeaker = null;
    currentDelivery = null;
    _interrupted = false;
    _prefetchedChapter = null;
    loading = false;
    cancelSleep(notify: false);
    await AndroidControls.playback(this, null);
    await _tts?.stop();
    await _keeper?.stop();
    ReadingStats.instance.setPlaying(false);
    if (readersOpen == 0) ReadingStats.instance.stop();
    notifyListeners();
  }

  /// 跳到某一章從頭唸
  Future<void> jumpChapter(int i) async {
    if (!active || i < 0 || i >= chapters.length) return;
    await _tts?.stop();
    await _loadChapter(i);
    if (paused) {
      notifyListeners();
      return;
    }
    _speakCurrent();
  }

  /// 本章從第 [offset] 個字重新唸
  Future<void> restartAt(int offset) async {
    if (!active) return;
    await _tts?.stop();
    index = paras.indexWhere((p) => p.$1 + p.$2.length > offset);
    if (index < 0) index = 0;
    paused = false;
    await _activate();
    notifyListeners();
    _speakCurrent();
  }

  /// 換了聲音或語速等設定：從目前這句重新唸
  Future<void> refreshEngine() async {
    if (!active) return;
    await _tts?.stop();
    final want = _engineKey;
    if (_voice != want) {
      _tts?.dispose();
      _tts = null;
      // 線上／離線的斷句方式不同，換聲音時重新切句並保持位置
      final off = index < paras.length ? paras[index].$1 : 0;
      paras = split(content);
      index = paras.indexWhere((p) => p.$1 + p.$2.length > off);
      if (index < 0) index = 0;
    }
    await _ensureEngine();
    if (!paused) _speakCurrent();
    notifyListeners();
  }

  Future<void> applyRate() async {
    await _tts?.setRate(AppStore.instance.getD('ttsRate'));
    await _tts?.setPitch(AppStore.instance.getD('ttsPitch'));
    await _tts?.setVolume(AppStore.instance.getD('ttsVolume'));
    if (active && !paused) {
      await _tts?.stop();
      _speakCurrent();
    }
  }

  // ───────────────────────── 定時 ─────────────────────────

  void setSleep(Duration? d, {bool chapterEnd = false}) {
    _sleepTimer?.cancel();
    sleepAtChapterEnd = chapterEnd;
    sleepAt = d == null ? null : DateTime.now().add(d);
    if (d != null) {
      _sleepTimer = Timer(d, () {
        DebugLog.add('朗讀', '定時到了，停止朗讀');
        sleepAt = null;
        pause();
      });
    }
    notifyListeners();
  }

  void cancelSleep({bool notify = true}) {
    _sleepTimer?.cancel();
    sleepAt = null;
    sleepAtChapterEnd = false;
    if (notify) notifyListeners();
  }

  // ───────────────────────── 內部 ─────────────────────────

  static String get _engineKey =>
      '${AppStore.instance.getS('ttsVoice')}|${AppStore.instance.getB('ttsRoleMode')}';

  Future<void> _ensureEngine() async {
    final want = _engineKey;
    if (_tts != null && _voice != want) {
      _tts!.dispose();
      _tts = null;
    }
    if (_tts != null) return;
    _voice = want;
    final t = ReaderSpeaker.create()
      ..onDone = _next
      ..onError = (e) {
        error = '$e';
        DebugLog.add('朗讀', '失敗：$e');
        pause();
      };
    await t.setRate(AppStore.instance.getD('ttsRate'));
    await t.setVolume(AppStore.instance.getD('ttsVolume'));
    await t.setPitch(AppStore.instance.getD('ttsPitch'));
    _tts = t;
  }

  Future<void> applyAudioMix() async {
    if (!active) return;
    await _activate();
    await _tts?.applyAudioSession();
  }

  Future<void> _activate() async {
    if (Platform.isAndroid && active && !paused) {
      await AndroidControls.playback(this, pause);
    }
    try {
      final s = await AudioSession.instance;
      final mix = AppStore.instance.getB('ttsMixWithOthers');
      if (mix) {
        await s.configure(AudioSessionConfiguration(
          avAudioSessionCategory: AVAudioSessionCategory.playback,
          avAudioSessionCategoryOptions: AVAudioSessionCategoryOptions.mixWithOthers |
              AVAudioSessionCategoryOptions.allowBluetoothA2dp |
              AVAudioSessionCategoryOptions.allowAirPlay,
          avAudioSessionMode: AVAudioSessionMode.spokenAudio,
          androidAudioAttributes: const AndroidAudioAttributes(
            contentType: AndroidAudioContentType.speech,
            usage: AndroidAudioUsage.media,
          ),
          androidAudioFocusGainType: AndroidAudioFocusGainType.gainTransientMayDuck,
        ));
      } else {
        await s.configure(const AudioSessionConfiguration.speech());
      }
      final ok = await s.setActive(true);
      DebugLog.add('session', '${ok ? '已啟用' : '啟用被拒絕'}${mix ? '（混音）' : ''}');
    } catch (e) {
      DebugLog.add('session', '啟用失敗：$e');
    }
    if (Platform.isAndroid) return;
    // 換了建立方式（測試會替換）就重建
    if (_keeper == null || _keeperFactory != BackgroundAudioKeeper.create) {
      _keeper?.dispose();
      _keeperFactory = BackgroundAudioKeeper.create;
      _keeper = BackgroundAudioKeeper.create();
    }
    await _keeper!.start();
  }

  void _listenInterruptions() {
    if (_interruptSub != null) return;
    AudioSession.instance.then((s) {
      _interruptSub ??= s.interruptionEventStream.listen(_onInterruption);
    }).catchError((_) {});
  }

  Future<void> _onInterruption(AudioInterruptionEvent e) async {
    // 混音模式下允許與其他音樂 App 同時播放，不因其他音訊來源而暫停
    if (AppStore.instance.getB('ttsMixWithOthers')) return;
    if (e.begin) {
      if ((e.type == AudioInterruptionType.pause || e.type == AudioInterruptionType.unknown) && active && !paused) {
        DebugLog.add('朗讀', '音訊中斷，暫停朗讀（${e.type.name}）');
        await pause();
        _interrupted = true;
      }
    } else {
      final resumeIt = _interrupted && active && paused && e.type == AudioInterruptionType.pause;
      _interrupted = false;
      if (resumeIt) {
        DebugLog.add('朗讀', '音訊中斷結束，恢復朗讀');
        await resume();
      }
    }
  }

  void _next() {
    if (!active || paused) return;
    index++;
    // 逐句模式：唸完一句就暫停，等使用者點一下播放再唸下一句
    if (AppStore.instance.getB('ttsSentenceMode') && index < paras.length) {
      pause();
      return;
    }
    _speakCurrent();
  }

  /// 測試用：模擬這句唸完
  void debugNext() => _next();

  Future<void> _loadChapter(int i) async {
    loading = true;
    notifyListeners();
    try {
      final b = book!;
      final prevText = content;
      final text = await ChapterLoader.load(b, chapters, i);
      if (!active) return;
      ci = i;
      content = text;
      paras = split(text);
      index = 0;
      error = null;
      _triggerAiAnalyze(b, i, text, prevText: prevText);
    } catch (e) {
      error = '$e';
      DebugLog.add('朗讀', '換章失敗：$e');
      rethrow;
    } finally {
      loading = false;
      _save();
      notifyListeners();
    }
  }

  Future<void> _speakCurrent() async {
    if (!active || paused) return;
    if (index >= paras.length) {
      if (sleepAtChapterEnd) {
        DebugLog.add('朗讀', '本章結束，定時停止');
        sleepAtChapterEnd = false;
        await pause();
        return;
      }
      if (ci + 1 >= chapters.length) {
        await stop();
        return;
      }
      ReadingStats.instance.chapter();
      _tts?.hold().ignore();
      try {
        await _loadChapter(ci + 1);
      } catch (_) {
        await pause();
        return;
      }
      if (!active || paused) return;
      if (paras.isEmpty) {
        index = 0;
        return _speakCurrent();
      }
    }
    final text = paras[index].$2;
    final seg = _segmentOf(content, paras[index]);
    currentSpeaker = seg.speaker;
    currentDelivery = seg.delivery;
    progressAt = DateTime.now();
    DebugLog.add('朗讀', '第 ${ci + 1} 章 第 ${index + 1}/${paras.length} 句${seg.speaker != null ? ' [${seg.speaker}]' : ''}');
    notifyListeners();
    if (++_sinceSave >= 8) _save();
    await _tts?.speakAs(seg.voice, Pronunciation.apply(text), delivery: seg.delivery);
    for (var k = 1; k <= 3 && index + k < paras.length; k++) {
      final nextSeg = _segmentOf(content, paras[index + k]);
      _tts?.prepareAs(nextSeg.voice, Pronunciation.apply(paras[index + k].$2), delivery: nextSeg.delivery);
    }
    // 快唸完這章時先把下一章抓下來，並預先分析 AI 角色與合成下一章前兩句，換章時也幾乎無停頓
    final nextCi = ci + 1;
    if (index + 4 >= paras.length && nextCi < chapters.length && _prefetchedChapter != nextCi) {
      _prefetchedChapter = nextCi;
      final b = book!;
      final curText = content;
      ChapterLoader.load(b, chapters, nextCi).then((nextText) {
        if (!active || paused || book?.bookUrl != b.bookUrl || ci != nextCi - 1) return;
        _triggerAiAnalyze(b, nextCi, nextText, prevText: curText);
        final nextParas = split(nextText);
        for (var k = 0; k < 2 && k < nextParas.length; k++) {
          final ns = _segmentOf(nextText, nextParas[k]);
          _tts?.prepareAs(ns.voice, Pronunciation.apply(nextParas[k].$2), delivery: ns.delivery);
        }
      }, onError: (_) {
        if (_prefetchedChapter == nextCi) _prefetchedChapter = null;
      });
    }
  }

  void _save() {
    _sinceSave = 0;
    final b = book;
    if (b == null || chapters.isEmpty) return;
    b.durChapterIndex = ci;
    b.durChapterTitle = chapterTitle;
    if (index < paras.length) b.durChapterPos = paras[index].$1;
    b.totalChapters = chapters.length;
    AppStore.instance.saveProgress(b);
  }
}
