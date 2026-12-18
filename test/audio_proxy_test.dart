import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:legado_flutter/services/audio_proxy.dart';

void main() {
  test('本機代理修正錯誤 MIME、補上副檔名並提供單一上游 GET 與 206 Range 串流', () async {
    final payload = List<int>.generate(8192, (i) => i & 0xFF);
    payload[0] = 0xFF;
    payload[1] = 0xFB;
    payload[2] = 0xD4;
    payload[3] = 0x64;

    var upstreamHits = 0;
    final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => upstream.close(force: true));

    upstream.listen((req) async {
      upstreamHits++;
      req.response.statusCode = HttpStatus.ok;
      // 刻意模擬番茄聽書：無副檔名網址卻回報 video/mp4
      req.response.headers.set(HttpHeaders.contentTypeHeader, 'video/mp4');
      req.response.contentLength = payload.length;
      req.response.add(payload);
      await req.response.close();
    });

    final tmpDir = await Directory.systemTemp.createTemp('audio_proxy_test_');
    addTearDown(() async {
      if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
    });

    final client = http.Client();
    addTearDown(client.close);

    final session = await AudioProxySession.open(
      Uri.parse('http://127.0.0.1:${upstream.port}/track/'),
      primaryClient: client,
      cacheDir: tmpDir,
    );
    addTearDown(session.close);

    expect(session.mime, 'audio/mpeg');
    expect(session.ext, 'mp3');
    expect(session.localUri.path, endsWith('.mp3'));
    expect(session.totalLength, payload.length);

    // 1. HEAD 請求（AVPlayer 常用於檢查長度與 Accept-Ranges）
    final headRes = await client.head(session.localUri);
    expect(headRes.statusCode, 200);
    expect(headRes.headers['content-type'], 'audio/mpeg');
    expect(headRes.headers['accept-ranges'], 'bytes');
    expect(headRes.headers['content-length'], '${payload.length}');

    // 2. iOS AVPlayer 首次探測 Range: bytes=0-1
    final probeRes = await client.get(session.localUri, headers: {'Range': 'bytes=0-1'});
    expect(probeRes.statusCode, 206);
    expect(probeRes.headers['content-type'], 'audio/mpeg');
    expect(probeRes.headers['content-range'], 'bytes 0-1/${payload.length}');
    expect(probeRes.bodyBytes, [0xFF, 0xFB]);

    // 3. 中段拖曳 Range: bytes=4096-8191
    final seekRes = await client.get(session.localUri, headers: {'Range': 'bytes=4096-8191'});
    expect(seekRes.statusCode, 206);
    expect(seekRes.headers['content-range'], 'bytes 4096-8191/${payload.length}');
    expect(seekRes.bodyBytes, payload.sublist(4096));

    // 4. 完整 GET
    final fullRes = await client.get(session.localUri);
    expect(fullRes.statusCode, 200);
    expect(fullRes.bodyBytes, payload);

    // 確認上游只被打過一次普通 GET，且背景快取檔完整寫入
    expect(await session.completed, isTrue);
    expect(upstreamHits, 1);
    expect(await session.cacheFile.length(), payload.length);

    final cachePath = session.cacheFile.path;
    await session.close();
    expect(await File(cachePath).exists(), isFalse);
  });

  test('無 Content-Length 串流可邊下邊播，下載完成後自動補齊總長支援 Range', () async {
    final chunk1 = [0x49, 0x44, 0x33, 0x03, ...List.filled(1020, 1)]; // ID3 MP3
    final chunk2 = List.filled(1024, 2);
    final chunk3 = List.filled(1024, 3);
    final expected = [...chunk1, ...chunk2, ...chunk3];

    final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => upstream.close(force: true));

    upstream.listen((req) async {
      req.response.statusCode = HttpStatus.ok;
      req.response.headers.set(HttpHeaders.contentTypeHeader, 'application/octet-stream');
      req.response.bufferOutput = false;
      req.response.add(chunk1);
      await req.response.flush();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      req.response.add(chunk2);
      await req.response.flush();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      req.response.add(chunk3);
      await req.response.close();
    });

    final tmpDir = await Directory.systemTemp.createTemp('audio_proxy_chunked_');
    addTearDown(() async {
      if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
    });

    final client = http.Client();
    addTearDown(client.close);

    final session = await AudioProxySession.open(
      Uri.parse('http://127.0.0.1:${upstream.port}/stream'),
      primaryClient: client,
      cacheDir: tmpDir,
    );
    addTearDown(session.close);

    expect(session.initialTotalLength, isNull);
    expect(session.mime, 'audio/mpeg');
    expect(session.localUri.path, endsWith('.mp3'));

    // 上游還在傳送中就開始透過本機代理讀取
    final streamRes = await client.get(session.localUri);
    expect(streamRes.statusCode, 200);
    expect(streamRes.bodyBytes, expected);

    expect(await session.completed, isTrue);
    expect(session.totalLength, expected.length);

    // 寫檔完成後再發 Range 請求應回 206
    final rangeRes = await client.get(session.localUri, headers: {'Range': 'bytes=1024-1033'});
    expect(rangeRes.statusCode, 206);
    expect(rangeRes.headers['content-range'], 'bytes 1024-1033/${expected.length}');
    expect(rangeRes.bodyBytes, List.filled(10, 2));
  });

  test('帶標頭被上游回 403 時自動去掉多餘標頭重試並辨識 m4a', () async {
    final m4aBytes = [0x00, 0x00, 0x00, 0x20, 0x66, 0x74, 0x79, 0x70, ...List.filled(512, 7)];
    final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => upstream.close(force: true));

    upstream.listen((req) async {
      if (req.headers.value('referer') != null) {
        req.response.statusCode = HttpStatus.forbidden;
        await req.response.close();
        return;
      }
      req.response.statusCode = HttpStatus.ok;
      req.response.headers.set(HttpHeaders.contentTypeHeader, 'application/octet-stream');
      req.response.contentLength = m4aBytes.length;
      req.response.add(m4aBytes);
      await req.response.close();
    });

    final tmpDir = await Directory.systemTemp.createTemp('audio_proxy_403_');
    addTearDown(() async {
      if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
    });

    final client = http.Client();
    addTearDown(client.close);

    final session = await AudioProxySession.open(
      Uri.parse('http://127.0.0.1:${upstream.port}/audio'),
      headers: const {'Referer': 'https://blocked.example/'},
      primaryClient: client,
      cacheDir: tmpDir,
    );
    addTearDown(session.close);

    expect(session.mime, 'audio/mp4');
    expect(session.ext, 'm4a');
    expect(session.localUri.path, endsWith('.m4a'));
    final res = await client.get(session.localUri);
    expect(res.statusCode, 200);
    expect(res.bodyBytes, m4aBytes);
  });

  test('提前關閉代理時 completed 會立即安全結束為 false', () async {
    final gate = Completer<void>();
    final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() {
      if (!gate.isCompleted) gate.complete();
      return upstream.close(force: true);
    });

    upstream.listen((req) async {
      req.response.statusCode = HttpStatus.ok;
      req.response.bufferOutput = false;
      req.response.add([0xFF, 0xFB, 0x90, 0x00, ...List.filled(60, 0)]);
      await req.response.flush();
      await gate.future;
      try {
        await req.response.close();
      } catch (_) {}
    });

    final tmpDir = await Directory.systemTemp.createTemp('audio_proxy_close_');
    addTearDown(() async {
      if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
    });

    final client = http.Client();
    addTearDown(client.close);

    final session = await AudioProxySession.open(
      Uri.parse('http://127.0.0.1:${upstream.port}/slow'),
      primaryClient: client,
      cacheDir: tmpDir,
    );

    await session.close();
    expect(await session.completed.timeout(const Duration(seconds: 2)), isFalse);
  });
}
