import Testing
@testable import Xpenzes

/// specs/account.md rule 7. Android has the same cases (SignInMethodsTest.kt).
@Suite("Sign-in methods")
struct SignInMethodsTests {
    private func row(_ rows: [SignInMethods.Method], _ id: String) -> SignInMethods.Method? { rows.first { $0.id == id } }

    @Test func emailOnlyCanConnectBoth() {
        let rows = SignInMethods.rows(identities: ["email"], googleAvailable: true, appleAvailable: true)
        #expect(rows.map(\.id) == ["email", "google", "apple"])
        #expect(row(rows, "email") == .init(id: "email", title: "Email & password", connected: true, canConnect: false, canDisconnect: false))
        #expect(row(rows, "google")?.canConnect == true)
        #expect(row(rows, "apple")?.canConnect == true)
    }

    @Test func linkedProviderCanBeDisconnectedWhileAnotherRemains() {
        let rows = SignInMethods.rows(identities: ["email", "google"], googleAvailable: true, appleAvailable: true)
        #expect(row(rows, "google") == .init(id: "google", title: "Google", connected: true, canConnect: false, canDisconnect: true))
        #expect(row(rows, "email")?.canDisconnect == false)
    }

    @Test func onlyMethodCanNotBeDisconnected() {
        let rows = SignInMethods.rows(identities: ["google"], googleAvailable: true, appleAvailable: true)
        #expect(row(rows, "google")?.canDisconnect == false)
        #expect(row(rows, "email")?.connected == false)
    }

    @Test func unavailableProviderIsHiddenUnlessConnected() {
        let hidden = SignInMethods.rows(identities: ["email"], googleAvailable: false, appleAvailable: false)
        #expect(hidden.map(\.id) == ["email"])
        let shown = SignInMethods.rows(identities: ["email", "apple"], googleAvailable: false, appleAvailable: false)
        #expect(row(shown, "apple") == .init(id: "apple", title: "Apple", connected: true, canConnect: false, canDisconnect: true))
    }

    @Test func serverErrorMessages() {
        #expect(SignInMethods.message(forCode: "identity_already_exists", provider: "Google", fallback: "x")
                == "This Google account is already linked to another Xpenzes account.")
        #expect(SignInMethods.message(forCode: "single_identity_not_deletable", provider: "Apple", fallback: "x")
                == "You can't disconnect your only way to sign in.")
        #expect(SignInMethods.message(forCode: "manual_linking_disabled", provider: "Google", fallback: "x")
                == "Connecting sign-in methods isn't available right now. Please try again later.")
        #expect(SignInMethods.message(forCode: "other", provider: "Google", fallback: "Server says no") == "Server says no")
    }
}
