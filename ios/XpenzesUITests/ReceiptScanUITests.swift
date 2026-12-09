import XCTest

/// specs/receipt-scan.md: the "Read text" button stays visible and tappable above the keyboard while
/// the paste editor is open (Beta 4 report row 10). Runs the real path: sign in with the throwaway
/// account, create a "QA-B5-receipt-" group, Add expense > Scan receipt > type a receipt, check the
/// keyboard is up and the button sits above it, tap it by ID, and reach the review screen.
/// Repeated for ja, zh-Hans and zh-Hant through `-AppleLanguages` launch arguments (elements are
/// found by identifier only). Credentials come from ios/TestAccount.local via TEST_RUNNER_
/// environment variables (see AuthAccountUITests); skipped when unset. Only touches groups whose
/// name starts with "QA-B5-receipt-".
@MainActor
final class ReceiptScanUITests: XCTestCase {
    private var app: XCUIApplication!
    private var shot = 0
    private let prefix = "QA-B5-receipt-"

    /// "typical US restaurant receipt" from shared/fixtures/receipt.json.
    private let receiptText = "SAKURA IZAKAYA\n123 Main St\n10/24/2026 7:45 PM\n1 Spicy Tuna Roll   14.50\n2x Edamame          8.00\nTonkotsu Ramen ..... 18.00\nSubtotal            40.50\nSales Tax            3.34\nTip                  8.00\nTotal               51.84\nVISA ****1234       51.84\nThank you!"

