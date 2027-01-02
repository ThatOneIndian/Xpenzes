import Foundation
import Testing
@testable import Xpenzes

/// specs/group-detail.md rule 9, and how deleted accounts show in the expense form.
@Suite("A group that's gone, deleted accounts") @MainActor
struct GroupGoneTests {
    private struct Offline: Error {}

    private func model(fetch: @escaping @Sendable (UUID) async throws -> GroupDetailData = { _ in throw GroupDetailAPI.NotVisible() },
                       wasDeleted: @escaping @Sendable (UUID) async throws -> Bool) -> GroupDetailModel {
        GroupDetailModel(groupID: UUID(), deletes: ExpenseDeleteQueue(delete: { _ in }, exists: { _ in false }),
                         fetch: fetch, wasDeleted: wasDeleted)
    }

    @Test func deleted() async {
        let m = model { _ in true }
        await m.loadGroup()
        #expect(m.closed == .deleted)
    }

    @Test func removed() async {
        let m = model { _ in false }
        await m.loadGroup()
        #expect(m.closed == .noAccess)
    }

    @Test("an expired sign-in or no connection isn't a deleted group")
    func cannotTell() async {
        let m = model { _ in throw Offline() }
        await m.loadGroup()
        #expect(m.closed == nil)
        let offline = model(fetch: { _ in throw Offline() }, wasDeleted: { _ in true })
        await offline.loadGroup()
        #expect(offline.closed == nil)
    }

    private let me = UUID(), sam = UUID(), gone = UUID()
    private var members: [AddExpenseAPI.Member] {
        [.init(id: me, fullName: "Alex Kim"), .init(id: sam, fullName: "Sam Lee"), .init(id: gone, fullName: "Deleted user")]
    }

    private func expense(paidBy: UUID) -> AddExpenseAPI.Existing {
        AddExpenseAPI.Existing(description: "Pizza", amount: 9, currency: .usd, rate: 1, paidBy: paidBy, category: "food",
                               receiptPath: nil, shares: [(me, 3), (sam, 3), (gone, 3)])
    }

    @Test("add-expense.md rule 19: unticked on a new expense, kept on an existing one")
    func involved() {
        #expect(AddExpenseModel.startingInvolved(members) == [me, sam])

        let edit = AddExpenseModel(groupID: UUID(), expenseID: 1)
        edit.members = members
        edit.apply(expense(paidBy: gone))
        #expect(edit.involved == [me, sam, gone])
        #expect(edit.paidBy == gone)
    }

    @Test("duplicate-expense.md rules 3-4: a deleted account counts as someone who left")
    func copy() {
        let copy = AddExpenseModel(groupID: UUID(), expenseID: nil, copyFrom: 1)
        copy.members = members
        copy.applyCopy(of: expense(paidBy: gone), me: me)
        #expect(copy.involved == [me, sam])
        #expect(copy.paidBy == me)
    }
}
