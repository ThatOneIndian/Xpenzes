import Foundation
import Testing
@testable import Xpenzes

/// shared/fixtures/splitMath.json
@Suite("Split math fixture")
struct SplitMathFixtureTests {
    struct File: Decodable {
        struct Case: Decodable {
            let name: String
            let totalUnits: Int
            let weights: [[String]]
            let expected: [String: Int]
        }
        let cases: [Case]
    }

    @Test func allCases() throws {
        let file = try Fixtures.decode(File.self, from: "splitMath.json")
        for c in file.cases {
            let weights = c.weights.map { (id: $0[0], weight: Money.parse($0[1])!) }
            #expect(ExpenseMath.splitUnitsByWeight(c.totalUnits, weights) == c.expected, "\(c.name)")
        }
    }
}

@Suite("Expense math")
struct ExpenseMathTests {
    let members = ["a", "b", "c"]

    @Test("acceptance 1: Pizza 10.00 three ways -> 3.34 / 3.33 / 3.33")
    func pizza() {
        let total = ExpenseMath.totalUnits(amount: 10, taxPercent: nil, currency: .usd)
        let splits = ExpenseMath.splitsForSave(memberIDs: members, involved: Set(members), mode: .equal,
                                               customAmounts: [:], totalUnits: total, currency: .usd)
        #expect(splits.map(\.amount) == [Decimal(string: "3.34")!, Decimal(string: "3.33")!, Decimal(string: "3.33")!])
    }

    @Test("acceptance 2: 1000 JPY three ways -> 334 / 333 / 333")
    func yen() {
        let total = ExpenseMath.totalUnits(amount: 1000, taxPercent: nil, currency: .jpy)
        #expect(total == 1000)
        let splits = ExpenseMath.splitsForSave(memberIDs: members, involved: Set(members), mode: .equal,
                                               customAmounts: [:], totalUnits: total, currency: .jpy)
        #expect(splits.map(\.amount) == [334, 333, 333])
        #expect(ExpenseMath.text(1000, .jpy) == "1000")
    }

    @Test("acceptance 3: custom 33.33/33.33/33.34 + 8.25% tax -> total 108.25, shares sum exactly")
    func customWithTax() {
        let custom = ["a": "33.33", "b": "33.33", "c": "33.34"]
        #expect(ExpenseMath.validate(description: "Dinner", amountText: "100", involved: members, mode: .custom,
                                     customAmounts: custom, currency: .usd) == nil)
        let total = ExpenseMath.totalUnits(amount: 100, taxPercent: Decimal(string: "8.25"), currency: .usd)
        #expect(total == 10825)
        let splits = ExpenseMath.splitsForSave(memberIDs: members, involved: Set(members), mode: .custom,
                                               customAmounts: custom, totalUnits: total, currency: .usd)
        #expect(splits.reduce(Decimal(0)) { $0 + $1.amount } == Decimal(string: "108.25")!)
        #expect(splits.map(\.amount) == [Decimal(string: "36.08")!, Decimal(string: "36.08")!, Decimal(string: "36.09")!])
    }

    @Test("acceptance 5: unbalanced custom split reports what's left")
    func unbalanced() {
        let error = ExpenseMath.validate(description: "x", amountText: "10", involved: members, mode: .custom,
                                         customAmounts: ["a": "3", "b": "3"], currency: .usd)
        #expect(error == .unbalanced(remaining: 4, currency: .usd))
        #expect(error?.title == "Unbalanced Split")
        #expect(error?.message.hasSuffix("Remaining: $4.00") == true)
    }

    @Test("rule 1: validation order")
    func validationOrder() {
        #expect(ExpenseMath.validate(description: " ", amountText: "5", involved: members, mode: .equal, customAmounts: [:], currency: .usd) == .missingInfo)
        #expect(ExpenseMath.validate(description: "x", amountText: "abc", involved: members, mode: .equal, customAmounts: [:], currency: .usd) == .invalidAmount)
        #expect(ExpenseMath.validate(description: "x", amountText: "-2", involved: members, mode: .equal, customAmounts: [:], currency: .usd) == .invalidAmount)
        #expect(ExpenseMath.validate(description: "x", amountText: "5", involved: [], mode: .equal, customAmounts: [:], currency: .usd) == .noMembers)
        // Within one cent is fine.
        #expect(ExpenseMath.validate(description: "x", amountText: "10", involved: ["a", "b"], mode: .custom,
                                     customAmounts: ["a": "5", "b": "4.99"], currency: .usd) == nil)
    }

    @Test("rule 5: every member gets a row; uninvolved get 0; extra cent follows member order")
    func everyMember() {
        let total = ExpenseMath.totalUnits(amount: Decimal(string: "0.05")!, taxPercent: nil, currency: .usd)
        let splits = ExpenseMath.splitsForSave(memberIDs: ["a", "b", "c", "d"], involved: ["d", "b"], mode: .equal,
                                               customAmounts: [:], totalUnits: total, currency: .usd)
        #expect(splits.map(\.id) == ["a", "b", "c", "d"])
        #expect(splits.map(\.amount) == [0, Decimal(string: "0.03")!, 0, Decimal(string: "0.02")!])
    }

    @Test func taxRoundsHalfUp() {
        // 9.99 * 1.085 = 10.83915 -> 1084 cents
        #expect(ExpenseMath.totalUnits(amount: Decimal(string: "9.99")!, taxPercent: Decimal(string: "8.5"), currency: .usd) == 1084)
        // 0.005 rounds up to 1 cent
        #expect(ExpenseMath.totalUnits(amount: Decimal(string: "0.005")!, taxPercent: nil, currency: .usd) == 1)
    }

    @Test func editModeEqualDetection() {
        #expect(ExpenseMath.looksEqual([334, 333, 333]))
        #expect(!ExpenseMath.looksEqual([500, 250]))
        #expect(!ExpenseMath.looksEqual([]))
    }
}

@Suite("Expense draft")
struct ExpenseDraftTests {
    @Test("acceptance 4: draft round-trips per group and clears")
    func roundTrip() {
        let defaults = UserDefaults(suiteName: "draft-\(UUID())")!
        let group = UUID(), other = UUID()
        var draft = ExpenseDraft()
        draft.description = "Pizza"
        draft.amount = "10.00"
        draft.splitMode = .custom
        draft.customSplits = ["x": "5"]
        draft.frequency = .monthly
        draft.save(group, defaults: defaults)
        #expect(ExpenseDraft.load(group, defaults: defaults) == draft)
        #expect(ExpenseDraft.load(other, defaults: defaults) == nil)
        #expect(ExpenseDraft.key(group) == "@expense_draft_\(group.uuidString.lowercased())")
        ExpenseDraft.clear(group, defaults: defaults)
        #expect(ExpenseDraft.load(group, defaults: defaults) == nil)
    }
}
