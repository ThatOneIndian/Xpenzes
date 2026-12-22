import Foundation
import Testing
@testable import Xpenzes

/// shared/fixtures/customSplit.json (specs/add-expense.md rules 14-16).
@Suite("Custom split fixture")
struct CustomSplitTests {
    struct File: Decodable {
        struct Remaining: Decodable {
            let name: String; let amount: String; let currency: String
            let involved: [String]; let custom: [String: String]; let expected: [String: String]?
        }
        struct PercentCase: Decodable {
            struct Err: Decodable { let code: String; let remaining: String? }
            let name: String; let amount: String; let currency: String; let tax: String?
            let members: [String]; let involved: [String]; let percents: [String: String]
            let expected: [String: String]?; let error: Err?
        }
        struct PercentRemaining: Decodable {
            let name: String; let involved: [String]; let percents: [String: String]; let expected: [String: String]?
        }
        struct SharesCase: Decodable {
            let name: String; let amount: String; let currency: String; let tax: String?
            let members: [String]; let involved: [String]; let shares: [String: String]
            let expected: [String: String]?; let error: String?
        }
        struct ShareText: Decodable { let text: String; let currency: String; let expected: String? }
        struct CustomCase: Decodable {
            let name: String; let amount: String; let currency: String; let tax: String?
            let members: [String]; let involved: [String]; let custom: [String: String]
            let remaining: String; let expected: [String: String]?; let error: String?
        }
        let shareText: [ShareText]
        let customSplit: [CustomCase]
        let splitRemaining: [Remaining]
        let sharesSplit: [SharesCase]
        let percentSplit: [PercentCase]
        let percentSplitRemaining: [PercentRemaining]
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

    @Test func shareText() {
        for c in file.shareText {
            #expect(ExpenseMath.evaluatedShareText(c.text, currency: Currency(code: c.currency)) == c.expected, "\(c.text)")
        }
    }

