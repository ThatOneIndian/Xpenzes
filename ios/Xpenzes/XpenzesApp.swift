import SwiftUI

@main
struct XpenzesApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
                .preferredColorScheme(.dark)
                .tint(Theme.Colors.accent)
                .onOpenURL { url in
                    // Auth callbacks (`auth/callback`) and invites (`join/<code>`) are routed by
                    // their feature slices. Until then, opening the app is all that happens.
                    print("Opened with URL: \(url.absoluteString)")
                }
        }
    }
}
