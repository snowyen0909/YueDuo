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

import Foundation

enum VoiceGender: String {
  case male, female, unknown
  init(parse raw: String?) {
    switch (raw ?? "").trimmed.lowercased() {
    case "male", "m", "男": self = .male
    case "female", "f", "女": self = .female
    default: self = .unknown
    }
  }
  var label: String { ["male": "男", "female": "女"][rawValue] ?? "" }
}

enum VoiceAge: String {
  case child, young, adult, elder, unknown
  init(parse raw: String?) {
    switch (raw ?? "").trimmed.lowercased() {
    case "child", "童", "孩": self = .child
    case "young", "少年", "少女", "青年": self = .young
    case "adult", "成年": self = .adult
    case "elder", "年長", "老": self = .elder
    default: self = .unknown
    }
  }
  var label: String { ["child": "孩童", "young": "年輕", "adult": "成年", "elder": "年長"][rawValue] ?? "" }
}

/// 一句對白的情緒（Azure 用 style、OpenAI／MiMo 用表演指示、httpTTS 用 {{emotion}}、其餘用語速音調音量微調）
enum Emotion: String, CaseIterable {
  case neutral, happy, sad, angry, fearful, surprised, gentle, cold, whisper, shout, serious, playful
  init(parse raw: String?) { self = Emotion(rawValue: (raw ?? "").trimmed.lowercased()) ?? .neutral }
  var label: String {
    switch self {
    case .neutral: return "平靜"
    case .happy: return "開心"
    case .sad: return "悲傷"
    case .angry: return "生氣"
    case .fearful: return "害怕"
    case .surprised: return "驚訝"
    case .gentle: return "溫柔"
    case .cold: return "冷淡"
    case .whisper: return "低語"
    case .shout: return "大喊"
    case .serious: return "嚴肅"
    case .playful: return "俏皮"
    }
  }
}

/// 空白字串當作沒有
func filled(_ v: Any?) -> String? {
  let s = JSON.text(v).trimmed
  return s.isEmpty ? nil : s
}

/// 單句台詞的表演方式
struct Delivery: Equatable {
  var emotion = Emotion.neutral
  var intensity = 2  // 1 輕微、2 明顯、3 強烈
  var instruct: String?
  var persona: String?
  var speaker: String?

  init(emotion: Emotion = .neutral, intensity: Int = 2, instruct: String? = nil, persona: String? = nil, speaker: String? = nil) {
    self.emotion = emotion
    self.intensity = min(max(intensity, 1), 3)
    self.instruct = instruct
    self.persona = persona
    self.speaker = speaker
  }
  init(json m: [String: Any]) {
    self.init(
      emotion: Emotion(parse: JSON.text(m["emotion"])), intensity: (m["intensity"] as? NSNumber)?.intValue ?? 2, instruct: filled(m["instruct"]),
      persona: filled(m["persona"]), speaker: filled(m["speaker"]))
  }
  var json: [String: Any] {
    var m: [String: Any] = ["emotion": emotion.rawValue, "intensity": intensity]
    m["instruct"] = filled(instruct)
    m["persona"] = filled(persona)
    m["speaker"] = filled(speaker)
    return m
  }

  var isNeutral: Bool { emotion == .neutral && filled(instruct) == nil }
  var description: String {
    if emotion == .neutral { return "平靜自然" }
    let d = emotion == .whisper ? "低聲耳語" : emotion == .shout ? "大聲喊叫" : emotion.label
    return (intensity == 1 ? "輕微" : intensity == 3 ? "強烈" : "明顯") + d
  }
  /// 給看得懂指示的雲端語音模型
  var cloudInstructions: String {
    var s = "朗讀小說中的角色台詞，像配音演員一樣演出。"
    if let p = filled(persona) { s += "角色：\(p)。" }
    s += "語氣：\(description)。"
    if let i = filled(instruct) { s += "表演指示：\(i)。" }
    return s
  }
  var cacheTag: String { "\(emotion.rawValue):\(intensity):\(instruct ?? ""):\(persona ?? "")" }
}

/// 不會演情緒的引擎：用語速、音調、音量微調近似
struct Prosody {
  var rate = 0, pitch = 0, volume = 0
  var isZero: Bool { rate == 0 && pitch == 0 && volume == 0 }
  private static func factor(_ p: Int, _ r: ClosedRange<Double>) -> Double { min(max(1 + Double(p) / 100, r.lowerBound), r.upperBound) }
  var rateFactor: Double { Self.factor(rate, 0.75...1.3) }
  var pitchFactor: Double { Self.factor(pitch, 0.75...1.3) }
  var volumeFactor: Double { Self.factor(volume, 0.45...1.25) }

