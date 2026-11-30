import Foundation

/// Arithmetic typed into the expense amount (specs/add-expense.md rule 13): numbers joined by
/// + − × ÷ (also - * /), optional parentheses, × and ÷ before + and −. Exact `Decimal` maths,
/// never Double or NSExpression. Each number follows `Money.parseInput` ("." or "," decimal point,
/// at most 12 whole digits). No unary signs: "+5", "12+" and "12++3" are not expressions.
/// Fixture: shared/fixtures/amountMath.json.
enum AmountExpression {
    private enum Token: Equatable {
        case number(Decimal)
        case plus, minus, times, divide, open, close
    }

    /// True when the text is an expression rather than a plain number. A single leading "-" is the
    /// number's sign (a negative plain number), not an operator.
    static func hasOperator(_ text: String) -> Bool {
        let body = text.trimmingCharacters(in: .whitespaces)
        let rest = body.hasPrefix("-") ? body.dropFirst() : Substring(body)
        return rest.contains { "+-−*×/÷()".contains($0) }
    }

    /// The exact value, or nil for anything malformed, division by zero, or a result with more
    /// than `Money.maxIntegerDigits` whole digits.
    static func evaluate(_ text: String) -> Decimal? {
        guard let tokens = tokenize(text), !tokens.isEmpty else { return nil }
        var parser = Parser(tokens: tokens)
        guard let value = parser.expression(), parser.atEnd, !value.isNaN else { return nil }
        let limit = Decimal(sign: .plus, exponent: Money.maxIntegerDigits, significand: 1)
        guard abs(value) < limit else { return nil }
        return value
    }

    private static func tokenize(_ text: String) -> [Token]? {
        var tokens: [Token] = []
        var number = ""
        func flush() -> Bool {
            guard !number.isEmpty else { return true }
            defer { number = "" }
            guard let value = Money.parseInput(number) else { return false }
            tokens.append(.number(value))
            return true
        }
        for char in text {
            if char.isWhitespace { guard flush() else { return nil }; continue }
            if char.isASCII && (char.isNumber || char == "." || char == ",") { number.append(char); continue }
            guard flush() else { return nil }
            switch char {
            case "+": tokens.append(.plus)
            case "-", "−": tokens.append(.minus)
            case "*", "×": tokens.append(.times)
            case "/", "÷": tokens.append(.divide)
            case "(": tokens.append(.open)
            case ")": tokens.append(.close)
            default: return nil
            }
        }
        guard flush() else { return nil }
        return tokens
    }

    /// expression := term (("+" | "−") term)* ; term := factor (("×" | "÷") factor)* ;
    /// factor := number | "(" expression ")"
    private struct Parser {
        let tokens: [Token]
        var index = 0
        var atEnd: Bool { index == tokens.count }

        private mutating func take(_ token: Token) -> Bool {
            guard index < tokens.count, tokens[index] == token else { return false }
            index += 1
            return true
        }

        mutating func expression() -> Decimal? {
            guard var value = term() else { return nil }
            while true {
                if take(.plus) { guard let rhs = term() else { return nil }; value += rhs }
                else if take(.minus) { guard let rhs = term() else { return nil }; value -= rhs }
                else { return value }
            }
        }

        private mutating func term() -> Decimal? {
            guard var value = factor() else { return nil }
            while true {
                if take(.times) { guard let rhs = factor() else { return nil }; value *= rhs }
                else if take(.divide) {
                    guard let rhs = factor(), rhs != 0 else { return nil }
                    value /= rhs
                } else { return value }
            }
        }

        private mutating func factor() -> Decimal? {
            if take(.open) {
                guard let value = expression(), take(.close) else { return nil }
                return value
            }
            guard index < tokens.count, case .number(let value) = tokens[index] else { return nil }
            index += 1
            return value
        }
    }
}
