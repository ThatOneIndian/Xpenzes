import AuthenticationServices
import Foundation
import Supabase
import UIKit

/// Settings → Sign-in methods (specs/account.md rule 7): which ways the account can sign in, and
/// connecting / disconnecting Google and Apple with the native sheets (`linkIdentityWithIdToken`).
enum SignInMethods {
    struct Method: Equatable, Identifiable {
        /// "email", "google" or "apple".
        let id: String
        let title: String
        let connected: Bool
        let canConnect: Bool
        let canDisconnect: Bool
    }

    /// Rule 7.1. Email & password is listed always; a provider only when its sheet is set up on this
    /// device or it's already connected. Disconnect needs another method left (rule 7.3).
    static func rows(identities: [String], googleAvailable: Bool, appleAvailable: Bool) -> [Method] {
        let has = Set(identities)
        let canLeave = has.count >= 2
        var rows = [Method(id: "email", title: String(localized: "Email & password", bundle: .ui), connected: has.contains("email"),
                           canConnect: false, canDisconnect: false)]
        for (id, title, available) in [("google", "Google", googleAvailable), ("apple", "Apple", appleAvailable)] {
            let connected = has.contains(id)
            guard connected || available else { continue }
            rows.append(Method(id: id, title: title, connected: connected,
                               canConnect: !connected && available, canDisconnect: connected && canLeave))
        }
        return rows
    }

    /// Rule 7.4: the messages for the server's linking errors.
    static func message(forCode code: String?, provider title: String, fallback: String) -> String {
        switch code {
        case "identity_already_exists":
            String(localized: "This \(title) account is already linked to another Xpenzes account.", bundle: .ui)
        case "manual_linking_disabled":
            String(localized: "Connecting sign-in methods isn't available right now. Please try again later.", bundle: .ui)
        case "single_identity_not_deletable":
            String(localized: "You can't disconnect your only way to sign in.", bundle: .ui)
        default: fallback
        }
    }
}

/// The Apple sheet without `SignInWithAppleButton`, for "Connect" in Settings.
@MainActor
final class AppleIDAuthorizer: NSObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    private var continuation: CheckedContinuation<ASAuthorization?, Error>?

    /// Returns nil when the user cancels.
    func authorize(hashedNonce: String) async throws -> ASAuthorization? {
        let request = ASAuthorizationAppleIDProvider().createRequest()
        request.requestedScopes = []
        request.nonce = hashedNonce
        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            controller.performRequests()
        }
    }

    nonisolated func authorizationController(controller: ASAuthorizationController,
                                             didCompleteWithAuthorization authorization: ASAuthorization) {
        MainActor.assumeIsolated {
            continuation?.resume(returning: authorization)
            continuation = nil
        }
    }

    nonisolated func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        MainActor.assumeIsolated {
            if (error as? ASAuthorizationError)?.code == .canceled {
                continuation?.resume(returning: nil)
            } else {
                continuation?.resume(throwing: error)
            }
            continuation = nil
        }
    }

    nonisolated func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows).first { $0.isKeyWindow } ?? ASPresentationAnchor()
        }
    }
}

@Observable @MainActor
final class SignInMethodsModel {
    /// The provider being connected or disconnected.
    private(set) var busy: String?
    var error: String?

    private var auth: AuthClient { Backend.client.auth }
    @ObservationIgnored private let apple = AppleIDAuthorizer()

    func connect(_ method: SignInMethods.Method) async {
        guard busy == nil else { return }
        busy = method.id
        defer { busy = nil }
        let nonce = SocialAuth.makeNonce()
        do {
            switch method.id {
            case "google":
                guard let tokens = try await LiveGoogleSignInFlow().signIn(hashedNonce: SocialAuth.sha256(nonce)) else { return }
                try await auth.linkIdentityWithIdToken(credentials: OpenIDConnectCredentials(
                    provider: .google, idToken: tokens.idToken, accessToken: tokens.accessToken, nonce: nonce))
            case "apple":
                guard let authorization = try await apple.authorize(hashedNonce: SocialAuth.sha256(nonce)) else { return }
                guard let token = (authorization.credential as? ASAuthorizationAppleIDCredential)?.identityToken
                    .flatMap({ String(data: $0, encoding: .utf8) }) else {
                    error = String(localized: "Apple sign-in failed. Please try again.", bundle: .ui)
                    return
                }
                try await auth.linkIdentityWithIdToken(credentials: OpenIDConnectCredentials(
                    provider: .apple, idToken: token, nonce: nonce))
            default: return
            }
        } catch {
            self.error = message(error, title: method.title,
                                 sheetFailure: String(localized: "\(method.title) sign-in failed. Please try again.", bundle: .ui))
        }
    }

    func disconnect(_ method: SignInMethods.Method) async {
        guard busy == nil else { return }
        busy = method.id
        defer { busy = nil }
        do {
            guard let identity = try await auth.userIdentities().first(where: { $0.provider == method.id }) else { return }
            try await auth.unlinkIdentity(identity)
            // The session's user still lists the old identity until it's refreshed.
            _ = try await auth.refreshSession()
        } catch {
            self.error = message(error, title: method.title, sheetFailure: nil)
        }
    }

    private func message(_ error: Error, title: String, sheetFailure: String?) -> String {
        if case let AuthError.api(_, code, _, _) = error {
            return SignInMethods.message(forCode: code.rawValue, provider: title,
                                         fallback: AuthAPIError.from(error).userMessage)
        }
        if error is URLError { return AuthAPIError.network.userMessage }
        return sheetFailure ?? AuthAPIError.from(error).userMessage
    }
}
