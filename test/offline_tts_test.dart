import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_flutter/pages/reader/paginator.dart';
import 'package:legado_flutter/engine/kv_store.dart';
import 'package:legado_flutter/tts/offline_voices.dart';
import 'package:legado_flutter/tts/reader_speaker.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 真實模型測試：設定 TTS_MODEL_ARCHIVE=…/vits-icefall-zh-aishell3.tar.bz2
/// 與 SHERPA_LIB=…/sherpa_onnx_linux-x/linux/x64 才會跑
final archive = Platform.environment['TTS_MODEL_ARCHIVE'];
final lib = Platform.environment['SHERPA_LIB'];

Directory fakeModel(Map<String, String> files) {
  final d = Directory.systemTemp.createTempSync('voice');
  files.forEach((name, content) {
    final f = File('${d.path}/$name');
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(content);
  });
  return d;
}

void main() {
  test('切句：依標點切、太長在逗號切、太短合併、純標點略過', () {
    expect(splitSentences('他說：「你好。」然後走了！'), ['他說：「你好。」然後走了！']);
    final long = '${'一二三四五六七八九十' * 5}，${'甲乙丙丁戊己庚辛壬癸' * 5}。';
    final parts = splitSentences(long, max: 60);
    expect(parts.length, 2);
    expect(parts.first.endsWith('，'), isTrue);
    expect(splitSentences('……'), isEmpty);
    expect(splitSentences('第一句很長很長很長很長很長很長很長很長很長很長。第二句也很長很長很長很長很長很長很長很長。'), hasLength(2));
  });

  test('朗讀句子的位置精確對應正文（高亮用）', () {
    final content = '　　第一段第一句。第二句！\n\n　　他說：「好。」然後${'很長很長很長，' * 30}結束。';
    final r = sentenceRanges(content, max: 60);
    for (final (off, text) in r) {
      expect(content.substring(off, off + text.length), text);
    }
    expect(r.first, (2, '第一段第一句。'));
    expect(r[1].$2, '第二句！');
    expect(r.every((e) => e.$2.length <= 60), isTrue);
    // 到逗號為止
    expect(sentenceRanges('天色漸暗，街燈亮起來，他翻開書。').map((e) => e.$2), ['天色漸暗，', '街燈亮起來，', '他翻開書。']);
    // 太短的併到下一段，但不跨段落
    final s2 = sentenceRanges('嗯，好吧，我們走。\n喔，');
    expect(s2.map((e) => e.$2), ['嗯，好吧，我們走。', '喔，']);
    final c2 = '嗯，好吧，我們走。\n喔，';
    for (final (o, t) in s2) {
      expect(c2.substring(o, o + t.length), t);
    }
  });

  test('高亮只改底色不改文字', () {
    final span = highlightSpan('abcdef', 10, (12, 14), const Color(0xFFFF0000));
    expect(span.toPlainText(), 'abcdef');
    expect(span.children!.length, 3);
    expect((span.children![1] as TextSpan).text, 'cd');
    expect(highlightSpan('abc', 10, (0, 5), const Color(0xFFFF0000)).children, isNull);
    expect(highlightSpan('abc', -1, (0, 5), const Color(0xFFFF0000)).children, isNull);
  });

  test('WAV 檔頭', () {
    final w = wavBytes(Float32List.fromList([0, 0.5, -1]), 16000);
    expect(String.fromCharCodes(w.sublist(0, 4)), 'RIFF');
    expect(ByteData.sublistView(w).getUint32(24, Endian.little), 16000);
    expect(w.length, 44 + 6);
    expect(ByteData.sublistView(w).getInt16(48, Endian.little), -32767);
  });

  test('辨識模型格式', () {
    final vits = fakeModel({'m/model.onnx': 'x', 'm/tokens.txt': 'a', 'm/lexicon.txt': 'b', 'm/number.fst': '', 'm/rule.far': ''});
    final v = detectVoice(vits.path, id: 'v1');
    expect(v.kind, 'vits');
    expect(v.files['model'], 'm/model.onnx');
    expect(v.files['ruleFsts'], 'm/number.fst');
    expect(v.files['ruleFars'], 'm/rule.far');

    final kokoro = fakeModel({'model.onnx': 'xx', 'voices.bin': '', 'tokens.txt': '', 'lexicon-zh.txt': '', 'lexicon-us-en.txt': ''});
    final k = detectVoice(kokoro.path);
    expect(k.kind, 'kokoro');
    expect(k.files['lexicon'], 'lexicon-us-en.txt,lexicon-zh.txt');

    final matcha = fakeModel({'model-steps-3.onnx': 'xxxx', 'matcha-x/tokens.txt': ''});
    expect(() => detectVoice(matcha.path), throwsA(isA<Exception>()));
    final matcha2 = fakeModel({'model-steps-3.onnx': 'xxxx', 'vocos-22khz-univ.onnx': 'x', 'tokens.txt': '', 'lexicon.txt': ''});
    final mm = detectVoice(matcha2.path);
    expect(mm.kind, 'matcha');
    expect(mm.files['vocoder'], 'vocos-22khz-univ.onnx');

    final piper = fakeModel({'en.onnx': 'x', 'tokens.txt': '', 'espeak-ng-data/phontab': ''});
    expect(() => detectVoice(piper.path), throwsA(predicate((e) => '$e'.contains('espeak'))));

    // MultiTTS 語音包：模型放在 voice/sherpa/<名稱>/ 底下
    final mt = fakeModel({'config.yaml': 'sherpa: []', 'voice/sherpa/zh-ll/model.onnx': 'x', 'voice/sherpa/zh-ll/tokens.txt': '', 'voice/sherpa/zh-ll/lexicon.txt': ''});
    final m = detectVoice(mt.path);
    expect(m.name, 'zh-ll');
    expect(m.files['model'], 'voice/sherpa/zh-ll/model.onnx');

    expect(() => detectVoice(fakeModel({'readme.txt': ''}).path), throwsA(isA<Exception>()));
  });

  test('真實模型：匯入 .tar.bz2 並合成中文', () async {
    SharedPreferences.setMockInitialValues({});
    await KvStore.instance.load();
    SherpaWorker.libPath = lib;
    OfflineVoiceManager.rootOverride = Directory.systemTemp.createTempSync('voices').path;
    final mgr = OfflineVoiceManager.instance;
    final v = await mgr.importArchive(archive!);
    expect(v.kind, 'vits');
    expect(v.numSpeakers, 174);
    expect(v.sampleRate, 8000);
    final (samples, rate) = await mgr.synthesize(v, '他在2024年3月5日翻開了第12頁。', sid: 5);
    expect(rate, 8000);
    expect(samples.length, greaterThan(8000)); // 超過 1 秒
    // 重新載入（換 App 版本後資料夾位置會變，只靠相對路徑）
    expect(mgr.byId(v.id), isNotNull);
    await mgr.remove(v);
    expect(mgr.byId(v.id), isNull);
  }, skip: archive == null || lib == null ? '沒有設定 TTS_MODEL_ARCHIVE / SHERPA_LIB' : false);
}
