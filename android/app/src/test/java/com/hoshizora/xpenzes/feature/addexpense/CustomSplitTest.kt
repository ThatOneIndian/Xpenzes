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

/** shared/fixtures/customSplit.json (specs/add-expense.md rules 14-16). */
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

    @Test fun shareText() = file.getValue("shareText").jsonArray.map { it.jsonObject }.forEach { c ->
        val text = c.getValue("text").jsonPrimitive.content
        val expected = c["expected"]?.takeIf { it != JsonNull }?.jsonPrimitive?.content
        assertEquals(text, expected, ExpenseMath.evaluatedShareText(text, Currency.of(c.getValue("currency").jsonPrimitive.content)))
    }

    @Test fun customSplit() = file.getValue("customSplit").jsonArray.map { it.jsonObject }.forEach { c ->
        val name = c.getValue("name").jsonPrimitive.content
        val amount = c.getValue("amount").jsonPrimitive.content
        val currency = Currency.of(c.getValue("currency").jsonPrimitive.content)
        val tax = c["tax"]?.takeIf { it != JsonNull }?.jsonPrimitive?.content
        val members = c.getValue("members").jsonArray.map { it.jsonPrimitive.content }
        val involved = c.getValue("involved").jsonArray.map { it.jsonPrimitive.content }
        val custom = c.getValue("custom").jsonObject.mapValues { it.value.jsonPrimitive.content }
        val left = ExpenseMath.remaining(amount, custom, involved, currency)
        assertEquals(name, 0, BigDecimal(c.getValue("remaining").jsonPrimitive.content).compareTo(left))
        val error = ExpenseMath.validate("x", amount, involved, ExpenseMath.SplitMode.CUSTOM, custom, currency, tax)
        when (c["error"]?.takeIf { it != JsonNull }?.jsonPrimitive?.content) {
            "invalidShare" -> assertEquals(name, ExpenseMath.ValidationError.InvalidShare, error)
            "negativeShare" -> assertEquals(name, ExpenseMath.ValidationError.NegativeShare, error)
            "unbalanced" -> assertEquals(name, ExpenseMath.ValidationError.Unbalanced(left, currency), error)
            else -> {
                assertEquals(name, null, error)
                val units = ExpenseMath.totalUnits(BigDecimal(amount), (ExpenseMath.taxPercent(tax) as ExpenseMath.Tax.Ok).percent, currency)
                val rows = ExpenseMath.splitsForSave(members, involved.toSet(), ExpenseMath.SplitMode.CUSTOM, custom, units, currency)
                val expected = c.getValue("expected").jsonObject.mapValues { it.value.jsonPrimitive.content }
                assertEquals(name, expected, rows.associate { (id, a) -> id to ExpenseMath.text(a, currency) })
                assertEquals(name, 0, rows.fold(BigDecimal.ZERO) { acc, r -> acc + r.second }.compareTo(ExpenseMath.decimal(units, currency)))
            }
        }
    }

    @Test fun shareInput() {
        listOf("", "10", "10+", "10+1", "10-1", "10−1", "2×4,50", "(10+2)/2", "10 + 1").forEach { assertTrue(it, ExpenseMath.isShareInput(it)) }
        listOf("-", "-5", "−5", "1e3", "%", "abc").forEach { assertTrue(it, !ExpenseMath.isShareInput(it)) }
    }

    @Test fun percentSplit() = file.getValue("percentSplit").jsonArray.map { it.jsonObject }.forEach { c ->
        val name = c.getValue("name").jsonPrimitive.content
        val amount = c.getValue("amount").jsonPrimitive.content
        val currency = Currency.of(c.getValue("currency").jsonPrimitive.content)
        val tax = c["tax"]?.takeIf { it != JsonNull }?.jsonPrimitive?.content
        val members = c.getValue("members").jsonArray.map { it.jsonPrimitive.content }
        val involved = c.getValue("involved").jsonArray.map { it.jsonPrimitive.content }
        val percents = c.getValue("percents").jsonObject.mapValues { it.value.jsonPrimitive.content }
        val error = ExpenseMath.validate("x", amount, involved, ExpenseMath.SplitMode.PERCENT, emptyMap(), currency, tax, percents)
        val expectedError = c["error"]?.takeIf { it != JsonNull }?.jsonObject
        when (expectedError?.getValue("code")?.jsonPrimitive?.content) {
            "invalidPercent" -> assertEquals(name, ExpenseMath.ValidationError.InvalidPercent, error)
            "unbalancedPercent" -> assertEquals(name,
                ExpenseMath.ValidationError.UnbalancedPercent(BigDecimal(expectedError.getValue("remaining").jsonPrimitive.content)), error)
            else -> {
                assertEquals(name, null, error)
                val taxPct = (ExpenseMath.taxPercent(tax) as ExpenseMath.Tax.Ok).percent
                val units = ExpenseMath.totalUnits(BigDecimal(amount), taxPct, currency)
                val rows = ExpenseMath.splitsForSave(members, involved.toSet(), ExpenseMath.SplitMode.PERCENT, emptyMap(), units, currency, percents)
                val expected = c.getValue("expected").jsonObject.mapValues { it.value.jsonPrimitive.content }
                assertEquals(name, expected, rows.associate { (id, a) -> id to ExpenseMath.text(a, currency) })
                assertEquals(name, 0, rows.fold(BigDecimal.ZERO) { acc, r -> acc + r.second }.compareTo(ExpenseMath.decimal(units, currency)))
            }
        }
    }

    /** Rule 17. */
    @Test fun sharesSplit() = file.getValue("sharesSplit").jsonArray.map { it.jsonObject }.forEach { c ->
        val name = c.getValue("name").jsonPrimitive.content
        val amount = c.getValue("amount").jsonPrimitive.content
        val currency = Currency.of(c.getValue("currency").jsonPrimitive.content)
        val tax = c["tax"]?.takeIf { it != JsonNull }?.jsonPrimitive?.content
        val members = c.getValue("members").jsonArray.map { it.jsonPrimitive.content }
        val involved = c.getValue("involved").jsonArray.map { it.jsonPrimitive.content }
        val shares = c.getValue("shares").jsonObject.mapValues { it.value.jsonPrimitive.content }
        val error = ExpenseMath.validate("x", amount, involved, ExpenseMath.SplitMode.SHARES, emptyMap(), currency, tax, shareCounts = shares)
        when (c["error"]?.takeIf { it != JsonNull }?.jsonPrimitive?.content) {
            "invalidShareCount" -> assertEquals(name, ExpenseMath.ValidationError.InvalidShareCount, error)
            "noShares" -> assertEquals(name, ExpenseMath.ValidationError.NoShares, error)
            else -> {
                assertEquals(name, null, error)
                val units = ExpenseMath.totalUnits(BigDecimal(amount), (ExpenseMath.taxPercent(tax) as ExpenseMath.Tax.Ok).percent, currency)
                val rows = ExpenseMath.splitsForSave(members, involved.toSet(), ExpenseMath.SplitMode.SHARES, emptyMap(), units, currency, shareCounts = shares)
                val expected = c.getValue("expected").jsonObject.mapValues { it.value.jsonPrimitive.content }
                assertEquals(name, expected, rows.associate { (id, a) -> id to ExpenseMath.text(a, currency) })
                assertEquals(name, 0, rows.fold(BigDecimal.ZERO) { acc, r -> acc + r.second }.compareTo(ExpenseMath.decimal(units, currency)))
            }
        }
    }

    /** Blank = 1, invalid = 0, only members involved. */
    @Test fun totalShares() {
        fun total(texts: Map<String, String>, vararg ids: String) = ExpenseMath.percentText(ExpenseMath.totalShares(texts, ids.toList()))
        assertEquals("4", total(mapOf("a" to "2"), "a", "b", "c"))
        assertEquals("2.5", total(mapOf("a" to "2", "b" to "0,5", "c" to "x", "d" to "9"), "a", "b", "c"))
        assertEquals("1", total(mapOf("a" to "0.5", "b" to "0.5"), "a", "b"))
    }

    @Test fun percentSplitRemaining() = file.getValue("percentSplitRemaining").jsonArray.map { it.jsonObject }.forEach { c ->
        val name = c.getValue("name").jsonPrimitive.content
        val involved = c.getValue("involved").jsonArray.map { it.jsonPrimitive.content }
        val percents = c.getValue("percents").jsonObject.mapValues { it.value.jsonPrimitive.content }
        val expected = c["expected"]?.takeIf { it != JsonNull }?.jsonObject?.mapValues { it.value.jsonPrimitive.content }
        val got = ExpenseMath.percentSplitRemaining(percents, involved)
        assertEquals(name, expected, got)
        if (got != null) assertTrue("$name leaves", ExpenseMath.remainingPercent(percents + got, involved).abs() < BigDecimal("0.01"))
    }

    @Test fun percentPreview() {
        fun m(vararg p: Pair<String, String>) = p.associate { it.first to BigDecimal(it.second) }
        fun same(a: Map<String, BigDecimal>?, b: Map<String, BigDecimal>?) =
            a?.keys == b?.keys && a.orEmpty().all { (k, v) -> v.compareTo(b!!.getValue(k)) == 0 }
        assertTrue(same(m("a" to "40", "b" to "0"), ExpenseMath.percentPreview(mapOf("a" to "66.67"), listOf("a", "b"), 6000, Currency.USD)))
        assertTrue(same(m("a" to "36", "b" to "18"), ExpenseMath.percentPreview(mapOf("a" to "60", "b" to "30"), listOf("a", "b"), 6000, Currency.USD)))
        assertEquals(null, ExpenseMath.percentPreview(mapOf("a" to "66.67", "b" to "33.33"), listOf("a", "b"), 6000, Currency.USD))
        assertTrue(same(m("a" to "500", "b" to "0"), ExpenseMath.percentPreview(mapOf("a" to "50"), listOf("a", "b"), 1000, Currency.JPY)))
    }
}
