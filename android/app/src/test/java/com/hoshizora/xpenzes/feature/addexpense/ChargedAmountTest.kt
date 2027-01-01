package com.hoshizora.xpenzes.feature.addexpense

import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.RatesToUsd
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.math.BigDecimal

/** specs/add-expense.md rule 6: "Charged to card". */
class ChargedAmountTest {
    /** receipt-scan.md rule 8. */
    @Test fun aScanClearsTheChargedAmount() {
        val typed = AddExpenseUiState(amount = "10000", currency = Currency.JPY, charged = "64.10", chargedEdited = true)
        val s = typed.filledFrom(com.hoshizora.xpenzes.feature.receipt.ReceiptScanResult(
            "Cafe", Currency.JPY, java.math.BigDecimal("3162"), mapOf("a" to java.math.BigDecimal("3162")), null))
        assertEquals("3162", s.amount)
        assertEquals("", s.charged)
        org.junit.Assert.assertFalse(s.chargedEdited)
    }

    @Test fun savesOnlyOnce() {
        val s = AddExpenseUiState()
        org.junit.Assert.assertTrue(s.canSave)
        listOf(s.copy(saving = true), s.copy(saved = true), s.copy(savedWithNotice = true)).forEach { org.junit.Assert.assertFalse(it.canSave) }
    }

    /** Today: 1 JPY = 0.0062 USD, 1 EUR = 1.10 USD. */
    private val today = RatesToUsd.FALLBACK.with(Currency.JPY, BigDecimal("0.0062")).with(Currency.EUR, BigDecimal("1.1"))
    private fun state(amount: String, currency: Currency) = AddExpenseUiState(amount = amount, currency = currency)
    private fun auto(s: AddExpenseUiState) = today.rate(s.currency)
    private fun assertMoney(expected: String, actual: BigDecimal?) =
        assertEquals("expected $expected, got $actual", 0, BigDecimal(expected).compareTo(actual))

    @Test fun hiddenForHomeCurrency() {
        assertFalse(ChargedAmount.shows(state("10", Currency.USD), Currency.USD))
        assertTrue(ChargedAmount.shows(state("10", Currency.JPY), Currency.USD))
        assertFalse(ChargedAmount.shows(state("1000", Currency.JPY), Currency.JPY))
    }

    @Test fun hiddenForUsdWhateverTheHomeCurrency() {
        // A USD expense's rate must be exactly 1, so a typed charged amount could only fail.
        for (home in listOf(Currency.EUR, Currency.GBP, Currency.JPY)) assertFalse(ChargedAmount.shows(state("10", Currency.USD), home))
        assertTrue(ChargedAmount.shows(state("10", Currency.EUR), Currency.GBP))
    }

    @Test fun prefillFollowsAmountAtTodaysRate() {
        val s = state("10000", Currency.JPY)
        assertEquals("62.00", ChargedAmount.display(s, auto(s), Currency.USD, today))
        val t = s.copy(amount = "5000")
        assertEquals("31.00", ChargedAmount.display(t, auto(t), Currency.USD, today))
        assertMoney("0.0062", ChargedAmount.rateForSave(s, auto(s), Currency.USD, today)) // untouched: today's, exactly
    }

    @Test fun typedChargedAmountSetsTheRate() {
        val s = state("10000", Currency.JPY).copy(charged = "64.10", chargedEdited = true)
        assertEquals("64.10", ChargedAmount.display(s, auto(s), Currency.USD, today))
        assertMoney("0.00641", ChargedAmount.rateForSave(s, auto(s), Currency.USD, today))
    }

    @Test fun taxIsPartOfWhatTheCardWasCharged() {
        val s = state("10000", Currency.JPY).copy(taxEnabled = true, tax = "10", charged = "70.40", chargedEdited = true)
        assertMoney("0.0064", ChargedAmount.rateForSave(s, auto(s), Currency.USD, today))
    }

    @Test fun homeCurrencyOtherThanUsd() {
        val s = state("10000", Currency.JPY).copy(charged = "58", chargedEdited = true)
        assertMoney("0.00638", ChargedAmount.rateForSave(s, auto(s), Currency.EUR, today))
    }

    @Test fun implausibleChargedAmountsAreRejected() {
        listOf("0", "-5", "abc", "6410").forEach { typed ->
            val s = state("10000", Currency.JPY).copy(charged = typed, chargedEdited = true)
            assertNull(typed, ChargedAmount.rateForSave(s, auto(s), Currency.USD, today))
        }
    }

    @Test fun plausibilityBandsMatchTheDatabase() {
        assertTrue(ChargedAmount.isPlausible(BigDecimal.ONE, Currency.USD))
        assertFalse(ChargedAmount.isPlausible(BigDecimal("1.01"), Currency.USD))
        assertFalse(ChargedAmount.isPlausible(BigDecimal.ONE, Currency.JPY))        // the old bug
        assertFalse(ChargedAmount.isPlausible(BigDecimal(155), Currency.JPY))       // inverted
        assertTrue(ChargedAmount.isPlausible(BigDecimal("0.0064"), Currency.JPY))
        assertTrue(ChargedAmount.isPlausible(BigDecimal("1.08"), Currency.EUR))
        assertTrue(ChargedAmount.isPlausible(BigDecimal("1.27"), Currency.GBP))
    }
}
