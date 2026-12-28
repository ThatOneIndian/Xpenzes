import Foundation
import Testing
@testable import Xpenzes

@Suite("Auth routing gate")
struct AuthGateTests {
    // specs/chat-safety.md rule 16
    @Test func termsComeBetweenTheProfileAndTheTabs() {
        func route(_ terms: TermsState, _ profile: ProfileState = .exists) -> AppRoute {
            AuthGate.route(initialized: true, hasSession: true, profile: profile, recovery: .none, terms: terms)
        }
        #expect(route(.checking) == .loading)
        #expect(route(.needed) == .terms)
        #expect(route(.accepted) == .main)
        #expect(route(.needed, .missing) == .createProfile)
    }

    @Test func notInitializedIsLoading() {
        #expect(AuthGate.route(initialized: false, hasSession: true, profile: .exists, recovery: .none) == .loading)
    }

    @Test func noSessionGoesToSignIn() {
        #expect(AuthGate.route(initialized: true, hasSession: false, profile: .unknown, recovery: .none) == .signIn)
    }

    @Test func sessionWithoutProfileGoesToCreateProfile() {
        #expect(AuthGate.route(initialized: true, hasSession: true, profile: .missing, recovery: .none) == .createProfile)
    }

    @Test func sessionWithProfileGoesToMain() {
        #expect(AuthGate.route(initialized: true, hasSession: true, profile: .exists, recovery: .none) == .main)
    }

    @Test func profileCheckInFlightIsLoading() {
        #expect(AuthGate.route(initialized: true, hasSession: true, profile: .checking, recovery: .none) == .loading)
    }

    @Test func profileCheckFailureShowsError() {
        #expect(AuthGate.route(initialized: true, hasSession: true, profile: .failed("x"), recovery: .none) == .profileError("x"))
    }

    @Test("rule 1.1: a known account opens at once and survives a failed check")
    func knownProfile() {
        #expect(AuthGate.profileWhileChecking(known: true) == .exists)
        #expect(AuthGate.profileWhileChecking(known: false) == .checking)
        #expect(AuthGate.profileAfterFailedCheck(known: true, message: "x") == .exists)
        #expect(AuthGate.profileAfterFailedCheck(known: false, message: "x") == .failed("x"))
    }

    @Test("rule 1.1: only the known account that is still signed in opens from the stored session")
    func opensFromTheStoredSession() {
        let alex = UUID()
        #expect(AuthGate.opensAtOnce(stored: alex, known: alex.uuidString))
        #expect(!AuthGate.opensAtOnce(stored: nil, known: alex.uuidString)) // signed out: still remembered
        #expect(!AuthGate.opensAtOnce(stored: UUID(), known: alex.uuidString))
        #expect(!AuthGate.opensAtOnce(stored: alex, known: nil))
    }

    @Test("recovery overrides the tabs even with a profile")
    func recoveryOverridesMain() {
        #expect(AuthGate.route(initialized: true, hasSession: true, profile: .exists, recovery: .active) == .setNewPassword)
    }

    @Test("recovery before the session arrives still shows sign in, not the tabs")
    func recoveryWithoutSession() {
        #expect(AuthGate.route(initialized: true, hasSession: false, profile: .unknown, recovery: .active) == .signIn)
    }

    @Test func invalidLinkWinsOverEverything() {
        #expect(AuthGate.route(initialized: true, hasSession: false, profile: .unknown, recovery: .invalidLink) == .resetLinkInvalid)
        #expect(AuthGate.route(initialized: true, hasSession: true, profile: .exists, recovery: .invalidLink) == .resetLinkInvalid)
    }
}

@Suite("Auth deep links")
struct AuthLinkTests {
    @Test func classifiesResetAndCallback() {
        #expect(AuthLink.classify(URL(string: "hoshizora-xpenzes://auth/reset?code=abc")!) == .resetPassword)
        #expect(AuthLink.classify(URL(string: "hoshizora-xpenzes://auth/callback?code=abc")!) == .callback)
        #expect(AuthLink.classify(URL(string: "hoshizora-xpenzes://join/abc123")!) == .other)
        #expect(AuthLink.classify(URL(string: "https://example.com/auth/reset")!) == .other)
    }

    @Test func detectsErrorsInQueryOrFragment() {
        #expect(AuthLink.hasError(URL(string: "hoshizora-xpenzes://auth/reset?error=access_denied&error_code=otp_expired")!))
        #expect(AuthLink.hasError(URL(string: "hoshizora-xpenzes://auth/reset#error_description=Email+link+is+invalid")!))
        #expect(!AuthLink.hasError(URL(string: "hoshizora-xpenzes://auth/reset?code=abc")!))
    }
}

@Suite("Auth validation")
struct AuthValidationTests {
    @Test(arguments: ["a@b.co", " user@example.com ", "first.last+tag@sub.example.org"])
    func validEmails(email: String) {
        #expect(AuthValidation.isValidEmail(email))
    }

    @Test(arguments: ["", "plain", "a@b", "a b@c.com", "@b.com"])
    func invalidEmails(email: String) {
        #expect(!AuthValidation.isValidEmail(email))
    }

    @Test func usernamesAreTrimmedAndLowercased() {
        #expect(AuthValidation.normalizedUsername("  Darsh_01 ") == "darsh_01")
    }

    @Test func newPasswordChecks() {
        #expect(AuthValidation.resetCode("123456") == "123456")
        #expect(AuthValidation.resetCode(" 123 456 ") == "123456")
        #expect(AuthValidation.resetCode("1234-5678") == "12345678")
        #expect(AuthValidation.resetCode("12345") == nil)
        #expect(AuthValidation.resetCode("123456789") == nil)
        #expect(AuthValidation.resetCode("12345a") == nil)
        #expect(AuthValidation.resetCode("１２３４５６") == nil)
        #expect(AuthValidation.newPasswordError("", confirmation: "") != nil)
        #expect(AuthValidation.newPasswordError("abc123", confirmation: "abc124") == "The passwords don't match.")
        #expect(AuthValidation.newPasswordError("abc123", confirmation: "abc123") == nil)
    }

    @Test func resendCooldown() {
        let sent = Date(timeIntervalSince1970: 1_000)
        #expect(ResendCooldown.secondsRemaining(lastSent: nil, now: sent) == 0)
        #expect(ResendCooldown.secondsRemaining(lastSent: sent, now: sent) == 60)
        #expect(ResendCooldown.secondsRemaining(lastSent: sent, now: sent.addingTimeInterval(59.5)) == 1)
        #expect(ResendCooldown.secondsRemaining(lastSent: sent, now: sent.addingTimeInterval(60)) == 0)
    }
}
