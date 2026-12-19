// 模組化本機離線漫畫模型管理與推理引擎（融合 VeneraX 模型庫與閱多本機 GGUF 翻譯）：
// 1. 文字偵測（det）：PP-OCRv5 mobile (4.8 MB) / PP-OCRv6 small (9.9 MB) / Comic Text Detector (90.3 MB)
// 2. 文字辨識（rec）：日語 Manga OCR INT8 (111 MB) / 中文 PP-OCRv5 (16.7 MB) / 英語 PP-OCRv3 (9.0 MB) /
//    韓語 PP-OCR v2.0 (8.0 MB) / 拉丁 (7.9 MB) / 西里爾 (8.1 MB) / 泰語 (7.9 MB)
// 3. 選用增強（enh）：RT-DETR INT8 對白氣泡辨識 (11.1 MB)
// 4. 離線翻譯（llm）：Qwen3 0.6B (378 MB) / 混元 1.8B (742 MB / 1.06 GB) / Sakura 1.5B (1.17 GB) / 自訂 .gguf

import 'dart:async';
import 'dart:collection';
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

const _rapidOcrBase = 'https://www.modelscope.cn/models/RapidAI/RapidOCR/resolve/master';

/// 模型套件中的單一檔案（支援多備援下載連結，`{hf}` 會動態替換為官方或鏡像站）
class ModelFileSpec {
  final String fileName;
  final List<String> urls;
  final int approxBytes;
  const ModelFileSpec({required this.fileName, required this.urls, required this.approxBytes});
}

/// 可自選下載的本機模型描述
class LocalModelSpec {
  final String id;
  final String name;
  final String subtitle;
  final String category; // 'det' | 'rec' | 'enh' | 'llm'
  final String family; // 'ppocr_det' | 'ctd' | 'manga_ocr' | 'ppocr_ctc' | 'rtdetr' | 'qwen3' | 'hymt' | 'sakura'
  final String? langCode; // 供 rec 模型對應來源語言
  final int inputHeight; // PP-OCR CTC 輸入高度（48 或 32）
  final int approxBytes;
  final String license;
  final String sourceNote;
  final List<ModelFileSpec> files;

  const LocalModelSpec({
    required this.id,
    required this.name,
    required this.subtitle,
    required this.category,
    required this.family,
    required this.approxBytes,
    required this.license,
    required this.sourceNote,
    required this.files,
    this.langCode,
    this.inputHeight = 48,
  });

  double get approxMb => approxBytes / (1024 * 1024);
}

/// 1. 文字偵測模型（Text Detection）
const detModels = <LocalModelSpec>[
  LocalModelSpec(
    id: 'det_ppocr_v5',
    name: 'PP-OCRv5 mobile',
    subtitle: '預設偵測器 · 4.8 MB',
    category: 'det',
    family: 'ppocr_det',
    approxBytes: 4826518,
    license: 'Apache-2.0',
    sourceNote: 'PaddlePaddle 官方 PP-OCRv5 mobile 文字位置檢測權重（inference.onnx）',
    files: [
      ModelFileSpec(
        fileName: 'det.onnx',
        urls: [
          '{hf}/PaddlePaddle/PP-OCRv5_mobile_det_onnx/resolve/df0bd9dee2bc627e80a2a1798ccab35a332e22d6/inference.onnx',
        ],
        approxBytes: 4826518,
      ),
    ],
  ),
  LocalModelSpec(
    id: 'det_ppocr_v6',
    name: 'PP-OCRv6 small',
    subtitle: 'RapidOCR · 9.9 MB',
    category: 'det',
    family: 'ppocr_det',
    approxBytes: 9900000,
    license: 'Apache-2.0',
    sourceNote: 'RapidAI/RapidOCR 在 ModelScope 發布的 PP-OCRv6 small 檢測權重',
    files: [
      ModelFileSpec(
        fileName: 'det.onnx',
        urls: ['$_rapidOcrBase/onnx/PP-OCRv6/det/PP-OCRv6_det_small.onnx'],
        approxBytes: 9900000,
      ),
    ],
  ),
  LocalModelSpec(
    id: 'det_ctd',
    name: 'Comic Text Detector',
    subtitle: '漫畫專用氣泡偵測 · 90.3 MB',
    category: 'det',
    family: 'ctd',
    approxBytes: 94700000,
    license: 'GPL-3.0',
    sourceNote: 'dmMaze / mayocream 漫畫氣泡與直排文字塊專用 YOLOv5 ONNX 偵測器',
    files: [
      ModelFileSpec(
        fileName: 'comic-text-detector.onnx',
        urls: ['{hf}/mayocream/comic-text-detector-onnx/resolve/main/comic-text-detector.onnx'],
        approxBytes: 94700000,
      ),
    ],
  ),
];

