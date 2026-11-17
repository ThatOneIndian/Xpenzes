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
    }
}
