import Foundation

/// 番茄小說書架上的一本書
struct FanqieBook: Identifiable, Hashable, Sendable {
  var id = "", name = "", author = "", cover = "", intro = "", kind = ""
  /// 0 小說、1 有聲、2 漫畫
  var type = 0
  var total = 0
  /// 讀到第幾章，從 1 算；0 是不知道
  var chapter = 0, chapterTitle = ""
  /// 毫秒；0 是沒讀過或網站沒給
  var readAt = 0.0
  var onShelf = false
  /// 番茄書架上的資料夾
  var group = ""

  var known: Bool { chapter > 0 || !chapterTitle.isEmpty }
  /// 拿去各書源找同一本用的
  var book: Book {
    var b = Book()
    (b.name, b.author, b.intro, b.kind, b.type) = (name, author, intro, kind, type)
    (b.durChapterTitle, b.durChapterIndex, b.totalChapters, b.lastReadTime) = (chapterTitle, max(chapter - 1, 0), total, readAt)
    return b
  }
}

/// 讀番茄網頁版給登入者自己的書架、閱讀紀錄和進度。只讀不改，也不碰內文。
enum Fanqie {
  static let site = "https://fanqienovel.com"
  /// 作家專區的登入頁有 QR 碼，和讀者網頁是同一個帳號、同一個網域
  static let loginPath = "/main/writer/login"
  /// 登入頁是給電腦看的：切到掃碼，只留登入框並放大
  static let loginJS = """
    (function(){if(window.__ydq||location.pathname.indexOf('/writer/login')<0)return;window.__ydq=1;var n=0,t=setInterval(function(){
    if(++n>80)return clearInterval(t);
    var f=document.querySelector('.slogin-pc-login-form');if(!f)return;
    var k=[].filter.call(f.querySelectorAll('.slogin-pc-form-header__title__tab'),function(e){return /扫码|掃碼/.test(e.textContent);})[0];if(!k)return;
    clearInterval(t);
    var v=document.querySelector('meta[name=viewport]');if(!v){v=document.createElement('meta');v.name='viewport';document.head.appendChild(v);}v.content='width=460';
    var s=document.createElement('style');s.textContent='html,body{background:#fff!important;min-width:0!important;overflow-x:hidden!important}.writer-login>*:not(.writer-login__content),.muye-header-nav{display:none!important}.writer-login__content__form{position:fixed!important;left:16px!important;top:12px!important;right:auto!important;margin:0!important;transform:none!important;z-index:9!important}';
    document.head.appendChild(s);k.click();},250);})()
    """
  /// 登入框裡的 QR 碼圖（data: 網址）；還沒出來是空的
  static let qrJS = """
    (function(){var f=document.querySelector('.slogin-pc-login-form');if(!f)return '';var i=[].filter.call(f.querySelectorAll('img,canvas'),function(e){var w=e.naturalWidth||e.width,h=e.naturalHeight||e.height;return w>=100&&w===h;})[0];if(!i)return '';
    if(i.src&&i.src.indexOf('data:image')===0)return i.src;
    try{if(i.toDataURL)return i.toDataURL('image/png');var c=document.createElement('canvas');c.width=i.naturalWidth;c.height=i.naturalHeight;c.getContext('2d').drawImage(i,0,0);return c.toDataURL('image/png');}catch(e){return '';}})()
    """
  private static let query = "aid=1967&iid=0&version_code=57700&update_version_code=57700"
  static let shelfPath = "/reading/bookapi/bookshelf/info/v:version/?" + query
  static let progressPath = "/api/reader/book/progress"
  static let detailPath = "/api/bookshelf/multidetail"
  static func historyPath(_ offset: Int) -> String { "/reading/bookapi/read_history/list/v:version/?\(query)" + (offset > 0 ? "&offset=\(offset)" : "") }

  struct NeedLogin: LocalizedError { var errorDescription: String? { "還沒登入番茄小說" } }
  struct Item: Hashable, Sendable { var id: String, type = 0, at = 0.0, group = "" }
  struct Progress: Hashable, Sendable { var item = "", at = 0.0 }

  private static func num(_ v: Any?) -> Double { (v as? NSNumber)?.doubleValue ?? Double(JSON.text(v)) ?? 0 }
  private static func id(_ m: [String: Any]) -> String? {
    // 數值的編號很長，先用字串那份
    let l = [JSON.text(m["book_id_str"]), JSON.text(m["book_id"])]
    return l.first { !$0.isEmpty && $0 != "0" }
  }
  private static func data(_ s: String) throws -> Any? {
    guard let j = JSON.parse(s) as? [String: Any] else { throw AppError("番茄小說沒有回應，重新整理網頁後再試") }
    let c = Int(num(j["code"]))
    if c != 0 {
      let m = JSON.text(j["message"]) + JSON.text(j["msg"])
      if c == -1 || c == 101108 || m.contains("登录") { throw NeedLogin() }
      throw AppError("番茄小說：\(m.isEmpty ? "錯誤 \(c)" : m)")
    }
    return j["data"]
  }
  /// 有聲書和小說會混在一起；其他（短劇）不要
  private static func type(_ v: Any?) -> Int? {
    let t = JSON.text(v)
    return t.isEmpty || t == "0" ? 0 : t == "1" ? 1 : nil
  }

