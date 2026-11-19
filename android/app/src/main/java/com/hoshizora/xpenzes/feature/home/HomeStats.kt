package com.hoshizora.xpenzes.feature.home

import com.hoshizora.xpenzes.core.money.Currency
import java.math.BigDecimal
import java.time.Instant
import java.time.ZoneId
import java.time.ZonedDateTime

/** The user's own expense activity, as loaded for Home. */
data class MyExpenseActivity(
    val paid: List<Paid> = emptyList(),
    val shares: List<Share> = emptyList(),
) {
    /** An expense the user paid for. */
    data class Paid(val amount: BigDecimal, val currency: Currency)

    /** The user's share of an expense. */
    data class Share(
        val amount: BigDecimal,
        val currency: Currency,
        val category: String?,
        val description: String?,
        val createdAt: Instant,
    )
}

/** Pure numbers for the Home dashboard (specs/home.md). */
data class HomeStats(
    /** Everything the user has paid, in home currency. */
    val lifetimePaid: BigDecimal = BigDecimal.ZERO,
    /** This month's spending by category (shares, settlements excluded), biggest first. */
    val monthByCategory: List<CategoryRow> = emptyList(),
    /** Paid minus owed per original currency, hiding near-zero rows. */
    val currencyNets: List<CurrencyNet> = emptyList(),
) {
    data class CategoryRow(val id: String, val amount: BigDecimal)
    data class CurrencyNet(val currency: Currency, val net: BigDecimal)

    val monthTotal: BigDecimal get() = monthByCategory.fold(BigDecimal.ZERO) { acc, r -> acc + r.amount }

    companion object {
        private val THRESHOLD = BigDecimal("0.005")
        private val CENT = BigDecimal("0.01")

        /** Settlements are expenses too; legacy also marked them with a 💸 description. */
        fun isSettlement(category: String?, description: String?) =
            category == "settlement" || (description ?: "").startsWith("💸")

        fun startOfMonth(now: ZonedDateTime = ZonedDateTime.now(ZoneId.systemDefault())): Instant =
            now.withDayOfMonth(1).toLocalDate().atStartOfDay(now.zone).toInstant()

        fun compute(
            activity: MyExpenseActivity,
            monthStart: Instant,
            toHome: (BigDecimal, Currency) -> BigDecimal,
        ): HomeStats {
            val lifetime = activity.paid.fold(BigDecimal.ZERO) { acc, p -> acc + toHome(p.amount, p.currency) }

            val byCategory = mutableMapOf<String, MutableMap<Currency, BigDecimal>>()
            activity.shares
                .filter { !it.createdAt.isBefore(monthStart) && !isSettlement(it.category, it.description) }
                .forEach { s ->
                    val bucket = byCategory.getOrPut(s.category ?: "general") { mutableMapOf() }
                    bucket[s.currency] = (bucket[s.currency] ?: BigDecimal.ZERO) + s.amount
                }
            val rows = byCategory
                .map { (id, amounts) -> CategoryRow(id, amounts.entries.fold(BigDecimal.ZERO) { acc, e -> acc + toHome(e.value, e.key) }) }
                .filter { it.amount > THRESHOLD }
                .sortedByDescending { it.amount }

            val nets = mutableMapOf<Currency, BigDecimal>()
            activity.paid.forEach { nets[it.currency] = (nets[it.currency] ?: BigDecimal.ZERO) + it.amount }
            activity.shares.forEach { nets[it.currency] = (nets[it.currency] ?: BigDecimal.ZERO) - it.amount }
            val currencyNets = Currency.entries.mapNotNull { c ->
                nets[c]?.takeIf { it.abs() >= CENT }?.let { CurrencyNet(c, it) }
            }
            return HomeStats(lifetime, rows, currencyNets)
        }
    }
}