/// 2. 文字辨識模型（OCR Recognition，按語言自由下載）
const recModels = <LocalModelSpec>[
  LocalModelSpec(
    id: 'rec_ja',
    name: '日語辨識（漫畫專用）',
    subtitle: 'Manga OCR INT8 · 111.2 MB',
    category: 'rec',
    family: 'manga_ocr',
    langCode: 'ja',
    approxBytes: 116600000,
    license: 'MIT / Apache-2.0',
    sourceNote: 'kha-white/manga-ocr-base 的 INT8 量化 ONNX 版，專解日漫直排、振假名與特殊字體',
    files: [
      ModelFileSpec(
        fileName: 'encoder.onnx',
        urls: ['{hf}/onnx-community/manga-ocr-base-ONNX/resolve/main/onnx/encoder_model_quantized.onnx'],
        approxBytes: 86900000,
      ),
      ModelFileSpec(
        fileName: 'decoder.onnx',
        urls: ['{hf}/onnx-community/manga-ocr-base-ONNX/resolve/main/onnx/decoder_model_quantized.onnx'],
        approxBytes: 29700000,
      ),
      ModelFileSpec(
        fileName: 'vocab.txt',
        urls: [
          '{hf}/kha-white/manga-ocr-base/resolve/main/vocab.txt',
          '{hf}/mayocream/manga-ocr-onnx/resolve/main/vocab.txt',
        ],
        approxBytes: 24000,
      ),
    ],
  ),
  LocalModelSpec(
    id: 'rec_zh',
    name: '中文辨識（簡體 + 繁體）',
    subtitle: 'PP-OCRv5 mobile · 16.7 MB',
    category: 'rec',
    family: 'ppocr_ctc',
    langCode: 'zh',
    inputHeight: 48,
    approxBytes: 16700000,
    license: 'Apache-2.0',
    sourceNote: 'RapidAI/RapidOCR PP-OCRv5 mobile 中文字辨識器（18,000+ 簡繁字集）',
    files: [
      ModelFileSpec(
        fileName: 'rec.onnx',
        urls: [
          '$_rapidOcrBase/onnx/PP-OCRv5/rec/ch_PP-OCRv5_rec_mobile.onnx',
          '{hf}/webnn/PP-OCRv5-ONNX/resolve/main/ch_PP-OCRv5_rec.onnx',
        ],
        approxBytes: 16600000,
      ),
      ModelFileSpec(
        fileName: 'dict.txt',
        urls: [
          '$_rapidOcrBase/paddle/PP-OCRv5/rec/ch_PP-OCRv5_rec_mobile/ppocrv5_dict.txt',
          'https://raw.githubusercontent.com/PaddlePaddle/PaddleOCR/a8474288ad53c0f439c272b786c5fa6240f0cf27/ppocr/utils/dict/ppocrv5_dict.txt',
        ],
        approxBytes: 75000,
      ),
    ],
  ),
  LocalModelSpec(
    id: 'rec_en',
    name: '英語辨識',
    subtitle: 'PP-OCRv3 · 9.0 MB',
    category: 'rec',
    family: 'ppocr_ctc',
    langCode: 'en',
    inputHeight: 48,
    approxBytes: 9000000,
    license: 'Apache-2.0',
    sourceNote: 'SWHL/RapidOCR 英語 PP-OCRv3 辨識權重與 PaddleOCR 字典',
    files: [
      ModelFileSpec(
        fileName: 'rec.onnx',
        urls: ['{hf}/SWHL/RapidOCR/resolve/main/PP-OCRv3/en_PP-OCRv3_rec_infer.onnx'],
        approxBytes: 9000000,
      ),
      ModelFileSpec(
        fileName: 'dict.txt',
        urls: [
          'https://cdn.jsdelivr.net/gh/PaddlePaddle/PaddleOCR@v2.7.0/ppocr/utils/en_dict.txt',
          'https://raw.githubusercontent.com/PaddlePaddle/PaddleOCR/v2.7.0/ppocr/utils/en_dict.txt',
        ],
        approxBytes: 2000,
      ),
    ],
  ),
  LocalModelSpec(
    id: 'rec_ko',
    name: '韓語辨識',
    subtitle: 'PP-OCR mobile v2.0 · 8.0 MB',
    category: 'rec',
    family: 'ppocr_ctc',
    langCode: 'ko',
    inputHeight: 32,
    approxBytes: 8000000,
    license: 'Apache-2.0',
    sourceNote: 'SWHL/RapidOCR 韓語 mobile v2.0 辨識權重與 PaddleOCR 字典',
    files: [
      ModelFileSpec(
        fileName: 'rec.onnx',
        urls: ['{hf}/SWHL/RapidOCR/resolve/main/PP-OCRv1/korean_mobile_v2.0_rec_infer.onnx'],
        approxBytes: 8000000,
      ),
      ModelFileSpec(
        fileName: 'dict.txt',
        urls: [
          'https://cdn.jsdelivr.net/gh/PaddlePaddle/PaddleOCR@v2.7.0/ppocr/utils/dict/korean_dict.txt',
          'https://raw.githubusercontent.com/PaddlePaddle/PaddleOCR/v2.7.0/ppocr/utils/dict/korean_dict.txt',
        ],
        approxBytes: 15000,
      ),
    ],
  ),
  LocalModelSpec(
    id: 'rec_latin',
    name: '拉丁字母（法語、德語、西班牙語等）',
    subtitle: 'PP-OCRv5 mobile · 7.9 MB',
    category: 'rec',
    family: 'ppocr_ctc',
    langCode: 'latin',
    inputHeight: 48,
    approxBytes: 7900000,
    license: 'Apache-2.0',
    sourceNote: 'RapidAI/RapidOCR PP-OCRv5 mobile 拉丁字母辨識權重',
    files: [
      ModelFileSpec(
        fileName: 'rec.onnx',
        urls: ['$_rapidOcrBase/onnx/PP-OCRv5/rec/latin_PP-OCRv5_rec_mobile.onnx'],
        approxBytes: 7900000,
      ),
      ModelFileSpec(
        fileName: 'dict.txt',
        urls: ['$_rapidOcrBase/paddle/PP-OCRv5/rec/latin_PP-OCRv5_rec_mobile/ppocrv5_latin_dict.txt'],
        approxBytes: 4000,
      ),
    ],
  ),
  LocalModelSpec(
    id: 'rec_cyrillic',
    name: '西里爾字母（俄語、烏克蘭語等）',
    subtitle: 'PP-OCRv5 mobile · 8.1 MB',
    category: 'rec',
    family: 'ppocr_ctc',
    langCode: 'cyrillic',
    inputHeight: 48,
    approxBytes: 8100000,
    license: 'Apache-2.0',
    sourceNote: 'RapidAI/RapidOCR PP-OCRv5 mobile 西里爾字母辨識權重',
    files: [
      ModelFileSpec(
        fileName: 'rec.onnx',
        urls: ['$_rapidOcrBase/onnx/PP-OCRv5/rec/cyrillic_PP-OCRv5_rec_mobile.onnx'],
        approxBytes: 8100000,
      ),
      ModelFileSpec(
        fileName: 'dict.txt',
        urls: ['$_rapidOcrBase/paddle/PP-OCRv5/rec/cyrillic_PP-OCRv5_rec_mobile/ppocrv5_cyrillic_dict.txt'],
        approxBytes: 4000,
      ),
    ],
  ),
  LocalModelSpec(
    id: 'rec_th',
    name: '泰語',
    subtitle: 'PP-OCRv5 mobile · 7.9 MB',
    category: 'rec',
    family: 'ppocr_ctc',
    langCode: 'th',
    inputHeight: 48,
    approxBytes: 7900000,
    license: 'Apache-2.0',
    sourceNote: 'RapidAI/RapidOCR PP-OCRv5 mobile 泰語辨識權重',
    files: [
      ModelFileSpec(
        fileName: 'rec.onnx',
        urls: ['$_rapidOcrBase/onnx/PP-OCRv5/rec/th_PP-OCRv5_rec_mobile.onnx'],
        approxBytes: 7900000,
      ),
      ModelFileSpec(
        fileName: 'dict.txt',
        urls: ['$_rapidOcrBase/paddle/PP-OCRv5/rec/th_PP-OCRv5_rec_mobile/ppocrv5_th_dict.txt'],
        approxBytes: 3000,
      ),
    ],
  ),
];

