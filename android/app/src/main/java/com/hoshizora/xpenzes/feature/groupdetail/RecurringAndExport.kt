package com.hoshizora.xpenzes.feature.groupdetail

import com.hoshizora.xpenzes.ui.components.exposeTestTags
import android.content.Context
import android.content.Intent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import com.hoshizora.xpenzes.core.Backend
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.ExpenseCategory
import com.hoshizora.xpenzes.core.money.Money
import com.hoshizora.xpenzes.feature.addexpense.ExpenseMath
import com.hoshizora.xpenzes.ui.components.MessageText
import com.hoshizora.xpenzes.ui.theme.FontSizes
import com.hoshizora.xpenzes.ui.theme.Radii
import com.hoshizora.xpenzes.ui.theme.XpenzesColors
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.query.Columns
import io.github.jan.supabase.postgrest.query.Order
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import java.io.File
import java.math.BigDecimal
import java.math.RoundingMode
import java.time.LocalDate
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.AppStrings
import com.hoshizora.xpenzes.core.l10n.dateFormatter
import com.hoshizora.xpenzes.core.l10n.str

/** CSV rules (legacy utils/csv.ts, shared/fixtures/csv.json). */
object Csv {
    private val NUMBER = Regex("""\s*[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?\s*""")

    /** Quote cells with , " CR LF (doubling quotes); apostrophe-guard non-numbers starting with = + - @ tab CR. */
    fun cell(value: String?): String {
        var text = value ?: ""
        if (text.isNotEmpty() && text[0] in "=+-@\t\r" && !NUMBER.matches(text)) text = "'$text"
        return if (text.any { it == ',' || it == '"' || it == '\r' || it == '\n' }) "\"" + text.replace("\"", "\"\"") + "\"" else text
    }

    fun make(rows: List<List<String?>>): String = rows.joinToString("\r\n") { row -> row.joinToString(",") { cell(it) } }
}

/** specs/recurring-and-export.md rule 5: columns and order from the legacy export. */
object GroupCsv {
    fun build(expenses: List<GroupExpense>, members: List<GroupMember>, shares: List<ExpenseShare>): String {
        val header = listOf("Date", "Description", "Category", "Paid by", "Amount", "Currency", "Rate to USD", "Amount (USD)", "Status") +
            members.map { "${it.fullName} owes" }
        val rows = expenses.map { e ->
            val rate = Money.expenseRate(e.rateToUsd, e.currency.code)
            listOf(
                e.createdAt.atOffset(ZoneOffset.UTC).toLocalDate().toString(),
                e.description,
                ExpenseCategory.of(e.category).label,
                payers(e, members),
                ExpenseMath.text(e.amount, e.currency),
                e.currency.code,
                rate.stripTrailingZeros().toPlainString(),
                (e.amount * rate).setScale(2, RoundingMode.HALF_UP).toPlainString(),
                if (e.isPending) "Pending" else "", // pending-expenses.md rule 9
            ) + members.map { m -> shares.firstOrNull { it.expenseId == e.id && it.userId == m.userId }?.let { ExpenseMath.text(it.amount, e.currency) } ?: "" }
        }
        return Csv.make(listOf(header) + rows)
    }

    /** "Alex Kim", or "Alex Kim 8000 + Ken Ito 4000" (multiple-payers.md rule 8). */
    private fun payers(e: GroupExpense, members: List<GroupMember>): String {
        fun name(id: String?) = members.firstOrNull { it.userId == id }?.fullName ?: "Former member"
        return if (e.payers.isEmpty()) name(e.paidBy) else e.payers.joinToString(" + ") { "${name(it.userId)} ${ExpenseMath.text(it.amount, e.currency)}" }
    }

    fun fileName(group: String, date: LocalDate = LocalDate.now()): String {
        val safe = group.lowercase().replace(Regex("[^\\p{L}\\p{N}]+"), "-").ifEmpty { "group" }
        return "xpenzes-$safe-$date.csv"
    }

    /** Writes to cache/exports and opens the system share sheet through the FileProvider. */
    fun share(context: Context, csv: String, name: String) {
        val dir = File(context.cacheDir, "exports").apply { mkdirs() }
        val file = File(dir, name).apply { writeText("\uFEFF$csv") } // the mark lets Excel read Japanese and Chinese
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.files", file)
        val send = Intent(Intent.ACTION_SEND).setType("text/csv").putExtra(Intent.EXTRA_STREAM, uri)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        context.startActivity(Intent.createChooser(send, str(R.string.export)))
    }
}

