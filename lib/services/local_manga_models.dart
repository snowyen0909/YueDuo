// 本機離線漫畫翻譯模型管理與推理引擎：
// 1. 離線漫畫 OCR 模型包（ONNX，可自選下載約 201 MB）：
//    - comic-text-detector.onnx（90 MB）：精準偵測日漫直排／橫排氣泡與白字黑底
//    - manga-ocr INT8 ONNX（111 MB）：專為日漫直排與振假名訓練的辨識模型
// 2. 本機離線翻譯小模型（GGUF，透過 llamadart 走 Apple Metal GPU 加速，可自選下載 378 MB～1.2 GB 或匯入自備 .gguf）：
//    - Qwen3 0.6B（Q4_K_M，約 378 MB，超輕量多語）
//    - 混元翻譯 HY-MT 1.8B（Q2_K 約 742 MB / Q4_K_M 約 1.08 GB）
//    - Sakura 1.5B（Q5_K_S，約 1.2 GB，日漫輕小說專精）

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';
import 'package:http/http.dart' as http;
import 'package:llamadart/llamadart.dart';
import 'package:path_provider/path_provider.dart';

import '../store.dart';
import 'chinese_convert.dart';
import 'debug_log.dart';

/// 模型套件中的單一檔案描述
class ModelFileSpec {
  final String fileName;
  final String url;
  final int approxBytes;
  const ModelFileSpec({required this.fileName, required this.url, required this.approxBytes});
}

/// 可自選下載的本機模型描述
class LocalModelSpec {
  final String id;
  final String name;
  final String kind; // 'ocr' | 'llm'
  final String family; // 'manga_ocr' | 'qwen3' | 'hymt' | 'sakura' | 'custom'
  final int approxMb;
  final List<ModelFileSpec> files;

  const LocalModelSpec({
    required this.id,
    required this.name,
    required this.kind,
    required this.family,
    required this.approxMb,
    required this.files,
  });
}

/// 離線漫畫 OCR 模型包（comic-text-detector + manga-ocr INT8，合計約 201 MB）
const mangaOcrModelPack = LocalModelSpec(
  id: 'manga_ocr_pack',
  name: '日漫離線 OCR 模型包',
  kind: 'ocr',
  family: 'manga_ocr',
  approxMb: 201,
  files: [
    ModelFileSpec(
      fileName: 'comic-text-detector.onnx',
      url: 'https://huggingface.co/mayocream/comic-text-detector-onnx/resolve/main/comic-text-detector.onnx',
      approxBytes: 94700000,
    ),
    ModelFileSpec(
      fileName: 'encoder_model_quantized.onnx',
      url: 'https://huggingface.co/onnx-community/manga-ocr-base-ONNX/resolve/main/onnx/encoder_model_quantized.onnx',
      approxBytes: 86900000,
    ),
    ModelFileSpec(
      fileName: 'decoder_model_quantized.onnx',
      url: 'https://huggingface.co/onnx-community/manga-ocr-base-ONNX/resolve/main/onnx/decoder_model_quantized.onnx',
      approxBytes: 29700000,
    ),
    ModelFileSpec(
      fileName: 'vocab.txt',
      url: 'https://huggingface.co/kha-white/manga-ocr-base/resolve/main/vocab.txt',
      approxBytes: 24000,
    ),
  ],
);