/// 3. 選用增強模型（Optional Enhancement）
const enhModels = <LocalModelSpec>[
  LocalModelSpec(
    id: 'enh_rtdetr',
    name: 'RT-DETR INT8 · 對白辨識',
    subtitle: '對白氣泡增強與背景字過濾 · 11.1 MB',
    category: 'enh',
    family: 'rtdetr',
    approxBytes: 11120765,
    license: 'Apache-2.0',
    sourceNote: 'ogkalu/comic-text-and-bubble-detector RT-DETR v4-s INT8，區分對話氣泡與畫面背景字',
    files: [
      ModelFileSpec(
        fileName: 'detector-v4-s_int8.onnx',
        urls: [
          '{hf}/ogkalu/comic-text-and-bubble-detector/resolve/16e8a622f91fabc6b5b65c96d32d1183f8843546/detector-v4-s_int8.onnx',
        ],
        approxBytes: 11120765,
      ),
    ],
  ),
];

/// 4. 本機離線翻譯小模型（GGUF，走 Apple Metal GPU 加速）
const localLlmModels = <LocalModelSpec>[
  LocalModelSpec(
    id: 'qwen3_0_6b',
    name: 'Qwen3 0.6B（輕量多語）',
    subtitle: 'Q4_K_M · 378 MB',
    category: 'llm',
    family: 'qwen3',
    approxBytes: 396700000,
    license: 'Apache-2.0',
    sourceNote: 'unsloth/Qwen3-0.6B-GGUF（Q4_K_M），超輕量多語模型，4GB 舊機也穩跑',
    files: [
      ModelFileSpec(
        fileName: 'Qwen3-0.6B-Q4_K_M.gguf',
        urls: ['{hf}/unsloth/Qwen3-0.6B-GGUF/resolve/main/Qwen3-0.6B-Q4_K_M.gguf'],
        approxBytes: 396700000,
      ),
    ],
  ),
  LocalModelSpec(
    id: 'hymt_1_8b_q2',
    name: '混元翻譯 1.8B（精簡）',
    subtitle: 'Q2_K · 742 MB',
    category: 'llm',
    family: 'hymt',
    approxBytes: 777500000,
    license: 'Tencent HY-MT License',
    sourceNote: 'mradermacher/HY-MT1.5-1.8B-GGUF（Q2_K），專用翻譯模型精簡版',
    files: [
      ModelFileSpec(
        fileName: 'HY-MT1.5-1.8B.Q2_K.gguf',
        urls: ['{hf}/mradermacher/HY-MT1.5-1.8B-GGUF/resolve/main/HY-MT1.5-1.8B.Q2_K.gguf'],
        approxBytes: 777500000,
      ),
    ],
  ),
  LocalModelSpec(
    id: 'hymt_1_8b_q4',
    name: '混元翻譯 1.8B（標準）',
    subtitle: 'Q4_K_M · 1.06 GB',
    category: 'llm',
    family: 'hymt',
    approxBytes: 1133000000,
    license: 'Tencent HY-MT License',
    sourceNote: 'tencent/HY-MT1.5-1.8B-GGUF（Q4_K_M），中英日韓翻譯品質出色',
    files: [
      ModelFileSpec(
        fileName: 'HY-MT1.5-1.8B-Q4_K_M.gguf',
        urls: ['{hf}/tencent/HY-MT1.5-1.8B-GGUF/resolve/main/HY-MT1.5-1.8B-Q4_K_M.gguf'],
        approxBytes: 1133000000,
      ),
    ],
  ),
  LocalModelSpec(
    id: 'sakura_1_5b',
    name: 'Sakura 1.5B（日漫專精）',
    subtitle: 'Q5_K_S · 1.17 GB',
    category: 'llm',
    family: 'sakura',
    approxBytes: 1259000000,
    license: 'Qwen / SakuraLLM',
    sourceNote: 'SakuraLLM/Sakura-1.5B-Qwen2.5-v1.0，專為日漫與輕小說微調',
    files: [
      ModelFileSpec(
        fileName: 'sakura-1.5b-qwen2.5-v1.0-Q5KS.gguf',
        urls: ['{hf}/shing3232/Sakura-1.5B-Qwen2.5-v1.0-GGUF-IMX/resolve/main/sakura-1.5b-qwen2.5-v1.0-Q5KS.gguf'],
        approxBytes: 1259000000,
      ),
    ],
  ),
];

final allLocalModels = <LocalModelSpec>[...detModels, ...recModels, ...enhModels, ...localLlmModels];

/// =========================
/// 純 Dart 影像／張量後處理函式（皆可單元測試）
/// =========================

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

