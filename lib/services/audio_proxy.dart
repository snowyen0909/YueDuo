// App 內建本機音訊串流代理（手機端版的 /listen 中繼）：
// - 上游只發一條乾淨的普通 GET（不送挑剔的 Range: bytes=0-1），失敗自動去掉多餘標頭與改試 IPv4
// - 讀取開頭 32 bytes 依真實魔術數（magic bytes）修正錯誤的 Content-Type（如番茄聽書回 video/mp4 實為 MP3）
// - 在 127.0.0.1 開啟本機 HTTP 服務並補上正確副檔名（/audio_N.mp3 或 .m4a），邊下邊寫檔邊提供 iOS AVPlayer 串流與 206 Range 拖曳

import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:path_provider/path_provider.dart';

/// 依音檔開頭位元組（magic bytes）判斷真實格式，避免某些 CDN
/// 回傳錯誤的 Content-Type（例如 video/mp4 但內容實際是 MP3）導致 iOS AVPlayer 拒絕播放。
(String mime, String ext) sniffAudioFormat(List<int> head, String? serverMime, String path) {
  if (head.length >= 3 && head[0] == 0x49 && head[1] == 0x44 && head[2] == 0x33) {
    return ('audio/mpeg', 'mp3'); // ID3
  }
  if (head.length >= 2 && head[0] == 0xFF && (head[1] & 0xE0) == 0xE0) {
    // 區分 MPEG Audio (MP3: layer != 0) 與 ADTS AAC (layer == 0)
    final layer = (head[1] >> 1) & 0x03;
    return layer == 0 ? ('audio/aac', 'aac') : ('audio/mpeg', 'mp3');
  }
  if (head.length >= 8 && head[4] == 0x66 && head[5] == 0x74 && head[6] == 0x79 && head[7] == 0x70) {
    return ('audio/mp4', 'm4a'); // ISO BMFF ftyp (m4a / mp4 / m4s)
  }
  if (head.length >= 4 && head[0] == 0x4F && head[1] == 0x67 && head[2] == 0x67 && head[3] == 0x53) {
    return ('audio/ogg', 'ogg'); // OggS
  }
  if (head.length >= 4 && head[0] == 0x66 && head[1] == 0x4C && head[2] == 0x61 && head[3] == 0x43) {
    return ('audio/flac', 'flac'); // fLaC
  }
  if (head.length >= 12 &&
      head[0] == 0x52 && head[1] == 0x49 && head[2] == 0x46 && head[3] == 0x46 &&
      head[8] == 0x57 && head[9] == 0x41 && head[10] == 0x56 && head[11] == 0x45) {
    return ('audio/wav', 'wav'); // RIFF WAVE
  }
  final extMatch = RegExp(r'\.(mp3|m4a|m4s|aac|mp4|ogg|opus|flac|wav)$', caseSensitive: false).firstMatch(path);
  final pathExt = extMatch?.group(1)?.toLowerCase();
  if (pathExt != null) {
    return switch (pathExt) {
      'm4a' || 'm4s' || 'mp4' => ('audio/mp4', 'm4a'),
      'aac' => ('audio/aac', 'aac'),
      'ogg' || 'opus' => ('audio/ogg', 'ogg'),
      'flac' => ('audio/flac', 'flac'),
      'wav' => ('audio/wav', 'wav'),
      _ => ('audio/mpeg', 'mp3'),
    };
  }
  final ct = (serverMime ?? '').split(';').first.trim().toLowerCase();
  if (ct.startsWith('audio/')) {
    if (ct.contains('mp4') || ct.contains('m4a')) return ('audio/mp4', 'm4a');
    if (ct.contains('aac')) return ('audio/aac', 'aac');
    if (ct.contains('ogg')) return ('audio/ogg', 'ogg');
    if (ct.contains('flac')) return ('audio/flac', 'flac');
    if (ct.contains('wav')) return ('audio/wav', 'wav');
    return (ct, 'mp3');
  }
  if (ct == 'video/mp4') return ('audio/mp4', 'm4a');
  return ('audio/mpeg', 'mp3');
}

