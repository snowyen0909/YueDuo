import Foundation

/// 相關詞：從搜尋結果統計出來，再加上使用者自己的搜尋習慣。全部在手機上算，不多發請求
enum SearchWords {
  struct Doc: Sendable {
    let name: String, kind: String, intro: String
    init(_ b: Book) { (name, kind, intro) = (b.name, b.kind, String(b.intro.prefix(160))) }
  }

  // MARK: 從結果統計

  /// 含這些字的多半是句子的一部分，不是名詞
  private static let glue = Set("的了是在我你他她它们們有不就也都和与與及或被把让讓给給从從到对對向为為之其此这這那哪什么麼吗嗎呢吧啊嘛着著过過得地很更最又再还還没沒会會能可要想说說上下里裡中个個一二两兩几幾来來去后後前时時当當而但却卻如若因所以于於".map { $0 })
  private static let plain = Set(
    ("小说 小说网 同人 同人小说 轻小说 漫画 动漫 全本 完结 完本 连载 连载中 已完结 作者 作品 简介 本书 书名 书友 读者 更新 最新 章节 第一章 免费 网友 上传 衍生 衍生同人 原创 其他 其它 其他小说 男生 女生 男频 女频 " +
      "穿越 重生 系统 世界 主角 开局 无敌 无限 故事 都市 玄幻 奇幻 武侠 仙侠 科幻 悬疑 历史 言情 现代 古代 游戏 竞技 校园 青春 恋爱 日常 爽文 热血 后宫 冒险 搞笑 幻想 异世界 综漫 诸天 群聊 聊天 聊天群 变身 直播 " +
      "开始 成为 发现 自己 人生 生活 时间 时代 时候 力量 实力 强者 最强 少年 少女 男人 女人 美女 女主 男主 女友 老婆 妹妹 姐姐 朋友 敌人 人类 众人 大家 所有 全部 一切 突然 居然 竟然 终于 只能 只要 只有 不断 选择 决定 需要 能力 任务 奖励 获得 觉醒 签到 金手指 " +
      "有声 有声书 听书 主播 演播 播讲 音频 视频 电影 短剧 影视 文学 网络 推荐 热门 排行 分类 标签 状态 字数 收藏 点击 阅读 在线 在线阅读 下载 目录 真的 知道 觉得 起来 出来 看到 听到 告诉 起点 番茄 飞卢 刺猬猫 晋江")
      .components(separatedBy: " "))

  /// good：相關的結果；other：不相關的結果，拿來看哪些詞到處都有
  static func mine(_ key: String, _ good: [Doc], _ other: [Doc]) -> [String] {
    let q = SearchRank.norm(key), good = Array(good.prefix(250))
    if q.isEmpty || good.count < 3 { return [] }

    struct Stat { var docs = 0, count = 0, titles = 0, last = -1, lastTitle = -1, left: [Character: Int] = [:], right: [Character: Int] = [:] }
    var stat: [String: Stat] = [:], face: [String: String] = [:], tags: [String: Int] = [:], chars = 0
    for (i, d) in good.enumerated() {
      for t in Set(d.kind.splitting("[,，、/|\\s]+").map(SearchRank.norm)) where (2...8).contains(t.count) { tags[t, default: 0] += 1 }
      for (text, title) in [(d.name, true), (d.kind, false), (d.intro, false)] {
        for raw in pieces(text) {
          let s = Array(ChineseConvert.shared.convert(String(raw), "t2s")), o = s.count == raw.count ? raw : s
          chars += s.count
          for a in s.indices {
            for n in 1...6 where a + n <= s.count {
              // 每個字都是詞的開頭或結尾才數；單字只拿來算黏著度
              if n > 1, glue.contains(s[a + n - 1]) { break }
              if n > 1, glue.contains(s[a]) { break }
              let w = String(s[a..<(a + n)])
              var x = stat[w] ?? Stat()
              x.count += 1
              if x.last != i { (x.last, x.docs) = (i, x.docs + 1) }
              if title, x.lastTitle != i { (x.lastTitle, x.titles) = (i, x.titles + 1) }
              if n > 1 {
                if a > 0 { x.left[s[a - 1], default: 0] += 1 }
                if a + n < s.count { x.right[s[a + n], default: 0] += 1 }
                if face[w] == nil { face[w] = String(o[a..<(a + n)]) }
              }
              stat[w] = x
            }
          }
        }
      }
    }

    let far = other.prefix(200).map { SearchRank.norm($0.name + $0.kind + $0.intro) }
    var out: [(w: String, score: Double, docs: Int)] = []
    for (w, x) in stat where w.count > 1 && x.docs >= 3 {
      if q.contains(w) || plain.contains(w) || w == q { continue }
      let tagged = (tags[w] ?? 0) >= 3
      if !tagged {
        // 旁邊幾乎總是同一個字：只是更長的詞的一截
        let side = max(x.left.values.max() ?? 0, x.right.values.max() ?? 0)
        if Double(side) >= Double(x.count) * 0.7 { continue }
        // 拆開來各自也很常見：只是剛好排在一起
        let c = Array(w)
        let bond = (1..<c.count).map { k -> Double in
          let a = stat[String(c[..<k])]?.count ?? 1, b = stat[String(c[k...])]?.count ?? 1
          return Double(x.count) * Double(chars) / (Double(a) * Double(b))
        }.min() ?? 0
        if bond < 6 { continue }
      }
      let near = Double(x.docs) / Double(good.count), away = far.isEmpty ? 0 : Double(far.filter { $0.contains(w) }.count) / Double(far.count)
      if away > 0, near / away < 3 { continue }
      // 幾乎每本都有的是站方的固定文字
      if good.count >= 8, near > 0.8, x.titles < 3 { continue }
      let len = [2: 1.0, 3: 1.5, 4: 1.8][w.count] ?? 1.6
      out.append((w, (Double(x.docs) + Double(x.titles) * 1.5 + (tagged ? 1 : 0)) * len, x.docs))
    }
    out.sort { ($1.score, $0.w) < ($0.score, $1.w) }
    var pick: [String] = []
    for x in out where !pick.contains(where: { $0.contains(x.w) || x.w.contains($0) }) {
      pick.append(x.w)
      if pick.count == 6 { break }
    }
    return pick.map { face[$0] ?? $0 }
  }

