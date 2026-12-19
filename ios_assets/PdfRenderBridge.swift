// iOS 原生 PDF 頁面渲染橋接（使用 PDFKit，免額外套件，讓 PDF 可直接以漫畫模式閱讀與即時翻譯）
final class PdfRenderBridge {
  private static let lock = NSLock()
  private static var cachedPath: String?
  private static var cachedDoc: PDFDocument?

  private static func openDoc(_ path: String) -> PDFDocument? {
    lock.lock()
    defer { lock.unlock() }
    if cachedPath == path, let doc = cachedDoc {
      return doc
    }
    guard let doc = PDFDocument(url: URL(fileURLWithPath: path)) else { return nil }
    cachedPath = path
    cachedDoc = doc
    return doc
  }

  static func register(with registry: FlutterPluginRegistry) {
    guard let registrar = registry.registrar(forPlugin: "PdfRenderBridge") else { return }
    let channel = FlutterMethodChannel(name: "yueduo/pdf_render", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, result in
      guard let args = call.arguments as? [String: Any], let path = args["path"] as? String else {
        result(FlutterError(code: "BAD_ARGS", message: "Missing PDF path", details: nil))
        return
      }
      switch call.method {
      case "pageCount":
        DispatchQueue.global(qos: .userInitiated).async {
          let count = openDoc(path)?.pageCount ?? 0
          DispatchQueue.main.async { result(count) }
        }
      case "renderPage":
        let index = (args["page"] as? Int) ?? 0
        let maxW = CGFloat((args["maxWidth"] as? Int) ?? 1600)
        DispatchQueue.global(qos: .userInitiated).async {
          guard let doc = openDoc(path), index >= 0, index < doc.pageCount, let page = doc.page(at: index) else {
            DispatchQueue.main.async {
              result(FlutterError(code: "NO_PAGE", message: "Invalid PDF page \(index)", details: nil))
            }
            return
          }
          let bounds = page.bounds(for: .cropBox)
          let rot = ((page.rotation % 360) + 360) % 360
          let srcW = max(1.0, (rot == 90 || rot == 270) ? bounds.height : bounds.width)
          let srcH = max(1.0, (rot == 90 || rot == 270) ? bounds.width : bounds.height)
          let targetW = min(maxW, max(srcW * 2.0, 960.0))
          let targetH = max(1.0, round(targetW * (srcH / srcW)))
          let thumb = page.thumbnail(of: CGSize(width: targetW, height: targetH), for: .cropBox)
          // 鋪白底並轉成 JPEG，確保透明 PDF 頁面也有清晰白底且體積輕巧
          let fmt = UIGraphicsImageRendererFormat()
          fmt.scale = 1.0
          fmt.opaque = true
          let rendered = UIGraphicsImageRenderer(size: CGSize(width: targetW, height: targetH), format: fmt).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: CGSize(width: targetW, height: targetH)))
            thumb.draw(in: CGRect(origin: .zero, size: CGSize(width: targetW, height: targetH)))
          }
          guard let jpeg = rendered.jpegData(compressionQuality: 0.90) else {
            DispatchQueue.main.async {
              result(FlutterError(code: "ENCODE_FAIL", message: "Failed to encode PDF page", details: nil))
            }
            return
          }
          DispatchQueue.main.async { result(FlutterStandardTypedData(bytes: jpeg)) }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
