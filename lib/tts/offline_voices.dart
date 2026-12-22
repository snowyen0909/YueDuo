// 離線語音（Sherpa-ONNX）：匯入語音模型、在背景 isolate 合成。
//
// 支援的模型（sherpa-onnx 的 tts-models）：VITS（含 MeloTTS、icefall、Piper 中文）、
// Kokoro、Matcha（需連同聲碼器一起匯入）。也能讀 MultiTTS 語音包裡 voice/sherpa/ 的模型。

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import '../engine/analyze_url.dart';
import '../engine/kv_store.dart';

/// 推薦的模型（sherpa-onnx 官方發佈，可在 App 內直接下載）
class RecommendedVoice {
  final String id, name, desc, url;
  final int mb;
  const RecommendedVoice(this.id, this.name, this.desc, this.mb)
      : url = 'https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/$id.tar.bz2';
}

const recommendedVoices = [
  RecommendedVoice('vits-icefall-zh-aishell3', 'AISHELL-3 中文', '174 種聲音，檔案最小（音質普通）', 32),
  RecommendedVoice('sherpa-onnx-vits-zh-ll', '中文 5 人', '5 種中文聲音', 119),
  RecommendedVoice('vits-melo-tts-zh_en', 'MeloTTS 中英', '中英文混合，音質好', 167),
  RecommendedVoice('kokoro-int8-multi-lang-v1_1', 'Kokoro 多語', '103 種中英文聲音，音質最好', 147),
];

class OfflineVoice {
  final String id;
  String name;
  final String kind; // vits / kokoro / matcha
  final String dir;
  final Map<String, String> files; // model, tokens, lexicon, voices, vocoder, ruleFsts, ruleFars
  int numSpeakers;
  int sampleRate;

