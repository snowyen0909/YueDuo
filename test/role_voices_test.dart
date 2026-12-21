import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legado_flutter/store.dart';
import 'package:legado_flutter/tts/ai_dialogue_cast.dart';
import 'package:legado_flutter/tts/cloud_tts.dart';
import 'package:legado_flutter/tts/role_voices.dart';
import 'package:legado_flutter/tts/tts_delivery.dart';
import 'package:shared_preferences/shared_preferences.dart';

String? who(String text, String quote) {
  final i = text.indexOf(quote);
  final d = DialogueScript.attributions(text).firstWhere((d) => d.start <= i && i < d.end);
  return d.speaker;
}

void main() {
  group('說話者判斷', () {
    test('前置：名字＋說話動詞＋冒號', () {
      expect(who('張若塵道：「走吧。」', '走吧'), '張若塵');
      expect(who('池瑤冷冷地說：「不必了。」', '不必了'), '池瑤');
    });

    test('後置：引號後接名字與動詞', () {
      expect(who('「你來了。」張若塵笑道。', '你來了'), '張若塵');
      expect(who('「好。」池瑤冷冷地說。', '好'), '池瑤');
    });

    test('一句話被動作打斷：前後兩段都是同一人', () {
      const t = '「甲，」齊源老道面露無奈，「乙。」';
      expect(who(t, '甲'), '齊源老道');
      expect(who(t, '乙'), '齊源老道');
    });

    test('兩人輪流說話不會把前一人的動詞給後一句', () {
      const t = '「甲。」張三道。「乙。」李四道。';
      expect(who(t, '甲'), '張三');
      expect(who(t, '乙'), '李四');
    });

    test('代名詞、說話方式、子句都不算名字', () {
      expect(who('他說：「好。」', '好'), isNull);
      expect(who('她小聲道：「嗯。」', '嗯'), isNull);
      expect(who('「有人嗎？」屋裡沒有人回答。', '有人嗎'), isNull);
    });

    test('單字動詞「道」後面接名字用字時不切開名字', () {
      expect(who('「走。」齊源老道面露無奈。', '走'), isNull);
    });
  });

  group('切段', () {
    test('朗讀小段在對話邊界切開，位置對得上', () {
      const t = '他抬頭。「你好，」張三說，「再見。」然後走了。';
      final parts = DialogueScript.splitAtDialogue(t, [(0, t.length)].map((r) => (r.$1, t)).toList());
      for (final (o, s) in parts) {
        expect(t.substring(o, o + s.length), s);
      }
      expect(parts.map((p) => p.$2), contains('「你好，」'));
      expect(parts.map((p) => p.$2), contains('「再見。」'));
    });

    test('角色台詞統計與性別粗估', () {
      const t = '張三道：「一。」她笑了。\n「二。」張三說。他點頭。\n小美說：「三。」\n小美轉身，她走了。小美回頭，她笑了。小美說：「四。」\n小美問：「五？」';
      final chars = DialogueScript.characters(t);
      expect(chars.first.$1, '小美');
      expect(DialogueScript.guessGender(t, '小美'), 'Female');
    });
  });

  group('AI 配音導演、情緒演繹與全引擎自動配音', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({'settings': '{"disclaimerAcceptedVersion":"v1.0"}'});
      await AppStore.instance.load();
    });

    test('TtsProsody 與表演指示文字正確對應情緒與強度', () {
      const whisper = TtsDelivery(emotion: TtsEmotion.whisper, intensity: 3, instruct: '壓低聲音', persona: '年輕女性');
      final p = TtsProsody.approximating(whisper);
      expect(p.ratePercent, lessThan(0));
      expect(p.volumePercent, lessThan(-30));
      final instr = whisper.toCloudInstructions();
      expect(instr, contains('年輕女性'));
      expect(instr, contains('強烈低聲耳語'));
      expect(instr, contains('壓低聲音'));
    });

    test('AiDialogueAttribution 切窗標記【qN】、解析 JSON、歸併別名並過濾幻覺名字', () {
      const text = '張若塵冷冷道：「你找死？」\n池瑤輕笑道：「塵哥何必動怒。」\n他嘆道：「走吧。」';
      final quotes = AiDialogueAttribution.quotesIn(text);
      expect(quotes.length, 3);
      final wins = AiDialogueAttribution.windows(text, quotes);
      expect(wins.length, 1);
      expect(wins.single.body, contains('【q1】'));
      expect(wins.single.body, contains('【q2】'));
      expect(wins.single.body, contains('【q3】'));

      final rawJson = '''```json
{
  "lines": {
    "q1": ["塵哥", "angry", 3, "冷峻低沉、帶著殺意"],
    "q2": ["池瑤", "playful", 2, "輕笑挑釁"],
    "q3": ["路人甲不存在", "sad", 1, ""]
  },
  "characters": [
    ["張若塵", "male", "young", "沉穩清冽"],
    ["池瑤", "female", "young", "清冷威嚴"],
    ["他", "male", "adult", ""]
  ]
}
```''';
      final parsed = AiDialogueAttribution.parseResponse(
        rawJson,
        chapterText: text,
        known: const [
          TtsDialogueCharacter(name: '張若塵', aliases: ['塵哥'], gender: TtsVoiceGender.male, age: TtsVoiceAge.young),
        ],
      );
      expect(parsed.lines['q1']?.speaker, '張若塵'); // 別名自動歸併
      expect(parsed.lines['q1']?.delivery?.emotion, TtsEmotion.angry);
      expect(parsed.lines['q1']?.delivery?.intensity, 3);
      expect(parsed.lines['q2']?.speaker, '池瑤');
      expect(parsed.lines['q3']?.speaker, isNull); // 防幻覺：不在正文與已知角色名單中的名字被過濾
      expect(parsed.characters.any((c) => c.name == '他'), isFalse); // 代名詞被過濾
    });

    test('AiDialogueCastService 整章分析快取＋全引擎自動配音（含自訂克隆音色優先）', () async {
      await AppStore.instance.set('ttsVoice', 'openai:alloy');
      await AppStore.instance.set('ttsRoleMode', true);
      await AppStore.instance.set('ttsAiDialogue', true);
      await AppStore.instance.set('ttsAutoCast', true);
      await AppStore.instance.set('ttsAiProviderId', '_custom');
      await AppStore.instance.set('ttsAiBaseUrl', 'https://llm.example/v1');
      await AppStore.instance.set('ttsAiModel', 'test-model');
      await CloudTts.saveClonedVoices(const [
        ClonedVoiceProfile(id: 'hero_clone', label: '男主克隆', gender: TtsVoiceGender.male, age: TtsVoiceAge.young),
        ClonedVoiceProfile(id: 'heroine_clone', label: '女主克隆', gender: TtsVoiceGender.female, age: TtsVoiceAge.young),
      ]);

      var calls = 0;
      AiDialogueCastService.client = MockClient((_) async {
        calls++;
        return http.Response.bytes(
          utf8.encode(jsonEncode({
            'choices': [
              {
                'message': {
                  'content': jsonEncode({
                    'lines': {
                      'q1': ['張若塵', 'shout', 3, '震怒大喝'],
                      'q2': ['池瑤', 'gentle', 2, '輕聲安慰'],
                    },
                    'characters': [
                      ['張若塵', 'male', 'young', '清亮堅毅'],
                      ['池瑤', 'female', 'young', '溫柔清冷'],
                    ],
                  }),
                },
              },
            ],
          })),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      const content = '張若塵喝道：「住手！」\n池瑤柔聲道：「別衝動。」';
      await AiDialogueCastService.instance.analyzeChapter(bookUrl: 'book://demo', chapterIndex: 0, content: content);
      // 重複呼叫命中快取，不重發 API 請求
      await AiDialogueCastService.instance.analyzeChapter(bookUrl: 'book://demo', chapterIndex: 0, content: content);
      expect(calls, 1);

      final cast = RoleCast.load('book://demo');
      expect(cast['張若塵'], 'openai:hero_clone');
      expect(cast['池瑤'], 'openai:heroine_clone');

      final q1Start = content.indexOf('「住手！」');
      final seg = RoleCast.resolveSegment('book://demo', content, q1Start, q1Start + 5);
      expect(seg.voice, 'openai:hero_clone');
      expect(seg.speaker, '張若塵');
      expect(seg.delivery?.emotion, TtsEmotion.shout);
    });
  });
}
