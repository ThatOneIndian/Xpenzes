package com.hoshizora.xpenzes.core.money

import java.math.BigDecimal
import java.math.MathContext
import java.math.RoundingMode

/** Supported currencies (specs/balances.md rule 1). Money is always BigDecimal, never Double. */
enum class Currency(val code: String, val symbol: String, val decimals: Int, val fallbackRateToUsd: BigDecimal) {
    USD("USD", "$", 2, BigDecimal.ONE),
    JPY("JPY", "¥", 0, BigDecimal.ONE.divide(BigDecimal(155), MathContext.DECIMAL128)),
    EUR("EUR", "€", 2, BigDecimal("1.08")),
    GBP("GBP", "£", 2, BigDecimal("1.25")),

    /** Whole dollars: there is no NT$ coin below 1, and prices are whole numbers. */
    TWD("TWD", "NT$", 0, BigDecimal("0.03125"));

    /** Half a minor unit: less than this rounds to zero (specs/balances.md rule 3). */
    val halfUnit: BigDecimal = BigDecimal("0.5").movePointLeft(decimals)

    companion object {
        /** Case-insensitive; unknown or missing codes are treated as USD (legacy behavior). */
        fun of(code: String?): Currency = entries.firstOrNull { it.code == (code ?: "USD").uppercase() } ?: USD
    }
}

object Money {
    /** Exact parse of a server value ("14.50" / "-3"). Never goes through Double. */
    fun parse(text: String?): BigDecimal? = text?.trim()?.takeIf { it.isNotEmpty() }?.toBigDecimalOrNull()

    /** Most digits a typed amount may have before the decimal point; keeps minor units in Long range. */
    const val MAX_INTEGER_DIGITS = 12
    private val INPUT = Regex("-?(\\d+(\\.\\d*)?|\\.\\d+)")

    /**
     * Parses what the user typed. "." or "," is the decimal point (comma keyboards in DE/FR/…);
     * anything else (letters, grouping separators, a second separator, more than
     * [MAX_INTEGER_DIGITS] whole digits) is not a number.
     */
    fun parseInput(text: String?): BigDecimal? {
        val normalized = text?.trim()?.takeIf { it.isNotEmpty() }?.replace(',', '.') ?: return null
        if (!INPUT.matches(normalized)) return null
        if (normalized.trimStart('-').substringBefore('.').length > MAX_INTEGER_DIGITS) return null
        return normalized.toBigDecimalOrNull()
    }

    /** Half away from zero, to the currency's minor unit. */
    fun round(value: BigDecimal, currency: Currency): BigDecimal = value.setScale(currency.decimals, RoundingMode.HALF_UP)

    /** Sign, symbol, fixed decimals, no thousands separators: "$12.50", "¥1200", "-€3.00". */
    fun format(amount: BigDecimal, currency: Currency): String {
        val rounded = round(amount, currency)
        val sign = if (rounded.signum() < 0) "-" else ""
        return "$sign${currency.symbol}${rounded.abs().toPlainString()}"
    }

    /** The "1 unit = X USD" rate saved on an expense, with the fallback for old rows (rule 2). */
    fun expenseRate(saved: BigDecimal?, currency: String?): BigDecimal =
        if (saved != null && saved.signum() > 0) saved else Currency.of(currency).fallbackRateToUsd
}

/** "1 unit = X USD" for every supported currency. */
data class RatesToUsd(val values: Map<Currency, BigDecimal>) {
    fun rate(currency: Currency): BigDecimal =
        if (currency == Currency.USD) BigDecimal.ONE else values[currency] ?: currency.fallbackRateToUsd

    fun with(currency: Currency, rate: BigDecimal?): RatesToUsd =
        if (rate == null || rate.signum() <= 0) this else copy(values = values + (currency to rate))

    /** Converts an amount (null currency = USD) into `home` at these rates. */
    fun convert(amount: BigDecimal, from: Currency?, home: Currency): BigDecimal {
        val source = from ?: Currency.USD
        if (source == home) return amount
        return amount.multiply(rate(source)).divide(rate(home), MathContext.DECIMAL128)
    }

    companion object {
        val FALLBACK = RatesToUsd(Currency.entries.associateWith { it.fallbackRateToUsd })
    }
}