  OfflineVoice({
    required this.id,
    required this.name,
    required this.kind,
    required this.dir,
    required this.files,
    this.numSpeakers = 1,
    this.sampleRate = 0,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'kind': kind,
        'dir': dir,
        'files': files,
        'numSpeakers': numSpeakers,
        'sampleRate': sampleRate,
      };

  static OfflineVoice fromJson(Map j) => OfflineVoice(
        id: '${j['id']}',
        name: '${j['name']}',
        kind: '${j['kind']}',
        dir: '${j['dir']}',
        files: Map<String, String>.from(j['files'] as Map),
        numSpeakers: (j['numSpeakers'] as num?)?.toInt() ?? 1,
        sampleRate: (j['sampleRate'] as num?)?.toInt() ?? 0,
      );

  String get kindLabel => switch (kind) { 'kokoro' => 'Kokoro', 'matcha' => 'Matcha', 'zipvoice' => 'ZipVoice 複刻', _ => 'VITS' };
}

/// 從解壓後的資料夾判斷模型類型與檔案。找不到可用模型時丟出說明錯誤。
OfflineVoice detectVoice(String root, {String? id, String? name}) {
  // 找含 tokens.txt 的資料夾（最淺的那個）
  final candidates = Directory(root)
      .listSync(recursive: true, followLinks: false)
      .whereType<File>()
      .where((f) => f.uri.pathSegments.last == 'tokens.txt')
      .toList()
    ..sort((a, b) => a.uri.pathSegments.length - b.uri.pathSegments.length);
  if (candidates.isEmpty) throw Exception('找不到 tokens.txt，這不是 Sherpa-ONNX 的語音模型');
  final dir = candidates.first.parent;
  final all = dir.listSync().whereType<File>().toList();
  String? named(bool Function(String n) test) {
    for (final f in all) {
      if (test(f.uri.pathSegments.last.toLowerCase())) return f.path;
    }
    return null;
  }

  final onnx = all.where((f) => f.path.toLowerCase().endsWith('.onnx')).toList()
    ..sort((a, b) => b.lengthSync() - a.lengthSync());
  if (onnx.isEmpty) throw Exception('找不到 .onnx 模型檔');
  final lexicons = all.where((f) {
    final n = f.uri.pathSegments.last.toLowerCase();
    return n.startsWith('lexicon') && n.endsWith('.txt');
  }).map((f) => f.path).toList()
    ..sort();
  final fsts = all.where((f) => f.path.endsWith('.fst')).map((f) => f.path).toList()..sort();
  final fars = all.where((f) => f.path.endsWith('.far')).map((f) => f.path).toList()..sort();
  final hasEspeak = Directory('${dir.path}/espeak-ng-data').existsSync();
  if (lexicons.isEmpty && hasEspeak) {
    throw Exception('這個模型要用 espeak-ng 轉換發音（例如 Piper 英文模型），目前的離線引擎不支援；請改用有 lexicon.txt 的模型');
  }

  final voices = named((n) => n == 'voices.bin');
  final zipEnc = onnx.where((f) => f.uri.pathSegments.last.toLowerCase().contains('encoder')).firstOrNull;
  final zipDec = onnx.where((f) => f.uri.pathSegments.last.toLowerCase().contains('decoder')).firstOrNull;
  final vocoder = onnx.where((f) {
    final n = f.uri.pathSegments.last.toLowerCase();
    return n.contains('vocos') || n.contains('hifigan') || n.contains('vocoder');
  }).firstOrNull;

  String kind;
  final files = <String, String>{'tokens': candidates.first.path};
  if (voices != null) {
    kind = 'kokoro';
    files['model'] = named((n) => n == 'model.onnx') ?? onnx.first.path;
    files['voices'] = voices;
  } else if (zipEnc != null && zipDec != null && vocoder != null) {
    kind = 'zipvoice';
    files['encoder'] = zipEnc.path;
    files['decoder'] = zipDec.path;
    files['vocoder'] = vocoder.path;
    files['model'] = zipDec.path;
  } else {
    final isMatcha = onnx.any((f) => f.path.toLowerCase().contains('matcha')) || vocoder != null;
    if (isMatcha) {
      if (vocoder == null) throw Exception('Matcha 模型還需要聲碼器（例如 vocos-22khz-univ.onnx），請放進同一個資料夾再匯入');
      kind = 'matcha';
      files['vocoder'] = vocoder.path;
      files['model'] = onnx.firstWhere((f) => f != vocoder).path;
    } else {
      kind = 'vits';
      files['model'] = onnx.first.path;
    }
  }
  if (lexicons.isNotEmpty) files['lexicon'] = lexicons.join(',');
  if (fsts.isNotEmpty) files['ruleFsts'] = fsts.join(',');
  if (fars.isNotEmpty) files['ruleFars'] = fars.join(',');
  // 存相對路徑，App 更新後資料夾位置變了也能用
  final rel = files.map((k, v) => MapEntry(k, v.split(',')
      .map((p) => p.substring(root.length + 1).replaceAll(Platform.pathSeparator, '/')).join(',')));
  final base = Directory(root).uri.pathSegments.lastWhere((part) => part.isNotEmpty);
  return OfflineVoice(id: id ?? base, name: name ?? dir.uri.pathSegments.where((s) => s.isNotEmpty).last, kind: kind, dir: root, files: rel);
}

/// 給 sherpa 的設定（絕對路徑）；[folder] 是這個聲音的資料夾
Map<String, Object> _configOf(OfflineVoice v, String folder) {
  String abs(String? rel) => rel == null ? '' : rel.split(',').map((p) => '$folder/$p').join(',');
  return {
    'kind': v.kind,
    'model': abs(v.files['model']),
    'encoder': abs(v.files['encoder']),
    'decoder': abs(v.files['decoder']),
    'tokens': abs(v.files['tokens']),
    'lexicon': abs(v.files['lexicon']),
    'voices': abs(v.files['voices']),
    'vocoder': abs(v.files['vocoder']),
    'ruleFsts': abs(v.files['ruleFsts']),
    'ruleFars': abs(v.files['ruleFars']),
  };
}

// ───────────────────────── 背景合成 isolate ─────────────────────────

class SherpaWorker {
  /// 測試時指定原生程式庫資料夾；App 裡為 null（iOS 由系統載入）
  static String? libPath;

  static final instance = SherpaWorker._();
  SherpaWorker._();

  SendPort? _send;
  Future<void>? _starting;
  final _pending = <int, Completer<Map>>{};
  int _next = 0;
  String? _loaded;

