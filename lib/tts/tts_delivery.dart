// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// 多角色說書的情緒演繹、語氣韻律與角色屬性模型。
//
// 移植自 Yuedu-reader（MPL-2.0，© CHANG-JUI-LIN 與貢獻者）：
//   Modules/Core/TTS/TTSDialogueModel.swift
// https://github.com/CHANG-JUI-LIN/Yuedu-reader
// 依 MPL-2.0 規定，本檔維持 MPL-2.0 授權（與本專案 GPL-3.0 相容）。

/// 角色性別
enum TtsVoiceGender {
  male,
  female,
  unknown;

  static TtsVoiceGender parse(String? raw) => switch ((raw ?? '').trim().toLowerCase()) {
        'male' || 'm' || '男' => TtsVoiceGender.male,
        'female' || 'f' || '女' => TtsVoiceGender.female,
        _ => TtsVoiceGender.unknown,
      };

  String get label => switch (this) {
        TtsVoiceGender.male => '男',
        TtsVoiceGender.female => '女',
        TtsVoiceGender.unknown => '',
      };
}

/// 角色年齡層
enum TtsVoiceAge {
  child,
  young,
  adult,
  elder,
  unknown;

  static TtsVoiceAge parse(String? raw) => switch ((raw ?? '').trim().toLowerCase()) {
        'child' || '童' || '孩' => TtsVoiceAge.child,
        'young' || '少年' || '少女' || '青年' => TtsVoiceAge.young,
        'adult' || '成年' => TtsVoiceAge.adult,
        'elder' || '年長' || '老' => TtsVoiceAge.elder,
        _ => TtsVoiceAge.unknown,
      };

  String get label => switch (this) {
        TtsVoiceAge.child => '孩童',
        TtsVoiceAge.young => '年輕',
        TtsVoiceAge.adult => '成年',
        TtsVoiceAge.elder => '年長',
        TtsVoiceAge.unknown => '',
      };
}

/// 一句對白的情緒（各引擎盡力演繹：Azure 用 style、OpenAI/MiMo 用表演指示、httpTTS 用 {{emotion}}、其餘用語速音調音量微調）
enum TtsEmotion {
  neutral,
  happy,
  sad,
  angry,
  fearful,
  surprised,
  gentle,
  cold,
  whisper,
  shout,
  serious,
  playful;

  static TtsEmotion parse(String? raw) {
    final s = (raw ?? '').trim().toLowerCase();
    for (final e in values) {
      if (e.name == s) return e;
    }
    return TtsEmotion.neutral;
  }

  String get label => switch (this) {
        TtsEmotion.neutral => '平靜',
        TtsEmotion.happy => '開心',
        TtsEmotion.sad => '悲傷',
        TtsEmotion.angry => '生氣',
        TtsEmotion.fearful => '害怕',
        TtsEmotion.surprised => '驚訝',
        TtsEmotion.gentle => '溫柔',
        TtsEmotion.cold => '冷淡',
        TtsEmotion.whisper => '低語',
        TtsEmotion.shout => '大喊',
        TtsEmotion.serious => '嚴肅',
        TtsEmotion.playful => '俏皮',
      };
}

/// 單句台詞的表演方式（情緒、強度 1–3、表演指示與角色聲音人設）
class TtsDelivery {
  final TtsEmotion emotion;
  final int intensity; // 1 輕微、2 明顯、3 強烈
  final String? instruct;
  final String? persona;
  final String? speaker;

  const TtsDelivery({
    this.emotion = TtsEmotion.neutral,
    int intensity = 2,
    this.instruct,
    this.persona,
    this.speaker,
  }) : intensity = intensity < 1 ? 1 : (intensity > 3 ? 3 : intensity);

  bool get isNeutral => emotion == TtsEmotion.neutral && (instruct == null || instruct!.trim().isEmpty);

  String get emotionDescription {
    if (emotion == TtsEmotion.neutral) return '平靜自然';
    final strength = switch (intensity) { 1 => '輕微', 3 => '強烈', _ => '明顯' };
    final desc = switch (emotion) {
      TtsEmotion.neutral => '平靜自然',
      TtsEmotion.happy => '開心',
      TtsEmotion.sad => '悲傷',
      TtsEmotion.angry => '生氣',
      TtsEmotion.fearful => '害怕',
      TtsEmotion.surprised => '驚訝',
      TtsEmotion.gentle => '溫柔',
      TtsEmotion.cold => '冷淡',
      TtsEmotion.whisper => '低聲耳語',
      TtsEmotion.shout => '大聲喊叫',
      TtsEmotion.serious => '嚴肅',
      TtsEmotion.playful => '俏皮',
    };
    return '$strength$desc';
  }

