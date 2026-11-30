package com.hoshizora.xpenzes.core.money

import com.hoshizora.xpenzes.Fixtures
import com.hoshizora.xpenzes.feature.addexpense.ExpenseMath
import com.hoshizora.xpenzes.feature.addexpense.ExpenseMath.SplitMode
import com.hoshizora.xpenzes.feature.addexpense.ExpenseMath.ValidationError
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.math.BigDecimal

/** shared/fixtures/amountMath.json (specs/add-expense.md rule 13). */
class AmountExpressionTest {
    private val file = Fixtures.load("amountMath.json")

    @Test fun evaluate() = file.getValue("evaluate").jsonArray.map { it.jsonObject }.forEach { c ->
        val expr = c.getValue("expr").jsonPrimitive.content
        val currency = Currency.of(c.getValue("currency").jsonPrimitive.content)
        val expected = c["expected"]?.takeIf { it != JsonNull }?.jsonPrimitive?.content?.let { BigDecimal(it) }
        val got = AmountExpression.evaluate(expr)?.let { Money.round(it, currency) }
        assertEquals(expr, expected, got)
    }

    @Test fun hasOperator() = file.getValue("hasOperator").jsonArray.map { it.jsonObject }.forEach { c ->
        val text = c.getValue("text").jsonPrimitive.content
        assertEquals(text, c.getValue("expected").jsonPrimitive.boolean, AmountExpression.hasOperator(text))
    }

    @Test fun amountFieldUsesTheResult() {
        val ids = listOf("a", "b")
        assertNull(ExpenseMath.validate("Dinner", "12.50+7.50", ids, SplitMode.EQUAL, emptyMap(), Currency.USD))
        listOf("12+", "5-5", "10/0").forEach {
            assertEquals(it, ValidationError.InvalidAmount, ExpenseMath.validate("Dinner", it, ids, SplitMode.EQUAL, emptyMap(), Currency.USD))
        }
        assertEquals(BigDecimal("3.33"), ExpenseMath.amount("10/3", Currency.USD))
        assertEquals("3.33", ExpenseMath.evaluatedText("10/3", Currency.USD))
        assertEquals("800", ExpenseMath.evaluatedText("500+300", Currency.JPY))
        assertNull(ExpenseMath.evaluatedText("12.5", Currency.USD))
        assertNull(ExpenseMath.evaluatedText("12+", Currency.USD))
        assertNull(ExpenseMath.evaluatedText("5-10", Currency.USD))
        assertEquals(0, BigDecimal(45).compareTo(ExpenseMath.remaining("40+20", mapOf("a" to "15"), ids, Currency.USD)))
    }
}
