package com.hoshizora.xpenzes.feature.groupdetail

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str
import com.hoshizora.xpenzes.core.money.ExpenseCategory
import com.hoshizora.xpenzes.core.money.Money
import com.hoshizora.xpenzes.feature.balances.Prefs
import com.hoshizora.xpenzes.feature.home.HomeStats
import com.hoshizora.xpenzes.ui.components.exposeTestTags
import com.hoshizora.xpenzes.ui.theme.FontSizes
import com.hoshizora.xpenzes.ui.theme.Radii
import com.hoshizora.xpenzes.ui.theme.XpenzesColors
import java.math.BigDecimal
import java.math.RoundingMode
import java.time.Instant

/**
 * Pure numbers for a group's spending summary (specs/group-summary.md,
 * shared/fixtures/groupSummary.json). Amounts are in the home currency, rounded to `scale`.
 */
data class SpendingSummary(
    val total: BigDecimal = BigDecimal.ZERO,
    /** Counted expenses (rule 3). */
    val count: Int = 0,
    /** Pending, non-settlement expenses in the period (rule 6). */
    val pendingCount: Int = 0,
    val people: List<Person> = emptyList(),
    val categories: List<CategoryRow> = emptyList(),
) {
    data class Person(val userId: String, val paid: BigDecimal, val share: BigDecimal, val isFormer: Boolean) {
        /** Rounded paid − rounded share (rule 4.3). */
        val net: BigDecimal get() = paid - share
    }

    data class CategoryRow(val id: String, val amount: BigDecimal)

    enum class Period(val tag: String) { ALL("all"), MONTH("month") }

    /** Whole percent of the total (rule 5); 0 when nothing was spent. */
    fun percent(row: CategoryRow): Int =
        if (total.signum() <= 0) 0
        else row.amount.multiply(BigDecimal(100)).divide(total, 0, RoundingMode.HALF_UP).toInt()

    companion object {
        private fun inPeriod(e: GroupExpense, since: Instant?) = since == null || !e.createdAt.isBefore(since)

        /** Rule 1: what the summary counts. */
        fun isCounted(e: GroupExpense, since: Instant?) = !e.isSettlement && !e.isPending && inPeriod(e, since)

        /**
         * @param members current members, in the group's member order.
         * @param since start of the period; null is all time.
         * @param scale the home currency's decimals.
         * @param toHome an amount of this expense (its total or a share), in the home currency.
         */
        fun compute(
            expenses: List<GroupExpense>,
            shares: List<ExpenseShare>,
            members: List<String>,
            since: Instant?,
            scale: Int,
            toHome: (GroupExpense, BigDecimal) -> BigDecimal,
        ): SpendingSummary {
            fun round(v: BigDecimal) = v.setScale(scale, RoundingMode.HALF_UP)
            val counted = expenses.filter { isCounted(it, since) }
            val pendingCount = expenses.count { !it.isSettlement && it.isPending && inPeriod(it, since) }

            var total = BigDecimal.ZERO
            val paid = mutableMapOf<String, BigDecimal>()
            val owed = mutableMapOf<String, BigDecimal>()
            val byCategory = mutableMapOf<String, BigDecimal>()
            val countedById = counted.associateBy { it.id }
            for (e in counted) {
                val value = toHome(e, e.amount)
                total += value
                e.paidAmounts.forEach { p -> paid[p.userId] = (paid[p.userId] ?: BigDecimal.ZERO) + toHome(e, p.amount) }
                val cat = e.category ?: "general"
                byCategory[cat] = (byCategory[cat] ?: BigDecimal.ZERO) + value
            }
            for (s in shares) {
                val e = countedById[s.expenseId] ?: continue
                owed[s.userId] = (owed[s.userId] ?: BigDecimal.ZERO) + toHome(e, s.amount)
            }

            // Rule 4.4-4.5: members always; anyone else only with something to show.
            val memberSet = members.toSet()
            val former = (paid.keys + owed.keys).filter { it !in memberSet }.distinct().sortedBy { it.lowercase() }
            val people = (members + former).mapIndexedNotNull { index, id ->
                val p = Person(id, round(paid[id] ?: BigDecimal.ZERO), round(owed[id] ?: BigDecimal.ZERO), id !in memberSet)
                if (p.isFormer && p.paid.signum() == 0 && p.share.signum() == 0) null else p to index
            }.sortedWith(compareByDescending<Pair<Person, Int>> { it.first.share }.thenBy { it.second }).map { it.first }

            // Rule 5: hide rows that round to zero; ties in the standard category order.
            val order = ExpenseCategory.ALL.map { it.id }
            fun rank(id: String) = order.indexOf(id).let { if (it < 0) order.size else it }
            val categories = byCategory.map { (id, v) -> CategoryRow(id, round(v)) }
                .filter { it.amount.signum() != 0 }
                .sortedWith(compareByDescending<CategoryRow> { it.amount }.thenBy { rank(it.id) }.thenBy { it.id })

            return SpendingSummary(round(total), counted.size, pendingCount, people, categories)
        }
    }
}

