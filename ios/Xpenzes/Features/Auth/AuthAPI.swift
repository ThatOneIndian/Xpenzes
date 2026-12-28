import Foundation
import Supabase

/// The auth and profile calls the auth screens make. A protocol so view models can be tested
/// with a fake; `LiveAuthAPI` talks to Supabase.
protocol AuthAPI: Sendable {
    func signIn(email: String, password: String) async throws
    /// Returns true if the user is signed in right away, false if they must confirm their email.
    func signUp(email: String, password: String) async throws -> Bool
    func sendPasswordReset(email: String) async throws
    /// Rule 9.4: the code from the reset email. Signs in on a recovery session.
    func verifyRecoveryCode(email: String, code: String) async throws
    /// Rule 4: exchanges a Google or Apple ID token for a Supabase session. `nonce` is the raw
    /// nonce whose SHA-256 was given to the provider.
    func signInWithIdToken(provider: SocialProvider, idToken: String, accessToken: String?, nonce: String?) async throws
    /// Saves the name Apple returns on the first sign-in only, for the Create account screen.
    func saveFullName(_ name: String) async throws
    func updatePassword(_ password: String) async throws
    func isUsernameTaken(_ username: String) async throws -> Bool
    func createProfile(userID: UUID, username: String, fullName: String) async throws
}

enum AuthAPIError: Error, Equatable {
    /// Too many requests (e.g. reset emails). Rule 9.2: shown as "Try again in a minute".
    case rateLimited
    /// No connection or the request didn't reach the server.
    case network
    /// `profiles.username` unique violation (another device took it between check and insert).
    case usernameTaken
    /// Anything else, with the server's message (rule 3: show the server's error text).
    case server(String)

    var userMessage: String {
        switch self {
        case .rateLimited: String(localized: "Too many attempts. Try again in a minute.", bundle: .ui)
        case .network: String(localized: "Couldn't reach the server. Check your connection and try again.", bundle: .ui)
        case .usernameTaken: String(localized: "This username has already been taken.", bundle: .ui)
        case .server(let message): message
        }
    }

    static func from(_ error: Error) -> AuthAPIError {
        if let error = error as? AuthAPIError { return error }
        if error is URLError { return .network }
        if let error = error as? AuthError {
            switch error {
            case .api(let message, let code, _, let response):
                if code == .overEmailSendRateLimit || code == .overRequestRateLimit || response.statusCode == 429 {
                    return .rateLimited
                }
                return .server(message)
            case .weakPassword(let message, _):
                return .server(message)
            default:
                return .server(error.message)
            }
        }
        if let error = error as? PostgrestError {
            if error.code == "23505" { return .usernameTaken }
            return .server(SafetyError(error)?.message ?? error.message)
        }
        return .server(error.localizedDescription)
    }
}

struct LiveAuthAPI: AuthAPI {
    private var auth: AuthClient { Backend.client.auth }

    func signIn(email: String, password: String) async throws {
        do { _ = try await auth.signIn(email: email, password: password) } catch { throw AuthAPIError.from(error) }
    }

    func signUp(email: String, password: String) async throws -> Bool {
        do {
            let response = try await auth.signUp(email: email, password: password, redirectTo: AppConfig.authCallbackURL)
            if case .session = response { return true }
            return false
        } catch {
            throw AuthAPIError.from(error)
        }
    }

    func sendPasswordReset(email: String) async throws {
        do { try await auth.resetPasswordForEmail(email, redirectTo: AppConfig.passwordResetURL) } catch { throw AuthAPIError.from(error) }
    }

    func verifyRecoveryCode(email: String, code: String) async throws {
        do { try await auth.verifyOTP(email: email, token: code, type: .recovery) } catch { throw AuthAPIError.from(error) }
    }

    func signInWithIdToken(provider: SocialProvider, idToken: String, accessToken: String?, nonce: String?) async throws {
        let supabaseProvider: OpenIDConnectCredentials.Provider = switch provider {
        case .google: .google
        case .apple: .apple
        }
        do {
            _ = try await auth.signInWithIdToken(credentials: OpenIDConnectCredentials(
                provider: supabaseProvider, idToken: idToken, accessToken: accessToken, nonce: nonce
            ))
        } catch {
            throw AuthAPIError.from(error)
        }
    }

    func saveFullName(_ name: String) async throws {
        do {
            _ = try await auth.update(user: UserAttributes(data: ["full_name": .string(name)]))
        } catch {
            throw AuthAPIError.from(error)
        }
    }

    func updatePassword(_ password: String) async throws {
        do { _ = try await auth.update(user: UserAttributes(password: password)) } catch { throw AuthAPIError.from(error) }
    }

    func isUsernameTaken(_ username: String) async throws -> Bool {
        struct Row: Decodable { let id: UUID }
        do {
            let rows: [Row] = try await Backend.client.from("profiles")
                .select("id").eq("username", value: username).limit(1)
                .execute().value
            return !rows.isEmpty
        } catch {
            throw AuthAPIError.from(error)
        }
    }

    func createProfile(userID: UUID, username: String, fullName: String) async throws {
        struct NewProfile: Encodable {
            let id: UUID
            let username: String
            let full_name: String
        }
        do {
            try await Backend.client.from("profiles")
                .insert(NewProfile(id: userID, username: username, full_name: fullName))
                .execute()
        } catch {
            throw AuthAPIError.from(error)
        }
    }
}
