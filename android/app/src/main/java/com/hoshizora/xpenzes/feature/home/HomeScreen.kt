package com.hoshizora.xpenzes.feature.home

import com.hoshizora.xpenzes.feature.groupdetail.PendingLogic
import androidx.compose.foundation.clickable

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Person
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.LifecycleResumeEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.ExpenseCategory
import com.hoshizora.xpenzes.core.money.Money
import com.hoshizora.xpenzes.feature.auth.SessionViewModel
import com.hoshizora.xpenzes.feature.balances.BalanceSummary
import com.hoshizora.xpenzes.feature.balances.HomeConverter
import com.hoshizora.xpenzes.feature.balances.PeopleNet
import com.hoshizora.xpenzes.feature.balances.PersonNet
import com.hoshizora.xpenzes.feature.balances.PrefsViewModel
import com.hoshizora.xpenzes.feature.widget.BalanceTotals
import com.hoshizora.xpenzes.feature.widget.BalanceWidget
import com.hoshizora.xpenzes.ui.components.MessageText
import com.hoshizora.xpenzes.ui.components.PrimaryButton
import com.hoshizora.xpenzes.ui.components.SavedDataNotice
import com.hoshizora.xpenzes.ui.components.SavedDataSpinner
import com.hoshizora.xpenzes.ui.theme.DisplayFont
import com.hoshizora.xpenzes.ui.theme.FontSizes
import com.hoshizora.xpenzes.ui.theme.Radii
import com.hoshizora.xpenzes.ui.theme.XpenzesColors
import java.math.BigDecimal
import java.math.MathContext
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str
import com.hoshizora.xpenzes.core.l10n.strPlural

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun HomeScreen(session: SessionViewModel, prefsVm: PrefsViewModel, onFriends: () -> Unit,
               onOpenGroup: (String, String?) -> Unit = { _, _ -> }) {
    val userId by session.userId.collectAsStateWithLifecycle()
    // Created with the account's saved data, currency and rates, so the first frame has them (specs/saved-data.md).
    val vm: HomeViewModel = viewModel { userId?.let(prefsVm::restore); HomeViewModel(userId) }
    val state by vm.state.collectAsStateWithLifecycle()
    val reconnects by session.reconnects.collectAsStateWithLifecycle()
    val prefs by prefsVm.prefs.collectAsStateWithLifecycle()

    // Rule 4: refresh whenever the tab is shown again.
    LifecycleResumeEffect(userId, reconnects) {
        userId?.let { vm.load(it) }
        onPauseOrDispose { }
    }

    // specs/balance-widget.md rule 3.1: once both the debts and the home currency belong to this account.
    // Never from saved data: old totals would get a new "Updated" time.
    val context = LocalContext.current
    val widgetTotals = userId?.takeIf { state.phase == HomeUiState.Phase.Loaded && state.saved == null && prefs.loadedFor == it }?.let { id ->
        BalanceSummary.summarize(state.data.debts, id, prefs.homeCurrency, prefs.converter::value).let { BalanceTotals(it.owed, it.owe, prefs.homeCurrency) }
    }
    LaunchedEffect(widgetTotals) { widgetTotals?.let { BalanceWidget.save(context, it) } }

    Column(Modifier.fillMaxSize().testTag("home_screen")) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.fillMaxWidth().padding(start = 20.dp, end = 8.dp, top = 8.dp),
        ) {
            Text(str(R.string.xpenzes), fontFamily = DisplayFont, fontWeight = FontWeight.SemiBold, fontSize = 28.sp, color = XpenzesColors.text)
            Spacer(Modifier.weight(1f))
            SavedDataSpinner(state.saved)
            IconButton(onClick = onFriends, modifier = Modifier.testTag("home_friends_button").semantics { contentDescription = str(R.string.friends) }) {
                Icon(Icons.Filled.Person, contentDescription = null, tint = XpenzesColors.text)
            }
        }
        PullToRefreshBox(
            isRefreshing = state.refreshing,
            onRefresh = { userId?.let { vm.load(it, pullToRefresh = true) } },
            modifier = Modifier.fillMaxSize(),
        ) {
            Column(
                verticalArrangement = Arrangement.spacedBy(20.dp),
                modifier = Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp, vertical = 12.dp),
            ) {
                when (val phase = state.phase) {
                    HomeUiState.Phase.Loading -> Box(Modifier.fillMaxWidth().padding(top = 40.dp), contentAlignment = Alignment.Center) {
                        CircularProgressIndicator(color = XpenzesColors.accent)
                    }
                    is HomeUiState.Phase.Failed -> {
                        MessageText(phase.message, isError = true)
                        PrimaryButton(str(R.string.try_again), "retry_button", { userId?.let { vm.load(it) } })
                    }
                    HomeUiState.Phase.Loaded -> {
                        SavedDataNotice(state.saved)
                        HomeContent(state.data, userId, prefs.homeCurrency, prefs.converter, onOpenGroup)
                    }
                }
            }
        }
    }
}

