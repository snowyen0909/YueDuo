import Foundation
import Kanna

enum XPathQuery {
  /// 元素回傳 HTML，屬性與文字節點回傳文字
  static func run(_ html: String, _ xpath: String) -> [(html: String, text: String)] {
    guard let doc = try? Kanna.HTML(html: html, encoding: .utf8) else { return [] }
    let isValue = xpath.matches("(@[\\w:-]+|text\\(\\)|string\\(.*\\))\\s*$")
    return doc.xpath(xpath).map { n in
      let t = (n.text ?? n.content ?? "").trimmed
      return (isValue ? t : n.toHTML ?? t, t)
    }
  }
}
