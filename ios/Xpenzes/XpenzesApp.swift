import SwiftUI

@main
struct XpenzesApp: App {
    @State private var session = SessionStore()

    var body: some Scene {
        WindowGroup {
            AppRootView()
                .environment(session)
                .preferredColorScheme(.dark)
                .tint(Theme.Colors.accent)
                .task { await session.start() }
                .onOpenURL { url in
                    // Auth links (auth/reset, auth/callback) are handled here. Invites
                    // (join/<code>) are routed by the groups slice.
                    Task { await session.handle(url: url) }
                }
        }
    }
}

/// The routing gate from specs/auth.md rule 2.
struct AppRootView: View {
    @Environment(SessionStore.self) private var session

    var body: some View {
        Group {
            switch session.route {
            case .loading: LoadingView()
            case .signIn: SignInView()
            case .createProfile:
                if let id = session.userID { CreateProfileView(userID: id) } else { LoadingView() }
            case .setNewPassword: SetNewPasswordView()
            case .resetLinkInvalid: ResetLinkInvalidView()
            case .profileError(let message): ProfileErrorView(message: message)
            case .main: RootView()
            }
        }
        .animation(.default, value: session.route)
    }
}
