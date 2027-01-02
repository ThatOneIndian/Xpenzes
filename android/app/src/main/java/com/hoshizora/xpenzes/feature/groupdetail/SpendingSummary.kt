package com.hoshizora.xpenzes.feature.groupdetail

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Share
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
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
import java.time.LocalDate
import java.time.ZoneId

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

    /** One line of "How is this calculated?" (rule 31): a counted expense and my part of it. */
    data class Part(val expense: GroupExpense, val amount: BigDecimal, val share: BigDecimal)

    data class CategoryRow(val id: String, val amount: BigDecimal)

    enum class Period(val tag: String) { ALL("all"), MONTH("month"), CUSTOM("custom") }

    /** Whole percent of the total (rule 5); 0 when nothing was spent. */
    fun percent(row: CategoryRow): Int =
        if (total.signum() <= 0) 0
        else row.amount.multiply(BigDecimal(100)).divide(total, 0, RoundingMode.HALF_UP).toInt()

    companion object {
        private fun inPeriod(e: GroupExpense, since: Instant?, until: Instant?) =
            (since == null || !e.createdAt.isBefore(since)) && (until == null || e.createdAt.isBefore(until))

        /** Rule 1: what the summary counts. */
        fun isCounted(e: GroupExpense, since: Instant?, until: Instant? = null) =
            !e.isSettlement && !e.isPending && inPeriod(e, since, until)

        /**
         * @param members current members, in the group's member order.
         * @param since start of the period; null is all time.
         * @param until end of the period, not included; null is open (rule 8).
         * @param scale the home currency's decimals.
         * @param toHome an amount of this expense (its total or a share), in the home currency.
         */
        fun compute(
            expenses: List<GroupExpense>,
            shares: List<ExpenseShare>,
            members: List<String>,
            since: Instant?,
            scale: Int,
            until: Instant? = null,
            toHome: (GroupExpense, BigDecimal) -> BigDecimal,
        ): SpendingSummary {
            fun round(v: BigDecimal) = v.setScale(scale, RoundingMode.HALF_UP)
            val counted = expenses.filter { isCounted(it, since, until) }
            val pendingCount = expenses.count { !it.isSettlement && it.isPending && inPeriod(it, since, until) }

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

        /** Rule 31: the counted expenses, newest first, each rounded on its own. */
        fun parts(
            expenses: List<GroupExpense>,
            shares: List<ExpenseShare>,
            me: String?,
            since: Instant?,
            scale: Int,
            until: Instant? = null,
            toHome: (GroupExpense, BigDecimal) -> BigDecimal,
        ): List<Part> {
            fun round(v: BigDecimal) = v.setScale(scale, RoundingMode.HALF_UP)
            val mine = shares.filter { it.userId == me }.groupBy { it.expenseId }
            return expenses.filter { isCounted(it, since, until) }
                .sortedWith(compareByDescending<GroupExpense> { it.createdAt }.thenByDescending { it.id })
                .map { e -> Part(e, round(toHome(e, e.amount)), round(toHome(e, mine[e.id].orEmpty().sumOf { it.amount }))) }
        }
    }
}

