package com.hoshizora.xpenzes.feature.groupdetail

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.ui.Alignment
import com.hoshizora.xpenzes.ui.theme.Radii
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import com.hoshizora.xpenzes.ui.components.exposeTestTags
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.hoshizora.xpenzes.core.Backend
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.Money
import com.hoshizora.xpenzes.core.money.RatesToUsd
import com.hoshizora.xpenzes.feature.addexpense.ExpenseMath
import com.hoshizora.xpenzes.feature.auth.AuthApiError
import com.hoshizora.xpenzes.feature.balances.PairDebt
import com.hoshizora.xpenzes.ui.components.PrimaryButton
import com.hoshizora.xpenzes.ui.components.XTextField
import com.hoshizora.xpenzes.ui.theme.DisplayFont
import com.hoshizora.xpenzes.ui.theme.XpenzesColors
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.postgrest
import kotlinx.coroutines.launch
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import java.math.BigDecimal
import java.time.Duration
import java.time.Instant
import java.time.OffsetDateTime
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.AppStrings
import com.hoshizora.xpenzes.core.l10n.str

/** specs/settle-up.md */
/** One expense behind a pair debt (rule 8), signed from the debtor's side. */
data class BreakdownRow(
    val id: Long, val createdAt: Instant, val description: String, val paidBy: String?,
    val currency: Currency, val amount: BigDecimal,
    /** After the pair was last even in this currency; these add up to the debt. */
    val sinceEven: Boolean,
)

object SettleLogic {
    /** Rule 8: "since last even" by default, everything with Show all. */
    fun visibleRows(rows: List<BreakdownRow>, showAll: Boolean): List<BreakdownRow> = if (showAll) rows else rows.filter { it.sinceEven }

    /** Rule 8: rows grouped by currency (app's currency order), newest first within each, with the total. */
    data class CurrencyGroup(val currency: Currency, val rows: List<BreakdownRow>, val total: BigDecimal)
    fun grouped(rows: List<BreakdownRow>): List<CurrencyGroup> = Currency.entries.mapNotNull { c ->
        rows.filter { it.currency == c }.takeIf { it.isNotEmpty() }?.let { r -> CurrencyGroup(c, r, r.fold(BigDecimal.ZERO) { a, x -> a + x.amount }) }
    }

    /** Rule 8: total per currency, in the app's currency order. */
    fun totals(rows: List<BreakdownRow>): List<Pair<Currency, BigDecimal>> =
        Currency.entries.mapNotNull { c -> rows.filter { it.currency == c }.takeIf { it.isNotEmpty() }?.let { r -> c to r.fold(BigDecimal.ZERO) { a, x -> a + x.amount } } }

    /** "+$80.00" adds to what the debtor owes, "−$7.25" reduces it. */
    fun signedText(amount: BigDecimal, currency: Currency): String =
        (if (amount.signum() < 0) "−" else "+") + Money.format(amount.abs(), currency)

    enum class Failure {
        INVALID, OVERPAYMENT;

        val title: String get() = if (this == INVALID) str(R.string.invalid_amount) else str(R.string.overpayment_error)
        val message: String get() =
            if (this == INVALID) str(R.string.please_enter_a_valid_positive_amount) else str(R.string.you_cant_settle_more_than_whats_owed)
    }

    /** Rule 3: positive, rounded to the currency, at most the debt plus one minor unit. */
    fun validate(text: String, debt: BigDecimal, currency: Currency): Result<BigDecimal> {
        val raw = Money.parseInput(text) ?: return Result.failure(SettleError(Failure.INVALID))
        val amount = Money.round(raw, currency)
        if (amount.signum() <= 0) return Result.failure(SettleError(Failure.INVALID))
        val oneUnit = BigDecimal.ONE.movePointLeft(currency.decimals)
        if (amount > debt + oneUnit) return Result.failure(SettleError(Failure.OVERPAYMENT))
        return Result.success(amount)
    }

    class SettleError(val failure: Failure) : Exception(failure.message)