  Future<void> _start() => _starting ??= () async {
        final rp = ReceivePort();
        final ready = Completer<SendPort>();
        rp.listen((msg) {
          if (msg is SendPort) {
            ready.complete(msg);
          } else if (msg is Map) {
            _pending.remove(msg['id'])?.complete(msg);
          }
        });
        await Isolate.spawn(_main, [rp.sendPort, libPath]);
        _send = await ready.future;
      }();

  Future<Map> _call(Map msg) async {
    if (Platform.isAndroid) {
      // 原生序列佇列使用靜態連結的 Sherpa，與漫畫 OCR 的 ONNX Runtime 隔離。
      const channel = MethodChannel('yueduo/offline_tts');
      final result = await channel.invokeMapMethod<String, dynamic>(msg['op'] as String, msg);
      if (result == null) throw Exception('無法取得離線語音結果');
      return result;
    }
    await _start();
    final id = _next++;
    final c = Completer<Map>();
    _pending[id] = c;
    _send!.send({...msg, 'id': id});
    final r = await c.future;
    if (r['error'] != null) throw Exception(r['error']);
    return r;
  }

  /// 載入模型（[folder] 是這個聲音的資料夾），回傳 (說話人數, 取樣率)
  Future<(int, int)> load(OfflineVoice v, String folder) async {
    _loaded = null;
    final r = await _call({'op': 'load', 'cfg': _configOf(v, folder)});
    _loaded = folder;
    return ((r['speakers'] as int?) ?? 1, (r['sampleRate'] as int?) ?? 0);
  }

  bool isLoaded(String key) => _loaded == key;

  /// 合成，回傳 (樣本, 取樣率)
  Future<(Float32List, int)> generate(String text, {int sid = 0, double speed = 1.0}) async {
    final r = await _call({'op': 'gen', 'text': text, 'sid': sid, 'speed': speed});
    final data = r['samples'];
    final samples = data is Float32List ? data : (data as TransferableTypedData).materialize().asFloat32List();
    return (samples, r['sampleRate'] as int);
  }

  /// 零樣本離線聲音複刻合成（ZipVoice）：帶入參考音檔路徑與參考文本
  Future<(Float32List, int)> generateCloned(
    String text, {
    required String refAudioPath,
    required String refText,
    double speed = 1.0,
    int numSteps = 4,
  }) async {
    final r = await _call({
      'op': 'gen_clone',
      'text': text,
      'refAudioPath': refAudioPath,
      'refText': refText,
      'speed': speed,
      'numSteps': numSteps,
    });
    final data = r['samples'];
    final samples = data is Float32List ? data : (data as TransferableTypedData).materialize().asFloat32List();
    return (samples, r['sampleRate'] as int);
  }

  /// iPhone 有 6 核心，用 4 執行緒合成比較快
  static final int _threads = (Platform.numberOfProcessors - 1).clamp(1, 4);

