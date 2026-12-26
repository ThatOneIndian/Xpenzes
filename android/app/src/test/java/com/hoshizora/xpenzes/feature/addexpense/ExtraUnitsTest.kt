package com.hoshizora.xpenzes.feature.addexpense

import com.hoshizora.xpenzes.Fixtures
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.feature.addexpense.ExpenseMath.SplitMode
import com.hoshizora.xpenzes.feature.receipt.ReceiptItem
import com.hoshizora.xpenzes.feature.receipt.ReceiptLogic
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.math.BigDecimal

/** shared/fixtures/extraUnits.json, specs/add-expense.md rule 18 */
class ExtraUnitsTest {
    private val file = Fixtures.load("extraUnits.json")
    private fun cases(key: String) = file.getValue(key).jsonArray.map { it.jsonObject }.also { assertTrue(it.isNotEmpty()) }
    private fun JsonObject.name() = getValue("name").jsonPrimitive.content
    private fun JsonObject.ids(key: String) = getValue(key).jsonArray.map { it.jsonPrimitive.content }
    private fun JsonObject.units(key: String) = getValue(key).jsonObject.mapValues { it.value.jsonPrimitive.long }
    private fun JsonObject.extras() =
        ExtraUnits(mapOf("USD" to getValue("extra").jsonObject.mapValues { BigDecimal(it.value.jsonPrimitive.content) }))
    private fun List<Pair<String, BigDecimal>>.units() = associate { (id, a) -> id to a.movePointRight(2).longValueExact() }

    @Test fun turnOrder() = cases("turnOrder").forEach { c ->
        assertEquals(c.name(), c.ids("expected"), c.extras().turnOrder(c.ids("members"), Currency.USD))
        assertEquals("another currency has its own turns", c.ids("members"), c.extras().turnOrder(c.ids("members"), Currency.JPY))
    }

    @Test fun splits() = cases("splits").forEach { c ->
        val members = c.ids("members")
        val weights = c["weights"]?.jsonObject?.mapValues { it.value.jsonPrimitive.content }.orEmpty()
        val mode = if (c.getValue("mode").jsonPrimitive.content == "equal") SplitMode.EQUAL else SplitMode.SHARES
        val rows = ExpenseMath.splitsForSave(members, c.ids("involved").toSet(), mode, emptyMap(), c.getValue("totalUnits").jsonPrimitive.long,
            Currency.USD, shareCounts = weights, turnOrder = c.extras().turnOrder(members, Currency.USD))
        assertEquals("${c.name()}: rows stay in member order", members, rows.map { it.first })
        assertEquals(c.name(), c.units("expected"), rows.units())
    }

    @Test fun finalize() = cases("finalize").forEach { c ->
        val old = c.units("oldShares")
        val members = c.ids("members")
        assertEquals(c.name(), c.units("expected"), ExpenseMath.finalizeShares(members.map { it to old.getValue(it) },
            c.getValue("finalTotalUnits").jsonPrimitive.long, c.extras().turnOrder(members, Currency.USD)))
    }

    @Test fun savedEqual() = cases("savedEqual").forEach { c ->
        val saved = SavedEqualShares(Currency.USD, c.units("saved"))
        val involved = c.ids("involved")
        val rows = ExpenseMath.splitsForSave(involved, involved.toSet(), SplitMode.EQUAL, emptyMap(), c.getValue("totalUnits").jsonPrimitive.long,
            Currency.USD, savedEqual = saved)
        assertEquals(c.name(), c.units("expected"), rows.units())
    }

    /** 90 uneven bills through the real split: nobody ends more than a cent from anyone else. */
    @Test fun evensOutOverTime() {
        val members = listOf("a", "b", "c", "d")
        val paid = members.associateWith { 0L }.toMutableMap()
        val extra = members.associateWith { BigDecimal.ZERO }.toMutableMap()
        repeat(90) { i ->
            val total = 1001L + i % 3
            val order = ExtraUnits(mapOf("USD" to extra)).turnOrder(members, Currency.USD)
            ExpenseMath.splitsForSave(members, members.toSet(), SplitMode.EQUAL, emptyMap(), total, Currency.USD, turnOrder = order).units().forEach { (id, u) ->
                paid[id] = paid.getValue(id) + u
                extra[id] = extra.getValue(id) + BigDecimal(u) - BigDecimal(total).divide(BigDecimal(4))
            }
        }
        assertTrue("$paid", paid.values.max() - paid.values.min() <= 1)
    }

    @Test fun formUsesTheTurnForItsCurrency() {
        val s = AddExpenseUiState(members = listOf("a", "b", "c").map { ExpenseMember(it, it) }, involved = setOf("a", "b", "c"), amount = "10",
            extraUnits = ExtraUnits(mapOf("USD" to mapOf("a" to BigDecimal("0.7"), "b" to BigDecimal("-0.3"), "c" to BigDecimal("-0.4")))))
        assertEquals(mapOf("a" to 333L, "b" to 333L, "c" to 334L), s.splitsForSave.units())
        assertEquals(s.splitsForSave.toMap(), s.preview)
        assertEquals(mapOf("a" to "3.33", "b" to "3.33", "c" to "3.34"), s.copy(mode = SplitMode.CUSTOM).splitRemainingResult)
        assertEquals(mapOf("a" to "33.33", "b" to "33.33", "c" to "33.34"), s.copy(mode = SplitMode.PERCENT).splitRemainingResult)
        val yen = s.copy(currency = Currency.JPY, amount = "1000").splitsForSave.associate { it.first to it.second.toLong() }
        assertEquals(mapOf("a" to 334L, "b" to 333L, "c" to 333L), yen)
    }

    @Test fun receiptTiesGoByTurn() {
        val items = listOf(ReceiptItem(name = "Pizza", price = BigDecimal("10.00"), assigned = listOf("a", "b", "c")))
        fun split(order: List<String>) = ReceiptLogic.split(items, BigDecimal.ZERO, BigDecimal.ZERO, ReceiptLogic.ExtraDistribution.PROPORTIONAL,
            Currency.USD, order).shares.units()
        assertEquals(mapOf("a" to 334L, "b" to 333L, "c" to 333L), split(emptyList()))
        assertEquals(mapOf("a" to 333L, "b" to 333L, "c" to 334L), split(listOf("c", "a", "b")))
    }
}