    override func setUp() {
        continueAfterFailure = false
    }

    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }

    private func snap(_ name: String) {
        shot += 1
        let screenshot = app.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("screenshots")
        try? screenshot.pngRepresentation.write(to: dir.appendingPathComponent("receipt-scan-\(String(format: "%02d", shot))-\(name).png"))
    }

    private func hideKeyboard() {
        let done = app.keyboards.buttons["Done"]
        if done.exists { done.tap() }
    }

    private func tapDestructiveConfirm() {
        let byID = app.buttons.matching(identifier: "none").firstMatch
        if byID.waitForExistence(timeout: 5) { byID.tap(); return }
        let confirm = app.sheets.buttons.matching(NSPredicate(format: "label == %@", "Delete group")).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "No confirm. Screen:\n\(app.debugDescription)")
        confirm.tap()
    }

    @discardableResult
    private func openGroupsTab() -> Bool {
        for _ in 0..<4 {
            if app.buttons["create_group_button"].exists { return true }
            let tab = app.buttons["tab_groups"]
            if tab.waitForExistence(timeout: 10) { tab.tap() }
            if app.buttons["create_group_button"].waitForExistence(timeout: 5) { return true }
        }
        return false
    }

    private func groupRow() -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'group_row_' AND label BEGINSWITH %@", prefix)).firstMatch
    }

    /// Deletes every "QA-B5-receipt-" group (leftovers of failed runs and this run's own group).
    /// Matches the name prefix only, so other groups are never opened. Best effort, bounded.
    private func deleteTestGroups() {
        guard openGroupsTab() else { return }
        for _ in 0..<6 {
            guard app.buttons["create_group_button"].waitForExistence(timeout: 10) else { return }
            let row = groupRow()
            guard row.waitForExistence(timeout: 3) else { return }
            row.tap()
            let edit = app.buttons["group_edit_button"]
            guard edit.waitForExistence(timeout: 10) else { return }
            edit.tap()
            let delete = app.buttons["group_delete_button"]
            guard delete.waitForExistence(timeout: 5) else { return }
            delete.tap()
            tapDestructiveConfirm()
            _ = app.buttons["create_group_button"].waitForExistence(timeout: 15)
        }
    }

    private func signIn(email: String, password: String) {
        let emailField = app.textFields["email_field"]
        XCTAssertTrue(emailField.waitForExistence(timeout: 10))
        emailField.tap(); emailField.typeText(email)
        let passwordField = app.secureTextFields["password_field"]
        passwordField.tap(); passwordField.typeText(password)
        app.buttons["sign_in_button"].tap()
        XCTAssertTrue(any("home_screen").waitForExistence(timeout: 20), "Did not reach Home. Screen:\n\(app.debugDescription)")
    }

    /// From the group detail screen: Add expense > Scan receipt > type the receipt, then verify the
    /// button is above the keyboard and tappable, tap it, and land on the review screen.
    private func checkReadTextAboveKeyboard(tag: String) {
        let addExpense = app.buttons["add_expense_button"]
        XCTAssertTrue(addExpense.waitForExistence(timeout: 10), "[\(tag)] Screen:\n\(app.debugDescription)")
        addExpense.tap()
        let scan = app.buttons["scan_receipt_button"]
        XCTAssertTrue(scan.waitForExistence(timeout: 10))
        for _ in 0..<3 where !scan.isHittable { app.swipeUp() }
        scan.tap()

        let enterText = app.buttons["receipt_enter_text_button"]
        XCTAssertTrue(enterText.waitForExistence(timeout: 10), "[\(tag)] Screen:\n\(app.debugDescription)")
        enterText.tap()
        let field = app.textViews["receipt_text_field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "[\(tag)] Screen:\n\(app.debugDescription)")
        for _ in 0..<3 where !app.keyboards.firstMatch.exists {
            field.tap()
            _ = app.keyboards.firstMatch.waitForExistence(timeout: 4)
        }
        XCTAssertTrue(app.keyboards.firstMatch.exists, "[\(tag)] keyboard did not open. Screen:\n\(app.debugDescription)")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        field.typeText(receiptText)

        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), "[\(tag)] keyboard should still be up")
        XCTAssertGreaterThan(app.keyboards.count, 0)
        let read = app.buttons["receipt_read_text_button"]
        XCTAssertTrue(read.exists, "[\(tag)] Read text button missing. Screen:\n\(app.debugDescription)")
        XCTAssertTrue(read.isHittable, "[\(tag)] Read text button not hittable with the keyboard open")
        XCTAssertLessThanOrEqual(read.frame.maxY, keyboard.frame.minY + 1,
                                 "[\(tag)] Read text (\(read.frame)) is below the top of the keyboard (\(keyboard.frame))")
        XCTAssertGreaterThanOrEqual(read.frame.minY, 0)
        snap("keyboard-open-read-text-\(tag)")

        // Tap it by ID with the keyboard still up.
        read.tap()
        let reviewRow = any("receipt_item_row_0")
        let confirm = any("receipt_confirm_button")
        XCTAssertTrue(reviewRow.waitForExistence(timeout: 10) || confirm.waitForExistence(timeout: 5),
                      "[\(tag)] Review screen did not appear. Screen:\n\(app.debugDescription)")
        // Parsed total from the fixture is 51.84 (amounts are shown as plain numbers; en/ja/zh agree).
        let total = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '51.84' OR value CONTAINS '51.84'")).firstMatch
        if !total.exists { for _ in 0..<3 where !total.exists { app.swipeUp() } }
        XCTAssertTrue(total.exists, "[\(tag)] parsed total 51.84 not found. Screen:\n\(app.debugDescription)")
        snap("review-\(tag)")
    }

    func testReadTextStaysAboveKeyboard() throws {
        let env = ProcessInfo.processInfo.environment
        guard let email = env["XPENZES_TEST_EMAIL"], let password = env["XPENZES_TEST_PASSWORD"],
              !email.isEmpty, email != "someone@example.com" else {
            throw XCTSkip("No test account configured (ios/TestAccount.local)")
        }
        app = XCUIApplication()
        app.launchSignedOut()
        signIn(email: email, password: password)

        // Leftovers of earlier failed runs, then a safety net if this one fails mid-way.
        deleteTestGroups()
        addTeardownBlock { [self] in
            app.terminate()
            app.launchArguments = []
            app.launch()
            if app.buttons["tab_groups"].waitForExistence(timeout: 15) { deleteTestGroups() }
        }

        // A throwaway group.
        let groupName = "\(prefix)\(Int(Date().timeIntervalSince1970))"
        XCTAssertTrue(openGroupsTab(), "Screen:\n\(app.debugDescription)")
        let nameField = app.textFields["group_name_field"]
        for _ in 0..<3 where !nameField.exists {
            app.buttons["create_group_button"].tap()
            _ = nameField.waitForExistence(timeout: 4)
        }
        XCTAssertTrue(nameField.waitForExistence(timeout: 5), "Screen:\n\(app.debugDescription)")
        nameField.tap(); nameField.typeText(groupName)
        hideKeyboard()
        app.buttons["create_group_submit"].tap()
        XCTAssertTrue(any("group_detail_screen").waitForExistence(timeout: 15), "Screen:\n\(app.debugDescription)")

        let width = Int(app.frame.width)
        checkReadTextAboveKeyboard(tag: "en-w\(width)")

        // Other languages: relaunch (the session persists) with a launch-argument language.
        for lang in ["ja", "zh-Hans", "zh-Hant"] {
            app.terminate()
            app.launchArguments = ["-AppleLanguages", "(\(lang))", "-AppleLocale", lang.replacingOccurrences(of: "-", with: "_")]
            app.launch()
            XCTAssertTrue(app.buttons["tab_groups"].waitForExistence(timeout: 20), "[\(lang)] not signed in. Screen:\n\(app.debugDescription)")
            XCTAssertTrue(openGroupsTab(), "[\(lang)] Screen:\n\(app.debugDescription)")
            let row = groupRow()
            XCTAssertTrue(row.waitForExistence(timeout: 15), "[\(lang)] group missing")
            row.tap()
            XCTAssertTrue(any("group_detail_screen").waitForExistence(timeout: 15), "[\(lang)] Screen:\n\(app.debugDescription)")
            checkReadTextAboveKeyboard(tag: "\(lang)-w\(width)")
        }

        // Clean up in English: leave the scanner by relaunching (nothing was saved), delete the group.
        app.terminate()
        app.launchArguments = []
        app.launch()
        XCTAssertTrue(app.buttons["tab_groups"].waitForExistence(timeout: 20))
        deleteTestGroups()
        XCTAssertTrue(app.buttons["create_group_button"].waitForExistence(timeout: 15))
        XCTAssertFalse(groupRow().exists, "Throwaway group not deleted")
    }
}