@Composable
private fun HomeContent(
    data: HomeData,
    userId: String?,
    home: Currency,
    converter: HomeConverter,
    onOpenGroup: (String, String?) -> Unit,
) {
    val summary = userId?.let { BalanceSummary.summarize(data.debts, it, converter.home, converter::value) } ?: BalanceSummary()
    val stats = HomeStats.compute(data.activity, HomeStats.startOfMonth(), converter.home) { a, c, r -> converter.value(a, c, r) }

    Card {
        Text(str(R.string.welcome_back_n, data.firstName.lowercase()), fontFamily = DisplayFont, fontWeight = FontWeight.SemiBold,
            fontSize = FontSizes.heading, color = XpenzesColors.text, modifier = Modifier.fillMaxWidth())
        if (!data.hasGroups) {
            Text(str(R.string.create_or_join_a_group_to_start_splitting_expenses), color = XpenzesColors.textMuted,
                style = MaterialTheme.typography.bodyMedium, modifier = Modifier.testTag("home_empty"))
        }
        Row(verticalAlignment = Alignment.Top) {
            Metric(str(R.string.you_are_owed), Money.format(summary.owed, home), XpenzesColors.success, str(R.string.shown_in_n, home.code), "home_owed_total", Modifier.weight(1f))
            Box(Modifier.width(1.dp).height(56.dp).background(XpenzesColors.border))
            Spacer(Modifier.width(12.dp))
            Metric(str(R.string.you_owe), Money.format(summary.owe, home), XpenzesColors.danger, str(R.string.shown_in_n, home.code), "home_owe_total", Modifier.weight(1f))
        }
        RatioBar(summary.owed, summary.owe)
    }

    // pending-expenses.md rule 8: pending expenses I paid or added; tap opens the group.
    if (data.toFinalize.isNotEmpty()) Card(Modifier.testTag("home_to_finalize_row")) {
        Text("⏳ " + str(R.string.to_finalize_n, data.toFinalize.size.toString()), color = XpenzesColors.text,
            fontSize = FontSizes.title, fontWeight = FontWeight.Medium, modifier = Modifier.fillMaxWidth())
        data.toFinalize.forEach { item ->
            Row(verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.fillMaxWidth().clickable { onOpenGroup(item.groupId, item.groupName) }.testTag("home_to_finalize_item_${item.id}")) {
                Column(Modifier.weight(1f)) {
                    Text(item.description, color = XpenzesColors.text, fontWeight = FontWeight.Medium, maxLines = 1)
                    item.groupName?.let { Text(it, color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall) }
                }
                Text(PendingLogic.amountText(item.amount, item.currency, true), color = XpenzesColors.text, fontWeight = FontWeight.SemiBold)
            }
        }
    }

    Card {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Text("👛", fontSize = 20.sp)
            Column(Modifier.weight(1f)) {
                Text(str(R.string.total_youve_paid), color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
                Text(Money.format(stats.lifetimePaid, home), color = XpenzesColors.text, fontSize = FontSizes.title,
                    fontWeight = FontWeight.SemiBold, modifier = Modifier.testTag("home_lifetime_paid"))
            }
        }
    }

    Card {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(str(R.string.this_months_spending), color = XpenzesColors.text, style = MaterialTheme.typography.titleMedium, modifier = Modifier.weight(1f))
            Text(Money.format(stats.monthTotal, home), color = XpenzesColors.text, fontWeight = FontWeight.SemiBold)
        }
        if (stats.monthByCategory.isEmpty()) {
            Text(str(R.string.your_share_of_this_months_expenses_will_show_up_here), color = XpenzesColors.textMuted,
                style = MaterialTheme.typography.bodySmall, modifier = Modifier.fillMaxWidth())
        } else {
            val max = stats.monthByCategory.first().amount
            Column(verticalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.testTag("home_category_list")) {
                stats.monthByCategory.forEach { row -> CategorySpendRow(ExpenseCategory.of(row.id), row.amount, max, home) }
            }
        }
    }

    // Rule 5: net per person across all groups, above "Balance by currency".
    val people = userId?.let { PeopleNet.byPerson(data.debts, it, home, converter::value) }.orEmpty()
    if (people.isNotEmpty()) {
        Card {
            Text(str(R.string.by_person), color = XpenzesColors.text, style = MaterialTheme.typography.titleMedium, modifier = Modifier.fillMaxWidth())
            Column(verticalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.testTag("home_people_list")) {
                people.forEach { p -> PersonNetRow(data.names[p.id] ?: str(R.string.someone), p, home) }
            }
        }
    }

    if (stats.currencyNets.isNotEmpty()) {
        Card {
            Text(str(R.string.balance_by_currency), color = XpenzesColors.text, style = MaterialTheme.typography.titleMedium, modifier = Modifier.fillMaxWidth())
            stats.currencyNets.forEach { item ->
                Row {
                    Text(item.currency.code, color = XpenzesColors.textMuted, modifier = Modifier.weight(1f))
                    Text((if (item.net.signum() > 0) "+" else "") + Money.format(item.net, item.currency),
                        color = if (item.net.signum() > 0) XpenzesColors.success else XpenzesColors.danger, fontWeight = FontWeight.SemiBold)
                }
            }
        }
    }
}

