// 本機離線聲音複刻管理（基於 Sherpa-ONNX ZipVoice 中英蒸餾 INT8 模型，約 155 MB）：
// 錄 8–10 秒自己的聲音或匯入一段錄音，完全離線、不連網、不花錢，即可用於整本書朗讀與多角色配音。

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show ByteData, Endian;

import 'package:archive/archive_io.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../engine/analyze_url.dart';
import '../engine/kv_store.dart';
import 'offline_voices.dart';
import 'tts_delivery.dart';

/// 原生錄音與 24kHz Mono WAV 轉碼橋接（iOS 端見 ios_assets/VoiceCloneBridge.swift）
class VoiceCloneRecorder {
  static const _ch = MethodChannel('yueduo/voice_clone');

  static Future<bool> startRecording(String path) async {
    final ok = await _ch.invokeMethod<bool>('startRecording', {'path': path});
    return ok == true;
  }

  static Future<({bool recording, double level, int elapsedMs, int silentMs, bool hasSpeech})> pollMeter() async {
    final m = await _ch.invokeMapMethod<String, dynamic>('pollMeter') ?? const {};
    return (
      recording: m['recording'] == true,
      level: ((m['level'] as num?) ?? 0).toDouble().clamp(0.0, 1.0),
      elapsedMs: ((m['elapsedMs'] as num?) ?? 0).toInt(),
      silentMs: ((m['silentMs'] as num?) ?? 0).toInt(),
      hasSpeech: m['hasSpeech'] == true,
    );
  }

  static Future<({String path, int durationMs})> stopRecording() async {
    final m = await _ch.invokeMapMethod<String, dynamic>('stopRecording') ?? const {};
    return (
      path: '${m['path'] ?? ''}',
      durationMs: ((m['durationMs'] as num?) ?? 0).toInt(),
    );
  }

  // Android 的 Sherpa 讀取單聲道 PCM WAV，匯入時先驗證檔頭與取樣長度。
  static Future<int> wavDuration(File file) async {
    final stream = await file.open();
    try {
      final length = await stream.length();
      final head = await stream.read(12);
      if (head.length != 12 || ascii.decode(head.sublist(0, 4), allowInvalid: true) != 'RIFF' ||
          ascii.decode(head.sublist(8), allowInvalid: true) != 'WAVE') {
        throw const FormatException('請選擇 WAV 錄音');
      }
      var rate = 0;
      var pos = 12;
      while (pos + 8 <= length) {
        await stream.setPosition(pos);
        final chunk = await stream.read(8);
        final id = ascii.decode(chunk.sublist(0, 4), allowInvalid: true);
        final size = ByteData.sublistView(chunk).getUint32(4, Endian.little);
        if (pos + 8 + size > length) break;
        if (id == 'fmt ' && size >= 16) {
          final fmt = ByteData.sublistView(await stream.read(16));
          if (fmt.getUint16(0, Endian.little) != 1 || fmt.getUint16(2, Endian.little) != 1 ||
              fmt.getUint16(14, Endian.little) != 16) {
            throw const FormatException('請選擇單聲道、16 位元 PCM WAV 錄音');
          }
          rate = fmt.getUint32(4, Endian.little);
        } else if (id == 'data' && size > 0 && rate > 0 && rate <= 192000) {
          final ms = size * 500 ~/ rate;
          if (ms > 15000) throw const FormatException('請選擇 15 秒內的錄音');
          return ms;
        }
        pos += 8 + size + size % 2;
      }
      throw const FormatException('WAV 錄音資料不完整');
    } finally {
      await stream.close();
    }
  }

  static Future<({String path, int durationMs})> convertToWav(String inputPath, String outputPath) async {
    final m = await _ch.invokeMapMethod<String, dynamic>('convertToWav', {
      'inputPath': inputPath,
      'outputPath': outputPath,
    });
    return (
      path: '${m?['path'] ?? outputPath}',
      durationMs: ((m?['durationMs'] as num?) ?? 0).toInt(),
    );
  }
}

/// 單筆本機離線複刻的聲音（錄音檔只留在本機 ApplicationSupport/cloned_voices/）
class LocalClonedVoice {
  final String id;
  final String name;
  final String wavFile; // 相對於 cloned_voices/ 的檔名
  final String refText;
  final int durationMs;
  final TtsVoiceGender gender;
  final TtsVoiceAge age;
  final int createdAt;

  const LocalClonedVoice({
    required this.id,
    required this.name,
    required this.wavFile,
    required this.refText,
    this.durationMs = 0,
    this.gender = TtsVoiceGender.unknown,
    this.age = TtsVoiceAge.unknown,
    this.createdAt = 0,
  });