/// 可選下載的本機離線翻譯小模型清單（GGUF）
const localLlmModels = <LocalModelSpec>[
  LocalModelSpec(
    id: 'qwen3_0_6b',
    name: 'Qwen3 0.6B（輕量多語）',
    kind: 'llm',
    family: 'qwen3',
    approxMb: 378,
    files: [
      ModelFileSpec(
        fileName: 'Qwen3-0.6B-Q4_K_M.gguf',
        url: 'https://huggingface.co/unsloth/Qwen3-0.6B-GGUF/resolve/main/Qwen3-0.6B-Q4_K_M.gguf',
        approxBytes: 396700000,
      ),
    ],
  ),
  LocalModelSpec(
    id: 'hymt_1_8b_q2',
    name: '混元翻譯 1.8B（精簡）',
    kind: 'llm',
    family: 'hymt',
    approxMb: 742,
    files: [
      ModelFileSpec(
        fileName: 'HY-MT1.5-1.8B.Q2_K.gguf',
        url: 'https://huggingface.co/mradermacher/HY-MT1.5-1.8B-GGUF/resolve/main/HY-MT1.5-1.8B.Q2_K.gguf',
        approxBytes: 777500000,
      ),
    ],
  ),
  LocalModelSpec(
    id: 'hymt_1_8b_q4',
    name: '混元翻譯 1.8B（標準）',
    kind: 'llm',
    family: 'hymt',
    approxMb: 1081,
    files: [
      ModelFileSpec(
        fileName: 'HY-MT1.5-1.8B-Q4_K_M.gguf',
        url: 'https://huggingface.co/tencent/HY-MT1.5-1.8B-GGUF/resolve/main/HY-MT1.5-1.8B-Q4_K_M.gguf',
        approxBytes: 1133000000,
      ),
    ],
  ),
  LocalModelSpec(
    id: 'sakura_1_5b',
    name: 'Sakura 1.5B（日漫專精）',
    kind: 'llm',
    family: 'sakura',
    approxMb: 1201,
    files: [
      ModelFileSpec(
        fileName: 'sakura-1.5b-qwen2.5-v1.0-Q5KS.gguf',
        url: 'https://huggingface.co/shing3232/Sakura-1.5B-Qwen2.5-v1.0-GGUF-IMX/resolve/main/sakura-1.5b-qwen2.5-v1.0-Q5KS.gguf',
        approxBytes: 1259000000,
      ),
    ],
  ),
];

/// 解析 comic-text-detector YOLOv5 輸出張量（[1, N, C]，C >= 6）並執行 NMS，回傳標準化氣泡框（0..1）
List<({double x, double y, double w, double h, double conf, int cls})> parseComicDetections(
  List<num> flat,
  List<int> shape,
  int newW,
  int newH, {
  double confThresh = 0.35,
  double iouThresh = 0.35,
}) {
  if (shape.length < 2 || newW <= 0 || newH <= 0) return const [];
  final cols = shape.last;
  if (cols < 6) return const [];
  final rows = flat.length ~/ cols;
  final raw = <({double x, double y, double w, double h, double conf, int cls})>[];

  for (var r = 0; r < rows; r++) {
    final off = r * cols;
    final obj = flat[off + 4].toDouble();
    if (obj < confThresh) continue;
    var bestCls = 0;
    var bestClsScore = 0.0;
    for (var c = 5; c < cols; c++) {
      final s = flat[off + c].toDouble();
      if (s > bestClsScore) {
        bestClsScore = s;
        bestCls = c - 5;
      }
    }
    final conf = obj * bestClsScore;
    if (conf < confThresh) continue;

    final cx = flat[off].toDouble();
    final cy = flat[off + 1].toDouble();
    final bw = flat[off + 2].toDouble();
    final bh = flat[off + 3].toDouble();
    final x0 = ((cx - bw / 2) / newW).clamp(0.0, 1.0);
    final y0 = ((cy - bh / 2) / newH).clamp(0.0, 1.0);
    final x1 = ((cx + bw / 2) / newW).clamp(0.0, 1.0);
    final y1 = ((cy + bh / 2) / newH).clamp(0.0, 1.0);
    final nw = x1 - x0;
    final nh = y1 - y0;
    if (nw < 0.012 || nh < 0.012) continue;
    raw.add((x: x0, y: y0, w: nw, h: nh, conf: conf, cls: bestCls));
  }

  raw.sort((a, b) => b.conf.compareTo(a.conf));
  final kept = <({double x, double y, double w, double h, double conf, int cls})>[];
  for (final cand in raw) {
    var suppressed = false;
    for (final k in kept) {
      final ix0 = math.max(cand.x, k.x);
      final iy0 = math.max(cand.y, k.y);
      final ix1 = math.min(cand.x + cand.w, k.x + k.w);
      final iy1 = math.min(cand.y + cand.h, k.y + k.h);
      final iw = math.max(0.0, ix1 - ix0);
      final ih = math.max(0.0, iy1 - iy0);
      final inter = iw * ih;
      if (inter <= 0) continue;
      final areaA = cand.w * cand.h;
      final areaB = k.w * k.h;
      final iou = inter / (areaA + areaB - inter);
      final contain = inter / math.min(areaA, areaB);
      if (iou >= iouThresh || contain >= 0.78) {
        suppressed = true;
        break;
      }
    }
    if (!suppressed) kept.add(cand);
  }
  return kept;
}

