import Foundation
import Testing
@testable import Xpenzes

/// specs/group-summary.md rules 27-30.
@Suite("Compare two groups")
struct GroupComparisonTests {
    private let a = UUID(), b = UUID()

    /// Each expense is split evenly between A and B; its `day` counts from the first.
    private func side(_ expenses: [(amount: Decimal, category: String, day: Int)]) -> GroupComparison.Side {
        let start = Date(timeIntervalSince1970: 1_796_126_400) // 2026-12-01T12:00:00Z
        var data = GroupDetailData(info: GroupInfo(id: UUID(), name: "G", description: nil, createdBy: a, isDirect: false, inviteCode: nil))
        data.members = [GroupMember(id: 1, userID: a, fullName: "A"), GroupMember(id: 2, userID: b, fullName: "B")]
        for (id, item) in expenses.enumerated() {
            data.expenses.append(GroupExpense(id: id, paidBy: a, description: "x", amount: item.amount, currency: .usd, category: item.category,
                                              receiptPath: nil, createdAt: start.addingTimeInterval(Double(item.day) * 86_400)))
            data.shares += [a, b].map { ExpenseShare(expenseID: id, userID: $0, amount: item.amount / 2) }
        }
        return GroupComparison.side(data, scale: 2) { _, amount in amount }
    }

    @Test("both sides and the categories of either")
    func compares() {
        let both = GroupComparison(left: side([(90, "food", 0), (10, "transport", 4)]), right: side([(20, "food", 0), (30, "travel", 0)]))
        #expect(both.left == .init(total: 100, count: 2, perPerson: 50, perDay: 20, biggest: 90, categories: ["food": 90, "transport": 10]))
        #expect(both.right == .init(total: 50, count: 2, perPerson: 25, perDay: nil, biggest: 30, categories: ["food": 20, "travel": 30]))
        #expect(both.categories == [
            .init(id: "food", left: 90, right: 20, leftBar: 100, rightBar: 22),
            .init(id: "travel", left: 0, right: 30, leftBar: 0, rightBar: 33),
            .init(id: "transport", left: 10, right: 0, leftBar: 11, rightBar: 0),
        ])
    }

    @Test("a group without expenses is zero, not missing")
    func empty() {
        let both = GroupComparison(left: side([(5, "travel", 0), (5, "food", 0)]), right: side([]))
        #expect(both.right == .init(total: 0, count: 0, perPerson: nil, perDay: nil, biggest: nil, categories: [:]))
        #expect(both.categories.map(\.id) == ["food", "travel"]) // a tie goes by id
        #expect(GroupComparison(left: side([]), right: side([])).categories.isEmpty)
    }
}
