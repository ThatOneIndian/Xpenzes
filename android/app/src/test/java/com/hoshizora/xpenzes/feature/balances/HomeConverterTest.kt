package com.hoshizora.xpenzes.feature.balances

import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.RatesToUsd
import com.hoshizora.xpenzes.feature.home.HomeStats
import com.hoshizora.xpenzes.feature.home.MyExpenseActivity
import org.junit.Assert.assertEquals
import org.junit.Test
import java.math.BigDecimal
import java.math.RoundingMode
import java.time.Instant

/** specs/balances.md rule 4: past expenses and debts convert at their saved rates. */
class HomeConverterTest {
    /** balances.md rule 3: what shows as ¥0 isn't a debt. */
    @Test fun lessThanHalfAYenIsZero() {
        fun owed(usd: String, home: Currency) = BalanceSummary.summarize(
            listOf(PairDebt("g", "sam", "me", null, BigDecimal(usd), BigDecimal(usd), emptyMap())), "me", home,
            HomeConverter(home, RatesToUsd.FALLBACK.with(Currency.JPY, BigDecimal("0.01")))::value).owed
        assertEquals(0, owed("0.004", Currency.JPY).signum()) // ¥0.4
        assertEquals(1, owed("0.006", Currency.JPY).signum()) // ¥0.6 rounds to ¥1
        assertEquals(1, owed("0.006", Currency.USD).signum())
        assertEquals(0, owed("0.004", Currency.USD).signum())
    }

    /** Today: 1 JPY = 0.006 USD, 1 EUR = 1.2 USD. */
    private val today = RatesToUsd.FALLBACK.with(Currency.JPY, BigDecimal("0.006")).with(Currency.EUR, BigDecimal("1.2"))
    private fun assertMoney(expected: String, actual: BigDecimal, scale: Int = 6) =
        assertEquals("expected $expected, got $actual", 0, BigDecimal(expected).compareTo(actual.setScale(scale, RoundingMode.HALF_UP)))
    private fun debt(currency: Currency?, amount: String, usd: String) =
        PairDebt("g", "d", "c", currency, BigDecimal(amount), BigDecimal(usd), emptyMap())

    @Test fun pastExpenseUsesItsSavedRateNotToday() {
        val usd = HomeConverter(Currency.USD, today)
        assertMoney("64.1", usd.value(BigDecimal(10000), Currency.JPY, BigDecimal("0.00641")))
        assertMoney("1", usd.value(BigDecimal(155), Currency.JPY, null))           // fallback, never today's
        assertMoney("1", usd.value(BigDecimal(155), Currency.JPY, BigDecimal.ZERO))
    }

    @Test fun homeCurrencyAmountsAreUntouched() {
        val jpy = HomeConverter(Currency.JPY, today)
        assertMoney("5000", jpy.value(BigDecimal(5000), Currency.JPY, BigDecimal("0.0064")))
        assertMoney("1666.666667", jpy.value(BigDecimal.TEN, Currency.USD, BigDecimal.ONE))
    }

    @Test fun debtsUseAmountUsd() {
        val yen = debt(Currency.JPY, "10000", "64")
        assertMoney("64", HomeConverter(Currency.USD, today).value(yen))        // today's rate would say 60
        assertMoney("10000", HomeConverter(Currency.JPY, today).value(yen))
        val mixed = debt(null, "32", "32.004")
        assertMoney("32.004", HomeConverter(Currency.USD, today).value(mixed))
        assertMoney("26.67", HomeConverter(Currency.EUR, today).value(mixed), 2)
    }

    @Test fun monthSpendingConvertsEachShareAtItsOwnRate() {
        val start = Instant.ofEpochSecond(1_000_000)
        val activity = MyExpenseActivity(
            paid = listOf(MyExpenseActivity.Paid(BigDecimal(2000), Currency.JPY, BigDecimal("0.0062"))),
            shares = listOf(
                MyExpenseActivity.Share(BigDecimal(1000), Currency.JPY, "food", "x", start.plusSeconds(60), BigDecimal("0.0065")),
                MyExpenseActivity.Share(BigDecimal(1000), Currency.JPY, "food", "y", start.plusSeconds(60), BigDecimal("0.006")),
            ),
        )
        val c = HomeConverter(Currency.USD, today)
        val stats = HomeStats.compute(activity, start, c.home) { a, cur, r -> c.value(a, cur, r) }
        assertMoney("12.5", stats.monthByCategory.single().amount)
        assertMoney("12.4", stats.lifetimePaid)
    }
}
