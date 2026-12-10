package com.hoshizora.xpenzes.feature.groupdetail

import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.feature.home.HomeStats
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.math.BigDecimal

class SettleLogicTest {
    private fun ok(text: String, debt: String, c: Currency = Currency.USD) =
        SettleLogic.validate(text, BigDecimal(debt), c).getOrThrow()
    private fun fail(text: String, debt: String, c: Currency = Currency.USD) =
        (SettleLogic.validate(text, BigDecimal(debt), c).exceptionOrNull() as SettleLogic.SettleError).failure

    @Test fun validation() {
        assertEquals(0, BigDecimal(30).compareTo(ok("30", "30")))
        assertEquals(SettleLogic.Failure.OVERPAYMENT, fail("40", "30"))
        assertEquals(0, BigDecimal("30.01").compareTo(ok("30.01", "30")))
        assertEquals(SettleLogic.Failure.OVERPAYMENT, fail("30.02", "30"))
        assertEquals(0, BigDecimal("12.35").compareTo(ok("12.345", "30")))
        assertEquals(SettleLogic.Failure.INVALID, fail("0", "30"))
        assertEquals(SettleLogic.Failure.INVALID, fail("abc", "30"))
        assertEquals(0, BigDecimal(334).compareTo(ok("334", "333", Currency.JPY)))
        assertEquals(SettleLogic.Failure.OVERPAYMENT, fail("335", "333", Currency.JPY))
    }

    @Test fun messages() {
        assertEquals("💸 Settle: Sam Lee ➔ Alex Kim", SettleLogic.description("Sam Lee", "Alex Kim"))
        assertTrue(HomeStats.isSettlement("general", SettleLogic.description("a", "b")))
        assertEquals("Sam Lee posted a settlement payment of 30.00 EUR with you in Tokyo trip.",
            SettleLogic.settlementMessage("Sam Lee", BigDecimal(30), Currency.EUR, "Tokyo trip", false))
        assertEquals("Alex Kim sent a friendly reminder: you owe 1200 JPY in Tokyo trip.",
            SettleLogic.reminderMessage("Alex Kim", BigDecimal(1200), Currency.JPY, "Tokyo trip", false))
    }

    // The same pair history as supabase/tests/pair_breakdown_test.sql (debtor's side).
    private val bd = listOf(
        BreakdownRow(5, java.time.Instant.EPOCH, "t5", null, Currency.JPY, BigDecimal("1000"), true),
        BreakdownRow(4, java.time.Instant.EPOCH, "t4", null, Currency.USD, BigDecimal("-7"), true),
        BreakdownRow(3, java.time.Instant.EPOCH, "t3", null, Currency.USD, BigDecimal("20"), true),
        BreakdownRow(2, java.time.Instant.EPOCH, "t2", null, Currency.USD, BigDecimal("-10"), false),
        BreakdownRow(1, java.time.Instant.EPOCH, "t1", null, Currency.USD, BigDecimal("10"), false),
    )

    @Test fun breakdownSinceLastEvenAddsUpToTheDebt() {
        val visible = SettleLogic.visibleRows(bd, showAll = false)
        assertEquals(listOf(5L, 4L, 3L), visible.map { it.id })
        val totals = SettleLogic.totals(visible)
        assertEquals(listOf(Currency.USD, Currency.JPY), totals.map { it.first })
        assertEquals(0, BigDecimal("13").compareTo(totals[0].second))
        assertEquals(0, BigDecimal("1000").compareTo(totals[1].second))
    }

    @Test fun breakdownGroupedByCurrencyNewestFirst() {
        val groups = SettleLogic.grouped(SettleLogic.visibleRows(bd, showAll = false))
        assertEquals(listOf(Currency.USD, Currency.JPY), groups.map { it.currency })
        assertEquals(listOf(4L, 3L), groups[0].rows.map { it.id })
        assertEquals(0, BigDecimal("13").compareTo(groups[0].total))
        assertEquals(0, BigDecimal("1000").compareTo(groups[1].total))
    }

    @Test fun breakdownShowAllKeepsTheSameTotal() {
        val all = SettleLogic.visibleRows(bd, showAll = true)
        assertEquals(5, all.size)
        assertEquals(0, BigDecimal("13").compareTo(SettleLogic.totals(all).first { it.first == Currency.USD }.second))
    }

    @Test fun breakdownSignedText() {
        assertEquals("+$80.00", SettleLogic.signedText(BigDecimal("80"), Currency.USD))
        assertEquals("−$7.25", SettleLogic.signedText(BigDecimal("-7.25"), Currency.USD))
        assertEquals("+¥1000", SettleLogic.signedText(BigDecimal("1000"), Currency.JPY))
    }

}