  static void _main(List args) {
    final out = args[0] as SendPort;
    final lib = args[1] as String?;
    final rp = ReceivePort();
    out.send(rp.sendPort);
    sherpa.OfflineTts? tts;
    final refCache = <String, sherpa.WaveData>{};
    var inited = false;
    rp.listen((msg) {
      final m = msg as Map;
      final id = m['id'];
      try {
        if (!inited) {
          sherpa.initBindings(lib);
          inited = true;
        }
        if (m['op'] == 'load') {
          tts?.free();
          tts = null;
          refCache.clear();
          final c = Map<String, Object>.from(m['cfg'] as Map);
          String s(String k) => '${c[k] ?? ''}';
          final model = switch (s('kind')) {
            'kokoro' => sherpa.OfflineTtsModelConfig(
                kokoro: sherpa.OfflineTtsKokoroModelConfig(
                  model: s('model'),
                  voices: s('voices'),
                  tokens: s('tokens'),
                  lexicon: s('lexicon'),
                ),
                numThreads: _threads,
              ),
            'zipvoice' => sherpa.OfflineTtsModelConfig(
                zipvoice: sherpa.OfflineTtsZipVoiceModelConfig(
                  tokens: s('tokens'),
                  encoder: s('encoder'),
                  decoder: s('decoder'),
                  vocoder: s('vocoder'),
                  lexicon: s('lexicon'),
                ),
                numThreads: _threads,
              ),
            'matcha' => sherpa.OfflineTtsModelConfig(
                matcha: sherpa.OfflineTtsMatchaModelConfig(
                  acousticModel: s('model'),
                  vocoder: s('vocoder'),
                  tokens: s('tokens'),
                  lexicon: s('lexicon'),
                ),
                numThreads: _threads,
              ),
            _ => sherpa.OfflineTtsModelConfig(
                vits: sherpa.OfflineTtsVitsModelConfig(model: s('model'), tokens: s('tokens'), lexicon: s('lexicon')),
                numThreads: _threads,
              ),
          };
          final t = sherpa.OfflineTts(sherpa.OfflineTtsConfig(model: model, ruleFsts: s('ruleFsts'), ruleFars: s('ruleFars')));
          if (t.ptr.address == 0) throw Exception('模型載入失敗，檔案可能不完整或格式不支援');
          tts = t;
          out.send({'id': id, 'speakers': t.numSpeakers, 'sampleRate': t.sampleRate});
        } else if (m['op'] == 'gen') {
          final t = tts;
          if (t == null) throw Exception('還沒有載入語音模型');
          final a = t.generate(text: m['text'] as String, sid: m['sid'] as int, speed: (m['speed'] as num).toDouble());
          out.send({
            'id': id,
            'samples': TransferableTypedData.fromList([a.samples]),
            'sampleRate': a.sampleRate,
          });
        } else if (m['op'] == 'gen_clone') {
          final t = tts;
          if (t == null) throw Exception('還沒有載入離線聲音複刻模型');
          final refPath = m['refAudioPath'] as String;
          var wave = refCache[refPath];
          if (wave == null) {
            wave = sherpa.readWave(refPath);
            if (wave.samples.isEmpty || wave.sampleRate <= 0) {
              throw Exception('參考錄音檔無法讀取，請重新錄製或匯入');
            }
            if (refCache.length >= 6) refCache.remove(refCache.keys.first);
            refCache[refPath] = wave;
          }
          final a = t.generateWithConfig(
            text: m['text'] as String,
            config: sherpa.OfflineTtsGenerationConfig(
              speed: (m['speed'] as num).toDouble(),
              numSteps: (m['numSteps'] as num?)?.toInt() ?? 4,
              referenceAudio: wave.samples,
              referenceSampleRate: wave.sampleRate,
              referenceText: m['refText'] as String,
            ),
          );
          if (a.samples.isEmpty || a.sampleRate <= 0) {
            throw Exception('離線聲音複刻合成失敗');
          }
          out.send({
            'id': id,
            'samples': TransferableTypedData.fromList([a.samples]),
            'sampleRate': a.sampleRate,
          });
        }
      } catch (e) {
        out.send({'id': id, 'error': '$e'});
      }
    });
  }
}

/// 樣本轉 16-bit PCM WAV
Uint8List wavBytes(Float32List samples, int sampleRate) {
  final n = samples.length;
  final b = ByteData(44 + n * 2);
  void str(int o, String s) {
    for (var i = 0; i < s.length; i++) {
      b.setUint8(o + i, s.codeUnitAt(i));
    }
  }

  str(0, 'RIFF');
  b.setUint32(4, 36 + n * 2, Endian.little);
  str(8, 'WAVE');
  str(12, 'fmt ');
  b.setUint32(16, 16, Endian.little);
  b.setUint16(20, 1, Endian.little);
  b.setUint16(22, 1, Endian.little);
  b.setUint32(24, sampleRate, Endian.little);
  b.setUint32(28, sampleRate * 2, Endian.little);
  b.setUint16(32, 2, Endian.little);
  b.setUint16(34, 16, Endian.little);
  str(36, 'data');
  b.setUint32(40, n * 2, Endian.little);
  for (var i = 0; i < n; i++) {
    final v = (samples[i] * 32767).round().clamp(-32768, 32767);
    b.setInt16(44 + i * 2, v, Endian.little);
  }
  return b.buffer.asUint8List();
}

// ───────────────────────── 管理 ─────────────────────────

class OfflineVoiceManager extends ChangeNotifier {
  static final instance = OfflineVoiceManager._();
  OfflineVoiceManager._();