  String get voiceId => 'clone:$id';

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'wavFile': wavFile,
        'refText': refText,
        'durationMs': durationMs,
        'gender': gender.name,
        'age': age.name,
        'createdAt': createdAt,
      };

  factory LocalClonedVoice.fromJson(Map m) => LocalClonedVoice(
        id: '${m['id'] ?? ''}'.trim(),
        name: '${m['name'] ?? ''}'.trim(),
        wavFile: '${m['wavFile'] ?? ''}'.trim(),
        refText: '${m['refText'] ?? ''}'.trim(),
        durationMs: (m['durationMs'] as num?)?.toInt() ?? 0,
        gender: TtsVoiceGender.parse('${m['gender'] ?? ''}'),
        age: TtsVoiceAge.parse('${m['age'] ?? ''}'),
        createdAt: (m['createdAt'] as num?)?.toInt() ?? 0,
      );

  LocalClonedVoice copyWith({String? name, String? refText, TtsVoiceGender? gender, TtsVoiceAge? age}) =>
      LocalClonedVoice(
        id: id,
        name: name ?? this.name,
        wavFile: wavFile,
        refText: refText ?? this.refText,
        durationMs: durationMs,
        gender: gender ?? this.gender,
        age: age ?? this.age,
        createdAt: createdAt,
      );
}

/// Kokoro v1.1-zh 精選中文音色卡片資料（方便使用者直覺挑選，不必面對 103 個純數字 ID）
class KokoroVoicePreset {
  final int sid;
  final String name;
  final String subtitle; // 例如「男 · 青年 · 穩、清」
  final TtsVoiceGender gender;
  final TtsVoiceAge age;
  const KokoroVoicePreset(this.sid, this.name, this.subtitle, this.gender, this.age);
}

/// Edge 中文音色的風格描述（對應聲音選擇器顯示）
const edgeVoiceStyleLabels = <String, String>{
  'zh-CN-XiaoxiaoNeural': '曉曉・溫暖自然女聲',
  'zh-CN-YunxiNeural': '雲希・陽光清朗男聲',
  'zh-CN-YunjianNeural': '雲健・沉穩播講男聲',
  'zh-CN-XiaoyiNeural': '曉伊・靈動活潑女聲',
  'zh-CN-YunyangNeural': '雲揚・新聞播報男聲',
  'zh-CN-YunxiaNeural': '雲夏・少年清亮男聲',
  'zh-CN-liaoning-XiaobeiNeural': '曉北・東北風趣女聲',
  'zh-CN-shaanxi-XiaoniNeural': '曉妮・陝西溫婉女聲',
  'zh-TW-HsiaoChenNeural': '曉臻・台灣溫潤女聲',
  'zh-TW-HsiaoYuNeural': '曉雨・台灣清新女聲',
  'zh-TW-YunJheNeural': '雲哲・台灣沉穩男聲',
  'zh-HK-HiuMaanNeural': '曉曼・粵語自然女聲',
  'zh-HK-HiuGaaiNeural': '曉佳・粵語溫柔女聲',
  'zh-HK-WanLungNeural': '雲龍・粵語穩重男聲',
};

/// Kokoro v1.1-zh 內建中文音色精選（模型下載後即可離線切換）
const kokoroFeaturedVoices = <KokoroVoicePreset>[
  KokoroVoicePreset(95, '沉舟', '男 · 青年 · 穩、清', TtsVoiceGender.male, TtsVoiceAge.young),
  KokoroVoicePreset(96, '松風', '男 · 中年 · 厚、緩', TtsVoiceGender.male, TtsVoiceAge.adult),
  KokoroVoicePreset(97, '青崖', '男 · 青年 · 朗、澈', TtsVoiceGender.male, TtsVoiceAge.young),
  KokoroVoicePreset(98, '長亭', '男 · 老年 · 沉、厚', TtsVoiceGender.male, TtsVoiceAge.elder),
  KokoroVoicePreset(45, '清荷', '女 · 青年 · 甜、柔', TtsVoiceGender.female, TtsVoiceAge.young),
  KokoroVoicePreset(46, '靜姝', '女 · 中年 · 淨、雅', TtsVoiceGender.female, TtsVoiceAge.adult),
  KokoroVoicePreset(47, '慈雲', '女 · 老年 · 暖、緩', TtsVoiceGender.female, TtsVoiceAge.elder),
  KokoroVoicePreset(48, '銀杏', '女 · 老年 · 沙、穩', TtsVoiceGender.female, TtsVoiceAge.elder),
  KokoroVoicePreset(49, '晚晴', '女 · 青年 · 亮、輕', TtsVoiceGender.female, TtsVoiceAge.young),
  KokoroVoicePreset(50, '素秋', '女 · 中年 · 溫、靜', TtsVoiceGender.female, TtsVoiceAge.adult),
];