/// 將 manga-ocr decoder 輸出的 token IDs 依 vocab.txt 還原為乾淨日文對白
String decodeMangaOcrTokens(List<int> ids, List<String> vocab) {
  final sb = StringBuffer();
  for (final id in ids) {
    if (id < 5 || id >= vocab.length) continue;
    final tok = vocab[id];
    if (tok.startsWith('[') && tok.endsWith(']')) continue;
    sb.write(tok.startsWith('##') ? tok.substring(2) : tok);
  }
  return sb
      .toString()
      .replaceAll(RegExp(r'\s+'), '')
      .replaceAll(RegExp(r'\.{2,}'), '…')
      .replaceAll('⋯', '…')
      .trim();
}

/// 清理小模型輸出（移除 Qwen3 思考標籤、多餘引號與前綴）
String cleanLocalLlmOutput(String raw) {
  var s = raw
      .replaceAll(RegExp(r'<think>[\s\S]*?</think>', caseSensitive: false), '')
      .replaceAll(RegExp(r'<think>[\s\S]*$', caseSensitive: false), '')
      .trim();
  // 只取第一段有效對白（避免小模型囉嗦解釋）
  s = s.replaceFirst(RegExp(r'^(譯文|译文|翻譯|翻译|結果|结果|Translation)\s*[:：]\s*', caseSensitive: false), '');
  if ((s.startsWith('「') && s.endsWith('」')) ||
      (s.startsWith('"') && s.endsWith('"')) ||
      (s.startsWith('“') && s.endsWith('”'))) {
    if (s.length >= 2) s = s.substring(1, s.length - 1).trim();
  }
  return s.trim();
}

/// 依不同模型家族組合最佳化單句翻譯提示詞
List<LlamaChatMessage> buildLocalTranslateMessages({
  required String family,
  required String text,
  required String targetLang,
  Map<String, String> glossary = const {},
}) {
  final zhHans = targetLang == 'zh_Hans';
  final langName = zhHans ? '简体中文' : '繁體中文';
  if (family == 'sakura') {
    final gLines = glossary.entries.map((e) => '${e.key}->${e.value}').join('\n');
    final user = gLines.isEmpty
        ? '将下面的日文文本翻译成中文：$text'
        : '根据以下术语表（可以为空）：\n$gLines\n将下面的日文文本翻译成中文：$text';
    return [
      LlamaChatMessage.fromText(
        role: LlamaChatRole.system,
        text: '你是一个轻小说翻译模型，可以流畅通顺地以日本轻小说的风格将日文翻译成简体中文，并联系上下文正确使用人称代词，不擅自添加原文中没有的代词。',
      ),
      LlamaChatMessage.fromText(role: LlamaChatRole.user, text: user),
    ];
  }
  final glossaryHint = glossary.isEmpty
      ? ''
      : '\n專有名詞對照：${glossary.entries.map((e) => '${e.key}=${e.value}').join('、')}';
  if (family == 'hymt') {
    return [
      LlamaChatMessage.fromText(
        role: LlamaChatRole.user,
        text: '将以下漫画对白翻译为自然流畅的$langName，只输出译文，不要解释。$glossaryHint\n$text',
      ),
    ];
  }
  // qwen3 或自訂 GGUF（加 /no_think 關閉 Qwen3 思考鏈以大幅加速）
  final noThink = family == 'qwen3' ? ' /no_think' : '';
  return [
    LlamaChatMessage.fromText(
      role: LlamaChatRole.system,
      text: '你是漫畫翻譯。將輸入的漫畫對白翻成自然口語的$langName，只輸出譯文，不要解釋。$glossaryHint',
    ),
    LlamaChatMessage.fromText(role: LlamaChatRole.user, text: '$text$noThink'),
  ];
}

/// 本機模型下載、管理、ONNX 漫畫 OCR 與 GGUF 翻譯執行總控
class LocalMangaModels extends ChangeNotifier {
  LocalMangaModels._();
  static final instance = LocalMangaModels._();

