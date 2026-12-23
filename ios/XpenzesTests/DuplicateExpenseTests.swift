import Foundation
import Testing
@testable import Xpenzes

/// specs/duplicate-expense.md
@Suite("Duplicate expense")
struct DuplicateExpenseTests {
    struct File: Decodable {
        struct Share: Decodable { let id: String; let units: Int }
        struct Expected: Decodable { let payer: String?; let involved: [String]; let customUnits: [String: Int]? }
        struct Case: Decodable {
            let name: String; let payer: String?; let shares: [Share]; let members: [String]; let me: String?; let expected: Expected
        }
        let form: [Case]
    }

    @Test("rules 3-4: duplicateExpense.json")
    func fixture() throws {
        for c in try Fixtures.decode(File.self, from: "duplicateExpense.json").form {
            let got = ExpenseCopy.form(payer: c.payer, shares: c.shares.map { ($0.id, $0.units) }, members: c.members, me: c.me)
            #expect(got == .init(payer: c.expected.payer, involved: c.expected.involved, customUnits: c.expected.customUnits), "\(c.name)")
        }
    }

    private let a = UUID(), b = UUID()

    private func source(_ amount: String, _ currency: Currency, _ shares: [(UUID, String)], pending: Bool = false,
                        category: String? = "transport") -> AddExpenseAPI.Existing {
        .init(description: "Pizza", amount: Decimal(string: amount)!, currency: currency, rate: Decimal(string: "0.0071"),
              paidBy: b, category: category, receiptPath: "g/r.jpg",
              shares: shares.map { (userID: $0.0, amount: Decimal(string: $0.1)!) }, isPending: pending)
    }

    @MainActor private func copy(_ e: AddExpenseAPI.Existing, group: UUID = UUID()) -> AddExpenseModel {
        let m = AddExpenseModel(groupID: group, expenseID: nil, copyFrom: 7)
        m.members = [.init(id: a, fullName: "A"), .init(id: b, fullName: "B")]
        m.applyCopy(of: e, me: a)
        return m
    }

    @Test("rule 2: what the copy carries over, and what it doesn't") @MainActor
    func fills() {
        let m = copy(source("1000", .jpy, [(a, "700"), (b, "300")]))
        #expect(!m.isEditing)
        #expect(m.description == "Pizza" && m.amountText == "1000" && m.currency == .jpy)
        #expect(m.paidBy == b)
        #expect(m.category == "transport", "kept, not guessed from the description")
        #expect(m.mode == .custom && m.customAmounts == [a: "700", b: "300"])
        #expect(m.remaining == 0)
        #expect(m.receiptJPEG == nil && m.frequency == .none && !m.taxEnabled && !m.isPending)
        // Today's rate, not the saved one.
        #expect(m.rateToUSD(today: .fallback) == RatesToUSD.fallback.rate(for: .jpy))
    }

    @Test("expense-notes.md rule 11: the note is copied") @MainActor
    func copiesNote() {
        var original = source("10", .usd, [(a, "5"), (b, "5")])
        #expect(copy(original).note.isEmpty)
        original.note = "Booking 1234"
        #expect(copy(original).note == "Booking 1234")
    }

    @Test("rule 2: a pending expense copies as pending, and the switch can be turned off") @MainActor
    func pending() {
        let m = copy(source("10", .usd, [(a, "5"), (b, "5")], pending: true))
        #expect(m.isPending && m.mode == .equal && m.amountText == "10.00")
        m.isPending = false
        #expect(!m.isPending)
    }

    @Test("rule 5: the group's draft is left alone") @MainActor
    func draftUntouched() {
        let group = UUID()
        var draft = ExpenseDraft()
        draft.description = "Half-typed"
        draft.save(group)
        defer { ExpenseDraft.clear(group) }
        let m = copy(source("10", .usd, [(a, "5"), (b, "5")]), group: group)
        m.description = "Changed"
        #expect(ExpenseDraft.load(group) == draft)
    }
}
