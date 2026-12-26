import Foundation
import Testing
@testable import Xpenzes

/// shared/fixtures/pendingExpense.json
@Suite("Pending expense fixture")
struct PendingExpenseFixtureTests {
    struct File: Decodable {
        struct Share: Decodable { let id: String; let units: Int }
        struct Case: Decodable {
            let name: String
            let oldShares: [Share]
            let finalTotalUnits: Int
            let expected: [String: Int]
        }
        let cases: [Case]
    }

    @Test func allCases() throws {
        let file = try Fixtures.decode(File.self, from: "pendingExpense.json")
        #expect(file.cases.count >= 10)
        for c in file.cases {
            let result = ExpenseMath.finalizeShares(c.oldShares.map { ($0.id, $0.units) }, finalTotalUnits: c.finalTotalUnits)
            #expect(result == c.expected, "\(c.name)")
            #expect(result.values.reduce(0, +) == c.finalTotalUnits, "\(c.name) sums to the total")
        }
    }
}

/// specs/pending-expenses.md rules 3, 5, 7, 9.
@Suite("Pending expenses")
@MainActor
struct PendingExpenseTests {
    let a = UUID(), b = UUID(), c = UUID()
    let date = ISO8601DateFormatter().date(from: "2026-12-14T03:00:00Z")!

    func car(pending: Bool = true, amount: Decimal = 12000) -> GroupExpense {
        GroupExpense(id: 1, paidBy: a, description: "Car rental", amount: amount, currency: .jpy, category: "transport",
                     receiptPath: nil, createdAt: date, rateToUSD: Decimal(string: "0.0065"), createdBy: a,
                     isPending: pending, quotedAmount: 12000)
    }

    func shares(_ x: Decimal, _ y: Decimal, _ z: Decimal) -> [ExpenseShare] {
        [ExpenseShare(expenseID: 1, userID: a, amount: x), ExpenseShare(expenseID: 1, userID: b, amount: y),
         ExpenseShare(expenseID: 1, userID: c, amount: z)]
    }

    @Test("rule 3: pending amounts read ≈")
    func amountText() {
        #expect(PendingLogic.amountText(12000, .jpy, pending: true) == "≈¥12000")
        #expect(PendingLogic.amountText(Decimal(string: "12.5")!, .usd, pending: false) == "$12.50")
    }

    @Test("rule 7: note for one pending expense, either direction")
    func pairNoteSingle() {
        let note = PendingLogic.pairNote(b, a, expenses: [car()], shares: shares(4000, 4000, 4000))
        #expect(note == PendingLogic.PairNote(count: 1, single: 4000, currency: .jpy))
        #expect(PendingLogic.pairNote(a, b, expenses: [car()], shares: shares(4000, 4000, 4000)) == note)
        #expect(PendingLogic.noteText(note!).contains("≈¥4000"))
        // B and C: neither paid it.
        #expect(PendingLogic.pairNote(b, c, expenses: [car()], shares: shares(4000, 4000, 4000)) == nil)
        // A zero share isn't between them.
        #expect(PendingLogic.pairNote(a, c, expenses: [car()], shares: shares(6000, 6000, 0)) == nil)
        // Finalized: no note.
        #expect(PendingLogic.pairNote(a, b, expenses: [car(pending: false)], shares: shares(4000, 4000, 4000)) == nil)
    }

    @Test("rule 7: two pending expenses count, no amount")
    func pairNoteMany() {
        let second = GroupExpense(id: 2, paidBy: b, description: "Hotel", amount: 30, currency: .usd, category: "lodging",
                              receiptPath: nil, createdAt: date, isPending: true, quotedAmount: 30)
        let all = shares(4000, 4000, 4000) + [ExpenseShare(expenseID: 2, userID: a, amount: 15),
                                              ExpenseShare(expenseID: 2, userID: b, amount: 15)]
        let note = PendingLogic.pairNote(a, b, expenses: [car(), second], shares: all)
        #expect(note == PendingLogic.PairNote(count: 2, single: nil, currency: nil))
    }

    @Test("rule 7: pairs with only pending expenses between them")
    func pendingOnlyPairs() {
        let members: Set<UUID> = [a, b, c]
        let pairs = PendingLogic.pendingOnlyPairs(expenses: [car()], shares: shares(4000, 4000, 4000), debts: [], members: members)
        #expect(pairs.count == 2)
        let debt = PairDebt(groupID: UUID(), debtorID: b, creditorID: a, currency: .usd, amount: 10, amountUSD: 10, breakdown: [.usd: 10])
        let withDebt = PendingLogic.pendingOnlyPairs(expenses: [car()], shares: shares(4000, 4000, 4000), debts: [debt], members: members)
        #expect(withDebt.count == 1)
        #expect(Set([withDebt[0].a, withDebt[0].b]) == Set([a, c]))
    }