  static http.Client httpClient = http.Client();

  final _progress = <String, ({int received, int total})>{};
  final _cancelFlags = <String, bool>{};
  final _installedCache = <String, bool>{};
  bool _scanned = false;

  /// ONNX Runtime 會話（懶載入，共用避免重複讀入記憶體）
  OrtSession? _detSession;
  OrtSession? _encSession;
  OrtSession? _decSession;
  List<String>? _vocab;
  Future<void>? _ocrInitFuture;

  /// llamadart 本機 GGUF 引擎（單一常駐，切模型或離開漫畫閱讀器時釋放）
  LlamaEngine? _llmEngine;
  String? _loadedLlmPath;
  Future<void> _llmLock = Future.value();

  ({int received, int total})? downloadProgress(String id) => _progress[id];
  bool isDownloading(String id) => _progress.containsKey(id);

  static String get selectedLlmId {
    final v = AppStore.instance.getS('mangaLocalLlmId');
    return v.isEmpty ? localLlmModels.first.id : v;
  }

  static String get customGgufPath => AppStore.instance.getS('mangaCustomGgufPath').trim();

  static bool get useHfMirror => AppStore.instance.get<bool?>('mangaUseHfMirror') ?? false;

  Future<Directory> _rootDir() async {
    final d = Directory('${(await getApplicationDocumentsDirectory()).path}/manga_models');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  Future<Directory> _dirOf(LocalModelSpec spec) async {
    final d = Directory('${(await _rootDir()).path}/${spec.id}');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  /// 檢查模型是否已完整下載
  Future<bool> isInstalled(LocalModelSpec spec) async {
    try {
      final d = await _dirOf(spec);
      for (final f in spec.files) {
        final file = File('${d.path}/${f.fileName}');
        if (!await file.exists() || await file.length() < 1024) {
          _installedCache[spec.id] = false;
          return false;
        }
      }
      _installedCache[spec.id] = true;
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 同步讀取最近一次掃描的安裝狀態（供 UI 立即渲染）
  bool isInstalledSync(String id) => _installedCache[id] == true;

  Future<void> refreshInstalled() async {
    await isInstalled(mangaOcrModelPack);
    for (final m in localLlmModels) {
      await isInstalled(m);
    }
    _scanned = true;
    notifyListeners();
  }

  bool get scanned => _scanned;

  Future<int> installedBytes(LocalModelSpec spec) async {
    try {
      final d = await _dirOf(spec);
      if (!await d.exists()) return 0;
      var sum = 0;
      await for (final e in d.list()) {
        if (e is File && !e.path.endsWith('.part')) sum += await e.length();
      }
      return sum;
    } catch (_) {
      return 0;
    }
  }

  /// 下載模型（支援進度回報、取消、原子改名，並支援 hf-mirror 鏡像）
  Future<void> download(LocalModelSpec spec) async {
    if (isDownloading(spec.id)) return;
    _cancelFlags[spec.id] = false;
    final approxTotal = spec.files.fold<int>(0, (a, f) => a + f.approxBytes);
    _progress[spec.id] = (received: 0, total: approxTotal);
    notifyListeners();

    final dir = await _dirOf(spec);
    var completedBytes = 0;
    try {
      for (final f in spec.files) {
        if (_cancelFlags[spec.id] == true) throw Exception('已取消下載');
        final dst = File('${dir.path}/${f.fileName}');
        if (await dst.exists() && await dst.length() >= 1024) {
          completedBytes += await dst.length();
          _progress[spec.id] = (received: completedBytes, total: math.max(approxTotal, completedBytes));
          notifyListeners();
          continue;
        }
        final url = useHfMirror ? f.url.replaceFirst('https://huggingface.co/', 'https://hf-mirror.com/') : f.url;
        await _downloadSingleFile(
          url,
          dst,
          specId: spec.id,
          onProgress: (got, fileTotal) {
            final cur = completedBytes + got;
            final tot = math.max(approxTotal, completedBytes + (fileTotal > 0 ? fileTotal : f.approxBytes));
            _progress[spec.id] = (received: cur, total: tot);
            notifyListeners();
          },
        );
        completedBytes += await dst.length();
      }
      _installedCache[spec.id] = true;
      DebugLog.add('漫譯模型', '下載完成：${spec.name}');
    } catch (e) {
      DebugLog.add('漫譯模型', '下載中斷（${spec.name}）：$e');
      rethrow;
    } finally {
      _progress.remove(spec.id);
      _cancelFlags.remove(spec.id);
      notifyListeners();
    }
  }

  Future<void> _downloadSingleFile(
    String url,
    File dst, {
    required String specId,
    required void Function(int got, int total) onProgress,
  }) async {
    final part = File('${dst.path}.part');
    final req = http.Request('GET', Uri.parse(url));
    req.headers['User-Agent'] = 'YueDuo/1.1';
    final resp = await httpClient.send(req).timeout(const Duration(seconds: 30));
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw HttpException('下載失敗（HTTP ${resp.statusCode}）');
    }
    final total = resp.contentLength ?? 0;
    final sink = part.openWrite();
    var got = 0;
    var lastReport = 0;
    try {
      await for (final chunk in resp.stream) {
        if (_cancelFlags[specId] == true) throw Exception('已取消下載');
        sink.add(chunk);
        got += chunk.length;
        if (got - lastReport >= 256 * 1024 || got == total) {
          lastReport = got;
          onProgress(got, total);
        }
      }
      await sink.flush();
      await sink.close();
      if (await dst.exists()) await dst.delete();
      await part.rename(dst.path);
    } catch (_) {
      try {
        await sink.close();
      } catch (_) {}
      try {
        if (await part.exists()) await part.delete();
      } catch (_) {}
      rethrow;
    }
  }

  void cancelDownload(String id) {
    _cancelFlags[id] = true;
    notifyListeners();
  }

  Future<void> deleteModel(LocalModelSpec spec) async {
    cancelDownload(spec.id);
    if (spec.kind == 'ocr') {
      await unloadOcr();
    } else {
      await unloadLlm();
    }
    try {
      final d = await _dirOf(spec);
      if (await d.exists()) await d.delete(recursive: true);
    } catch (_) {}
    _installedCache[spec.id] = false;
    notifyListeners();
  }

  /// 儲存使用者從檔案 App 匯入的自訂 GGUF 檔
  Future<void> setCustomGguf(String sourcePath) async {
    final src = File(sourcePath);
    if (!await src.exists()) throw Exception('找不到選擇的模型檔案');
    final d = Directory('${(await _rootDir()).path}/custom');
    if (!await d.exists()) await d.create(recursive: true);
    final name = sourcePath.split(RegExp(r'[/\\]')).last;
    final dst = File('${d.path}/$name');
    if (src.path != dst.path) {
      await src.copy(dst.path);
    }
    await unloadLlm();
    await AppStore.instance.set('mangaCustomGgufPath', dst.path);
    await AppStore.instance.set('mangaLocalLlmId', 'custom');
    notifyListeners();
  }

  Future<void> removeCustomGguf() async {
    await unloadLlm();
    final p = customGgufPath;
    if (p.isNotEmpty) {
      try {
        final f = File(p);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
    await AppStore.instance.set('mangaCustomGgufPath', '');
    if (selectedLlmId == 'custom') {
      await AppStore.instance.set('mangaLocalLlmId', localLlmModels.first.id);
    }
    notifyListeners();
  }

  /// 取得目前選用本機翻譯模型的檔案路徑與家族
  Future<({String path, String family, String label})> resolveSelectedLlm() async {
    final id = selectedLlmId;
    if (id == 'custom') {
      final p = customGgufPath;
      if (p.isEmpty || !await File(p).exists()) {
        throw Exception('尚未匯入自訂 GGUF 模型，請到「漫畫翻譯設定」下載或匯入本機模型');
      }
      final low = p.toLowerCase();
      final fam = low.contains('sakura')
          ? 'sakura'
          : low.contains('hy-mt') || low.contains('hymt')
              ? 'hymt'
              : low.contains('qwen3')
                  ? 'qwen3'
                  : 'custom';
      return (path: p, family: fam, label: p.split(RegExp(r'[/\\]')).last);
    }
    final spec = localLlmModels.firstWhere((m) => m.id == id, orElse: () => localLlmModels.first);
    if (!await isInstalled(spec)) {
      throw Exception('尚未下載「${spec.name}」，請到「漫畫翻譯設定」下載本機模型');
    }
    final d = await _dirOf(spec);
    return (path: '${d.path}/${spec.files.first.fileName}', family: spec.family, label: spec.name);
  }

  /// =========================
  /// 1. 本機離線日漫 OCR（ONNX）
  /// =========================

  Future<void> _ensureOcrLoaded() async {
    if (_detSession != null && _encSession != null && _decSession != null && _vocab != null) return;
    if (_ocrInitFuture != null) return _ocrInitFuture;
    _ocrInitFuture = () async {
      if (!await isInstalled(mangaOcrModelPack)) {
        throw Exception('尚未下載「日漫離線 OCR 模型包」（約 201 MB），請到「漫畫翻譯設定」下載');
      }
      final d = await _dirOf(mangaOcrModelPack);
      final ort = OnnxRuntime();
      _detSession = await ort.createSession('${d.path}/comic-text-detector.onnx');
      _encSession = await ort.createSession('${d.path}/encoder_model_quantized.onnx');
      _decSession = await ort.createSession('${d.path}/decoder_model_quantized.onnx');
      final vocabText = await File('${d.path}/vocab.txt').readAsString();
      _vocab = vocabText.split(RegExp(r'\r?\n'));
      DebugLog.add('漫譯模型', 'ONNX 日漫 OCR 載入完成（vocab ${_vocab!.length}）');
    }();
    try {
      await _ocrInitFuture;
    } finally {
      _ocrInitFuture = null;
    }
  }

  /// 使用 comic-text-detector + manga-ocr INT8 偵測並辨識整頁漫畫氣泡
  Future<List<({String text, double x, double y, double w, double h, bool vertical})>> runOfflineMangaOcr(
    Uint8List rgba,
    int imgW,
    int imgH,
  ) async {
    await _ensureOcrLoaded();
    final det = _detSession!;
    final enc = _encSession!;
    final dec = _decSession!;
    final vocab = _vocab!;

    // 1. 氣泡偵測（letterbox 1024x1024，左上對齊、右／下補黑邊）
    const detSize = 1024;
    final scale = math.min(detSize / imgW, detSize / imgH);
    final newW = (imgW * scale).round().clamp(1, detSize);
    final newH = (imgH * scale).round().clamp(1, detSize);
    final detBuf = _buildDetectorTensor(rgba, imgW, imgH, detSize, newW, newH);
    final detIn = await OrtValue.fromList(detBuf, [1, 3, detSize, detSize]);
    Map<String, OrtValue>? detOuts;
    List<({double x, double y, double w, double h, double conf, int cls})> boxes;
    try {
      detOuts = await det.run({det.inputNames.first: detIn});
      OrtValue? blksVal;
      for (final v in detOuts.values) {
        if (v.shape.length == 3 && v.shape[2] >= 6) {
          blksVal = v;
          break;
        }
      }
      blksVal ??= detOuts.values.first;
      final flat = (await blksVal.asFlattenedList()).cast<num>();
      boxes = parseComicDetections(flat, blksVal.shape, newW, newH);
    } finally {
      await detIn.dispose();
      if (detOuts != null) {
        for (final v in detOuts.values) {
          await v.dispose();
        }
      }
    }

    if (boxes.isEmpty) return const [];
    // 右→左、上→下排序（日漫語序）
    boxes.sort((a, b) {
      final bandA = (a.y * 4).floor();
      final bandB = (b.y * 4).floor();
      if (bandA != bandB) return bandA.compareTo(bandB);
      return b.x.compareTo(a.x);
    });

    // 2. 逐氣泡裁切並送入 manga-ocr INT8 辨識
    final out = <({String text, double x, double y, double w, double h, bool vertical})>[];
    for (final b in boxes) {
      final text = await _recognizeCrop(enc, dec, vocab, rgba, imgW, imgH, b.x, b.y, b.w, b.h);
      if (text.isEmpty) continue;
      final vertical = b.h > b.w * 1.15;
      out.add((text: text, x: b.x, y: b.y, w: b.w, h: b.h, vertical: vertical));
    }
    return out;
  }

  static Float32List _buildDetectorTensor(Uint8List rgba, int w, int h, int size, int newW, int newH) {
    final plane = size * size;
    final out = Float32List(3 * plane);
    final sx = w / newW;
    final sy = h / newH;
    for (var y = 0; y < newH; y++) {
      final srcY = (y * sy).floor().clamp(0, h - 1);
      final rowOff = srcY * w;
      final dstRow = y * size;
      for (var x = 0; x < newW; x++) {
        final srcX = (x * sx).floor().clamp(0, w - 1);
        final p = (rowOff + srcX) * 4;
        final dst = dstRow + x;
        out[dst] = rgba[p] / 255.0;
        out[plane + dst] = rgba[p + 1] / 255.0;
        out[2 * plane + dst] = rgba[p + 2] / 255.0;
      }
    }
    return out;
  }

  static Float32List _buildMangaOcrTensor(Uint8List rgba, int imgW, int imgH, double x, double y, double w, double h) {
    const sz = 224;
    const plane = sz * sz;
    final out = Float32List(3 * plane);
    final padX = w * 0.04;
    final padY = h * 0.04;
    final x0 = ((x - padX).clamp(0.0, 1.0) * imgW);
    final y0 = ((y - padY).clamp(0.0, 1.0) * imgH);
    final x1 = ((x + w + padX).clamp(0.0, 1.0) * imgW);
    final y1 = ((y + h + padY).clamp(0.0, 1.0) * imgH);
    final cw = math.max(1.0, x1 - x0);
    final ch = math.max(1.0, y1 - y0);

    for (var dy = 0; dy < sz; dy++) {
      final sy = (y0 + (dy + 0.5) * ch / sz).floor().clamp(0, imgH - 1);
      final rowOff = sy * imgW;
      final dstRow = dy * sz;
      for (var dx = 0; dx < sz; dx++) {
        final sx = (x0 + (dx + 0.5) * cw / sz).floor().clamp(0, imgW - 1);
        final p = (rowOff + sx) * 4;
        // manga-ocr 訓練前處理：先轉灰階再轉 RGB，並做 (v/255 - 0.5) / 0.5 正規化
        final lum = 0.299 * rgba[p] + 0.587 * rgba[p + 1] + 0.114 * rgba[p + 2];
        final norm = (lum / 255.0 - 0.5) * 2.0;
        final dst = dstRow + dx;
        out[dst] = norm;
        out[plane + dst] = norm;
        out[2 * plane + dst] = norm;
      }
    }
    return out;
  }

  Future<String> _recognizeCrop(
    OrtSession enc,
    OrtSession dec,
    List<String> vocab,
    Uint8List rgba,
    int imgW,
    int imgH,
    double x,
    double y,
    double w,
    double h,
  ) async {
    final pixBuf = _buildMangaOcrTensor(rgba, imgW, imgH, x, y, w, h);
    final pixIn = await OrtValue.fromList(pixBuf, [1, 3, 224, 224]);
    Map<String, OrtValue>? encOuts;
    OrtValue? hidden;
    try {
      encOuts = await enc.run({enc.inputNames.first: pixIn});
      hidden = encOuts['last_hidden_state'] ?? encOuts.values.first;
      final decInputsNames = dec.inputNames;
      final needEncMask = decInputsNames.contains('encoder_attention_mask');
      final needMask = decInputsNames.contains('attention_mask');
      final encSeqLen = hidden.shape.length >= 2 ? hidden.shape[1] : 197;
      OrtValue? encMask;
      if (needEncMask) {
        encMask = await OrtValue.fromList(Int64List.fromList(List<int>.filled(encSeqLen, 1)), [1, encSeqLen]);
      }

      final ids = <int>[2]; // [CLS] decoder_start_token_id = 2
      try {
        for (var step = 0; step < 64; step++) {
          final idTensor = await OrtValue.fromList(Int64List.fromList(ids), [1, ids.length]);
          OrtValue? maskTensor;
          Map<String, OrtValue>? decOuts;
          try {
            final feed = <String, OrtValue>{
              'input_ids': idTensor,
              'encoder_hidden_states': hidden,
            };
            if (needMask) {
              maskTensor = await OrtValue.fromList(Int64List.fromList(List<int>.filled(ids.length, 1)), [1, ids.length]);
              feed['attention_mask'] = maskTensor;
            }
            if (encMask != null) {
              feed['encoder_attention_mask'] = encMask;
            }
            decOuts = await dec.run(feed);
            final logitsVal = decOuts['logits'] ?? decOuts.values.first;
            final logits = (await logitsVal.asFlattenedList()).cast<num>();
            final vocabSize = logitsVal.shape.last;
            final start = (ids.length - 1) * vocabSize;
            var bestId = 3;
            var bestScore = double.negativeInfinity;
            for (var i = 0; i < vocabSize && start + i < logits.length; i++) {
              final v = logits[start + i].toDouble();
              if (v > bestScore) {
                bestScore = v;
                bestId = i;
              }
            }
            if (bestId == 3 || bestId == 0) break; // [SEP] / [PAD]
            ids.add(bestId);
          } finally {
            await idTensor.dispose();
            await maskTensor?.dispose();
            if (decOuts != null) {
              for (final v in decOuts.values) {
                await v.dispose();
              }
            }
          }
        }
      } finally {
        await encMask?.dispose();
      }
      return decodeMangaOcrTokens(ids, vocab);
    } finally {
      await pixIn.dispose();
      if (encOuts != null) {
        for (final v in encOuts.values) {
          await v.dispose();
        }
      }
    }
  }

  Future<void> unloadOcr() async {
    final a = _detSession;
    final b = _encSession;
    final c = _decSession;
    _detSession = null;
    _encSession = null;
    _decSession = null;
    _vocab = null;
    try {
      await a?.close();
    } catch (_) {}
    try {
      await b?.close();
    } catch (_) {}
    try {
      await c?.close();
    } catch (_) {}
  }

  /// ==============================
  /// 2. 本機離線翻譯小模型（GGUF）
  /// ==============================

  Future<(LlamaEngine, String)> _ensureLlmLoaded() async {
    final resolved = await resolveSelectedLlm();
    if (_llmEngine != null && _loadedLlmPath == resolved.path) {
      return (_llmEngine!, resolved.family);
    }
    await unloadLlm();
    DebugLog.add('漫譯模型', '載入本機翻譯模型：${resolved.label}');
    _llmEngine = await LlamaEngine.load(
      LlamaModel(ModelSource.path(resolved.path)),
      params: const ModelParams(contextSize: 2048),
    );
    _loadedLlmPath = resolved.path;
    return (_llmEngine!, resolved.family);
  }

  /// 逐句翻譯氣泡文字（對 0.6B–1.8B 小模型最穩、零 JSON 錯位，並走序列鎖防止並發爆記憶體）
  Future<List<String>> translateLocalLlm(
    List<String> texts, {
    required String targetLang,
    Map<String, String> glossary = const {},
  }) async {
    if (texts.isEmpty) return const [];
    final completer = Completer<List<String>>();
    final prev = _llmLock;
    _llmLock = completer.future.then((_) {}, onError: (_) {});
    await prev;

    try {
      final (engine, family) = await _ensureLlmLoaded();
      final wantHans = targetLang == 'zh_Hans';
      final out = <String>[];
      for (final src in texts) {
        if (src.trim().isEmpty) {
          out.add('');
          continue;
        }
        final messages = buildLocalTranslateMessages(
          family: family,
          text: src,
          targetLang: targetLang,
          glossary: glossary,
        );
        final sb = StringBuffer();
        await for (final chunk in engine.create(
          messages,
          params: const GenerationParams(temp: 0.2, maxTokens: 256),
        )) {
          sb.write(chunk.text);
        }
        var translated = cleanLocalLlmOutput(sb.toString());
        if (translated.isEmpty) translated = src;
        translated = await ChineseConvert.instance.convertTo(translated, simplified: wantHans);
        out.add(translated);
      }
      completer.complete(out);
      return out;
    } catch (e, st) {
      completer.completeError(e, st);
      rethrow;
    }
  }

  Future<void> unloadLlm() async {
    final e = _llmEngine;
    _llmEngine = null;
    _loadedLlmPath = null;
    if (e != null) {
      try {
        await e.dispose();
      } catch (_) {}
    }
  }
}
