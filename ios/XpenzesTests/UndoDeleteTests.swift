import Foundation
import Testing
@testable import Xpenzes

/// specs/undo-delete.md
@MainActor
@Suite("Undo delete")
struct UndoDeleteTests {
    struct Offline: Error {}

    @MainActor final class Server {
        var deleted: [Int] = []
        var fails = false
        /// nil: the check fails too.
        var exists: Bool? = true
        func check() throws -> Bool {
            guard let exists else { throw Offline() }
            return exists
        }
        func delete(_ id: Int) throws {
            if fails { throw Offline() }
            deleted.append(id)
        }
    }

    @MainActor final class Results {
        var errors: [Error?] = []
    }

    let time = ManualClock()
    let server = Server()
    let group = UUID()

    func queue() -> ExpenseDeleteQueue {
        let clock = time.clock, server = server
        return ExpenseDeleteQueue(delete: { try await server.delete($0) },
                                  exists: { _ in try await server.check() }, sleep: { try await clock.sleep($0) })
    }

    func item(_ id: Int) -> ExpenseDeleteQueue.Waiting { .init(expenseID: id, groupID: group, isSettlement: false) }

    @Test func deletesWhenTheWindowEnds() async {
        let q = queue()
        let results = Results()
        q.hold(item(1), window: .seconds(5)) { results.errors.append($0) }
        #expect(q.waiting == item(1) && q.hidden == [1] && q.isBusy(groupID: group))
        #expect(!q.isBusy(groupID: UUID()))
        #expect(await Wait.until { time.waiterCount == 1 })
        time.advance(by: .seconds(4))
        await Wait.settle()
        #expect(server.deleted.isEmpty)
        time.advance(by: .seconds(1))
        #expect(await Wait.until { results.errors.count == 1 && !q.isBusy(groupID: group) })
        #expect(results.errors.first.flatMap { $0 } == nil)
        #expect(server.deleted == [1] && q.waiting == nil)
        #expect(q.hidden == [1]) // a slow older load can't bring it back
    }

    @Test func undoSendsNothing() async {
        let q = queue()
        q.hold(item(1), window: .seconds(5)) { _ in Issue.record("not deleted") }
        #expect(await Wait.until { time.waiterCount == 1 })
        q.undo()
        #expect(q.waiting == nil && q.hidden.isEmpty && !q.isBusy(groupID: group))
        time.advance(by: .seconds(10))
        await q.flush()
        #expect(server.deleted.isEmpty)
    }

    @Test func aSecondDeleteRunsTheFirst() async {
        let q = queue()
        q.hold(item(1), window: .seconds(5)) { _ in }
        q.hold(item(2), window: .seconds(5)) { _ in }
        #expect(q.waiting == item(2) && q.hidden == [1, 2])
        #expect(await Wait.until { server.deleted == [1] })
        q.undo()
        await q.flush()
        #expect(server.deleted == [1] && q.hidden == [1])
    }

    @Test func flushRunsItNowAndOnlyOnce() async {
        let q = queue()
        q.hold(item(1), window: .seconds(5)) { _ in }
        await q.flush()
        #expect(server.deleted == [1] && !q.isBusy(groupID: group))
        time.advance(by: .seconds(10))
        await Wait.settle()
        #expect(server.deleted == [1])
    }

    @Test func aFailureShowsTheExpenseAgain() async {
        let q = queue()
        server.fails = true
        let results = Results()
        q.hold(item(1), window: .seconds(5)) { error in
            #expect(q.hidden.isEmpty) // visible again before the message shows
            results.errors.append(error)
        }
        await q.flush()
        #expect(results.errors.count == 1 && results.errors.first.flatMap { $0 } is Offline)
        #expect(q.hidden.isEmpty && !q.isBusy(groupID: group))
    }

    @Test func aFailureWhenItsAlreadyGoneIsFine() async {
        let q = queue()
        server.fails = true
        server.exists = false
        let results = Results()
        q.hold(item(1), window: .seconds(5)) { results.errors.append($0) }
        await q.flush()
        #expect(results.errors.count == 1 && results.errors.first.flatMap { $0 } == nil)
        #expect(q.hidden == [1])
    }

    @Test func aFailureThatCantBeCheckedIsShown() async {
        let q = queue()
        server.fails = true
        server.exists = nil
        let results = Results()
        q.hold(item(1), window: .seconds(5)) { results.errors.append($0) }
        await q.flush()
        #expect(results.errors.first.flatMap { $0 } is Offline)
        #expect(q.hidden.isEmpty)
    }

    @Test func deletedElsewhereSendsNothing() async {
        let q = queue()
        q.hold(item(1), window: .seconds(5)) { _ in }
        q.dropWaiting()
        await q.flush()
        #expect(server.deleted.isEmpty && q.waiting == nil && !q.isBusy(groupID: group))
    }

    @Test func hidingRemovesTheExpenseAndItsShares() {
        let me = UUID()
        func expense(_ id: Int) -> GroupExpense {
            GroupExpense(id: id, paidBy: me, description: "Dinner", amount: 60, currency: .usd, category: "food",
                         receiptPath: nil, createdAt: .now)
        }
        let data = GroupDetailData(
            info: GroupInfo(id: group, name: "Trip", description: nil, createdBy: me, isDirect: false, inviteCode: nil),
            expenses: [expense(1), expense(2)],
            shares: [ExpenseShare(expenseID: 1, userID: me, amount: 60), ExpenseShare(expenseID: 2, userID: me, amount: 60)])
        let shown = data.hiding([1])
        #expect(shown.expenses.map(\.id) == [2] && shown.shares.map(\.expenseID) == [2])
        #expect(data.hiding([]) == data && data.hiding([9]) == data)
    }
}
