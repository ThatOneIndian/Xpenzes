import XCTest

/// specs/auth.md acceptance steps 2-4 with a real (throwaway) account that has a profile.
/// Credentials come from ios/TestAccount.local via TEST_RUNNER_ environment variables:
///
///   set -a; source TestAccount.local; set +a
///   TEST_RUNNER_XPENZES_TEST_EMAIL=$XPENZES_TEST_EMAIL \
///   TEST_RUNNER_XPENZES_TEST_PASSWORD=$XPENZES_TEST_PASSWORD xcodebuild test ...
///
/// Skipped when they aren't set (e.g. on CI).
final class AuthAccountUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testSignInRelaunchSignOut() throws {
        let env = ProcessInfo.processInfo.environment
        guard let email = env["XPENZES_TEST_EMAIL"], let password = env["XPENZES_TEST_PASSWORD"],
              !email.isEmpty, email != "someone@example.com" else {
            throw XCTSkip("No test account configured (ios/TestAccount.local)")
        }

        let app = XCUIApplication()
        app.launch()
        signOutIfNeeded(app)

        // Step 2: sign in -> Home
        let emailField = app.textFields["email_field"]
        XCTAssertTrue(emailField.waitForExistence(timeout: 10))
        emailField.tap(); emailField.typeText(email)
        let passwordField = app.secureTextFields["password_field"]
        passwordField.tap(); passwordField.typeText(password)
        app.buttons["sign_in_button"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["home_screen"].waitForExistence(timeout: 20),
                      "Did not reach Home after sign in. Screen:\n\(app.debugDescription)")

        // Step 3: kill and relaunch -> straight to Home
        app.terminate()
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["home_screen"].waitForExistence(timeout: 20))
        XCTAssertFalse(app.textFields["email_field"].exists)

        // Step 4: sign out -> Sign in
        app.buttons["tab_settings"].tap()
        XCTAssertTrue(app.buttons["sign_out_button"].waitForExistence(timeout: 5))
        app.buttons["sign_out_button"].tap()
        XCTAssertTrue(app.textFields["email_field"].waitForExistence(timeout: 10))

        // Wrong password shows the server's error and stays on Sign in.
        emailField.tap(); emailField.typeText(email)
        passwordField.tap(); passwordField.typeText(password + "-wrong")
        app.buttons["sign_in_button"].tap()
        XCTAssertTrue(app.staticTexts["error_message"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.descendants(matching: .any)["home_screen"].exists)

        // Signing back in within the same launch lands on Home, not the Settings tab we left from.
        let secure = app.secureTextFields["password_field"]
        secure.tap()
        secure.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: password.count + 10) + password)
        app.buttons["sign_in_button"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["home_screen"].waitForExistence(timeout: 20),
                      "Did not land on Home after signing back in. Screen:\n\(app.debugDescription)")
        XCTAssertTrue(app.buttons["tab_home"].isSelected)

        // Leave the app signed out for the tests that run after this one. Relaunch first: right
        // after signing in, the keyboard / password prompt can still cover the tab bar.
        app.terminate()
        app.launch()
        signOutIfNeeded(app)
        XCTAssertTrue(app.textFields["email_field"].waitForExistence(timeout: 10))
    }

    @MainActor
    private func signOutIfNeeded(_ app: XCUIApplication) {
        let settings = app.buttons["tab_settings"]
        guard settings.waitForExistence(timeout: 5) else { return }
        settings.tap()
        let signOut = app.buttons["sign_out_button"]
        XCTAssertTrue(signOut.waitForExistence(timeout: 10))
        signOut.tap()
    }
}