  static String? rootOverride;

  final voices = <OfflineVoice>[];
  bool _loaded = false;

  Future<String> root() async {
    final r = rootOverride ?? '${(await getApplicationSupportDirectory()).path}/tts_voices';
    await Directory(r).create(recursive: true);
    return r;
  }

  void load() {
    if (_loaded) return;
    _loaded = true;
    final raw = KvStore.instance.get('tts.voices');
    if (raw == null) return;
    try {
      voices.addAll((jsonDecode(raw) as List).whereType<Map>().map(OfflineVoice.fromJson));
    } catch (_) {}
  }

  void _save() {
    KvStore.instance.put('tts.voices', jsonEncode(voices.map((v) => v.toJson()).toList()));
    notifyListeners();
  }

  OfflineVoice? byId(String id) {
    load();
    for (final v in voices) {
      if (v.id == id) return v;
    }
    return null;
  }

  /// 匯入壓縮檔（.zip / .tar.bz2 / .tar.gz / .tar）
  Future<OfflineVoice> importArchive(String path, {String? displayName}) async {
    load();
    final r = await root();
    var base = path.split(RegExp(r'[/\\]')).last.replaceAll(RegExp(r'\.(zip|tar|tar\.bz2|tbz|tar\.gz|tgz|tar\.xz)$', caseSensitive: false), '');
    base = base.replaceAll(RegExp(r'[^\w\-.一-鿿]'), '_');
    var id = base.isEmpty ? 'voice' : base;
    var k = 2;
    while (byId(id) != null || Directory('$r/$id').existsSync()) {
      id = '${base}_${k++}';
    }
    final out = '$r/$id';
    try {
      await extractFileToDisk(path, out);
      final v = detectVoice(out, id: id, name: displayName);
      final (speakers, rate) = await SherpaWorker.instance.load(v, out);
      v
        ..numSpeakers = speakers
        ..sampleRate = rate;
      voices.add(v);
      _save();
      return v;
    } catch (e) {
      try {
        await Directory(out).delete(recursive: true);
      } catch (_) {}
      rethrow;
    }
  }

  /// 下載推薦模型並匯入；[progress] 回報 0~1
  Future<OfflineVoice> download(RecommendedVoice rv, {void Function(double)? progress}) async {
    final tmp = File('${(await getTemporaryDirectory()).path}/${rv.id}.tar.bz2');
    final req = http.Request('GET', Uri.parse(rv.url));
    final resp = await AnalyzeUrl.client.send(req);
    if (resp.statusCode != 200) throw Exception('下載失敗（HTTP ${resp.statusCode}）');
    final total = resp.contentLength ?? rv.mb * 1024 * 1024;
    final sink = tmp.openWrite();
    var got = 0;
    try {
      await for (final chunk in resp.stream) {
        sink.add(chunk);
        got += chunk.length;
        progress?.call((got / total).clamp(0, 1));
      }
    } finally {
      await sink.close();
    }
    try {
      return await importArchive(tmp.path, displayName: rv.name);
    } finally {
      try {
        await tmp.delete();
      } catch (_) {}
    }
  }

  Future<void> remove(OfflineVoice v) async {
    voices.removeWhere((e) => e.id == v.id);
    try {
      await Directory('${await root()}/${v.id}').delete(recursive: true);
    } catch (_) {}
    _save();
  }

  void rename(OfflineVoice v, String name) {
    v.name = name;
    _save();
  }

  /// 確保這個聲音已載入到合成器
  Future<void> ensureLoaded(OfflineVoice v) async {
    final folder = '${await root()}/${v.id}';
    if (SherpaWorker.instance.isLoaded(folder)) return;
    await SherpaWorker.instance.load(v, folder);
  }

  Future<(Float32List, int)> synthesize(OfflineVoice v, String text, {int sid = 0, double speed = 1.0}) async {
    await ensureLoaded(v);
    return SherpaWorker.instance.generate(text, sid: sid.clamp(0, v.numSpeakers - 1), speed: speed);
  }
}