  static func shelf(_ s: String) throws -> [Item] {
    let d = try data(s)
    let l = d as? [Any] ?? (d as? [String: Any])?["book_shelf_info"] as? [Any] ?? []
    return l.compactMap { x in
      guard let m = x as? [String: Any], let i = id(m), let t = type(m["book_type"]) else { return nil }
      return Item(id: i, type: t, group: JSON.text(m["group_name"]).trimmed)
    }
  }
  /// 這一頁的紀錄，和下一頁從哪裡開始
  static func history(_ s: String, from: Int = 0) throws -> ([Item], Int?) {
    guard let d = try data(s) as? [String: Any], let l = d["data_list"] as? [Any], !l.isEmpty else { return ([], nil) }
    let out = l.compactMap { x -> Item? in
      guard let m = x as? [String: Any], num(m["is_delete"]) == 0, let i = id(m), let t = type(m["book_type"]) else { return nil }
      return Item(id: i, type: t, at: num(m["read_timestamp_ms"]))
    }
    let next = Int(num(d["next_offset"]))
    return (out, num(d["has_more"]) != 0 && next > from ? next : nil)
  }
  static func progress(_ s: String) throws -> [String: Progress] {
    var out: [String: Progress] = [:]
    for x in try data(s) as? [Any] ?? [] {
      guard let m = x as? [String: Any], let i = id(m) else { continue }
      let item = JSON.text(m["item_id"])
      out[i] = Progress(item: item == "0" ? "" : item, at: num(m["read_timestamp"]) * 1000)
    }
    return out
  }
  /// 一次最多問 50 本；帶著讀到的那一章，才會回那一章的名稱
  static func ask(_ l: [Item], _ p: [String: Progress]) -> [String] {
    stride(from: 0, to: l.count, by: 50).map { i in
      JSON.string(["books": l[i..<min(i + 50, l.count)].map { x -> [String: String] in
        let t = p[x.id]?.item ?? ""
        return ["book_id": x.id, "item_id": t.isEmpty ? "0" : t]
      }])
    }
  }
  static func details(_ s: String) throws -> [String: [String: Any]] {
    let l = (try data(s) as? [String: Any])?["detail_list"] as? [Any] ?? []
    var out: [String: [String: Any]] = [:]
    for x in l { if let m = x as? [String: Any], let i = id(m) { out[i] = m } }
    return out
  }

  /// 書架和閱讀紀錄合在一起，最近看的在前面
  static func merge(shelf: [Item], history: [Item], progress: [String: Progress], details: [String: [String: Any]]) -> [FanqieBook] {
    let on = Set(shelf.map(\.id))
    var at: [String: Double] = [:], seen = Set<String>()
    for h in history { at[h.id] = max(at[h.id] ?? 0, h.at) }
    let out = (shelf + history).filter { seen.insert($0.id).inserted }.compactMap { x -> FanqieBook? in
      guard let m = details[x.id] else { return nil }
      func s(_ k: String...) -> String { k.lazy.map { JSON.text(m[$0]).trimmed }.first { !$0.isEmpty } ?? "" }
      var b = FanqieBook(id: x.id, name: s("book_name"), author: s("author", "author_name"), cover: s("thumb_url"), intro: s("abstract", "book_abstract_v2"), kind: s("category"))
      // 205 是短劇
      if b.name.isEmpty || s("genre") == "205" { return nil }
      b.type = x.type == 1 ? 1 : s("genre") == "1" || ["1", "2"].contains(s("comic_book_type")) ? 2 : 0
      b.total = Int(num(m["serial_count"]))
      b.onShelf = on.contains(x.id)
      b.group = x.group
      let p = progress[x.id]
      b.readAt = max(p?.at ?? 0, at[x.id] ?? 0)
      // 沒有進度時網站會拿第一章來填，不能當成讀過；進度裡的 index 也不是章數
      if let p, !p.item.isEmpty {
        b.chapterTitle = s("item_show_title")
        b.chapter = Int(num(m["real_chapter_order"]))
      }
      return b
    }
    return out.enumerated().sorted { ($1.element.readAt, $0.offset) < ($0.element.readAt, $1.offset) }.map(\.element)
  }

  /// 目錄裡找到的那一章是不是真的同一章：名稱一樣、章號一樣，或兩邊章數差不多
  static func sure(_ f: FanqieBook, _ title: String, total: Int) -> Bool {
    func n(_ s: String) -> String { ChineseConvert.shared.convert(s, "t2s").removing("[\\s\\p{P}\\p{S}]").lowercased() }
    func k(_ s: String) -> String { s.groups("第\\s*([\\d零〇一二三四五六七八九十百千萬万两]+)\\s*[章節节回話话]")?[1] ?? "" }
    if !f.chapterTitle.isEmpty {
      if n(f.chapterTitle) == n(title) { return true }
      let a = k(f.chapterTitle)
      if !a.isEmpty { return a == k(title) }
    }
    return f.chapter > 0 && abs(f.total - total) <= 2
  }
  /// 名字裡有番茄的書源排最前面，再來是書架上最常用的
  static func order(_ l: [BookSource], used: [String: Int]) -> [BookSource] {
    func v(_ s: BookSource) -> Int {
      let t = (s.name + s.url + s.str("bookSourceGroup")).lowercased()
      return (t.contains("番茄") || t.contains("fanqie") ? 1_000_000 : 0) + (used[s.url] ?? 0)
    }
    return l.enumerated().sorted { (v($1.element), $0.offset) < (v($0.element), $1.offset) }.map(\.element)
  }
}