/// 解析 PP-OCRv5 / PP-OCRv6 DBNet 機率圖（[1, 1, mapH, mapW]），以連通分量＋外擴回傳標準化文字框（0..1）
List<({double x, double y, double w, double h, double score})> parseDbNetProbMap(
  List<num> probMap,
  int mapW,
  int mapH, {
  double thresh = 0.30,
  double boxThresh = 0.50,
  double unclipRatio = 0.18,
}) {
  if (mapW <= 0 || mapH <= 0 || probMap.length < mapW * mapH) return const [];
  final visited = Uint8List(mapW * mapH);
  final out = <({double x, double y, double w, double h, double score})>[];
  final queue = Queue<int>();

  for (var y = 0; y < mapH; y++) {
    final row = y * mapW;
    for (var x = 0; x < mapW; x++) {
      final start = row + x;
      if (visited[start] == 1 || probMap[start].toDouble() <= thresh) continue;
      visited[start] = 1;
      queue.add(start);
      var minX = x, maxX = x, minY = y, maxY = y;
      var sumScore = 0.0;
      var count = 0;
      while (queue.isNotEmpty) {
        final idx = queue.removeFirst();
        final px = idx % mapW;
        final py = idx ~/ mapW;
        sumScore += probMap[idx].toDouble();
        count++;
        if (px < minX) minX = px;
        if (px > maxX) maxX = px;
        if (py < minY) minY = py;
        if (py > maxY) maxY = py;

        void tryPush(int nx, int ny) {
          final nIdx = ny * mapW + nx;
          if (visited[nIdx] == 0 && probMap[nIdx].toDouble() > thresh) {
            visited[nIdx] = 1;
            queue.add(nIdx);
          }
        }

        if (px > 0) tryPush(px - 1, py);
        if (px + 1 < mapW) tryPush(px + 1, py);
        if (py > 0) tryPush(px, py - 1);
        if (py + 1 < mapH) tryPush(px, py + 1);
      }
      final bw = maxX - minX + 1;
      final bh = maxY - minY + 1;
      if (count < 4 || bw < 3 || bh < 3) continue;
      final mean = sumScore / count;
      if (mean < boxThresh) continue;

      final pad = math.min(bw, bh) * unclipRatio + 1.5;
      final x0 = ((minX - pad) / mapW).clamp(0.0, 1.0);
      final y0 = ((minY - pad) / mapH).clamp(0.0, 1.0);
      final x1 = ((maxX + 1 + pad) / mapW).clamp(0.0, 1.0);
      final y1 = ((maxY + 1 + pad) / mapH).clamp(0.0, 1.0);
      final nw = x1 - x0;
      final nh = y1 - y0;
      if (nw < 0.008 || nh < 0.008) continue;
      out.add((x: x0, y: y0, w: nw, h: nh, score: mean));
    }
  }
  return out;
}

/// 解析 RT-DETR INT8 對白偵測器輸出（labels: 0=氣泡, 1=氣泡內文字, 2=背景外文字）
List<({double x, double y, double w, double h, int label, double score})> parseRtDetrBoxes(
  List<num> labels,
  List<num> boxes,
  List<num> scores,
  int imgW,
  int imgH, {
  double scoreThresh = 0.30,
}) {
  if (imgW <= 0 || imgH <= 0) return const [];
  final n = math.min(labels.length, math.min(scores.length, boxes.length ~/ 4));
  final out = <({double x, double y, double w, double h, int label, double score})>[];
  for (var i = 0; i < n; i++) {
    final s = scores[i].toDouble();
    if (!s.isFinite || s < scoreThresh) continue;
    final p = i * 4;
    final x0 = (boxes[p].toDouble() / imgW).clamp(0.0, 1.0);
    final y0 = (boxes[p + 1].toDouble() / imgH).clamp(0.0, 1.0);
    final x1 = (boxes[p + 2].toDouble() / imgW).clamp(0.0, 1.0);
    final y1 = (boxes[p + 3].toDouble() / imgH).clamp(0.0, 1.0);
    final w = x1 - x0;
    final h = y1 - y0;
    if (w < 0.01 || h < 0.01) continue;
    out.add((x: x0, y: y0, w: w, h: h, label: labels[i].toInt(), score: s));
  }
  return out;
}

/// 利用 RT-DETR 偵測出的對白氣泡框（label 0 或 1），過濾掉氣泡外的畫面背景雜字
List<({double x, double y, double w, double h})> filterBoxesByDialogueBubbles(
  List<({double x, double y, double w, double h})> candidates,
  List<({double x, double y, double w, double h, int label, double score})> rtdetr,
) {
  final bubbles = rtdetr.where((b) => b.label == 0 || b.label == 1).toList();
  if (bubbles.isEmpty) return candidates;
  final kept = <({double x, double y, double w, double h})>[];
  for (final c in candidates) {
    final area = math.max(1e-6, c.w * c.h);
    var inside = false;
    for (final b in bubbles) {
      final ix0 = math.max(c.x, b.x);
      final iy0 = math.max(c.y, b.y);
      final ix1 = math.min(c.x + c.w, b.x + b.w);
      final iy1 = math.min(c.y + c.h, b.y + b.h);
      final inter = math.max(0.0, ix1 - ix0) * math.max(0.0, iy1 - iy0);
      if (inter / area >= 0.35) {
        inside = true;
        break;
      }
    }
    if (inside) kept.add(c);
  }
  return kept;
}

/// PP-OCR CTC Greedy 解碼（index 0 為 blank，1..vocabSize 對應字典 dict[id - 1]）
String decodeCtcLogits(List<num> logits, int steps, int vocabSize, List<String> dict) {
  if (steps <= 0 || vocabSize <= 1 || logits.length < steps * vocabSize) return '';
  final sb = StringBuffer();
  var prev = 0;
  for (var t = 0; t < steps; t++) {
    final off = t * vocabSize;
    var bestId = 0;
    var bestVal = double.negativeInfinity;
    for (var v = 0; v < vocabSize; v++) {
      final s = logits[off + v].toDouble();
      if (s > bestVal) {
        bestVal = s;
        bestId = v;
      }
    }
    if (bestId != 0 && bestId != prev) {
      final idx = bestId - 1;
      if (idx >= 0 && idx < dict.length) {
        sb.write(dict[idx]);
      } else if (idx == dict.length) {
        sb.write(' ');
      }
    }
    prev = bestId;
  }
  return sb.toString().trim();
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
  final noThink = family == 'qwen3' ? ' /no_think' : '';
  return [
    LlamaChatMessage.fromText(
      role: LlamaChatRole.system,
      text: '你是漫畫翻譯。將輸入的漫畫對白翻成自然口語的$langName，只輸出譯文，不要解釋。$glossaryHint',
    ),
    LlamaChatMessage.fromText(role: LlamaChatRole.user, text: '$text$noThink'),
  ];
}

/// 本機模型下載、管理、模組化 ONNX OCR（PP-OCRv5/v6 + MangaOCR + CTC + RT-DETR）與 GGUF 翻譯總控
class LocalMangaModels extends ChangeNotifier {
  LocalMangaModels._();
  static final instance = LocalMangaModels._();