/** "Sam · across 2 groups ... owes you $15.00" / "you owe $30.00". */
@Composable
private fun PersonNetRow(name: String, person: PersonNet, currency: Currency) {
    val owesYou = person.net.signum() > 0
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().testTag("home_person_row_${person.id}")) {
        Column(Modifier.weight(1f)) {
            Text(name, color = XpenzesColors.text, fontWeight = FontWeight.Medium)
            if (person.groupCount > 1) Text(strPlural(R.plurals.across_n_groups, person.groupCount), color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall)
        }
        Text(Money.format(person.net.abs(), currency).let { if (owesYou) str(R.string.owes_you_n, it) else str(R.string.you_owe_n_2, it) },
            color = if (owesYou) XpenzesColors.success else XpenzesColors.danger, fontWeight = FontWeight.SemiBold)
    }
}

@Composable
fun Card(modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) {
    Column(
        verticalArrangement = Arrangement.spacedBy(14.dp),
        modifier = modifier
            .fillMaxWidth()
            .background(XpenzesColors.surface, RoundedCornerShape(Radii.xl))
            .border(1.dp, XpenzesColors.border, RoundedCornerShape(Radii.xl))
            .padding(18.dp),
        content = content,
    )
}

@Composable
private fun Metric(label: String, value: String, color: Color, note: String, tag: String, modifier: Modifier) {
    Column(modifier, verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text(label, color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
        Text(value, color = color, fontSize = FontSizes.heading, fontWeight = FontWeight.SemiBold, maxLines = 1, modifier = Modifier.testTag(tag))
        Text(note, color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall)
    }
}

/** Layout fraction only; money stays BigDecimal. */
private fun fraction(part: BigDecimal, whole: BigDecimal, default: Float): Float =
    if (whole.signum() <= 0) default else part.divide(whole, MathContext.DECIMAL64).toFloat().coerceIn(0f, 1f)

@Composable
private fun RatioBar(owed: BigDecimal, owe: BigDecimal) {
    val f = fraction(owed, owed + owe, 0.5f)
    Box(Modifier.fillMaxWidth().height(8.dp).clip(RoundedCornerShape(4.dp)).background(XpenzesColors.danger.copy(alpha = 0.35f))) {
        Box(Modifier.fillMaxWidth(f).fillMaxHeight().background(XpenzesColors.success))
    }
}

@Composable
private fun CategorySpendRow(category: ExpenseCategory, amount: BigDecimal, max: BigDecimal, currency: Currency) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(category.emoji, fontSize = 14.sp)
            Text(category.label, color = XpenzesColors.text, modifier = Modifier.weight(1f))
            Text(Money.format(amount, currency), color = XpenzesColors.text, fontWeight = FontWeight.Medium)
        }
        Box(Modifier.fillMaxWidth(fraction(amount, max, 0f).coerceAtLeast(0.04f)).height(6.dp).clip(RoundedCornerShape(3.dp)).background(category.color))
    }
}
