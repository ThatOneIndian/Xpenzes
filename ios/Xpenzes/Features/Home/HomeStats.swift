import Foundation

/// The user's own expense activity, as loaded for Home.
struct MyExpenseActivity: Sendable {
    /// An expense the user paid for.
    struct Paid: Sendable { let amount: Decimal; let currency: Currency }
    /// The user's share of an expense.
    struct Share: Sendable {
        let amount: Decimal
        let currency: Currency
        let category: String?
        let description: String?
        let createdAt: Date
    }

    var paid: [Paid] = []
    var shares: [Share] = []
}

/// Pure numbers for the Home dashboard (specs/home.md). Amounts stay in their own currency until
/// converted with `toHome`.
struct HomeStats: Equatable {
    struct CategoryRow: Equatable, Identifiable {
        let id: String
        let amount: Decimal
    }

    struct CurrencyNet: Equatable, Identifiable {
        var id: String { currency.code }
        let currency: Currency
        let net: Decimal
    }

    /// Everything the user has paid, in home currency.
    var lifetimePaid: Decimal = 0
    /// This month's spending by category (the user's shares, settlements excluded), biggest first.
    var monthByCategory: [CategoryRow] = []
    /// Paid minus owed per original currency, hiding near-zero rows.
    var currencyNets: [CurrencyNet] = []

    var monthTotal: Decimal { monthByCategory.reduce(0) { $0 + $1.amount } }

    /// Settlements are recorded as expenses; legacy also marked them with a 💸 description.
    static func isSettlement(category: String?, description: String?) -> Bool {
        category == "settlement" || (description ?? "").hasPrefix("💸")
    }

    static func startOfMonth(_ date: Date, calendar: Calendar = .current) -> Date {
        calendar.date(from: calendar.dateComponents([.year, .month], from: date)) ?? date
    }

    static func compute(
        _ activity: MyExpenseActivity,
        monthStart: Date,
        toHome: (Decimal, Currency) -> Decimal
    ) -> HomeStats {
        var stats = HomeStats()
        stats.lifetimePaid = activity.paid.reduce(0) { $0 + toHome($1.amount, $1.currency) }

        // Per category, per currency first; convert once per bucket.
        var byCategory: [String: [Currency: Decimal]] = [:]
        for share in activity.shares
        where share.createdAt >= monthStart && !isSettlement(category: share.category, description: share.description) {
            byCategory[share.category ?? "general", default: [:]][share.currency, default: 0] += share.amount
        }
        let threshold = Decimal(string: "0.005")!
        stats.monthByCategory = byCategory
            .map { id, amounts in CategoryRow(id: id, amount: amounts.reduce(0) { $0 + toHome($1.value, $1.key) }) }
            .filter { $0.amount > threshold }
            .sorted { $0.amount > $1.amount }

        var nets: [Currency: Decimal] = [:]
        for paid in activity.paid { nets[paid.currency, default: 0] += paid.amount }
        for share in activity.shares { nets[share.currency, default: 0] -= share.amount }
        let cent = Decimal(string: "0.01")!
        stats.currencyNets = Currency.allCases.compactMap { currency in
            guard let net = nets[currency], abs(net) >= cent else { return nil }
            return CurrencyNet(currency: currency, net: net)
        }
        return stats
    }
}