    fun description(debtor: String, creditor: String) = "💸 Settle: $debtor ➔ $creditor"
    fun settlementMessage(amount: BigDecimal, currency: Currency, group: String) =
        "Just posted a settlement payment of ${Money.format(amount, currency)} with you in $group."
    fun reminderMessage(sender: String, amount: BigDecimal, currency: Currency, group: String) =
        "$sender sent a friendly reminder: you owe ${Money.format(amount, currency)} in $group."
}

object SettleApi {
    @Serializable data class NotificationRow(
        @SerialName("user_id") val userId: String, @SerialName("sender_id") val senderId: String,
        val type: String, val message: String, @SerialName("group_id") val groupId: String,
    )

    /** Rule 4: an expense paid by the debtor, owed entirely by the creditor, category settlement. */
    suspend fun settle(groupId: String, debt: PairDebt, amount: BigDecimal, rate: BigDecimal, debtorName: String, creditorName: String) {
        val c = debt.amountCurrency
        Backend.client.postgrest.rpc("create_expense_with_splits", buildJsonObject {
            put("p_expense", buildJsonObject {
                put("group_id", groupId); put("paid_by", debt.debtorId)
                put("description", SettleLogic.description(debtorName, creditorName))
                put("amount", ExpenseMath.text(amount, c)); put("currency", c.code)
                put("exchange_rate_to_usd", rate.toPlainString()); put("category", "settlement")
            })
            put("p_splits", buildJsonArray { add(buildJsonObject { put("user_id", debt.creditorId); put("amount_owed", ExpenseMath.text(amount, c)) }) })
            put("p_frequency", JsonNull)
        })
    }

    suspend fun notify(row: NotificationRow) {
        Backend.client.from("notifications").insert(row)
    }

    @Serializable private data class BreakdownDto(
        @SerialName("expense_id") val expenseId: Long, @SerialName("created_at") val createdAt: String,
        val description: String? = null, @SerialName("paid_by") val paidBy: String? = null,
        val currency: String? = null, val amount: String, @SerialName("since_even") val sinceEven: Boolean,
    )

    /** Rule 8: the expenses behind the debt (`get_pair_breakdown`), newest first. */
    suspend fun breakdown(groupId: String, debtor: String, creditor: String): List<BreakdownRow> =
        Backend.client.postgrest.rpc("get_pair_breakdown", buildJsonObject {
            put("p_group_id", groupId); put("p_debtor", debtor); put("p_creditor", creditor)
        }).decodeList<BreakdownDto>().mapNotNull { r ->
            Money.parse(r.amount)?.let {
                BreakdownRow(r.expenseId, OffsetDateTime.parse(r.createdAt.replace(" ", "T")).toInstant(), r.description ?: "",
                    r.paidBy, Currency.of(r.currency), it, r.sinceEven)
            }
        }

