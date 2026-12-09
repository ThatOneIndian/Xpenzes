import XCTest

/// specs/expense-comments.md acceptance steps 1-4, 7, 9 and 11 with one real (throwaway) account.
/// Credentials come from ios/TestAccount.local via TEST_RUNNER_ environment variables (see
/// AuthAccountUITests). Skipped when they aren't set. It creates its own group and deletes it at
/// the end; it never touches other groups.
@MainActor
final class ExpenseCommentsUITests: XCTestCase {
    private var app: XCUIApplication!
    private var shot = 0

    override func setUp() {
        continueAfterFailure = false
    }

    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }
    private func withPrefix(_ prefix: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).firstMatch
    }

    /// Saves a screenshot as an attachment and into ios/screenshots/.
    private func snap(_ name: String, number: Int? = nil) {
        shot = number ?? shot + 1
        let screenshot = app.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("screenshots")
        try? screenshot.pngRepresentation.write(to: dir.appendingPathComponent("expense-comments-\(String(format: "%02d", shot))-\(name).png"))
    }

    private func typeInto(_ element: XCUIElement, _ text: String) {
        element.tap()
        element.typeText(text)
    }

    /// Dismisses the keyboard through the toolbar Done button when it is showing.
    private func hideKeyboard() {
        let done = app.keyboards.buttons["Done"]
        if done.exists { done.tap() }
    }

    private func tapDestructiveConfirm(_ id: String, label: String) {
        let byID = app.buttons.matching(identifier: id).firstMatch
        if byID.waitForExistence(timeout: 5) { byID.tap(); return }
        // The dialog's button has no identifier: take the action sheet's button with that label.
        let confirm = app.sheets.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "No \(label) confirm. Screen:\n\(app.debugDescription)")
        confirm.tap()
    }

    /// Taps the Groups tab until the list shows (the first tap right after sign-in can be lost).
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

    /// Deletes every "UITest Comments" group of the signed-in account (leftovers of failed runs).
    /// Works from the Groups tab; best effort, bounded.
    private func deleteTestGroups() {
        guard openGroupsTab() else { return }
        for _ in 0..<6 {
            guard app.buttons["create_group_button"].waitForExistence(timeout: 10) else { return }
            let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'group_row_' AND label BEGINSWITH 'UITest Comments'")).firstMatch
            guard row.waitForExistence(timeout: 3) else { return }
            row.tap()
            let edit = app.buttons["group_edit_button"]
            guard edit.waitForExistence(timeout: 10) else { return }
            edit.tap()
            let delete = app.buttons["group_delete_button"]
            guard delete.waitForExistence(timeout: 5) else { return }
            delete.tap()
            tapDestructiveConfirm("none", label: "Delete group")
            _ = app.buttons["create_group_button"].waitForExistence(timeout: 15)
        }
    }

    /// Scrolls up in the sheet until the element can be seen (the 1000-character comment pushes it away).
    private func scrollTo(_ element: XCUIElement) {
        for _ in 0..<8 where !element.isHittable { app.swipeDown() }
    }

    func testCommentsAcceptanceWithOneAccount() throws {
        let env = ProcessInfo.processInfo.environment
        guard let email = env["XPENZES_TEST_EMAIL"], let password = env["XPENZES_TEST_PASSWORD"],
              !email.isEmpty, email != "someone@example.com" else {
            throw XCTSkip("No test account configured (ios/TestAccount.local)")
        }
        app = XCUIApplication()
        app.launchSignedOut()

        // Sign in.
        let emailField = app.textFields["email_field"]
        XCTAssertTrue(emailField.waitForExistence(timeout: 10))
        emailField.tap(); emailField.typeText(email)
        let passwordField = app.secureTextFields["password_field"]
        passwordField.tap(); passwordField.typeText(password)
        app.buttons["sign_in_button"].tap()
        XCTAssertTrue(any("home_screen").waitForExistence(timeout: 20), "Did not reach Home. Screen:\n\(app.debugDescription)")

        // Leftovers of earlier failed runs, then a safety net if this one fails mid-way.
        deleteTestGroups()
        addTeardownBlock { [self] in
            app.terminate()
            app.launch()
            if app.buttons["tab_groups"].waitForExistence(timeout: 15) { deleteTestGroups() }
        }

        // A throwaway group with one expense.
        let groupName = "UITest Comments \(Int(Date().timeIntervalSince1970))"
        XCTAssertTrue(openGroupsTab(), "Screen:\n\(app.debugDescription)")
        let nameField = app.textFields["group_name_field"]
        for _ in 0..<3 where !nameField.exists {
            app.buttons["create_group_button"].tap()
            _ = nameField.waitForExistence(timeout: 4)
        }
        XCTAssertTrue(nameField.waitForExistence(timeout: 5), "Screen:\n\(app.debugDescription)")
        typeInto(nameField, groupName)
        hideKeyboard()
        app.buttons["create_group_submit"].tap()
        XCTAssertTrue(any("group_detail_screen").waitForExistence(timeout: 15), "Screen:\n\(app.debugDescription)")

        let addExpense = app.buttons["add_expense_button"]
        XCTAssertTrue(addExpense.waitForExistence(timeout: 10))
        addExpense.tap()
        let description = app.textFields["expense_description_field"]
        XCTAssertTrue(description.waitForExistence(timeout: 10))
        typeInto(description, "Salad lunch")
        let amount = app.textFields["expense_amount_field"]
        typeInto(amount, "30")
        hideKeyboard()
        let save = app.buttons["save_expense_button"]
        if !(save.exists && save.isHittable) { app.swipeUp() }
        save.tap()
        let expenseRow = withPrefix("expense_row_")
        XCTAssertTrue(expenseRow.waitForExistence(timeout: 15), "Expense row missing. Screen:\n\(app.debugDescription)")
        let expenseID = String(expenseRow.identifier.dropFirst("expense_row_".count))
        XCTAssertFalse(any("expense_comment_count_\(expenseID)").exists, "no bubble before any comment")
        snap("expense-list-no-comments")

        // Step 1: no comments yet.
        expenseRow.tap()
        XCTAssertTrue(any("expense_comments_section").waitForExistence(timeout: 10))
        XCTAssertTrue(any("expense_comments_empty").waitForExistence(timeout: 10), "Screen:\n\(app.debugDescription)")
        snap("empty")

        // Step 2: post.
        let field = app.textFields["expense_comment_field"].exists ? app.textFields["expense_comment_field"] : app.textViews["expense_comment_field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let send = app.buttons["expense_comment_send"]
        XCTAssertFalse(send.isEnabled, "Send disabled while empty")
        typeInto(field, "I only had the salad")
        XCTAssertTrue(send.isEnabled)
        send.tap()
        let firstRow = withPrefix("expense_comment_row_")
        XCTAssertTrue(firstRow.waitForExistence(timeout: 10), "Comment not posted. Screen:\n\(app.debugDescription)")
        XCTAssertTrue(firstRow.label.contains("I only had the salad"), "label: \(firstRow.label)")
        XCTAssertTrue(firstRow.label.contains("just now"), "label: \(firstRow.label)")
        XCTAssertFalse(any("expense_comments_empty").exists)
        XCTAssertNotEqual(field.value as? String, "I only had the salad", "field cleared")
        XCTAssertFalse(send.isEnabled)
        snap("posted")

        // Step 3: only whitespace and newlines keeps Send disabled.
        typeInto(field, "   \n  \u{3000}")
        XCTAssertFalse(send.isEnabled, "whitespace-only must not send")
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 8))

        // Step 4: 1001 characters blocked with the message; 1000 works.
        field.typeText(String(repeating: "a", count: 1001))
        XCTAssertTrue(any("expense_comment_error").waitForExistence(timeout: 5))
        XCTAssertEqual(any("expense_comment_error").label, "Comments can be at most 1000 characters.")
        XCTAssertFalse(send.isEnabled)
        snap("too-long")
        field.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertFalse(any("expense_comment_error").exists)
        XCTAssertTrue(send.isEnabled)
        send.tap()
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "expense_comment_row_"))
        let twoRows = NSPredicate(format: "count == 2")
        expectation(for: twoRows, evaluatedWith: rows)
        waitForExpectations(timeout: 15)

        // Step 7: edit the first comment (long-press, Edit, change, Save -> "(edited)").
        let first = rows.element(boundBy: 0)
        first.press(forDuration: 1.2)
        let edit = app.buttons["expense_comment_edit"].exists ? app.buttons["expense_comment_edit"] : app.buttons["Edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5), "No context menu. Screen:\n\(app.debugDescription)")
        snap("context-menu")
        edit.tap()
        XCTAssertEqual(send.label, "Save")
        XCTAssertTrue(app.buttons["expense_comment_cancel_edit"].waitForExistence(timeout: 5))
        // Saving unchanged text does nothing: still editing.
        send.tap()
        XCTAssertEqual(send.label, "Save")
        XCTAssertFalse(first.label.contains("(edited)"))
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 40))
        field.typeText("Actually I had the soup")
        snap("editing")
        send.tap()
        expectation(for: NSPredicate(format: "label CONTAINS '(edited)'"), evaluatedWith: first)
        waitForExpectations(timeout: 10)
        XCTAssertTrue(first.label.contains("Actually I had the soup"), "label: \(first.label)")
        hideKeyboard()
        scrollTo(first)
        snap("edited")
        XCTAssertEqual(send.label, "Send")
        XCTAssertFalse(app.buttons["expense_comment_cancel_edit"].exists)

        // Cancel leaves the comment alone.
        first.press(forDuration: 1.2)
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()
        app.buttons["expense_comment_cancel_edit"].tap()
        XCTAssertEqual(send.label, "Send")
        XCTAssertTrue(first.label.contains("Actually I had the soup"))

        // The expense list shows the bubble with 2 (realtime or on return).
        app.buttons["Done"].tap()
        let count = any("expense_comment_count_\(expenseID)")
        XCTAssertTrue(count.waitForExistence(timeout: 15), "No comment count. Screen:\n\(app.debugDescription)")
        XCTAssertEqual(count.label, "2 comments")
        snap("expense-list-count")

        // Step 9: delete both comments; the count disappears.
        any("expense_row_\(expenseID)").tap()
        XCTAssertTrue(rows.element(boundBy: 1).waitForExistence(timeout: 10))
        for expected in [1, 0] {
            rows.element(boundBy: 0).press(forDuration: 1.2)
            let delete = app.buttons["expense_comment_delete"].exists ? app.buttons["expense_comment_delete"] : app.buttons["Delete"]
            XCTAssertTrue(delete.waitForExistence(timeout: 5))
            delete.tap()
            XCTAssertTrue(app.staticTexts["Delete this comment?"].waitForExistence(timeout: 5)
                          || app.buttons["expense_comment_delete_confirm"].waitForExistence(timeout: 5))
            if expected == 1 { snap("delete-confirm") }
            tapDestructiveConfirm("expense_comment_delete_confirm", label: "Delete")
            expectation(for: NSPredicate(format: "count == %d", expected), evaluatedWith: rows)
            waitForExpectations(timeout: 10)
        }
        XCTAssertTrue(any("expense_comments_empty").waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: any("expense_comment_count_\(expenseID)"))
        waitForExpectations(timeout: 15)

        // Step 11: post a comment, then delete the expense.
        any("expense_row_\(expenseID)").tap()
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        typeInto(field, "Gone with the expense")
        send.tap()
        XCTAssertTrue(firstRow.waitForExistence(timeout: 10))

        // Step 10: the same sheet in Japanese (section title, relative time, edited marker is absent here).
        app.buttons["Done"].tap()
        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(ja)", "-AppleLocale", "ja_JP"]
        app.launch()
        XCTAssertTrue(app.buttons["tab_groups"].waitForExistence(timeout: 20))
        app.buttons["tab_groups"].tap()
        let jaGroup = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'group_row_' AND label BEGINSWITH %@", groupName)).firstMatch
        XCTAssertTrue(jaGroup.waitForExistence(timeout: 15), "Screen:\n\(app.debugDescription)")
        jaGroup.tap()
        XCTAssertTrue(any("expense_row_\(expenseID)").waitForExistence(timeout: 15))
        any("expense_row_\(expenseID)").tap()
        XCTAssertTrue(app.staticTexts["コメント"].waitForExistence(timeout: 10), "Screen:\n\(app.debugDescription)")
        let jaRow = withPrefix("expense_comment_row_")
        XCTAssertTrue(jaRow.waitForExistence(timeout: 10))
        XCTAssertTrue(jaRow.label.contains("たった今") || jaRow.label.contains("分前"), "label: \(jaRow.label)")
        XCTAssertEqual(app.textFields["expense_comment_field"].placeholderValue, "コメントを追加")
        XCTAssertEqual(app.buttons["expense_comment_send"].label, "送信")
        snap("ja", number: 11)
        app.buttons["完了"].exists ? app.buttons["完了"].tap() : app.buttons["Done"].tap()
        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(app.buttons["tab_groups"].waitForExistence(timeout: 20))
        app.buttons["tab_groups"].tap()
        let enGroup = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'group_row_' AND label BEGINSWITH %@", groupName)).firstMatch
        XCTAssertTrue(enGroup.waitForExistence(timeout: 15))
        enGroup.tap()
        XCTAssertTrue(any("expense_row_\(expenseID)").waitForExistence(timeout: 15))
        any("expense_row_\(expenseID)").tap()
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        let deleteExpense = app.buttons["expense_delete_button"]
        if !(deleteExpense.exists && deleteExpense.isHittable) { app.swipeUp() }
        XCTAssertTrue(deleteExpense.waitForExistence(timeout: 5))
        deleteExpense.tap()
        tapDestructiveConfirm("none", label: "Delete")
        expectation(for: gone, evaluatedWith: any("expense_row_\(expenseID)"))
        waitForExpectations(timeout: 15)
        snap("expense-deleted", number: 12)

        // Clean up: delete the throwaway group.
        let edit2 = app.buttons["group_edit_button"]
        XCTAssertTrue(edit2.waitForExistence(timeout: 5))
        edit2.tap()
        let deleteGroup = app.buttons["group_delete_button"]
        XCTAssertTrue(deleteGroup.waitForExistence(timeout: 5))
        deleteGroup.tap()
        tapDestructiveConfirm("none", label: "Delete group")
        XCTAssertTrue(app.buttons["create_group_button"].waitForExistence(timeout: 15), "Group not deleted. Screen:\n\(app.debugDescription)")
        XCTAssertFalse(app.staticTexts[groupName].exists)
    }
}
