package com.hoshizora.xpenzes.feature.groupdetail

import android.text.format.DateFormat
import androidx.annotation.StringRes
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.DatePicker
import androidx.compose.material3.DatePickerDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SelectableDates
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberDatePickerState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.AppStrings
import com.hoshizora.xpenzes.core.l10n.dateFormatter
import com.hoshizora.xpenzes.core.l10n.str
import com.hoshizora.xpenzes.core.l10n.strPlural
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.Money
import com.hoshizora.xpenzes.ui.components.exposeTestTags
import com.hoshizora.xpenzes.ui.theme.FontSizes
import com.hoshizora.xpenzes.ui.theme.XpenzesColors
import java.math.BigDecimal
import java.math.RoundingMode
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter

/** "Alex, Blair", or "Alex、Blair" in Japanese and Chinese. */
internal fun names(ids: List<String>, nameOf: (String) -> String): String =
    ids.joinToString(if (AppStrings.locale.language in setOf("ja", "zh")) "、" else ", ") { nameOf(it) }

private class Highlight(val tag: String, @param:StringRes val label: Int, val value: String, val detail: String, val expenseId: Long? = null)

/** specs/group-summary.md, "Highlights". Nothing at all when there are no rows. */
@Composable
internal fun StatsHighlights(stats: GroupStats, expenses: List<GroupExpense>, home: Currency, nameOf: (String) -> String, onOpenExpense: (Long) -> Unit) {
    fun people(tag: String, @StringRes label: Int, leader: GroupStats.Leader?) =
        leader?.let { Highlight(tag, label, names(it.ids, nameOf), Money.format(it.amount, home)) }
    fun description(id: Long) = expenses.firstOrNull { it.id == id }?.description.orEmpty()
    val rows = listOfNotNull(
        people("stats_spent_most", R.string.spent_the_most, stats.spentMost),
        people("stats_spent_least", R.string.spent_the_least, stats.spentLeast),
        people("stats_paid_most", R.string.paid_the_most, stats.paidMost),
        stats.biggest?.let { Highlight("stats_biggest", R.string.biggest_expense, description(it.expenseId), Money.format(it.amount, home), it.expenseId) },
        stats.priciestDay?.let { Highlight("stats_priciest_day", R.string.priciest_day, dateFormatter().format(it.day), Money.format(it.amount, home)) },
        stats.mostAdded?.let {
            Highlight("stats_most_added", R.string.most_expenses_added, names(it.ids, nameOf),
                if (it.count == 1) str(R.string.s_1_expense) else str(R.string.n_expenses, it.count))
        },
        stats.mostTalked?.let { Highlight("stats_most_talked", R.string.most_talked_about, description(it.expenseId), strPlural(R.plurals.n_comments, it.count), it.expenseId) },
    )
    if (rows.isEmpty()) return
    SummaryCard {
        Text(str(R.string.highlights), color = XpenzesColors.text, fontSize = FontSizes.title, fontWeight = FontWeight.Medium)
        Text(str(R.string.spent_is_each_persons_share_paid_is_what_they_put_in_up_fron), color = XpenzesColors.textMuted,
            style = MaterialTheme.typography.labelSmall)
        Column(Modifier.padding(top = 4.dp).testTag("stats_highlights")) {
            rows.forEach { row ->
                val tap = row.expenseId?.let { id -> Modifier.clickable { onOpenExpense(id) } } ?: Modifier
                Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier.fillMaxWidth().then(tap).heightIn(min = 48.dp).padding(vertical = 4.dp).testTag(row.tag)) {
                    Text(str(row.label), color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall, modifier = Modifier.weight(1f))
                    Column(horizontalAlignment = Alignment.End, modifier = Modifier.weight(1.2f)) {
                        Text(row.value, color = if (row.expenseId != null) XpenzesColors.accent else XpenzesColors.text, fontWeight = FontWeight.Medium,
                            textAlign = TextAlign.End, maxLines = 3, overflow = TextOverflow.Ellipsis)
                        Text(row.detail, color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall)
                    }
                }
            }
        }
    }
}