/**
 * specs/group-summary.md, the Stats sheet: total, highlights, spending over time, who paid what vs.
 * their share, and spending by category.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun GroupSummarySheet(
    data: GroupDetailData, title: String, me: String?, prefs: Prefs, onOpenExpense: (Long) -> Unit, onDismiss: () -> Unit,
) {
    var period by rememberSaveable { mutableStateOf(SpendingSummary.Period.ALL) }
    val home = prefs.homeCurrency
    val converter = prefs.converter
    // Rule 8, both days included. Epoch days, so they survive rotation; opened on the oldest expense to today.
    val zone = ZoneId.systemDefault()
    var fromDay by rememberSaveable {
        val oldest = data.expenses.minOfOrNull { it.createdAt }?.atZone(zone)?.toLocalDate() ?: LocalDate.now(zone)
        mutableLongStateOf(minOf(oldest, LocalDate.now(zone)).toEpochDay())
    }
    var toDay by rememberSaveable { mutableLongStateOf(LocalDate.now(zone).toEpochDay()) }
    val (since, until) = when (period) {
        SpendingSummary.Period.ALL -> null to null
        SpendingSummary.Period.MONTH -> HomeStats.startOfMonth() to null
        SpendingSummary.Period.CUSTOM -> GroupStats.bounds(LocalDate.ofEpochDay(fromDay), LocalDate.ofEpochDay(toDay), zone)
    }
    val (summary, stats) = remember(data, home, converter, since, until, zone) {
        val members = data.members.map { it.userId }
        val toHome = { e: GroupExpense, amount: BigDecimal -> converter.value(amount, e.currency, e.rateToUsd) }
        val summary = SpendingSummary.compute(data.expenses, data.shares, members, since, home.decimals, until, toHome)
        summary to GroupStats.compute(data.expenses, data.shares, members, summary, since, until, home.decimals, zone, toHome)
    }
    var sharing by rememberSaveable { mutableStateOf(false) }
    var comparing by rememberSaveable { mutableStateOf(false) }
    var showParts by rememberSaveable { mutableStateOf(false) }
    val nameOf = { id: String ->
        if (id == me) str(R.string.you)
        else data.members.firstOrNull { it.userId == id }?.firstName ?: str(R.string.former_member)
    }

    ModalBottomSheet(modifier = Modifier.exposeTestTags(), onDismissRequest = onDismiss, containerColor = XpenzesColors.surface) {
        Column(
            verticalArrangement = Arrangement.spacedBy(16.dp),
            modifier = Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(bottom = 32.dp),
        ) {
            Text(str(R.string.stats), color = XpenzesColors.text, fontSize = FontSizes.title, fontWeight = FontWeight.SemiBold)

            // Scrolls sideways when large text makes the three wider than the screen.
            Row(horizontalArrangement = Arrangement.spacedBy(4.dp), modifier = Modifier.horizontalScroll(rememberScrollState())) {
                SpendingSummary.Period.entries.forEach { option ->
                    val on = period == option
                    Text(
                        str(when (option) {
                            SpendingSummary.Period.ALL -> R.string.all_time
                            SpendingSummary.Period.MONTH -> R.string.this_month
                            SpendingSummary.Period.CUSTOM -> R.string.custom
                        }),
                        color = if (on) XpenzesColors.background else XpenzesColors.text, fontWeight = FontWeight.SemiBold,
                        style = MaterialTheme.typography.bodySmall, maxLines = 1, softWrap = false,
                        modifier = Modifier.background(if (on) XpenzesColors.accent else XpenzesColors.fill, CircleShape)
                            .clickable { period = option }.semantics { selected = on }
                            .padding(horizontal = 14.dp, vertical = 8.dp).testTag("summary_period_${option.tag}"),
                    )
                }
            }

            if (period == SpendingSummary.Period.CUSTOM) Column {
                // Moving one end past the other takes the other along.
                StatsDateField(R.string.from, "stats_date_from", LocalDate.ofEpochDay(fromDay)) {
                    fromDay = it.toEpochDay(); toDay = maxOf(toDay, fromDay)
                }
                StatsDateField(R.string.to, "stats_date_to", LocalDate.ofEpochDay(toDay)) {
                    toDay = it.toEpochDay(); fromDay = minOf(fromDay, toDay)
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
                val mine = summary.people.firstOrNull { it.userId == me && !it.isFormer }
                if (mine != null && summary.count > 0) StatsLine(
                    str(R.string.you_paid_n_your_share_n2, Money.format(mine.paid, home), Money.format(mine.share, home)), "stats_mine")
                stats.perPerson?.let { StatsLine(str(R.string.n_per_person, Money.format(it.amount, home)), "stats_per_person") }
                stats.perDay?.let { StatsLine(str(R.string.n_per_day_over_n2_days, Money.format(it.amount, home), it.days), "stats_per_day") }
                if (summary.pendingCount > 0) Text(
                    "⏳ " + if (summary.pendingCount == 1) str(R.string.s_1_pending_expense_isnt_counted_yet)
                    else str(R.string.n_pending_expenses_arent_counted_yet, summary.pendingCount),
                    color = XpenzesColors.warning, style = MaterialTheme.typography.labelSmall, modifier = Modifier.testTag("summary_pending_note"),
                )
                if (summary.count > 0) {
                    TextButton(onClick = { showParts = !showParts }, contentPadding = PaddingValues(0.dp), modifier = Modifier.testTag("stats_parts_toggle")) {
                        Text(str(R.string.how_is_this_calculated) + if (showParts) " ▴" else " ▾", color = XpenzesColors.accent,
                            style = MaterialTheme.typography.bodySmall)
                    }
                    if (showParts) {
                        val parts = remember(data, me, home, converter, since, until) {
                            SpendingSummary.parts(data.expenses, data.shares, me, since, home.decimals, until) { e, amount ->
                                converter.value(amount, e.currency, e.rateToUsd)
                            }
                        }
                        SummaryParts(parts, summary.total, mine, home, nameOf, onOpenExpense)
                    }
                }
            }

            if (summary.count > 0) {
                TextButton(onClick = { sharing = true }, modifier = Modifier.testTag("stats_share_button")) {
                    Icon(Icons.Filled.Share, contentDescription = null, tint = XpenzesColors.accent)
                    Text(str(R.string.share_as_a_picture), color = XpenzesColors.accent, modifier = Modifier.padding(start = 8.dp))
                }
                TextButton(onClick = { comparing = true }, modifier = Modifier.testTag("stats_compare_button")) {
                    Text(str(R.string.compare_with_another_group), color = XpenzesColors.accent)
                }
            }

            if (summary.count == 0) {
                Text(str(R.string.no_spending_in_this_period), color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall,
                    modifier = Modifier.testTag("summary_empty"))
            } else {
                StatsHighlights(stats, data.expenses, home, nameOf, onOpenExpense)
                stats.timeline?.let { StatsTimeline(it, home) }

                SummaryCard {
                    Text(str(R.string.who_paid_what), color = XpenzesColors.text, fontSize = FontSizes.title, fontWeight = FontWeight.Medium)
                    Text(str(R.string.share_is_each_persons_part_of_the_spending_settle_ups_arent), color = XpenzesColors.textMuted,
                        style = MaterialTheme.typography.labelSmall)
                    Column(verticalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.padding(top = 8.dp).testTag("summary_people_list")) {
                        summary.people.forEach { p ->
                            val name = nameOf(p.userId)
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
                                stats.categoryLeaders[row.id]?.let {
                                    Text(str(R.string.most_n, names(it.ids, nameOf)), color = XpenzesColors.textMuted,
                                        style = MaterialTheme.typography.labelSmall)
                                }
                            }
                        }
                    }
                }
            }
            Spacer(Modifier.height(8.dp))
        }
    }
    if (sharing && summary.count > 0) StatsShareSheet(data, summary, stats, home) { sharing = false }
    if (comparing) CompareGroupsSheet(data, title, me, prefs) { comparing = false }
}

@Composable
private fun StatsLine(text: String, tag: String) =
    Text(text, color = XpenzesColors.text, style = MaterialTheme.typography.bodySmall, modifier = Modifier.testTag(tag))

@Composable
internal fun SummaryCard(content: @Composable () -> Unit) {
    Column(
        verticalArrangement = Arrangement.spacedBy(4.dp),
        modifier = Modifier.fillMaxWidth()
            .background(XpenzesColors.surfaceRaised, RoundedCornerShape(Radii.xl))
            .border(1.dp, XpenzesColors.border, RoundedCornerShape(Radii.xl))
            .padding(18.dp),
    ) { content() }
}