data class RecurringExpense(
    val id: Long, val description: String, val amount: BigDecimal, val currency: Currency, val frequency: String, val nextRun: LocalDate,
    val paidBy: String? = null,
    /** People with a share above 0. */
    val sharers: Set<String> = emptySet(),
) {
    val isWeekly get() = frequency == "weekly"

    /** leave-group.md rule 3.3: leaving stops it. */
    fun involves(user: String?): Boolean = user != null && (paidBy == user || user in sharers)
}

object RecurringApi {
    @Serializable private data class SplitRow(@kotlinx.serialization.SerialName("user_id") val userId: String? = null,
                                              @kotlinx.serialization.SerialName("amount_owed") val amountOwed: kotlinx.serialization.json.JsonElement? = null) {
        /** Saved as text ("12.50"); a JSON number reads the same way. */
        val amount: BigDecimal? get() = (amountOwed as? kotlinx.serialization.json.JsonPrimitive)?.content?.let { Money.parse(it) }
    }
    @Serializable private data class Row(val id: Long, val description: String, val amount: String, val currency: String, val frequency: String,
                                         @kotlinx.serialization.SerialName("next_run") val nextRun: String,
                                         @kotlinx.serialization.SerialName("paid_by") val paidBy: String? = null,
                                         val splits: List<SplitRow>? = null)

    suspend fun list(groupId: String): List<RecurringExpense> =
        Backend.client.from("recurring_expenses").select(Columns.raw("id, description, amount::text, currency, frequency, next_run, paid_by, splits")) {
            filter { eq("group_id", groupId) }; order("next_run", Order.ASCENDING)
        }.decodeList<Row>().mapNotNull { r ->
            Money.parse(r.amount)?.let {
                RecurringExpense(r.id, r.description, it, Currency.of(r.currency), r.frequency, LocalDate.parse(r.nextRun), r.paidBy,
                    r.splits.orEmpty().filter { s -> (s.amount?.signum() ?: 0) > 0 }.mapNotNull { s -> s.userId?.lowercase() }.toSet())
            }
        }

    /** Rule 3: past expenses stay; only the schedule goes. */
    suspend fun stop(id: Long) { Backend.client.from("recurring_expenses").delete { filter { eq("id", id) } } }
}

@Composable
fun RecurringSection(groupId: String, refreshKey: Any?, onItems: (List<RecurringExpense>) -> Unit = {}) {
    var items by remember { mutableStateOf<List<RecurringExpense>>(emptyList()) }
    LaunchedEffect(items) { onItems(items) }
    var toStop by remember { mutableStateOf<RecurringExpense?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(groupId, refreshKey) { runCatching { RecurringApi.list(groupId) }.onSuccess { items = it } }
    val dateFormat = remember { dateFormatter() }

    Column(verticalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.testTag("recurring_list")) {
        if (items.isNotEmpty()) Text(str(R.string.repeating), color = XpenzesColors.text, fontSize = FontSizes.title, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(top = 10.dp))
        items.forEach { item ->
            Row(verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.fillMaxWidth().background(XpenzesColors.surface, RoundedCornerShape(Radii.md)).padding(12.dp).testTag("recurring_row_${item.id}")) {
                Text("🔁 ", color = XpenzesColors.accent)
                Column(Modifier.weight(1f)) {
                    Text(item.description, color = XpenzesColors.text, fontWeight = FontWeight.Medium, maxLines = 1)
                    Text(if (item.isWeekly) str(R.string.n_weekly_next_n2, Money.format(item.amount, item.currency), dateFormat.format(item.nextRun))
                         else str(R.string.n_monthly_next_n2, Money.format(item.amount, item.currency), dateFormat.format(item.nextRun)),
                        color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall)
                }
                TextButton(onClick = { toStop = item }, modifier = Modifier.testTag("recurring_stop_button_${item.id}")) {
                    Text(str(R.string.stop), color = XpenzesColors.danger, fontWeight = FontWeight.SemiBold)
                }
            }
        }
        error?.let { MessageText(it, isError = true) }
    }
    toStop?.let { item ->
        AlertDialog(modifier = Modifier.exposeTestTags(), 
            onDismissRequest = { toStop = null },
            title = { Text(str(R.string.stop_repeating)) },
            text = { Text(if (item.isWeekly) str(R.string.stop_adding_n_every_week_past_expenses_stay, item.description)
                           else str(R.string.stop_adding_n_every_month_past_expenses_stay, item.description)) },
            confirmButton = { TextButton(onClick = {
                toStop = null
                scope.launch {
                    runCatching { RecurringApi.stop(item.id) }
                        .onSuccess { items = items.filterNot { it.id == item.id } }
                        .onFailure { error = str(R.string.could_not_stop_this_recurring_expense) }
                }
            }) { Text(str(R.string.stop), color = XpenzesColors.danger) } },
            dismissButton = { TextButton(onClick = { toStop = null }) { Text(str(R.string.cancel)) } },
        )
    }
}
