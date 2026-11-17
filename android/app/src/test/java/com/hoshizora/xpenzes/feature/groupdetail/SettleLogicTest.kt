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
        assertEquals("Just posted a settlement payment of €30.00 with you in Tokyo trip.",
            SettleLogic.settlementMessage(BigDecimal(30), Currency.EUR, "Tokyo trip"))
        assertEquals("Alex sent a friendly reminder: you owe ¥1200 in Tokyo trip.",
            SettleLogic.reminderMessage("Alex", BigDecimal(1200), Currency.JPY, "Tokyo trip"))
    }
}
