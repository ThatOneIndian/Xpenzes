import AuthenticationServices
import CryptoKit
import Foundation
import GoogleSignIn
import UIKit

/// Third-party sign-in providers (specs/auth.md rule 4).
enum SocialProvider: String, Sendable {
    case google, apple
}

/// Pure helpers for the native Google / Apple flows.
enum SocialAuth {
    /// A random nonce. The provider gets its SHA-256 (it embeds that in the ID token); Supabase
    /// gets the raw value and checks that the hashes match, so a stolen token can't be replayed.
    static func makeNonce(length: Int = 32) -> String {
        let charset = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._")
        var generator = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in charset.randomElement(using: &generator)! })
    }

    static func sha256(_ input: String) -> String {
        SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Apple only sends the user's name on the very first authorization.
    static func fullName(from components: PersonNameComponents?) -> String? {
        guard let components else { return nil }
        let name = PersonNameComponentsFormatter.localizedString(from: components, style: .default)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// The name to pre-fill on Create account, from the provider's user metadata.
    static func profileName(fromMetadata metadata: [String: String]) -> String {
        for key in ["full_name", "name"] {
            if let value = metadata[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value
            }
        }
        return ""
    }

    /// Sign in with Apple needs the capability on the App ID, so the button stays hidden until
    /// `APPLE_SIGN_IN_ENABLED = YES` in Config/Base.xcconfig.
    static var appleSignInEnabled: Bool {
        (Bundle.main.object(forInfoDictionaryKey: "AppleSignInEnabled") as? String)?.uppercased() == "YES"
    }

    /// Needs a client ID, and `GOOGLE_SIGN_IN_ENABLED` not set to NO (Config/Base.xcconfig).
    static var googleSignInConfigured: Bool {
        let info = Bundle.main.infoDictionary ?? [:]
        let enabled = (info["GoogleSignInEnabled"] as? String)?.uppercased() != "NO"
        let id = info["GIDClientID"] as? String ?? ""
        return enabled && id.hasSuffix(".apps.googleusercontent.com")
    }
}

struct GoogleTokens: Sendable {
    let idToken: String
    let accessToken: String
}

/// The Google SDK sheet. A protocol so `SignInModel` can be tested without it.
@MainActor
protocol GoogleSignInFlow {
    /// Returns nil when the user cancels.
    func signIn(hashedNonce: String) async throws -> GoogleTokens?
}

struct LiveGoogleSignInFlow: GoogleSignInFlow {
    enum Failure: Error { case noPresenter, noIDToken }

    func signIn(hashedNonce: String) async throws -> GoogleTokens? {
        guard let presenter = Self.topViewController() else { throw Failure.noPresenter }
        do {
            let result = try await GIDSignIn.sharedInstance.signIn(
                withPresenting: presenter, hint: nil, additionalScopes: nil, nonce: hashedNonce
            )
            guard let idToken = result.user.idToken?.tokenString else { throw Failure.noIDToken }
            return GoogleTokens(idToken: idToken, accessToken: result.user.accessToken.tokenString)
        } catch let error as GIDSignInError where error.code == .canceled {
            return nil
        }
    }

    private static func topViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        var top = scene?.keyWindow?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
}
