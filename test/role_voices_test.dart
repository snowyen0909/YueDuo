import 'package:flutter_test/flutter_test.dart';
import 'package:legado_flutter/tts/role_voices.dart';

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
}
