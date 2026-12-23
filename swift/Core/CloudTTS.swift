// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// 雲端語音：Azure（官方 API）、OpenAI 相容（/audio/speech）、小米 MiMo，以及 Legado 的 httpTTS 朗讀引擎。
// OpenAI 相容端點也能接自架的聲音克隆伺服器（CosyVoice、IndexTTS、GPT-SoVITS 等）。
//
// 部分移植自 Yuedu-reader（MPL-2.0，© CHANG-JUI-LIN 與貢獻者）：
//   Modules/Core/TTS/OpenAICompatibleTTS.swift、ImportedTTSSource.swift、TTSSourceImport.swift、TTSAudioProvider.swift
// https://github.com/CHANG-JUI-LIN/Yuedu-reader

import Foundation

private func clip(_ v: Double, _ lo: Double, _ hi: Double) -> Double { min(max(v, lo), hi) }
private func brief(_ s: String, _ n: Int) -> String { String(s.prefix(n)) }

/// 依檔頭判斷音訊格式；認不出來回傳空字串
enum AudioKind {
  static func ext(_ d: Data) -> String {
    let b = [UInt8](d.prefix(12))
    func at(_ i: Int, _ s: String) -> Bool { b.count >= i + s.utf8.count && Array(b[i..<(i + s.utf8.count)]) == Array(s.utf8) }
    if at(0, "ID3") { return "mp3" }
    if b.count > 1, b[0] == 0xFF, b[1] & 0xE0 == 0xE0 { return b[1] & 0xF6 == 0xF0 ? "aac" : "mp3" }
    if at(0, "RIFF"), at(8, "WAVE") { return "wav" }
    if at(0, "OggS") { return "ogg" }
    if at(0, "fLaC") { return "flac" }
    return at(4, "ftyp") ? "m4a" : ""
  }
  /// 看起來是文字（錯誤訊息、額度用完的網頁）
  static func isText(_ d: Data, _ type: String) -> Bool {
    let t = type.lowercased()
    if t.contains("json") || t.hasPrefix("text/") { return true }
    let h = String(decoding: d.prefix(64), as: UTF8.self).trimmed
    return h.hasPrefix("{") || h.hasPrefix("[") || h.hasPrefix("<")
  }
}

// MARK: - Azure

enum AzureTTS {
  static var key: String { Prefs.shared.string("azureKey").trimmed }
  static var region: String { Prefs.shared.string("azureRegion").trimmed.lowercased() }
  static var configured: Bool { !key.isEmpty && !region.isEmpty }

  private static let table: [(String, String, VoiceGender, String, String)] = [
    ("zh-CN-XiaoxiaoNeural", "曉曉", .female, "cheerful,sad,angry,fearful,gentle,affectionate,calm,whisper,serious,friendly,chat,lyrical", ""),
    ("zh-CN-XiaoyiNeural", "曉伊", .female, "cheerful,sad,angry,fearful,gentle,affectionate,disgruntled,serious", ""),
    ("zh-CN-YunxiNeural", "雲希", .male, "cheerful,sad,angry,fearful,depressed,disgruntled,serious,calm,chat", "Boy,YoungAdultMale,OlderAdultMale,SeniorMale"),
    ("zh-CN-YunjianNeural", "雲健", .male, "angry,cheerful,sad,serious,depressed,disgruntled", ""),
    ("zh-CN-YunyangNeural", "雲揚", .male, "narration-professional,customerservice", ""),
    ("zh-CN-YunxiaNeural", "雲夏", .male, "calm,fearful,cheerful,angry,sad", ""),
    (
      "zh-CN-XiaomoNeural", "曉墨", .female, "cheerful,sad,angry,fearful,gentle,affectionate,calm,serious,disgruntled,depressed",
      "Girl,YoungAdultFemale,OlderAdultFemale,SeniorFemale"
    ),
    ("zh-TW-HsiaoChenNeural", "曉臻", .female, "", ""), ("zh-TW-HsiaoYuNeural", "曉雨", .female, "", ""), ("zh-TW-YunJheNeural", "雲哲", .male, "", ""),
    ("zh-HK-HiuMaanNeural", "曉曼", .female, "", ""), ("zh-HK-WanLungNeural", "雲龍", .male, "", ""),
  ]
  static let builtin: [CloudVoiceInfo] = table.map { v in
    func l(_ s: String) -> [String] { s.isEmpty ? [] : s.components(separatedBy: ",") }
    return CloudVoiceInfo(id: v.0, name: v.1, locale: String(v.0.prefix(5)), gender: v.2, styles: l(v.3), roles: l(v.4))
  }
  private static let fetched = Locked<[CloudVoiceInfo]>([])
  static var known: [CloudVoiceInfo] {
    let l = fetched.with { $0 }
    return l.isEmpty ? builtin : l
  }

