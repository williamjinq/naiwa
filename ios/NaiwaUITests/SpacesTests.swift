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
}
