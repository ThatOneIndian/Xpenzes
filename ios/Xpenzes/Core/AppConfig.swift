import Foundation

/// Build-time configuration. Values flow Secrets.xcconfig -> Info.plist -> here.
enum AppConfig {
    static let urlScheme = "hoshizora-xpenzes"
    /// Shared invite links live here (specs/invite-links.md). The app opens them through the
    /// associated domain in Config/Xpenzes.entitlements; the website serves the fallback page.
    static let inviteBaseURL = "https://hoshizora.app/xpenzes"
    static let authCallbackURL = URL(string: "\(urlScheme)://auth/callback")!
    /// Linked from Settings and the sign-in screen (specs/account.md rule 9).
    static let privacyPolicyURL = URL(string: "https://xpenzes.hoshizora.app/privacy.html")!
    /// specs/chat-safety.md, Terms.
    static let termsURL = URL(string: "https://xpenzes.hoshizora.app/terms.html")!
    static let passwordResetURL = URL(string: "\(urlScheme)://auth/reset")!

    static var supabaseURL: URL {
        guard let url = URL(string: value(for: "SupabaseURL")), url.host() != nil else {
            fatalError("SupabaseURL is not a valid URL. Check ios/Secrets.xcconfig.")
        }
        return url
    }

    static var supabasePublishableKey: String {
        value(for: "SupabasePublishableKey")
    }

    private static func value(for key: String) -> String {
        let raw = Bundle.main.object(forInfoDictionaryKey: key) as? String ?? ""
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            fatalError(
                "\(key) is missing. Copy ios/Secrets.example.xcconfig to ios/Secrets.xcconfig and fill it in."
            )
        }
        return trimmed
    }
}
