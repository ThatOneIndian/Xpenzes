import Foundation
import Observation

@Observable @MainActor
final class SignInModel {
    enum Mode { case signIn, signUp }

    var email = ""
    var password = ""
    var mode: Mode = .signIn
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    /// Shown after sign-up when the project requires email confirmation.
    private(set) var infoMessage: String?

    private let api: AuthAPI

    init(api: AuthAPI = LiveAuthAPI()) {
        self.api = api
    }

    func toggleMode() {
        mode = mode == .signIn ? .signUp : .signIn
        errorMessage = nil
        infoMessage = nil
    }

    func submit() async {
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        errorMessage = nil
        infoMessage = nil
        guard !email.isEmpty, !password.isEmpty else {
            errorMessage = "Please enter both email and password."
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            switch mode {
            case .signIn:
                try await api.signIn(email: email, password: password)
            case .signUp:
                let signedIn = try await api.signUp(email: email, password: password)
                if !signedIn {
                    infoMessage = "Check your email to confirm your account, then sign in."
                    mode = .signIn
                }
            }
            // On success the SessionStore receives the new session and the gate moves on.
        } catch {
            errorMessage = AuthAPIError.from(error).userMessage
        }
    }
}

@Observable @MainActor
final class ForgotPasswordModel {
    var email: String
    private(set) var isSending = false
    private(set) var sentTo: String?
    private(set) var lastSent: Date?
    private(set) var errorMessage: String?

    private let api: AuthAPI

    init(email: String = "", api: AuthAPI = LiveAuthAPI()) {
        self.email = email
        self.api = api
    }

    func secondsUntilResend(now: Date = .now) -> Int {
        ResendCooldown.secondsRemaining(lastSent: lastSent, now: now)
    }

    func send(now: Date = .now) async {
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        errorMessage = nil
        guard AuthValidation.isValidEmail(email) else {
            errorMessage = "Enter a valid email address."
            return
        }
        guard secondsUntilResend(now: now) == 0 else { return }
        isSending = true
        defer { isSending = false }
        do {
            try await api.sendPasswordReset(email: email)
            confirm(email, at: now)
        } catch {
            switch AuthAPIError.from(error) {
            case .rateLimited, .network:
                errorMessage = AuthAPIError.from(error).userMessage
            case .server, .usernameTaken:
                // Rule 9.2: never reveal whether the account exists. Any other server answer
                // gets the same confirmation as a successful send.
                confirm(email, at: now)
            }
        }
    }

    private func confirm(_ email: String, at date: Date) {
        sentTo = email
        lastSent = date
    }

    var confirmationText: String? {
        sentTo.map { "If an account exists for \($0), we've sent a reset link." }
    }
}

@Observable @MainActor
final class SetNewPasswordModel {
    var password = ""
    var confirmation = ""
    private(set) var isSaving = false
    private(set) var errorMessage: String?
    private(set) var saved = false

    private let api: AuthAPI

    init(api: AuthAPI = LiveAuthAPI()) {
        self.api = api
    }

    func save() async {
        errorMessage = AuthValidation.newPasswordError(password, confirmation: confirmation)
        guard errorMessage == nil else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            try await api.updatePassword(password)
            saved = true
        } catch {
            errorMessage = AuthAPIError.from(error).userMessage
        }
    }
}

@Observable @MainActor
final class CreateProfileModel {
    var username = ""
    var fullName = ""
    private(set) var isSaving = false
    private(set) var errorMessage: String?
    private(set) var created = false

    private let api: AuthAPI
    private let userID: UUID

    init(userID: UUID, api: AuthAPI = LiveAuthAPI()) {
        self.userID = userID
        self.api = api
    }

    func save() async {
        errorMessage = nil
        let username = AuthValidation.normalizedUsername(username)
        guard !username.isEmpty else {
            errorMessage = "Please enter a username."
            return
        }
        let name = fullName.trimmingCharacters(in: .whitespacesAndNewlines)
        isSaving = true
        defer { isSaving = false }
        do {
            if try await api.isUsernameTaken(username) {
                errorMessage = AuthAPIError.usernameTaken.userMessage
                return
            }
            try await api.createProfile(userID: userID, username: username, fullName: name.isEmpty ? username : name)
            created = true
        } catch {
            errorMessage = AuthAPIError.from(error).userMessage
        }
    }
}
