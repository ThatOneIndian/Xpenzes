package com.hoshizora.xpenzes.feature.balances

import com.hoshizora.xpenzes.Fixtures
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.ExchangeRateService
import com.hoshizora.xpenzes.core.money.Money
import com.hoshizora.xpenzes.core.money.RatesToUsd
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.math.BigDecimal
import java.math.RoundingMode

/** Compares numerically (BigDecimal.equals also compares scale). */
private fun assertMoney(expected: String, actual: BigDecimal, message: String = "") =
    assertEquals(message, 0, BigDecimal(expected).compareTo(actual))

/** shared/fixtures/currency.json */
class CurrencyFixtureTest {
    private val file = Fixtures.load("currency.json")

    @Test fun currencyTable() {
        val cases = file.getValue("currencies").jsonArray.map { it.jsonObject }
        assertEquals(cases.map { it.getValue("code").jsonPrimitive.content }, Currency.entries.map { it.code })
        cases.forEach { c ->
            val currency = Currency.of(c.getValue("code").jsonPrimitive.content)
            assertEquals(c.getValue("symbol").jsonPrimitive.content, currency.symbol)
            assertEquals(c.getValue("decimals").jsonPrimitive.content.toInt(), currency.decimals)
            // Fixture rates are rounded to 10 places (JPY is 1/155).
            assertMoney(c.getValue("fallbackRateToUSD").jsonPrimitive.content,
                currency.fallbackRateToUsd.setScale(10, RoundingMode.HALF_UP), currency.code)
        }
    }

    @Test fun formatMoney() {
        file.getValue("formatMoney").jsonArray.map { it.jsonObject }.forEach { c ->
            val amount = Money.parse(c.getValue("amount").jsonPrimitive.content)!!
            assertEquals(c.getValue("expected").jsonPrimitive.content,
                Money.format(amount, Currency.of(c.getValue("currency").jsonPrimitive.content)))
        }
    }

    @Test fun expenseRate() {
        file.getValue("getExpenseRate").jsonArray.map { it.jsonObject }.forEach { c ->
            val expense = c["expense"]?.takeIf { it != JsonNull }?.jsonObject
            val rate = expense?.let {
                Money.expenseRate(
                    it["exchange_rate_to_usd"]?.takeIf { v -> v != JsonNull }?.jsonPrimitive?.content?.let(Money::parse),
                    it["currency"]?.jsonPrimitive?.content,
                )
            } ?: BigDecimal.ONE
            assertMoney(c.getValue("expected").jsonPrimitive.content, rate, c.getValue("name").jsonPrimitive.content)
        }
    }
}

/** shared/fixtures/balances.json (summarizeForUser; computePairDebts is tested in SQL) */
class BalancesFixtureTest {
    @Test fun summarizeForUser() {
        Fixtures.load("balances.json").getValue("summarizeForUser").jsonArray.map { it.jsonObject }.forEach { c ->
            val debts = c.getValue("debts").jsonArray.map { it.jsonObject }.map { d ->
                val amount = Money.parse(d.getValue("amount").jsonPrimitive.content)!!
                PairDebt(
                    groupId = d.getValue("groupId").jsonPrimitive.content,
                    debtorId = d.getValue("debtorId").jsonPrimitive.content,
                    creditorId = d.getValue("creditorId").jsonPrimitive.content,
                    currency = d["currency"]?.takeIf { it != JsonNull }?.jsonPrimitive?.content?.let(Currency::of),
                    amount = amount,
                    amountUsd = d["amountUsd"]?.jsonPrimitive?.content?.let(Money::parse) ?: amount,
                    breakdown = emptyMap(),
                )
            }
            // homeRates multiply into the home currency; HomeConverter wants "1 unit = X USD", so
            // the home currency's rate to USD is 1 / homeRates.USD.
            val homeRates = c.getValue("homeRates").jsonObject.mapValues { BigDecimal(it.value.jsonPrimitive.content) }
            val home = Currency.of(c["homeCurrency"]?.jsonPrimitive?.content ?: "USD")
            val rates = homeRates["USD"]?.takeIf { home != Currency.USD }
                ?.let { RatesToUsd.FALLBACK.with(home, BigDecimal.ONE.divide(it, java.math.MathContext.DECIMAL128)) }
                ?: RatesToUsd.FALLBACK
            val summary = BalanceSummary.summarize(debts, c.getValue("userId").jsonPrimitive.content, home, HomeConverter(home, rates)::value)
            val expected = c.getValue("expected").jsonObject
            val name = c.getValue("name").jsonPrimitive.content
            assertMoney(expected.getValue("owed").jsonPrimitive.content, summary.owed, name)
            assertMoney(expected.getValue("owe").jsonPrimitive.content, summary.owe, name)
        }
    }