  init() {}
  init(_ d: Delivery?) {
    guard let d, d.emotion != .neutral else { return }
    let v: (Double, Double, Double)
    switch d.emotion {
    case .neutral: v = (0, 0, 0)
    case .happy: v = (6, 6, 5)
    case .sad: v = (-10, -6, -10)
    case .angry: v = (8, 4, 15)
    case .fearful: v = (10, 8, -5)
    case .surprised: v = (6, 12, 8)
    case .gentle: v = (-6, -2, -8)
    case .cold: v = (-4, -6, -5)
    case .whisper: v = (-10, -4, -35)
    case .shout: v = (10, 10, 25)
    case .serious: v = (-4, -4, 0)
    case .playful: v = (6, 8, 3)
    }
    let k = d.intensity == 1 ? 0.5 : d.intensity == 3 ? 1.5 : 1
    rate = Int((v.0 * k).rounded())
    pitch = Int((v.1 * k).rounded())
    volume = Int((v.2 * k).rounded())
  }
}

/// AI 認出的角色（跨章累積）
struct CastCharacter: Identifiable {
  var name: String
  var aliases: [String] = []
  var gender = VoiceGender.unknown
  var age = VoiceAge.unknown
  var note: String?
  var lines = 0
  var firstChapter = 0
  var id: String { name }

  init(name: String, gender: VoiceGender = .unknown, age: VoiceAge = .unknown, note: String? = nil, firstChapter: Int = 0) {
    self.name = name
    self.gender = gender
    self.age = age
    self.note = note
    self.firstChapter = firstChapter
  }
  init?(json m: [String: Any]) {
    guard let n = filled(m["name"]) else { return nil }
    name = n
    aliases = (m["aliases"] as? [Any] ?? []).compactMap(filled)
    gender = VoiceGender(parse: JSON.text(m["gender"]))
    age = VoiceAge(parse: JSON.text(m["age"]))
    note = filled(m["voiceNote"])
    lines = (m["lineCount"] as? NSNumber)?.intValue ?? 0
    firstChapter = (m["firstChapter"] as? NSNumber)?.intValue ?? 0
  }
  var json: [String: Any] {
    var m: [String: Any] = ["name": name, "gender": gender.rawValue, "age": age.rawValue, "lineCount": lines, "firstChapter": firstChapter]
    if !aliases.isEmpty { m["aliases"] = aliases }
    m["voiceNote"] = filled(note)
    return m
  }
  /// 給雲端語音模型看的人設，例如「年長男性，沉穩低沉」
  var persona: String {
    let who = age.label + (gender == .male ? "男性" : gender == .female ? "女性" : "")
    return [who, note?.trimmed ?? ""].filter { !$0.isEmpty }.joined(separator: "，")
  }
  func merged(_ o: CastCharacter, add: Int = 0) -> CastCharacter {
    var c = self
    for a in o.aliases where a != name && !c.aliases.contains(a) { c.aliases.append(a) }
    if gender == .unknown { c.gender = o.gender }
    if age == .unknown { c.age = o.age }
    if filled(note) == nil { c.note = o.note }
    c.lines += add
    c.firstChapter = min(firstChapter, o.firstChapter)
    return c
  }
}

/// 一句引號對白的 AI 標註（座標對齊原文的 UTF-16 位置）
struct DialogueLine {
  var start: Int, end: Int
  var speaker: String?
  var delivery: Delivery?
}

/// 整章 AI 分析結果
struct ChapterDialogue {
  var hash: String
  var lines: [DialogueLine]
  var at: Int

  init(hash: String, lines: [DialogueLine], at: Int = Int(Date().timeIntervalSince1970 * 1000)) {
    self.hash = hash
    self.lines = lines
    self.at = at
  }
  init(json m: [String: Any]) {
    hash = JSON.text(m["h"])
    at = (m["at"] as? NSNumber)?.intValue ?? 0
    lines = (m["lines"] as? [[String: Any]] ?? []).map { l in
      DialogueLine(
        start: (l["s"] as? NSNumber)?.intValue ?? 0, end: (l["e"] as? NSNumber)?.intValue ?? 0, speaker: filled(l["sp"]),
        delivery: (l["d"] as? [String: Any]).map { Delivery(json: $0) })
    }
  }
  var json: [String: Any] {
    [
      "h": hash, "at": at,
      "lines": lines.map { l -> [String: Any] in
        var m: [String: Any] = ["s": l.start, "e": l.end]
        m["sp"] = filled(l.speaker)
        m["d"] = l.delivery?.json
        return m
      },
    ]
  }
  var speakers: [String] {
    var n: [String: Int] = [:]
    for l in lines { if let s = l.speaker { n[s, default: 0] += 1 } }
    return n.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map(\.key)
  }
}