/** Rule 31, "How is this calculated?": the expenses behind the total, and the totals they add up to. */
@Composable
internal fun SummaryParts(
    parts: List<SpendingSummary.Part>, total: BigDecimal,
    /** Null when I'm not a member: no shares then. */
    mine: SpendingSummary.Person?,
    home: Currency, nameOf: (String) -> String, onOpenExpense: (Long) -> Unit,
) {
    var limit by rememberSaveable { mutableIntStateOf(20) }
    val small = MaterialTheme.typography.labelSmall
    Text(str(R.string.every_expense_in_this_total_newest_first_other_currencies_ar, home.code), color = XpenzesColors.textMuted, style = small)
    Column(Modifier.testTag("stats_parts_list")) {
        parts.take(limit).forEach { part ->
            val e = part.expense
            val payers = if (e.paidAmounts.isEmpty()) str(R.string.someone) else names(e.paidAmounts.map { it.userId }, nameOf)
            val date = dateFormatter().format(e.createdAt.atZone(ZoneId.systemDefault()))
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.fillMaxWidth()
                .clickable { onOpenExpense(e.id) }.heightIn(min = 48.dp).padding(vertical = 8.dp).testTag("stats_part_${e.id}")) {
                Column(Modifier.weight(1f)) {
                    Text(e.description, color = XpenzesColors.text, style = MaterialTheme.typography.bodySmall, fontWeight = FontWeight.Medium,
                        maxLines = 2, overflow = TextOverflow.Ellipsis)
                    Text(str(R.string.n_n2_paid, date, payers), color = XpenzesColors.textMuted, style = small)
                    if (e.currency != home) Text(Money.format(e.amount, e.currency), color = XpenzesColors.textMuted, style = small)
                }
                Column(horizontalAlignment = Alignment.End) {
                    Text(Money.format(part.amount, home), color = XpenzesColors.text, style = MaterialTheme.typography.bodySmall, fontWeight = FontWeight.SemiBold)
                    if (mine != null) Text(str(R.string.your_share_n, Money.format(part.share, home)), color = XpenzesColors.textMuted, style = small)
                }
            }
        }
    }
    if (parts.size > limit) TextButton(onClick = { limit += 50 }, contentPadding = PaddingValues(0.dp), modifier = Modifier.testTag("stats_parts_more")) {
        Text(str(R.string.show_more), color = XpenzesColors.accent, style = MaterialTheme.typography.bodySmall)
    }
    HorizontalDivider(color = XpenzesColors.border)
    PartsSum(R.string.total_spent, total, home, "stats_parts_total")
    if (mine != null) {
        PartsSum(R.string.your_share, mine.share, home, "stats_parts_share")
        PartsSum(R.string.you_paid, mine.paid, home, "stats_parts_paid")
    }
    // Rule 32.
    val differs = parts.sumOf { it.amount }.compareTo(total) != 0 || (mine != null && parts.sumOf { it.share }.compareTo(mine.share) != 0)
    if (differs) Text(str(R.string.amounts_are_rounded_so_the_list_can_differ_slightly_from_the), color = XpenzesColors.textMuted, style = small, modifier = Modifier.testTag("stats_parts_rounding"))
}

@Composable
private fun PartsSum(@StringRes label: Int, amount: BigDecimal, home: Currency, tag: String) {
    Row(Modifier.fillMaxWidth().testTag(tag)) {
        Text(str(label), color = XpenzesColors.text, style = MaterialTheme.typography.bodySmall, modifier = Modifier.weight(1f))
        Text(Money.format(amount, home), color = XpenzesColors.text, style = MaterialTheme.typography.bodySmall, fontWeight = FontWeight.SemiBold)
    }
}

