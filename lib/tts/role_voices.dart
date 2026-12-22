// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// 多角色朗讀：找出正文裡的對話、判斷是誰說的，讓每個角色用自己的聲音唸。
//
// 對話切分與說話者判斷移植自 Yuedu-reader（MPL-2.0，© CHANG-JUI-LIN 與貢獻者）：
//   Modules/Core/ReaderCore/CoreText/ReaderDialogueSpeakerDetector.swift
//   Modules/Core/ReaderCore/CoreText/ReaderDialogueSegmentation.swift
//   Modules/Core/ReaderCore/CoreText/DialogueHighlighter.swift（dialogueRanges）
//   Modules/Core/TTS/TTSAutoCast.swift（自動配音的挑選順序）
// https://github.com/CHANG-JUI-LIN/Yuedu-reader
// 依 MPL-2.0 規定，本檔維持 MPL-2.0 授權（與本專案 GPL-3.0 相容）。

import 'dart:convert';

import '../engine/kv_store.dart';
import '../store.dart';
import 'ai_dialogue_cast.dart';
import 'azure_tts.dart';
import 'cloud_tts.dart';
import 'edge_tts.dart';
import 'http_tts.dart';
import 'offline_voices.dart';
import 'tts_delivery.dart';
import 'voice_clone.dart';

/// 一句被引號包住的對話，[speaker] 是判斷出的說話者（判斷不出來為 null）。
class DialogueSpan {
  final int start, end;
  final String? speaker;
  const DialogueSpan(this.start, this.end, this.speaker);
  @override
  String toString() => 'DialogueSpan($start,$end,$speaker)';
}

// ───────────────────────── 說話者判斷 ─────────────────────────

/// 從引號前後的敘述判斷是誰在說話（`張若塵道：「…」`、`「…」池瑤冷冷地說`）。
/// 刻意保守：看起來不像說話者標示就回傳 null，那句就用旁白的聲音。
class SpeakerDetector {
  static const _verbs = [
    '說道', '说道', '問道', '问道', '答道', '喊道', '叫道', '吼道', '喝道', //
    '笑道', '嘆道', '叹道', '回道', '應道', '应道', '開口', '开口',
    '說', '说', '道', '問', '问', '答', '喊', '叫', '吼', '笑', '嘆', '叹',
  ];
  static final _modifiers = '地的得大小又才便就也還还忙急連连冷淡微輕轻緩缓沉低高笑怒哼一再接著着續续'.split('').toSet();
  static final _leadingParticles = '的地得著着了'.split('').toSet();
  static final _mannerSuffixes = '聲声氣气音'.split('').toSet();
  static final _functionWords = '沒没無无不這这那誰谁們们裡里中上下外有是了個个都'.split('').toSet();
  static const _pronouns = {
    '他', '她', '它', '牠', '祂', '我', '你', '您', '妳', '俺', '咱', '吾', //
    '他們', '她們', '它們', '我們', '你們', '咱們', '他们', '她们', '它们', '我们', '你们', '咱们',
    '大家', '眾人', '众人', '有人', '對方', '对方', '此人', '那人', '這人', '这人', '眾', '众',
  };
  static final _separators = '，,。.！!？?；;：:、…—－-·　 \t\n\r「」『』“”"\'()（）'.split('').toSet();
  static const _maxName = 4;
  static const _window = 10;

  static String? speaker(String before, String after, {bool beforeIsSharedBeat = false, bool afterIsSharedBeat = false}) {
    if (beforeIsSharedBeat) {
      final n = _fromBeat(before);
      if (n != null) return n;
    }
    if (afterIsSharedBeat) {
      final n = _fromBeat(after);
      if (n != null) return n;
    }
    return _fromLeadIn(before) ?? _fromTrailer(after);
  }

  static List<String> _chars(String s) => s.runes.map(String.fromCharCode).toList();

  static String _trimStart(String s) {
    final c = _chars(s);
    var i = 0;
    while (i < c.length && _separators.contains(c[i])) {
      i++;
    }
    return c.sublist(i).join();
  }

