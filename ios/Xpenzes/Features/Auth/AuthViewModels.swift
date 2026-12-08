import AuthenticationServices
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

    /// The provider whose sheet or token exchange is in progress (rule 4).
    private(set) var socialLoading: SocialProvider?
    /// Raw nonce for the Apple request in flight; Apple gets its hash.
    private var appleNonce: String?

    private let api: AuthAPI
    private let google: GoogleSignInFlow

    init(api: AuthAPI = LiveAuthAPI(), google: GoogleSignInFlow = LiveGoogleSignInFlow()) {
        self.api = api
        self.google = google
    }

    var isBusy: Bool { isLoading || socialLoading != nil }

    // MARK: Google

    func signInWithGoogle() async {
        guard !isBusy else { return }
        errorMessage = nil
        infoMessage = nil
        socialLoading = .google
        defer { socialLoading = nil }
        let nonce = SocialAuth.makeNonce()
        do {
            // Cancelled: no message, back to the form.
            guard let tokens = try await google.signIn(hashedNonce: SocialAuth.sha256(nonce)) else { return }
            try await api.signInWithIdToken(provider: .google, idToken: tokens.idToken,
                                            accessToken: tokens.accessToken, nonce: nonce)
        } catch {
            errorMessage = Self.socialErrorMessage(error, provider: .google)
        }
    }

    // MARK: Apple

    /// `SignInWithAppleButton` onRequest.
    func prepareAppleRequest(_ request: ASAuthorizationAppleIDRequest) {
        let nonce = SocialAuth.makeNonce()
        appleNonce = nonce
        request.requestedScopes = [.fullName, .email]
        request.nonce = SocialAuth.sha256(nonce)
    }

    /// `SignInWithAppleButton` onCompletion.
    func completeApple(_ result: Result<ASAuthorization, Error>) async {
        switch result {
        case .success(let authorization):
            let credential = authorization.credential as? ASAuthorizationAppleIDCredential
            await finishApple(identityToken: credential?.identityToken, fullName: credential?.fullName)
        case .failure(let error):
            if let error = error as? ASAuthorizationError, error.code == .canceled { return }
            errorMessage = Self.socialErrorMessage(error, provider: .apple)
        }
    }

    func finishApple(identityToken: Data?, fullName: PersonNameComponents?) async {
        errorMessage = nil
        infoMessage = nil
        guard let identityToken, let idToken = String(data: identityToken, encoding: .utf8), let nonce = appleNonce else {
            errorMessage = String(localized: "Apple sign-in failed. Please try again.", bundle: .ui)
            return
        }
        appleNonce = nil
        socialLoading = .apple
        defer { socialLoading = nil }
        do {
            try await api.signInWithIdToken(provider: .apple, idToken: idToken, accessToken: nil, nonce: nonce)
            // Apple sends the name only once; keep it for Create account. Not fatal if it fails.
            if let name = SocialAuth.fullName(from: fullName) {
                try? await api.saveFullName(name)
            }
        } catch {
            errorMessage = Self.socialErrorMessage(error, provider: .apple)
        }
    }

    static func socialErrorMessage(_ error: Error, provider: SocialProvider) -> String {
        if error is AuthAPIError || error is URLError {
            return AuthAPIError.from(error).userMessage
        }
        let name = provider == .google ? "Google" : "Apple"
        return String(localized: "\(name) sign-in failed. Please try again.", bundle: .ui)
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
            errorMessage = String(localized: "Please enter both email and password.", bundle: .ui)
            return
        }
        guard socialLoading == nil else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            switch mode {
            case .signIn:
                try await api.signIn(email: email, password: password)
            case .signUp:
                let signedIn = try await api.signUp(email: email, password: password)
                if !signedIn {
                    infoMessage = String(localized: "Check your email to confirm your account, then sign in.", bundle: .ui)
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
    var code = ""
    private(set) var isSending = false
    private(set) var isVerifying = false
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
            errorMessage = String(localized: "Enter a valid email address.", bundle: .ui)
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
        sentTo.map { String(localized: "If an account exists for \($0), we've sent a code.", bundle: .ui) }
    }

    /// Rule 9.4: check the emailed code. `begin` enters recovery before the session arrives (so the
    /// tabs never flash); `cancel` leaves it again if the code is rejected.
    func verify(begin: () -> Void, cancel: () -> Void) async {
        errorMessage = nil
        guard let email = sentTo else { return }
        guard let code = AuthValidation.resetCode(code) else {
            errorMessage = String(localized: "Enter the code from the email.", bundle: .ui)
            return
        }
        isVerifying = true
        defer { isVerifying = false }
        begin()
        do {
            try await api.verifyRecoveryCode(email: email, code: code)
        } catch {
            cancel()
            switch AuthAPIError.from(error) {
            case .rateLimited, .network: errorMessage = AuthAPIError.from(error).userMessage
            case .server, .usernameTaken: errorMessage = String(localized: "That code is wrong or has expired. Check the email or send a new one.", bundle: .ui)
            }
        }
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

    /// `suggestedName`: from the Google / Apple account (user metadata), pre-filled.
    init(userID: UUID, suggestedName: String = "", api: AuthAPI = LiveAuthAPI()) {
        self.userID = userID
        self.api = api
        self.fullName = suggestedName
    }

    /// Apple sends the name once, and it's saved to the account just after sign-in, which can be
    /// after this screen appeared. Fill it in when it arrives, unless the user already typed a name.
    func adoptSuggestedName(_ name: String) {
        guard fullName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !name.isEmpty else { return }
        fullName = name
    }

    func save() async {
        errorMessage = nil
        let username = AuthValidation.normalizedUsername(username)
        guard !username.isEmpty else {
            errorMessage = String(localized: "Please enter a username.", bundle: .ui)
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