  private static let roles: [String: (String, VoiceGender, VoiceAge)] = [
    "Girl": ("小女孩", .female, .child), "Boy": ("小男孩", .male, .child), "YoungAdultFemale": ("年輕女性", .female, .young),
    "YoungAdultMale": ("年輕男性", .male, .young), "OlderAdultFemale": ("成年女性", .female, .adult), "OlderAdultMale": ("成年男性", .male, .adult),
    "SeniorFemale": ("年長女性", .female, .elder), "SeniorMale": ("年長男性", .male, .elder), "Narrator": ("旁白", .unknown, .unknown),
  ]
  static func roleLabel(_ r: String) -> String { roles[r]?.0 ?? r }
  static func roleTraits(_ r: String) -> (VoiceGender, VoiceAge) { roles[r].map { ($0.1, $0.2) } ?? (.unknown, .unknown) }

  private static let styles: [Emotion: [String]] = [
    .happy: ["cheerful", "excited", "affectionate", "friendly", "chat"], .sad: ["sad", "depressed", "sorry"], .angry: ["angry", "disgruntled"],
    .fearful: ["fearful", "terrified", "embarrassed"], .surprised: ["excited", "cheerful"], .gentle: ["gentle", "affectionate", "calm", "lyrical"],
    .cold: ["unfriendly", "serious", "disgruntled", "calm"], .whisper: ["whispering", "whisper"], .shout: ["shouting", "angry"],
    .serious: ["serious", "calm"], .playful: ["cheerful", "affectionate", "friendly"],
  ]
  /// `zh-CN-YunxiNeural|Boy` → 聲音與角色
  static func parse(_ raw: String) -> (id: String, role: String?) {
    guard let i = raw.firstIndex(of: "|"), i > raw.startIndex else { return (raw, nil) }
    return (String(raw[..<i]).trimmed, filled(String(raw[raw.index(after: i)...])))
  }

  static func ssml(_ text: String, _ ref: String, speed: Double, pitch: Double, delivery: Delivery?, supported: [String]?) -> String {
    let (voice, role) = parse(ref)
    var style: String?
    if let d = delivery, let prefs = styles[d.emotion] { style = supported == nil ? prefs.first : prefs.first { supported!.contains($0) } }
    let p = delivery.map { !$0.isNeutral && style == nil } == true ? Prosody(delivery) : Prosody()
    func pct(_ v: Double) -> String { String(format: "%+d%%", Int(((v - 1) * 100).rounded())) }
    let rate = pct(clip(speed * p.rateFactor, 0.4, 2.5)), tone = pct(clip(pitch * p.pitchFactor, 0.5, 1.5))
    let vol = p.volume == 0 ? "" : " volume='\(String(format: "%+d%%", p.volume))'"
    var inner = "<prosody rate='\(rate)' pitch='\(tone)'\(vol)>\(EdgeTTS.escape(text))</prosody>"
    var ns = ""
    if style != nil || role != nil {
      var a = ""
      if let role { a += " role='\(EdgeTTS.escape(role))'" }
      if let style { a += " style='\(style)' styledegree='\(delivery?.intensity == 1 ? "0.8" : delivery?.intensity == 3 ? "1.5" : "1.15")'" }
      inner = "<mstts:express-as\(a)>\(inner)</mstts:express-as>"
      ns = " xmlns:mstts='http://www.w3.org/2001/mstts'"
    }
    return "<speak version='1.0' xmlns='http://www.w3.org/2001/10/synthesis'\(ns) xml:lang='\(voice.prefix(5))'><voice name='\(voice)'>\(inner)</voice></speak>"
  }

