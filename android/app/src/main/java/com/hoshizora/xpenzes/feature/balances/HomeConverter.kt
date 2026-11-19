package com.hoshizora.xpenzes.feature.balances

import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.Money
import com.hoshizora.xpenzes.core.money.RatesToUsd
import java.math.BigDecimal
import java.math.MathContext

/**
 * specs/balances.md rule 4: anything already recorded converts through its saved USD value;
 * today's rate is used only for USD -> home. Amounts already in the home currency are untouched.
 */
data class HomeConverter(val home: Currency, val rates: RatesToUsd) {
    /** A past expense amount, with the rate saved on that expense (null/0: built-in fallback). */
    fun value(amount: BigDecimal, currency: Currency, savedRateToUsd: BigDecimal?): BigDecimal {
        if (currency == home) return amount
        return fromUsd(amount.multiply(Money.expenseRate(savedRateToUsd, currency.code)))
    }

    /** An open debt: as is in the home currency, otherwise its amount_usd (saved rates). */
    fun value(debt: PairDebt): BigDecimal =
        if (debt.currency != null && debt.currency == home) debt.amount else fromUsd(debt.amountUsd)

    fun fromUsd(usd: BigDecimal): BigDecimal =
        if (home == Currency.USD) usd else usd.divide(rates.rate(home), MathContext.DECIMAL128)
}
