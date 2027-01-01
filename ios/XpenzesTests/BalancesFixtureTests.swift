import Foundation
import Testing
@testable import Xpenzes

/// shared/fixtures/currency.json
@Suite("Currency fixture")
struct CurrencyFixtureTests {
    struct File: Decodable {
        struct CurrencyCase: Decodable { let code: String; let symbol: String; let decimals: Int; let fallbackRateToUSD: String }
        struct FormatCase: Decodable { let amount: String; let currency: String; let expected: String }
        struct RateCase: Decodable {
            struct Expense: Decodable { let exchange_rate_to_usd: String?; let currency: String? }
            let name: String; let expense: Expense?; let expected: String
        }
        let currencies: [CurrencyCase]
        let formatMoney: [FormatCase]
        let getExpenseRate: [RateCase]
    }

    let file: File = try! Fixtures.decode(File.self, from: "currency.json")

    @Test func currencyTable() {
        #expect(file.currencies.map(\.code) == Currency.allCases.map(\.code))
        for c in file.currencies {
            let currency = Currency(code: c.code)
            #expect(currency.symbol == c.symbol)
            #expect(currency.decimals == c.decimals)
            // Fixture rates are rounded to 10 places (JPY is 1/155).
            #expect(Money.round(currency.fallbackRateToUSD, scale: 10) == Money.parse(c.fallbackRateToUSD)!)
        }
    }

    @Test func formatMoney() {
        for c in file.formatMoney {
            #expect(Money.format(Money.parse(c.amount)!, Currency(code: c.currency)) == c.expected, "\(c.amount) \(c.currency)")
        }
    }

    @Test func expenseRate() {
        for c in file.getExpenseRate {
            let rate = c.expense.map { Money.expenseRate(saved: Money.parse($0.exchange_rate_to_usd), currency: $0.currency) } ?? 1
            #expect(rate == Money.parse(c.expected)!, "\(c.name)")
        }
    }
}

/// shared/fixtures/balances.json (summarizeForUser; computePairDebts is tested in SQL)
@Suite("Balances fixture")
struct BalancesFixtureTests {
    struct File: Decodable {
        struct Debt: Decodable {
            let groupId: String; let debtorId: String; let creditorId: String; let currency: String?; let amount: String
            let amountUsd: String?
        }
        struct Summarize: Decodable {
            struct Expected: Decodable { let owed: String; let owe: String }
            let name: String; let userId: String; let homeCurrency: String?; let homeRates: [String: String]
            let debts: [Debt]; let expected: Expected
        }
        struct ByPerson: Decodable {
            struct Row: Decodable { let otherId: String; let net: String; let groups: Int }
            let name: String; let userId: String; let homeCurrency: String?; let homeRates: [String: String]
            let debts: [Debt]; let expected: [Row]
        }
        let summarizeForUser: [Summarize]
        let netByPerson: [ByPerson]
    }

    /// Fixture names ("alex", "g1") -> stable UUIDs.
    static func uuid(_ name: String) -> UUID {
        let hex = name.unicodeScalars.reduce(into: "") { $0 += String(format: "%02x", $1.value) }
        let padded = (hex + String(repeating: "0", count: 32)).prefix(32)
        let s = Array(padded)
        return UUID(uuidString: "\(String(s[0..<8]))-\(String(s[8..<12]))-\(String(s[12..<16]))-\(String(s[16..<20]))-\(String(s[20..<32]))")!
    }

