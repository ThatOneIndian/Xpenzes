package com.hoshizora.xpenzes.feature.groupdetail

import com.hoshizora.xpenzes.ui.components.exposeTestTags
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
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

/** specs/settle-up.md */
object SettleLogic {
    enum class Failure(val title: String, val message: String) {
        INVALID("Invalid Amount", "Please enter a valid positive amount."),
        OVERPAYMENT("Overpayment Error", "You can't settle more than what's owed."),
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
    val scope = rememberCoroutineScope()
    LaunchedEffect(debt) {
        if (debt.creditorId == me) nextReminder = runCatching { SettleApi.reminderAvailableAt(groupId, debt.debtorId) }.getOrNull()
    }

    ModalBottomSheet(modifier = Modifier.exposeTestTags(), onDismissRequest = onDismiss, containerColor = XpenzesColors.surface) {
        Column(verticalArrangement = Arrangement.spacedBy(14.dp), modifier = Modifier.padding(horizontal = 20.dp).padding(bottom = 32.dp)) {
            val debtor = if (debt.debtorId == me) "You" else member(debt.debtorId)?.firstName ?: "Someone"
            val creditor = if (debt.creditorId == me) "you" else member(debt.creditorId)?.firstName ?: "someone"
            Text("$debtor ${if (debt.debtorId == me) "owe" else "owes"} $creditor", color = XpenzesColors.text, style = MaterialTheme.typography.titleMedium)
            Text(Money.format(debt.amount, currency), fontFamily = DisplayFont, fontWeight = FontWeight.SemiBold, fontSize = 36.sp, color = XpenzesColors.text)
            if (debt.currency == null) Text("Mixed currencies, settled in USD: ${GroupDetailLogic.formula(debt.breakdown)}",
                color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
            XTextField(amount, { amount = it }, "0", "settle_amount_field",
                keyboardType = if (currency.decimals == 0) KeyboardType.Number else KeyboardType.Decimal)
            PrimaryButton("Record payment", "settle_confirm_button", {
                val value = SettleLogic.validate(amount, debt.amount, currency).getOrElse {
                    val f = (it as SettleLogic.SettleError).failure; alert = f.title to f.message; return@PrimaryButton
                }
                val myId = me ?: return@PrimaryButton
                saving = true
                scope.launch {
                    try {
                        SettleApi.settle(groupId, debt, value, rates.rate(currency),
                            member(debt.debtorId)?.fullName ?: "Someone", member(debt.creditorId)?.fullName ?: "Someone")
                    } catch (e: Throwable) {
                        if (e is kotlinx.coroutines.CancellationException) throw e
                        alert = "Settlement Failed" to AuthApiError.from(e).userMessage // keep the sheet open to retry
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
                    reminded -> Text("✓ $name has been reminded", color = XpenzesColors.success)
                    next != null && next.isAfter(Instant.now()) -> {
                        val hours = Duration.between(Instant.now(), next).toHours().coerceAtLeast(1)
                        Text("You can remind $name again in about $hours h.", color = XpenzesColors.textMuted,
                            style = MaterialTheme.typography.bodySmall, modifier = Modifier.testTag("remind_next_text"))
                    }
                    else -> TextButton(onClick = {
                        val myId = me ?: return@TextButton
                        scope.launch {
                            runCatching {
                                SettleApi.notify(SettleApi.NotificationRow(debt.debtorId, myId, "reminder",
                                    SettleLogic.reminderMessage(member(myId)?.firstName ?: "A friend", debt.amount, currency, groupName), groupId))
                            }.onSuccess { reminded = true }.onFailure {
                                alert = "Couldn't Send" to AuthApiError.from(it).userMessage
                                nextReminder = runCatching { SettleApi.reminderAvailableAt(groupId, debt.debtorId) }.getOrNull()
                            }
                        }
                    }, modifier = Modifier.testTag("remind_button")) { Text("🔔 Remind $name", color = XpenzesColors.accent) }
                }
            }
        }
    }
    alert?.let { (t, m) -> AlertDialog(modifier = Modifier.exposeTestTags(), onDismissRequest = { alert = null }, title = { Text(t) }, text = { Text(m) },
        confirmButton = { TextButton(onClick = { alert = null }) { Text("OK") } }) }
}
