package com.hoshizora.xpenzes.feature.groupdetail

import com.hoshizora.xpenzes.Fixtures
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.RatesToUsd
import com.hoshizora.xpenzes.feature.addexpense.ExpenseMath
import com.hoshizora.xpenzes.feature.addexpense.ExpenseMath.ValidationError
import com.hoshizora.xpenzes.feature.balances.PairDebt
import com.hoshizora.xpenzes.feature.notifications.NotificationRenderer
import com.hoshizora.xpenzes.feature.notifications.StringsXmlLookup
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.math.BigDecimal
import java.math.MathContext
import java.time.Instant

/** shared/fixtures/pendingExpense.json */
class PendingExpenseFixtureTest {
    @Test fun allCases() {
        val cases = Fixtures.load("pendingExpense.json").getValue("cases").jsonArray.map { it.jsonObject }
        assertTrue(cases.size >= 10)
        cases.forEach { c ->
            val old = c.getValue("oldShares").jsonArray.map { it.jsonObject.let { s -> s.getValue("id").jsonPrimitive.content to s.getValue("units").jsonPrimitive.long } }
            val total = c.getValue("finalTotalUnits").jsonPrimitive.long
            val expected = c.getValue("expected").jsonObject.mapValues { it.value.jsonPrimitive.long }
            val result = ExpenseMath.finalizeShares(old, total)
            val name = c.getValue("name").jsonPrimitive.content
            assertEquals(name, expected, result)
            assertEquals("$name sums to the total", total, result.values.sum())
        }
    }
}

/** specs/pending-expenses.md rules 3, 5, 6, 7, 9. */
class PendingExpenseTest {
    private val date = Instant.parse("2026-12-14T03:00:00Z")
    private fun car(pending: Boolean = true) = GroupExpense(1, "a", "Car rental", BigDecimal(12000), Currency.JPY, "transport", null, date,
        BigDecimal("0.0065"), "a", isPending = pending, quotedAmount = BigDecimal(12000))
    private fun shares(x: Long, y: Long, z: Long) = listOf(ExpenseShare(1, "a", BigDecimal(x)), ExpenseShare(1, "b", BigDecimal(y)), ExpenseShare(1, "c", BigDecimal(z)))
    private fun eq(expected: String, actual: BigDecimal?) = assertEquals(expected, 0, BigDecimal(expected).compareTo(actual))

    @Test fun amountText() {
        assertEquals("≈¥12000", PendingLogic.amountText(BigDecimal(12000), Currency.JPY, true))
        assertEquals("$12.50", PendingLogic.amountText(BigDecimal("12.5"), Currency.USD, false))
    }

    @Test fun pairNoteSingle() {
        val note = PendingLogic.pairNote("b", "a", listOf(car()), shares(4000, 4000, 4000))
        assertEquals(PendingLogic.PairNote(1, BigDecimal(4000), Currency.JPY), note)
        assertEquals(note, PendingLogic.pairNote("a", "b", listOf(car()), shares(4000, 4000, 4000)))
        assertNull(PendingLogic.pairNote("b", "c", listOf(car()), shares(4000, 4000, 4000)))
        assertNull(PendingLogic.pairNote("a", "c", listOf(car()), shares(6000, 6000, 0)))
        assertNull(PendingLogic.pairNote("a", "b", listOf(car(pending = false)), shares(4000, 4000, 4000)))
    }

    @Test fun pairNoteMany() {
        val hotel = GroupExpense(2, "b", "Hotel", BigDecimal(30), Currency.USD, "lodging", null, date, isPending = true, quotedAmount = BigDecimal(30))
        val all = shares(4000, 4000, 4000) + listOf(ExpenseShare(2, "a", BigDecimal(15)), ExpenseShare(2, "b", BigDecimal(15)))
        assertEquals(PendingLogic.PairNote(2, null, null), PendingLogic.pairNote("a", "b", listOf(car(), hotel), all))
    }

    @Test fun pendingOnlyPairs() {
        val members = setOf("a", "b", "c")
        assertEquals(2, PendingLogic.pendingOnlyPairs(listOf(car()), shares(4000, 4000, 4000), emptyList(), members).size)
        val debt = PairDebt("g", "b", "a", Currency.USD, BigDecimal.TEN, BigDecimal.TEN, mapOf(Currency.USD to BigDecimal.TEN))
        assertEquals(listOf(PendingLogic.PendingPair("a", "c")),
            PendingLogic.pendingOnlyPairs(listOf(car()), shares(4000, 4000, 4000), listOf(debt), members))
    }