    @Test func customSplit() {
        for c in file.customSplit {
            let currency = Currency(code: c.currency)
            let left = ExpenseMath.remaining(amountText: c.amount, customAmounts: c.custom, involved: c.involved, currency: currency)
            #expect(left == Money.parse(c.remaining)!, "\(c.name)")
            let error = ExpenseMath.validate(description: "x", amountText: c.amount, involved: c.involved, mode: .custom,
                                             customAmounts: c.custom, currency: currency, taxText: c.tax)
            switch c.error {
            case "invalidShare": #expect(error == .invalidShare, "\(c.name)")
            case "negativeShare": #expect(error == .negativeShare, "\(c.name)")
            case "unbalanced": #expect(error == .unbalanced(remaining: left, currency: currency), "\(c.name)")
            default:
                #expect(error == nil, "\(c.name)")
                let units = ExpenseMath.totalUnits(amount: Money.parse(c.amount)!, taxPercent: ExpenseMath.taxPercent(c.tax) ?? nil,
                                                   currency: currency)
                let rows = ExpenseMath.splitsForSave(memberIDs: c.members, involved: Set(c.involved), mode: .custom,
                                                     customAmounts: c.custom, totalUnits: units, currency: currency)
                let got = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, ExpenseMath.text($0.amount, currency)) })
                #expect(got == c.expected, "\(c.name)")
                #expect(rows.reduce(Decimal(0)) { $0 + $1.amount } == ExpenseMath.decimal(units: units, currency: currency))
            }
        }
    }

    @Test @MainActor func operatorKeysAndLeavingAShare() {
        let model = AddExpenseModel(groupID: UUID(), expenseID: 1)
        let (a, b) = (UUID(), UUID())
        model.customAmounts[a] = "10"
        model.insert(.plus, into: .share(a))
        model.evaluate(.share(a))
        #expect(model.customAmounts[a] == "10+")
        model.customAmounts[a]? += "1"
        model.evaluate(.share(a))
        #expect(model.customAmounts[a] == "11.00")
        #expect(model.customAmounts[b] == nil)
        #expect(model.amountText.isEmpty)
    }

    @Test func percentSplit() {
        for c in file.percentSplit {
            let currency = Currency(code: c.currency)
            let error = ExpenseMath.validate(description: "x", amountText: c.amount, involved: c.involved, mode: .percent,
                                             customAmounts: [:], currency: currency, taxText: c.tax, percents: c.percents)
            switch c.error?.code {
            case "invalidPercent": #expect(error == .invalidPercent, "\(c.name)")
            case "unbalancedPercent":
                #expect(error == .unbalancedPercent(remaining: Money.parse(c.error?.remaining)!), "\(c.name)")
            default:
                #expect(error == nil, "\(c.name)")
                let tax = ExpenseMath.taxPercent(c.tax) ?? nil
                let units = ExpenseMath.totalUnits(amount: Money.parse(c.amount)!, taxPercent: tax, currency: currency)
                let rows = ExpenseMath.splitsForSave(memberIDs: c.members, involved: Set(c.involved), mode: .percent,
                                                     customAmounts: [:], totalUnits: units, currency: currency, percents: c.percents)
                let got = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, ExpenseMath.text($0.amount, currency)) })
                #expect(got == c.expected, "\(c.name)")
                #expect(rows.reduce(Decimal(0)) { $0 + $1.amount } == ExpenseMath.decimal(units: units, currency: currency))
            }
        }
    }

    /// Rule 17.
    @Test func sharesSplit() {
        for c in file.sharesSplit {
            let currency = Currency(code: c.currency)
            let error = ExpenseMath.validate(description: "x", amountText: c.amount, involved: c.involved, mode: .shares,
                                             customAmounts: [:], currency: currency, taxText: c.tax, shareCounts: c.shares)
            switch c.error {
            case "invalidShareCount": #expect(error == .invalidShareCount, "\(c.name)")
            case "noShares": #expect(error == .noShares, "\(c.name)")
            default:
                #expect(error == nil, "\(c.name)")
                let units = ExpenseMath.totalUnits(amount: Money.parse(c.amount)!, taxPercent: ExpenseMath.taxPercent(c.tax) ?? nil, currency: currency)
                let rows = ExpenseMath.splitsForSave(memberIDs: c.members, involved: Set(c.involved), mode: .shares,
                                                     customAmounts: [:], totalUnits: units, currency: currency, shareCounts: c.shares)
                let got = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, ExpenseMath.text($0.amount, currency)) })
                #expect(got == c.expected, "\(c.name)")
                #expect(rows.reduce(Decimal(0)) { $0 + $1.amount } == ExpenseMath.decimal(units: units, currency: currency))
            }
        }
    }

    @Test("total shares: blank = 1, invalid = 0, only members involved")
    func totalShares() {
        #expect(ExpenseMath.totalShares(["a": "2"], involved: ["a", "b", "c"]) == 4)
        #expect(ExpenseMath.totalShares(["a": "2", "b": "0,5", "c": "x", "d": "9"], involved: ["a", "b", "c"]) == Decimal(string: "2.5")!)
        #expect(ExpenseMath.percentText(ExpenseMath.totalShares(["a": "0.5", "b": "0.5"], involved: ["a", "b"])) == "1")
    }

    @Test func percentSplitRemaining() {
        for c in file.percentSplitRemaining {
            let got = ExpenseMath.percentSplitRemaining(c.percents, involved: c.involved)
            #expect(got == c.expected, "\(c.name)")
            if let got {
                let left = ExpenseMath.remainingPercent(c.percents.merging(got) { _, new in new }, involved: c.involved)
                #expect(abs(left) < Decimal(string: "0.01")!, "\(c.name) leaves \(left)")
            }
        }
    }

    @Test("% preview: total × % until they add to 100, then nothing (the saved shares are shown)")
    func percentPreview() {
        #expect(ExpenseMath.percentPreview(["a": "66.67"], involved: ["a", "b"], totalUnits: 6000, currency: .usd)
                == ["a": Decimal(string: "40.00")!, "b": 0])
        #expect(ExpenseMath.percentPreview(["a": "60", "b": "30"], involved: ["a", "b"], totalUnits: 6000, currency: .usd)
                == ["a": 36, "b": 18])
        #expect(ExpenseMath.percentPreview(["a": "66.67", "b": "33.33"], involved: ["a", "b"], totalUnits: 6000, currency: .usd) == nil)
        #expect(ExpenseMath.percentPreview(["a": "50"], involved: ["a", "b"], totalUnits: 1000, currency: .jpy) == ["a": 500, "b": 0])
    }
}
