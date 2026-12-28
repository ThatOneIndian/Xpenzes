import Foundation
import SwiftUI
import Testing
@testable import Xpenzes

/// specs/group-summary.md rules 21-25.
@Suite("Stats recap picture")
struct StatsRecapTests {
    private let alex = UUID(), blair = UUID(), casey = UUID()

    private func recap(direct: Bool = false, names: Bool = true, amounts: Bool = true) -> StatsRecap {
        let day = Date(timeIntervalSince1970: 1_796_126_400) // 2026-12-01T12:00:00Z
        let people = direct ? [(alex, "Alex Kim"), (blair, "Blair Ito")] : [(alex, "Alex Kim"), (blair, "Blair Ito"), (casey, "Casey Wu")]
        let info = GroupInfo(id: UUID(), name: "Tokyo trip", description: nil, createdBy: alex, isDirect: direct, inviteCode: nil)
        var data = GroupDetailData(info: info)
        data.members = people.enumerated().map { GroupMember(id: $0.offset, userID: $0.element.0, fullName: $0.element.1) }
        data.expenses = [
            GroupExpense(id: 1, paidBy: alex, description: "Dinner", amount: 90, currency: .usd, category: "food",
                         receiptPath: nil, createdAt: day, createdBy: alex),
            GroupExpense(id: 2, paidBy: alex, description: "Taxi", amount: 10, currency: .usd, category: "transport",
                         receiptPath: nil, createdAt: day.addingTimeInterval(3 * 86_400), createdBy: alex),
        ]
        data.shares = [ExpenseShare(expenseID: 1, userID: alex, amount: 30), ExpenseShare(expenseID: 1, userID: blair, amount: 60),
                       ExpenseShare(expenseID: 2, userID: blair, amount: 10)]
        let members = data.members.map(\.userID)
        let toHome = { (_: GroupExpense, amount: Decimal) in amount }
        let summary = SpendingSummary.compute(expenses: data.expenses, shares: data.shares, members: members, since: nil, scale: 2, toHome: toHome)
        let stats = GroupStats.compute(expenses: data.expenses, shares: data.shares, members: members, summary: summary, since: nil, scale: 2, toHome: toHome)
        return .make(data: data, summary: summary, stats: stats, currency: .usd, showNames: names, showAmounts: amounts)
    }

    @Test("names people by first name and shows every amount")
    func everything() {
        let recap = recap()
        #expect(recap.title == "Tokyo trip")
        #expect(recap.dates.contains(" – "))
        #expect(recap.total == "$100.00")
        #expect(recap.count == "2 expenses")
        #expect(recap.perPerson == "$50.00 per person")
        #expect(recap.rows.map(\.kind) == [.spentMost, .paidMost, .biggest, .priciestDay, .mostAdded])
        #expect(recap.rows[0] == .init(kind: .spentMost, value: "Blair", detail: "$70.00"))
        #expect(recap.rows[1] == .init(kind: .paidMost, value: "Alex", detail: "$100.00"))
        #expect(recap.rows[2] == .init(kind: .biggest, value: "Dinner", detail: "$90.00"))
        #expect(recap.rows[4] == .init(kind: .mostAdded, value: "Alex", detail: "2 expenses"))
        #expect(recap.categories == [.init(id: "food", percent: 90, amount: "$90.00"), .init(id: "transport", percent: 10, amount: "$10.00")])
    }

    @Test("without names, no row names a person")
    func withoutNames() {
        let recap = recap(names: false)
        #expect(recap.rows.map(\.kind) == [.biggest, .priciestDay])
        #expect(!"\(recap)".contains("Alex") && !"\(recap)".contains("Blair"))
    }

    @Test("without amounts, no money is left anywhere")
    func withoutAmounts() {
        let recap = recap(amounts: false)
        #expect(recap.total == nil && recap.perPerson == nil)
        #expect(recap.categories.map(\.percent) == [90, 10])
        #expect(!"\(recap)".contains("$"))
    }

    @Test("a friend group is titled by first names, or Stats without names")
    func directGroup() {
        #expect(recap(direct: true).title == "Alex & Blair")
        #expect(recap(direct: true, names: false).title == "Stats")
    }

    @Test("the picture renders")
    @MainActor func renders() throws {
        let renderer = ImageRenderer(content: StatsPicture(recap: recap()))
        renderer.scale = 3
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == 335)
        #expect(image.size.height > 300)
    }
}