/// 強制使用 IPv4 連線的 HTTP Client（雙棧 4G 網路下某些 CDN 的 IPv6 節點可能異常回傳 404）
http.Client createIpv4Client() {
  final hc = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  hc.connectionFactory = (uri, proxyHost, proxyPort) async {
    final addrs = await InternetAddress.lookup(uri.host, type: InternetAddressType.IPv4);
    final target = addrs.isNotEmpty ? addrs.first : uri.host;
    return Socket.startConnect(target, uri.port);
  };
  return IOClient(hc);
}

/// 單一音軌的本機代理工作階段：上游持續寫檔、本機 HttpServer 隨時供 AVPlayer 讀取與 seek
class AudioProxySession {
  static int _seq = 0;

  final Uri localUri;
  final String mime;
  final String ext;
  final File cacheFile;
  final int? initialTotalLength;
  final HttpServer _server;
  final StreamSubscription<List<int>> _upstreamSub;
  final RandomAccessFile _writeRaf;
  final Completer<bool> _completed = Completer<bool>();

  int _written;
  int? _total;
  bool _done = false;
  bool _closed = false;
  bool _writeRafClosed = false;
  Object? _error;
  final List<Completer<void>> _waiters = [];

  AudioProxySession._({
    required this.localUri,
    required this.mime,
    required this.ext,
    required this.cacheFile,
    required this.initialTotalLength,
    required HttpServer server,
    required StreamSubscription<List<int>> upstreamSub,
    required RandomAccessFile writeRaf,
    required int initialWritten,
  })  : _server = server,
        _upstreamSub = upstreamSub,
        _writeRaf = writeRaf,
        _written = initialWritten,
        _total = initialTotalLength;

  int get writtenBytes => _written;
  int? get totalLength => _total;
  bool get isDone => _done;
  Object? get error => _error;
  Future<bool> get completed => _completed.future;

