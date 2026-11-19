import Foundation
import Observation
import Supabase

/// App-wide auth state and the routing gate (specs/auth.md rules 1, 2, 6 and 9).
@Observable @MainActor
final class SessionStore {
    private(set) var userID: UUID?
    private(set) var email: String?
    private(set) var user: User?
    /// A message to show after the screen that caused it is gone (e.g. "Account Deleted").
    var notice: (title: String, message: String)?

    /// True when the account can sign in with email + password (not Google-only); legacy hasPasswordLogin.
    var hasPasswordLogin: Bool {
        guard let user else { return false }
        let providers = (user.appMetadata["providers"]?.arrayValue?.compactMap(\.stringValue))
            ?? [user.appMetadata["provider"]?.stringValue].compactMap { $0 }
        return providers.contains("email") || (user.identities ?? []).contains { $0.provider == "email" }
    }
    /// The Google / Apple account name, pre-filled on Create account.
    var suggestedName: String {
        let metadata = (user?.userMetadata ?? [:]).compactMapValues(\.stringValue)
        return SocialAuth.profileName(fromMetadata: metadata)
    }
    private(set) var profile: ProfileState = .unknown
    private(set) var recovery: RecoveryState = .none
    private(set) var initialized = false
    /// Set when "Send a new link" is tapped on the invalid-link screen; Sign in opens Forgot password.
    var wantsForgotPassword = false

    var route: AppRoute {
        #if DEBUG
        // UI tests that exercise signed-in screens without a backend account.
        if ProcessInfo.processInfo.arguments.contains("--ui-test-signed-in") { return .main }
        #endif
        return AuthGate.route(initialized: initialized, hasSession: userID != nil, profile: profile, recovery: recovery)
    }

    private let client: SupabaseClient
    private let defaults: UserDefaults
    static let recoveryPendingKey = "auth.recoveryPending"

    init(client: SupabaseClient = Backend.client, defaults: UserDefaults = .standard) {
        self.client = client
        self.defaults = defaults
    }

    /// Runs for the life of the app.
    func start() async {
        // Rule 9.5: the app was killed before a new password was set. Don't leave the user
        // signed in on a recovery session.
        if defaults.bool(forKey: Self.recoveryPendingKey) {
            defaults.removeObject(forKey: Self.recoveryPendingKey)
            try? await client.auth.signOut(scope: .local)
        }

        for await (event, session) in client.auth.authStateChanges {
            await apply(event: event, session: session)
        }
    }

    private func apply(event: AuthChangeEvent, session: Session?) async {
        let newUserID = session?.user.id
        let userChanged = newUserID != userID
        userID = newUserID
        email = session?.user.email
        user = session?.user
        if event == .initialSession { initialized = true }

        guard let newUserID else {
            profile = .unknown
            return
        }
        if userChanged || profile == .unknown {
            await checkProfile(for: newUserID)
        }
    }

    func checkProfile(for id: UUID? = nil) async {
        guard let id = id ?? userID else { return }
        struct Row: Decodable { let id: UUID }
        profile = .checking
        do {
            let rows: [Row] = try await client.from("profiles")
                .select("id").eq("id", value: id).limit(1)
                .execute().value
            guard userID == id else { return } // signed out meanwhile
            profile = rows.isEmpty ? .missing : .exists
        } catch {
            guard userID == id else { return }
            profile = .failed(AuthAPIError.from(error).userMessage)
        }
    }

    /// After the account is deleted on the server: clear the local session only.
    func signOutLocally() async {
        try? await client.auth.signOut(scope: .local)
        defaults.removeObject(forKey: Self.recoveryPendingKey)
        recovery = .none
    }

    func profileCreated() {
        profile = .exists
    }

    // MARK: Deep links

    func handle(url: URL) async {
        switch AuthLink.classify(url) {
        case .resetPassword:
            guard !AuthLink.hasError(url) else {
                recovery = .invalidLink
                return
            }
            // Enter recovery before the session arrives so the gate never flashes the tabs.
            recovery = .active
            defaults.set(true, forKey: Self.recoveryPendingKey)
            do {
                try await client.auth.session(from: url)
            } catch {
                // Expired, already used, or opened on a different device (no PKCE verifier here).
                defaults.removeObject(forKey: Self.recoveryPendingKey)
                recovery = .invalidLink
            }
        case .callback:
            try? await client.auth.session(from: url)
        case .other:
            break
        }
    }

    func passwordUpdated() {
        defaults.removeObject(forKey: Self.recoveryPendingKey)
        recovery = .none
    }

    /// "Send a new link" on the invalid-link screen.
    func requestNewResetLink() {
        recovery = .none
        wantsForgotPassword = true
    }

    // MARK: Sign out (rule 6)

    func signOut() async {
        // TODO(notifications slice): unregister this device's push token first.
        do {
            try await client.auth.signOut()
        } catch {
            // Offline or server error: still clear the session on this device.
            try? await client.auth.signOut(scope: .local)
        }
        defaults.removeObject(forKey: Self.recoveryPendingKey)
        recovery = .none
    }
}
