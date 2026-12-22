import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_flutter/tts/offline_voices.dart';
import 'package:legado_flutter/tts/voice_clone.dart';

void main() {
  test('Android 匯入錄音可讀取單聲道 WAV 長度並拒絕截斷的錄音', () async {
    final dir = await Directory.systemTemp.createTemp('yueduo_sample_');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/test.wav');
    final wave = wavBytes(Float32List(24000), 24000);
    await file.writeAsBytes(wave);
    expect(await VoiceCloneRecorder.wavDuration(file), 1000);
    await file.writeAsBytes(wave.sublist(0, 60));
    await expectLater(VoiceCloneRecorder.wavDuration(file), throwsFormatException);
  });
}
