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
import java.time.LocalDate
import java.time.ZoneId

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
            val parts = SpendingSummary.parts(
                expenses, shares, me = "a", since = c.strOrNull("since")?.let(Instant::parse), scale = c.getValue("homeDecimals").jsonPrimitive.int,
            ) { e, amount -> amount * rates.getValue(e.id) }
            val wantParts = expected.list("parts")
            assertEquals("$name: parts order", wantParts.map { it.getValue("expenseId").jsonPrimitive.long }, parts.map { it.expense.id })
            wantParts.zip(parts).forEach { (want, got) ->
                assertMoney("$name: part ${got.expense.id}", want.str("amount"), got.amount)
                assertMoney("$name: part ${got.expense.id} share", want.str("share"), got.share)
            }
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

/** shared/fixtures/groupStats.json (specs/group-summary.md rules 8-20). */
class GroupStatsFixtureTest {
    private fun JsonObject.str(key: String) = getValue(key).jsonPrimitive.content
    private fun JsonObject.int(key: String) = getValue(key).jsonPrimitive.int
    private fun JsonObject.strOrNull(key: String) = getValue(key).jsonPrimitive.contentOrNull
    private fun JsonObject.list(key: String) = getValue(key).jsonArray.map { it.jsonObject }
    private fun JsonObject.objOrNull(key: String) = getValue(key).takeIf { it !is JsonNull }?.jsonObject
    private fun JsonObject.money(key: String) = BigDecimal(str(key))
    private fun JsonObject.ids() = getValue("ids").jsonArray.map { it.jsonPrimitive.content }
    private fun JsonObject.leader() = GroupStats.Leader(ids(), money("amount"))

    @Test fun allCases() {
        val cases = Fixtures.load("groupStats.json").list("cases")
        assertTrue(cases.size >= 12)
        cases.forEach { c ->
            val name = c.str("name")
            val rates = c.list("expenses").associate { it.getValue("id").jsonPrimitive.long to it.money("homeRate") }
            val toHome = { e: GroupExpense, amount: BigDecimal -> amount * rates.getValue(e.id) }
            val expenses = c.list("expenses").map { e ->
                GroupExpense(
                    id = e.getValue("id").jsonPrimitive.long, paidBy = e.strOrNull("paidBy"), description = e.str("description"),
                    amount = e.money("amount"), currency = Currency.of(e.str("currency")), category = e.strOrNull("category"), receiptPath = null,
                    createdAt = Instant.parse(e.str("createdAt")), createdBy = e.strOrNull("createdBy"), commentCount = e.int("comments"),
                    isPending = e.getValue("isPending").jsonPrimitive.boolean,
                    payers = e["payers"]?.jsonArray.orEmpty().map { p -> ExpensePayer(p.jsonArray[0].jsonPrimitive.content, BigDecimal(p.jsonArray[1].jsonPrimitive.content)) },
                )
            }
            val shares = c.list("shares").map { ExpenseShare(it.getValue("expenseId").jsonPrimitive.long, it.str("userId"), it.money("amount")) }
            val members = c.getValue("members").jsonArray.map { it.jsonPrimitive.content }
            val since = c.strOrNull("since")?.let(Instant::parse)
            val until = c.strOrNull("until")?.let(Instant::parse)
            val scale = c.int("homeDecimals")
            val summary = SpendingSummary.compute(expenses, shares, members, since, scale, until, toHome)
            val stats = GroupStats.compute(expenses, shares, members, summary, since, until, scale, ZoneId.of(c.str("timeZone")), toHome)

            val want = c.getValue("expected").jsonObject
            // Amounts are rounded to the same scale, so equals() is exact.
            assertEquals("$name: spent the most", want.objOrNull("spentMost")?.leader(), stats.spentMost)
            assertEquals("$name: spent the least", want.objOrNull("spentLeast")?.leader(), stats.spentLeast)
            assertEquals("$name: paid the most", want.objOrNull("paidMost")?.leader(), stats.paidMost)
            assertEquals("$name: per person", want.objOrNull("perPerson")?.let { GroupStats.PerPerson(it.money("amount"), it.int("people")) }, stats.perPerson)
            assertEquals("$name: per day", want.objOrNull("perDay")?.let { GroupStats.PerDay(it.money("amount"), it.int("days")) }, stats.perDay)
            assertEquals("$name: timeline", want.objOrNull("timeline")?.let { t ->
                GroupStats.Timeline(GroupStats.BarUnit.valueOf(t.str("unit").uppercase()), t.getValue("bars").jsonArray.map {
                    GroupStats.DayAmount(LocalDate.parse(it.jsonArray[0].jsonPrimitive.content), BigDecimal(it.jsonArray[1].jsonPrimitive.content))
                })
            }, stats.timeline)
            assertEquals("$name: priciest day", want.objOrNull("priciestDay")?.let { GroupStats.DayAmount(LocalDate.parse(it.str("day")), it.money("amount")) }, stats.priciestDay)
            assertEquals("$name: biggest", want.objOrNull("biggest")?.let { GroupStats.TopExpense(it.getValue("expenseId").jsonPrimitive.long, it.money("amount")) }, stats.biggest)
            assertEquals("$name: category leaders", want.list("categoryLeaders").associate { it.str("id") to it.leader() }, stats.categoryLeaders)
            assertEquals("$name: most added", want.objOrNull("mostAdded")?.let { GroupStats.Adder(it.ids(), it.int("count")) }, stats.mostAdded)
            assertEquals("$name: most talked", want.objOrNull("mostTalked")?.let { GroupStats.Talked(it.getValue("expenseId").jsonPrimitive.long, it.int("count")) }, stats.mostTalked)
        }
    }

    @Test fun aCustomRangeCountsBothDaysWhole() {
        val day = LocalDate.of(2026, 12, 5)
        assertEquals(Instant.parse("2026-12-04T15:00:00Z") to Instant.parse("2026-12-05T15:00:00Z"), GroupStats.bounds(day, day, ZoneId.of("Asia/Tokyo")))
    }
}