  private static func check(_ code: Int, _ d: Data) throws {
    switch code {
    case 200: return
    case 401, 403: throw AppError("Azure 金鑰或地區不正確（HTTP \(code)）")
    case 429: throw AppError("太頻繁或超過免費額度，稍後再試（HTTP 429）")
    case 400: throw AppError("這個聲音不存在或文字格式有誤（HTTP 400）")
    default: throw AppError("Azure 語音服務錯誤（HTTP \(code)）" + brief(String(decoding: d, as: UTF8.self), 120))
    }
  }
  static func synthesize(_ text: String, _ ref: String, speed: Double = 1, pitch: Double = 1, delivery: Delivery? = nil, key: String? = nil, region: String? = nil) async throws -> Data {
    let k = key ?? self.key, r = region ?? self.region
    if k.isEmpty || r.isEmpty { throw AppError("還沒有設定 Azure 金鑰") }
    let meta = known.first { $0.id == parse(ref).id }
    let (d, code, _, _) = try await HTTP.data(
      "https://\(r).tts.speech.microsoft.com/cognitiveservices/v1", method: "POST",
      body: ssml(text, ref, speed: speed, pitch: pitch, delivery: delivery, supported: meta?.styles),
      headers: [
        "Ocp-Apim-Subscription-Key": k, "Content-Type": "application/ssml+xml", "X-Microsoft-OutputFormat": "audio-24khz-48kbitrate-mono-mp3",
        "User-Agent": "legado-flutter",
      ], timeout: 30)
    try check(code, d)
    return d
  }
  /// 這個地區可用的中文聲音
  static func voices(key: String? = nil, region: String? = nil) async throws -> [CloudVoiceInfo] {
    let (d, code, _, _) = try await HTTP.data(
      "https://\(region ?? self.region).tts.speech.microsoft.com/cognitiveservices/voices/list", headers: ["Ocp-Apim-Subscription-Key": key ?? self.key])
    try check(code, d)
    let l = (JSON.parse(String(decoding: d, as: UTF8.self)) as? [[String: Any]] ?? []).compactMap { j -> CloudVoiceInfo? in
      let loc = JSON.text(j["Locale"]), id = JSON.text(j["ShortName"])
      guard ["zh", "wuu", "yue"].contains(where: loc.hasPrefix) else { return nil }
      return CloudVoiceInfo(
        id: id, name: filled(j["LocalName"]) ?? filled(j["DisplayName"]) ?? id, locale: loc, gender: VoiceGender(parse: JSON.text(j["Gender"])),
        styles: (j["StyleList"] as? [Any] ?? []).map { JSON.text($0) }, roles: (j["RolePlayList"] as? [Any] ?? []).map { JSON.text($0) }.filter { $0 != "Default" })
    }
    if !l.isEmpty { fetched.with { $0 = l } }
    return l
  }
}

// MARK: - OpenAI 相容、MiMo

struct ClonedVoiceProfile: Identifiable {
  var id: String
  var label = ""
  var gender = VoiceGender.unknown
  var age = VoiceAge.unknown
  var audio = ""  // 參考音檔（可選）
  var text = ""
  var name: String { label.trimmed.isEmpty ? id : label.trimmed }

  init(id: String) { self.id = id }
  init(json m: [String: Any]) {
    id = JSON.text(m["id"]).trimmed
    label = JSON.text(m["label"]).trimmed
    gender = VoiceGender(parse: JSON.text(m["gender"]))
    age = VoiceAge(parse: JSON.text(m["age"]))
    audio = JSON.text(m["refAudioPath"]).trimmed
    text = JSON.text(m["refText"]).trimmed
  }
  var json: [String: Any] {
    var m: [String: Any] = ["id": id, "gender": gender.rawValue, "age": age.rawValue]
    m["label"] = filled(label)
    m["refAudioPath"] = filled(audio)
    m["refText"] = filled(text)
    return m
  }
  /// 換過 App 容器後絕對路徑會變：依檔名再找一次
  var audioURL: URL? {
    if audio.isEmpty { return nil }
    let u = URL(fileURLWithPath: audio)
    if FileManager.default.fileExists(atPath: u.path) { return u }
    let v = Self.folder.appendingPathComponent(u.lastPathComponent)
    return FileManager.default.fileExists(atPath: v.path) ? v : nil
  }
  static var folder: URL { Paths.dir("cloned_refs") }
}

enum CloudService: String { case openai, mimo }

enum CloudTTS {
  struct Preset: Identifiable { var id: String, label: String, base: String, model: String, hint: String }
  struct Voice: Identifiable { var id: String, name: String, gender: VoiceGender, age: VoiceAge }

