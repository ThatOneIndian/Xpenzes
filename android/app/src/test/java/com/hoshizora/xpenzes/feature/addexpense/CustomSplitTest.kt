package com.hoshizora.xpenzes.feature.addexpense

import com.hoshizora.xpenzes.Fixtures
import com.hoshizora.xpenzes.core.money.Currency
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.math.BigDecimal

/** shared/fixtures/customSplit.json (specs/add-expense.md rule 14). */
class CustomSplitTest {
    private val file = Fixtures.load("customSplit.json")

    @Test fun splitRemaining() = file.getValue("splitRemaining").jsonArray.map { it.jsonObject }.forEach { c ->
        val name = c.getValue("name").jsonPrimitive.content
        val amount = c.getValue("amount").jsonPrimitive.content
        val currency = Currency.of(c.getValue("currency").jsonPrimitive.content)
        val involved = c.getValue("involved").jsonArray.map { it.jsonPrimitive.content }
        val custom = c.getValue("custom").jsonObject.mapValues { it.value.jsonPrimitive.content }
        val expected = c["expected"]?.takeIf { it != JsonNull }?.jsonObject?.mapValues { it.value.jsonPrimitive.content }
        val got = ExpenseMath.splitRemaining(amount, custom, involved, currency)
        assertEquals(name, expected, got)
        if (got != null) {
            val left = ExpenseMath.remaining(amount, custom + got, involved, currency)
            assertTrue("$name leaves $left", left.abs() < BigDecimal("0.01"))
        }
    }
}
