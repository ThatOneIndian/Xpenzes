import XCTest

/// Navigation parts of specs/groups.md that don't need a backend account.
final class GroupsUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testInviteLinkOpensJoinAndErrorLeadsBackToGroups() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-signed-in"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["home_screen"].waitForExistence(timeout: 10))

        app.open(URL(string: "hoshizora-xpenzes://join/abc123")!)
        let springboardOpen = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Open"]
        if springboardOpen.waitForExistence(timeout: 3) { springboardOpen.tap() }

        // Without a real session the server refuses, so the error state shows.
        let back = app.buttons["join_back_button"]
        XCTAssertTrue(back.waitForExistence(timeout: 15), "Screen:\n\(app.debugDescription)")
        XCTAssertTrue(app.staticTexts["join_status_text"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["join_screen"].exists)
        back.tap()
        XCTAssertTrue(app.buttons["create_group_button"].waitForExistence(timeout: 15), "Screen:\n\(app.debugDescription)")
    }

    @MainActor
    func testCreateGroupRequiresAName() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-signed-in"]
        app.launch()
        // Tab IDs are attached right after the first layout (TabBarAccessibilityIDs).
        XCTAssertTrue(app.buttons["tab_groups"].waitForExistence(timeout: 10))
        app.buttons["tab_groups"].tap()
        let create = app.buttons["create_group_button"]
        XCTAssertTrue(create.waitForExistence(timeout: 10))
        create.tap()
        let submit = app.buttons["create_group_submit"]
        XCTAssertTrue(submit.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["create_group_screen"].exists)
        submit.tap()
        XCTAssertTrue(app.staticTexts["Group name is required."].waitForExistence(timeout: 5), "Screen:\n\(app.debugDescription)")
    }
}