/// 本機離線聲音複刻管理器
class LocalVoiceCloneManager extends ChangeNotifier {
  LocalVoiceCloneManager._();
  static final instance = LocalVoiceCloneManager._();

  static const modelId = 'zipvoice-distill-int8-zh-en';
  static const modelMb = 155;
  static const _archiveUrl =
      'https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/sherpa-onnx-zipvoice-distill-int8-zh-en-emilia.tar.bz2';
  static const _vocoderUrl =
      'https://github.com/k2-fsa/sherpa-onnx/releases/download/vocoder-models/vocos_24khz.onnx';
  static const _kvKey = 'tts.localClones';

  /// 錄音提示範例句（約 8 秒，涵蓋中文四聲與常見韻母）
  static const samplePrompts = <String>[
    '今天早上下了一場小雨，我們沿著河邊慢慢走回家，一路上聊了許多往事。',
    '微風輕輕吹過窗前，桌上的茶還冒著熱氣，翻開書頁就像踏進另一個世界。',
    '夜色漸深，遠處的燈火一點一點亮起，安靜的街道只剩下輕輕的腳步聲。',
  ];

  @visibleForTesting
  static String? rootOverride;

  final clones = <LocalClonedVoice>[];
  bool _loaded = false;
  double? downloadProgress; // null＝未下載中

  Future<String> rootDir() async {
    final p = rootOverride ?? '${(await getApplicationSupportDirectory()).path}/cloned_voices';
    await Directory(p).create(recursive: true);
    return p;
  }

  void load() {
    if (_loaded) return;
    _loaded = true;
    final raw = KvStore.instance.get(_kvKey);
    if (raw == null || raw.isEmpty) return;
    try {
      clones
        ..clear()
        ..addAll((jsonDecode(raw) as List).whereType<Map>().map(LocalClonedVoice.fromJson).where((e) => e.id.isNotEmpty));
    } catch (_) {}
  }

  void _save() {
    KvStore.instance.put(_kvKey, jsonEncode([for (final c in clones) c.toJson()]));
    notifyListeners();
  }

  LocalClonedVoice? byId(String id) {
    load();
    for (final c in clones) {
      if (c.id == id) return c;
    }
    return null;
  }

  Future<String> wavPathOf(LocalClonedVoice c) async => '${await rootDir()}/${c.wavFile}';

  /// 離線聲音複刻引擎（ZipVoice）是否已下載就緒
  OfflineVoice? get engineVoice {
    OfflineVoiceManager.instance.load();
    for (final v in OfflineVoiceManager.instance.voices) {
      if (v.kind == 'zipvoice' || v.id == modelId) return v;
    }
    return null;
  }

  bool get isEngineReady => engineVoice != null;

  /// 檢查 Kokoro 離線自然語音是否已下載
  OfflineVoice? get kokoroVoice {
    OfflineVoiceManager.instance.load();
    for (final v in OfflineVoiceManager.instance.voices) {
      if (v.kind == 'kokoro') return v;
    }
    return null;
  }

