@file:UseSerializers(BigDecimalAsText::class, InstantAsText::class)

package com.hoshizora.xpenzes.feature.home

import com.hoshizora.xpenzes.core.BigDecimalAsText
import com.hoshizora.xpenzes.core.InstantAsText
import com.hoshizora.xpenzes.core.money.Currency
import kotlinx.serialization.Serializable
import kotlinx.serialization.UseSerializers
import java.math.BigDecimal
import java.time.Instant
import java.time.ZoneId
import java.time.ZonedDateTime

/** The user's own expense activity, as loaded for Home. */
@Serializable
data class MyExpenseActivity(
    val paid: List<Paid> = emptyList(),
    val shares: List<Share> = emptyList(),
) {
    /** An expense the user paid for. */
    @Serializable
    data class Paid(val amount: BigDecimal, val currency: Currency, val rateToUsd: BigDecimal? = null)

    /** The user's share of an expense. */
    @Serializable
    data class Share(
        val amount: BigDecimal,
        val currency: Currency,
        val category: String?,
        val description: String?,
        val createdAt: Instant,
        /** The expense's saved rate (null: fallback), for converting to home (balances rule 4). */
        val rateToUsd: BigDecimal? = null,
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
            /** (amount, currency, the expense's saved rate) -> home currency. */
            toHome: (BigDecimal, Currency, BigDecimal?) -> BigDecimal,
        ): HomeStats {
            val lifetime = activity.paid.fold(BigDecimal.ZERO) { acc, p -> acc + toHome(p.amount, p.currency, p.rateToUsd) }

            // Each share converts at its own expense's saved rate, then sums per category.
            val byCategory = mutableMapOf<String, BigDecimal>()
            activity.shares
                .filter { !it.createdAt.isBefore(monthStart) && !isSettlement(it.category, it.description) }
                .forEach { s ->
                    val id = s.category ?: "general"
                    byCategory[id] = (byCategory[id] ?: BigDecimal.ZERO) + toHome(s.amount, s.currency, s.rateToUsd)
                }
            val rows = byCategory
                .map { (id, amount) -> CategoryRow(id, amount) }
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
