package com.hoshizora.xpenzes.feature.addexpense

import com.hoshizora.xpenzes.Fixtures
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.Money
import com.hoshizora.xpenzes.feature.addexpense.ExpenseMath.SplitMode
import com.hoshizora.xpenzes.feature.addexpense.ExpenseMath.ValidationError
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.math.BigDecimal

/** shared/fixtures/splitMath.json */
class SplitMathFixtureTest {
    @Test fun allCases() = Fixtures.load("splitMath.json").getValue("cases").jsonArray.map { it.jsonObject }.forEach { c ->
        val weights = c.getValue("weights").jsonArray.map { pair -> pair.jsonArray.let { it[0].jsonPrimitive.content to BigDecimal(it[1].jsonPrimitive.content) } }
        val expected = c.getValue("expected").jsonObject.mapValues { it.value.jsonPrimitive.long }
        assertEquals(c.getValue("name").jsonPrimitive.content, expected,
            ExpenseMath.splitUnitsByWeight(c.getValue("totalUnits").jsonPrimitive.long, weights))
    }
}

class ExpenseMathTest {
    private val members = listOf("a", "b", "c")
    private fun eq(expected: String, actual: BigDecimal) = assertEquals(0, BigDecimal(expected).compareTo(actual))

    @Test fun pizzaThreeWays() {
        val total = ExpenseMath.totalUnits(BigDecimal.TEN, null, Currency.USD)
        val s = ExpenseMath.splitsForSave(members, members.toSet(), SplitMode.EQUAL, emptyMap(), total, Currency.USD)
        listOf("3.34", "3.33", "3.33").zip(s).forEach { (e, r) -> eq(e, r.second) }
    }

    @Test fun yenThreeWays() {
        val total = ExpenseMath.totalUnits(BigDecimal(1000), null, Currency.JPY)
        assertEquals(1000L, total)
        val s = ExpenseMath.splitsForSave(members, members.toSet(), SplitMode.EQUAL, emptyMap(), total, Currency.JPY)
        listOf("334", "333", "333").zip(s).forEach { (e, r) -> eq(e, r.second) }
        assertEquals("1000", ExpenseMath.text(BigDecimal(1000), Currency.JPY))
    }

    @Test fun customWithTax() {
        val custom = mapOf("a" to "33.33", "b" to "33.33", "c" to "33.34")
        assertNull(ExpenseMath.validate("Dinner", "100", members, SplitMode.CUSTOM, custom, Currency.USD))
        val total = ExpenseMath.totalUnits(BigDecimal(100), BigDecimal("8.25"), Currency.USD)
        assertEquals(10825L, total)
        val s = ExpenseMath.splitsForSave(members, members.toSet(), SplitMode.CUSTOM, custom, total, Currency.USD)
        eq("108.25", s.fold(BigDecimal.ZERO) { acc, r -> acc + r.second })
        listOf("36.08", "36.08", "36.09").zip(s).forEach { (e, r) -> eq(e, r.second) }
    }

    @Test fun unbalanced() {
        val error = ExpenseMath.validate("x", "10", members, SplitMode.CUSTOM, mapOf("a" to "3", "b" to "3"), Currency.USD)
        assertTrue(error is ValidationError.Unbalanced)
        assertEquals("Unbalanced Split", error!!.title)
        assertTrue(error.message.endsWith("Remaining: $4.00"))
    }

    @Test fun validationOrder() {
        assertEquals(ValidationError.MissingInfo, ExpenseMath.validate(" ", "5", members, SplitMode.EQUAL, emptyMap(), Currency.USD))
        assertEquals(ValidationError.InvalidAmount, ExpenseMath.validate("x", "abc", members, SplitMode.EQUAL, emptyMap(), Currency.USD))
        assertEquals(ValidationError.InvalidAmount, ExpenseMath.validate("x", "-2", members, SplitMode.EQUAL, emptyMap(), Currency.USD))
        assertEquals(ValidationError.NoMembers, ExpenseMath.validate("x", "5", emptyList(), SplitMode.EQUAL, emptyMap(), Currency.USD))
        assertNull(ExpenseMath.validate("x", "10", listOf("a", "b"), SplitMode.CUSTOM, mapOf("a" to "5", "b" to "4.99"), Currency.USD))
    }