  /// 一鍵下載 ZipVoice 中英離線複刻模型（104 MB）＋ 24kHz Vocos 聲碼器（51.6 MB）
  Future<OfflineVoice> downloadEngine({void Function(double progress, String stage)? onProgress}) async {
    final existing = engineVoice;
    if (existing != null) return existing;
    downloadProgress = 0.01;
    notifyListeners();
    final mgr = OfflineVoiceManager.instance;
    final baseRoot = await mgr.root();
    final outDir = '$baseRoot/$modelId';
    final tmpTar = File('${(await getTemporaryDirectory()).path}/$modelId.tar.bz2');
    try {
      Future<void> fetchTo(String url, File dest, double startP, double spanP, String stage, int fallbackBytes) async {
        onProgress?.call(startP, stage);
        final resp = await AnalyzeUrl.client.send(http.Request('GET', Uri.parse(url)));
        if (resp.statusCode != 200) throw Exception('下載失敗（HTTP ${resp.statusCode}）');
        final total = resp.contentLength ?? fallbackBytes;
        final sink = dest.openWrite();
        var got = 0;
        try {
          await for (final chunk in resp.stream) {
            sink.add(chunk);
            got += chunk.length;
            final p = (startP + (got / total).clamp(0.0, 1.0) * spanP).clamp(0.0, 0.99);
            downloadProgress = p;
            onProgress?.call(p, stage);
            notifyListeners();
          }
        } finally {
          await sink.close();
        }
      }

      if (await Directory(outDir).exists()) {
        await Directory(outDir).delete(recursive: true);
      }
      await Directory(outDir).create(recursive: true);

      // 1. 下載 ZipVoice INT8 模型包（佔進度 0..0.62）
      await fetchTo(_archiveUrl, tmpTar, 0.0, 0.62, '下載離線複刻模型（1/2）…', 104 * 1024 * 1024);

      // 2. 解壓縮（佔進度 0.62..0.72）
      downloadProgress = 0.65;
      onProgress?.call(0.65, '解壓縮模型…');
      notifyListeners();
      await extractFileToDisk(tmpTar.path, outDir);

      // 找 tokens.txt 所在的資料夾，把 vocos_24khz.onnx 放進去一起偵測
      final tokensFile = Directory(outDir)
          .listSync(recursive: true, followLinks: false)
          .whereType<File>()
          .where((f) => f.uri.pathSegments.last == 'tokens.txt')
          .firstOrNull;
      final modelSubDir = tokensFile?.parent.path ?? outDir;
      final vocoderFile = File('$modelSubDir/vocos_24khz.onnx');

      // 3. 下載 24kHz 聲碼器（佔進度 0.72..0.95）
      if (!await vocoderFile.exists()) {
        await fetchTo(_vocoderUrl, vocoderFile, 0.72, 0.23, '下載高音質聲碼器（2/2）…', 52 * 1024 * 1024);
      }

      // 4. 驗證與載入模型
      downloadProgress = 0.97;
      onProgress?.call(0.97, '驗證離線複刻引擎…');
      notifyListeners();
      final voice = detectVoice(outDir, id: modelId, name: '離線聲音複刻（ZipVoice）');
      final (speakers, rate) = await SherpaWorker.instance.load(voice, outDir);
      voice
        ..numSpeakers = speakers
        ..sampleRate = rate;
      mgr.load();
      mgr.voices.removeWhere((v) => v.id == modelId);
      mgr.voices.add(voice);
      KvStore.instance.put('tts.voices', jsonEncode(mgr.voices.map((v) => v.toJson()).toList()));
      mgr.notifyListeners();
      return voice;
    } catch (e) {
      try {
        if (await Directory(outDir).exists()) await Directory(outDir).delete(recursive: true);
      } catch (_) {}
      rethrow;
    } finally {
      downloadProgress = null;
      notifyListeners();
      try {
        if (await tmpTar.exists()) await tmpTar.delete();
      } catch (_) {}
    }
  }

  /// 註冊一筆新的複刻聲音（[wavSourcePath] 會複製至本機永久目錄）
  Future<LocalClonedVoice> addClone({
    required String name,
    required String wavSourcePath,
    required String refText,
    int durationMs = 0,
    TtsVoiceGender gender = TtsVoiceGender.unknown,
    TtsVoiceAge age = TtsVoiceAge.unknown,
  }) async {
    load();
    final id = 'c_${DateTime.now().millisecondsSinceEpoch}';
    final dir = await rootDir();
    final fileName = '$id.wav';
    final dest = File('$dir/$fileName');
    final src = File(wavSourcePath);
    if (src.path != dest.path) {
      await src.copy(dest.path);
    }
    final voice = LocalClonedVoice(
      id: id,
      name: name.trim().isEmpty ? '我的聲音 ${clones.length + 1}' : name.trim(),
      wavFile: fileName,
      refText: refText.trim(),
      durationMs: durationMs,
      gender: gender,
      age: age,
      createdAt: DateTime.now().millisecondsSinceEpoch,
    );
    clones.insert(0, voice);
    _save();
    return voice;
  }

  Future<void> updateClone(LocalClonedVoice updated) async {
    load();
    final i = clones.indexWhere((c) => c.id == updated.id);
    if (i < 0) return;
    clones[i] = updated;
    _save();
  }

  Future<void> removeClone(String id) async {
    load();
    final target = byId(id);
    if (target == null) return;
    clones.removeWhere((c) => c.id == id);
    try {
      final f = File(await wavPathOf(target));
      if (await f.exists()) await f.delete();
    } catch (_) {}
    _save();
  }

  /// 以已複刻的聲音離線合成一段文字
  Future<(Float32List, int)> synthesize(LocalClonedVoice clone, String text, {double speed = 1.0}) async {
    final engine = engineVoice;
    if (engine == null) {
      throw Exception('尚未下載「離線聲音複刻引擎（ZipVoice）」，請先到朗讀設定下載（約 $modelMb MB）');
    }
    final wav = await wavPathOf(clone);
    if (!await File(wav).exists()) {
      throw Exception('找不到「${clone.name}」的參考錄音檔，請重新錄製');
    }
    await OfflineVoiceManager.instance.ensureLoaded(engine);
    return SherpaWorker.instance.generateCloned(
      text,
      refAudioPath: wav,
      refText: clone.refText,
      speed: speed.clamp(0.6, 2.5),
      numSteps: 4,
    );
  }

  @visibleForTesting
  void resetForTest() {
    clones.clear();
    _loaded = false;
    downloadProgress = null;
  }
}
