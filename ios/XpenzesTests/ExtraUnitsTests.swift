import Foundation
import Testing
@testable import Xpenzes

/// shared/fixtures/extraUnits.json, specs/add-expense.md rule 18
@Suite("Extra units")
@MainActor
struct ExtraUnitsTests {
    struct File: Decodable {
        struct Turn: Decodable { let name: String; let members: [String]; let extra: [String: String]; let expected: [String] }
        struct Split: Decodable {
            let name: String; let members: [String]; let involved: [String]; let extra: [String: String]; let mode: String
            let weights: [String: String]?; let totalUnits: Int; let expected: [String: Int]
        }
        struct Finalize: Decodable {
            let name: String; let members: [String]; let extra: [String: String]; let oldShares: [String: Int]
            let finalTotalUnits: Int; let expected: [String: Int]
        }
        struct Saved: Decodable {
            let name: String; let saved: [String: Int]; let involved: [String]; let totalUnits: Int; let expected: [String: Int]
        }
        let turnOrder: [Turn]
        let splits: [Split]
        let finalize: [Finalize]
        let savedEqual: [Saved]
    }

    let file: File
    init() throws { file = try Fixtures.decode(File.self, from: "extraUnits.json") }

    private func extras(_ extra: [String: String]) -> ExtraUnits {
        ExtraUnits(byCurrency: ["USD": extra.mapValues { Decimal(string: $0)! }])
    }

    private func units(_ rows: [(id: String, amount: Decimal)]) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: rows.map { ($0.id, NSDecimalNumber(decimal: $0.amount * 100).intValue) })
    }

    @Test func turnOrder() {
        #expect(!file.turnOrder.isEmpty)
        for c in file.turnOrder {
            #expect(extras(c.extra).turnOrder(c.members, currency: .usd) == c.expected, "\(c.name)")
            #expect(extras(c.extra).turnOrder(c.members, currency: .jpy) == c.members, "another currency has its own turns")
        }
    }

    @Test func splits() {
        #expect(!file.splits.isEmpty)
        for c in file.splits {
            let rows = ExpenseMath.splitsForSave(memberIDs: c.members, involved: Set(c.involved), mode: c.mode == "equal" ? .equal : .shares,
                                                 customAmounts: [:], totalUnits: c.totalUnits, currency: .usd,
                                                 shareCounts: c.weights ?? [:],
                                                 turnOrder: extras(c.extra).turnOrder(c.members, currency: .usd))
            #expect(rows.map(\.id) == c.members, "\(c.name): rows stay in member order")
            #expect(units(rows) == c.expected, "\(c.name)")
        }
    }

    @Test func finalize() {
        #expect(!file.finalize.isEmpty)
        for c in file.finalize {
            let result = ExpenseMath.finalizeShares(c.members.map { ($0, c.oldShares[$0]!) }, finalTotalUnits: c.finalTotalUnits,
                                                    turnOrder: extras(c.extra).turnOrder(c.members, currency: .usd))
            #expect(result == c.expected, "\(c.name)")
        }
    }

    @Test func savedEqual() {
        #expect(!file.savedEqual.isEmpty)
        for c in file.savedEqual {
            let rows = ExpenseMath.splitsForSave(memberIDs: c.involved, involved: Set(c.involved), mode: .equal, customAmounts: [:],
                                                 totalUnits: c.totalUnits, currency: .usd,
                                                 savedEqual: SavedEqualShares(currency: .usd, units: c.saved))
            #expect(units(rows) == c.expected, "\(c.name)")
        }
    }

    @Test("the form previews by turn, and an edit keeps its cent until the total changes")
    func form() {
        let ids = [UUID(), UUID(), UUID()]
        let model = AddExpenseModel(groupID: UUID(), expenseID: 1)
        model.members = ids.map { AddExpenseAPI.Member(id: $0, fullName: "x") }
        model.extraUnits = ExtraUnits(byCurrency: ["USD": [ids[0].uuidString: 1, ids[1].uuidString: 0, ids[2].uuidString: -1]])
        func preview() -> [Decimal] { ids.map { model.previewShares[$0] ?? 0 } }
        let low = Decimal(string: "3.33")!, high = Decimal(string: "3.34")!

        model.apply(AddExpenseAPI.Existing(description: "Pizza", amount: 10, currency: .usd, rate: 1, paidBy: ids[0], category: "food",
                                           receiptPath: nil, shares: [(ids[0], low), (ids[1], high), (ids[2], low)]))
        model.description = "Pizza night"
        #expect(preview() == [low, high, low])
        model.amountText = "10.03"
        #expect(preview() == [high, high, Decimal(string: "3.35")!])
        model.amountText = "10.00"
        #expect(preview() == [low, high, low])
        model.mode = .custom
        model.customAmounts = [:]
        #expect(model.splitRemainingResult?[ids[2]] == "3.34")
    }

    @Test("receipt ties go by turn")
    func receipt() {
        let items = [ReceiptItem(name: "Pizza", price: 10, assigned: ["a", "b", "c"])]
        func split(_ order: [String]) -> [String: Int] {
            units(ReceiptLogic.split(items: items, tax: 0, tip: 0, distribution: .proportional, currency: .usd, turnOrder: order).shares)
        }
        #expect(split([]) == ["a": 334, "b": 333, "c": 333])
        #expect(split(["c", "a", "b"]) == ["a": 333, "b": 333, "c": 334])
    }
}
