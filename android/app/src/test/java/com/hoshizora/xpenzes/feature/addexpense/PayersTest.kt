package com.hoshizora.xpenzes.feature.addexpense

import com.hoshizora.xpenzes.Fixtures
import com.hoshizora.xpenzes.core.money.Currency
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.math.BigDecimal

/** shared/fixtures/payers.json (specs/multiple-payers.md rules 2-3). */
class PayersTest {
    @Test fun fixture() {
        val cases = Fixtures.load("payers.json").getValue("cases").jsonArray.map { it.jsonObject }
        assertTrue(cases.size >= 14)
        cases.forEach { c ->
            val name = c.getValue("name").jsonPrimitive.content
            val currency = Currency.of(c.getValue("currency").jsonPrimitive.content)
            val texts = c.getValue("texts").jsonObject.mapValues { it.value.jsonPrimitive.content }
            val members = c.getValue("members").jsonArray.map { it.jsonPrimitive.content }
            val got = Payers.resolve(texts, members, BigDecimal(c.getValue("total").jsonPrimitive.content), currency)
            val error = c["error"]?.jsonObject
            if (error == null) {
                val expected = c.getValue("expected").jsonObject
                val payers = expected.getValue("payers").takeIf { it != JsonNull }?.jsonArray.orEmpty()
                    .map { p -> p.jsonArray.map { it.jsonPrimitive.content } }
                val ok = got as Payers.Ok
                assertEquals(name, expected.getValue("paidBy").jsonPrimitive.content, ok.paidBy)
                assertEquals(name, payers, ok.payers.map { listOf(it.userId, ExpenseMath.text(it.amount, currency)) })
                assertNull(name, Payers.alert(got, currency))
            } else if (error.getValue("code").jsonPrimitive.content == "invalid") {
                assertEquals(name, Payers.Invalid, got)
            } else {
                val left = BigDecimal(error.getValue("remaining").jsonPrimitive.content)
                assertEquals(name, 0, left.compareTo((got as Payers.Unbalanced).remaining))
                assertEquals(name, 0, left.compareTo(Payers.remaining(texts, members, BigDecimal(c.getValue("total").jsonPrimitive.content), currency)))
            }
        }
    }

    @Test fun messages() {
        assertEquals("Check Who Paid" to "The amounts paid don't add up to the total. Remaining: \u00A51000",
            Payers.alert(Payers.Unbalanced(BigDecimal(1000)), Currency.JPY))
        assertEquals("Paid amounts must be valid numbers.", Payers.alert(Payers.Invalid, Currency.JPY)?.second)
    }

    @Test fun decodesTheSavedColumn() {
        val rows = Json.decodeFromString<List<PayerRow>>("""[{"user_id":"a","amount_paid":"33.33"},{"user_id":"b","amount_paid":"4000"}]""")
        assertEquals(listOf(ExpensePayer("a", BigDecimal("33.33")), ExpensePayer("b", BigDecimal("4000"))), PayerRow.parse(rows))
        assertEquals(emptyList<ExpensePayer>(), PayerRow.parse(null))
    }

    @Test fun severalPeopleIsOfferedOnlyWhereItCanBeSaved() {
        val two = listOf(ExpenseMember("a", "A"), ExpenseMember("b", "B"))
        assertTrue(AddExpenseUiState(members = two).canHaveSeveralPayers)
        assertTrue(!AddExpenseUiState(members = two, pending = true).canHaveSeveralPayers)
        assertTrue(!AddExpenseUiState(members = two.take(1)).canHaveSeveralPayers)
    }

    /** Rule 1.1: the paid amounts are checked against the total with tax. */
    @Test fun remainingIncludesTax() {
        val s = AddExpenseUiState(members = listOf(ExpenseMember("a", "A"), ExpenseMember("b", "B")), amount = "100",
            taxEnabled = true, tax = "10", severalPayers = true, payerAmounts = mapOf("a" to "100"))
        assertEquals(0, BigDecimal(10).compareTo(s.payersRemaining))
    }
}
