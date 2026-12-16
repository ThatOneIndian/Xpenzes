import Foundation
import Testing
@testable import Xpenzes

/// shared/fixtures/leaveGroup.json
@Suite("Leave group fixture")
struct LeaveGroupFixtureTests {
    struct File: Decodable {
        struct Member: Decodable { let id: String; let name: String }
        struct Debt: Decodable { let debtor: String; let creditor: String }
        struct Pending: Decodable { let paidBy: String?; let shares: [String: Int] }
        struct Expected: Decodable { let result: String; let newOwner: String? }
        struct Case: Decodable {
            let name: String
            let me: String
            let owner: String?
            let members: [Member]
            let debts: [Debt]
            let pendingExpenses: [Pending]
            let expected: Expected
        }
        let cases: [Case]
    }

    @Test func allCases() throws {
        let file = try Fixtures.decode(File.self, from: "leaveGroup.json")
        #expect(file.cases.count >= 10)
        for c in file.cases {
            let check = LeaveGroupLogic.check(
                me: c.me, owner: c.owner,
                members: c.members.map { LeaveGroupLogic.Member(id: $0.id, fullName: $0.name) },
                debts: c.debts.map { (debtor: $0.debtor, creditor: $0.creditor) },
                pending: c.pendingExpenses.map { p in
                    LeaveGroupLogic.Pending(paidBy: p.paidBy, shares: p.shares.mapValues { Decimal($0) })
                })
            switch check {
            case .allowed(let newOwner):
                #expect(c.expected.result == "ok", "\(c.name)")
                #expect(newOwner == c.expected.newOwner, "\(c.name)")
            case .blocked(let blocker):
                #expect(blocker.rawValue == c.expected.result, "\(c.name)")
                #expect(c.expected.newOwner == nil, "\(c.name)")
            }
        }
    }
}

/// specs/leave-group.md rules 3-6.
@Suite("Leave group")
struct LeaveGroupTests {
    let a = UUID(), b = UUID(), c = UUID()
    let date = ISO8601DateFormatter().date(from: "2026-12-15T03:00:00Z")!

    func data(debts: [PairDebt] = [], pending: Bool = false) -> GroupDetailData {
        var d = GroupDetailData(info: GroupInfo(id: UUID(), name: "Tokyo trip", description: nil, createdBy: a,
                                                isDirect: false, inviteCode: "abc"))
        d.members = [GroupMember(id: 1, userID: a, fullName: "Alex Kim"), GroupMember(id: 2, userID: b, fullName: "Bo Lee")]
        d.expenses = [GroupExpense(id: 7, paidBy: a, description: "Taxi", amount: 5000, currency: .jpy, category: "transport",
                                   receiptPath: nil, createdAt: date, createdBy: a, isPending: pending, quotedAmount: pending ? 5000 : nil)]
        d.shares = [ExpenseShare(expenseID: 7, userID: a, amount: 2500), ExpenseShare(expenseID: 7, userID: b, amount: 2500)]
        d.debts = debts
        return d
    }

    @Test("rule 2 from loaded group data")
    func checkFromData() {
        let debt = PairDebt(groupID: UUID(), debtorID: b, creditorID: a, currency: .jpy, amount: 2500, amountUSD: 16, breakdown: [.jpy: 2500])
        #expect(LeaveGroupLogic.check(me: b, data: data(debts: [debt])) == .blocked(.balanceNotZero))
        #expect(LeaveGroupLogic.check(me: b, data: data(pending: true)) == .blocked(.pendingExpense))
        #expect(LeaveGroupLogic.check(me: b, data: data()) == .allowed(newOwner: nil))
        #expect(LeaveGroupLogic.check(me: a, data: data()) == .allowed(newOwner: b))
    }

    @Test("rule 4: confirmation lines")
    func confirmMessage() {
        let plain = LeaveGroupLogic.confirmMessage(newOwnerName: nil, stopsRepeating: false)
        #expect(plain == "You'll no longer see this group's expenses or chat. Your past expenses stay in the group.")
        let all = LeaveGroupLogic.confirmMessage(newOwnerName: "Bo Lee", stopsRepeating: true)
        #expect(all.contains("Bo Lee becomes the owner."))
        #expect(all.hasSuffix("Repeating expenses you're part of will stop."))
    }

    @Test("rule 5: server results")
    func outcomes() {
        #expect(LeaveGroupLogic.Outcome("left") == .left)
        #expect(LeaveGroupLogic.Outcome("balance_not_zero") == .blocked(.balanceNotZero))
        #expect(LeaveGroupLogic.Outcome("pending_expense") == .blocked(.pendingExpense))
        #expect(LeaveGroupLogic.Outcome("last_member") == .blocked(.lastMember))
        #expect(LeaveGroupLogic.Outcome("direct_group") == .notAllowed)
        #expect(LeaveGroupLogic.Outcome("not_member") == .notAllowed)
    }

    @Test("rule 3.3: repeating expenses I pay or share in")
    func recurringInvolvement() {
        let r = RecurringExpense(id: 1, description: "Cleaning", amount: 20, currency: .usd, frequency: "weekly", nextRun: date,
                                 paidBy: a, sharers: [b])
        #expect(r.involves(a) && r.involves(b))
        #expect(!r.involves(c) && !r.involves(nil))
    }

    @Test("rule 6: former members are looked up once, members never")
    func formerMembers() {
        var d = data()
        d.shares.append(ExpenseShare(expenseID: 7, userID: c, amount: 0))
        d.expenses.append(GroupExpense(id: 8, paidBy: c, description: "Lunch", amount: 10, currency: .usd, category: nil,
                                       receiptPath: nil, createdAt: date, createdBy: c))
        #expect(GroupDetailLogic.formerMemberIDs(d) == [c])
        d.formerMembers = [GroupMember(id: 0, userID: c, fullName: "Cy Park")]
        #expect(d.people.map(\.userID) == [a, b, c])
        #expect(GroupDetailLogic.addedByText(d.expenses[0], members: d.people, me: b) == nil)
    }
}
