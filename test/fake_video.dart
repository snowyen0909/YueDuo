import 'dart:async';

import 'package:flutter/material.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

/// 測試用的影片播放器：不真的播放，只回報「已載入」
class FakeVideoPlatform extends VideoPlayerPlatform with MockPlatformInterfaceMixin {
  final created = <String>[];
  final headers = <Map<String, String>>[];
  final _streams = <int, StreamController<VideoEvent>>{};
  int _next = 0;

  @override
  Future<void> init() async {}

  @override
  Future<int?> create(DataSource dataSource) async => _create(dataSource);

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async => _create(options.dataSource);

  int _create(DataSource d) {
    created.add(d.uri ?? '');
    headers.add(d.httpHeaders);
    final id = _next++;
    final c = _streams[id] = StreamController<VideoEvent>();
    scheduleMicrotask(() => c.add(VideoEvent(
        eventType: VideoEventType.initialized, duration: const Duration(minutes: 24), size: const Size(1280, 720))));
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => _streams[playerId]!.stream;

  void emitEvent(VideoEvent event) {
    for (final c in _streams.values) {
      if (!c.isClosed) c.add(event);
    }
  }
  @override
  Future<void> dispose(int playerId) async => _streams.remove(playerId)?.close();
  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> play(int playerId) async {}
  @override
  Future<void> pause(int playerId) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async {}
  @override
  Future<void> seekTo(int playerId, Duration position) async {}
  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}
  @override
  Future<Duration> getPosition(int playerId) async => const Duration(minutes: 3, seconds: 12);
  @override
  Widget buildView(int playerId) => const ColoredBox(color: Color(0xFF223344));
  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const ColoredBox(color: Color(0xFF223344));
  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}
}