  /// 連續的漢字
  private static func pieces(_ s: String) -> [[Character]] {
    s.split { c in !(c.unicodeScalars.first.map { (0x3400...0x9FFF).contains($0.value) } ?? false) }.map(Array.init).filter { $0.count > 1 }
  }

  // MARK: 使用者的習慣

  private static let habitKey = "searchHabit"
  private static let last = Locked<(String, Date)?>(nil)
  private static func habits() -> [String: [String: Double]] {
    ((KvStore.shared.get(habitKey).flatMap(JSON.parse) as? [String: Any]) ?? [:]).compactMapValues { ($0 as? [String: Any])?.compactMapValues { ($0 as? NSNumber)?.doubleValue } }
  }
  private static func learn(_ a: String, _ b: String, _ n: Double) {
    let k = SearchRank.norm(a)
    if k.isEmpty || k == SearchRank.norm(b) { return }
    var h = habits(), m = h[k] ?? [:]
    let w = m.keys.first { SearchRank.norm($0) == SearchRank.norm(b) } ?? b
    m[w] = min((m[w] ?? 0) + n, 50)
    if m.count > 20 { m = Dictionary(uniqueKeysWithValues: m.sorted { $0.value > $1.value }.prefix(15).map { ($0.key, $0.value) }) }
    h[k] = m
    if h.count > 200, let x = h.min(by: { ($0.value.values.max() ?? 0) < ($1.value.values.max() ?? 0) })?.key, x != k { h[x] = nil }
    KvStore.shared.put(habitKey, JSON.string(h))
  }
  /// 每次搜尋都記；三分鐘內接著搜的算有關，出現兩次才會列出來
  static func searched(_ k: String, now: Date = Date()) {
    let p = last.with { x -> (String, Date)? in
      let y = x
      x = (k, now)
      return y
    }
    if let p, now.timeIntervalSince(p.1) < 180 { learn(p.0, k, 1) }
  }
  /// 點了相關詞，下次就排前面
  static func tapped(_ w: String, from k: String) { learn(k, w, 1) }

  static var hidden: Set<String> { Set(Prefs.shared.strings("searchHiddenWords")) }
  static func hide(_ w: String) { Prefs.shared.set("searchHiddenWords", Array((Prefs.shared.strings("searchHiddenWords") + [SearchRank.norm(w)]).suffix(300))) }
  static func forget() {
    KvStore.shared.put(habitKey, nil)
    last.with { $0 = nil }
  }

  /// 習慣 → 統計 → 內建；內建的只在不夠時補
  static func all(_ key: String, _ mined: [String]) -> [String] {
    let mine = (habits()[SearchRank.norm(key)] ?? [:]).filter { $0.value >= 2 }.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map(\.key)
    let l = mine + mined
    var have = hidden.union([SearchRank.norm(key)])
    return Array((l + (l.count < 3 ? SearchRank.related(key) : [])).filter { have.insert(SearchRank.norm($0)).inserted }.prefix(6))
  }
}
