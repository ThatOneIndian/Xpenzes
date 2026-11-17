import SwiftUI

enum AppTab: String, CaseIterable, Identifiable {
    case home, groups, notifications, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: "Home"
        case .groups: "Groups"
        case .notifications: "Notifications"
        case .settings: "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .home: "house"
        case .groups: "person.3"
        case .notifications: "bell"
        case .settings: "gearshape"
        }
    }

    /// Same identifiers on Android (`Modifier.testTag`).
    var accessibilityID: String { "tab_\(rawValue)" }
}

struct RootView: View {
    @Environment(AppRouter.self) private var router
    @Environment(NotificationBadge.self) private var badge

    var body: some View {
        @Bindable var router = router
        TabView(selection: $router.selectedTab) {
            ForEach(AppTab.allCases) { tab in
                Tab(tab.title, systemImage: tab.systemImage, value: tab) {
                    screen(for: tab)
                        .badge(tab == .notifications ? badge.unread : 0)
                        // Inside a tab so it can find the UITabBarController above it.
                        .background(TabBarAccessibilityIDs(ids: AppTab.allCases.map(\.accessibilityID)))
                }
            }
        }
    }
}

extension RootView {
    @ViewBuilder func screen(for tab: AppTab) -> some View {
        switch tab {
        case .home: HomeView()
        case .groups: GroupsView()
        case .notifications: NotificationsView()
        default: PlaceholderScreen(tab: tab)
        }
    }
}

/// Stand-in until each tab's feature slice lands.
private struct PlaceholderScreen: View {
    @Environment(SessionStore.self) private var session
    let tab: AppTab

    var body: some View {
        ZStack {
            Theme.Colors.background.ignoresSafeArea()
            VStack(spacing: 8) {
                Text(tab.title)
                    .font(Theme.display(Theme.FontSize.display, .semibold))
                    .foregroundStyle(Theme.Colors.text)
                Text("Coming soon")
                    .font(Theme.body(Theme.FontSize.body))
                    .foregroundStyle(Theme.Colors.textMuted)
                if tab == .settings {
                    // Temporary until the account slice builds Settings.
                    LinkButton(title: "Sign out", id: "sign_out_button") {
                        Task { await session.signOut() }
                    }
                    .padding(.top, 24)
                }
            }
        }
        .screenIdentifier("\(tab.rawValue)_screen")
    }
}

#Preview {
    RootView()
        .environment(SessionStore())
        .environment(PrefsStore())
        .environment(AppRouter())
        .environment(NotificationBadge())
        .preferredColorScheme(.dark)
}
