import XCTest

/// Auth acceptance steps that don't need a backend account (specs/auth.md, steps 1 and 10, plus
/// local validation). Steps that sign in run against a real test account; see the spec.
final class AuthUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testFreshLaunchShowsSignIn() {
        let app = XCUIApplication()
        app.launchSignedOut()
        XCTAssertTrue(app.textFields["email_field"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["sign_in_screen"].exists)
        XCTAssertTrue(app.secureTextFields["password_field"].exists)
        XCTAssertTrue(app.buttons["sign_in_button"].exists)
        XCTAssertTrue(app.buttons["auth_privacy_policy_link"].exists) // account.md rule 9

        // Empty submit shows the local error.
        app.buttons["sign_in_button"].tap()
        XCTAssertTrue(app.staticTexts["Please enter both email and password."].waitForExistence(timeout: 3))

        // Toggle to sign up and back.
        app.buttons["auth_mode_toggle"].tap()
        XCTAssertTrue(app.buttons["sign_up_button"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["forgot_password_button"].exists)
        app.buttons["auth_mode_toggle"].tap()
        XCTAssertTrue(app.buttons["sign_in_button"].waitForExistence(timeout: 3))
    }

    @MainActor
    func testForgotPasswordValidatesEmail() {
        let app = XCUIApplication()
        app.launchSignedOut()
        XCTAssertTrue(app.buttons["forgot_password_button"].waitForExistence(timeout: 10))
        app.buttons["forgot_password_button"].tap()

        let field = app.textFields["reset_email_field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any)["forgot_password_screen"].exists)
        // On a slow machine a tap during the screen's push animation is lost, so tap again until it has focus.
        let focused = NSPredicate(format: "hasKeyboardFocus == true")
        for _ in 0..<3 {
            field.tap()
            if XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: focused, object: field)], timeout: 3) == .completed { break }
        }
        field.typeText("not-an-email")
        app.buttons["send_reset_link_button"].tap()
        XCTAssertTrue(app.staticTexts["Enter a valid email address."].waitForExistence(timeout: 3))
    }

    @MainActor
    func testExpiredResetLinkOffersANewOne() {
        let app = XCUIApplication()
        app.launchSignedOut()
        XCTAssertTrue(app.textFields["email_field"].waitForExistence(timeout: 10))

        app.open(URL(string: "hoshizora-xpenzes://auth/reset?error=access_denied&error_code=otp_expired")!)
        // iOS asks "Open in 'Xpenzes'?" the first time a link targets the app.
        let springboardOpen = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Open"]
        if springboardOpen.waitForExistence(timeout: 3) { springboardOpen.tap() }
        XCTAssertTrue(app.buttons["send_new_link_button"].waitForExistence(timeout: 5),
                      "Screen:\n\(app.debugDescription)")
        app.buttons["send_new_link_button"].tap()
        XCTAssertTrue(app.textFields["reset_email_field"].waitForExistence(timeout: 5))
    }
}
