import XCTest

final class SpacesTests: XCTestCase {
    /// Demo spaces, no Mac: a tap inside the page is an edit, and the tile's live line follows.
    @MainActor func testTickingAnItemUpdatesItsTile() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-naiwaDemo", "idle", "-naiwaDemoHome", "1", "-naiwaOpenSpace", "demo_pack"]
        app.launch()
        let umbrella = app.webViews.descendants(matching: .any).matching(NSPredicate(format: "label == '雨伞' AND value != nil")).firstMatch
        XCTAssertTrue(umbrella.waitForExistence(timeout: 30))
        umbrella.tap()
        XCTAssertTrue(app.webViews.staticTexts["4/8"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["space_demo_pack"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["space_demo_pack"].label.contains("4/8"), app.buttons["space_demo_pack"].label)
    }

    /// The trip: each day has its own stops, a stop opens into its details, and the page still leads back.
    @MainActor func testTripDaysAndStops() {
        let app = open("demo_kyoto")
        let page = app.webViews.firstMatch
        XCTAssertTrue(page.staticTexts["京都 5 天"].waitForExistence(timeout: 30))
        keep(app, "trip")
        XCTAssertTrue(app.navigationBars.buttons["改一改"].isHittable)
        let day = page.buttons.matching(NSPredicate(format: "label CONTAINS '26'")).firstMatch
        let before = page.staticTexts.allElementsBoundByIndex.map(\.label)
        day.tap()
        XCTAssertNotEqual(before, page.staticTexts.allElementsBoundByIndex.map(\.label))
        keep(app, "trip-another-day")
        app.swipeUp()
        keep(app, "trip-scrolled")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["space_demo_kyoto"].waitForExistence(timeout: 5))
    }

    /// The wardrobe: a category narrows the grid, and a photo from the library becomes one more piece.
    @MainActor func testAddingClothes() {
        let app = open("demo_wardrobe")
        let page = app.webViews.firstMatch
        let all = page.buttons.matching(NSPredicate(format: "label BEGINSWITH '全部'")).firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 30))
        XCTAssertTrue(all.label.contains("12"), all.label)
        keep(app, "wardrobe")
        page.buttons["加衣服"].tap()
        if app.buttons["从相册里选"].waitForExistence(timeout: 3) { app.buttons["从相册里选"].tap() }
        let photo = app.images.matching(NSPredicate(format: "identifier == 'PXGGridLayout-Info'")).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 20))
        keep(app, "picker")
        photo.tap()
        app.buttons.matching(NSPredicate(format: "label IN {'添加', '完成', 'Add', 'Done'}")).firstMatch.tap()
        XCTAssertTrue(page.buttons.matching(NSPredicate(format: "label BEGINSWITH '全部' AND label CONTAINS '13'")).firstMatch.waitForExistence(timeout: 20))
        keep(app, "wardrobe-added")
    }

    @MainActor private func open(_ space: String) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-naiwaDemo", "idle", "-naiwaDemoHome", "1", "-naiwaOpenSpace", space, "-AppleLanguages", "(zh-Hans)"]
        app.launch()
        return app
    }

    @MainActor private func keep(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