    @Test func summarizeForUser() throws {
        let file = try Fixtures.decode(File.self, from: "balances.json")
        for c in file.summarizeForUser {
            let debts = c.debts.map {
                PairDebt(groupID: Self.uuid($0.groupId), debtorID: Self.uuid($0.debtorId), creditorID: Self.uuid($0.creditorId),
                         currency: $0.currency.map { Currency(code: $0) }, amount: Money.parse($0.amount)!,
                         amountUSD: Money.parse($0.amountUsd ?? $0.amount)!, breakdown: [:])
            }
            // homeRates multiply into the home currency; HomeConverter wants "1 unit = X USD", so
            // USD -> home at homeRates.USD means the home currency's rate to USD is 1 / that.
            var rates = RatesToUSD.fallback
            let home = Currency(code: c.homeCurrency ?? "USD")
            if home != .usd, let usdToHome = c.homeRates["USD"].flatMap(Money.parse) { rates.set(1 / usdToHome, for: home) }
            let converter = HomeConverter(home: home, rates: rates)
            let summary = BalanceSummary.summarize(debts, for: Self.uuid(c.userId), home: home, value: converter.value)
            #expect(summary.owed == Money.parse(c.expected.owed)!, "\(c.name)")
            #expect(summary.owe == Money.parse(c.expected.owe)!, "\(c.name)")
        }
    }

    @Test func netByPerson() throws {
        let file = try Fixtures.decode(File.self, from: "balances.json")
        for c in file.netByPerson {
            let debts = c.debts.map {
                PairDebt(groupID: Self.uuid($0.groupId), debtorID: Self.uuid($0.debtorId), creditorID: Self.uuid($0.creditorId),
                         currency: $0.currency.map { Currency(code: $0) }, amount: Money.parse($0.amount)!,
                         amountUSD: Money.parse($0.amountUsd ?? $0.amount)!, breakdown: [:])
            }
            var rates = RatesToUSD.fallback
            let home = Currency(code: c.homeCurrency ?? "USD")
            if home != .usd, let usdToHome = c.homeRates["USD"].flatMap(Money.parse) { rates.set(1 / usdToHome, for: home) }
            let converter = HomeConverter(home: home, rates: rates)
            let rows = BalanceSummary.byPerson(debts, for: Self.uuid(c.userId), home: home, value: converter.value)
            #expect(rows.map(\.id) == c.expected.map { Self.uuid($0.otherId) }, "\(c.name)")
            for (row, want) in zip(rows, c.expected) {
                #expect(Money.round(row.net, to: home) == Money.round(Money.parse(want.net)!, to: home), "\(c.name)")
                #expect(row.groupCount == want.groups, "\(c.name)")
            }
        }
    }

    @Test("decodes the RPC's text money exactly")
    func decodesRPCRow() throws {
        let json = """
        [{"group_id":"00000000-0000-0000-0000-000000000001","debtor_id":"00000000-0000-0000-0000-000000000002",
          "creditor_id":"00000000-0000-0000-0000-000000000003","currency":null,"amount":"32.00",
          "amount_usd":"32.0000000001","breakdown":{"EUR":"20.00","USD":"10.10"}}]
        """
        let debts = try JSONDecoder().decode([PairDebt].self, from: Data(json.utf8))
        #expect(debts.count == 1)
        #expect(debts[0].currency == nil)
        #expect(debts[0].amount == Decimal(string: "32")!)
        #expect(debts[0].amountUSD == Decimal(string: "32.0000000001")!)
        #expect(debts[0].breakdown == [.eur: Decimal(string: "20")!, .usd: Decimal(string: "10.1")!])
    }

    @Test func homeConversion() {
        var rates = RatesToUSD.fallback
        rates.set(Decimal(string: "1.1")!, for: .eur)
        rates.set(Decimal(string: "0.0066")!, for: .jpy)
        // Same currency: unchanged.
        #expect(PrefsStore.convert(10, from: .eur, to: .eur, rates: rates) == 10)
        // EUR -> USD
        #expect(PrefsStore.convert(10, from: .eur, to: .usd, rates: rates) == 11)
        // nil (mixed, already USD) -> EUR
        #expect(PrefsStore.convert(11, from: nil, to: .eur, rates: rates) == 10)
    }

    @Test func liveRatesAreInverted() throws {
        let json = #"{"result":"success","rates":{"USD":1,"EUR":0.8,"JPY":150,"GBP":0.5}}"#
        let rates = try ExchangeRateService.parseLive(Data(json.utf8))
        #expect(rates.rate(for: .eur) == Decimal(string: "1.25")!)
        #expect(rates.rate(for: .gbp) == 2)
        #expect(rates.rate(for: .usd) == 1)
    }
}
