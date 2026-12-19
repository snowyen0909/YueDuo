// iOS 原生離線 OCR 橋接（使用 Apple Vision VNRecognizeTextRequest，零模型下載、跑 Apple 神經引擎）
final class MangaOcrBridge {
  static func register(with registry: FlutterPluginRegistry) {
    guard let registrar = registry.registrar(forPlugin: "MangaOcrBridge") else { return }
    let channel = FlutterMethodChannel(name: "yueduo/manga_ocr", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, result in
      guard call.method == "recognize" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard
        let args = call.arguments as? [String: Any],
        let typed = args["bytes"] as? FlutterStandardTypedData
      else {
        result(FlutterError(code: "BAD_ARGS", message: "Missing image bytes", details: nil))
        return
      }
      let lang = (args["lang"] as? String) ?? "auto"
      let data = typed.data
      DispatchQueue.global(qos: .userInitiated).async {
        guard let image = UIImage(data: data), let cgImage = image.cgImage else {
          DispatchQueue.main.async {
            result(FlutterError(code: "DECODE_FAIL", message: "Unable to decode image", details: nil))
          }
          return
        }
        let request = VNRecognizeTextRequest { req, err in
          if let err = err {
            DispatchQueue.main.async {
              result(FlutterError(code: "OCR_FAIL", message: err.localizedDescription, details: nil))
            }
            return
          }
          let observations = (req.results as? [VNRecognizedTextObservation]) ?? []
          var items: [[String: Any]] = []
          items.reserveCapacity(observations.count)
          for obs in observations {
            guard let top = obs.topCandidates(1).first else { continue }
            let text = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { continue }
            let box = obs.boundingBox
            // Vision 座標原點在左下角，轉成 Flutter 左上角標準化座標（0..1）
            let yTop = max(0.0, min(1.0, 1.0 - box.origin.y - box.size.height))
            items.append([
              "text": text,
              "x": Double(box.origin.x),
              "y": Double(yTop),
              "w": Double(box.size.width),
              "h": Double(box.size.height),
            ])
          }
          DispatchQueue.main.async { result(items) }
        }
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        if #available(iOS 16.0, *) {
          request.revision = VNRecognizeTextRequestRevision3
          if lang == "auto" {
            request.automaticallyDetectsLanguage = true
          }
        }
        switch lang {
        case "ja":
          request.recognitionLanguages = ["ja-JP", "en-US"]
        case "ko":
          request.recognitionLanguages = ["ko-KR", "en-US"]
        case "en":
          request.recognitionLanguages = ["en-US"]
        case "zh":
          request.recognitionLanguages = ["zh-Hant", "zh-Hans", "en-US"]
        default:
          request.recognitionLanguages = ["ja-JP", "ko-KR", "en-US", "zh-Hant", "zh-Hans"]
        }
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
          try handler.perform([request])
        } catch {
          DispatchQueue.main.async {
            result(FlutterError(code: "OCR_FAIL", message: error.localizedDescription, details: nil))
          }
        }
      }
    }
  }
}