  /// 開啟上游普通 GET 連線並建立本機 127.0.0.1 代理串流
  static Future<AudioProxySession> open(
    Uri uri, {
    Map<String, String> headers = const {},
    required http.Client primaryClient,
    http.Client? ipv4Client,
    Directory? cacheDir,
    void Function(String msg)? log,
  }) async {
    final attempts = <(String, http.Client, Map<String, String>)>[
      if (headers.isNotEmpty) ('系統網路＋標頭', primaryClient, headers),
      ('系統網路直連', primaryClient, const <String, String>{}),
      if (ipv4Client != null) ('IPv4 直連', ipv4Client, const <String, String>{}),
      if (ipv4Client != null && headers.isNotEmpty) ('IPv4＋標頭', ipv4Client, headers),
    ];

    http.StreamedResponse? resp;
    int? lastStatus;
    Object? lastErr;
    for (final (name, client, h) in attempts) {
      try {
        final req = http.Request('GET', uri);
        if (h.isNotEmpty) req.headers.addAll(h);
        final r = await client.send(req).timeout(const Duration(seconds: 20));
        lastStatus = r.statusCode;
        if (r.statusCode >= 200 && r.statusCode < 300) {
          log?.call('代理上游（$name）：HTTP ${r.statusCode}，CT=${r.headers['content-type'] ?? '?'}，總長=${r.contentLength ?? '?'}');
          resp = r;
          break;
        }
        log?.call('代理上游（$name）：HTTP ${r.statusCode}');
        r.stream.listen(null).cancel().ignore();
      } catch (e) {
        lastErr = e;
        log?.call('代理上游（$name）失敗：$e');
      }
    }
    if (resp == null) {
      if (lastStatus != null && lastStatus >= 400) {
        throw HttpException('HTTP $lastStatus', uri: uri);
      }
      throw lastErr ?? HttpException('HTTP ${lastStatus ?? 0}', uri: uri);
    }

    // 先讀出第一個非空 chunk，拿前 32 bytes 判斷真實音訊格式
    final firstChunk = Completer<List<int>>();
    final buffered = <List<int>>[];
    var streamEnded = false;
    Object? earlyErr;

    late StreamSubscription<List<int>> sub;
    void Function(List<int>)? onDataHandler;
    void Function()? onDoneHandler;
    void Function(Object)? onErrorHandler;

    sub = resp.stream.listen(
      (chunk) {
        if (chunk.isEmpty) return;
        if (!firstChunk.isCompleted) {
          buffered.add(chunk);
          firstChunk.complete(chunk);
          return;
        }
        if (onDataHandler != null) {
          onDataHandler!(chunk);
        } else {
          buffered.add(chunk);
        }
      },
      onDone: () {
        streamEnded = true;
        if (!firstChunk.isCompleted) firstChunk.complete(const []);
        onDoneHandler?.call();
      },
      onError: (Object e) {
        earlyErr = e;
        streamEnded = true;
        if (!firstChunk.isCompleted) firstChunk.completeError(e);
        onErrorHandler?.call(e);
      },
      cancelOnError: true,
    );

    final List<int> headChunk;
    try {
      headChunk = await firstChunk.future.timeout(const Duration(seconds: 20));
    } catch (_) {
      await sub.cancel();
      rethrow;
    }
    if (headChunk.isEmpty) {
      await sub.cancel();
      throw Exception('上游回應內容是空的');
    }

    final head = headChunk.take(32).toList();
    final (mime, ext) = sniffAudioFormat(head, resp.headers['content-type'], uri.path);
    final hex = head.take(8).map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ');
    log?.call('檔頭偵測：[$hex] → $mime（.$ext）');

    final dir = cacheDir ?? await getTemporaryDirectory();
    final id = ++_seq;
    final file = File('${dir.path}/audio_proxy_${DateTime.now().millisecondsSinceEpoch}_$id.$ext');
    final RandomAccessFile writeRaf;
    final HttpServer server;
    try {
      writeRaf = await file.open(mode: FileMode.writeOnly);
      try {
        server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      } catch (_) {
        try {
          await writeRaf.close();
        } catch (_) {}
        rethrow;
      }
    } catch (_) {
      await sub.cancel();
      rethrow;
    }
    final localUri = Uri.parse('http://127.0.0.1:${server.port}/track_$id.$ext');
    final contentLen = (resp.contentLength != null && resp.contentLength! > 0) ? resp.contentLength : null;

    final session = AudioProxySession._(
      localUri: localUri,
      mime: mime,
      ext: ext,
      cacheFile: file,
      initialTotalLength: contentLen,
      server: server,
      upstreamSub: sub,
      writeRaf: writeRaf,
      initialWritten: 0,
    );

    // 序列化寫入，確保不會併發呼叫同一個 RandomAccessFile，並嚴格保持 chunk 順序
    var writeChain = Future<void>.value();
    void enqueueWrite(List<int> data) {
      writeChain = writeChain.then((_) async {
        if (session._closed || session._writeRafClosed) return;
        try {
          await session._writeRaf.writeFrom(data);
          session._written += data.length;
          session._wakeAll();
        } catch (e) {
          await session._finishWrite(error: e);
        }
      });
    }

    // 先把開啟檔案與 bind 期間累積的 chunk 全數排入寫入佇列，再切換即時寫入
    final initialChunks = List<List<int>>.from(buffered);
    buffered.clear();
    for (final c in initialChunks) {
      enqueueWrite(c);
    }
    onDataHandler = enqueueWrite;
    onDoneHandler = () {
      writeChain = writeChain.then((_) => session._finishWrite());
    };
    onErrorHandler = (Object e) {
      writeChain = writeChain.then((_) => session._finishWrite(error: e));
    };

    if (streamEnded) {
      writeChain = writeChain.then((_) => session._finishWrite(error: earlyErr));
    }

    // 等開頭資料寫入完成再開放本機代理連線
    await writeChain;
    server.listen(session._handleRequest, onError: (_) {});
    return session;
  }

  Future<void> _finishWrite({Object? error}) async {
    if (!_writeRafClosed) {
      _writeRafClosed = true;
      try {
        await _writeRaf.flush();
      } catch (_) {}
      try {
        await _writeRaf.close();
      } catch (_) {}
    }
    _markFinished(error: error);
  }