  static http.Client httpClient = http.Client();

  final _progress = <String, ({int received, int total})>{};
  final _cancelFlags = <String, bool>{};
  final _installedCache = <String, bool>{};
  final _diskBytes = <String, int>{};
  int _customGgufBytes = 0;
  bool _scanned = false;

  /// 最近一次本機辨識耗時與加速後端紀錄（顯示於「加速與並行設定」）
  String? lastOcrRecord;

  /// ONNX Runtime 會話快取（依 modelId/檔案路徑重用）
  final _sessions = <String, OrtSession>{};
  final _dicts = <String, List<String>>{};
  String _loadedAccel = '';

  /// llamadart 本機 GGUF 引擎
  LlamaEngine? _llmEngine;
  String? _loadedLlmPath;
  Future<void> _llmLock = Future.value();

  ({int received, int total})? downloadProgress(String id) => _progress[id];
  bool isDownloading(String id) => _progress.containsKey(id);
  bool isInstalledSync(String id) => _installedCache[id] == true;
  int diskBytesSync(String id) => _diskBytes[id] ?? 0;
  bool get scanned => _scanned;

  int get totalInstalledBytes {
    var sum = _customGgufBytes;
    for (final v in _diskBytes.values) {
      sum += v;
    }
    return sum;
  }

  static String get selectedDetectorId {
    final v = AppStore.instance.getS('mangaLocalDetId');
    return detModels.any((m) => m.id == v) ? v : detModels.first.id;
  }

  static String get selectedLlmId {
    final v = AppStore.instance.getS('mangaLocalLlmId');
    return v.isEmpty ? localLlmModels.first.id : v;
  }

  static String get customGgufPath => AppStore.instance.getS('mangaCustomGgufPath').trim();

  static String get hfMirrorHost =>
      AppStore.instance.get<bool?>('mangaUseHfMirror') == true ? 'hf-mirror.com' : 'huggingface.co';

  static bool get useHfMirror => AppStore.instance.get<bool?>('mangaUseHfMirror') ?? false;

  /// 本機辨識加速模式：'auto'（CoreML 優先，退回 CPU）| 'coreml' | 'cpu'
  static String get ocrAccel {
    final v = AppStore.instance.getS('mangaOcrAccel');
    return (v == 'coreml' || v == 'cpu') ? v : 'auto';
  }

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

