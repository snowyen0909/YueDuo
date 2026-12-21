// 個人聲音（iOS 17 Personal Voice，系統內建的聲音克隆）：查詢／請求授權、列出可用的系統聲音。
// 使用者先在「設定 › 輔助使用 › 個人聲音」錄好自己的聲音，授權後就能拿來朗讀。
// 作法參考 Yuedu-reader 的 SystemTTSVoiceCatalog（MPL-2.0）。
enum PersonalVoiceBridge {
  static func register(with registry: FlutterPluginRegistry) {
    guard let registrar = registry.registrar(forPlugin: "PersonalVoiceBridge") else { return }
    let channel = FlutterMethodChannel(name: "yueduo/personal_voice", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "status":
        if #available(iOS 17.0, *) {
          result(statusName(AVSpeechSynthesizer.personalVoiceAuthorizationStatus))
        } else {
          result("unsupported")
        }
      case "request":
        if #available(iOS 17.0, *) {
          AVSpeechSynthesizer.requestPersonalVoiceAuthorization { status in
            DispatchQueue.main.async { result(statusName(status)) }
          }
        } else {
          result("unsupported")
        }
      case "voices":
        var list: [[String: String]] = []
        for voice in AVSpeechSynthesisVoice.speechVoices() {
          var personal = false
          if #available(iOS 17.0, *) { personal = voice.voiceTraits.contains(.isPersonalVoice) }
          list.append([
            "identifier": voice.identifier,
            "name": voice.name,
            "language": voice.language,
            "quality": String(voice.quality.rawValue),
            "personal": personal ? "1" : "0",
          ])
        }
        result(list)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  @available(iOS 17.0, *)
  private static func statusName(_ status: AVSpeechSynthesizer.PersonalVoiceAuthorizationStatus) -> String {
    switch status {
    case .authorized: return "authorized"
    case .denied: return "denied"
    case .unsupported: return "unsupported"
    case .notDetermined: return "notDetermined"
    @unknown default: return "unknown"
    }
  }
}