  void _markFinished({Object? error}) {
    if (_done) return;
    _done = true;
    _error = error;
    if (error == null) {
      _total = _written;
    }
    _wakeAll();
    if (!_completed.isCompleted) {
      _completed.complete(error == null && !_closed);
    }
  }

  void _wakeAll() {
    if (_waiters.isEmpty) return;
    final list = List<Completer<void>>.from(_waiters);
    _waiters.clear();
    for (final c in list) {
      if (!c.isCompleted) c.complete();
    }
  }

  Future<void> _waitForData() {
    if (_done || _closed) return Future.value();
    final c = Completer<void>();
    _waiters.add(c);
    return c.future;
  }

  Future<void> _handleRequest(HttpRequest req) async {
    final res = req.response;
    RandomAccessFile? readRaf;
    try {
      if (_closed) {
        res.statusCode = HttpStatus.serviceUnavailable;
        await res.close();
        return;
      }

      final total = _total;
      final rangeHeader = req.headers.value(HttpHeaders.rangeHeader);
      int start = 0;
      int? end;
      var isRange = false;

      if (rangeHeader != null && total != null && total > 0) {
        final m = RegExp(r'bytes=(\d*)-(\d*)').firstMatch(rangeHeader);
        if (m != null) {
          isRange = true;
          final sStr = m.group(1)!;
          final eStr = m.group(2)!;
          if (sStr.isEmpty && eStr.isNotEmpty) {
            final suffix = int.tryParse(eStr) ?? 0;
            start = (total - suffix).clamp(0, total - 1);
            end = total - 1;
          } else {
            start = int.tryParse(sStr) ?? 0;
            end = eStr.isEmpty ? total - 1 : (int.tryParse(eStr) ?? (total - 1));
          }
          if (start >= total) {
            res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
            res.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$total');
            await res.close();
            return;
          }
          if (end >= total) end = total - 1;
        }
      }

      res.headers.set(HttpHeaders.contentTypeHeader, mime);
      if (total != null && total > 0) {
        res.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        if (isRange && end != null) {
          res.statusCode = HttpStatus.partialContent;
          res.headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-$end/$total');
          res.contentLength = end - start + 1;
        } else {
          res.statusCode = HttpStatus.ok;
          res.contentLength = total;
        }
      } else {
        res.statusCode = HttpStatus.ok;
      }

      if (req.method == 'HEAD') {
        await res.close();
        return;
      }

      readRaf = await cacheFile.open(mode: FileMode.read);
      var pos = start;
      final limit = end != null ? end + 1 : total;

      while (!_closed) {
        if (limit != null && pos >= limit) break;
        if (pos < _written) {
          final avail = _written - pos;
          final want = limit != null ? (limit - pos) : avail;
          final take = (want < avail ? want : avail).clamp(1, 65536);
          await readRaf.setPosition(pos);
          final data = await readRaf.read(take);
          if (data.isEmpty) {
            if (_done) break;
            await _waitForData();
            continue;
          }
          res.add(data);
          pos += data.length;
          // 定期 flush 避免記憶體堆積，也讓 AVPlayer 立刻拿到資料開播
          if (pos - start <= 131072 || (pos % 262144) < 65536) {
            await res.flush();
          }
        } else {
          if (_done) break;
          await _waitForData();
        }
      }
      if (_error == null) {
        await res.flush();
      }
      await res.close();
    } catch (_) {
      // AVPlayer 拖曳進度條或關閉播放器時會主動中斷連線，屬正常行為
      try {
        await res.close();
      } catch (_) {}
    } finally {
      try {
        await readRaf?.close();
      } catch (_) {}
    }
  }

  Future<void> close({bool deleteFile = true}) async {
    if (_closed) return;
    _closed = true;
    _wakeAll();
    if (!_completed.isCompleted) {
      _completed.complete(false);
    }
    try {
      await _upstreamSub.cancel();
    } catch (_) {}
    try {
      await _server.close(force: true);
    } catch (_) {}
    if (!_writeRafClosed) {
      _writeRafClosed = true;
      try {
        await _writeRaf.close();
      } catch (_) {}
    }
    if (deleteFile) {
      try {
        if (await cacheFile.exists()) await cacheFile.delete();
      } catch (_) {}
    }
  }
}