    @Test fun finalizeAcceptance() {
        var form = FinalizeForm.of(car(), shares(4000, 4000, 4000), listOf("a", "b", "c"))
        assertEquals("12000", form.amount)
        form = form.copy(amount = "12000+1201")
        assertEquals(13201L, form.finalTotalUnits)
        form.newShares.let { eq("4401", it["a"]); eq("4400", it["b"]); eq("4400", it["c"]) }
        assertTrue(form.showsCharged(Currency.USD))
        assertTrue(!form.showsCharged(Currency.JPY))
        form = form.copy(charged = "88.47", chargedEdited = true)
        eq(BigDecimal("88.47").divide(BigDecimal(13201), MathContext.DECIMAL128).toPlainString(), form.rateForSave(Currency.USD, RatesToUsd.FALLBACK))
        assertNull(form.copy(charged = "5").rateForSave(Currency.USD, RatesToUsd.FALLBACK))
        eq(RatesToUsd.FALLBACK.rate(Currency.JPY).toPlainString(), form.copy(charged = "", chargedEdited = false).rateForSave(Currency.USD, RatesToUsd.FALLBACK))
    }

    @Test fun finalizeValidation() {
        val form = FinalizeForm.of(car(), shares(4000, 4000, 4000), listOf("a", "b", "c"))
        assertEquals(ValidationError.MissingInfo, form.copy(amount = "").validationError())
        assertEquals(ValidationError.InvalidAmount, form.copy(amount = "12+").validationError())
        assertEquals(ValidationError.RoundsToZero(Currency.JPY), form.copy(amount = "0.4").validationError())
        val lower = form.copy(amount = "11000")
        assertNull(lower.validationError())
        lower.newShares.let { eq("3667", it["a"]); eq("3667", it["b"]); eq("3666", it["c"]) }
    }

    @Test fun csvStatus() {
        val alex = GroupMember(1, "a", "Alex Kim")
        val lines = GroupCsv.build(listOf(car()), listOf(alex), emptyList()).split("\r\n")
        assertTrue(lines[0].startsWith("Date,Description,Category,Paid by,Amount,Currency,Rate to USD,Amount (USD),Status,"))
        assertTrue(lines[1], lines[1].contains(",78.00,Pending,"))
        assertTrue(GroupCsv.build(listOf(car(false)), listOf(alex), emptyList()).split("\r\n")[1].contains(",78.00,,"))
    }

    @Test fun notifications() {
        fun render(kind: String, json: String) = NotificationRenderer.text(kind, Json.parseToJsonElement(json).jsonObject, StringsXmlLookup.EN)
        assertEquals("Ann added \"Car rental\" (pending) — your share will be about ¥4000",
            render("expense_pending_added", """{"sender":"Ann Lee","description":"Car rental","amount":"4000","currency":"JPY"}"""))
        assertEquals("Ann finalized \"Car rental\" — your share is ¥4400 (quoted ¥4000)",
            render("expense_finalized", """{"sender":"Ann Lee","description":"Car rental","amount":"4400","old_amount":"4000","currency":"JPY"}"""))
        assertEquals("Ann finalized \"Car rental\" — your share is ¥4000",
            render("expense_finalized", """{"sender":"Ann Lee","description":"Car rental","amount":"4000","old_amount":"4000","currency":"JPY"}"""))
        assertEquals("Ann finalized \"Car rental\" — your share is ¥4000",
            render("expense_finalized", """{"sender":"Ann Lee","description":"Car rental","amount":"4000","currency":"JPY"}"""))
        assertNull(render("expense_finalized", """{"sender":"Ann Lee","description":"Car rental","amount":4000,"currency":"JPY"}"""))
        assertEquals("Expense Finalized", NotificationRenderer.title("expense_finalized", "expense", StringsXmlLookup.EN))
        assertEquals("New Expense", NotificationRenderer.title("expense_pending_added", "expense", StringsXmlLookup.EN))
    }
}
