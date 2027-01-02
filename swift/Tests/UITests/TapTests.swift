import XCTest

/// 真的用手指按：腳本切頁面驗不到點擊、長按、對話框
final class TapTests: XCTestCase {
  private let app = XCUIApplication()
  override func setUp() { continueAfterFailure = false }
  /// 失敗時看得到當下的畫面與元件
  override func tearDown() {
    if (testRun?.failureCount ?? 0) > 0 {
      snap("fail")
      try? app.debugDescription.write(toFile: "/tmp/ui-\(self.name.filter(\.isLetter)).txt", atomically: true, encoding: .utf8)
    }
  }
  private func snap(_ t: String) { try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/ui-\(self.name.filter(\.isLetter))-\(t).png")) }

  private func open(_ mode: String) {
    app.launchEnvironment["YD_SMOKE"] = mode
    app.launch()
  }
  private func button(_ t: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label CONTAINS %@", t)).firstMatch }

  func testSourceLayout() {
    open("sourceLayout")
    let installed = app.staticTexts["已裝範例"]
    XCTAssertTrue(installed.waitForExistence(timeout: 30))
    let tab = app.buttons["可安裝"]
    XCTAssertLessThan(installed.frame.minY - tab.frame.maxY, 60, "已安裝清單要緊接分頁")
    XCTAssertGreaterThan(button("分類名稱測試").frame.width, 110, "四欄放不下時要放寬分類")
    tab.tap()
    let available = app.staticTexts["可裝範例"]
    XCTAssertTrue(available.waitForExistence(timeout: 8))
    let field = app.textFields.firstMatch, all = app.buttons["全部"]
    XCTAssertLessThan(field.frame.minY - tab.frame.maxY, 55)
    XCTAssertLessThan(all.frame.minY - field.frame.maxY, 55)
    XCTAssertLessThan(available.frame.minY - all.frame.maxY, 60)
    XCTAssertTrue(available.isHittable)
  }

  /// 發現頁 → 綜合發現 → 換分頁、加入書架、進詳情再回來
  func testDiscover() {
    open("discovertap")
    let entry = button("綜合發現")
    XCTAssertTrue(entry.waitForExistence(timeout: 30))
    sleep(5)
    entry.tap()
    XCTAssertTrue(app.staticTexts["今日精選"].waitForExistence(timeout: 15), "要看到推薦")
    app.buttons["新書"].firstMatch.tap()
    let add = app.buttons["加入書架"].firstMatch
    XCTAssertTrue(add.waitForExistence(timeout: 10), "要有書單")
    add.tap()
    XCTAssertTrue(app.buttons["已在書架"].waitForExistence(timeout: 5), "加入後要變成已在書架")
    app.buttons["分類"].firstMatch.tap()
    XCTAssertTrue(app.buttons["完結"].waitForExistence(timeout: 10))
    app.buttons["完結"].tap()
    XCTAssertTrue(app.buttons["加入書架"].firstMatch.waitForExistence(timeout: 10), "篩選後還要有書")
    button("3 個書源").tap()
    let off = button("乙源")
    XCTAssertTrue(off.waitForExistence(timeout: 5))
    off.tap()
    app.buttons["返回"].firstMatch.tap()
    XCTAssertTrue(button("2 個書源").waitForExistence(timeout: 5), "關掉的書源不能再參與")
  }

  /// 長按 → 多選 → 移出書架 → 確認，書真的不見
  func testRemoveFromShelf() {
    open("shelf")
    let book = button("沒看過的書")
    XCTAssertTrue(book.waitForExistence(timeout: 30))
    sleep(4)
    book.press(forDuration: 0.9)
    XCTAssertTrue(app.staticTexts["已選擇 1 本書"].waitForExistence(timeout: 5), "長按後要選到這一本")
    app.buttons["移出書架"].tap()
    let ok = app.buttons["移出"]
    XCTAssertTrue(ok.waitForExistence(timeout: 5))
    ok.tap()
    XCTAssertTrue(book.waitForNonExistence(timeout: 5), "書要從書架消失")
    XCTAssertTrue(app.buttons["搜尋"].exists, "要回到一般書架")
  }

  /// 導覽列切換、閱讀選單、設定面板都按得到
  func testReaderMenu() {
    open("shelf")
    let book = button("讀到一半的書")
    XCTAssertTrue(book.waitForExistence(timeout: 30))
    sleep(4)
    app.buttons["書源"].tap()
    XCTAssertTrue(app.buttons["匯入書源"].waitForExistence(timeout: 5) || button("匯入書源").exists)
    app.buttons["書架"].tap()
    book.tap()
    sleep(4)
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
    let set = app.buttons["設定"]
    XCTAssertTrue(set.waitForExistence(timeout: 5))
    set.tap()
    XCTAssertTrue(app.buttons["翻頁設定"].waitForExistence(timeout: 5))
    app.buttons["目錄"].tap()
    XCTAssertTrue(button("目錄（").waitForExistence(timeout: 5))
  }

  /// 書架：書本大小四段都要能換，換完書還點得到
  func testShelfSize() {
    open("shelf")
    // 資料夾永遠排第一格，放到最大也看得到
    let book = button("追更中")
    XCTAssertTrue(book.waitForExistence(timeout: 30))
    sleep(4)
    var last = CGFloat.infinity
    for n in ["大", "標準", "小", "最小"] {
      app.buttons["排序與大小"].tap()
      let item = app.buttons[n]
      XCTAssertTrue(item.waitForExistence(timeout: 5), "選單要有「\(n)」")
      item.tap()
      sleep(2)
      XCTAssertTrue(book.isHittable)
      XCTAssertLessThan(book.frame.width, last, "「\(n)」要比上一段小")
      last = book.frame.width
      snap(n == "大" ? "0" : n == "標準" ? "1" : n == "小" ? "2" : "3")
    }
    app.buttons["排序與大小"].tap()
    app.buttons["標準"].tap()
  }

  /// 分類裡也有資料夾、只算那一類；長按資料夾有選單；記得上次的分類；排序
  func testFolders() {
    open("shelf")
    XCTAssertTrue(button("讀到一半的書").waitForExistence(timeout: 30))
    sleep(4)
    app.buttons["小說"].tap()
    let folder = button("追更中")
    XCTAssertTrue(folder.waitForExistence(timeout: 5), "小說分類要有資料夾")
    XCTAssertTrue(folder.label.contains("2"), "只算小說：\(folder.label)")
    snap("0")
    folder.tap()
    XCTAssertTrue(button("資料夾裡一").waitForExistence(timeout: 5))
    XCTAssertFalse(button("資料夾漫畫").exists, "資料夾裡不能有漫畫")
    app.buttons["返回"].tap()
    sleep(2)
    app.buttons["漫畫"].tap()
    XCTAssertTrue(button("漫畫書").waitForExistence(timeout: 5))
    XCTAssertTrue(folder.label.contains("1"), "只算漫畫：\(folder.label)")
    app.buttons["排序與大小"].tap()
    XCTAssertTrue(app.buttons["書名"].waitForExistence(timeout: 5))
    snap("1")
    app.buttons["書名"].tap()
    sleep(1)
    app.terminate()
    open("shelf")
    XCTAssertTrue(button("漫畫書").waitForExistence(timeout: 30), "要記得上次看漫畫")
    sleep(4)
    XCTAssertFalse(button("讀到一半的書").exists)
    button("全部 ").tap()
    XCTAssertTrue(folder.waitForExistence(timeout: 5))
    folder.press(forDuration: 0.9)
    XCTAssertTrue(button("解散資料夾").waitForExistence(timeout: 5), "長按資料夾要有選單")
    snap("2")
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
    sleep(1)
    app.buttons["排序與大小"].tap()
    app.buttons["最近閱讀"].tap()
  }

  /// 從左邊緣往右滑：閱讀器和一般頁面都要能返回，而且滑回來之後還能再開
  func testSwipeBack() {
    open("shelf")
    let book = button("讀到一半的書")
    XCTAssertTrue(book.waitForExistence(timeout: 30))
    sleep(4)
    func back() { app.coordinate(withNormalizedOffset: CGVector(dx: 0.002, dy: 0.5)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))) }
    for _ in 0..<2 {
      book.tap()
      sleep(4)
      XCTAssertFalse(book.isHittable, "要進到閱讀器")
      back()
      sleep(2)
      XCTAssertTrue(book.isHittable, "要滑回書架")
    }
    app.buttons["我的"].tap()
    let row = button("閱讀紀錄")
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    row.tap()
    let arrow = app.buttons["返回"]
    XCTAssertTrue(arrow.waitForExistence(timeout: 8), "要進到閱讀紀錄")
    // 換頁動畫停了才滑
    sleep(2)
    back()
    XCTAssertTrue(arrow.waitForNonExistence(timeout: 8), "要滑離閱讀紀錄")
    XCTAssertTrue(row.waitForExistence(timeout: 8) && row.isHittable, "要滑回我的")
  }

  /// 用手指拖著翻：仿真翻頁往後兩頁、往前一頁
  func testCurlDrag() {
    open("curltap")
    sleep(9)
    func drag(_ a: Double, _ b: Double) {
      app.coordinate(withNormalizedOffset: CGVector(dx: a, dy: 0.6)).press(forDuration: 0.02, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: b, dy: 0.6)))
      sleep(2)
    }
    snap("0")
    for (i, d) in [(0.9, 0.1), (0.9, 0.1), (0.2, 0.95)].enumerated() {
      drag(d.0, d.1)
      XCTAssertEqual(app.state, .runningForeground, "翻頁閃退")
      snap("\(i + 1)")
    }
  }

  /// iPad 橫放：仿真雙頁，從右到左
  func testPadSpread() throws {
    try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad)
    open("mangapad")
    sleep(4)
    XCUIDevice.shared.orientation = .landscapeLeft
    sleep(4)
    for i in 1...8 {
      snap("\(i)")
      usleep(1_600_000)
    }
    XCUIDevice.shared.orientation = .portrait
    sleep(5)
    snap("9")
  }
}
