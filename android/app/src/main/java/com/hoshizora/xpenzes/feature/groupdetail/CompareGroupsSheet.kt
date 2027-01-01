package com.hoshizora.xpenzes.feature.groupdetail

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.ExpenseCategory
import com.hoshizora.xpenzes.core.money.Money
import com.hoshizora.xpenzes.feature.auth.AuthApiError
import com.hoshizora.xpenzes.feature.balances.Prefs
import com.hoshizora.xpenzes.feature.groups.GroupArchive
import com.hoshizora.xpenzes.feature.groups.GroupArchiveApi
import com.hoshizora.xpenzes.feature.groups.GroupSummary
import com.hoshizora.xpenzes.feature.groups.GroupsApi
import com.hoshizora.xpenzes.ui.components.LinkButton
import com.hoshizora.xpenzes.ui.components.MessageText
import com.hoshizora.xpenzes.ui.components.exposeTestTags
import com.hoshizora.xpenzes.ui.theme.FontSizes
import com.hoshizora.xpenzes.ui.theme.Radii
import com.hoshizora.xpenzes.ui.theme.XpenzesColors
import java.math.BigDecimal
import java.time.ZoneId
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope

/** My other groups, archived ones apart. */
private suspend fun otherGroups(me: String, groupId: String): GroupArchive.Sections = coroutineScope {
    // Best effort, like the Groups list (archive-group.md rule 9).
    val archived = async {
        try {
            GroupArchiveApi.archivedIds()
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            emptySet()
        }
    }
    val others = GroupsApi.myGroups(me).filter { it.id != groupId }
    GroupArchive.sections(others, emptyList(), archived.await())
}

