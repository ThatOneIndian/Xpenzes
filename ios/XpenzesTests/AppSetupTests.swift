import CoreText
import Foundation
import Testing
import UIKit
@testable import Xpenzes

@Suite("App setup")
struct AppSetupTests {
    @Test("identity matches the shipped app")
    func identity() {
        #expect(Bundle.main.bundleIdentifier == "com.hoshizora.xpenzes.app")
        let urlTypes = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]]
        let schemes = urlTypes?.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        // The app's own scheme, plus the reversed iOS client ID the Google sign-in sheet returns to.
        #expect(schemes == ["hoshizora-xpenzes", "com.googleusercontent.apps.73670165122-mr1gjm1r6q9h3eujm172tqkv7b2ir25n"])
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

    @Test("subtitle font is slanted (Outfit has no italic)")
    func obliqueBodyFont() throws {
        let font = try #require(Theme.obliqueUIFont(16, .light))
        let matrix = CTFontGetMatrix(font as CTFont)
        #expect(font.fontName == "Outfit-Light", "name: \(font.fontName)")
        #expect(matrix.c > 0, "matrix: \(matrix), descriptor: \(font.fontDescriptor.matrix)")
    }
}
