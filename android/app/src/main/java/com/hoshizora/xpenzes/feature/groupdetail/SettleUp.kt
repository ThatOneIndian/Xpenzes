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
import com.hoshizora.xpenzes.feature.paylinks.PayLinksLogic
import com.hoshizora.xpenzes.feature.paylinks.SettlePaySection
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
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.longOrNull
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
import com.hoshizora.xpenzes.core.l10n.debtSentence
import com.hoshizora.xpenzes.core.l10n.dateFormatter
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

    /** Column cap for the English `message` sent with a notification (spec rule 12). */
    const val MESSAGE_MAX = 500

    private fun who(senderFullName: String?) = senderFullName?.trim()?.takeIf { it.isNotEmpty() } ?: "Someone"

    /**
     * Rule 12: the English `message` sent with a settlement notification. Wire data for old app
     * versions (the server overwrites it when `kind` is set), so it is never localized.
     */
    fun settlementMessage(senderFullName: String?, amount: BigDecimal, currency: Currency, group: String, isDirect: Boolean): String {
        val money = "${ExpenseMath.text(amount, currency)} ${currency.code}"
        val text = "${who(senderFullName)} posted a settlement payment of $money with you" + if (isDirect) "." else " in $group."
        return cap(text)
    }

    /** Rule 12: the English `message` sent with a reminder notification (wire data, never localized). */
    fun reminderMessage(senderFullName: String?, amount: BigDecimal, currency: Currency, group: String, isDirect: Boolean): String {
        val money = "${ExpenseMath.text(amount, currency)} ${currency.code}"
        val text = "${who(senderFullName)} sent a friendly reminder: you owe $money" + if (isDirect) "." else " in $group."
        return cap(text)
    }

    /** At most [MESSAGE_MAX] UTF-16 units, never ending in half of a surrogate pair (that would not encode as valid UTF-8 JSON). */
    internal fun cap(text: String): String {
        if (text.length <= MESSAGE_MAX) return text
        val end = if (Character.isHighSurrogate(text[MESSAGE_MAX - 1])) MESSAGE_MAX - 1 else MESSAGE_MAX
        return text.substring(0, end)
    }

    /** The new expense's id from `create_expense_with_splits`' result (the inserted row, bigint `id`), or null if it can't be read. */
    fun expenseId(result: JsonElement?): Long? {
        val row = when (result) {
            is JsonObject -> result
            is JsonArray -> result.firstOrNull() as? JsonObject
            else -> null
        } ?: return null
        return (row["id"] as? JsonPrimitive)?.takeIf { !it.isString }?.longOrNull
    }
}

