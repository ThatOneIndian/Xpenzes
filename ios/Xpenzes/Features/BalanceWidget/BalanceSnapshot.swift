import Foundation

// Shared with the XpenzesWidget extension (specs/balance-widget.md): the app writes, the widget reads.

/// What the user owes and is owed, in the home currency.
struct BalanceTotals: Equatable, Sendable {
    let owed: Decimal
    let owe: Decimal
    let currency: Currency
}

/// The totals the widget shows and when they were loaded.
struct BalanceSnapshot: Equatable, Sendable, Codable {
    let totals: BalanceTotals
    let updatedAt: Date

    init(totals: BalanceTotals, updatedAt: Date) {
        self.totals = totals
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey { case owed, owe, currency, updatedAt }

    /// Money is stored as text so it never passes through Double.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(totals.owed.description, forKey: .owed)
        try c.encode(totals.owe.description, forKey: .owe)
        try c.encode(totals.currency.code, forKey: .currency)
        try c.encode(updatedAt, forKey: .updatedAt)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func money(_ key: CodingKeys) throws -> Decimal {
            guard let value = Money.parse(try c.decode(String.self, forKey: key)) else {
                throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "not a decimal")
            }
            return value
        }
        totals = BalanceTotals(owed: try money(.owed), owe: try money(.owe),
                               currency: try c.decode(Currency.self, forKey: .currency))
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
    }
}

/// The App Group storage both processes use.
struct BalanceWidgetStore {
    static let kind = "BalanceWidget"
    static let appGroup = "group.com.hoshizora.xpenzes.app"
    /// Rule 8: what a tap on the widget opens.
    static let homeURL = URL(string: "hoshizora-xpenzes://home")!

    private static let snapshotKey = "balance.snapshot"
    private static let languageKey = "balance.language"

    let defaults: UserDefaults

    static var shared: BalanceWidgetStore? {
        UserDefaults(suiteName: appGroup).map(BalanceWidgetStore.init(defaults:))
    }

    /// nil when signed out, never loaded, or unreadable.
    var snapshot: BalanceSnapshot? {
        get {
            defaults.data(forKey: Self.snapshotKey).flatMap { try? JSONDecoder().decode(BalanceSnapshot.self, from: $0) }
        }
        nonmutating set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: Self.snapshotKey)
            } else {
                defaults.removeObject(forKey: Self.snapshotKey)
            }
        }
    }

    /// The app's language (rule 7); nil until the app has run once.
    var language: AppLanguage? {
        get { defaults.string(forKey: Self.languageKey).flatMap(AppLanguage.init(rawValue:)) }
        nonmutating set { defaults.set(newValue?.rawValue, forKey: Self.languageKey) }
    }
}

/// Rule 6: "3:45 PM" when it was today, otherwise "Dec 8".
enum BalanceUpdatedText {
    static func format(_ date: Date, now: Date, locale: Locale, calendar: Calendar = .current) -> String {
        var style = calendar.isDate(date, inSameDayAs: now)
            ? Date.FormatStyle().hour().minute()
            : Date.FormatStyle().month(.abbreviated).day()
        style.locale = locale
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }
}