  static String? _fromBeat(String text) {
    final buf = StringBuffer();
    var n = 0;
    for (final c in _chars(_trimStart(text))) {
      if (!_isName(c) || n >= _maxName) break;
      buf.write(c);
      n++;
    }
    return _validated(buf.toString());
  }

  static String? _fromLeadIn(String text) {
    final c = _chars(text.trim());
    while (c.isNotEmpty && _separators.contains(c.last)) {
      c.removeLast();
    }
    final body = c.join();
    if (body.isEmpty) return null;
    for (final v in _verbs) {
      if (body.endsWith(v)) return _name(body.substring(0, body.length - v.length));
    }
    return null;
  }

  static String? _fromTrailer(String text) {
    final body = _chars(_trimStart(text));
    if (body.isEmpty) return null;
    final head = body.take(_window).toList();
    final verbAt = _firstVerb(head);
    if (verbAt == null || verbAt == 0) return null;
    return _name(head.sublist(0, verbAt).join());
  }

  /// 第一個說話動詞的位置；單字動詞（道）後面緊接名字用字時不算（齊源老道面露無奈）。
  static int? _firstVerb(List<String> chars) {
    for (var i = 0; i < chars.length; i++) {
      final rest = chars.sublist(i).join();
      for (final v in _verbs) {
        if (!rest.startsWith(v)) continue;
        if (v.length > 1) return i;
        final next = i + 1 < chars.length ? chars[i + 1] : null;
        if (next == null || !_isName(next)) return i;
      }
    }
    return null;
  }

  static String? _name(String candidate) {
    final c = _chars(candidate);
    while (c.isNotEmpty && _modifiers.contains(c.last)) {
      c.removeLast();
    }
    while (c.isNotEmpty && !_isName(c.last)) {
      c.removeLast();
    }
    final name = <String>[];
    for (final ch in c.reversed) {
      if (!_isName(ch)) break;
      name.insert(0, ch);
    }
    return _validated(name.join());
  }

  static String? _validated(String name) {
    final c = _chars(name);
    while (c.isNotEmpty && _leadingParticles.contains(c.first)) {
      c.removeAt(0);
    }
    if (c.isEmpty || c.length > _maxName) return null;
    if (_mannerSuffixes.contains(c.last)) return null;
    if (c.any(_functionWords.contains)) return null;
    final s = c.join();
    if (_pronouns.contains(s)) return null;
    return s;
  }

  static bool _isName(String ch) {
    final r = ch.runes.toList();
    if (r.length != 1) return false;
    final v = r.first;
    return (v >= 0x4E00 && v <= 0x9FFF) || (v >= 0x3400 && v <= 0x4DBF) || v == 0xB7 || v == 0x2022;
  }
}

// ───────────────────────── 對話切分 ─────────────────────────

class _Seg {
  final int start, end;
  final bool dialogue;
  const _Seg(this.start, this.end, this.dialogue);
}

class DialogueScript {
  static const _openers = {0x300C, 0x300E, 0x201C, 0x0022, 0xFF02}; // 「 『 “ " ＂
  static const _closers = {0x300D, 0x300F, 0x201D, 0x0022, 0xFF02}; // 」 』 ” " ＂
  static final _connectors = '，。！？、；：…—－-·　 \t\n\r'.split('').toSet();
  static final _continuations = '，,、；;：:'.split('').toSet();

  /// 引號範圍（可巢狀；換段會結束沒收尾的引號）
  static List<(int, int)> dialogueRanges(String s) {
    final out = <(int, int)>[];
    var depth = 0, start = 0;
    for (var i = 0; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      if (c == 0x0A || c == 0x2028 || c == 0x2029) {
        if (depth > 0) {
          out.add((start, i));
          depth = 0;
        }
        continue;
      }
      // 直引號開關同字：在引號內時當作結尾
      final straight = c == 0x22 || c == 0xFF02;
      if (straight && depth > 0) {
        depth--;
        if (depth == 0) out.add((start, i + 1));
      } else if (_openers.contains(c)) {
        if (depth == 0) start = i;
        depth++;
      } else if (_closers.contains(c) && depth > 0) {
        depth--;
        if (depth == 0) out.add((start, i + 1));
      }
    }
    if (depth > 0 && start < s.length) out.add((start, s.length));
    return out;
  }

