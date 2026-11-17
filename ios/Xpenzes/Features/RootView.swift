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
    @State private var selection: AppTab = .home

    var body: some View {
        TabView(selection: $selection) {
            ForEach(AppTab.allCases) { tab in
                Tab(tab.title, systemImage: tab.systemImage, value: tab) {
                    PlaceholderScreen(tab: tab)
                        // Inside a tab so it can find the UITabBarController above it.
                        .background(TabBarAccessibilityIDs(ids: AppTab.allCases.map(\.accessibilityID)))
                }
            }
        }
    }
}

/// Stand-in until each tab's feature slice lands.
private struct PlaceholderScreen: View {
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
            }
        }
        .accessibilityIdentifier("\(tab.rawValue)_screen")
    }
}

#Preview {
    RootView().preferredColorScheme(.dark)
}
