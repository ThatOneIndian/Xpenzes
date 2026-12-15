package com.hoshizora.xpenzes.feature.groups

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.Backend
import com.hoshizora.xpenzes.core.l10n.str
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.ui.components.exposeTestTags
import com.hoshizora.xpenzes.ui.theme.Radii
import com.hoshizora.xpenzes.ui.theme.XpenzesColors
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.query.Columns
import kotlinx.coroutines.CancellationException
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/** Default currency per group (specs/group-currency.md). */
object GroupCurrency {
    /** Rule 4: a new expense starts in the draft's currency, else the group's default, else USD. */
    fun starting(draftCurrency: String?, groupDefault: Currency?): Currency =
        if (draftCurrency != null) Currency.of(draftCurrency) else groupDefault ?: Currency.USD

    /**
     * Rule 4.1: only a draft with a description or an amount counts; an empty one (left by
     * tapping a field or changing the payer) doesn't hold the currency.
     */
    fun draftCurrency(description: String, amount: String, currency: String): String? =
        if (description.isBlank() && amount.isBlank()) null else currency

    /** A stored code, or null when it is missing or not a supported currency. */
    fun parse(code: String?): Currency? = code?.uppercase()?.let { c -> Currency.entries.firstOrNull { it.code == c } }

    @Serializable private data class Row(@SerialName("default_currency") val defaultCurrency: String? = null)

    /** Rule 7: best effort; null when it can't be read (offline, or the column isn't there yet). */
    suspend fun load(groupId: String): Currency? = try {
        Backend.client.from("groups").select(Columns.list("default_currency")) {
            filter { eq("id", groupId) }; limit(1)
        }.decodeList<Row>().firstOrNull()?.defaultCurrency.let(::parse)
    } catch (e: Throwable) {
        if (e is CancellationException) throw e
        null
    }
}

/** The "Default currency" row of Create group and Edit group (rules 2-3). */
@Composable
fun GroupCurrencyPicker(currency: Currency, onPick: (Currency) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Column {
        Box {
            Row(Modifier.fillMaxWidth().background(XpenzesColors.fill, RoundedCornerShape(Radii.md)).clickable { open = true }
                .padding(14.dp).testTag("group_currency_picker")) {
                Text(str(R.string.default_currency), color = XpenzesColors.text, modifier = Modifier.weight(1f))
                Text("${currency.symbol} ${currency.code}", color = XpenzesColors.accent)
            }
            DropdownMenu(modifier = Modifier.exposeTestTags(), expanded = open, onDismissRequest = { open = false }) {
                Currency.entries.forEach { c ->
                    DropdownMenuItem(text = { Text("${c.symbol} ${c.code}") }, onClick = { onPick(c); open = false },
                        modifier = Modifier.testTag("group_currency_option_${c.code}"))
                }
            }
        }
        Text(str(R.string.new_expenses_in_this_group_start_in_this_currency), color = XpenzesColors.textMuted,
            style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(top = 6.dp, start = 4.dp))
    }
}