  static bool _blank(String s) => s.trim().isEmpty;
  static bool _connective(String s) => s.split('').every(_connectors.contains);

  static List<_Seg> _segments(String s, int pStart, int pEnd, List<(int, int)> ranges) {
    final spans = ranges.where((r) => r.$1 >= pStart && r.$2 <= pEnd).toList();
    if (spans.isEmpty) return const [];
    final merged = <(int, int)>[];
    for (final sp in spans) {
      if (merged.isNotEmpty) {
        final last = merged.last;
        if (sp.$1 >= last.$2 && _connective(s.substring(last.$2, sp.$1))) {
          merged[merged.length - 1] = (last.$1, sp.$2);
          continue;
        }
      }
      merged.add(sp);
    }
    final out = <_Seg>[];
    var cur = pStart;
    for (final sp in merged) {
      if (sp.$1 > cur && !_blank(s.substring(cur, sp.$1))) out.add(_Seg(cur, sp.$1, false));
      out.add(_Seg(sp.$1, sp.$2, true));
      cur = sp.$2;
    }
    if (cur < pEnd && !_blank(s.substring(cur, pEnd))) out.add(_Seg(cur, pEnd, false));
    return out;
  }

  static bool _sharedBeat(int i, List<_Seg> segs, String s) {
    if (i < 2 || i - 1 >= segs.length || segs[i - 1].dialogue || !segs[i - 2].dialogue) return false;
    final beat = s.substring(segs[i - 1].start, segs[i - 1].end).trim();
    return beat.isNotEmpty && _continuations.contains(beat[beat.length - 1]);
  }

  static String? _speakerAt(int i, List<_Seg> segs, String s) {
    final shared = _sharedBeat(i, segs, s);
    var before = '';
    if (i > 0 && !segs[i - 1].dialogue) {
      // 兩句對話中間的敘述只在「同一人說話被打斷」時算給後一句
      if (!(i >= 2 && segs[i - 2].dialogue && !shared)) {
        before = s.substring(segs[i - 1].start, segs[i - 1].end);
      }
    }
    final after = i + 1 < segs.length && !segs[i + 1].dialogue ? s.substring(segs[i + 1].start, segs[i + 1].end) : '';
    return SpeakerDetector.speaker(before, after,
        beforeIsSharedBeat: shared, afterIsSharedBeat: _sharedBeat(i + 2, segs, s));
  }

  /// 整章的對話與說話者
  static List<DialogueSpan> attributions(String s) {
    if (s.isEmpty) return const [];
    final ranges = dialogueRanges(s);
    if (ranges.isEmpty) return const [];
    final out = <DialogueSpan>[];
    var p = 0;
    while (p <= s.length) {
      var e = s.indexOf('\n', p);
      if (e < 0) e = s.length;
      if (e > p) {
        final segs = _segments(s, p, e, ranges);
        for (var i = 0; i < segs.length; i++) {
          if (!segs[i].dialogue) continue;
          out.add(DialogueSpan(segs[i].start, segs[i].end, _speakerAt(i, segs, s)));
        }
      }
      p = e + 1;
    }
    return out;
  }

  static final _cache = <String, List<DialogueSpan>>{};

  /// 同一章重複查詢時用快取（留最近三章：目前、下一章預讀）
  static List<DialogueSpan> of(String s) {
    final hit = _cache.remove(s);
    if (hit != null) return _cache[s] = hit;
    final v = attributions(s);
    _cache[s] = v;
    while (_cache.length > 3) {
      _cache.remove(_cache.keys.first);
    }
    return v;
  }

  /// 把朗讀小段在對話邊界切開，讓每一段只屬於一個聲音
  static List<(int, String)> splitAtDialogue(String content, List<(int, String)> ranges) {
    final spans = of(content);
    if (spans.isEmpty) return ranges;
    final edges = <int>{for (final d in spans) ...[d.start, d.end]};
    final letter = RegExp(r'[\p{L}\p{N}]', unicode: true);
    final out = <(int, String)>[];
    for (final (o, t) in ranges) {
      final end = o + t.length;
      final cuts = edges.where((x) => x > o && x < end).toList()..sort();
      if (cuts.isEmpty) {
        out.add((o, t));
        continue;
      }
      var cur = o;
      for (final c in [...cuts, end]) {
        final piece = content.substring(cur, c);
        if (letter.hasMatch(piece)) {
          final lead = piece.length - piece.trimLeft().length;
          out.add((cur + lead, piece.trim()));
        }
        cur = c;
      }
    }
    return out;
  }

