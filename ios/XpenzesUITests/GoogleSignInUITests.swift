import XCTest

/// Rule 4: "Continue with Google" opens Google's sign-in sheet. Finishing the sign-in needs a
/// real Google account, so this only checks that the hand-off to Google starts.
final class GoogleSignInUITests: XCTestCase {
    @MainActor
    func testGoogleButtonOpensGoogleSheet() {
        let app = XCUIApplication()
        app.launchSignedOut()
        let button = app.buttons["google_sign_in_button"]
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        button.tap()

        // iOS asks "Xpenzes" Wants to Use "google.com" to Sign In.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let prompt = springboard.alerts.firstMatch
        XCTAssertTrue(prompt.waitForExistence(timeout: 10), "Google sign-in prompt did not appear")
        XCTAssertTrue(prompt.label.contains("google.com") || prompt.staticTexts.allElementsBoundByIndex.contains { $0.label.contains("google.com") })
        prompt.buttons["Cancel"].tap()

        // Cancelling returns to the form with no error.
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["error_message"].exists)
    }
}
