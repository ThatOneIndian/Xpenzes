import XCTest

extension XCUIApplication {
    /// Launches the app on the Sign in screen. If an earlier test (or a manual session on the same
    /// simulator) left it signed in, signs out first, so tests don't depend on run order.
    @MainActor
    func launchSignedOut() {
        launch()
        let email = textFields["email_field"]
        let settings = buttons["tab_settings"]
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if email.exists { return }
            if settings.exists {
                settings.tap()
                tapSignOut()
                _ = email.waitForExistence(timeout: 10)
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
    }

    /// On Settings: scrolls down to Sign out (a lazy List keeps rows below the fold out of the
    /// accessibility tree) and taps it. Returns false if it never appears.
    @MainActor
    @discardableResult
    func tapSignOut() -> Bool {
        let signOut = buttons["sign_out_button"]
        _ = descendants(matching: .any)["language_picker"].waitForExistence(timeout: 10)
        for _ in 0..<6 where !(signOut.exists && signOut.isHittable) {
            swipeUp()
        }
        guard signOut.waitForExistence(timeout: 2) else { return false }
        signOut.tap()
        return true
    }
}
