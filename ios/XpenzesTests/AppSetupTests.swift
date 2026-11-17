import Foundation
import Testing
import UIKit
@testable import Xpenzes

@Suite("App setup")
struct AppSetupTests {
    @Test("identity matches the shipped app")
    func identity() {
        #expect(Bundle.main.bundleIdentifier == "com.hoshizora.xpenzes")
        let urlTypes = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]]
        let schemes = urlTypes?.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        #expect(schemes == ["hoshizora-xpenzes"])
        #expect(AppConfig.authCallbackURL.absoluteString == "hoshizora-xpenzes://auth/callback")
    }

    @Test("Supabase client is configured from Secrets.xcconfig")
    func supabaseClient() {
        #expect(AppConfig.supabaseURL.scheme == "https")
        #expect(!AppConfig.supabasePublishableKey.isEmpty)
        _ = Backend.client
    }

    @Test("bundled fonts are registered", arguments: Theme.BodyWeight.allCases.map(\.rawValue)
        + Theme.DisplayWeight.allCases.map(\.rawValue))
    func fontRegistered(postScriptName: String) {
        #expect(UIFont(name: postScriptName, size: 12) != nil)
    }
}
