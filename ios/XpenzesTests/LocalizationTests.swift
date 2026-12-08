import Foundation
import Testing
@testable import Xpenzes

/// specs/localization.md: every string has ja / zh-Hans / zh-Hant, placeholders match, and the
/// picker's languages map and switch correctly.
struct LocalizationTests {
    private static let catalogURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Xpenzes/Resources/Localizable.xcstrings")

    private static func specifiers(_ text: String) -> [String] {
        text.matches(of: /%(?:\d+\$)?(@|lld|ld|d)/).map { String($0.output.1) }.sorted()
    }

    @Test func everyKeyIsTranslatedWithMatchingPlaceholders() throws {
        let data = try Data(contentsOf: Self.catalogURL)
        let catalog = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(catalog["strings"] as? [String: [String: Any]])
        #expect(strings.count > 300)
        for (key, entry) in strings {
            let locs = entry["localizations"] as? [String: [String: Any]] ?? [:]
            for lang in ["ja", "zh-Hans", "zh-Hant"] {
                let unit = locs[lang]?["stringUnit"] as? [String: Any]
                let value = unit?["value"] as? String ?? ""
                #expect(!value.isEmpty, "\(lang) missing: \(key)")
                #expect(Self.specifiers(value) == Self.specifiers(key), "\(lang) placeholders differ: \(key)")
            }
        }
    }

    @Test(arguments: [
        ("ja-JP", AppLanguage.ja), ("ja", .ja),
        ("zh-Hans-CN", .zhHans), ("zh-CN", .zhHans), ("zh-Hans", .zhHans),
        ("zh-Hant-TW", .zhHant), ("zh-TW", .zhHant), ("zh-HK", .zhHant), ("zh-Hant", .zhHant),
        ("en-GB", .en), ("en", .en),
    ])
    func phoneLanguagesMapToShippedOnes(id: String, expected: AppLanguage) {
        #expect(AppLanguage.shipped(matching: id) == expected)
    }

    @Test func unshippedLanguagesFallThrough() {
        #expect(AppLanguage.shipped(matching: "fr-FR") == nil)
        #expect(AppLanguage.shipped(matching: "ko") == nil)
    }

    @Test func pickerNamesAreInTheirOwnLanguage() {
        #expect(AppLanguage.shipped.map(\.nativeName) == ["English", "日本語", "简体中文", "繁體中文"])
        #expect(AppLanguage.system.nativeName == nil)
        #expect(AppLanguage.zhHant.accessibilityID == "language_option_zh-Hant")
    }

    /// Doesn't touch the process-wide language: other suites run in parallel and expect English.
    @Test @MainActor func choosingALanguageIsStoredAndResolved() throws {
        let defaults = try #require(UserDefaults(suiteName: "LocalizationTests"))
        defer { defaults.removePersistentDomain(forName: "LocalizationTests") }
        let store = LanguageStore(defaults: defaults)
        store.select(.ja)
        #expect(store.choice == .ja && store.effective == .ja)
        #expect(defaults.stringArray(forKey: "AppleLanguages") == ["ja"])
        store.select(.zhHant)
        #expect(store.effective == .zhHant)
        #expect(store.locale.identifier == "zh-Hant")
        store.select(.system)
        #expect(store.choice == .system)
        #expect(store.effective != .system)
    }

    @Test func eachLanguageHasItsStrings() throws {
        let ja = try #require(Bundle.strings(for: .ja))
        let hans = try #require(Bundle.strings(for: .zhHans))
        let hant = try #require(Bundle.strings(for: .zhHant))
        #expect(String(localized: "Cancel", bundle: ja) == "キャンセル")
        #expect(String(localized: "Food & Drink", bundle: ja) == "飲食")
        #expect(String(localized: "Settings", bundle: hans) == "设置")
        #expect(String(localized: "Settings", bundle: hant) == "設定")
        #expect(String(localized: "Resend in \(5)s", bundle: hant) == "5 秒後重新傳送")
        #expect(String(localized: "You owe \("Sam")", bundle: hans) == "你欠Sam")
    }

    @Test func englishSentencesAndPlural() {
        #expect(L10n.debt(debtor: "Kai", creditor: "Sam", debtorIsMe: false, creditorIsMe: true) == "Kai owes you")
        #expect(L10n.debt(debtor: "Kai", creditor: "Sam", debtorIsMe: false, creditorIsMe: false) == "Kai owes Sam")
        #expect(L10n.acrossGroups(1) == "across 1 group")
        #expect(L10n.acrossGroups(3) == "across 3 groups")
    }
}