  /// 給 OpenAI 相容／小米 MiMo 等支援指令的語音模型使用的表演指示
  String toCloudInstructions() {
    final parts = <String>['朗讀小說中的角色台詞，像配音演員一樣演出。'];
    final p = persona?.trim() ?? '';
    if (p.isNotEmpty) parts.add('角色：$p。');
    parts.add('語氣：$emotionDescription。');
    final ins = instruct?.trim() ?? '';
    if (ins.isNotEmpty) parts.add('表演指示：$ins。');
    return parts.join();
  }

  TtsDelivery copyWith({
    TtsEmotion? emotion,
    int? intensity,
    String? instruct,
    String? persona,
    String? speaker,
  }) =>
      TtsDelivery(
        emotion: emotion ?? this.emotion,
        intensity: intensity ?? this.intensity,
        instruct: instruct ?? this.instruct,
        persona: persona ?? this.persona,
        speaker: speaker ?? this.speaker,
      );

  Map<String, dynamic> toJson() => {
        'emotion': emotion.name,
        'intensity': intensity,
        if (instruct != null && instruct!.isNotEmpty) 'instruct': instruct,
        if (persona != null && persona!.isNotEmpty) 'persona': persona,
        if (speaker != null && speaker!.isNotEmpty) 'speaker': speaker,
      };

  factory TtsDelivery.fromJson(Map m) => TtsDelivery(
        emotion: TtsEmotion.parse('${m['emotion'] ?? ''}'),
        intensity: (m['intensity'] as num?)?.toInt() ?? 2,
        instruct: '${m['instruct'] ?? ''}'.trim().isEmpty ? null : '${m['instruct']}'.trim(),
        persona: '${m['persona'] ?? ''}'.trim().isEmpty ? null : '${m['persona']}'.trim(),
        speaker: '${m['speaker'] ?? ''}'.trim().isEmpty ? null : '${m['speaker']}'.trim(),
      );

  /// 給快取鍵用的唯一指紋，避免不同情緒共用同一段已合成音檔
  String get cacheTag => '${emotion.name}:$intensity:${instruct ?? ''}:${persona ?? ''}';

  @override
  bool operator ==(Object other) =>
      other is TtsDelivery &&
      other.emotion == emotion &&
      other.intensity == intensity &&
      other.instruct == instruct &&
      other.persona == persona &&
      other.speaker == speaker;

  @override
  int get hashCode => Object.hash(emotion, intensity, instruct, persona, speaker);
}

/// 無法原生演繹情緒的引擎（Edge／離線語音／系統語音）的語速、音調與音量百分比微調
class TtsProsody {
  final int ratePercent;
  final int pitchPercent;
  final int volumePercent;

  const TtsProsody({this.ratePercent = 0, this.pitchPercent = 0, this.volumePercent = 0});
  static const zero = TtsProsody();

  bool get isZero => ratePercent == 0 && pitchPercent == 0 && volumePercent == 0;

  double get rateFactor => (1.0 + ratePercent / 100.0).clamp(0.75, 1.3);
  double get pitchFactor => (1.0 + pitchPercent / 100.0).clamp(0.75, 1.3);
  double get volumeFactor => (1.0 + volumePercent / 100.0).clamp(0.45, 1.25);

  static TtsProsody approximating(TtsDelivery? delivery) {
    if (delivery == null || delivery.emotion == TtsEmotion.neutral) return zero;
    final (double r, double p, double v) = switch (delivery.emotion) {
      TtsEmotion.neutral => (0, 0, 0),
      TtsEmotion.happy => (6, 6, 5),
      TtsEmotion.sad => (-10, -6, -10),
      TtsEmotion.angry => (8, 4, 15),
      TtsEmotion.fearful => (10, 8, -5),
      TtsEmotion.surprised => (6, 12, 8),
      TtsEmotion.gentle => (-6, -2, -8),
      TtsEmotion.cold => (-4, -6, -5),
      TtsEmotion.whisper => (-10, -4, -35),
      TtsEmotion.shout => (10, 10, 25),
      TtsEmotion.serious => (-4, -4, 0),
      TtsEmotion.playful => (6, 8, 3),
    };
    final scale = switch (delivery.intensity) { 1 => 0.5, 3 => 1.5, _ => 1.0 };
    return TtsProsody(
      ratePercent: (r * scale).round(),
      pitchPercent: (p * scale).round(),
      volumePercent: (v * scale).round(),
    );
  }
}

/// AI 辨識出的單一角色檔案（跨章累積）
class TtsDialogueCharacter {
  final String name;
  final List<String> aliases;
  final TtsVoiceGender gender;
  final TtsVoiceAge age;
  final String? voiceNote;
  final int lineCount;
  final int firstChapter;

  const TtsDialogueCharacter({
    required this.name,
    this.aliases = const [],
    this.gender = TtsVoiceGender.unknown,
    this.age = TtsVoiceAge.unknown,
    this.voiceNote,
    this.lineCount = 0,
    this.firstChapter = 0,
  });