    @Test fun parseInputAcceptsCommaOrDotAndRejectsGarbage() {
        eq("12.5", Money.parseInput("12,50")!!)
        eq("12.5", Money.parseInput(" 12.50 ")!!)
        eq("0.5", Money.parseInput(".5")!!)
        eq("7", Money.parseInput("7.")!!)
        eq("-3", Money.parseInput("-3")!!)
        eq("999999999999.99", Money.parseInput("999999999999.99")!!)
        for (bad in listOf("12.50abc", "1,234.50", "1.2.3", "abc", "", "-", ".", "1e5", "9999999999999")) {
            assertNull(bad, Money.parseInput(bad))
        }
    }

    @Test fun taxRoundingNegativeAndEmptyCustomValidation() {
        fun v(amount: String, currency: Currency = Currency.USD, tax: String? = null, mode: SplitMode = SplitMode.EQUAL,
              custom: Map<String, String> = emptyMap()) =
            ExpenseMath.validate("x", amount, listOf("a", "b"), mode, custom, currency, taxText = tax)
        assertNull(v("12,50"))
        assertEquals(ValidationError.InvalidTax, v("10", tax = "-5"))
        assertEquals(ValidationError.InvalidTax, v("10", tax = "150"))
        assertEquals(ValidationError.InvalidTax, v("10", tax = "abc"))
        assertNull(v("10", tax = ""))
        assertNull(v("10", tax = "8,875"))
        assertEquals(ValidationError.RoundsToZero(Currency.JPY), v("0.4", Currency.JPY))
        assertEquals(ValidationError.RoundsToZero(Currency.USD), v("0.001"))
        assertEquals("That amount rounds to ¥0. Enter a larger amount.", v("0.4", Currency.JPY)!!.message)
        assertEquals(ValidationError.NegativeShare, v("10", mode = SplitMode.CUSTOM, custom = mapOf("a" to "12", "b" to "-2")))
        assertEquals(ValidationError.InvalidShare, v("10", mode = SplitMode.CUSTOM, custom = mapOf("a" to "10", "b" to "abc")))
        assertEquals(ValidationError.InvalidShare, v("10", mode = SplitMode.CUSTOM, custom = mapOf("a" to "10", "b" to "1,234.50")))
        // $0.01 with nothing entered is within 0.01 of the total but can't be split.
        assertTrue(v("0.01", mode = SplitMode.CUSTOM) is ValidationError.Unbalanced)
        assertNull(v("0.01", mode = SplitMode.CUSTOM, custom = mapOf("a" to "0.01")))
    }

    @Test fun hugeInputDoesNotCrashThePreview() {
        assertEquals(0L, AddExpenseUiState(amount = "99999999999999999999").totalUnits)
        assertEquals(99_999_999_999_900L, AddExpenseUiState(amount = "999999999999", taxEnabled = true, tax = "1000000").totalUnits)
    }

    @Test fun everyMemberGetsARowInMemberOrder() {
        val total = ExpenseMath.totalUnits(BigDecimal("0.05"), null, Currency.USD)
        val s = ExpenseMath.splitsForSave(listOf("a", "b", "c", "d"), setOf("d", "b"), SplitMode.EQUAL, emptyMap(), total, Currency.USD)
        assertEquals(listOf("a", "b", "c", "d"), s.map { it.first })
        listOf("0", "0.03", "0", "0.02").zip(s).forEach { (e, r) -> eq(e, r.second) }
    }

    @Test fun taxRoundsHalfUp() {
        assertEquals(1084L, ExpenseMath.totalUnits(BigDecimal("9.99"), BigDecimal("8.5"), Currency.USD))
        assertEquals(1L, ExpenseMath.totalUnits(BigDecimal("0.005"), null, Currency.USD))
    }

    @Test fun editModeEqualDetection() {
        assertTrue(ExpenseMath.looksEqual(listOf(334, 333, 333)))
        assertFalse(ExpenseMath.looksEqual(listOf(500, 250)))
        assertFalse(ExpenseMath.looksEqual(emptyList()))
    }
}

class UnsignedNumberInputTest {
    @Test fun acceptsDigitsAndSeparators() {
        listOf("", "0", "66.67", "12,5", ".5", "100").forEach { assertTrue(it, ExpenseMath.isUnsignedNumberInput(it)) }
    }

    @Test fun rejectsSignsAndOtherKeys() {
        listOf("-", "-5", "5-", "+5", "1e3", "5 ", "%", "abc").forEach { assertFalse(it, ExpenseMath.isUnsignedNumberInput(it)) }
    }
}
