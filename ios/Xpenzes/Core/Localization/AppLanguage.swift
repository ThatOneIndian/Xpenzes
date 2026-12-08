import Foundation
import ObjectiveC
import Observation
import SwiftUI

/// The languages the app ships (specs/localization.md). `system` follows the phone.
enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system
    case en
    case ja
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"

    var id: String { rawValue }

    /// Shipped localizations, in picker order.
    static let shipped: [AppLanguage] = [.en, .ja, .zhHans, .zhHant]

    /// Each language in its own language (rule 1). `system` is translated by the caller.
    var nativeName: String? {
        switch self {
        case .system: nil
        case .en: "English"
        case .ja: "日本語"
        case .zhHans: "简体中文"
        case .zhHant: "繁體中文"
        }
    }

    var accessibilityID: String { "language_option_\(rawValue)" }

    /// Maps an Apple language identifier ("zh-Hant-TW", "ja-JP", "zh-HK", "fr") to a shipped one.
    static func shipped(matching identifier: String) -> AppLanguage? {
        let id = identifier.replacingOccurrences(of: "_", with: "-")
        let match = Bundle.preferredLocalizations(from: shipped.map(\.rawValue), forPreferences: [id]).first
        // preferredLocalizations falls back to the first entry when nothing matches; only accept
        // a real match on the language part.
        guard let match, let language = AppLanguage(rawValue: match) else { return nil }
        let base = id.split(separator: "-").first.map(String.init) ?? id
        return match.hasPrefix(base) ? language : nil
    }
}

/// Picks the UI language and applies it live (rules 1–3).
///
/// The choice is stored the way iOS stores the per-app language (`AppleLanguages` in the app's
/// own defaults domain), so Settings › Xpenzes › Language and this picker always agree. Strings are
/// served from the chosen `.lproj` through `Bundle.main` straight away, so no relaunch is needed.
@Observable @MainActor
final class LanguageStore {
    static let shared = LanguageStore()

    /// What the user picked in the app (or the OS per-app setting).
    private(set) var choice: AppLanguage
    /// The language actually shown. Never `.system`.
    private(set) var effective: AppLanguage

    private let defaults: UserDefaults
    /// Only the app's own store changes the process-wide strings; test stores don't.
    private let appliesGlobally: Bool
    private static let key = "AppleLanguages"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.appliesGlobally = defaults === UserDefaults.standard
        // Unit tests run inside the app and assert the English text, whatever the simulator's
        // language or a language picked earlier in the app.
        let underTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        let choice = underTests ? .system : Self.storedChoice(defaults)
        self.choice = choice
        self.effective = underTests ? .en : Self.resolve(choice, defaults: defaults)
        if appliesGlobally {
            LocalizedBundle.install()
            LocalizedBundle.select(effective)
        }
    }

    var locale: Locale { Locale(identifier: effective.rawValue) }

    func select(_ language: AppLanguage) {
        if language == .system {
            defaults.removeObject(forKey: Self.key)
        } else {
            defaults.set([language.rawValue], forKey: Self.key)
        }
        choice = language
        effective = Self.resolve(language, defaults: defaults)
        if appliesGlobally { LocalizedBundle.select(effective) }
    }

    /// An override lives only in the app's own domain; the global list is the phone's languages.
    private static func storedChoice(_ defaults: UserDefaults) -> AppLanguage {
        let domain = defaults === UserDefaults.standard ? Bundle.main.bundleIdentifier : nil
        guard let domain,
              let own = defaults.persistentDomain(forName: domain)?[key] as? [String],
              let first = own.first,
              let language = AppLanguage.shipped(matching: first) else { return .system }
        return language
    }

    private static func resolve(_ choice: AppLanguage, defaults: UserDefaults) -> AppLanguage {
        if choice != .system { return choice }
        // With the override removed, AppleLanguages reads through to the phone's own list.
        let phone = (defaults.array(forKey: key) as? [String]) ?? Locale.preferredLanguages
        for id in phone {
            if let language = AppLanguage.shipped(matching: id) { return language }
        }
        return .en
    }
}

/// Current UI locale for code that formats outside SwiftUI (dates in view models, rule 7).
/// `Locale.current` keeps the launch language until a relaunch, so don't use it for UI text.
enum L10n {
    nonisolated(unsafe) static var locale = Locale(identifier: "en")
}

extension Bundle {
    /// Strings for the chosen UI language. Pass it to every `String(localized:)`:
    /// `String(localized: "Done", bundle: .ui)`. Without it the lookup uses the launch language.
    nonisolated(unsafe) static var ui: Bundle = .main

    /// The `.lproj` of one language, or nil if the app doesn't ship it.
    static func strings(for language: AppLanguage) -> Bundle? {
        Bundle.main.path(forResource: language.rawValue, ofType: "lproj").flatMap(Bundle.init(path:))
    }
}

/// Serves `Bundle.main` lookups (SwiftUI `Text`, `String(localized:)`) from the chosen `.lproj`.
private final class LocalizedBundle: Bundle, @unchecked Sendable {
    nonisolated(unsafe) private static var selected: Bundle?
    nonisolated(unsafe) private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        object_setClass(Bundle.main, LocalizedBundle.self)
    }

    static func select(_ language: AppLanguage) {
        L10n.locale = Locale(identifier: language.rawValue)
        selected = Bundle.strings(for: language)
        Bundle.ui = selected ?? .main
    }

    override func localizedString(forKey key: String, value: String?, table tableName: String?) -> String {
        if let selected = Self.selected {
            return selected.localizedString(forKey: key, value: value, table: tableName)
        }
        return super.localizedString(forKey: key, value: value, table: tableName)
    }
}

extension L10n {
    /// "You owe Sam" / "Sam owes you" / "Sam owes Kai" as whole sentences, so each language can
    /// order the words its own way (rule 8).
    static func debt(debtor: String, creditor: String, debtorIsMe: Bool, creditorIsMe: Bool) -> String {
        if debtorIsMe { return String(localized: "You owe \(creditor)", bundle: .ui) }
        if creditorIsMe { return String(localized: "\(debtor) owes you", bundle: .ui) }
        return String(localized: "\(debtor) owes \(creditor)", bundle: .ui)
    }

    /// "across 1 group" / "across 3 groups". `String(localized:bundle:)` skips the plural rules
    /// (.stringsdict) of an .lproj bundle, so plural keys are formatted here.
    static func acrossGroups(_ count: Int) -> String {
        let format = Bundle.ui.localizedString(forKey: "across %lld groups", value: nil, table: nil)
        return String(format: format, locale: locale, count)
    }
}