  /// 涵蓋這一段的對話（整段都在引號內才算；只有部分重疊當旁白）
  static DialogueSpan? spanFor(String content, int start, int end) {
    for (final d in of(content)) {
      if (d.start <= start && end <= d.end) return d;
      if (d.start > start) break;
    }
    return null;
  }

  /// 本章出現的角色與台詞句數（多的在前）
  static List<(String, int)> characters(String content) {
    final count = <String, int>{};
    for (final d in of(content)) {
      final n = d.speaker;
      if (n != null) count[n] = (count[n] ?? 0) + 1;
    }
    final list = count.entries.map((e) => (e.key, e.value)).toList()..sort((a, b) => b.$2.compareTo(a.$2));
    return list;
  }

  /// 粗估角色性別：名字後面同一句裡接「她」或「他」的次數。看不出來回傳 null。
  static String? guessGender(String content, String name) {
    var he = 0, she = 0;
    var i = content.indexOf(name);
    while (i >= 0) {
      final tail = content.substring(i + name.length, (i + name.length + 24).clamp(0, content.length));
      final stop = tail.indexOf(RegExp(r'[。！？\n]'));
      final seg = stop < 0 ? tail : tail.substring(0, stop);
      if (seg.contains('她')) she++;
      if (seg.contains('他')) he++;
      i = content.indexOf(name, i + name.length);
    }
    if (she >= 2 && she > he * 2) return 'Female';
    if (he >= 2 && he > she * 2) return 'Male';
    return null;
  }
}

// ───────────────────────── 配音表 ─────────────────────────

/// 每本書的角色配音（角色名 → 聲音 ID）。聲音 ID 與 ttsVoice 相同格式；
/// 離線多說話人模型可加 `#說話人編號`。
class RoleCast {
  static String _key(String bookUrl) => 'ttsCast_$bookUrl';

  static bool get enabled => AppStore.instance.getB('ttsRoleMode');

  /// 說話者不明的對話用的聲音（空字串＝旁白）
  static String get dialogueVoice => AppStore.instance.getS('ttsDialogueVoice');

  static Map<String, String> load(String bookUrl) {
    try {
      final m = jsonDecode(KvStore.instance.get(_key(bookUrl)) ?? '{}');
      if (m is Map) return m.map((k, v) => MapEntry('$k', '$v'));
    } catch (_) {}
    return {};
  }

  static void save(String bookUrl, Map<String, String> cast) =>
      KvStore.instance.put(_key(bookUrl), jsonEncode(cast));

  static void set(String bookUrl, String name, String? voice) {
    final m = load(bookUrl);
    if (voice == null) {
      m.remove(name);
    } else {
      m[name] = voice;
    }
    save(bookUrl, m);
  }

  /// 這段要用的（聲音 ID, 角色名, 表演指示）；聲音為 null 代表用旁白
  static ({String? voice, String? speaker, TtsDelivery? delivery}) resolveSegment(
    String bookUrl,
    String content,
    int start,
    int end,
  ) {
    if (!enabled) return (voice: null, speaker: null, delivery: null);
    final aiLine = AiDialogueCastService.enabled ? AiDialogueCastService.instance.lineFor(bookUrl, content, start, end) : null;
    final aliases = AiDialogueCastService.instance.aliasMapOf(bookUrl);

    String? name;
    TtsDelivery? delivery;
    if (aiLine != null) {
      name = aiLine.speaker;
      delivery = AiDialogueCastService.emotionEnabled ? aiLine.delivery : null;
    } else {
      final d = DialogueScript.spanFor(content, start, end);
      if (d == null) return (voice: null, speaker: null, delivery: null);
      name = d.speaker != null ? (aliases[d.speaker!] ?? d.speaker) : null;
    }

    String? voice;
    if (name != null) {
      final v = load(bookUrl)[name];
      if (v != null) voice = v.isEmpty ? null : v;
    }
    if (voice == null) {
      final dv = dialogueVoice;
      voice = dv.isEmpty ? null : dv;
    }
    return (voice: voice, speaker: name, delivery: delivery);
  }

