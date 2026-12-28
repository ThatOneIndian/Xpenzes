import Foundation

/// Where the app should be, given the auth state (specs/auth.md, rule 2 and rule 9.5).
enum AppRoute: Equatable {
    case loading
    case signIn
    case createProfile
    case setNewPassword
    case resetLinkInvalid
    case profileError(String)
    /// The terms of use to agree to before the tabs (specs/chat-safety.md rule 16).
    case terms
    case main
}

enum ProfileState: Equatable {
    case unknown
    case checking
    case exists
    case missing
    case failed(String)
}

enum RecoveryState: Equatable {
    /// Normal operation.
    case none
    /// Opened a valid reset link; the user must set a new password before going anywhere else.
    case active
    /// Opened an expired, used or other-device reset link.
    case invalidLink
}

enum AuthGate {
    static func route(
        initialized: Bool,
        hasSession: Bool,
        profile: ProfileState,
        recovery: RecoveryState,
        terms: TermsState = .accepted
    ) -> AppRoute {
        guard initialized else { return .loading }
        if recovery == .invalidLink { return .resetLinkInvalid }
        guard hasSession else { return .signIn }
        if recovery == .active { return .setNewPassword }
        switch profile {
        case .exists:
            switch terms {
            case .checking: return .loading
            case .needed: return .terms
            case .accepted: return .main
            }
        case .missing: return .createProfile
        case .failed(let message): return .profileError(message)
        case .unknown, .checking: return .loading
        }
    }

    /// Rule 1.1: an account whose profile was found on this device before opens at once, while the
    /// check runs.
    static func profileWhileChecking(known: Bool) -> ProfileState { known ? .exists : .checking }

    /// Rule 1.1: the tabs can open for the stored session's account before anything is requested. Only for an
    /// account whose profile was found here; `stored` is nil when nobody is signed in.
    static func opensAtOnce(stored: UUID?, known: String?) -> Bool { stored != nil && stored?.uuidString == known }

    /// Rule 1.1: a check that couldn't run doesn't lock a known account out.
    static func profileAfterFailedCheck(known: Bool, message: String) -> ProfileState {
        known ? .exists : .failed(message)
    }
}

/// Deep links the auth flow cares about.
enum AuthLink: Equatable {
    /// hoshizora-xpenzes://auth/reset?code=...
    case resetPassword
    /// hoshizora-xpenzes://auth/callback?code=... (OAuth / email confirmation)
    case callback
    case other

    static func classify(_ url: URL) -> AuthLink {
        guard url.scheme == AppConfig.urlScheme, url.host() == "auth" else { return .other }
        switch url.path() {
        case "/reset": return .resetPassword
        case "/callback": return .callback
        default: return .other
        }
    }

    /// Supabase redirects with `error`, `error_code` or `error_description` (in the query or the
    /// fragment) when a link is expired or already used.
    static func hasError(_ url: URL) -> Bool {
        let keys: Set<String> = ["error", "error_code", "error_description"]
        var items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let fragment = url.fragment() {
            items += URLComponents(string: "?" + fragment)?.queryItems ?? []
        }
        return items.contains { keys.contains($0.name) }
    }
}

enum AuthValidation {
    static func isValidEmail(_ email: String) -> Bool {
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        // Something@something.tld, no spaces. The server does the real check.
        return trimmed.wholeMatch(of: /[^\s@]+@[^\s@]+\.[^\s@]+/) != nil
    }

    /// Usernames are stored trimmed and lowercased (legacy behavior).
    static func normalizedUsername(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Rule 9.4: the reset code is 6-8 digits. Spaces and dashes (from copy/paste) are ignored.
    static func resetCode(_ raw: String) -> String? {
        let digits = raw.filter { !$0.isWhitespace && $0 != "-" }
        guard (6...8).contains(digits.count), digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return digits
    }

    static func newPasswordError(_ password: String, confirmation: String) -> String? {
        if password.isEmpty { return String(localized: "Enter a new password.", bundle: .ui) }
        if password != confirmation { return String(localized: "The passwords don't match.", bundle: .ui) }
        return nil
    }
}

/// "Resend" is disabled for 60 seconds after each send (rule 9.3).
enum ResendCooldown {
    static let seconds = 60

    static func secondsRemaining(lastSent: Date?, now: Date) -> Int {
        guard let lastSent else { return 0 }
        let elapsed = Int(now.timeIntervalSince(lastSent).rounded(.down))
        return max(0, seconds - elapsed)
    }
}
