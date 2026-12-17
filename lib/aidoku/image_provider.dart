// 需要書源自己處理（重組打亂的切片）的漫畫圖片：下載 → 交給書源的 process_page_image → 顯示。

import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'aidoku_manager.dart';
import 'runtime.dart';

/// 章節圖片行的第三欄：「P:{頁面 context JSON}」代表這張圖要交給書源處理
const aidokuProcessMark = 'P:';

/// 處理完的圖，記在記憶體（同一張圖來回翻頁不用重算）
final _processed = <String, Uint8List>{};
final _order = <String>[];

class AidokuProcessedImage extends ImageProvider<AidokuProcessedImage> {
  final String sourceId;
  final String url;
  final Map<String, String> headers;
  final Map<String, String>? context;
  const AidokuProcessedImage(this.sourceId, this.url, this.headers, this.context);

  @override
  Future<AidokuProcessedImage> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(AidokuProcessedImage key, ImageDecoderCallback decode) {
    final chunks = StreamController<ImageChunkEvent>();
    return MultiFrameImageStreamCompleter(codec: _load(decode, chunks), chunkEvents: chunks.stream, scale: 1, debugLabel: url);
  }

  Future<ui.Codec> _load(ImageDecoderCallback decode, StreamController<ImageChunkEvent> chunks) async {
    try {
      final bytes = await processedBytes(sourceId, url, headers, context,
          onProgress: (got, total) => chunks.add(ImageChunkEvent(cumulativeBytesLoaded: got, expectedTotalBytes: total)));
      return await decode(await ui.ImmutableBuffer.fromUint8List(bytes));
    } finally {
      unawaited(chunks.close());
    }
  }

  @override
  bool operator ==(Object other) => other is AidokuProcessedImage && other.sourceId == sourceId && other.url == url;

  @override
  int get hashCode => Object.hash(sourceId, url);
}

/// 下載並交給書源處理，回傳圖檔位元組
Future<Uint8List> processedBytes(String sourceId, String url, Map<String, String> headers, Map<String, String>? context,
    {void Function(int got, int? total)? onProgress}) async {
  final hit = _processed[url];
  if (hit != null) return hit;
  final req = {'User-Agent': AidokuRuntime.defaultUA, ...headers};
  final ua = VerifiedHosts.uaFor(url);
  if (ua != null) req['User-Agent'] = ua;
  final resp = onProgress == null
      ? await AidokuRuntime.client.get(Uri.parse(url), headers: req)
      : await AidokuManager.fetchProgress(url, req, onProgress);
  if (resp.statusCode >= 400) throw Exception('圖片下載失敗（HTTP ${resp.statusCode}）');
  final rt = await AidokuManager.instance.runtime(sourceId);
  final out = await rt.processPageImage(resp.bodyBytes,
      code: resp.statusCode, headers: resp.headers, url: url, requestHeaders: req, context: context);
  _processed[url] = out;
  _order.add(url);
  if (_order.length > 30) _processed.remove(_order.removeAt(0));
  return out;
}

/// 解析章節圖片行的第三欄：不是處理標記回傳 null；是的話回傳 (頁面 context 或 null)
(Map<String, String>?,)? parseProcessMark(String field) {
  if (!field.startsWith(aidokuProcessMark)) return null;
  try {
    final j = jsonDecode(field.substring(aidokuProcessMark.length));
    if (j is Map) return (j.map((k, v) => MapEntry('$k', '$v')),);
  } catch (_) {}
  return (null,);
}

/// Aidoku 書源的一般圖片（封面、漫畫頁、插圖）：用書源的請求設定（Referer 等）、
/// 系統網路層和驗證後的 Cookie／UA 下載，不會被 Cloudflare 當成機器人擋掉。
class AidokuNetImage extends ImageProvider<AidokuNetImage> {
  final String sourceId;
  final String url;
  final Map<String, String> headers;

  /// 先問書源這張圖要帶什麼標頭（get_image_request）
  final bool askSource;
  const AidokuNetImage(this.sourceId, this.url, {this.headers = const {}, this.askSource = true});

  @override
  Future<AidokuNetImage> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(AidokuNetImage key, ImageDecoderCallback decode) {
    final chunks = StreamController<ImageChunkEvent>();
    return MultiFrameImageStreamCompleter(codec: _load(decode, chunks), chunkEvents: chunks.stream, scale: 1, debugLabel: url);
  }

  Future<ui.Codec> _load(ImageDecoderCallback decode, StreamController<ImageChunkEvent> chunks) async {
    try {
      return await _loadInner(decode, chunks);
    } finally {
      unawaited(chunks.close());
    }
  }

  Future<ui.Codec> _loadInner(ImageDecoderCallback decode, StreamController<ImageChunkEvent> chunks) async {
    var h = headers;
    if (askSource) {
      try {
        final rt = await AidokuManager.instance.runtime(sourceId);
        if (rt.has('get_image_request')) {
          final (_, hh) = await rt.imageRequest(url, null);
          h = {...hh, ...headers};
        }
      } catch (_) {}
    }
    if (!h.keys.any((k) => k.toLowerCase() == 'referer')) {
      final s = AidokuManager.instance.byId(sourceId);
      if (s != null && s.urls.isNotEmpty) h = {...h, 'Referer': '${s.urls.first}/'};
    }
    final resp = await AidokuManager.fetchProgress(
        url, h, (got, total) => chunks.add(ImageChunkEvent(cumulativeBytesLoaded: got, expectedTotalBytes: total)));
    if (resp.statusCode >= 400 || resp.bodyBytes.isEmpty) throw Exception('圖片下載失敗（HTTP ${resp.statusCode}）');
    return decode(await ui.ImmutableBuffer.fromUint8List(resp.bodyBytes));
  }

  @override
  bool operator ==(Object other) => other is AidokuNetImage && other.sourceId == sourceId && other.url == url;

  @override
  int get hashCode => Object.hash('net', sourceId, url);
}