  /// 這段要用的聲音；null 代表用旁白（目前的朗讀聲音）
  static String? voiceFor(String bookUrl, String content, int start, int end) =>
      resolveSegment(bookUrl, content, start, end).voice;

  /// 從匯入朗讀引擎名稱推斷性別與年齡（移植自 Yuedu-reader TTSAutoCast.traits）
  static (TtsVoiceGender, TtsVoiceAge) traitsOfName(String name) {
    final lower = name.toLowerCase();
    final gender = (lower.contains('女') || lower.contains('female') || lower.contains('woman') || lower.contains('girl'))
        ? TtsVoiceGender.female
        : ((lower.contains('男') || lower.contains('male') || lower.contains('man') || lower.contains('boy'))
            ? TtsVoiceGender.male
            : TtsVoiceGender.unknown);
    final age = ['童', '孩', '娃', 'child', 'kid', 'boy', 'girl'].any(lower.contains)
        ? TtsVoiceAge.child
        : (['老', '爺', '爷', '奶', '婆', 'elder', 'old'].any(lower.contains)
            ? TtsVoiceAge.elder
            : (['少女', '少年', '青年', '年輕', '年轻', 'young'].any(lower.contains)
                ? TtsVoiceAge.young
                : TtsVoiceAge.unknown));
    return (gender, age);
  }

  /// 依目前主引擎家族建構自動配音候選池：(voiceId, gender, age)
  static List<(String, TtsVoiceGender, TtsVoiceAge)> candidatePool({String? narratorOverride}) {
    final narrator = narratorOverride ?? AppStore.instance.getS('ttsVoice');
    if (narrator.startsWith('clone:')) {
      LocalVoiceCloneManager.instance.load();
      return [
        for (final c in LocalVoiceCloneManager.instance.clones) (c.voiceId, c.gender, c.age),
        for (final v in EdgeTts.builtinVoices) ('edge:${v.shortName}', TtsVoiceGender.parse(v.gender), TtsVoiceAge.unknown),
      ];
    }
    if (narrator.startsWith('azure:')) {
      final voices = AzureTts.cachedVoices.isNotEmpty ? AzureTts.cachedVoices : builtinAzureVoices;
      final out = <(String, TtsVoiceGender, TtsVoiceAge)>[
        for (final v in voices) ('azure:${v.shortName}', TtsVoiceGender.parse(v.gender), TtsVoiceAge.unknown),
      ];
      // Azure RolePlay 角色扮演（孩童／年長等）排在純聲音之後
      for (final v in voices) {
        for (final role in v.roles) {
          final (g, a) = AzureRoleTraits.traits(role);
          if (g == TtsVoiceGender.unknown) continue;
          out.add(('azure:${v.shortName}|$role', g, a));
        }
      }
      return out;
    }
    if (narrator.startsWith('openai:')) {
      return [
        // 優先分配使用者自訂的克隆聲音
        for (final p in CloudTts.clonedVoices) ('openai:${p.id}', p.gender, p.age),
        for (final v in CloudTts.openaiVoices) ('openai:${v.id}', v.voiceGender, v.age),
      ];
    }
    if (narrator.startsWith('mimo:')) {
      return [
        for (final v in CloudTts.mimoVoices) ('mimo:${v.id}', v.voiceGender, v.age),
      ];
    }
    if (narrator.startsWith('http:')) {
      return [
        for (final s in HttpTtsStore.instance.sources)
          (() {
            final (g, a) = traitsOfName(s.name);
            return ('http:${s.id}', g, a);
          })(),
      ];
    }
    // 離線多說話人模型
    if (narrator.isNotEmpty && !narrator.startsWith('edge:') && !narrator.startsWith('sys:')) {
      final hash = narrator.lastIndexOf('#');
      final vid = hash > 0 ? narrator.substring(0, hash) : narrator;
      final v = OfflineVoiceManager.instance.byId(vid);
      if (v != null && v.numSpeakers > 1) {
        return [
          for (var i = 0; i < v.numSpeakers.clamp(1, 16); i++) ('${v.id}#$i', TtsVoiceGender.unknown, TtsVoiceAge.unknown),
        ];
      }
    }
    // 預設（Edge 或系統語音）：使用內建 Edge 中文神經語音
    return [
      for (final v in EdgeTts.builtinVoices) ('edge:${v.shortName}', TtsVoiceGender.parse(v.gender), TtsVoiceAge.unknown),
    ];
  }

