import Foundation
import Testing
@testable import Xpenzes

/// shared/fixtures/categories.json
@Suite("Categories fixture")
struct CategoryFixtureTests {
    struct File: Decodable {
        struct Cat: Decodable { let id: String; let label: String }
        struct Case: Decodable { let input: String?; let expected: String? }
        let categories: [Cat]
        let guessCategory: [Case]
        let getCategory: [Case]
    }
    let file: File = try! Fixtures.decode(File.self, from: "categories.json")

    @Test func list() {
        #expect(file.categories.map(\.id) == ExpenseCategory.all.map(\.id))
        #expect(file.categories.map(\.label) == ExpenseCategory.all.map(\.label))
    }

    @Test func guess() {
        for c in file.guessCategory { #expect(ExpenseCategory.guess(c.input) == c.expected, "\(c.input ?? "nil")") }
    }

    @Test func lookup() {
        for c in file.getCategory { #expect(ExpenseCategory.of(c.input).id == c.expected, "\(c.input ?? "nil")") }
    }
}

@Suite("Home stats")
struct HomeStatsTests {
    let monthStart = Date(timeIntervalSince1970: 1_000_000)
    func share(_ amount: String, _ currency: Currency = .usd, _ category: String? = "food",
               description: String? = "x", before: Bool = false) -> MyExpenseActivity.Share {
        .init(amount: Decimal(string: amount)!, currency: currency, category: category, description: description,
              createdAt: before ? monthStart.addingTimeInterval(-1) : monthStart.addingTimeInterval(60))
    }
    /// EUR counts double in "home" for these tests.
    func toHome(_ amount: Decimal, _ currency: Currency, _ savedRate: Decimal?) -> Decimal { currency == .eur ? amount * 2 : amount }

    @Test func monthSpendingByCategory() {
        var a = MyExpenseActivity()
        a.shares = [
            share("10", .usd, "food"), share("5", .eur, "food"),           // food: 10 + 10 = 20
            share("7", .usd, "transport"),
            share("3", .usd, "food", before: true),                        // last month: excluded
            share("50", .usd, "settlement"),                               // settlement: excluded
            share("40", .usd, "general", description: "💸 Settled up"),    // legacy settlement marker
            share("4", .usd, nil),                                         // no category -> general
        ]
        let stats = HomeStats.compute(a, monthStart: monthStart, home: .usd, toHome: toHome)
        #expect(stats.monthByCategory.map(\.id) == ["food", "transport", "general"])
        #expect(stats.monthByCategory.map(\.amount) == [20, 7, 4])
        #expect(stats.monthTotal == 31)
    }

    @Test func lifetimePaidAndCurrencyNets() {
        var a = MyExpenseActivity()
        a.paid = [.init(amount: 30, currency: .usd), .init(amount: 10, currency: .eur)]
        a.shares = [share("10", .usd), share("10", .eur), share("0.004", .gbp)]
        let stats = HomeStats.compute(a, monthStart: monthStart, home: .usd, toHome: toHome)
        #expect(stats.lifetimePaid == 50)
        #expect(stats.currencyNets == [.init(currency: .usd, net: 20)]) // EUR nets to 0, GBP below a cent
    }
}
