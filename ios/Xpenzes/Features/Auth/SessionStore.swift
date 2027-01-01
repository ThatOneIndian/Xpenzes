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
    var hasPasswordLogin: Bool { hasLogin("email") }
    var hasAppleLogin: Bool { hasLogin("apple") }

    private func hasLogin(_ provider: String) -> Bool {
        guard let user else { return false }
        let providers = (user.appMetadata["providers"]?.arrayValue?.compactMap(\.stringValue))
            ?? [user.appMetadata["provider"]?.stringValue].compactMap { $0 }
        return providers.contains(provider) || (user.identities ?? []).contains { $0.provider == provider }
    }
    /// The Google / Apple account name, pre-filled on Create account.
    var suggestedName: String {
        let metadata = (user?.userMetadata ?? [:]).compactMapValues(\.stringValue)
        return SocialAuth.profileName(fromMetadata: metadata)
    }
    private(set) var profile: ProfileState = .unknown
    private(set) var recovery: RecoveryState = .none
    private(set) var terms: TermsState = .checking
    private(set) var initialized = false
    /// Set when "Send a new link" is tapped on the invalid-link screen; Sign in opens Forgot password.
    var wantsForgotPassword = false

    var route: AppRoute {
        #if DEBUG
        // UI tests that exercise signed-in screens without a backend account.
        if ProcessInfo.processInfo.arguments.contains("--ui-test-signed-in") { return .main }
        #endif
        return AuthGate.route(initialized: initialized, hasSession: userID != nil, profile: profile, recovery: recovery, terms: terms)
    }

    private let client: SupabaseClient
    private let defaults: UserDefaults
    private let termsGate: TermsGate
    static let recoveryPendingKey = "auth.recoveryPending"
    /// The last account whose profile was found (rule 1.1).
    static let knownProfileKey = "auth.knownProfile"

    init(client: SupabaseClient = Backend.client, defaults: UserDefaults = .standard) {
        self.client = client
        self.defaults = defaults
        termsGate = TermsGate(defaults: defaults)
        openFromStorage()
    }

    /// The profile check has run (or is running) for the current account.
    @ObservationIgnored private var profileChecked = false

    /// Rule 1.1: the account this device knows opens on the first frame, from the stored session. `start()`
    /// then gets the same session and checks the profile behind the tabs. Not after a password reset was
    /// interrupted (rule 9.5): `start()` signs that session out first.
    private func openFromStorage() {
        guard !defaults.bool(forKey: Self.recoveryPendingKey), let stored = client.auth.currentSession?.user,
              AuthGate.opensAtOnce(stored: stored.id, known: defaults.string(forKey: Self.knownProfileKey)) else { return }
        (userID, email, user) = (stored.id, stored.email, stored)
        profile = .exists
        checkTerms()
        initialized = true
    }

    @ObservationIgnored private var startupCleanup: Task<Void, Never>?

    /// Rule 9.5: the app was killed before a new password was set, so don't leave the user signed
    /// in on a recovery session. Runs once. `start()` and deep links both wait for it: a reset
    /// link that cold-starts the app must not be signed out by this cleanup (rule 9.10).
    private func finishStartupCleanup() async {
        if startupCleanup == nil {
            startupCleanup = Task {
                if defaults.bool(forKey: Self.recoveryPendingKey) {
                    defaults.removeObject(forKey: Self.recoveryPendingKey)
                    try? await client.auth.signOut(scope: .local)
                }
            }
        }
        await startupCleanup?.value
    }

    /// Runs for the life of the app.
    func start() async {
        await finishStartupCleanup()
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
        if userChanged { checkTerms() }
        if event == .initialSession { initialized = true }

        guard let newUserID else {
            BalanceWidgetUpdater.shared.clear() // specs/balance-widget.md rule 5
            SavedScreens.shared.clear() // specs/saved-data.md rule 5
            profile = .unknown
            profileChecked = false
            return
        }
        if userChanged || !profileChecked || profile == .unknown {
            await checkProfile(for: newUserID)
        }
    }

    func checkProfile(for id: UUID? = nil) async {
        guard let id = id ?? userID else { return }
        profileChecked = true
        struct Row: Decodable { let id: UUID }
        let known = defaults.string(forKey: Self.knownProfileKey) == id.uuidString
        profile = AuthGate.profileWhileChecking(known: known)
        do {
            let rows: [Row] = try await client.from("profiles")
                .select("id").eq("id", value: id).limit(1)
                .execute().value
            guard userID == id else { return } // signed out meanwhile
            rememberProfile(rows.isEmpty ? nil : id)
            profile = rows.isEmpty ? .missing : .exists
        } catch {
            guard userID == id else { return }
            profile = AuthGate.profileAfterFailedCheck(known: known, message: AuthAPIError.from(error).userMessage)
        }
    }

    /// specs/chat-safety.md rules 16-18. Beside the profile check, so it adds no wait of its own.
    private func checkTerms() {
        guard let id = userID else { terms = .checking; return }
        if termsGate.isKnown(id) { terms = .accepted; return }
        terms = .checking
        Task {
            let state = await termsGate.check(id)
            if userID == id { terms = state }
        }
    }

    /// False when it couldn't be saved.
    func acceptTerms() async -> Bool {
        guard let id = userID else { return false }
        do { try await termsGate.accept(id) } catch { return false }
        if userID == id { terms = .accepted }
        return true
    }

    private func rememberProfile(_ id: UUID?) {
        if let id { defaults.set(id.uuidString, forKey: Self.knownProfileKey) }
        else { defaults.removeObject(forKey: Self.knownProfileKey) }
    }

    /// After the account is deleted on the server: clear the local session only.
    func signOutLocally() async {
        PushManager.shared.pendingRoute = nil // a tapped push must not carry over to the next user
        try? await client.auth.signOut(scope: .local)
        defaults.removeObject(forKey: Self.recoveryPendingKey)
        recovery = .none
    }

    func profileCreated() {
        rememberProfile(userID)
        profile = .exists
    }

    // MARK: Deep links

    func handle(url: URL) async {
        await finishStartupCleanup()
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

    /// Rule 9.4 (code): enter recovery before verifying, so the tabs never flash when the
    /// session arrives.
    func beginCodeRecovery() {
        recovery = .active
        defaults.set(true, forKey: Self.recoveryPendingKey)
    }

    /// The code was rejected: leave recovery again.
    func cancelCodeRecovery() {
        defaults.removeObject(forKey: Self.recoveryPendingKey)
        recovery = .none
    }

    /// "Send a new link" on the invalid-link screen. Rule 9.7: when still signed in (an old link
    /// opened from inside the app's session), there's no Sign in screen to open Forgot password on.
    func requestNewResetLink() {
        recovery = .none
        if userID != nil {
            notice = (String(localized: "You're signed in", bundle: .ui),
                      String(localized: "To change your password, go to Settings \u{2192} Change password. To reset it instead, sign out first.", bundle: .ui))
        } else {
            wantsForgotPassword = true
        }
    }

    // MARK: Sign out (rule 6)

    func signOut() async {
        // notifications.md P3: delete this device's push token while still signed in.
        await PushManager.shared.unregister()
        PushManager.shared.pendingRoute = nil // a tapped push must not carry over to the next user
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
