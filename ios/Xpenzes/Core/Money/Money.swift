import Foundation

/// Supported currencies (specs/balances.md rule 1). Money is always `Decimal`, never `Double`.
enum Currency: String, CaseIterable, Codable, Sendable, Identifiable {
    case usd = "USD"
    case jpy = "JPY"
    case eur = "EUR"
    case gbp = "GBP"
    case twd = "TWD"

    var id: String { rawValue }
    var code: String { rawValue }

    var symbol: String {
        switch self {
        case .usd: "$"
        case .jpy: "¥"
        case .eur: "€"
        case .gbp: "£"
        case .twd: "NT$"
        }
    }

    /// JPY and TWD are counted in whole units (no NT$ coin below 1); the others have cents.
    var decimals: Int {
        switch self {
        case .jpy, .twd: 0
        case .usd, .eur, .gbp: 2
        }
    }

    /// Half a minor unit: less than this rounds to zero (specs/balances.md rule 3).
    var halfUnit: Decimal { Decimal(sign: .plus, exponent: -(decimals + 1), significand: 5) }

    /// Rough "1 unit = X USD", used only when no live or saved rate is available.
    var fallbackRateToUSD: Decimal {
        switch self {
        case .usd: 1
        case .jpy: 1 / Decimal(155)
        case .eur: Decimal(string: "1.08")!
        case .gbp: Decimal(string: "1.25")!
        case .twd: Decimal(string: "0.03125")!
        }
    }

    /// Case-insensitive; unknown or missing codes are treated as USD (legacy behavior).
    init(code: String?) {
        self = Currency(rawValue: (code ?? "USD").uppercased()) ?? .usd
    }
}

enum Money {
    /// Parses a money string from the server ("14.50", "-3") exactly. Never goes through Double.
    static func parse(_ text: String?) -> Decimal? {
        guard let text = text?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        return Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))
    }

    /// Most digits a typed amount may have before the decimal point. Keeps minor units (with up
    /// to 100% tax) far inside Int range.
    static let maxIntegerDigits = 12

    /// Parses what the user typed. "." or "," is the decimal point (comma keyboards in DE/FR/…);
    /// anything else (letters, grouping separators, a second separator, more than
    /// `maxIntegerDigits` whole digits) is not a number, rather than a silently truncated one.
    static func parseInput(_ text: String?) -> Decimal? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespaces), !trimmed.isEmpty else { return nil }
        let normalized = trimmed.replacingOccurrences(of: ",", with: ".")
        guard normalized.wholeMatch(of: /-?(\d+(\.\d*)?|\.\d+)/) != nil else { return nil }
        let wholeDigits = normalized.drop { $0 == "-" }.prefix { $0 != "." }.count
        guard wholeDigits <= maxIntegerDigits else { return nil }
        return Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX"))
    }

    /// Rounds half away from zero to the currency's minor unit.
    static func round(_ value: Decimal, to currency: Currency) -> Decimal {
        round(value, scale: currency.decimals)
    }

    static func round(_ value: Decimal, scale: Int) -> Decimal {
        var input = value
        var result = Decimal()
        NSDecimalRound(&result, &input, scale, .plain)
        return result
    }

    /// Sign, symbol, fixed decimals, no thousands separators: "$12.50", "¥1200", "-€3.00".
    static func format(_ amount: Decimal, _ currency: Currency) -> String {
        let rounded = round(amount, to: currency)
        let sign = rounded < 0 ? "-" : ""
        let magnitude = rounded < 0 ? -rounded : rounded
        let digits = magnitude.formatted(
            .number
                .precision(.fractionLength(currency.decimals))
                .grouping(.never)
                .locale(Locale(identifier: "en_US_POSIX"))
        )
        return "\(sign)\(currency.symbol)\(digits)"
    }

    /// The "1 unit = X USD" rate saved on an expense, with the fallback for old rows (rule 2).
    static func expenseRate(saved: Decimal?, currency: String?) -> Decimal {
        if let saved, saved > 0 { return saved }
        return Currency(code: currency).fallbackRateToUSD
    }
}