  /// 舊測試與呼叫端相容的候選清單
  static List<(String, String, String)> candidates() => [
        for (final v in EdgeTts.builtinVoices) ('edge:${v.shortName}', v.localName, v.gender),
      ];

  /// 智慧自動配音（完整移植 TTSAutoCast）：
  /// 依角色台詞數由多到少排序，結合 AI 角色名冊的性別與年齡（若無則退回啟發式性別判斷），
  /// 在目前主引擎候選池中挑選最貼合、使用次數最少、且不與旁白撞聲的聲音。
  static Map<String, String> autoAssign(
    String bookUrl,
    String content, {
    List<TtsDialogueCharacter>? roster,
  }) {
    final cast = load(bookUrl);
    final narrator = AppStore.instance.getS('ttsVoice');
    final pool = candidatePool(narratorOverride: narrator).where((c) => c.$1 != narrator).toList();
    if (pool.isEmpty) return const {};

    final usage = <String, int>{};
    for (final v in cast.values) {
      usage[v] = (usage[v] ?? 0) + 1;
    }

    final rosterMap = <String, TtsDialogueCharacter>{
      for (final c in roster ?? AiDialogueCastService.instance.rosterOf(bookUrl)) c.name: c,
    };
    final chapterChars = <String, int>{};
    final aiCh = AiDialogueCastService.instance.cachedChapter(bookUrl, content);
    if (aiCh != null) {
      for (final l in aiCh.lines) {
        if (l.speaker != null) chapterChars[l.speaker!] = (chapterChars[l.speaker!] ?? 0) + 1;
      }
    }
    for (final (n, c) in DialogueScript.characters(content)) {
      chapterChars.putIfAbsent(n, () => c);
    }
    for (final c in rosterMap.values) {
      chapterChars.putIfAbsent(c.name, () => c.lineCount);
    }

    final ordered = chapterChars.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final added = <String, String>{};
    for (final e in ordered) {
      final name = e.key;
      if (cast.containsKey(name)) continue;
      final meta = rosterMap[name];
      final gender = (meta != null && meta.gender != TtsVoiceGender.unknown)
          ? meta.gender
          : TtsVoiceGender.parse(DialogueScript.guessGender(content, name));
      final age = meta?.age ?? TtsVoiceAge.unknown;

      // 依性別篩選；若整個池皆未標性別（如離線多說話人）則允許直接配對
      final hasGenderedPool = pool.any((c) => c.$2 != TtsVoiceGender.unknown);
      List<(String, TtsVoiceGender, TtsVoiceAge)> options;
      if (hasGenderedPool) {
        if (gender == TtsVoiceGender.unknown) continue;
        options = pool.where((c) => c.$2 == gender).toList();
      } else {
        options = List.of(pool);
      }
      if (options.isEmpty) continue;

      int ageScore(TtsVoiceAge candAge) {
        if (age == TtsVoiceAge.unknown) return candAge == TtsVoiceAge.unknown ? 0 : 1;
        if (candAge == age) return 0;
        if (candAge == TtsVoiceAge.unknown) return 1;
        return 2;
      }

      options.sort((a, b) {
        final u = (usage[a.$1] ?? 0).compareTo(usage[b.$1] ?? 0);
        if (u != 0) return u;
        return ageScore(a.$3).compareTo(ageScore(b.$3));
      });
      final pick = options.first.$1;
      added[name] = pick;
      usage[pick] = (usage[pick] ?? 0) + 1;
    }
    if (added.isNotEmpty) save(bookUrl, {...cast, ...added});
    return added;
  }
}
