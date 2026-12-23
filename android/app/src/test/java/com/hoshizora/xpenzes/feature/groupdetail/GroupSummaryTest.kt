package com.hoshizora.xpenzes.feature.groupdetail

import com.hoshizora.xpenzes.Fixtures
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.feature.addexpense.ExpensePayer
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.math.BigDecimal
import java.time.Instant

/** shared/fixtures/groupSummary.json (specs/group-summary.md). */
class GroupSummaryFixtureTest {
    private fun JsonObject.str(key: String) = getValue(key).jsonPrimitive.content
    private fun JsonObject.strOrNull(key: String) = get(key)?.takeIf { it !is JsonNull }?.jsonPrimitive?.contentOrNull
    private fun JsonObject.list(key: String) = getValue(key).jsonArray.map { it.jsonObject }
    private fun assertMoney(message: String, expected: String, actual: BigDecimal) =
        assertTrue("$message: expected $expected, got $actual", BigDecimal(expected).compareTo(actual) == 0)

    @Test fun allCases() {
        val cases = Fixtures.load("groupSummary.json").list("cases")
        assertTrue(cases.size >= 8)
        cases.forEach { c ->
            val name = c.str("name")
            val rates = c.list("expenses").associate { it.getValue("id").jsonPrimitive.long to BigDecimal(it.str("homeRate")) }
            val expenses = c.list("expenses").map { e ->
                GroupExpense(
                    id = e.getValue("id").jsonPrimitive.long, paidBy = e.strOrNull("paidBy"), description = e.strOrNull("description") ?: "",
                    amount = BigDecimal(e.str("amount")), currency = Currency.USD, category = e.strOrNull("category"), receiptPath = null,
                    createdAt = Instant.parse(e.str("createdAt")), isPending = e.getValue("isPending").jsonPrimitive.boolean,
                    payers = e["payers"]?.jsonArray.orEmpty().map { p -> ExpensePayer(p.jsonArray[0].jsonPrimitive.content, BigDecimal(p.jsonArray[1].jsonPrimitive.content)) },
                )
            }
            val shares = c.list("shares").map { ExpenseShare(it.getValue("expenseId").jsonPrimitive.long, it.str("userId"), BigDecimal(it.str("amount"))) }
            val summary = SpendingSummary.compute(
                expenses, shares, c.getValue("members").jsonArray.map { it.jsonPrimitive.content },
                since = c.strOrNull("since")?.let(Instant::parse), scale = c.getValue("homeDecimals").jsonPrimitive.int,
            ) { e, amount -> amount * rates.getValue(e.id) }

            val expected = c.getValue("expected").jsonObject
            assertMoney("$name: total", expected.str("total"), summary.total)
            assertEquals("$name: count", expected.getValue("count").jsonPrimitive.int, summary.count)
            assertEquals("$name: pending", expected.getValue("pendingCount").jsonPrimitive.int, summary.pendingCount)
            val people = expected.list("people")
            assertEquals("$name: people order", people.map { it.str("id") }, summary.people.map { it.userId })
            people.zip(summary.people).forEach { (want, got) ->
                val id = want.str("id")
                assertMoney("$name: $id paid", want.str("paid"), got.paid)
                assertMoney("$name: $id share", want.str("share"), got.share)
                assertMoney("$name: $id net", want.str("net"), got.net)
                assertEquals("$name: $id former", want.getValue("former").jsonPrimitive.boolean, got.isFormer)
            }
            val categories = expected.list("categories")
            assertEquals("$name: category order", categories.map { it.str("id") }, summary.categories.map { it.id })
            categories.zip(summary.categories).forEach { (want, got) -> assertMoney("$name: ${got.id}", want.str("amount"), got.amount) }
        }
    }

    @Test fun percentIsAWholeNumberOfTheTotal() {
        val summary = SpendingSummary(total = BigDecimal("109.50"))
        assertEquals(18, summary.percent(SpendingSummary.CategoryRow("transport", BigDecimal("19.50"))))
        assertEquals(82, summary.percent(SpendingSummary.CategoryRow("food", BigDecimal("90.00"))))
        assertEquals(0, SpendingSummary().percent(SpendingSummary.CategoryRow("food", BigDecimal.ZERO)))
    }
}
