import Foundation
import Testing
@testable import Xpenzes

/// specs/expense-notes.md
@Suite("Expense notes")
struct ExpenseNoteTests {
    @Test("rule 2: trims the ends, keeps inner line breaks")
    func trims() {
        #expect(ExpenseNote.trimmed("  Booking 1234\nAsk for Ken \u{200B}\u{3000}") == "Booking 1234\nAsk for Ken")
        #expect(ExpenseNote.trimmed(" \n\t") == "")
    }

    @Test("rule 2: 1000 code points after trimming")
    func limit() {
        #expect(!ExpenseNote.isTooLong(String(repeating: "💸", count: 1000) + "  "))
        #expect(ExpenseNote.isTooLong(String(repeating: "x", count: 1001)))
        #expect(!ExpenseNote.isTooLong(""))
    }

    @Test("rule 3: the note key is always sent, so an empty note clears the saved one")
    func payload() throws {
        let payload = AddExpenseAPI.ExpensePayload(
            group_id: UUID(), paid_by: UUID(), description: "Dinner", amount: "60.00", currency: "USD",
            exchange_rate_to_usd: "1", category: "food", receipt_path: nil, note: "")
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any])
        #expect(json["note"] as? String == "")
        #expect(json["is_pending"] == nil)
    }

    @Test("rule 5: drafts from before notes still decode")
    func oldDraft() throws {
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(ExpenseDraft())) as? [String: Any])
        object["note"] = nil
        let draft = try JSONDecoder().decode(ExpenseDraft.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(draft.note == nil)
    }

    @Test("rule 2: the form flags a note that is too long")
    @MainActor func flagsTooLong() {
        let model = AddExpenseModel(groupID: UUID(), expenseID: nil)
        model.note = String(repeating: "x", count: 1001)
        #expect(model.isNoteTooLong)
        model.note = "ok"
        #expect(!model.isNoteTooLong)
    }
}