  static let presets = [
    Preset(id: "openai", label: "OpenAI 官方", base: "https://api.openai.com/v1", model: "gpt-4o-mini-tts", hint: "支援自然語言表演指示"),
    Preset(id: "siliconflow", label: "SiliconFlow（CosyVoice2 / Fish）", base: "https://api.siliconflow.cn/v1", model: "FunAudioLLM/CosyVoice2-0.5B", hint: "支援系統音色與上傳參考音檔克隆"),
    Preset(id: "cosyvoice", label: "自架 CosyVoice / IndexTTS", base: "http://192.168.1.100:9880/v1", model: "cosyvoice-v2", hint: "區域網路自架聲音克隆，免金鑰"),
    Preset(id: "gptsovits", label: "自架 GPT-SoVITS（OpenAI 橋接）", base: "http://192.168.1.100:9880/v1", model: "gpt-sovits", hint: "填入模型／角色名稱為自訂聲音"),
  ]
  static let openaiVoices: [Voice] = [
    ("coral", "女", VoiceAge.young), ("nova", "女", .young), ("shimmer", "女", .adult), ("sage", "女", .adult), ("alloy", "女", .adult), ("marin", "女", .young),
    ("ash", "男", .adult), ("echo", "男", .young), ("onyx", "男", .elder), ("fable", "男", .young), ("ballad", "男", .adult), ("verse", "男", .adult), ("cedar", "男", .elder),
  ].map { v in Voice(id: v.0, name: "\(v.0.capitalized)・\(v.1)聲", gender: VoiceGender(parse: v.1), age: v.2) }
  static let mimoVoices = [
    Voice(id: "冰糖", name: "冰糖・中文女聲", gender: .female, age: .young), Voice(id: "茉莉", name: "茉莉・中文女聲", gender: .female, age: .adult),
    Voice(id: "苏打", name: "蘇打・中文男聲", gender: .male, age: .young), Voice(id: "白桦", name: "白樺・中文男聲", gender: .male, age: .adult),
    Voice(id: "mimo_default", name: "MiMo 預設", gender: .unknown, age: .unknown),
  ]
  static let defaultModel = "gpt-4o-mini-tts"
  static func defaultBase(_ s: CloudService) -> String { s == .openai ? "https://api.openai.com/v1" : "https://api.xiaomimimo.com/v1" }
  private static let narration = "以平穩自然、適合長時間聆聽的語氣朗讀小說旁白。"

  private static func s(_ k: String) -> String { Prefs.shared.string(k).trimmed }
  static func key(_ v: CloudService) -> String { s(v == .openai ? "openaiTtsKey" : "mimoTtsKey") }
  static func base(_ v: CloudService) -> String { filled(s(v == .openai ? "openaiTtsBase" : "mimoTtsBase")) ?? defaultBase(v) }
  static var model: String { filled(s("openaiTtsModel")) ?? defaultModel }
  /// 自架伺服器可以不需要金鑰，只要填了端點就算設定好
  static func configured(_ v: CloudService) -> Bool { !key(v).isEmpty || (v == .openai && !s("openaiTtsBase").isEmpty) }

  static var customNames: [String] { s("openaiTtsCustomVoices").splitting("[,，\\n]").map(\.trimmed).filter { !$0.isEmpty } }
  static var cloned: [ClonedVoiceProfile] {
    var seen = Set<String>()
    let l = (Prefs.shared.list("openaiTtsClonedProfiles") ?? []).compactMap { $0 as? [String: Any] }.map { ClonedVoiceProfile(json: $0) }
    return (l + customNames.map { ClonedVoiceProfile(id: $0) }).filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
  }
  static func saveCloned(_ l: [ClonedVoiceProfile]) { Prefs.shared.set("openaiTtsClonedProfiles", l.map(\.json)) }

  static func body(_ sv: CloudService, _ voice: String, _ text: String, speed: Double, delivery: Delivery?, refAudio: String?, refText: String?) -> [String: Any] {
    let instr = delivery?.cloudInstructions ?? narration
    if sv == .mimo {
      return [
        "model": "mimo-v2.5-tts", "messages": [["role": "user", "content": instr], ["role": "assistant", "content": text]], "audio": ["format": "wav", "voice": voice],
      ]
    }
    var m: [String: Any] = ["model": model, "voice": voice, "input": text, "instructions": instr, "response_format": "mp3"]
    if abs(speed - 1) > 0.01 { m["speed"] = (clip(speed, 0.25, 4) * 100).rounded() / 100 }
    if let refAudio {
      var r: [String: Any] = ["audio": refAudio]
      r["text"] = filled(refText)
      m["references"] = [r]
    }
    return m
  }