    @Test fun netByPerson() {
        Fixtures.load("balances.json").getValue("netByPerson").jsonArray.map { it.jsonObject }.forEach { c ->
            val debts = c.getValue("debts").jsonArray.map { it.jsonObject }.map { d ->
                val amount = Money.parse(d.getValue("amount").jsonPrimitive.content)!!
                PairDebt(
                    groupId = d.getValue("groupId").jsonPrimitive.content,
                    debtorId = d.getValue("debtorId").jsonPrimitive.content,
                    creditorId = d.getValue("creditorId").jsonPrimitive.content,
                    currency = d["currency"]?.takeIf { it != JsonNull }?.jsonPrimitive?.content?.let(Currency::of),
                    amount = amount,
                    amountUsd = d["amountUsd"]?.jsonPrimitive?.content?.let(Money::parse) ?: amount,
                    breakdown = emptyMap(),
                )
            }
            val homeRates = c.getValue("homeRates").jsonObject.mapValues { BigDecimal(it.value.jsonPrimitive.content) }
            val home = Currency.of(c["homeCurrency"]?.jsonPrimitive?.content ?: "USD")
            val rates = homeRates["USD"]?.takeIf { home != Currency.USD }
                ?.let { RatesToUsd.FALLBACK.with(home, BigDecimal.ONE.divide(it, java.math.MathContext.DECIMAL128)) }
                ?: RatesToUsd.FALLBACK
            val name = c.getValue("name").jsonPrimitive.content
            val rows = PeopleNet.byPerson(debts, c.getValue("userId").jsonPrimitive.content, home, HomeConverter(home, rates)::value)
            val expected = c.getValue("expected").jsonArray.map { it.jsonObject }
            assertEquals(name, expected.map { it.getValue("otherId").jsonPrimitive.content }, rows.map { it.id })
            rows.zip(expected).forEach { (row, want) ->
                assertEquals(name, 0, Money.round(row.net, home).compareTo(Money.round(BigDecimal(want.getValue("net").jsonPrimitive.content), home)))
                assertEquals(name, want.getValue("groups").jsonPrimitive.content.toInt(), row.groupCount)
            }
        }
    }

    @Test fun decodesRpcTextMoneyExactly() {
        val json = """[{"group_id":"g","debtor_id":"d","creditor_id":"c","currency":null,"amount":"32.00",
            "amount_usd":"32.0000000001","breakdown":{"EUR":"20.00","USD":"10.10"}}]"""
        val debt = Json.decodeFromString<List<PairDebtRow>>(json).single().toDebt()
        assertNull(debt.currency)
        assertMoney("32", debt.amount)
        assertMoney("32.0000000001", debt.amountUsd)
        assertMoney("20", debt.breakdown.getValue(Currency.EUR))
        assertMoney("10.1", debt.breakdown.getValue(Currency.USD))
    }

    @Test fun homeConversion() {
        val rates = RatesToUsd.FALLBACK.with(Currency.EUR, BigDecimal("1.1"))
        assertMoney("10", rates.convert(BigDecimal.TEN, Currency.EUR, Currency.EUR))
        assertMoney("11", rates.convert(BigDecimal.TEN, Currency.EUR, Currency.USD))
        assertMoney("10", rates.convert(BigDecimal("11"), null, Currency.EUR))
    }

    @Test fun liveRatesAreInverted() {
        val rates = ExchangeRateService.parseLive("""{"result":"success","rates":{"USD":1,"EUR":0.8,"JPY":150,"GBP":0.5}}""")
        assertMoney("1.25", rates.rate(Currency.EUR))
        assertMoney("2", rates.rate(Currency.GBP))
        assertMoney("1", rates.rate(Currency.USD))
    }
}
