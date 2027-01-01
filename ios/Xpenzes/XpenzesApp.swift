import GoogleSignIn
import SwiftUI

@main
struct XpenzesApp: App {
    @UIApplicationDelegateAdaptor(PushAppDelegate.self) private var pushDelegate
    @State private var push = PushManager.shared
    @State private var session = SessionStore()
    @State private var prefs = PrefsStore()
    @State private var router = AppRouter()
    @State private var badge = NotificationBadge()
    @State private var chatUnread = ChatUnreadStore()
    @State private var language = LanguageStore.shared
    @State private var appearance = AppearanceStore.shared

    var body: some Scene {
        WindowGroup {
            AppRootView()
                .environment(session)
                .environment(prefs)
                .environment(router)
                .environment(badge)
                .environment(chatUnread)
                .environment(language)
                .environment(push)
                .environment(appearance)
                .background(WindowAppearance(style: appearance.choice.interfaceStyle))
                .tint(Theme.Colors.accent)
                .task { await session.start() }
                .onOpenURL { url in
                    // The Google sheet's redirect (com.googleusercontent.apps...:/oauth...).
                    if GIDSignIn.sharedInstance.handle(url) { return }
                    // A tap on the balance widget (specs/balance-widget.md rule 8).
                    if url == BalanceWidgetStore.homeURL {
                        if session.route == .main { router.selectedTab = .home }
                        return
                    }
                    if let code = Invite.code(from: url.absoluteString) {
                        // Signed in: open Join now. Otherwise remember it for after sign-in (auth rule 7).
                        router.handleInvite(code: code, signedIn: session.route == .main)
                    } else {
                        // Auth links: auth/reset, auth/callback.
                        Task { await session.handle(url: url) }
                    }
                }
        }
        // specs/balance-widget.md rule 3.3.
        .backgroundTask(.appRefresh(BalanceWidgetUpdater.refreshTaskID)) {
            await BalanceWidgetUpdater.shared.backgroundRefresh()
        }
    }
}

/// The routing gate from specs/auth.md rule 2.
struct AppRootView: View {
    @Environment(SessionStore.self) private var session
    @Environment(PrefsStore.self) private var prefs
    @Environment(AppRouter.self) private var router
    @Environment(NotificationBadge.self) private var badge
    @Environment(ChatUnreadStore.self) private var chatUnread
    @Environment(LanguageStore.self) private var language
    @Environment(PushManager.self) private var push
    @Environment(\.scenePhase) private var scenePhase
    @State private var localeSync = LocaleSync()

    var body: some View {
        Group {
            switch session.route {
            case .loading: LoadingView()
            case .signIn: SignInView()
            case .createProfile:
                if let id = session.userID { CreateProfileView(userID: id, suggestedName: session.suggestedName) } else { LoadingView() }
            case .setNewPassword: SetNewPasswordView()
            case .resetLinkInvalid: ResetLinkInvalidView()
            case .profileError(let message): ProfileErrorView(message: message)
            case .terms: TermsView()
            // One tab tree per account: signing in as someone else starts every tab fresh, so no
            // screen can keep (or finish loading) the previous account's data (auth rule 6).
            case .main: RootView().id(session.userID)
            }
        }
        // specs/localization.md rule 3: a language change rebuilds the screens in the new language.
        // Strings come from the chosen .lproj (LanguageStore); the locale drives dates and glyphs.
        .environment(\.locale, language.locale)
        .id(language.effective)
        .animation(.default, value: session.route)
        // notifications.md P5: a push tapped while the tabs are showing.
        .onChange(of: push.pendingRoute) { _, route in
            guard route != nil, session.route == .main, session.userID != nil,
                  let route = push.takePendingRoute() else { return }
            open(route)
        }
        // specs/balance-widget.md rules 3.2 and 7.
        .onChange(of: scenePhase) { _, phase in
            guard phase == .background, session.route == .main, session.userID != nil else { return }
            Task { await BalanceWidgetUpdater.shared.appDidEnterBackground() }
        }
        .onChange(of: language.effective, initial: true) { _, effective in
            BalanceWidgetUpdater.shared.setLanguage(effective)
        }
        .alert(session.notice?.title ?? "", isPresented: .constant(session.notice != nil)) {
            Button("OK") { session.notice = nil }
        } message: { Text(session.notice?.message ?? "") }
        // specs/localization.md rule 14: save the effective language on the profile after sign-in, on a
        // restored session and on every language change (fire and forget; never blocks the UI). Keyed
        // on (user, language), so a change cancels only this waiting task; LocaleSync serializes the
        // saves, so the newest one still runs. Signed out (or the fake UI-test session, no user) resets.
        .task(id: LocaleSync.key(isMain: session.route == .main, user: session.userID, language: language.effective)) {
            await localeSync.apply(LocaleSync.key(isMain: session.route == .main, user: session.userID, language: language.effective))
        }
        // specs/chat-safety.md rule 2.
        .task(id: session.route == .main ? session.userID : nil) {
            await BlockStore.shared.start(userID: session.route == .main ? session.userID : nil)
        }
        // Rule 8: once fully signed in, load the home currency and today's rates.
        .task(id: session.route == .main ? session.userID : nil) {
            guard session.route == .main, let id = session.userID else {
                push.signedOut()
                router.resetForSignedOut()
                await badge.stop()
                await chatUnread.stop()
                return
            }
            router.openPendingInviteIfAny()
            if let route = push.takePendingRoute() { open(route) }
            Task { await push.signedIn(userID: id) }
            // First: Home's totals are shown in the home currency.
            async let preferences: Void = loadPrefs(for: id)
            await badge.start(userID: id)
            await chatUnread.start(userID: id)
            await preferences
        }
    }

    private func loadPrefs(for id: UUID) async {
        if prefs.loadedFor != id { await prefs.load(userID: id) }
    }

    /// notifications.md P13: a comment push reads its notification row before navigating. The
    /// user may sign out or switch accounts while that read is in flight: then it's dropped.
    private func open(_ route: PushRoute) {
        guard case .comment = route else { router.open(route); return }
        let user = session.userID
        Task {
            let resolved = await route.resolved { try await NotificationsAPI.commentTarget(notificationID: $0) }
            guard session.route == .main, session.userID == user else { return }
            router.open(resolved)
        }
    }
}
