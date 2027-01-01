import Foundation
import Testing
@testable import Xpenzes

/// specs/balances.md rule 4: past expenses and debts convert at their saved rates.
@Suite("Saved-rate conversion")
struct HomeConverterTests {
    /// balances.md rule 3: what shows as ¥0 isn't a debt.
    @Test func lessThanHalfAYenIsZero() {
        let me = UUID(), sam = UUID()
        var rates = RatesToUSD.fallback
        rates.set(Decimal(string: "0.01")!, for: .jpy)
        func owed(_ usd: String, _ home: Currency) -> Decimal {
            let debt = PairDebt(groupID: UUID(), debtorID: sam, creditorID: me, currency: nil, amount: Decimal(string: usd)!,
                                amountUSD: Decimal(string: usd)!, breakdown: [:])
            return BalanceSummary.summarize([debt], for: me, home: home, value: HomeConverter(home: home, rates: rates).value).owed
        }
        #expect(owed("0.004", .jpy) == 0) // ¥0.4
        #expect(owed("0.006", .jpy) > 0) // ¥0.6 rounds to ¥1
        #expect(owed("0.006", .usd) > 0)
        #expect(owed("0.004", .usd) == 0)
    }

    /// Today: 1 JPY = 0.006 USD, 1 EUR = 1.2 USD.
    var today: RatesToUSD {
        var r = RatesToUSD.fallback
        r.set(Decimal(string: "0.006")!, for: .jpy)
        r.set(Decimal(string: "1.2")!, for: .eur)
        return r
    }

    @Test func pastExpenseUsesItsSavedRateNotToday() {
        let usdHome = HomeConverter(home: .usd, rates: today)
        // ¥10,000 charged as $64.10 -> saved rate 0.00641
        #expect(usdHome.value(10000, .jpy, savedRateToUSD: Decimal(string: "0.00641")) == Decimal(string: "64.1")!)
        // No saved rate: built-in fallback (1/155), never today's
        #expect(usdHome.value(155, .jpy, savedRateToUSD: nil).rounded(scale: 6) == 1)
        #expect(usdHome.value(155, .jpy, savedRateToUSD: 0).rounded(scale: 6) == 1)
    }

    @Test func homeCurrencyAmountsAreUntouched() {
        let jpyHome = HomeConverter(home: .jpy, rates: today)
        #expect(jpyHome.value(5000, .jpy, savedRateToUSD: Decimal(string: "0.0064")) == 5000)
        // $10 -> USD -> JPY at today's rate (1 / 0.006)
        #expect(jpyHome.value(10, .usd, savedRateToUSD: 1).rounded(scale: 6) == Decimal(string: "1666.666667")!)
    }

    @Test func debtsUseAmountUSD() {
        let usdHome = HomeConverter(home: .usd, rates: today)
        let yen = PairDebt(groupID: UUID(), debtorID: UUID(), creditorID: UUID(), currency: .jpy,
                           amount: 10000, amountUSD: 64, breakdown: [:])
        #expect(usdHome.value(yen) == 64)           // today's rate would say 60
        let jpyHome = HomeConverter(home: .jpy, rates: today)
        #expect(jpyHome.value(yen) == 10000)        // already in home currency
        let mixed = PairDebt(groupID: UUID(), debtorID: UUID(), creditorID: UUID(), currency: nil,
                             amount: 32, amountUSD: Decimal(string: "32.004")!, breakdown: [:])
        #expect(usdHome.value(mixed) == Decimal(string: "32.004")!)
        let eurHome = HomeConverter(home: .eur, rates: today)
        #expect(eurHome.value(mixed).rounded(scale: 2) == Decimal(string: "26.67")!)
    }

    @Test func monthSpendingConvertsEachShareAtItsOwnRate() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        var a = MyExpenseActivity()
        a.shares = [
            .init(amount: 1000, currency: .jpy, category: "food", description: "x", createdAt: start + 60, rateToUSD: Decimal(string: "0.0065")),
            .init(amount: 1000, currency: .jpy, category: "food", description: "y", createdAt: start + 60, rateToUSD: Decimal(string: "0.006")),
        ]
        a.paid = [.init(amount: 2000, currency: .jpy, rateToUSD: Decimal(string: "0.0062"))]
        let c = HomeConverter(home: .usd, rates: today)
        let stats = HomeStats.compute(a, monthStart: start, home: c.home) { c.value($0, $1, savedRateToUSD: $2) }
        #expect(stats.monthByCategory.first?.amount == Decimal(string: "12.5")!) // 6.5 + 6.0
        #expect(stats.lifetimePaid == Decimal(string: "12.4")!)                  // 2000 × 0.0062
    }
}

private extension Decimal {
    func rounded(scale: Int) -> Decimal {
        var value = self, result = Decimal()
        NSDecimalRound(&result, &value, scale, .plain)
        return result
    }
}
