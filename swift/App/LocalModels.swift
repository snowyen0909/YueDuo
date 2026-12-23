import Foundation

/// 可以下載到手機上的漫畫翻譯模型
struct LocalModel: Identifiable {
  struct File { var name: String, url: String, bytes: Int }
  var id: String, name: String, family: String, mb: Int, files: [File]

  private static let hf = "https://huggingface.co/"
  static let ocr = LocalModel(
    id: "manga_ocr_pack", name: "日漫離線 OCR 模型包", family: "manga_ocr", mb: 201,
    files: [
      File(name: "comic-text-detector.onnx", url: hf + "mayocream/comic-text-detector-onnx/resolve/main/comic-text-detector.onnx", bytes: 94_700_000),
      File(name: "encoder_model_quantized.onnx", url: hf + "onnx-community/manga-ocr-base-ONNX/resolve/main/onnx/encoder_model_quantized.onnx", bytes: 86_900_000),
      File(name: "decoder_model_quantized.onnx", url: hf + "onnx-community/manga-ocr-base-ONNX/resolve/main/onnx/decoder_model_quantized.onnx", bytes: 29_700_000),
      File(name: "vocab.txt", url: hf + "kha-white/manga-ocr-base/resolve/main/vocab.txt", bytes: 24000),
    ])
  private static func llm(_ id: String, _ name: String, _ family: String, _ mb: Int, _ file: String, _ repo: String, _ bytes: Int) -> LocalModel {
    LocalModel(id: id, name: name, family: family, mb: mb, files: [File(name: file, url: "\(hf)\(repo)/resolve/main/\(file)", bytes: bytes)])
  }
  static let llms = [
    llm("qwen3_0_6b", "Qwen3 0.6B（輕量多語）", "qwen3", 378, "Qwen3-0.6B-Q4_K_M.gguf", "unsloth/Qwen3-0.6B-GGUF", 396_700_000),
    llm("hymt_1_8b_q2", "混元翻譯 1.8B（精簡）", "hymt", 742, "HY-MT1.5-1.8B.Q2_K.gguf", "mradermacher/HY-MT1.5-1.8B-GGUF", 777_500_000),
    llm("hymt_1_8b_q4", "混元翻譯 1.8B（標準）", "hymt", 1081, "HY-MT1.5-1.8B-Q4_K_M.gguf", "tencent/HY-MT1.5-1.8B-GGUF", 1_133_000_000),
    llm("sakura_1_5b", "Sakura 1.5B（日漫專精）", "sakura", 1201, "sakura-1.5b-qwen2.5-v1.0-Q5KS.gguf", "shing3232/Sakura-1.5B-Qwen2.5-v1.0-GGUF-IMX", 1_259_000_000),
  ]
}

/// 下載到檔案並回報進度；取消就停
final class FileDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
  private let to: URL, tell: @Sendable (Int, Int) -> Void
  private var done: CheckedContinuation<Void, Error>?
  private var last = Date.distantPast, failure: Error?
  private init(_ to: URL, _ tell: @escaping @Sendable (Int, Int) -> Void) {
    self.to = to
    self.tell = tell
  }
  static func run(_ url: String, to: URL, _ tell: @escaping @Sendable (_ got: Int, _ total: Int) -> Void) async throws {
    guard let u = URL(string: url) else { throw AppError("網址格式不對") }
    let d = FileDownload(to, tell), c = URLSessionConfiguration.default
    c.timeoutIntervalForRequest = 60
    let s = URLSession(configuration: c, delegate: d, delegateQueue: nil), t = s.downloadTask(with: u)
    defer { s.finishTasksAndInvalidate() }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { k in
        d.done = k
        t.resume()
      }
    } onCancel: { t.cancel() }
  }
  func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten w: Int64, totalBytesExpectedToWrite n: Int64) {
    if Date().timeIntervalSince(last) < 0.15 { return }
    last = Date()
    tell(Int(w), Int(n))
  }
  func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo u: URL) {
    let code = (t.response as? HTTPURLResponse)?.statusCode ?? 0
    if !(200..<300).contains(code) {
      failure = AppError("HTTP \(code)")
      return
    }
    do {
      try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
      try? FileManager.default.removeItem(at: to)
      try FileManager.default.moveItem(at: u, to: to)
    } catch { failure = error }
  }
  func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) {
    if let e = failure ?? e { done?.resume(throwing: (e as? URLError)?.code == .cancelled ? CancellationError() : e) } else { done?.resume() }
    done = nil
  }
}

