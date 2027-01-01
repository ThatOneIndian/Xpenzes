import Foundation
import Testing
@testable import Xpenzes

@Suite("Settle up")
struct SettleLogicTests {
    @Test("acceptance 1/2: settle exactly; overpaying is refused")
    func validation() {
        #expect(SettleLogic.validate("30", debt: 30, currency: .usd) == .success(30))
        #expect(SettleLogic.validate("40", debt: 30, currency: .usd) == .failure(.overpayment))
        #expect(SettleLogic.validate("30.01", debt: 30, currency: .usd) == .success(Decimal(string: "30.01")!)) // one-cent slack
        #expect(SettleLogic.validate("30.02", debt: 30, currency: .usd) == .failure(.overpayment))
        #expect(SettleLogic.validate("12.345", debt: 30, currency: .usd) == .success(Decimal(string: "12.35")!))
        #expect(SettleLogic.validate("0", debt: 30, currency: .usd) == .failure(.invalid))
        #expect(SettleLogic.validate("abc", debt: 30, currency: .usd) == .failure(.invalid))
        #expect(SettleLogic.validate("334", debt: 333, currency: .jpy) == .success(334)) // one-yen slack
        #expect(SettleLogic.validate("335", debt: 333, currency: .jpy) == .failure(.overpayment))
    }

    @Test func messages() {
        #expect(SettleLogic.description(debtor: "Sam Lee", creditor: "Alex Kim") == "💸 Settle: Sam Lee ➔ Alex Kim")
        #expect(HomeStats.isSettlement(category: "general", description: SettleLogic.description(debtor: "a", creditor: "b")))
        #expect(SettleLogic.settlementMessage(amount: 30, currency: .eur, group: "Tokyo trip")
                == "Just posted a settlement payment of €30.00 with you in Tokyo trip.")
        #expect(SettleLogic.reminderMessage(from: "Alex", amount: 1200, currency: .jpy, group: "Tokyo trip")
                == "Alex sent a friendly reminder: you owe ¥1200 in Tokyo trip.")
        // A 1:1 group's stored name isn't something people see.
        #expect(SettleLogic.settlementMessage(amount: 30, currency: .eur, group: nil) == "Just posted a settlement payment of €30.00 with you.")
        #expect(SettleLogic.reminderMessage(from: "Alex", amount: 1200, currency: .jpy, group: nil) == "Alex sent a friendly reminder: you owe ¥1200.")
    }
}

@Suite("Settle-up breakdown")
struct SettleBreakdownTests {
    // The same pair history as supabase/tests/pair_breakdown_test.sql (debtor's side).
    let rows: [BreakdownRow] = [
        .init(id: 5, createdAt: .now, description: "t5", paidBy: nil, currency: .jpy, amount: 1000, sinceEven: true),
        .init(id: 4, createdAt: .now, description: "t4", paidBy: nil, currency: .usd, amount: -7, sinceEven: true),
        .init(id: 3, createdAt: .now, description: "t3", paidBy: nil, currency: .usd, amount: 20, sinceEven: true),
        .init(id: 2, createdAt: .now, description: "t2", paidBy: nil, currency: .usd, amount: -10, sinceEven: false),
        .init(id: 1, createdAt: .now, description: "t1", paidBy: nil, currency: .usd, amount: 10, sinceEven: false),
    ]

    @Test func sinceLastEvenAddsUpToTheDebt() {
        let visible = SettleLogic.visibleRows(rows, showAll: false)
        #expect(visible.map(\.id) == [5, 4, 3])
        let totals = SettleLogic.totals(visible)
        #expect(totals.map(\.currency) == [.usd, .jpy])
        #expect(totals.map(\.amount) == [13, 1000])
    }

    @Test func groupedByCurrencyNewestFirstWithTotals() {
        let groups = SettleLogic.grouped(SettleLogic.visibleRows(rows, showAll: false))
        #expect(groups.map(\.currency) == [.usd, .jpy])
        #expect(groups[0].rows.map(\.id) == [4, 3])
        #expect(groups.map(\.total) == [13, 1000])
    }

    @Test func showAllKeepsEveryRowAndTheSameTotal() {
        let all = SettleLogic.visibleRows(rows, showAll: true)
        #expect(all.count == 5)
        #expect(SettleLogic.totals(all).first { $0.currency == .usd }?.amount == 13)
    }

    @Test func signedText() {
        #expect(SettleLogic.signedText(Decimal(string: "80")!, .usd) == "+$80.00")
        #expect(SettleLogic.signedText(Decimal(string: "-7.25")!, .usd) == "−$7.25")
        #expect(SettleLogic.signedText(1000, .jpy) == "+¥1000")
    }
}

@Suite("Settle up: notification when the expense id is unreadable")
struct SettlementNotificationFallbackTests {
    private let me = UUID(), other = UUID(), group = UUID()

    @Test("localization.md Client calls: nil expense id -> English-only row without kind/params keys")
    func nilExpenseIDOmitsKindAndParams() throws {
        let row = SettleAPI.settlementRow(to: other, from: me, groupID: group, groupName: "Trip", amount: 30, currency: .usd, expenseID: nil)
        let data = try JSONEncoder().encode(row)
        let obj = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(obj.keys) == ["user_id", "sender_id", "type", "message", "group_id"])
        #expect(obj["kind"] == nil && obj["params"] == nil)
        #expect(!String(decoding: data, as: UTF8.self).contains("null"))
        #expect(obj["type"] as? String == "settlement")
        #expect(obj["user_id"] as? String == other.uuidString && obj["sender_id"] as? String == me.uuidString)
        #expect(obj["group_id"] as? String == group.uuidString)
        #expect(obj["message"] as? String == "Just posted a settlement payment of $30.00 with you in Trip.")
    }

    @Test func readableExpenseIDStillSendsKindAndParams() throws {
        let data = try JSONEncoder().encode(SettleAPI.settlementRow(to: other, from: me, groupID: group, groupName: "Trip", amount: 30, currency: .usd, expenseID: 7))
        let obj = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(obj["kind"] as? String == "settlement")
        #expect((obj["params"] as? [String: Any])?["expense_id"] as? Int == 7)
    }
}
