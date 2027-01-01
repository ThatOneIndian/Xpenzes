package com.hoshizora.xpenzes.feature.home

import com.hoshizora.xpenzes.Fixtures
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.ExpenseCategory
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Test
import java.math.BigDecimal
import java.time.Instant

/** shared/fixtures/categories.json */
class CategoryFixtureTest {
    private val file = Fixtures.load("categories.json")
    private fun cases(key: String) = file.getValue(key).jsonArray.map { it.jsonObject }
    private fun nullable(v: JsonElement?) = v?.takeIf { it != JsonNull }?.jsonPrimitive?.content

    @Test fun list() {
        assertEquals(cases("categories").map { it.getValue("id").jsonPrimitive.content }, ExpenseCategory.ALL.map { it.id })
        assertEquals(cases("categories").map { it.getValue("label").jsonPrimitive.content }, ExpenseCategory.ALL.map { it.label })
    }

    @Test fun guess() = cases("guessCategory").forEach {
        assertEquals("${it["input"]}", nullable(it["expected"]), ExpenseCategory.guess(nullable(it["input"])))
    }

    @Test fun lookup() = cases("getCategory").forEach {
        assertEquals(nullable(it["expected"]), ExpenseCategory.of(nullable(it["input"])).id)
    }
}

class HomeStatsTest {
    private val monthStart = Instant.ofEpochSecond(1_000_000)

    private fun share(
        amount: String,
        currency: Currency = Currency.USD,
        category: String? = "food",
        description: String? = "x",
        before: Boolean = false,
    ) = MyExpenseActivity.Share(
        BigDecimal(amount), currency, category, description,
        if (before) monthStart.minusSeconds(1) else monthStart.plusSeconds(60),
    )

    /** EUR counts double in "home" for these tests. */
    private val toHome = { a: BigDecimal, c: Currency, _: BigDecimal? -> if (c == Currency.EUR) a * BigDecimal(2) else a }

    private fun eq(expected: String, actual: BigDecimal) = assertEquals(0, BigDecimal(expected).compareTo(actual))

    @Test fun monthSpendingByCategory() {
        val activity = MyExpenseActivity(
            shares = listOf(
                share("10"), share("5", Currency.EUR), // food: 10 + 10 = 20
                share("7", category = "transport"),
                share("3", before = true), // last month
                share("50", category = "settlement"), // settlement
                share("40", category = "general", description = "💸 Settled up"),
                share("4", category = null), // -> general
            ),
        )
        val stats = HomeStats.compute(activity, monthStart, Currency.USD, toHome)
        assertEquals(listOf("food", "transport", "general"), stats.monthByCategory.map { it.id })
        listOf("20", "7", "4").zip(stats.monthByCategory).forEach { (e, r) -> eq(e, r.amount) }
        eq("31", stats.monthTotal)
    }

    @Test fun lifetimePaidAndCurrencyNets() {
        val activity = MyExpenseActivity(
            paid = listOf(MyExpenseActivity.Paid(BigDecimal(30), Currency.USD), MyExpenseActivity.Paid(BigDecimal(10), Currency.EUR)),
            shares = listOf(share("10"), share("10", Currency.EUR), share("0.004", Currency.GBP)),
        )
        val stats = HomeStats.compute(activity, monthStart, Currency.USD, toHome)
        eq("50", stats.lifetimePaid)
        assertEquals(listOf(Currency.USD), stats.currencyNets.map { it.currency })
        eq("20", stats.currencyNets.single().net)
    }
}
