import Foundation

/// "Charged to card" (specs/add-expense.md rule 6): the amount in the home currency that a card
/// statement shows for a foreign-currency expense. The saved exchange rate is derived from it.
enum ChargedAmount {
    /// Same bands as the database's `_plausible_rate_to_usd` CHECK, so a typo is caught here
    /// with a clear message instead of a constraint error from the server.
    static func isPlausible(rateToUSD rate: Decimal, for currency: Currency) -> Bool {
        switch currency {
        case .usd: rate == 1
        case .jpy: rate >= Decimal(string: "0.003")! && rate <= Decimal(string: "0.02")!
        case .eur: rate >= Decimal(string: "0.7")! && rate <= Decimal(string: "1.6")!
        case .gbp: rate >= Decimal(string: "0.9")! && rate <= Decimal(string: "2.0")!
        case .twd: rate >= Decimal(string: "0.015")! && rate <= Decimal(string: "0.06")!
        }
    }

    /// The pre-filled value: total × rate (USD) → home at today's rate, rounded to the home currency.
    static func prefill(total: Decimal, rateToUSD: Decimal, home: Currency, today: RatesToUSD) -> Decimal {
        let usd = total * rateToUSD
        let inHome = home == .usd ? usd : usd / today.rate(for: home)
        return Money.round(inHome, to: home)
    }

    /// The rate to save: charged (home) → USD at today's rate, per unit of the expense currency.
    static func rateToUSD(charged: Decimal, total: Decimal, home: Currency, today: RatesToUSD) -> Decimal? {
        guard charged > 0, total > 0 else { return nil }
        let usd = home == .usd ? charged : charged * today.rate(for: home)
        return usd / total
    }
}