    @Test("rule 5: finalize ¥13201 with $88.47 charged (acceptance step 5)")
    func finalizeModel() {
        let model = FinalizeModel(expense: car(), shares: shares(4000, 4000, 4000), memberOrder: [a, b, c])
        #expect(model.amountText == "12000")
        model.amountText = "12000+1201"
        #expect(model.finalTotalUnits == 13201)
        #expect(model.newShares == [a: 4401, b: 4400, c: 4400])
        #expect(model.showsCharged(home: .usd))
        #expect(!model.showsCharged(home: .jpy))
        model.setCharged("88.47")
        let rate = model.rateForSave(home: .usd, today: .fallback)
        #expect(rate == Decimal(string: "88.47")! / 13201)
        model.setCharged("5")
        #expect(model.rateForSave(home: .usd, today: .fallback) == nil) // "That conversion looks off"
        model.setCharged("")
        #expect(model.rateForSave(home: .usd, today: .fallback) == RatesToUSD.fallback.rate(for: .jpy))
    }

    @Test("rule 5.1: an operator key, then leaving the field")
    func finalizeOperatorKeys() {
        let model = FinalizeModel(expense: car(), shares: shares(4000, 4000, 4000), memberOrder: [a, b, c])
        model.insert(.plus)
        model.evaluateAmount()
        #expect(model.amountText == "12000+") // incomplete: stays as typed
        model.amountText += "1201"
        model.evaluateAmount()
        #expect(model.amountText == "13201")
    }

    @Test("rule 5.1: final amount validation")
    func finalizeValidation() {
        let model = FinalizeModel(expense: car(), shares: shares(4000, 4000, 4000), memberOrder: [a, b, c])
        model.amountText = ""
        #expect(model.validationError() == .missingInfo)
        model.amountText = "12+"
        #expect(model.validationError() == .invalidAmount)
        model.amountText = "0.4"
        #expect(model.validationError() == .roundsToZero(.jpy))
        model.amountText = "11000"
        #expect(model.validationError() == nil)
        #expect(model.newShares == [a: 3667, b: 3667, c: 3666])
    }

    @Test("rule 9: CSV Status column")
    func csvStatus() {
        let alex = GroupMember(id: 1, userID: a, fullName: "Alex Kim")
        let csv = GroupCSV.build(expenses: [car()], members: [alex], shares: [])
        let lines = csv.components(separatedBy: "\r\n")
        #expect(lines[0].hasPrefix("Date,Description,Category,Paid by,Amount,Currency,Rate to USD,Amount (USD),Status,"))
        #expect(lines[1].contains(",78.00,Pending,"))
        let final = GroupCSV.build(expenses: [car(pending: false)], members: [alex], shares: []).components(separatedBy: "\r\n")
        #expect(final[1].contains(",78.00,,"))
    }

    @Test("rule 6: notification sentences")
    func notifications() {
        func render(_ kind: String, _ json: String) throws -> NotificationRenderer.Output {
            let params = try JSONDecoder().decode(NotificationParams.self, from: Data(json.utf8))
            return NotificationRenderer.render(kind: kind, type: "expense", message: "MSG", params: params,
                                               bundle: Bundle.strings(for: .en) ?? .main)
        }
        let pending = try? render("expense_pending_added", #"{"sender":"Ann Lee","description":"Car rental","amount":"4000","currency":"JPY"}"#)
        #expect(pending?.title == "New Expense")
        #expect(pending?.text == "Ann added \"Car rental\" (pending) — your share will be about ¥4000")
        let changed = try? render("expense_finalized", #"{"sender":"Ann Lee","description":"Car rental","amount":"4400","old_amount":"4000","currency":"JPY"}"#)
        #expect(changed?.title == "Expense Finalized")
        #expect(changed?.text == "Ann finalized \"Car rental\" — your share is ¥4400 (quoted ¥4000)")
        let same = try? render("expense_finalized", #"{"sender":"Ann Lee","description":"Car rental","amount":"4000","old_amount":"4000","currency":"JPY"}"#)
        #expect(same?.text == "Ann finalized \"Car rental\" — your share is ¥4000")
        let noOld = try? render("expense_finalized", #"{"sender":"Ann Lee","description":"Car rental","amount":"4000","currency":"JPY"}"#)
        #expect(noOld?.text == "Ann finalized \"Car rental\" — your share is ¥4000")
        let broken = try? render("expense_finalized", #"{"sender":"Ann Lee","description":"Car rental","amount":4000,"currency":"JPY"}"#)
        #expect(broken?.text == "MSG")
    }
}
