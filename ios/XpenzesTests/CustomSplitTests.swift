import Foundation
import Testing
@testable import Xpenzes

/// shared/fixtures/customSplit.json (specs/add-expense.md rule 14).
@Suite("Custom split fixture")
struct CustomSplitTests {
    struct File: Decodable {
        struct Remaining: Decodable {
            let name: String; let amount: String; let currency: String
            let involved: [String]; let custom: [String: String]; let expected: [String: String]?
        }
        let splitRemaining: [Remaining]
    }
    let file: File = try! Fixtures.decode(File.self, from: "customSplit.json")

    @Test func splitRemaining() {
        for c in file.splitRemaining {
            let got = ExpenseMath.splitRemaining(amountText: c.amount, customAmounts: c.custom, involved: c.involved,
                                                 currency: Currency(code: c.currency))
            #expect(got == c.expected, "\(c.name)")
            // Whatever it sets leaves the split balanced (within the 0.01 tolerance of rule 1).
            if let got {
                let merged = c.custom.merging(got) { _, new in new }
                let left = ExpenseMath.remaining(amountText: c.amount, customAmounts: merged, involved: c.involved,
                                                 currency: Currency(code: c.currency))
                #expect(abs(left) < Decimal(string: "0.01")!, "\(c.name) leaves \(left)")
            }
        }
    }
}
