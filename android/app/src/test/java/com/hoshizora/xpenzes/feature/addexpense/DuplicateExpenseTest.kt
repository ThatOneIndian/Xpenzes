package com.hoshizora.xpenzes.feature.addexpense

import com.hoshizora.xpenzes.Fixtures
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.feature.addexpense.ExpenseMath.SplitMode
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.JsonNull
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

/** specs/duplicate-expense.md */
class DuplicateExpenseTest {
    private fun JsonElement?.text(): String? = this?.jsonPrimitive?.contentOrNull

    @Test fun fixture() = Fixtures.load("duplicateExpense.json").getValue("form").jsonArray.map { it.jsonObject }.forEach { c ->
        val expected = c.getValue("expected").jsonObject
        val got = ExpenseCopy.form(
            payer = c["payer"].text(),
            shares = c.getValue("shares").jsonArray.map { it.jsonObject }.map { it.getValue("id").jsonPrimitive.content to it.getValue("units").jsonPrimitive.long },
            members = c.getValue("members").jsonArray.map { it.jsonPrimitive.content },
            me = c["me"].text(),
        )
        val custom = expected.getValue("customUnits").takeIf { it != JsonNull }?.jsonObject?.mapValues { it.value.jsonPrimitive.long }
        assertEquals(c["name"].text(),
            ExpenseCopy.Form(expected["payer"].text(), expected.getValue("involved").jsonArray.map { it.jsonPrimitive.content }, custom), got)
    }

    @Test fun keepsPayersFixture() = Fixtures.load("duplicateExpense.json").getValue("keepsPayers").jsonArray.map { it.jsonObject }.forEach { c ->
        fun ids(key: String) = c.getValue(key).jsonArray.map { it.jsonPrimitive.content }
        assertEquals(c["name"].text(), c.getValue("expected").jsonPrimitive.boolean, ExpenseCopy.keepsPayers(ids("payers"), ids("members")))
    }

    private val members = AddExpenseUiState(members = listOf(ExpenseMember("a", "A"), ExpenseMember("b", "B")))
    private fun source(amount: String, currency: Currency, shares: List<Pair<String, String>>, pending: Boolean = false) =
        ExpenseCopy.Source("Pizza", BigDecimal(amount), currency, "b", "transport", pending, shares.map { it.first to BigDecimal(it.second) })

    /** Rule 2: what the copy carries over, and what it doesn't. */
    @Test fun fills() {
        val s = ExpenseCopy.fill(members, source("1000", Currency.JPY, listOf("a" to "700", "b" to "300")), me = "a")
        assertEquals("Pizza", s.description)
        assertEquals("1000", s.amount)
        assertEquals(Currency.JPY, s.currency)
        assertEquals("b", s.paidBy)
        assertEquals("transport", s.category)
        assertTrue(s.categoryPicked)
        assertEquals(SplitMode.CUSTOM, s.mode)
        assertEquals(mapOf("a" to "700", "b" to "300"), s.custom)
        assertEquals(0, s.remaining.signum())
        assertNull(s.receiptJpeg)
        assertEquals(ExpenseFrequency.NONE, s.frequency)
        assertFalse(s.taxEnabled || s.pending || s.chargedEdited)
    }

    /** Rules 3-4: a deleted account counts as someone who left; add-expense.md rule 19. */
    @Test fun deletedAccountsStartUnticked() {
        val group = listOf(ExpenseMember("a", "A"), ExpenseMember("b", "Deleted user"), ExpenseMember("c", "C"))
        assertEquals(setOf("a", "c"), group.startingInvolved())
        val s = ExpenseCopy.fill(AddExpenseUiState(members = group),
            source("9", Currency.USD, listOf("a" to "3", "b" to "3", "c" to "3")), me = "a")
        assertEquals(setOf("a", "c"), s.involved)
        assertEquals("a", s.paidBy)
    }

    /** expense-notes.md rule 11. */
    @Test fun copiesTheNote() {
        val original = source("10", Currency.USD, listOf("a" to "5", "b" to "5"))
        assertEquals("", ExpenseCopy.fill(members, original, me = "a").note)
        assertEquals("Booking 1234", ExpenseCopy.fill(members, original.copy(note = "Booking 1234"), me = "a").note)
    }

    /** Rule 3: several payers with their amounts, or just the main payer once one has left. */
    @Test fun copiesSeveralPayers() {
        val original = source("1000", Currency.JPY, listOf("a" to "500", "b" to "500"))
        fun paid(vararg p: Pair<String, String>) = original.copy(payers = p.map { ExpensePayer(it.first, BigDecimal(it.second)) })
        val both = ExpenseCopy.fill(members, paid("a" to "400", "b" to "600"), me = "a")
        assertTrue(both.severalPayers)
        assertEquals(mapOf("a" to "400", "b" to "600"), both.payerAmounts)
        assertEquals(0, both.payersRemaining.signum())
        val left = ExpenseCopy.fill(members, paid("gone" to "400", "b" to "600"), me = "a")
        assertFalse(left.severalPayers)
        assertTrue(left.payerAmounts.isEmpty())
        assertEquals("b", left.paidBy)
    }

    @Test fun pendingCopiesAsPending() {
        val s = ExpenseCopy.fill(members, source("10", Currency.USD, listOf("a" to "5", "b" to "5"), pending = true), me = "a")
        assertTrue(s.pending)
        assertEquals(SplitMode.EQUAL, s.mode)
        assertEquals("10.00", s.amount)
    }
}
