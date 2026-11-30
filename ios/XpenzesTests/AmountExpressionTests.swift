import Foundation
import Testing
@testable import Xpenzes

/// shared/fixtures/amountMath.json (specs/add-expense.md rule 13).
@Suite("Amount maths fixture")
struct AmountExpressionTests {
    struct File: Decodable {
        struct Eval: Decodable { let expr: String; let currency: String; let expected: String? }
        struct Op: Decodable { let text: String; let expected: Bool }
        let evaluate: [Eval]
        let hasOperator: [Op]
    }
    let file: File = try! Fixtures.decode(File.self, from: "amountMath.json")

    @Test func evaluate() {
        for c in file.evaluate {
            let currency = Currency(code: c.currency)
            let got = AmountExpression.evaluate(c.expr).map { Money.round($0, to: currency) }
            #expect(got == c.expected.flatMap(Money.parse), "\(c.expr)")
        }
    }

    @Test func hasOperator() {
        for c in file.hasOperator { #expect(AmountExpression.hasOperator(c.text) == c.expected, "\(c.text)") }
    }

    @Test("the amount field: expressions validate and total like the typed result")
    func amountFieldUsesTheResult() {
        let ids = ["a", "b"]
        #expect(ExpenseMath.validate(description: "Dinner", amountText: "12.50+7.50", involved: ids, mode: .equal,
                                     customAmounts: [:], currency: .usd) == nil)
        #expect(ExpenseMath.validate(description: "Dinner", amountText: "12+", involved: ids, mode: .equal,
                                     customAmounts: [:], currency: .usd) == .invalidAmount)
        #expect(ExpenseMath.validate(description: "Dinner", amountText: "5-5", involved: ids, mode: .equal,
                                     customAmounts: [:], currency: .usd) == .invalidAmount)
        #expect(ExpenseMath.validate(description: "Dinner", amountText: "10/0", involved: ids, mode: .equal,
                                     customAmounts: [:], currency: .usd) == .invalidAmount)
        // 10/3 is 3.33 (the field's value once it loses focus), then 8.25% tax on that.
        #expect(ExpenseMath.amount("10/3", currency: .usd) == Decimal(string: "3.33"))
        #expect(ExpenseMath.evaluatedText("10/3", currency: .usd) == "3.33")
        #expect(ExpenseMath.evaluatedText("500+300", currency: .jpy) == "800")
        #expect(ExpenseMath.evaluatedText("12.5", currency: .usd) == nil)
        #expect(ExpenseMath.evaluatedText("12+", currency: .usd) == nil)
        #expect(ExpenseMath.evaluatedText("5-10", currency: .usd) == nil)
        #expect(ExpenseMath.remaining(amountText: "40+20", customAmounts: ["a": "15"], involved: ids, currency: .usd)
                == Decimal(45))
    }
}
