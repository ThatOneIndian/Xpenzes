import SwiftUI

enum AppTab: String, CaseIterable, Identifiable {
    case home, groups, notifications, settings

    var id: String { rawValue }

    var title: LocalizedStringKey {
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
                        // Inside a tab so it can find the UITabBarController above it.
                        .background(TabBarAccessibilityIDs(ids: AppTab.allCases.map(\.accessibilityID)))
                }
                // On the Tab itself: a .badge on the tab's content is ignored by the Tab API.
                .badge(tab == .notifications ? badge.unread : 0)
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
        case .settings: SettingsView()
        }
    }
}

#Preview {
    RootView()
        .environment(SessionStore())
        .environment(PrefsStore())
        .environment(AppRouter())
        .environment(NotificationBadge())
        .environment(ChatUnreadStore())
        .environment(LanguageStore.shared)
        .environment(AppearanceStore.shared)
}