/** specs/group-summary.md: total, who paid what vs. their share, and spending by category. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun GroupSummarySheet(data: GroupDetailData, me: String?, prefs: Prefs, onDismiss: () -> Unit) {
    var period by rememberSaveable { mutableStateOf(SpendingSummary.Period.ALL) }
    val home = prefs.homeCurrency
    val converter = prefs.converter
    val summary = SpendingSummary.compute(
        data.expenses, data.shares, data.members.map { it.userId },
        since = if (period == SpendingSummary.Period.MONTH) HomeStats.startOfMonth() else null, scale = home.decimals,
    ) { e, amount -> converter.value(amount, e.currency, e.rateToUsd) }

    ModalBottomSheet(modifier = Modifier.exposeTestTags(), onDismissRequest = onDismiss, containerColor = XpenzesColors.surface) {
        Column(
            verticalArrangement = Arrangement.spacedBy(16.dp),
            modifier = Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(bottom = 32.dp),
        ) {
            Text(str(R.string.spending_summary), color = XpenzesColors.text, fontSize = FontSizes.title, fontWeight = FontWeight.SemiBold)

            Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                SpendingSummary.Period.entries.forEach { option ->
                    val on = period == option
                    Text(
                        str(if (option == SpendingSummary.Period.ALL) R.string.all_time else R.string.this_month),
                        color = if (on) XpenzesColors.background else XpenzesColors.text, fontWeight = FontWeight.SemiBold,
                        style = MaterialTheme.typography.bodySmall,
                        modifier = Modifier.background(if (on) XpenzesColors.accent else XpenzesColors.fill, CircleShape)
                            .clickable { period = option }.semantics { selected = on }
                            .padding(horizontal = 14.dp, vertical = 8.dp).testTag("summary_period_${option.tag}"),
                    )
                }
            }

            SummaryCard {
                Text(str(R.string.total_spent), color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
                Text(Money.format(summary.total, home), color = XpenzesColors.text, fontSize = FontSizes.heading,
                    fontWeight = FontWeight.SemiBold, modifier = Modifier.testTag("summary_total"))
                Text(if (summary.count == 1) str(R.string.s_1_expense) else str(R.string.n_expenses, summary.count),
                    color = XpenzesColors.text, style = MaterialTheme.typography.bodySmall, modifier = Modifier.testTag("summary_count"))
                Text(str(R.string.in_n_settle_ups_and_pending_expenses_arent_counted, home.code),
                    color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall)
                if (summary.pendingCount > 0) Text(
                    "⏳ " + if (summary.pendingCount == 1) str(R.string.s_1_pending_expense_isnt_counted_yet)
                    else str(R.string.n_pending_expenses_arent_counted_yet, summary.pendingCount),
                    color = XpenzesColors.warning, style = MaterialTheme.typography.labelSmall, modifier = Modifier.testTag("summary_pending_note"),
                )
            }

            if (summary.count == 0) {
                Text(str(R.string.no_spending_in_this_period), color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall,
                    modifier = Modifier.testTag("summary_empty"))
            } else {
                SummaryCard {
                    Text(str(R.string.who_paid_what), color = XpenzesColors.text, fontSize = FontSizes.title, fontWeight = FontWeight.Medium)
                    Text(str(R.string.share_is_each_persons_part_of_the_spending_settle_ups_arent), color = XpenzesColors.textMuted,
                        style = MaterialTheme.typography.labelSmall)
                    Column(verticalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.padding(top = 8.dp).testTag("summary_people_list")) {
                        summary.people.forEach { p ->
                            val name = when {
                                p.userId == me -> str(R.string.you)
                                else -> data.members.firstOrNull { it.userId == p.userId }?.firstName ?: str(R.string.former_member)
                            }
                            val netColor = when (p.net.signum()) { 1 -> XpenzesColors.success; -1 -> XpenzesColors.danger; else -> XpenzesColors.textMuted }
                            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().testTag("summary_person_${p.userId}")) {
                                Column(Modifier.weight(1f)) {
                                    Text(name, color = XpenzesColors.text, fontWeight = FontWeight.Medium)
                                    Text(str(R.string.paid_n_share_n2, Money.format(p.paid, home), Money.format(p.share, home)),
                                        color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall)
                                }
                                Text((if (p.net.signum() > 0) "+" else "") + Money.format(p.net, home), color = netColor, fontWeight = FontWeight.SemiBold)
                            }
                        }
                    }
                }

                SummaryCard {
                    Text(str(R.string.by_category), color = XpenzesColors.text, fontSize = FontSizes.title, fontWeight = FontWeight.Medium)
                    Column(verticalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.padding(top = 8.dp).testTag("summary_category_list")) {
                        summary.categories.forEach { row ->
                            val c = ExpenseCategory.of(row.id)
                            val percent = summary.percent(row)
                            Column(verticalArrangement = Arrangement.spacedBy(6.dp), modifier = Modifier.fillMaxWidth().testTag("summary_category_${row.id}")) {
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Text("${c.emoji} ${c.label}", color = XpenzesColors.text, modifier = Modifier.weight(1f))
                                    Text(Money.format(row.amount, home), color = XpenzesColors.text, fontWeight = FontWeight.SemiBold)
                                    Text("$percent%", color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall,
                                        textAlign = TextAlign.End, modifier = Modifier.width(44.dp))
                                }
                                Box(Modifier.fillMaxWidth().height(6.dp).background(XpenzesColors.fill, CircleShape)) {
                                    if (percent > 0) Box(Modifier.fillMaxWidth(percent / 100f).height(6.dp).background(c.color, CircleShape))
                                }
                            }
                        }
                    }
                }
            }
            Spacer(Modifier.height(8.dp))
        }
    }
}

@Composable
private fun SummaryCard(content: @Composable () -> Unit) {
    Column(
        verticalArrangement = Arrangement.spacedBy(4.dp),
        modifier = Modifier.fillMaxWidth()
            .background(XpenzesColors.surfaceRaised, RoundedCornerShape(Radii.xl))
            .border(1.dp, XpenzesColors.border, RoundedCornerShape(Radii.xl))
            .padding(18.dp),
    ) { content() }
}