/**
 * specs/group-summary.md rules 26-30: pick another group, then see both side by side.
 * [title] is this group's name as its screen shows it ("You & Ken" for a 1:1 group).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun CompareGroupsSheet(data: GroupDetailData, title: String, me: String?, prefs: Prefs, onDismiss: () -> Unit) {
    var groups by remember { mutableStateOf<GroupArchive.Sections?>(null) }
    var picked by remember { mutableStateOf<GroupSummary?>(null) }
    var other by remember { mutableStateOf<GroupDetailData?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var attempt by remember { mutableIntStateOf(0) }
    val pick = { group: GroupSummary? -> error = null; other = null; picked = group }

    LaunchedEffect(picked, attempt) {
        error = null
        try {
            val group = picked
            if (group != null) other = GroupDetailApi.load(group.id)
            else if (groups == null && me != null) groups = otherGroups(me, data.info.id)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = AuthApiError.from(e).userMessage
        }
    }

    ModalBottomSheet(modifier = Modifier.exposeTestTags(), onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = XpenzesColors.surface) {
        Column(
            horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(16.dp),
            modifier = Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(bottom = 32.dp),
        ) {
            Text(str(R.string.compare_groups), color = XpenzesColors.text, fontSize = FontSizes.title, fontWeight = FontWeight.SemiBold,
                modifier = Modifier.fillMaxWidth())
            val group = picked
            val loaded = other
            val list = groups
            val message = error
            when {
                message != null -> {
                    MessageText(message, isError = true)
                    LinkButton(str(R.string.try_again), "compare_retry", { attempt++ })
                }
                group != null && loaded != null -> Comparison(data, title, loaded, group.name, prefs)
                group == null && list != null -> GroupList(list, title, pick)
                else -> CircularProgressIndicator(color = XpenzesColors.accent, modifier = Modifier.padding(24.dp))
            }
            if (group != null) LinkButton(str(R.string.choose_another_group), "compare_change", { pick(null) })
        }
    }
}

@Composable
private fun GroupList(groups: GroupArchive.Sections, title: String, onPick: (GroupSummary) -> Unit) {
    if (groups.active.isEmpty() && groups.archived.isEmpty()) {
        Text(str(R.string.youre_not_in_any_other_groups_yet), color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall,
            modifier = Modifier.testTag("compare_no_groups"))
        return
    }
    Text(str(R.string.compare_n_with, title), color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall,
        modifier = Modifier.fillMaxWidth())
    groups.active.forEach { GroupRow(it, onPick) }
    if (groups.archived.isNotEmpty()) {
        Text(str(R.string.archived_n, groups.archived.size), color = XpenzesColors.textMuted, fontWeight = FontWeight.SemiBold,
            style = MaterialTheme.typography.bodySmall, modifier = Modifier.fillMaxWidth())
        groups.archived.forEach { GroupRow(it, onPick) }
    }
}

@Composable
private fun GroupRow(group: GroupSummary, onPick: (GroupSummary) -> Unit) {
    val shape = RoundedCornerShape(Radii.xl)
    Text(group.name, color = XpenzesColors.text, fontWeight = FontWeight.Medium,
        modifier = Modifier.fillMaxWidth().clip(shape).background(XpenzesColors.surfaceRaised).border(1.dp, XpenzesColors.border, shape)
            .clickable { onPick(group) }.padding(18.dp).testTag("compare_group_${group.id}"))
}

@Composable
private fun Comparison(data: GroupDetailData, title: String, other: GroupDetailData, otherName: String, prefs: Prefs) {
    val home = prefs.homeCurrency
    val converter = prefs.converter
    val both = remember(data, other, home, converter) {
        val zone = ZoneId.systemDefault()
        val toHome = { e: GroupExpense, amount: BigDecimal -> converter.value(amount, e.currency, e.rateToUsd) }
        GroupComparison(GroupComparison.side(data, home.decimals, zone, toHome), GroupComparison.side(other, home.decimals, zone, toHome))
    }
    fun money(amount: BigDecimal?) = amount?.let { Money.format(it, home) }

    SummaryCard {
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            SideName(title, XpenzesColors.accent)
            SideName(otherName, XpenzesColors.textMuted)
        }
        Text(difference(both, title, otherName, home), color = XpenzesColors.text, fontWeight = FontWeight.Medium, textAlign = TextAlign.Center,
            modifier = Modifier.fillMaxWidth().padding(top = 8.dp).testTag("compare_difference"))
        Text(str(R.string.all_time), color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall, textAlign = TextAlign.Center,
            modifier = Modifier.fillMaxWidth())
    }
    val (left, right) = both
    SummaryCard {
        Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
            CompareRow("total", str(R.string.total_spent), money(left.total), money(right.total))
            CompareRow("count", str(R.string.expenses), "${left.count}", "${right.count}")
            CompareRow("per_person", str(R.string.per_person), money(left.perPerson), money(right.perPerson))
            CompareRow("per_day", str(R.string.per_day), money(left.perDay), money(right.perDay))
            CompareRow("biggest", str(R.string.biggest_expense), money(left.biggest), money(right.biggest))
        }
    }
    if (both.categories.isNotEmpty()) SummaryCard {
        Text(str(R.string.by_category), color = XpenzesColors.text, fontSize = FontSizes.title, fontWeight = FontWeight.Medium)
        Column(verticalArrangement = Arrangement.spacedBy(14.dp), modifier = Modifier.padding(top = 8.dp)) {
            both.categories.forEach { row ->
                val c = ExpenseCategory.of(row.id)
                CompareRow("category_${row.id}", "${c.emoji} ${c.label}", money(row.left), money(row.right), row.leftBar, row.rightBar)
            }
        }
    }
}

private fun difference(both: GroupComparison, title: String, otherName: String, home: Currency): String {
    val gap = both.left.total - both.right.total
    return if (gap.signum() == 0) str(R.string.both_groups_spent_the_same)
    else str(R.string.n_spent_n2_more, if (gap.signum() > 0) title else otherName, Money.format(gap.abs(), home))
}

@Composable
private fun RowScope.SideName(name: String, color: Color) {
    Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp), modifier = Modifier.weight(1f)) {
        Box(Modifier.size(28.dp, 6.dp).background(color, CircleShape))
        // Half the screen each: bigger than this, long words break in the middle.
        val density = LocalDensity.current
        CompositionLocalProvider(LocalDensity provides Density(density.density, density.fontScale.coerceAtMost(1.3f))) {
            Text(name, color = XpenzesColors.text, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center)
        }
    }
}

/** One stat for both groups; nothing when neither has it (rule 28). */
@Composable
private fun CompareRow(tag: String, label: String, left: String?, right: String?, leftBar: Int? = null, rightBar: Int? = null) {
    if (left == null && right == null) return
    Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp),
        modifier = Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}.testTag("compare_$tag")) {
        Text(label, color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall)
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            CompareValue(left, leftBar, XpenzesColors.accent)
            CompareValue(right, rightBar, XpenzesColors.textMuted)
        }
    }
}

@Composable
private fun RowScope.CompareValue(text: String?, percent: Int?, color: Color) {
    Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp), modifier = Modifier.weight(1f)) {
        Text(text ?: "–", color = XpenzesColors.text, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center)
        if (percent != null) Box(Modifier.fillMaxWidth().height(6.dp).background(XpenzesColors.fill, CircleShape)) {
            if (percent > 0) Box(Modifier.fillMaxWidth(percent / 100f).height(6.dp).background(color, CircleShape))
        }
    }
}
