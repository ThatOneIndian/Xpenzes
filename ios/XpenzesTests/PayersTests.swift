import Foundation
import Testing
@testable import Xpenzes

/// shared/fixtures/payers.json and the rest of specs/multiple-payers.md.
@Suite("Several payers")
struct PayersTests {
    struct File: Decodable {
        struct Expected: Decodable { let paidBy: String; let payers: [[String]]? }
        struct Failure: Decodable { let code: String; let remaining: String? }
        struct Case: Decodable {
            let name: String; let members: [String]; let total: String; let currency: String
            let texts: [String: String]; let expected: Expected?; let error: Failure?
        }
        let cases: [Case]
    }

    @Test func fixture() throws {
        let file = try Fixtures.decode(File.self, from: "payers.json")
        #expect(file.cases.count >= 14)
        for c in file.cases {
            let currency = Currency(code: c.currency)
            let total = try #require(Money.parse(c.total))
            let got = Payers.resolve(c.texts, members: c.members, total: total, currency: currency)
            if let expected = c.expected {
                let ok = try got.get()
                #expect(ok.paidBy == expected.paidBy, "\(c.name)")
                #expect(ok.payers.map { [$0.id, ExpenseMath.text($0.amount, currency)] } == expected.payers ?? [], "\(c.name)")
            } else if c.error?.code == "invalid" {
                #expect(got == .failure(.invalid), "\(c.name)")
            } else {
                let left = try #require(Money.parse(c.error?.remaining))
                #expect(got == .failure(.unbalanced(remaining: left, currency: currency)), "\(c.name)")
                #expect(Payers.remaining(c.texts, members: c.members, total: total, currency: currency) == left, "\(c.name)")
            }
        }
    }

    @Test func messages() {
        let problem = Payers.Problem.unbalanced(remaining: 1000, currency: .jpy)
        #expect(problem.title == "Check Who Paid")
        #expect(problem.message == "The amounts paid don't add up to the total. Remaining: \u{A5}1000")
    }

    /// Rule 12: a missing key would make the server think an older app is saving.
    @Test func payloadAlwaysSaysWhoPaid() throws {
        let a = UUID()
        var payload = AddExpenseAPI.ExpensePayload(group_id: UUID(), paid_by: a, description: "x", amount: "10.00", currency: "USD",
                                                   exchange_rate_to_usd: "1", category: "general", receipt_path: nil)
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any])
        #expect(json["payers"] is NSNull)
        #expect(json["receipt_path"] == nil && json["is_pending"] == nil)
        #expect(Set(json.keys) == ["group_id", "paid_by", "description", "amount", "currency", "exchange_rate_to_usd", "category", "payers"])
        payload.payers = [PayerRow(user_id: a, amount_paid: "6.00"), PayerRow(user_id: UUID(), amount_paid: "4.00")]
        json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any])
        #expect((json["payers"] as? [[String: String]])?.map { $0["amount_paid"] } == ["6.00", "4.00"])
    }

    @Test func groupScreen() {
        let alex = GroupMember(id: 1, userID: UUID(), fullName: "Alex Kim")
        let sam = GroupMember(id: 2, userID: UUID(), fullName: "Sam Lee")
        var e = GroupExpense(id: 1, paidBy: alex.userID, description: "Dinner", amount: 10, currency: .usd, category: "food",
                             receiptPath: nil, createdAt: .now, createdBy: sam.userID)
        #expect(GroupDetailLogic.payerLabel(e, mainPayer: "Alex") == "Alex")
        #expect(e.paidAmounts == [ExpensePayer(userID: alex.userID, amount: 10)])
        #expect(GroupDetailLogic.addedByText(e, members: [alex, sam], me: alex.userID) == "Added by Sam")
        e.payers = [ExpensePayer(userID: alex.userID, amount: 6), ExpensePayer(userID: sam.userID, amount: 4)]
        #expect(GroupDetailLogic.payerLabel(e, mainPayer: "Alex") == "Alex +1")
        #expect(GroupDetailLogic.filter([e], members: [alex, sam], query: "sam", category: nil).count == 1)
        #expect(GroupDetailLogic.canManage(e, me: sam.userID, owner: nil))
        #expect(!GroupDetailLogic.canManage(e, me: UUID(), owner: nil))
        #expect(GroupDetailLogic.addedByText(e, members: [alex, sam], me: alex.userID) == nil)
    }
}
