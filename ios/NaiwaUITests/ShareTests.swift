#if LIFE_SHARE
import XCTest
final class ShareTests: XCTestCase {
    @MainActor func testSafari() {
        continueAfterFailure = false
        let app = XCUIApplication()
        // Needs a signed-in session on the simulator.
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["发现"].waitForExistence(timeout: 10))
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        safari.activate()
        XCTAssertTrue(safari.descendants(matching: .any).matching(NSPredicate(format: "value CONTAINS 'example.com' OR label CONTAINS 'example.com'")).firstMatch.waitForExistence(timeout: 6))
        if !safari.buttons["Copy"].firstMatch.exists {
            safari.coordinate(withNormalizedOffset: CGVector(dx: 0.854, dy: 0.933)).tap()
            safari.buttons["Share"].firstMatch.tap()
        }
        let share = safari.descendants(matching: .any).matching(NSPredicate(format: "label == '奶蛙' OR label == 'Naiwa'")).firstMatch
        if !share.waitForExistence(timeout: 4) {
            safari.buttons["More"].firstMatch.tap()
        }
        XCTAssertTrue(share.waitForExistence(timeout: 4))
        share.tap()
        let post = safari.buttons["Post"].firstMatch
        XCTAssertTrue(post.waitForExistence(timeout: 5))
        XCTAssertTrue(post.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        post.tap()
        XCTAssertTrue(post.waitForNonExistence(timeout: 8))
        app.activate()
        XCTAssertTrue(app.navigationBars["收藏"].waitForExistence(timeout: 5))
        app.buttons["save"].tap()
    }
}
#endif
