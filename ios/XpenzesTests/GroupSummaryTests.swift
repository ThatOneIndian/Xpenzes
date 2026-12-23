import Foundation
import Testing
@testable import Xpenzes

/// shared/fixtures/groupSummary.json (specs/group-summary.md).
@Suite("Group summary fixture")
struct GroupSummaryFixtureTests {
    struct File: Decodable {
        struct Expense: Decodable {
            let id: Int
            let paidBy: String?
            let payers: [[String]]?
            let amount: String
            let homeRate: String
            let category: String?
            let description: String?
            let createdAt: String
            let isPending: Bool
        }
        struct Share: Decodable { let expenseId: Int; let userId: String; let amount: String }
        struct Person: Decodable { let id: String; let paid: String; let share: String; let net: String; let former: Bool }
        struct Category: Decodable { let id: String; let amount: String }
        struct Expected: Decodable {
            let total: String
            let count: Int
            let pendingCount: Int
            let people: [Person]
            let categories: [Category]
        }
        struct Case: Decodable {
            let name: String
            let homeDecimals: Int
            let since: String?
            let members: [String]
            let expenses: [Expense]
            let shares: [Share]
            let expected: Expected
        }
        let cases: [Case]
    }

    /// "a" -> 00000000-0000-0000-0000-000000000061: keeps the letters' sort order.
    static func uuid(_ letter: String) -> UUID {
        let hex = letter.unicodeScalars.map { String(format: "%02x", $0.value) }.joined()
        let padded = String(repeating: "0", count: 12 - hex.count) + hex
        return UUID(uuidString: "00000000-0000-0000-0000-\(padded)")!
    }

    static func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    @Test func allCases() throws {
        let file = try Fixtures.decode(File.self, from: "groupSummary.json")
        #expect(file.cases.count >= 8)
        for c in file.cases {
            let rates = Dictionary(uniqueKeysWithValues: c.expenses.map { ($0.id, Money.parse($0.homeRate)!) })
            let expenses = c.expenses.map { e in
                GroupExpense(id: e.id, paidBy: e.paidBy.map(Self.uuid), description: e.description ?? "",
                             amount: Money.parse(e.amount)!, currency: .usd, category: e.category, receiptPath: nil,
                             createdAt: Self.date(e.createdAt), isPending: e.isPending,
                             payers: (e.payers ?? []).map { ExpensePayer(userID: Self.uuid($0[0]), amount: Money.parse($0[1])!) })
            }
            let shares = c.shares.map { ExpenseShare(expenseID: $0.expenseId, userID: Self.uuid($0.userId), amount: Money.parse($0.amount)!) }
            let summary = SpendingSummary.compute(
                expenses: expenses, shares: shares, members: c.members.map(Self.uuid),
                since: c.since.map(Self.date), scale: c.homeDecimals
            ) { expense, amount in amount * rates[expense.id]! }

            #expect(summary.total == Money.parse(c.expected.total)!, "\(c.name): total")
            #expect(summary.count == c.expected.count, "\(c.name): count")
            #expect(summary.pendingCount == c.expected.pendingCount, "\(c.name): pending")
            #expect(summary.people.map(\.id) == c.expected.people.map { Self.uuid($0.id) }, "\(c.name): people order")
            for (got, want) in zip(summary.people, c.expected.people) {
                #expect(got.paid == Money.parse(want.paid)!, "\(c.name): \(want.id) paid")
                #expect(got.share == Money.parse(want.share)!, "\(c.name): \(want.id) share")
                #expect(got.net == Money.parse(want.net)!, "\(c.name): \(want.id) net")
                #expect(got.isFormer == want.former, "\(c.name): \(want.id) former")
            }
            #expect(summary.categories.map(\.id) == c.expected.categories.map(\.id), "\(c.name): category order")
            #expect(summary.categories.map(\.amount) == c.expected.categories.map { Money.parse($0.amount)! }, "\(c.name): category amounts")
        }
    }

    @Test("percent of the total is a whole number; nothing spent is 0")
    func percent() {
        var summary = SpendingSummary()
        summary.total = Decimal(string: "109.50")!
        #expect(summary.percent(.init(id: "transport", amount: Decimal(string: "19.50")!)) == 18)
        #expect(summary.percent(.init(id: "food", amount: 90)) == 82)
        #expect(SpendingSummary().percent(.init(id: "food", amount: 0)) == 0)
    }
}
