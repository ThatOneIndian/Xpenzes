import XCTest

/// Bootstrap acceptance flow: every tab is reachable by the snake_case IDs shared with Android.
final class TabNavigationUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testEveryTabOpensItsScreen() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-signed-in"]
        app.launch()

        XCTAssertTrue(app.descendants(matching: .any)["home_screen"].waitForExistence(timeout: 5))

        for tab in ["groups", "notifications", "settings", "home"] {
            let button = app.buttons["tab_\(tab)"]
            XCTAssertTrue(
                button.waitForExistence(timeout: 10),
                "missing tab_\(tab). Tab bar:\n\(app.tabBars.firstMatch.debugDescription)"
            )
            button.tap()
            XCTAssertTrue(
                app.descendants(matching: .any)["\(tab)_screen"].waitForExistence(timeout: 5),
                "tab_\(tab) did not show \(tab)_screen"
            )
        }
    }
}
