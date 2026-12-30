import XCTest

/// 留意's stack in demo mode. Card texts are the demo's, so these run in Chinese.
final class NoticesTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() { continueAfterFailure = false }

    @MainActor private func launch(_ demo: String) {
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-naiwaDemo", demo, "-naiwaDemoHome", "2"]
        app.launch()
    }

    /// The headline of the card in front.
    @MainActor private func front(_ title: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "notice_front").staticTexts
            .matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }

    /// Drags the front card by `points` (negative is up) and lets go without a flick.
    @MainActor private func drag(_ points: CGFloat, hold: TimeInterval = 0.2) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: points)), withVelocity: 500, thenHoldForDuration: hold)
    }

    /// It covers what's under the stack while it shows.
    @MainActor private func waitForReceiptToGo() {
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.buttons["撤回"])
        wait(for: [gone], timeout: 20)
        sleep(1)
    }

    @MainActor func testSwipingUpPutsANoticeAwayAndUndoBringsItBack() {
        launch("idle")
        XCTAssertTrue(front("任天堂").waitForExistence(timeout: 30))
        drag(-50)
        XCTAssertTrue(front("任天堂").waitForExistence(timeout: 3), "a short drag springs back")
        sleep(1)
        drag(-140, hold: 1.5)
        XCTAssertTrue(front("护照").waitForExistence(timeout: 3))
        app.buttons["撤回"].tap()
        XCTAssertTrue(front("任天堂").waitForExistence(timeout: 3))
        sleep(1)
        for next in ["护照", "周四", "「比价"] {
            app.swipeUp()
            XCTAssertTrue(front(next).waitForExistence(timeout: 3))
            sleep(1)
        }
        app.swipeUp()
        XCTAssertTrue(app.staticTexts["没有要你操心的事"].waitForExistence(timeout: 3))
        sleep(2)
        app.buttons["已处理"].tap()
        XCTAssertTrue(app.navigationBars["已处理"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == '放回去'")).count, 5)
    }

    @MainActor func testPuttingApprovalsAwayDecidesNothing() {
        launch("approvals")
        for title in ["新建日程", "在你的 Mac 上执行命令", "发送邮件"] {
            XCTAssertTrue(front(title).waitForExistence(timeout: 30), title)
            sleep(1)
            app.swipeUp()
        }
        XCTAssertTrue(front("任天堂").waitForExistence(timeout: 3))
        let back = app.buttons["notice_bring_back"]
        XCTAssertTrue(back.label.contains("3"), back.label)
        for _ in 0 ..< 4 { sleep(1); app.swipeUp() }
        XCTAssertTrue(app.staticTexts["还有 3 件等你决定"].waitForExistence(timeout: 3))
        waitForReceiptToGo()
        back.tap()
        XCTAssertTrue(front("新建日程").waitForExistence(timeout: 3))
        sleep(1)
        app.buttons["批准"].firstMatch.tap()
        XCTAssertTrue(front("在你的 Mac 上执行命令").waitForExistence(timeout: 3))
    }

    @MainActor func testPuttingAQuestionAwayKeepsTheDraft() {
        launch("waiting")
        XCTAssertTrue(front("两个人").waitForExistence(timeout: 30))
        sleep(1)
        let field = app.textViews.firstMatch.exists ? app.textViews.firstMatch : app.textFields.firstMatch
        field.tap()
        field.typeText("4")
        sleep(3)
        app.buttons["notice_more"].firstMatch.tap()
        app.buttons["先放着"].tap()
        XCTAssertTrue(front("任天堂").waitForExistence(timeout: 3))
        waitForReceiptToGo()
        app.buttons["notice_bring_back"].tap()
        XCTAssertTrue(front("两个人").waitForExistence(timeout: 3))
        XCTAssertEqual(field.value as? String, "4")
    }

    /// Only the buttons act: the heading, the reason, the checks and the picture don't.
    @MainActor func testTappingTheBodyStartsNothing() {
        launch("idle")
        XCTAssertTrue(front("任天堂").waitForExistence(timeout: 30))
        sleep(1)
        let card = app.descendants(matching: .any).matching(identifier: "notice_front").firstMatch
        for y in [0.06, 0.2, 0.33, 0.6] {
            card.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: y)).tap()
            sleep(1)
            XCTAssertFalse(app.sheets.firstMatch.exists || app.alerts.firstMatch.exists || app.buttons["打开"].exists, "a tap at \(y) asked to leave")
            XCTAssertTrue(front("任天堂").exists, "a tap at \(y) left the card")
        }
        // The same tap on a card whose button would fill the composer.
        app.swipeUp()
        XCTAssertTrue(front("护照").waitForExistence(timeout: 3))
        sleep(1)
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.3)).tap()
        sleep(1)
        XCTAssertTrue(front("护照").exists)
    }

    @MainActor func testTheMainButtonAsksBeforeLeavingTheApp() {
        launch("idle")
        XCTAssertTrue(front("任天堂").waitForExistence(timeout: 30))
        sleep(1)
        app.buttons["去买票"].firstMatch.tap()
        XCTAssertTrue(app.buttons["打开"].waitForExistence(timeout: 3))
    }

    /// 问奶蛙 opens the chat with the card in the composer, still the user's to finish and send.
    @MainActor func testAskingOnlyFillsTheComposer() {
        launch("idle")
        XCTAssertTrue(front("任天堂").waitForExistence(timeout: 30))
        sleep(1)
        app.buttons["notice_ask"].firstMatch.tap()
        let draft = NSPredicate(format: "value CONTAINS '想问问这条留意：「任天堂博物馆周六有余票了」' AND value CONTAINS '16:00'")
        let composer = app.descendants(matching: .any).matching(draft).firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        sleep(3)
        XCTAssertTrue(composer.exists, "the draft is still in the composer")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '想问问这条留意'")).firstMatch.exists, "nothing was sent")
        composer.tap()
        composer.typeText("几点关门")
        XCTAssertTrue((composer.value as? String ?? "").contains("几点关门"))
    }
}
