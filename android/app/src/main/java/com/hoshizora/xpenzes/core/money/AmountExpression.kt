package com.hoshizora.xpenzes.core.money

import java.math.BigDecimal
import java.math.MathContext

/**
 * Arithmetic typed into the expense amount (specs/add-expense.md rule 13): numbers joined by
 * + − × ÷ (also - * /), optional parentheses, × and ÷ before + and −. Exact [BigDecimal] maths
 * (division to DECIMAL128), never Double. Each number follows [Money.parseInput] ("." or ","
 * decimal point, at most 12 whole digits). No unary signs: "+5", "12+" and "12++3" are not
 * expressions. Fixture: shared/fixtures/amountMath.json.
 */
object AmountExpression {
    private sealed interface Token {
        data class Num(val value: BigDecimal) : Token
        data object Plus : Token
        data object Minus : Token
        data object Times : Token
        data object Divide : Token
        data object Open : Token
        data object Close : Token
    }

    private val LIMIT = BigDecimal.TEN.pow(Money.MAX_INTEGER_DIGITS)

    /** True when the text is an expression rather than a plain number. A single leading "-" is the number's sign. */
    fun hasOperator(text: String): Boolean {
        val body = text.trim().let { if (it.startsWith("-")) it.drop(1) else it }
        return body.any { it in "+-−*×/÷()" }
    }

    /** The exact value, or null for anything malformed, division by zero, or more than 12 whole digits. */
    fun evaluate(text: String): BigDecimal? {
        val tokens = tokenize(text)?.takeIf { it.isNotEmpty() } ?: return null
        val parser = Parser(tokens)
        val value = parser.expression() ?: return null
        if (!parser.atEnd || value.abs() >= LIMIT) return null
        return value
    }

    private fun tokenize(text: String): List<Token>? {
        val tokens = mutableListOf<Token>()
        val number = StringBuilder()
        fun flush(): Boolean {
            if (number.isEmpty()) return true
            val value = Money.parseInput(number.toString()) ?: return false
            number.clear()
            tokens += Token.Num(value)
            return true
        }
        for (c in text) {
            if (c.isWhitespace()) { if (!flush()) return null; continue }
            if (c in '0'..'9' || c == '.' || c == ',') { number.append(c); continue }
            if (!flush()) return null
            tokens += when (c) {
                '+' -> Token.Plus
                '-', '−' -> Token.Minus
                '*', '×' -> Token.Times
                '/', '÷' -> Token.Divide
                '(' -> Token.Open
                ')' -> Token.Close
                else -> return null
            }
        }
        return if (flush()) tokens else null
    }

    /** expression := term (("+" | "−") term)* ; term := factor (("×" | "÷") factor)* ; factor := number | "(" expression ")" */
    private class Parser(private val tokens: List<Token>) {
        private var index = 0
        val atEnd get() = index == tokens.size

        private fun take(token: Token): Boolean {
            if (index < tokens.size && tokens[index] == token) { index++; return true }
            return false
        }

        fun expression(): BigDecimal? {
            var value = term() ?: return null
            while (true) {
                value = when {
                    take(Token.Plus) -> value + (term() ?: return null)
                    take(Token.Minus) -> value - (term() ?: return null)
                    else -> return value
                }
            }
        }

        private fun term(): BigDecimal? {
            var value = factor() ?: return null
            while (true) {
                value = when {
                    take(Token.Times) -> value.multiply(factor() ?: return null)
                    take(Token.Divide) -> {
                        val rhs = factor()?.takeIf { it.signum() != 0 } ?: return null
                        value.divide(rhs, MathContext.DECIMAL128)
                    }
                    else -> return value
                }
            }
        }

        private fun factor(): BigDecimal? {
            if (take(Token.Open)) {
                val value = expression() ?: return null
                return if (take(Token.Close)) value else null
            }
            val token = tokens.getOrNull(index) as? Token.Num ?: return null
            index++
            return token.value
        }
    }
}