/** specs/group-summary.md, "Spending over time": one bar per day, month or year. */
@Composable
internal fun StatsTimeline(timeline: GroupStats.Timeline, home: Currency) {
    // The tapped bar; the highest one until then, or when the period no longer has it.
    var picked by remember { mutableStateOf<LocalDate?>(null) }
    val highest = timeline.highest
    val selected = timeline.bars.firstOrNull { it.day == picked } ?: highest
    val formatter = remember(timeline.unit, AppStrings.locale) { barFormatter(timeline.unit) }
    SummaryCard {
        Text(str(R.string.spending_over_time), color = XpenzesColors.text, fontSize = FontSizes.title, fontWeight = FontWeight.Medium)
        Text("${formatter.format(selected.day)} · ${Money.format(selected.amount, home)}", color = XpenzesColors.textMuted,
            style = MaterialTheme.typography.bodySmall, modifier = Modifier.testTag("stats_timeline_selected"))
        Row(horizontalArrangement = Arrangement.spacedBy(if (timeline.bars.size > 12) 2.dp else 6.dp),
            modifier = Modifier.fillMaxWidth().padding(top = 8.dp).height(110.dp).testTag("stats_timeline")) {
            timeline.bars.forEach { bar ->
                val on = bar.day == selected.day
                val label = "${formatter.format(bar.day)}, ${Money.format(bar.amount, home)}"
                Box(contentAlignment = Alignment.BottomCenter, modifier = Modifier.weight(1f).fillMaxHeight()
                    .clickable { picked = bar.day }.semantics { this.selected = on; contentDescription = label }) {
                    val percent = if (highest.amount.signum() <= 0) 0
                        else bar.amount.multiply(BigDecimal(100)).divide(highest.amount, 0, RoundingMode.HALF_UP).toInt()
                    Box(Modifier.fillMaxWidth().heightIn(min = 2.dp).fillMaxHeight(percent / 100f)
                        .background(if (on) XpenzesColors.accent else XpenzesColors.accent.copy(alpha = 0.4f), RoundedCornerShape(3.dp)))
                }
            }
        }
        Row(horizontalArrangement = Arrangement.SpaceBetween, modifier = Modifier.fillMaxWidth()) {
            listOf(timeline.bars.first(), timeline.bars.last()).forEach {
                Text(formatter.format(it.day), color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall)
            }
        }
    }
}

private fun barFormatter(unit: GroupStats.BarUnit): DateTimeFormatter {
    val skeleton = when (unit) {
        GroupStats.BarUnit.DAY -> return dateFormatter()
        GroupStats.BarUnit.MONTH -> "yMMM"
        GroupStats.BarUnit.YEAR -> "y"
    }
    return DateTimeFormatter.ofPattern(DateFormat.getBestDateTimePattern(AppStrings.locale, skeleton), AppStrings.locale)
}

/** One end of the custom range (rule 8): label, date, and a picker without future days. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun StatsDateField(@StringRes label: Int, tag: String, day: LocalDate, onPick: (LocalDate) -> Unit) {
    var open by rememberSaveable { mutableStateOf(false) }
    Row(verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.fillMaxWidth().clickable { open = true }.heightIn(min = 48.dp).testTag(tag)) {
        Text(str(label), color = XpenzesColors.text, modifier = Modifier.weight(1f))
        Text(dateFormatter().format(day), color = XpenzesColors.accent, fontWeight = FontWeight.SemiBold)
    }
    if (!open) return
    // The picker speaks UTC midnights, whatever the phone's zone.
    val today = LocalDate.now()
    val state = rememberDatePickerState(
        initialSelectedDateMillis = day.atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli(),
        selectableDates = object : SelectableDates {
            override fun isSelectableDate(utcTimeMillis: Long) = utcDay(utcTimeMillis) <= today
            override fun isSelectableYear(year: Int) = year <= today.year
        },
    )
    DatePickerDialog(
        onDismissRequest = { open = false },
        confirmButton = {
            TextButton(onClick = { state.selectedDateMillis?.let { onPick(utcDay(it)) }; open = false }, modifier = Modifier.testTag("${tag}_ok")) {
                Text(str(R.string.ok), color = XpenzesColors.accent)
            }
        },
        dismissButton = { TextButton(onClick = { open = false }) { Text(str(R.string.cancel), color = XpenzesColors.accent) } },
        modifier = Modifier.exposeTestTags(),
    ) { DatePicker(state) }
}

private fun utcDay(millis: Long): LocalDate = Instant.ofEpochMilli(millis).atZone(ZoneOffset.UTC).toLocalDate()
