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
                let signOut = buttons["sign_out_button"]
                if signOut.waitForExistence(timeout: 5) { signOut.tap() }
                _ = email.waitForExistence(timeout: 10)
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
    }
}
