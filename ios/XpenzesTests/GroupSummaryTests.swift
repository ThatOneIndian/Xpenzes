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
        struct Part: Decodable { let expenseId: Int; let amount: String; let share: String }
        struct Expected: Decodable {
            let parts: [Part]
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

            let parts = SpendingSummary.parts(
                expenses: expenses, shares: shares, me: Self.uuid("a"), since: c.since.map(Self.date), scale: c.homeDecimals
            ) { expense, amount in amount * rates[expense.id]! }
            #expect(parts.map(\.id) == c.expected.parts.map(\.expenseId), "\(c.name): parts order")
            #expect(parts.map(\.amount) == c.expected.parts.map { Money.parse($0.amount)! }, "\(c.name): part amounts")
            #expect(parts.map(\.share) == c.expected.parts.map { Money.parse($0.share)! }, "\(c.name): part shares")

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

/// shared/fixtures/groupStats.json (specs/group-summary.md rules 8-20).
@Suite("Group stats fixture")
struct GroupStatsFixtureTests {
    struct File: Decodable {
        struct Expense: Decodable {
            let id: Int
            let paidBy: String?
            let createdBy: String?
            let payers: [[String]]?
            let amount: String
            let currency: String
            let homeRate: String
            let category: String?
            let description: String
            let createdAt: String
            let isPending: Bool
            let comments: Int
        }
        struct Share: Decodable { let expenseId: Int; let userId: String; let amount: String }
        struct Leader: Decodable { let ids: [String]; let amount: String }
        struct PerPerson: Decodable { let amount: String; let people: Int }
        struct PerDay: Decodable { let amount: String; let days: Int }
        struct Timeline: Decodable { let unit: String; let bars: [[String]] }
        struct Day: Decodable { let day: String; let amount: String }
        struct Biggest: Decodable { let expenseId: Int; let amount: String }
        struct Category: Decodable { let id: String; let ids: [String]; let amount: String }
        struct Added: Decodable { let ids: [String]; let count: Int }
        struct Talked: Decodable { let expenseId: Int; let count: Int }
        struct Expected: Decodable {
            let spentMost: Leader?
            let spentLeast: Leader?
            let paidMost: Leader?
            let perPerson: PerPerson?
            let perDay: PerDay?
            let timeline: Timeline?
            let priciestDay: Day?
            let biggest: Biggest?
            let categoryLeaders: [Category]
            let mostAdded: Added?
            let mostTalked: Talked?
        }
        struct Case: Decodable {
            let name: String
            let homeDecimals: Int
            let timeZone: String
            let since: String?
            let until: String?
            let members: [String]
            let expenses: [Expense]
            let shares: [Share]
            let expected: Expected
        }
        let cases: [Case]
    }

    private static func uuid(_ letter: String) -> UUID { GroupSummaryFixtureTests.uuid(letter) }

    private func leader(_ want: File.Leader?) -> GroupStats.Leader? {
        want.map { .init(ids: $0.ids.map(Self.uuid), amount: Money.parse($0.amount)!) }
    }

    @Test func allCases() throws {
        let file = try Fixtures.decode(File.self, from: "groupStats.json")
        #expect(file.cases.count >= 12)
        for c in file.cases {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try #require(TimeZone(identifier: c.timeZone))
            let dayText = { (date: Date) in
                let parts = calendar.dateComponents([.year, .month, .day], from: date)
                return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
            }
            let rates = Dictionary(uniqueKeysWithValues: c.expenses.map { ($0.id, Money.parse($0.homeRate)!) })
            let toHome = { (expense: GroupExpense, amount: Decimal) in amount * rates[expense.id]! }
            let expenses = c.expenses.map { e in
                GroupExpense(id: e.id, paidBy: e.paidBy.map(Self.uuid), description: e.description,
                             amount: Money.parse(e.amount)!, currency: Currency(code: e.currency), category: e.category,
                             receiptPath: nil, createdAt: GroupSummaryFixtureTests.date(e.createdAt),
                             createdBy: e.createdBy.map(Self.uuid), commentCount: e.comments, isPending: e.isPending,
                             payers: (e.payers ?? []).map { ExpensePayer(userID: Self.uuid($0[0]), amount: Money.parse($0[1])!) })
            }
            let shares = c.shares.map { ExpenseShare(expenseID: $0.expenseId, userID: Self.uuid($0.userId), amount: Money.parse($0.amount)!) }
            let members = c.members.map(Self.uuid)
            let since = c.since.map(GroupSummaryFixtureTests.date), until = c.until.map(GroupSummaryFixtureTests.date)
            let summary = SpendingSummary.compute(expenses: expenses, shares: shares, members: members,
                                                  since: since, until: until, scale: c.homeDecimals, toHome: toHome)
            let stats = GroupStats.compute(expenses: expenses, shares: shares, members: members, summary: summary,
                                           since: since, until: until, scale: c.homeDecimals, calendar: calendar, toHome: toHome)

            let want = c.expected
            #expect(stats.count == summary.count, "\(c.name): count")
            #expect(stats.spentMost == leader(want.spentMost), "\(c.name): spent the most")
            #expect(stats.spentLeast == leader(want.spentLeast), "\(c.name): spent the least")
            #expect(stats.paidMost == leader(want.paidMost), "\(c.name): paid the most")
            #expect(stats.perPerson == want.perPerson.map { Money.parse($0.amount)! }, "\(c.name): per person")
            if let perPerson = want.perPerson { #expect(stats.sharers == perPerson.people, "\(c.name): sharers") }
            #expect(stats.perDay == want.perDay.map { .init(amount: Money.parse($0.amount)!, days: $0.days) }, "\(c.name): per day")
            #expect(stats.timeline?.unit.rawValue == want.timeline?.unit, "\(c.name): timeline unit")
            #expect(stats.timeline?.bars.map { dayText($0.day) } == want.timeline?.bars.map { $0[0] }, "\(c.name): bars")
            #expect(stats.timeline?.bars.map(\.amount) == want.timeline?.bars.map { Money.parse($0[1])! }, "\(c.name): bar amounts")
            #expect(stats.priciestDay.map { dayText($0.day) } == want.priciestDay?.day, "\(c.name): priciest day")
            #expect(stats.priciestDay?.amount == want.priciestDay.map { Money.parse($0.amount)! }, "\(c.name): priciest amount")
            #expect(stats.biggest == want.biggest.map { .init(expenseID: $0.expenseId, amount: Money.parse($0.amount)!) }, "\(c.name): biggest")
            #expect(stats.categoryLeaders == Dictionary(uniqueKeysWithValues: want.categoryLeaders.map {
                ($0.id, GroupStats.Leader(ids: $0.ids.map(Self.uuid), amount: Money.parse($0.amount)!))
            }), "\(c.name): category leaders")
            #expect(stats.mostAdded == want.mostAdded.map { .init(ids: $0.ids.map(Self.uuid), count: $0.count) }, "\(c.name): most added")
            #expect(stats.mostTalked == want.mostTalked.map { .init(expenseID: $0.expenseId, count: $0.count) }, "\(c.name): most talked")
        }
    }

    @Test("a custom range counts both days whole")
    func bounds() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let day = GroupSummaryFixtureTests.date("2026-12-05T03:00:00Z") // noon in Tokyo
        let (since, until) = GroupStats.bounds(day...day, calendar: calendar)
        #expect(since == GroupSummaryFixtureTests.date("2026-12-04T15:00:00Z"))
        #expect(until == GroupSummaryFixtureTests.date("2026-12-05T15:00:00Z"))
    }
}