  /// 組合給雲端語音模型閱讀的角色人設，例如「年長男性，沉穩低沉」
  String get personaText {
    final parts = <String>[];
    final ageLabel = age.label;
    final genderLabel = switch (gender) {
      TtsVoiceGender.male => '男性',
      TtsVoiceGender.female => '女性',
      TtsVoiceGender.unknown => '',
    };
    if (ageLabel.isNotEmpty || genderLabel.isNotEmpty) {
      parts.add('$ageLabel$genderLabel');
    }
    if (voiceNote != null && voiceNote!.trim().isNotEmpty) {
      parts.add(voiceNote!.trim());
    }
    return parts.join('，');
  }

  TtsDialogueCharacter mergeWith(TtsDialogueCharacter incoming, {int addLines = 0}) {
    final mergedAliases = <String>{...aliases, ...incoming.aliases}..remove(name);
    return TtsDialogueCharacter(
      name: name,
      aliases: mergedAliases.toList(),
      gender: gender != TtsVoiceGender.unknown ? gender : incoming.gender,
      age: age != TtsVoiceAge.unknown ? age : incoming.age,
      voiceNote: (voiceNote != null && voiceNote!.isNotEmpty) ? voiceNote : incoming.voiceNote,
      lineCount: lineCount + addLines,
      firstChapter: firstChapter <= incoming.firstChapter ? firstChapter : incoming.firstChapter,
    );
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        if (aliases.isNotEmpty) 'aliases': aliases,
        'gender': gender.name,
        'age': age.name,
        if (voiceNote != null && voiceNote!.isNotEmpty) 'voiceNote': voiceNote,
        'lineCount': lineCount,
        'firstChapter': firstChapter,
      };

  factory TtsDialogueCharacter.fromJson(Map m) => TtsDialogueCharacter(
        name: '${m['name'] ?? ''}'.trim(),
        aliases: [for (final a in (m['aliases'] as List? ?? const [])) '$a'.trim()].where((e) => e.isNotEmpty).toList(),
        gender: TtsVoiceGender.parse('${m['gender'] ?? ''}'),
        age: TtsVoiceAge.parse('${m['age'] ?? ''}'),
        voiceNote: '${m['voiceNote'] ?? ''}'.trim().isEmpty ? null : '${m['voiceNote']}'.trim(),
        lineCount: (m['lineCount'] as num?)?.toInt() ?? 0,
        firstChapter: (m['firstChapter'] as num?)?.toInt() ?? 0,
      );
}

/// 單句引號對白的 AI 標註結果（字元座標完全對齊原文）
class AiDialogueLine {
  final int start;
  final int end;
  final String? speaker;
  final TtsDelivery? delivery;

  const AiDialogueLine({
    required this.start,
    required this.end,
    this.speaker,
    this.delivery,
  });

  Map<String, dynamic> toJson() => {
        's': start,
        'e': end,
        if (speaker != null && speaker!.isNotEmpty) 'sp': speaker,
        if (delivery != null) 'd': delivery!.toJson(),
      };

  factory AiDialogueLine.fromJson(Map m) => AiDialogueLine(
        start: (m['s'] as num?)?.toInt() ?? 0,
        end: (m['e'] as num?)?.toInt() ?? 0,
        speaker: '${m['sp'] ?? ''}'.trim().isEmpty ? null : '${m['sp']}'.trim(),
        delivery: m['d'] is Map ? TtsDelivery.fromJson(m['d'] as Map) : null,
      );
}

/// 整章 AI 分析結果（依章節文字雜湊持久化快取）
class TtsChapterDialogue {
  final String textHash;
  final List<AiDialogueLine> lines;
  final int analyzedAt;

  const TtsChapterDialogue({
    required this.textHash,
    required this.lines,
    required this.analyzedAt,
  });

  List<String> get speakers {
    final counts = <String, int>{};
    for (final l in lines) {
      final sp = l.speaker;
      if (sp != null && sp.isNotEmpty) counts[sp] = (counts[sp] ?? 0) + 1;
    }
    final list = counts.keys.toList()..sort((a, b) => counts[b]!.compareTo(counts[a]!));
    return list;
  }

  Map<String, dynamic> toJson() => {
        'h': textHash,
        'at': analyzedAt,
        'lines': [for (final l in lines) l.toJson()],
      };

  factory TtsChapterDialogue.fromJson(Map m) => TtsChapterDialogue(
        textHash: '${m['h'] ?? ''}',
        analyzedAt: (m['at'] as num?)?.toInt() ?? 0,
        lines: [
          for (final x in (m['lines'] as List? ?? const []).whereType<Map>()) AiDialogueLine.fromJson(x),
        ],
      );
}
