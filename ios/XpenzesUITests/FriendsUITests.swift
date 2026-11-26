import XCTest

/// Navigation parts of specs/friends.md that don't need a backend account.
final class FriendsUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testHomeOpensFriendsWithItsList() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-signed-in"]
        app.launch()
        let open = app.buttons["home_friends_button"]
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        open.tap()
        XCTAssertTrue(app.descendants(matching: .any)["friends_screen"].waitForExistence(timeout: 5),
                      "Screen:\n\(app.debugDescription)")
        XCTAssertTrue(app.descendants(matching: .any)["friends_list"].exists, "Screen:\n\(app.debugDescription)")
        XCTAssertTrue(app.buttons["add_friend_button"].exists)
    }
}
