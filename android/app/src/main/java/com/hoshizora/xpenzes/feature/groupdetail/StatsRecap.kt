package com.hoshizora.xpenzes.feature.groupdetail

import androidx.annotation.StringRes
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.dateFormatter
import com.hoshizora.xpenzes.core.l10n.str
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.Money
import java.math.BigDecimal

/** What the shared picture says (specs/group-summary.md rules 21-24). Text only, so it can be tested. */
data class StatsRecap(
    val title: String,
    val dates: String,
    /** Null when amounts are hidden: the number of expenses takes its place. */
    val total: String?,
    val count: String,
    val perPerson: String?,
    val rows: List<Row>,
    val categories: List<Category>,
) {
    /** `detail` is the amount or count; null when amounts are hidden. */
    data class Row(@param:StringRes val label: Int, val value: String, val detail: String?)
    data class Category(val id: String, val percent: Int, val amount: String?)

    companion object {
        fun of(data: GroupDetailData, summary: SpendingSummary, stats: GroupStats, currency: Currency, showNames: Boolean, showAmounts: Boolean): StatsRecap {
            fun money(amount: BigDecimal) = if (showAmounts) Money.format(amount, currency) else null
            fun expenses(count: Int) = if (count == 1) str(R.string.s_1_expense) else str(R.string.n_expenses, count)
            // Rule 22: first names for everyone, me included.
            fun people(ids: List<String>) = names(ids) { id ->
                data.members.firstOrNull { it.userId == id }?.firstName ?: str(R.string.former_member)
            }
            val dates = dateFormatter()
            return StatsRecap(
                title = when {
                    !data.info.isDirect -> data.info.name
                    showNames -> data.members.joinToString(" & ") { it.firstName }
                    else -> str(R.string.stats)
                },
                dates = listOfNotNull(stats.firstDay, stats.lastDay).distinct().joinToString(" – ") { dates.format(it) },
                total = money(summary.total),
                count = expenses(summary.count),
                perPerson = stats.perPerson?.let { money(it.amount) }?.let { str(R.string.n_per_person, it) },
                rows = listOfNotNull(
                    stats.spentMost?.takeIf { showNames }?.let { Row(R.string.spent_the_most, people(it.ids), money(it.amount)) },
                    stats.paidMost?.takeIf { showNames }?.let { Row(R.string.paid_the_most, people(it.ids), money(it.amount)) },
                    stats.biggest?.let { top ->
                        data.expenses.firstOrNull { it.id == top.expenseId }?.let { Row(R.string.biggest_expense, it.description, money(top.amount)) }
                    },
                    stats.priciestDay?.let { Row(R.string.priciest_day, dates.format(it.day), money(it.amount)) },
                    stats.mostAdded?.takeIf { showNames }?.let { Row(R.string.most_expenses_added, people(it.ids), expenses(it.count)) },
                ),
                categories = summary.categories.take(3).map { Category(it.id, summary.percent(it), money(it.amount)) },
            )
        }
    }
}
