import Foundation
import Observation
import Supabase
import UIKit
import UserNotifications

/// Native push on iOS (specs/notifications.md P1-P5).
/// - P1: asks for permission once, after full sign-in.
/// - P2: saves the APNs token with `register_push_token` on every signed-in launch and whenever
///   iOS hands over a token.
/// - P3: `unregister()` deletes this device's token before sign-out.
/// - P5: a tapped push becomes `pendingRoute`, which AppRootView hands to the router once the
///   main tabs are showing (also after a cold start).
@Observable @MainActor
final class PushManager {
    static let shared = PushManager()

    /// The route of the last tapped push, waiting for the main tabs.
    var pendingRoute: PushRoute?

    @ObservationIgnored private var token: String?
    @ObservationIgnored private var userID: UUID?
    @ObservationIgnored private var registeredFor: (token: String, user: UUID)?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let save: @Sendable (String, String) async throws -> Void
    @ObservationIgnored private let remove: @Sendable (String) async throws -> Void
    static let askedKey = "push.permissionAsked"

    init(
        defaults: UserDefaults = .standard,
        save: @escaping @Sendable (String, String) async throws -> Void = { token, env in
            try await Backend.client.rpc("register_push_token", params: [
                "p_token": token, "p_platform": "ios", "p_apns_env": env,
            ]).execute()
        },
        remove: @escaping @Sendable (String) async throws -> Void = { token in
            try await Backend.client.rpc("unregister_push_token", params: ["p_token": token]).execute()
        }
    ) {
        self.defaults = defaults
        self.save = save
        self.remove = remove
    }

    // MARK: Signed in / out

    /// The user reached the main tabs (P1, P2).
    func signedIn(userID: UUID) async {
        await setUser(userID)
        #if DEBUG
        // UI tests run without a backend account; never show the system prompt there.
        if ProcessInfo.processInfo.arguments.contains("--ui-test-signed-in") { return }
        #endif
        let center = UNUserNotificationCenter.current()
        var status = await center.notificationSettings().authorizationStatus
        if status == .notDetermined, !defaults.bool(forKey: Self.askedKey) {
            defaults.set(true, forKey: Self.askedKey)
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
            status = await center.notificationSettings().authorizationStatus
        }
        guard status == .authorized || status == .provisional || status == .ephemeral else { return }
        UIApplication.shared.registerForRemoteNotifications()
    }

    /// Records the signed-in user and saves a token iOS already gave us. Tests call this directly,
    /// since signedIn() also shows the system prompt.
    func setUser(_ id: UUID) async {
        userID = id
        await saveIfNeeded()
    }

    /// The main tabs went away (signed out, account deleted).
    func signedOut() {
        userID = nil
        registeredFor = nil
    }

    /// P3: call before ending the session, while the request is still authorized.
    func unregister() async {
        guard let token else { return }
        try? await remove(token)
        registeredFor = nil
    }

    // MARK: From the app delegate

    func didRegister(deviceToken: Data) async {
        token = PushToken.hex(deviceToken)
        await saveIfNeeded()
    }

    func didTap(_ route: PushRoute) {
        pendingRoute = route
    }

    /// Hands the waiting route to the caller once.
    func takePendingRoute() -> PushRoute? {
        defer { pendingRoute = nil }
        return pendingRoute
    }

    private func saveIfNeeded() async {
        guard let token, let userID else { return }
        if let r = registeredFor, r.token == token, r.user == userID { return }
        do {
            try await save(token, PushEnvironment.current)
            if self.userID == userID { registeredFor = (token, userID) }
        } catch {
            // Try again on the next launch or token callback.
        }
    }
}

/// Receives the APNs token and notification callbacks (P2, P4, P5).
final class PushAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { @MainActor in await PushManager.shared.didRegister(deviceToken: deviceToken) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // No push on this device (e.g. missing entitlement); the in-app list still works.
    }

    /// P4: show the banner while the app is open.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    /// P5: tapped.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let route = PushRoute.from(userInfo: response.notification.request.content.userInfo)
        Task { @MainActor in PushManager.shared.didTap(route) }
        completionHandler()
    }
}
