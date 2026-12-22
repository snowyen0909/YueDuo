import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_flutter/services/android_controls.dart';
import 'package:legado_flutter/services/pdf_manga.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('yueduo/controls');
  const pdf = MethodChannel('yueduo/pdf_render');

  Future<void> send(String method, [Object? argument]) async {
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall(method, argument)),
      (_) {},
    );
  }

  test('音量鍵僅在啟用期間翻頁，通知暫停所有播放，最後停止服務', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add('${call.method}=${call.arguments}');
      return null;
    });
    final turns = <int>[];
    await AndroidControls.volumeKeys(turns.add);
    await send('turn', -1);
    await send('turn', 1);
    await AndroidControls.volumeKeys(null);
    await send('turn', 1);
    expect(turns, [-1, 1]);

    final paused = <String>[];
    for (final owner in ['朗讀', '有聲書']) {
      await AndroidControls.playback(owner, () async {
        paused.add(owner);
        await AndroidControls.playback(owner, null);
      });
    }
    await send('pause');
    expect(paused, ['朗讀', '有聲書']);
    expect(calls, ['volumeKeys=true', 'volumeKeys=false', 'playback=true', 'playback=false']);
  });

  test('PDF 傳入零起始頁碼與輸出寬度', () async {
    messenger.setMockMethodCallHandler(pdf, (call) async {
      expect(call.arguments['path'], '書.pdf');
      if (call.method == 'pageCount') return 4;
      expect(call.method, 'renderPage');
      expect(call.arguments['page'], 0);
      expect(call.arguments['maxWidth'], 1200);
      return Uint8List.fromList([1, 2, 3]);
    });
    expect(await PdfRenderService.pageCount('書.pdf'), 4);
    expect(await PdfRenderService.renderPage('書.pdf', 0, maxWidth: 1200), [1, 2, 3]);
  });
}