    /** null = a reminder can be sent now. */
    suspend fun reminderAvailableAt(groupId: String, debtor: String): Instant? {
        val result = Backend.client.postgrest.rpc("reminder_available_at", buildJsonObject {
            put("p_group_id", groupId); put("p_debtor", debtor)
        }).decodeAs<kotlinx.serialization.json.JsonElement>()
        return result.takeIf { it != JsonNull }?.jsonPrimitive?.content?.let { OffsetDateTime.parse(it.replace(" ", "T")).toInstant() }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SettleUpSheet(debt: PairDebt, groupId: String, groupName: String, data: GroupDetailData, me: String?, rates: RatesToUsd,
                  onSaved: () -> Unit, onDismiss: () -> Unit) {
    val currency = debt.amountCurrency
    fun member(id: String) = data.members.firstOrNull { it.userId == id }
    var amount by remember { mutableStateOf(ExpenseMath.text(debt.amount, currency)) }
    var saving by remember { mutableStateOf(false) }
    var alert by remember { mutableStateOf<Pair<String, String>?>(null) }
    var nextReminder by remember { mutableStateOf<Instant?>(null) }
    var reminded by remember { mutableStateOf(false) }
    var showBreakdown by remember { mutableStateOf(false) }
    var showAllRows by remember { mutableStateOf(false) }
    var breakdown by remember { mutableStateOf<List<BreakdownRow>?>(null) }
    var breakdownError by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(debt) {
        if (debt.creditorId == me) nextReminder = runCatching { SettleApi.reminderAvailableAt(groupId, debt.debtorId) }.getOrNull()
    }

    // Full height: the "What's this for?" list would otherwise push Record payment below the fold.
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    ModalBottomSheet(modifier = Modifier.exposeTestTags(), sheetState = sheetState, onDismissRequest = onDismiss, containerColor = XpenzesColors.surface) {
        Column(verticalArrangement = Arrangement.spacedBy(14.dp),
            modifier = Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(bottom = 32.dp)) {
            val debtor = if (debt.debtorId == me) str(R.string.you) else member(debt.debtorId)?.firstName ?: str(R.string.someone)
            val creditor = if (debt.creditorId == me) "you" else member(debt.creditorId)?.firstName ?: "someone"
            Text("$debtor ${if (debt.debtorId == me) "owe" else "owes"} $creditor", color = XpenzesColors.text, style = MaterialTheme.typography.titleMedium)
            Text(Money.format(debt.amount, currency), fontFamily = DisplayFont, fontWeight = FontWeight.SemiBold, fontSize = 36.sp, color = XpenzesColors.text)
            if (debt.currency == null) Text(str(R.string.mixed_currencies_settled_in_usd_n, GroupDetailLogic.formula(debt.breakdown)),
                color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
            // Rule 8: what's this for?
            TextButton(onClick = {
                showBreakdown = !showBreakdown
                if (showBreakdown && breakdown == null) scope.launch {
                    breakdownError = null
                    try { breakdown = SettleApi.breakdown(groupId, debt.debtorId, debt.creditorId) } catch (e: Throwable) {
                        if (e is kotlinx.coroutines.CancellationException) throw e
                        breakdownError = AuthApiError.from(e).userMessage
                    }
                }
            }, modifier = Modifier.testTag("settle_breakdown_toggle")) {
                Text(str(R.string.whats_this_for) + if (showBreakdown) " ▴" else " ▾", color = XpenzesColors.accent, style = MaterialTheme.typography.bodySmall)
            }
            if (showBreakdown) {
                val rows = breakdown
                val err = breakdownError
                when {
                    err != null -> Text(err, color = XpenzesColors.danger, style = MaterialTheme.typography.bodySmall)
                    rows == null -> CircularProgressIndicator(color = XpenzesColors.accent, modifier = Modifier.size(20.dp))
                    else -> {
                        val groups = SettleLogic.grouped(SettleLogic.visibleRows(rows, showAllRows))
                        Column(Modifier.fillMaxWidth().background(XpenzesColors.fill, RoundedCornerShape(Radii.md))
                            .padding(horizontal = 12.dp, vertical = 4.dp).testTag("settle_breakdown_list")) {
                            groups.forEach { g -> g.rows.forEach { r ->
                                val payer = if (r.paidBy == me) str(R.string.you) else r.paidBy?.let { member(it)?.firstName } ?: str(R.string.someone)
                                Row(Modifier.fillMaxWidth().padding(vertical = 8.dp).testTag("settle_breakdown_row_${r.id}"),
                                    verticalAlignment = Alignment.CenterVertically) {
                                    Column(Modifier.weight(1f)) {
                                        Text(r.description, color = XpenzesColors.text, style = MaterialTheme.typography.bodySmall, fontWeight = FontWeight.Medium, maxLines = 1)
                                        Text(str(R.string.n_n2_paid, breakdownDate.format(r.createdAt), payer), color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall)
                                    }
                                    Text(SettleLogic.signedText(r.amount, r.currency), fontWeight = FontWeight.SemiBold, style = MaterialTheme.typography.bodySmall,
                                        color = if (r.amount.signum() < 0) XpenzesColors.success else XpenzesColors.text)
                                }
                            }
                            if (groups.size > 1) {
                                Row(Modifier.fillMaxWidth().padding(vertical = 6.dp).testTag("settle_breakdown_total_${g.currency.code}")) {
                                    Text(str(R.string.total_n, g.currency.code), color = XpenzesColors.text, style = MaterialTheme.typography.bodySmall, modifier = Modifier.weight(1f))
                                    Text(SettleLogic.signedText(g.total, g.currency), color = XpenzesColors.text, style = MaterialTheme.typography.bodySmall, fontWeight = FontWeight.SemiBold)
                                }
                                if (g != groups.last()) HorizontalDivider(color = XpenzesColors.border)
                            }
                            }
                        }
                        if (rows.any { !it.sinceEven }) TextButton(onClick = { showAllRows = !showAllRows }, modifier = Modifier.testTag("settle_breakdown_show_all")) {
                            Text(if (showAllRows) str(R.string.show_only_since_you_were_last_even) else str(R.string.show_all), color = XpenzesColors.accent, style = MaterialTheme.typography.labelSmall)
                        }
                    }
                }
            }
            XTextField(amount, { amount = it }, "0", "settle_amount_field",
                keyboardType = if (currency.decimals == 0) KeyboardType.Number else KeyboardType.Decimal)
            PrimaryButton(str(R.string.record_payment), "settle_confirm_button", {
                val value = SettleLogic.validate(amount, debt.amount, currency).getOrElse {
                    val f = (it as SettleLogic.SettleError).failure; alert = f.title to f.message; return@PrimaryButton
                }
                val myId = me ?: return@PrimaryButton
                saving = true
                scope.launch {
                    try {
                        SettleApi.settle(groupId, debt, value, rates.rate(currency),
                            member(debt.debtorId)?.fullName ?: str(R.string.someone), member(debt.creditorId)?.fullName ?: str(R.string.someone))
                    } catch (e: Throwable) {
                        if (e is kotlinx.coroutines.CancellationException) throw e
                        alert = str(R.string.settlement_failed) to AuthApiError.from(e).userMessage // keep the sheet open to retry
                        saving = false
                        return@launch
                    }
                    // Rule 5: the payment is saved; a failed notification must not undo it.
                    val other = if (debt.debtorId == myId) debt.creditorId else debt.debtorId
                    runCatching { SettleApi.notify(SettleApi.NotificationRow(other, myId, "settlement", SettleLogic.settlementMessage(value, currency, groupName), groupId)) }
                    saving = false
                    onSaved()
                }
            }, isLoading = saving)

            // Rule 6: creditor only.
            if (debt.creditorId == me) {
                HorizontalDivider(color = XpenzesColors.border)
                val name = member(debt.debtorId)?.firstName ?: "them"
                val next = nextReminder
                when {
                    reminded -> Text("✓ " + str(R.string.n_has_been_reminded, name), color = XpenzesColors.success)
                    next != null && next.isAfter(Instant.now()) -> {
                        val hours = Duration.between(Instant.now(), next).toHours().coerceAtLeast(1)
                        Text(str(R.string.you_can_remind_n_again_in_about_n2_h, name, hours), color = XpenzesColors.textMuted,
                            style = MaterialTheme.typography.bodySmall, modifier = Modifier.testTag("remind_next_text"))
                    }
                    else -> TextButton(onClick = {
                        val myId = me ?: return@TextButton
                        scope.launch {
                            runCatching {
                                SettleApi.notify(SettleApi.NotificationRow(debt.debtorId, myId, "reminder",
                                    SettleLogic.reminderMessage(member(myId)?.firstName ?: "A friend", debt.amount, currency, groupName), groupId))
                            }.onSuccess { reminded = true }.onFailure {
                                alert = str(R.string.couldnt_send) to AuthApiError.from(it).userMessage
                                nextReminder = runCatching { SettleApi.reminderAvailableAt(groupId, debt.debtorId) }.getOrNull()
                            }
                        }
                    }, modifier = Modifier.testTag("remind_button")) { Text("🔔 " + str(R.string.remind_n, name), color = XpenzesColors.accent) }
                }
            }
        }
    }
    alert?.let { (t, m) -> AlertDialog(modifier = Modifier.exposeTestTags(), onDismissRequest = { alert = null }, title = { Text(t) }, text = { Text(m) },
        confirmButton = { TextButton(onClick = { alert = null }) { Text(str(R.string.ok)) } }) }
}

private val breakdownDate: DateTimeFormatter
    get() = DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM).withLocale(AppStrings.locale).withZone(ZoneId.systemDefault())