  Future<bool> isInstalled(LocalModelSpec spec) async {
    try {
      final d = await _dirOf(spec);
      var bytes = 0;
      for (final f in spec.files) {
        final file = File('${d.path}/${f.fileName}');
        if (!await file.exists()) {
          _installedCache[spec.id] = false;
          _diskBytes[spec.id] = 0;
          return false;
        }
        final len = await file.length();
        if (len < 128) {
          _installedCache[spec.id] = false;
          _diskBytes[spec.id] = 0;
          return false;
        }
        bytes += len;
      }
      _installedCache[spec.id] = true;
      _diskBytes[spec.id] = bytes;
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> refreshInstalled() async {
    for (final m in allLocalModels) {
      await isInstalled(m);
    }
    _customGgufBytes = 0;
    final cp = customGgufPath;
    if (cp.isNotEmpty) {
      try {
        final f = File(cp);
        if (await f.exists()) _customGgufBytes = await f.length();
      } catch (_) {}
    }
    _scanned = true;
    notifyListeners();
  }

  /// 下載模型（支援多備援 URL、進度回報、取消、原子寫入）
  Future<void> download(LocalModelSpec spec) async {
    if (isDownloading(spec.id)) return;
    _cancelFlags[spec.id] = false;
    final approxTotal = spec.files.fold<int>(0, (a, f) => a + f.approxBytes);
    _progress[spec.id] = (received: 0, total: approxTotal);
    notifyListeners();

    final dir = await _dirOf(spec);
    final hfBase = 'https://$hfMirrorHost';
    var completedBytes = 0;
    try {
      for (final f in spec.files) {
        if (_cancelFlags[spec.id] == true) throw Exception('已取消下載');
        final dst = File('${dir.path}/${f.fileName}');
        if (await dst.exists() && await dst.length() >= 128) {
          completedBytes += await dst.length();
          _progress[spec.id] = (received: completedBytes, total: math.max(approxTotal, completedBytes));
          notifyListeners();
          continue;
        }
        Object? lastErr;
        var ok = false;
        for (final rawUrl in f.urls) {
          final url = rawUrl.replaceAll('{hf}', hfBase);
          try {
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
            ok = true;
            break;
          } catch (e) {
            if (_cancelFlags[spec.id] == true) rethrow;
            lastErr = e;
          }
        }
        if (!ok) throw lastErr ?? Exception('下載 ${f.fileName} 失敗');
        completedBytes += await dst.length();
      }
      _installedCache[spec.id] = true;
      _diskBytes[spec.id] = completedBytes;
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
    if (spec.category == 'llm') {
      await unloadLlm();
    } else {
      await unloadOcr();
    }
    try {
      final d = await _dirOf(spec);
      if (await d.exists()) await d.delete(recursive: true);
    } catch (_) {}
    _installedCache[spec.id] = false;
    _diskBytes[spec.id] = 0;
    notifyListeners();
  }

  Future<void> setCustomGguf(String sourcePath) async {
    final src = File(sourcePath);
    if (!await src.exists()) throw Exception('找不到選擇的模型檔案');
    final d = Directory('${(await _rootDir()).path}/custom');
    if (!await d.exists()) await d.create(recursive: true);
    final name = sourcePath.split(RegExp(r'[/\\]')).last;
    final dst = File('${d.path}/$name');
    if (src.path != dst.path) await src.copy(dst.path);
    await unloadLlm();
    _customGgufBytes = await dst.length();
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
    _customGgufBytes = 0;
    await AppStore.instance.set('mangaCustomGgufPath', '');
    if (selectedLlmId == 'custom') {
      await AppStore.instance.set('mangaLocalLlmId', localLlmModels.first.id);
    }
    notifyListeners();
  }

  Future<({String path, String family, String label})> resolveSelectedLlm() async {
    final id = selectedLlmId;
    if (id == 'custom') {
      final p = customGgufPath;
      if (p.isEmpty || !await File(p).exists()) {
        throw Exception('尚未匯入自訂 GGUF 模型，請到「模型管理 → 離線翻譯」下載或匯入');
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
      throw Exception('尚未下載「${spec.name}」，請到「模型管理 → 離線翻譯」下載');
    }
    final d = await _dirOf(spec);
    return (path: '${d.path}/${spec.files.first.fileName}', family: spec.family, label: spec.name);
  }

  /// =========================
  /// ONNX Session 載入（支援 CoreML / CPU 加速與執行緒數）
  /// =========================

  OrtSessionOptions _sessionOptions({bool allowCoreMl = true}) {
    final accel = ocrAccel;
    final threads = AppStore.instance.get<int?>('mangaOcrThreads') ?? 0;
    final providers = switch (accel) {
      'cpu' => const [OrtProvider.CPU],
      'coreml' => allowCoreMl ? const [OrtProvider.CORE_ML, OrtProvider.CPU] : const [OrtProvider.CPU],
      _ => allowCoreMl && Platform.isIOS ? const [OrtProvider.CORE_ML, OrtProvider.CPU] : const [OrtProvider.CPU],
    };
    return OrtSessionOptions(
      providers: providers,
      intraOpNumThreads: threads > 0 ? threads : null,
    );
  }

  Future<OrtSession> _getSession(String key, String path, {bool allowCoreMl = true}) async {
    final accel = ocrAccel;
    if (_loadedAccel.isNotEmpty && _loadedAccel != accel) {
      await unloadOcr();
    }
    _loadedAccel = accel;
    final hit = _sessions[key];
    if (hit != null) return hit;
    final ort = OnnxRuntime();
    try {
      final s = await ort.createSession(path, options: _sessionOptions(allowCoreMl: allowCoreMl));
      return _sessions[key] = s;
    } catch (_) {
      // 若特定模型不支援 CoreML 算子，自動退回純 CPU
      final s = await ort.createSession(path, options: OrtSessionOptions(providers: const [OrtProvider.CPU]));
      return _sessions[key] = s;
    }
  }

  Future<List<String>> _getDict(String key, String path) async {
    final hit = _dicts[key];
    if (hit != null) return hit;
    final text = await File(path).readAsString();
    return _dicts[key] = text.split(RegExp(r'\r?\n'));
  }

  /// 模組化本機離線 OCR 管線：
  /// 偵測器（PP-OCRv5 / PP-OCRv6 / CTD / RT-DETR）→ 選用 RT-DETR 對白過濾 → 對應語言辨識器（MangaOCR 或 PP-OCR CTC）
  Future<List<({String text, double x, double y, double w, double h, bool vertical})>> runOfflineMangaOcr(
    Uint8List rgba,
    int imgW,
    int imgH, {
    String sourceLang = 'auto',
    bool dialogueOnly = false,
  }) async {
    final sw = Stopwatch()..start();

    // 1. 選擇已安裝的文字偵測器（優先用使用者選定的偵測器，否則自動找任一已下載的偵測器）
    LocalModelSpec? detSpec;
    final prefDet = detModels.firstWhere((m) => m.id == selectedDetectorId, orElse: () => detModels.first);
    if (await isInstalled(prefDet)) {
      detSpec = prefDet;
    } else {
      for (final m in detModels) {
        if (await isInstalled(m)) {
          detSpec = m;
          break;
        }
      }
    }
    final rtDetrSpec = enhModels.first;
    final hasRtDetr = await isInstalled(rtDetrSpec);
    if (detSpec == null && !hasRtDetr) {
      throw Exception('尚未下載文字偵測模型，請到「模型管理 → 文字偵測」下載 PP-OCRv5 mobile（4.8 MB）');
    }

    // 2. 選擇對應語言的文字辨識器
    LocalModelSpec? recSpec;
    final wantLang = sourceLang == 'auto' ? 'ja' : sourceLang;
    for (final m in recModels) {
      if (m.langCode == wantLang && await isInstalled(m)) {
        recSpec = m;
        break;
      }
    }
    if (recSpec == null) {
      for (final m in recModels) {
        if (await isInstalled(m)) {
          recSpec = m;
          break;
        }
      }
    }
    if (recSpec == null) {
      throw Exception('尚未下載文字辨識模型，請到「模型管理 → 文字辨識」下載對應語言模型');
    }

    // 3. 執行偵測器取得候選文字／氣泡框
    var boxes = <({double x, double y, double w, double h})>[];
    if (detSpec != null) {
      final d = await _dirOf(detSpec);
      if (detSpec.family == 'ctd') {
        final s = await _getSession(detSpec.id, '${d.path}/${detSpec.files.first.fileName}');
        boxes = await _runCtdDetector(s, rgba, imgW, imgH);
      } else {
        final s = await _getSession(detSpec.id, '${d.path}/${detSpec.files.first.fileName}');
        boxes = await _runDbNetDetector(s, rgba, imgW, imgH);
      }
    }

    // 4. 若安裝了 RT-DETR INT8：用於「僅翻對白氣泡」過濾，或在沒有獨立偵測器時直接當氣泡偵測器
    if (hasRtDetr && (dialogueOnly || detSpec == null)) {
      final rd = await _dirOf(rtDetrSpec);
      final rs = await _getSession(rtDetrSpec.id, '${rd.path}/${rtDetrSpec.files.first.fileName}');
      final rtdetr = await _runRtDetr(rs, rgba, imgW, imgH);
      if (detSpec == null) {
        boxes = [
          for (final b in rtdetr)
            if (!dialogueOnly || b.label == 0 || b.label == 1) (x: b.x, y: b.y, w: b.w, h: b.h),
        ];
      } else if (dialogueOnly) {
        boxes = filterBoxesByDialogueBubbles(boxes, rtdetr);
      }
    }

    if (boxes.isEmpty) {
      sw.stop();
      _recordTiming(sw.elapsedMilliseconds);
      return const [];
    }

    // 5. 若是行級偵測（PP-OCRv5 / v6），先依相鄰氣泡合併再送辨識（或逐行辨識後交給下游）
    final isJp = recSpec.langCode == 'ja';
    if (detSpec != null && detSpec.family == 'ppocr_det' && isJp) {
      boxes = _mergeAdjacentVerticalBoxes(boxes);
    }

    // 右→左（日漫）或上→下排序
    boxes.sort((a, b) {
      final bandA = (a.y * 4).floor();
      final bandB = (b.y * 4).floor();
      if (bandA != bandB) return bandA.compareTo(bandB);
      return isJp ? b.x.compareTo(a.x) : a.x.compareTo(b.x);
    });

    // 6. 執行文字辨識器
    final rd = await _dirOf(recSpec);
    final out = <({String text, double x, double y, double w, double h, bool vertical})>[];
    if (recSpec.family == 'manga_ocr') {
      final enc = await _getSession('${recSpec.id}_enc', '${rd.path}/encoder.onnx');
      final dec = await _getSession('${recSpec.id}_dec', '${rd.path}/decoder.onnx', allowCoreMl: false);
      final vocab = await _getDict('${recSpec.id}_vocab', '${rd.path}/vocab.txt');
      for (final b in boxes) {
        final text = await _recognizeMangaOcrCrop(enc, dec, vocab, rgba, imgW, imgH, b.x, b.y, b.w, b.h);
        if (text.isEmpty) continue;
        out.add((text: text, x: b.x, y: b.y, w: b.w, h: b.h, vertical: b.h > b.w * 1.15));
      }
    } else {
      final rec = await _getSession(recSpec.id, '${rd.path}/rec.onnx');
      final dict = await _getDict('${recSpec.id}_dict', '${rd.path}/dict.txt');
      for (final b in boxes) {
        final text = await _recognizeCtcCrop(rec, dict, recSpec.inputHeight, rgba, imgW, imgH, b.x, b.y, b.w, b.h);
        if (text.isEmpty) continue;
        out.add((text: text, x: b.x, y: b.y, w: b.w, h: b.h, vertical: b.h > b.w * 1.35 && recSpec.langCode == 'zh'));
      }
    }

    sw.stop();
    _recordTiming(sw.elapsedMilliseconds);
    return out;
  }

  void _recordTiming(int ms) {
    final backend = ocrAccel == 'cpu' ? 'CPU' : (Platform.isIOS ? 'CoreML / 自動' : 'CPU');
    lastOcrRecord = '上次耗時 $ms ms · $backend';
    notifyListeners();
  }

  /// 合併 PP-OCR DBNet 檢出的相鄰日漫直排欄位成同一個氣泡，讓 manga-ocr 一次讀整段對白
  static List<({double x, double y, double w, double h})> _mergeAdjacentVerticalBoxes(
    List<({double x, double y, double w, double h})> boxes,
  ) {
    if (boxes.length <= 1) return boxes;
    final parent = List<int>.generate(boxes.length, (i) => i);
    int find(int x) => parent[x] == x ? x : (parent[x] = find(parent[x]));
    void unite(int a, int b) {
      final ra = find(a), rb = find(b);
      if (ra != rb) parent[ra] = rb;
    }

    for (var i = 0; i < boxes.length; i++) {
      for (var j = i + 1; j < boxes.length; j++) {
        final a = boxes[i], b = boxes[j];
        final xGap = math.max(0.0, math.max(a.x - (b.x + b.w), b.x - (a.x + a.w)));
        final yGap = math.max(0.0, math.max(a.y - (b.y + b.h), b.y - (a.y + a.h)));
        final refW = math.max(a.w, b.w);
        final refH = math.max(a.h, b.h);
        if (xGap <= math.max(refW * 1.1, 0.028) && yGap <= math.max(refH * 0.45, 0.018)) {
          unite(i, j);
        }
      }
    }

    final groups = <int, List<int>>{};
    for (var i = 0; i < boxes.length; i++) {
      groups.putIfAbsent(find(i), () => []).add(i);
    }
    return [
      for (final idxs in groups.values)
        () {
          var minX = 1.0, minY = 1.0, maxR = 0.0, maxB = 0.0;
          for (final i in idxs) {
            final b = boxes[i];
            if (b.x < minX) minX = b.x;
            if (b.y < minY) minY = b.y;
            if (b.x + b.w > maxR) maxR = b.x + b.w;
            if (b.y + b.h > maxB) maxB = b.y + b.h;
          }
          return (x: minX, y: minY, w: (maxR - minX).clamp(0.01, 1.0), h: (maxB - minY).clamp(0.01, 1.0));
        }(),
    ];
  }

  Future<List<({double x, double y, double w, double h})>> _runCtdDetector(
    OrtSession det,
    Uint8List rgba,
    int imgW,
    int imgH,
  ) async {
    const detSize = 1024;
    final scale = math.min(detSize / imgW, detSize / imgH);
    final newW = (imgW * scale).round().clamp(1, detSize);
    final newH = (imgH * scale).round().clamp(1, detSize);
    final detBuf = _buildDetectorTensor(rgba, imgW, imgH, detSize, newW, newH);
    final detIn = await OrtValue.fromList(detBuf, [1, 3, detSize, detSize]);
    Map<String, OrtValue>? detOuts;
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
      final parsed = parseComicDetections(flat, blksVal.shape, newW, newH);
      return [for (final b in parsed) (x: b.x, y: b.y, w: b.w, h: b.h)];
    } finally {
      await detIn.dispose();
      if (detOuts != null) {
        for (final v in detOuts.values) {
          await v.dispose();
        }
      }
    }
  }

  Future<List<({double x, double y, double w, double h})>> _runDbNetDetector(
    OrtSession det,
    Uint8List rgba,
    int imgW,
    int imgH,
  ) async {
    const maxSide = 960;
    final ratio = math.min(1.0, maxSide / math.max(imgW, imgH));
    final rw = math.max(32, ((imgW * ratio) / 32).round() * 32);
    final rh = math.max(32, ((imgH * ratio) / 32).round() * 32);
    final plane = rw * rh;
    final buf = Float32List(3 * plane);
    const meanR = 0.485, meanG = 0.456, meanB = 0.406;
    const stdR = 0.229, stdG = 0.224, stdB = 0.225;
    final sx = imgW / rw;
    final sy = imgH / rh;
    for (var y = 0; y < rh; y++) {
      final srcRow = (y * sy).floor().clamp(0, imgH - 1) * imgW;
      final dstRow = y * rw;
      for (var x = 0; x < rw; x++) {
        final p = (srcRow + (x * sx).floor().clamp(0, imgW - 1)) * 4;
        final d = dstRow + x;
        buf[d] = (rgba[p] / 255.0 - meanR) / stdR;
        buf[plane + d] = (rgba[p + 1] / 255.0 - meanG) / stdG;
        buf[2 * plane + d] = (rgba[p + 2] / 255.0 - meanB) / stdB;
      }
    }
    final inp = await OrtValue.fromList(buf, [1, 3, rh, rw]);
    Map<String, OrtValue>? outs;
    try {
      outs = await det.run({det.inputNames.first: inp});
      final outVal = outs.values.first;
      final flat = (await outVal.asFlattenedList()).cast<num>();
      final outH = outVal.shape.length >= 4 ? outVal.shape[2] : rh;
      final outW = outVal.shape.length >= 4 ? outVal.shape[3] : rw;
      final boxes = parseDbNetProbMap(flat, outW, outH);
      return [for (final b in boxes) (x: b.x, y: b.y, w: b.w, h: b.h)];
    } finally {
      await inp.dispose();
      if (outs != null) {
        for (final v in outs.values) {
          await v.dispose();
        }
      }
    }
  }

  Future<List<({double x, double y, double w, double h, int label, double score})>> _runRtDetr(
    OrtSession det,
    Uint8List rgba,
    int imgW,
    int imgH,
  ) async {
    const size = 640;
    const plane = size * size;
    final rgb = Float32List(3 * plane);
    final sx = imgW / size;
    final sy = imgH / size;
    for (var y = 0; y < size; y++) {
      final srcRow = (y * sy).floor().clamp(0, imgH - 1) * imgW;
      final dstRow = y * size;
      for (var x = 0; x < size; x++) {
        final p = (srcRow + (x * sx).floor().clamp(0, imgW - 1)) * 4;
        final d = dstRow + x;
        rgb[d] = rgba[p] / 255.0;
        rgb[plane + d] = rgba[p + 1] / 255.0;
        rgb[2 * plane + d] = rgba[p + 2] / 255.0;
      }
    }
    final imgIn = await OrtValue.fromList(rgb, [1, 3, size, size]);
    final szIn = await OrtValue.fromList(Int64List.fromList([imgW, imgH]), [1, 2]);
    Map<String, OrtValue>? outs;
    try {
      outs = await det.run({'images': imgIn, 'orig_target_sizes': szIn});
      final labels = (await outs['labels']!.asFlattenedList()).cast<num>();
      final boxes = (await outs['boxes']!.asFlattenedList()).cast<num>();
      final scores = (await outs['scores']!.asFlattenedList()).cast<num>();
      return parseRtDetrBoxes(labels, boxes, scores, imgW, imgH);
    } finally {
      await imgIn.dispose();
      await szIn.dispose();
      if (outs != null) {
        for (final v in outs.values) {
          await v.dispose();
        }
      }
    }
  }

  Future<String> _recognizeCtcCrop(
    OrtSession rec,
    List<String> dict,
    int targetH,
    Uint8List rgba,
    int imgW,
    int imgH,
    double x,
    double y,
    double w,
    double h,
  ) async {
    final x0 = (x.clamp(0.0, 1.0) * imgW).floor();
    final y0 = (y.clamp(0.0, 1.0) * imgH).floor();
    final cw = math.max(1, (w * imgW).ceil().clamp(1, imgW - x0));
    final ch = math.max(1, (h * imgH).ceil().clamp(1, imgH - y0));
    final rotate = ch > cw * 1.5;
    final effW = rotate ? ch : cw;
    final effH = rotate ? cw : ch;
    final targetW = math.max(targetH, (effW * targetH / effH).round()).clamp(targetH, 960);

    final plane = targetH * targetW;
    final buf = Float32List(3 * plane);
    for (var dy = 0; dy < targetH; dy++) {
      final dstRow = dy * targetW;
      for (var dx = 0; dx < targetW; dx++) {
        final u = (dx + 0.5) / targetW;
        final v = (dy + 0.5) / targetH;
        // 若原框是直排，逆時針轉 90 度變橫排送入 CTC 辨識器
        final sx = rotate
            ? (x0 + (1.0 - v) * cw).floor().clamp(0, imgW - 1)
            : (x0 + u * cw).floor().clamp(0, imgW - 1);
        final sy = rotate
            ? (y0 + u * ch).floor().clamp(0, imgH - 1)
            : (y0 + v * ch).floor().clamp(0, imgH - 1);
        final p = (sy * imgW + sx) * 4;
        final d = dstRow + dx;
        buf[d] = (rgba[p] / 255.0 - 0.5) * 2.0;
        buf[plane + d] = (rgba[p + 1] / 255.0 - 0.5) * 2.0;
        buf[2 * plane + d] = (rgba[p + 2] / 255.0 - 0.5) * 2.0;
      }
    }

    final inp = await OrtValue.fromList(buf, [1, 3, targetH, targetW]);
    Map<String, OrtValue>? outs;
    try {
      outs = await rec.run({rec.inputNames.first: inp});
      final outVal = outs.values.first;
      final flat = (await outVal.asFlattenedList()).cast<num>();
      final steps = outVal.shape.length >= 3 ? outVal.shape[1] : 0;
      final vocabSize = outVal.shape.last;
      return decodeCtcLogits(flat, steps, vocabSize, dict);
    } finally {
      await inp.dispose();
      if (outs != null) {
        for (final v in outs.values) {
          await v.dispose();
        }
      }
    }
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

  Future<String> _recognizeMangaOcrCrop(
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

      final ids = <int>[2]; // [CLS]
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
            if (encMask != null) feed['encoder_attention_mask'] = encMask;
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
            if (bestId == 3 || bestId == 0) break;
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
    final sessions = _sessions.values.toList();
    _sessions.clear();
    _dicts.clear();
    for (final s in sessions) {
      try {
        await s.close();
      } catch (_) {}
    }
  }

  /// ==============================
  /// 本機離線翻譯小模型（GGUF）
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
