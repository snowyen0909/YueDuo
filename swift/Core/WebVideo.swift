import Foundation

/// 瀏覽器裡的影片用 App 的播放器開：只拿網頁自己正在播的網址，不碰加密和付費解析
enum WebVideo {
  static let origin = "webvideo"

  struct Hit: Equatable, Sendable {
    /// frame 是影片所在的那一層網頁，Referer 要用它
    var url = "", frame = ""
  }
  /// 清單檔（m3u8）比片段好；廣告和小片段不要
  static func rank(_ u: String) -> Int {
    guard u.hasPrefix("http") else { return 0 }
    let p = u.lowercased().components(separatedBy: "?")[0]
    if u.matches("doubleclick|googlesyndication|/ads?/|adserver|preroll|vast", .caseInsensitive) { return 0 }
    if p.hasSuffix(".m3u8") { return 3 }
    if p.matches("\\.(mp4|m4v|mov)$") { return 2 }
    // 網址沒有副檔名，但是影片元素自己在播的
    return p.matches("\\.(ts|m4s|webm|flv|mkv|mpd|jpg|png|js|css|html?)$") ? 0 : 1
  }
  /// 從聽到的網址裡挑一個：影片元素自己的最準，blob 才看清單檔
  static func pick(_ playing: String, _ heard: [String]) -> String? {
    if rank(playing) > 0 { return playing }
    // 播放器先要總清單，再要各種畫質；第一個通常是總清單
    return heard.first { rank($0) == 3 } ?? heard.first { rank($0) == 2 }
  }

  /// 做成只有一集的影片
  static func book(_ h: Hit, page: String, title: String, headers: [String: String]) -> (Book, [BookChapter]) {
    var b = Book()
    b.name = title.isEmpty ? URL(string: page)?.host ?? "影片" : title
    b.origin = origin
    b.originName = URL(string: page)?.host ?? ""
    b.bookUrl = page
    b.type = 4
    b.totalChapters = 1
    b.durChapterPos = position(page)
    var m = headers
    m["Referer"] = h.frame
    if let u = URL(string: h.frame), let s = u.scheme, let o = u.host { m["Origin"] = "\(s)://\(o)" + (u.port.map { ":\($0)" } ?? "") }
    return (b, [BookChapter(title: b.name, url: h.url + "," + JSON.string(["headers": m]), index: 0)])
  }

  // MARK: 看到哪裡

  private static func all() -> [String: [Int]] { (JSON.parse(KvStore.shared.get("webVideoAt") ?? "") as? [String: [NSNumber]] ?? [:]).mapValues { $0.map(\.intValue) } }
  static func position(_ page: String) -> Int { all()[page.md5]?.first ?? 0 }
  static func save(_ page: String, _ ms: Int, now: Date = Date()) {
    if Prefs.shared.bool("browserIncognito") { return }
    var m = all()
    m[page.md5] = [ms, Int(now.timeIntervalSince1970)]
    if m.count > 200 { m = Dictionary(uniqueKeysWithValues: m.sorted { ($0.value.last ?? 0) > ($1.value.last ?? 0) }.prefix(150).map { ($0.key, $0.value) }) }
    KvStore.shared.put("webVideoAt", JSON.string(m))
  }

  /// 聽網頁要了哪些影片網址；不改它怎麼播
  static let script = """
    (function(){if(window.__ydv)return;window.__ydv=1;var heard=[],last='';
      function abs(u){try{return new URL(String(u),location.href).href;}catch(e){return '';}}
      function hear(u){u=abs(u);if(/\\.(m3u8|mp4|m4v)(\\?|#|$)/i.test(u)&&heard.indexOf(u)<0){heard.push(u);if(heard.length>40)heard.splice(1,1);}}
      var F=window.fetch;if(F)window.fetch=function(u){hear(u&&u.url||u);return F.apply(this,arguments);};
      var O=XMLHttpRequest.prototype.open;XMLHttpRequest.prototype.open=function(m,u){hear(u);return O.apply(this,arguments);};
      function tell(v){if(v.muted&&v.offsetHeight<120)return;var m={ydv:1,u:v.currentSrc||v.src||'',h:heard.slice(),f:location.href};var k=JSON.stringify(m);if(k===last)return;last=k;try{webkit.messageHandlers.yd.postMessage(m);}catch(e){}}
      document.addEventListener('playing',function(e){if(e.target&&e.target.tagName==='VIDEO')tell(e.target);},true);
      document.addEventListener('loadedmetadata',function(e){if(e.target&&e.target.tagName==='VIDEO'&&e.target.duration>20)tell(e.target);},true);
      window.__ydvStop=function(){document.querySelectorAll('video').forEach(function(v){v.pause();});};
    })();
    """
}