object SettleApi {
    /**
     * Rule 4: an expense paid by the debtor, owed entirely by the creditor, category settlement.
     * Returns the new expense's id for the notification's params, or null if the result can't be
     * read (the expense is saved either way, so a decoding problem never throws).
     */
    suspend fun settle(groupId: String, debt: PairDebt, amount: BigDecimal, rate: BigDecimal, debtorName: String, creditorName: String): Long? {
        val c = debt.amountCurrency
        val result = Backend.client.postgrest.rpc("create_expense_with_splits", buildJsonObject {
            put("p_expense", buildJsonObject {
                put("group_id", groupId); put("paid_by", debt.debtorId)
                put("description", SettleLogic.description(debtorName, creditorName))
                put("amount", ExpenseMath.text(amount, c)); put("currency", c.code)
                put("exchange_rate_to_usd", rate.toPlainString()); put("category", "settlement")
            })
            put("p_splits", buildJsonArray { add(buildJsonObject { put("user_id", debt.creditorId); put("amount_owed", ExpenseMath.text(amount, c)) }) })
            put("p_frequency", JsonNull)
        })
        return try {
            SettleLogic.expenseId(result.decodeAs<JsonElement>())
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (_: Throwable) {
            null
        }
    }

    /**
     * The `notifications` row for a settlement (localization.md "Client calls"): kind + the new
     * expense's id; the server trigger fills the rest. With no id (the result couldn't be read)
     * the row is sent the old way, without `kind` / `params`, so it still arrives as an English message.
     */
    fun settlementNotification(userId: String, senderId: String, groupId: String, expenseId: Long?, message: String): JsonObject = buildJsonObject {
        put("user_id", userId); put("sender_id", senderId); put("type", "settlement")
        if (expenseId != null) {
            put("kind", "settlement")
            put("params", buildJsonObject { put("expense_id", expenseId) })
        }
        put("message", message); put("group_id", groupId)
    }

    /** The `notifications` row for a reminder: kind + amount (string, the currency's fixed decimals) and currency code. */
    fun reminderNotification(userId: String, senderId: String, groupId: String, amount: BigDecimal, currency: Currency, message: String): JsonObject = buildJsonObject {
        put("user_id", userId); put("sender_id", senderId); put("type", "reminder"); put("kind", "reminder")
        put("params", buildJsonObject { put("amount", ExpenseMath.text(amount, currency)); put("currency", currency.code) })
        put("message", message); put("group_id", groupId)
    }

    suspend fun notify(row: JsonObject) {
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
    var reminding by remember { mutableStateOf(false) }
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
            val debtor = member(debt.debtorId)?.firstName ?: str(R.string.someone)
            val creditor = member(debt.creditorId)?.firstName ?: str(R.string.someone)
            Text(debtSentence(debtor, creditor, debt.debtorId == me, debt.creditorId == me), color = XpenzesColors.text, style = MaterialTheme.typography.titleMedium)
            Text(Money.format(debt.amount, currency), fontFamily = DisplayFont, fontWeight = FontWeight.SemiBold, fontSize = 36.sp, color = XpenzesColors.text)
            if (debt.currency == null) Text(str(R.string.mixed_currencies_settled_in_usd_n, GroupDetailLogic.formula(debt.breakdown)),
                color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
            // pending-expenses.md rule 7: pending expenses aren't in this amount.
            PendingLogic.pairNote(debt.debtorId, debt.creditorId, data.expenses, data.shares)?.let {
                PendingNote(it, Modifier.testTag("pending_settle_note"))
            }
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
            // specs/pay-links.md rule 10: only the debtor; the links use the amount typed above.
            if (PayLinksLogic.showsPaySection(debt.debtorId, me)) SettlePaySection(debt.creditorId, creditor, debt.amount, currency, groupName, amount)
            PrimaryButton(str(R.string.record_payment), "settle_confirm_button", {
                val value = SettleLogic.validate(amount, debt.amount, currency).getOrElse {
                    val f = (it as SettleLogic.SettleError).failure; alert = f.title to f.message; return@PrimaryButton
                }
                val myId = me ?: return@PrimaryButton
                saving = true
                scope.launch {
                    var expenseId: Long?
                    try {
                        expenseId = SettleApi.settle(groupId, debt, value, rates.rate(currency),
                            member(debt.debtorId)?.displayName ?: str(R.string.someone), member(debt.creditorId)?.displayName ?: str(R.string.someone))
                    } catch (e: Throwable) {
                        if (e is kotlinx.coroutines.CancellationException) throw e
                        alert = str(R.string.settlement_failed) to AuthApiError.from(e).userMessage // keep the sheet open to retry
                        saving = false
                        return@launch
                    }
                    // Rule 5: the payment is saved; a failed notification must not undo it.
                    val other = if (debt.debtorId == myId) debt.creditorId else debt.debtorId
                    runCatching {
                        SettleApi.notify(SettleApi.settlementNotification(other, myId, groupId, expenseId,
                            SettleLogic.settlementMessage(member(myId)?.fullName, value, currency, groupName, data.info.isDirect)))
                    }
                    saving = false
                    onSaved()
                }
            }, isLoading = saving)

            // Rule 6: creditor only.
            if (debt.creditorId == me) {
                HorizontalDivider(color = XpenzesColors.border)
                val name = member(debt.debtorId)?.firstName ?: str(R.string.someone)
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
                        reminding = true
                        scope.launch {
                            runCatching {
                                SettleApi.notify(SettleApi.reminderNotification(debt.debtorId, myId, groupId, debt.amount, currency,
                                    SettleLogic.reminderMessage(member(myId)?.fullName, debt.amount, currency, groupName, data.info.isDirect)))
                            }.onSuccess { reminded = true }.onFailure {
                                alert = str(R.string.couldnt_send) to AuthApiError.from(it).userMessage
                                nextReminder = runCatching { SettleApi.reminderAvailableAt(groupId, debt.debtorId) }.getOrNull()
                            }
                            reminding = false
                        }
                    }, enabled = !reminding, modifier = Modifier.testTag("remind_button")) { Text("🔔 " + str(R.string.remind_n, name), color = XpenzesColors.accent) }
                }
            }
        }
    }
    alert?.let { (t, m) -> AlertDialog(modifier = Modifier.exposeTestTags(), onDismissRequest = { alert = null }, title = { Text(t) }, text = { Text(m) },
        confirmButton = { TextButton(onClick = { alert = null }) { Text(str(R.string.ok)) } }) }
}

private val breakdownDate: DateTimeFormatter
    get() = dateFormatter().withZone(ZoneId.systemDefault())
