package com.hoshizora.xpenzes.feature.groupdetail

import android.text.format.DateFormat
import androidx.annotation.StringRes
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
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
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SelectableDates
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberDatePickerState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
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