  static func synthesize(_ sv: CloudService, _ voice: String, _ text: String, speed: Double = 1, delivery: Delivery? = nil) async throws -> (Data, String) {
    guard configured(sv) else { throw AppError(sv == .mimo ? "還沒設定 MiMo 金鑰" : "還沒設定 OpenAI 相容語音") }
    var audio: String?, refText: String?
    if sv == .openai, let p = cloned.first(where: { $0.id == voice }), let u = p.audioURL, let d = try? Data(contentsOf: u), !d.isEmpty {
      let e = u.pathExtension.lowercased()
      audio = "data:audio/\(e == "wav" ? "wav" : e == "m4a" ? "mp4" : "mpeg");base64,\(d.base64EncodedString())"
      refText = p.text
    }
    var h = ["Content-Type": "application/json"]
    let k = key(sv)
    if sv == .mimo { h["api-key"] = k } else if !k.isEmpty { h["Authorization"] = "Bearer \(k)" }
    let url = base(sv).removing("/+$") + (sv == .mimo ? "/chat/completions" : "/audio/speech")
    let (d, code, _, _) = try await HTTP.data(
      url, method: "POST", body: JSON.string(body(sv, voice, text, speed: speed, delivery: delivery, refAudio: audio, refText: refText)), headers: h, timeout: 60)
    if code >= 400 { throw AppError("\(sv == .mimo ? "MiMo" : "OpenAI") 語音 HTTP \(code)：\(brief(String(decoding: d, as: UTF8.self), 200))") }
    var out = d
    if sv == .mimo {
      let j = JSON.parse(String(decoding: d, as: UTF8.self)) as? [String: Any]
      let m = (j?["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any]
      guard let b = (m?["audio"] as? [String: Any])?["data"] as? String, let a = Data(base64Encoded: b), !a.isEmpty else { throw AppError("MiMo 沒有回傳音訊") }
      out = a
    }
    let e = AudioKind.ext(out)
    if e.isEmpty { throw AppError("雲端語音回傳的不是音訊") }
    return (out, e)
  }
  static func label(_ sv: CloudService, _ voice: String) -> String {
    (sv == .mimo ? mimoVoices : openaiVoices).first { $0.id == voice }?.name ?? (sv == .openai ? cloned.first { $0.id == voice }?.name : nil) ?? voice
  }
}

// MARK: - Legado httpTTS

struct HttpTTSSource: Identifiable, @unchecked Sendable {
  var raw: [String: Any]
  func str(_ k: String) -> String { JSON.text(raw[k]).trimmed }
  var id: String { filled(raw["id"]) ?? "\(name)|\(url)" }
  var name: String { filled(raw["name"]) ?? "TTS" }
  var url: String { str("url") }
  var hasLogin: Bool { !str("loginUrl").isEmpty || !str("loginUi").isEmpty }

  /// 給 JS 引擎用的書源外殼：jsLib、header、登入資訊都掛在這上面
  var source: BookSource {
    var m: [String: Any] = ["bookSourceUrl": "httptts://\(id)", "bookSourceName": name]
    for k in ["jsLib", "header", "loginUrl", "loginUi", "concurrentRate"] { if let v = raw[k], !(v is NSNull) { m[k] = v } }
    return BookSource(m)
  }
}

enum HttpTTS {
  private static let storeKey = "httpTtsSources"
  static var sources: [HttpTTSSource] { (JSON.parse(KvStore.shared.get(storeKey) ?? "[]") as? [[String: Any]] ?? []).map { HttpTTSSource(raw: $0) } }
  static func find(_ id: String) -> HttpTTSSource? { sources.first { $0.id == id } }
  static func save(_ l: [HttpTTSSource]) { KvStore.shared.put(storeKey, JSON.string(l.sorted { $0.name < $1.name }.map(\.raw))) }

  /// 單一物件、陣列、或一行一個物件
  static func parse(_ text: String) -> [HttpTTSSource] {
    func take(_ v: Any?) -> [HttpTTSSource] {
      if let l = v as? [Any] { return l.flatMap(take) }
      if let m = v as? [String: Any], filled(m["url"]) != nil { return [HttpTTSSource(raw: m)] }
      return []
    }
    if let v = JSON.parse(text.trimmed) { return take(v) }
    return text.components(separatedBy: "\n").flatMap { take(JSON.parse($0.trimmed)) }
  }
  /// 同一個網址視為同一個引擎（覆蓋更新）
  static func add(_ l: [HttpTTSSource]) {
    var all = sources
    for s in l { if let i = all.firstIndex(where: { $0.url == s.url || $0.id == s.id }) { all[i] = s } else { all.append(s) } }
    save(all)
  }
  static func remove(_ id: String) { save(sources.filter { $0.id != id }) }

  /// `次數/毫秒`，或單一數字＝每次間隔毫秒
  private actor Gate {
    private var next: [String: [Date]] = [:]
    func reserve(_ key: String, _ rate: String) -> Double {
      let p = rate.components(separatedBy: "/")
      let count = p.count > 1 ? Int(p[0].trimmed) ?? 1 : 1, window = (Double(p.last!.trimmed) ?? 0) / 1000
      if window <= 0 || count <= 0 { return 0 }
      var h = (next[key] ?? []).suffix(count).map { $0 }
      var at = Date()
      if h.count >= count { at = max(at, h[0].addingTimeInterval(window)) }
      h.append(at)
      next[key] = h
      return at.timeIntervalSinceNow
    }
  }
  private static let gate = Gate()
  private static let worker = ScriptWorker("tts")

  static func synthesize(_ s: HttpTTSSource, _ text: String, _ speed: Double, delivery d: Delivery? = nil) async throws -> (Data, String) {
    let src = s.source
    let vars: [String: Any] = [
      "speakText": text, "speakSpeed": Int(clip((speed * 10).rounded(), 0, 50)), "emotion": d?.emotion.rawValue ?? "neutral",
      "emotionDesc": d?.description ?? "平靜自然", "emotionIntensity": d?.intensity ?? 2, "instruct": d?.instruct ?? "", "speaker": d?.speaker ?? "",
    ]
    let q = try await worker.run { w in AnalyzedURL(s.url, source: src, script: w, vars: vars) }
    let wait = await gate.reserve(s.id, s.str("concurrentRate"))
    if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
    let (data, code, hs, _) = try await HTTP.data(q.url, method: q.method, body: q.body, headers: q.headers, timeout: 30)
    if code >= 400 { throw AppError("朗讀引擎回應 HTTP \(code)") }
    if data.isEmpty { throw AppError("朗讀引擎回傳空的內容") }
    var audio = data
    if AudioKind.isText(data, hs["content-type"] ?? "") {
      let body = String(decoding: data, as: UTF8.self)
      guard let a = await extract(s, body, code) else {
        Log.add("\(s.name) 回傳文字：\(brief(body, 120))")
        throw AppError("朗讀引擎回傳的不是音訊")
      }
      audio = a
    }
    let e = AudioKind.ext(audio)
    if e.isEmpty { throw AppError("認不出朗讀引擎的音訊格式") }
    return (audio, e)
  }

  /// 有些引擎回 JSON，交給 loginCheckJs 取出音訊（base64 或網址）
  private static func extract(_ s: HttpTTSSource, _ body: String, _ code: Int) async -> Data? {
    let js = s.str("loginCheckJs")
    if js.isEmpty { return nil }
    let wrapped =
      "(function(){var __b=\(JSON.literal(body));var result={code:function(){return \(code);},body:function(){return {string:function(){return __b;}};}};"
      + "result.body.string=function(){return __b;};return (function(){\(js)\n})();})()"
    let v = try? await worker.run { w in JSON.text(w.context(s.source).eval(wrapped)).trimmed }
    guard let v, !v.isEmpty else { return nil }
    if v.hasPrefix("http") {
      guard let q = try? await worker.run({ w in AnalyzedURL(v, source: s.source, script: w) }),
        let r = try? await HTTP.data(q.url, method: q.method, body: q.body, headers: q.headers, timeout: 30), r.1 < 400, !r.0.isEmpty
      else { return nil }
      return r.0
    }
    let b = v.hasPrefix("data:") ? v.components(separatedBy: ",").dropFirst().joined(separator: ",") : v
    let d = Data(looseBase64: b)
    return d.isEmpty ? nil : d
  }
}