@MainActor
final class LocalModels: ObservableObject {
  static let shared = LocalModels()
  @Published private(set) var progress: [String: (got: Int, total: Int)] = [:]
  private var tasks: [String: Task<Void, Error>] = [:]

  nonisolated static let root: URL = {
    var u = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("manga_models")
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    var v = URLResourceValues()
    v.isExcludedFromBackup = true
    try? u.setResourceValues(v)
    return u
  }()
  nonisolated static func dir(_ m: LocalModel) -> URL { root.appendingPathComponent(m.id) }
  nonisolated static func ready(_ m: LocalModel) -> Bool { m.files.allSatisfy { ((try? FileManager.default.attributesOfItem(atPath: dir(m).appendingPathComponent($0.name).path)[.size] as? Int) ?? 0) ?? 0 >= 1024 } }
  func has(_ m: LocalModel) -> Bool { Self.ready(m) }

  /// 自己匯入的 GGUF；只記檔名，資料夾位置會變
  nonisolated static var custom: URL? {
    guard let n = filled(Prefs.shared.string("mangaCustomGgufPath")) else { return nil }
    let u = root.appendingPathComponent("custom").appendingPathComponent((n as NSString).lastPathComponent)
    return FileManager.default.fileExists(atPath: u.path) ? u : nil
  }
  nonisolated static var selected: LocalModel { LocalModel.llms.first { $0.id == MangaTrans.localModel } ?? LocalModel.llms[0] }
  nonisolated static var selectedName: String {
    if MangaTrans.localModel == "custom" { return custom?.lastPathComponent ?? "未匯入模型" }
    return selected.name + (ready(selected) ? "" : " · 未下載")
  }

  func use(_ m: LocalModel) {
    if m.id == LocalModel.ocr.id { return Prefs.shared.set("mangaOcrEngine", "manga_ocr") }
    Prefs.shared.set("mangaLocalLlmId", m.id)
    MangaTrans.setActive(MangaTrans.local)
  }

  func download(_ m: LocalModel) async throws {
    if tasks[m.id] != nil { return }
    let all = m.files.reduce(0) { $0 + $1.bytes }, mirror = Prefs.shared.bool("mangaUseHfMirror"), id = m.id
    progress[id] = (0, all)
    let t = Task {
      var before = 0
      for f in m.files {
        try Task.checkCancellation()
        let to = Self.dir(m).appendingPathComponent(f.name), base = before
        if ((try? FileManager.default.attributesOfItem(atPath: to.path)[.size] as? Int) ?? 0) ?? 0 < 1024 {
          try await FileDownload.run(mirror ? f.url.replacingOccurrences(of: "https://huggingface.co/", with: "https://hf-mirror.com/") : f.url, to: to) { got, _ in
            Task { @MainActor in if LocalModels.shared.tasks[id] != nil { LocalModels.shared.progress[id] = (base + got, max(all, base + got)) } }
          }
        }
        before += f.bytes
      }
    }
    tasks[id] = t
    defer {
      tasks[id] = nil
      progress[id] = nil
    }
    try await t.value
    Log.add("漫譯模型：下載完成 \(m.name)")
  }
  func cancel(_ m: LocalModel) { tasks[m.id]?.cancel() }
  func delete(_ m: LocalModel) {
    unload()
    try? FileManager.default.removeItem(at: Self.dir(m))
    objectWillChange.send()
  }

  func setCustom(_ u: URL) throws {
    unload()
    let d = Self.root.appendingPathComponent("custom")
    try? FileManager.default.removeItem(at: d)
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: u, to: d.appendingPathComponent(u.lastPathComponent))
    Prefs.shared.merge(["mangaCustomGgufPath": u.lastPathComponent, "mangaLocalLlmId": "custom"])
    MangaTrans.setActive(MangaTrans.local)
  }
  func removeCustom() {
    unload()
    try? FileManager.default.removeItem(at: Self.root.appendingPathComponent("custom"))
    Prefs.shared.set("mangaCustomGgufPath", "")
    if MangaTrans.localModel == "custom" { Prefs.shared.set("mangaLocalLlmId", LocalModel.llms[0].id) }
    objectWillChange.send()
  }

  /// 離開漫畫就把模型從記憶體放掉
  func unload() {
    MangaOCR.shared.unload()
    LocalLLM.shared.unload()
  }
  nonisolated static func connect() {
    MangaTranslator.localOCR = { try await MangaOCR.shared.run($0) }
    MangaTranslator.localLLM = { try await LocalLLM.shared.run($0, $1, $2) }
  }
}
