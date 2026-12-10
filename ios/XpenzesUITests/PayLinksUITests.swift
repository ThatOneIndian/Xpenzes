import XCTest

/// specs/pay-links.md acceptance steps 1-3 (the "A" side: Settings -> How to pay me) with one real
/// throwaway account. Credentials come from the TEST_RUNNER_ environment variables (see
/// AuthAccountUITests); skipped when they aren't set. Steps 4-15 need a second account in a shared
/// group and are walked by hand / by the full-test handoff. The test removes the methods it adds.
@MainActor
final class PayLinksUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() { continueAfterFailure = false }

    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }

    private func signIn() throws {
        let env = ProcessInfo.processInfo.environment
        guard let email = env["XPENZES_TEST_EMAIL"], let password = env["XPENZES_TEST_PASSWORD"],
              !email.isEmpty, email != "someone@example.com" else {
            throw XCTSkip("No test account configured (ios/TestAccount.local)")
        }
        app = XCUIApplication()
        app.launchSignedOut()
        let emailField = app.textFields["email_field"]
        XCTAssertTrue(emailField.waitForExistence(timeout: 10))
        emailField.tap(); emailField.typeText(email)
        let passwordField = app.secureTextFields["password_field"]
        passwordField.tap(); passwordField.typeText(password)
        app.buttons["sign_in_button"].tap()
        XCTAssertTrue(any("home_screen").waitForExistence(timeout: 20), "Did not reach Home.")
        dismissSavePasswordPrompt()
    }

    /// iOS may offer "Save Password?" after a password sign-in; it covers the tab bar. Never save.
    private func dismissSavePasswordPrompt() {
        let notNow = app.buttons["Not Now"]
        if notNow.waitForExistence(timeout: 4) { notNow.tap() }
        let springboardNotNow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Not Now"]
        if springboardNotNow.waitForExistence(timeout: 1) { springboardNotNow.tap() }
    }

    private func add(_ kind: String, _ text: String) {
        app.buttons["pay_method_add"].tap()
        XCTAssertTrue(any("pay_method_editor").waitForExistence(timeout: 5))
        app.buttons["pay_method_kind_\(kind)"].tap()
        let field = app.textFields["pay_method_handle_field"]
        field.tap()
        if !text.isEmpty { field.typeText(text) }
        app.buttons["pay_method_save"].tap()
    }

    private func removeAll() {
        for kind in ["venmo", "cashapp", "paypal"] {
            let delete = app.buttons["pay_method_delete_\(kind)"]
            if delete.waitForExistence(timeout: 1) {
                delete.tap()
                let confirm = app.buttons["pay_method_delete_confirm"].firstMatch
                if confirm.waitForExistence(timeout: 3) { confirm.tap() }
                _ = !delete.waitForExistence(timeout: 3)
            }
        }
    }

    func testAddValidateReorderRemove() throws {
        try signIn()
        app.buttons["tab_settings"].tap()
        let open = any("pay_methods_button")
        XCTAssertTrue(open.waitForExistence(timeout: 10), "No pay_methods_button")
        open.tap()
        XCTAssertTrue(any("pay_methods_screen").waitForExistence(timeout: 10))
        XCTAssertTrue(any("pay_methods_bank_note").exists, "the bank note always shows")
        addTeardownBlock { [self] in
            if app.buttons["pay_method_delete_venmo"].exists || app.buttons["pay_method_delete_paypal"].exists
                || app.buttons["pay_method_delete_cashapp"].exists { removeAll() }
            // Leave the simulator signed out (the account is shared with other tests).
            app.terminate(); app.launch()
            let settings = app.buttons["tab_settings"].firstMatch
            if settings.waitForExistence(timeout: 10) { settings.tap(); app.tapSignOut() }
        }
        removeAll() // leftovers of an earlier run
        XCTAssertTrue(any("pay_methods_empty_text").waitForExistence(timeout: 5))

        // 1. Add all three; the add button goes away.
        add("venmo", "@Alice-V1")
        XCTAssertTrue(any("pay_method_row_venmo").waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["@Alice-V1"].exists || any("pay_method_row_venmo").label.contains("@Alice-V1"))
        add("cashapp", "$AliceCash")
        XCTAssertTrue(any("pay_method_row_cashapp").waitForExistence(timeout: 10))
        add("paypal", "AlicePP")
        XCTAssertTrue(any("pay_method_row_paypal").waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["pay_method_add"].exists, "add is hidden once all three kinds exist")
        XCTAssertFalse(app.buttons["pay_method_move_up_venmo"].isEnabled, "the first row cannot move up")
        XCTAssertFalse(app.buttons["pay_method_move_down_paypal"].isEnabled, "the last row cannot move down")

        // 3. Move PayPal up once, then remove and re-add it.
        app.buttons["pay_method_move_up_paypal"].tap()
        XCTAssertTrue(app.buttons["pay_method_move_down_paypal"].waitForExistence(timeout: 5))
        let paypalY = any("pay_method_row_paypal").frame.minY, cashY = any("pay_method_row_cashapp").frame.minY
        XCTAssertLessThan(paypalY, cashY, "order is now Venmo, PayPal, Cash App")
        app.buttons["pay_method_delete_paypal"].tap()
        app.buttons["pay_method_delete_confirm"].firstMatch.tap()
        XCTAssertTrue(app.buttons["pay_method_add"].waitForExistence(timeout: 10))
        add("paypal", "AlicePP")
        XCTAssertTrue(any("pay_method_row_paypal").waitForExistence(timeout: 10))

        removeAll()
        XCTAssertTrue(any("pay_methods_empty_text").waitForExistence(timeout: 10))

        // 2. Validation: nothing is saved.
        let cases: [(kind: String, input: String, message: String)] = [
            ("venmo", "abcd", "Must be at least 5 characters."),
            ("cashapp", "12345", "Must include at least one letter."),
            ("paypal", "alice-pp", "Use only letters and numbers."),
            ("venmo", "", "Enter a username."),
        ]
        for c in cases {
            add(c.kind, c.input)
            let error = any("pay_method_error_text")
            XCTAssertTrue(error.waitForExistence(timeout: 5), "\(c.kind) \(c.input)")
            XCTAssertEqual(error.label, c.message)
            app.buttons["pay_method_cancel"].tap()
            XCTAssertTrue(app.buttons["pay_method_add"].waitForExistence(timeout: 5))
        }
        XCTAssertTrue(any("pay_methods_empty_text").exists, "nothing was saved")
    }
}
