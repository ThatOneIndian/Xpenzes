package com.hoshizora.xpenzes.feature.addexpense

import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.Money
import com.hoshizora.xpenzes.core.money.RatesToUsd
import java.math.BigDecimal
import java.math.MathContext
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str

/**
 * "Charged to card" (specs/add-expense.md rule 6): the home-currency amount a card statement
 * shows for a foreign-currency expense. The saved exchange rate is derived from it.
 */
object ChargedAmount {
    val OFF_TITLE: String get() = str(R.string.check_the_amount)
    val OFF_MESSAGE: String get() = str(R.string.that_conversion_looks_off_check_the_charged_amount)

    /** Same bands as the database's `_plausible_rate_to_usd` CHECK. */
    fun isPlausible(rateToUsd: BigDecimal, currency: Currency): Boolean = when (currency) {
        Currency.USD -> rateToUsd.compareTo(BigDecimal.ONE) == 0
        Currency.JPY -> rateToUsd in BigDecimal("0.003")..BigDecimal("0.02")
        Currency.EUR -> rateToUsd in BigDecimal("0.7")..BigDecimal("1.6")
        Currency.GBP -> rateToUsd in BigDecimal("0.9")..BigDecimal("2.0")
        Currency.TWD -> rateToUsd in BigDecimal("0.015")..BigDecimal("0.06")
    }

    /** total × rate (USD) → home at today's rate, rounded to the home currency. */
    fun prefill(total: BigDecimal, rateToUsd: BigDecimal, home: Currency, today: RatesToUsd): BigDecimal {
        val usd = total.multiply(rateToUsd)
        val inHome = if (home == Currency.USD) usd else usd.divide(today.rate(home), MathContext.DECIMAL128)
        return Money.round(inHome, home)
    }

    /** charged (home) → USD at today's rate, per unit of the expense currency. */
    fun rateToUsd(charged: BigDecimal, total: BigDecimal, home: Currency, today: RatesToUsd): BigDecimal? {
        if (charged.signum() <= 0 || total.signum() <= 0) return null
        val usd = if (home == Currency.USD) charged else charged.multiply(today.rate(home))
        return usd.divide(total, MathContext.DECIMAL128)
    }

    /** Not for the home currency, and never for USD: a USD expense's rate is always 1. */
    fun shows(state: AddExpenseUiState, home: Currency) = shows(state.currency, home) && !state.pending

    /** Same rule for any expense currency (the finalize sheet, pending-expenses.md rule 5.2). */
    fun shows(currency: Currency, home: Currency) = currency != home && currency != Currency.USD

    /** What the field shows: the typed value, or the pre-fill that follows amount and currency. */
    fun display(state: AddExpenseUiState, autoRate: BigDecimal, home: Currency, today: RatesToUsd): String = when {
        state.chargedEdited -> state.charged
        state.total.signum() <= 0 -> ""
        else -> ExpenseMath.text(prefill(state.total, autoRate, home, today), home)
    }

    /** The rate to save, or null when the typed amount doesn't make sense. */
    fun rateForSave(state: AddExpenseUiState, autoRate: BigDecimal, home: Currency, today: RatesToUsd): BigDecimal? {
        if (!state.chargedEdited || !shows(state, home)) return autoRate
        val charged = Money.parseInput(state.charged) ?: return null
        val rate = rateToUsd(charged, state.total, home, today) ?: return null
        return rate.takeIf { isPlausible(it, state.currency) }
    }
}
