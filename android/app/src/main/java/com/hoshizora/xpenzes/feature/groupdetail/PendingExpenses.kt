package com.hoshizora.xpenzes.feature.groupdetail

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.Backend
import com.hoshizora.xpenzes.core.l10n.str
import com.hoshizora.xpenzes.core.money.AmountExpression
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.Money
import com.hoshizora.xpenzes.core.money.RatesToUsd
import com.hoshizora.xpenzes.feature.addexpense.AmountOperatorBar
import com.hoshizora.xpenzes.feature.addexpense.ChargedAmount
import com.hoshizora.xpenzes.feature.addexpense.ExpenseMath
import com.hoshizora.xpenzes.feature.addexpense.ExtraUnits
import com.hoshizora.xpenzes.feature.addexpense.inserting
import com.hoshizora.xpenzes.feature.auth.AuthApiError
import com.hoshizora.xpenzes.feature.balances.PairDebt
import com.hoshizora.xpenzes.feature.balances.Prefs
import com.hoshizora.xpenzes.ui.components.LinkButton
import com.hoshizora.xpenzes.ui.components.PrimaryButton
import com.hoshizora.xpenzes.ui.components.XTextField
import com.hoshizora.xpenzes.ui.components.exposeTestTags
import com.hoshizora.xpenzes.ui.theme.Radii
import com.hoshizora.xpenzes.ui.theme.XpenzesColors
import io.github.jan.supabase.postgrest.postgrest
import kotlinx.coroutines.launch
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.encodeToJsonElement
import kotlinx.serialization.json.put
import java.math.BigDecimal

/** specs/pending-expenses.md: pure helpers. */
object PendingLogic {
    /** Rule 7: pending expenses between two people; [single] is the other person's share when there's one. */
    data class PairNote(val count: Int, val single: BigDecimal?, val currency: Currency?) {
        override fun equals(other: Any?): Boolean {
            if (other !is PairNote || other.count != count || other.currency != currency) return false
            val x = single
            val y = other.single
            return if (x == null || y == null) x == null && y == null else x.compareTo(y) == 0
        }
        override fun hashCode() = count * 31 + (currency?.hashCode() ?: 0)
    }

    data class PendingPair(val a: String, val b: String)

    fun pairNote(a: String, b: String, expenses: List<GroupExpense>, shares: List<ExpenseShare>): PairNote? {
        val found = expenses.filter { it.isPending }.mapNotNull { e ->
            val payer = e.paidBy ?: return@mapNotNull null
            if (payer != a && payer != b) return@mapNotNull null
            val other = if (payer == a) b else a
            shares.firstOrNull { it.expenseId == e.id && it.userId == other && it.amount.signum() > 0 }?.let { it.amount to e.currency }
        }
        if (found.isEmpty()) return null
        return PairNote(found.size, found.singleOrNull()?.first, found.singleOrNull()?.second)
    }

    /** Rule 7's sentence. */
    fun noteText(note: PairNote): String =
        if (note.count == 1 && note.single != null && note.currency != null)
            str(R.string.doesnt_include_1_pending_expense_n_its_added_once_its_finali, amountText(note.single, note.currency, true))
        else str(R.string.doesnt_include_n_pending_expenses_theyre_added_once_theyre_f, note.count.toString())

    /** Pairs (a < b) with pending expenses between them but no open debt (rule 7's last case). */
    fun pendingOnlyPairs(expenses: List<GroupExpense>, shares: List<ExpenseShare>, debts: List<PairDebt>, members: Set<String>): List<PendingPair> {
        val pairs = linkedSetOf<PendingPair>()
        expenses.filter { it.isPending }.forEach { e ->
            val payer = e.paidBy?.takeIf { it in members } ?: return@forEach
            shares.filter { it.expenseId == e.id && it.userId != payer && it.amount.signum() > 0 && it.userId in members }.forEach { s ->
                val (x, y) = if (payer < s.userId) payer to s.userId else s.userId to payer
                if (debts.none { setOf(it.debtorId, it.creditorId) == setOf(x, y) }) pairs += PendingPair(x, y)
            }
        }
        return pairs.toList()
    }

    /** Rule 3: "≈¥12000" for a pending amount. */
    fun amountText(amount: BigDecimal, currency: Currency, pending: Boolean): String =
        (if (pending) "≈" else "") + Money.format(amount, currency)
}

/**
 * Rule 5: the finalize form. [oldShares] is every split row of the expense (zeros too), in member
 * order. Pure, so it can be unit tested.
 */
data class FinalizeForm(
    val expense: GroupExpense,
    val oldShares: List<Pair<String, BigDecimal>>,
    val amount: String = ExpenseMath.text(expense.amount, expense.currency),
    val charged: String = "",
    val chargedEdited: Boolean = false,
    val extraUnits: ExtraUnits = ExtraUnits(),
) {
    val currency: Currency get() = expense.currency
    /** Rule 5.1: the final amount (an expression's result), or null when it isn't a positive number. */
    val finalAmount: BigDecimal? get() = ExpenseMath.amount(amount, currency)?.takeIf { it.signum() > 0 }
    val finalTotalUnits: Long get() = ExpenseMath.totalUnits(finalAmount ?: BigDecimal.ZERO, null, currency)
    val total: BigDecimal get() = ExpenseMath.decimal(finalTotalUnits, currency)

    /** Rule 5.3. */
    val newShares: Map<String, BigDecimal> get() {
        val units = ExpenseMath.finalizeShares(oldShares.map { (id, a) -> id to a.movePointRight(currency.decimals).toLong() }, finalTotalUnits,
            extraUnits.turnOrder(oldShares.map { it.first }, currency))
        return oldShares.associate { (id, _) -> id to ExpenseMath.decimal(units[id] ?: 0L, currency) }
    }

    fun showsCharged(home: Currency) = ChargedAmount.shows(currency, home)

    fun chargedDisplay(home: Currency, today: RatesToUsd): String = when {
        chargedEdited -> charged
        total.signum() <= 0 -> ""
        else -> ExpenseMath.text(ChargedAmount.prefill(total, today.rate(currency), home, today), home)
    }

    /** Untouched: today's rate at finalize time. Null when the typed amount doesn't make sense. */
    fun rateForSave(home: Currency, today: RatesToUsd): BigDecimal? {
        if (!chargedEdited || !showsCharged(home)) return today.rate(currency)
        val value = Money.parseInput(charged) ?: return null
        return ChargedAmount.rateToUsd(value, total, home, today)?.takeIf { ChargedAmount.isPlausible(it, currency) }
    }

    fun validationError(): ExpenseMath.ValidationError? = when {
        amount.isBlank() -> ExpenseMath.ValidationError.MissingInfo
        finalAmount == null -> ExpenseMath.ValidationError.InvalidAmount
        finalTotalUnits < 1 -> ExpenseMath.ValidationError.RoundsToZero(currency)
        else -> null
    }

    companion object {
        fun of(expense: GroupExpense, shares: List<ExpenseShare>, memberOrder: List<String>): FinalizeForm {
            val position = memberOrder.withIndex().associate { it.value to it.index }
            val rows = shares.filter { it.expenseId == expense.id }.sortedBy { position[it.userId] ?: Int.MAX_VALUE }
            return FinalizeForm(expense, rows.map { it.userId to it.amount })
        }
    }
}

object FinalizeApi {
    @Serializable private data class Amounts(val amount: String, @SerialName("exchange_rate_to_usd") val rate: String)
    @Serializable private data class Split(@SerialName("user_id") val userId: String, @SerialName("amount_owed") val amount: String)

    /** Rule 5.5: all-or-nothing on the server; one-way. */
    suspend fun finalize(expenseId: Long, amount: String, rate: String, splits: List<Pair<String, String>>) {
        val json = Json { encodeDefaults = true }
        Backend.client.postgrest.rpc("finalize_expense", buildJsonObject {
            put("p_expense_id", expenseId)
            put("p_expense", json.encodeToJsonElement(Amounts(amount, rate)))
            put("p_splits", json.encodeToJsonElement(splits.map { Split(it.first, it.second) }))
        })
    }
}

/** Rule 3: the "Pending" chip. */
@Composable
fun PendingChip(tag: String) {
    Text(str(R.string.pending), color = XpenzesColors.warning, style = MaterialTheme.typography.labelSmall, fontWeight = FontWeight.SemiBold,
        modifier = Modifier.background(XpenzesColors.warning.copy(alpha = 0.15f), CircleShape).padding(horizontal = 8.dp, vertical = 3.dp).testTag(tag))
}

/** Rule 7's note. */
@Composable
fun PendingNote(note: PendingLogic.PairNote, modifier: Modifier = Modifier) {
    Text("⏳ " + PendingLogic.noteText(note), color = XpenzesColors.warning, style = MaterialTheme.typography.labelSmall, modifier = modifier)
}

/** Rule 5: "Finalize <description>". */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun FinalizeSheet(
    groupId: String,
    expense: GroupExpense,
    data: GroupDetailData,
    me: String?,
    prefs: Prefs,
    onDismiss: () -> Unit,
    onEditSplit: () -> Unit,
    onFinalized: () -> Unit,
) {
    var form by remember(expense.id) { mutableStateOf(FinalizeForm.of(expense, data.shares, data.members.map { it.userId })) }
    LaunchedEffect(expense.id) {
        val extras = ExtraUnits.load(groupId, excluding = expense.id)
        form = form.copy(extraUnits = extras)
    }
    var saving by remember { mutableStateOf(false) }
    var alert by remember { mutableStateOf<Pair<String, String>?>(null) }
    val scope = rememberCoroutineScope()
    // The field keeps its own cursor, so an operator key leaves it after the symbol; text set from elsewhere puts it at the end.
    var amountField by remember(expense.id) { mutableStateOf(TextFieldValue(form.amount, TextRange(form.amount.length))) }
    if (amountField.text != form.amount) amountField = TextFieldValue(form.amount, TextRange(form.amount.length))
    var amountFocused by remember { mutableStateOf(false) }
    fun onAmount(value: TextFieldValue) {
        amountField = value
        form = form.copy(amount = value.text)
    }
    val home = prefs.homeCurrency
    val currency = form.currency
    fun name(id: String) = if (id == me) str(R.string.you) else data.members.firstOrNull { it.userId == id }?.displayName ?: str(R.string.someone)

    fun save() {
        form.validationError()?.let { alert = it.title to it.message; return }
        val rate = form.rateForSave(home, prefs.rates) ?: run { alert = ChargedAmount.OFF_TITLE to ChargedAmount.OFF_MESSAGE; return }
        val shares = form.newShares
        val splits = form.oldShares.map { (id, _) -> id to ExpenseMath.text(shares[id] ?: BigDecimal.ZERO, currency) }
        saving = true
        scope.launch {
            try {
                FinalizeApi.finalize(expense.id, ExpenseMath.text(form.total, currency), rate.toPlainString(), splits)
                saving = false
                onFinalized()
            } catch (e: Throwable) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                saving = false
                alert = str(R.string.submission_error) to AuthApiError.from(e).userMessage
            }
        }
    }

    ModalBottomSheet(modifier = Modifier.exposeTestTags().testTag("finalize_expense_screen"), onDismissRequest = onDismiss,
        // Half open, the operator bar at the bottom would be off screen.
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = XpenzesColors.surface) {
        Column(Modifier.imePadding()) {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp),
                modifier = Modifier.weight(1f, fill = false).padding(horizontal = 20.dp).verticalScroll(rememberScrollState()).padding(bottom = 32.dp)) {
                Text(str(R.string.finalize_n, expense.description), color = XpenzesColors.text, style = MaterialTheme.typography.titleLarge,
                    fontWeight = FontWeight.SemiBold)
                Text(str(R.string.quoted_n, Money.format(expense.quotedAmount ?: expense.amount, currency)), color = XpenzesColors.textMuted,
                    style = MaterialTheme.typography.bodySmall, modifier = Modifier.testTag("finalize_quote_text"))

                Text(str(R.string.final_amount), color = XpenzesColors.text, style = MaterialTheme.typography.bodyMedium)
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text("${currency.symbol} ${currency.code}", color = XpenzesColors.textMuted, fontWeight = FontWeight.SemiBold)
                    XTextField(amountField, ::onAmount,
                        if (currency.decimals == 0) "0" else "0.00", "finalize_amount_field",
                        modifier = Modifier.onFocusChanged { f ->
                            // add-expense.md rule 13.5: leaving the field replaces a valid expression with its result.
                            if (amountFocused && !f.isFocused) ExpenseMath.evaluatedText(form.amount, currency)?.let { form = form.copy(amount = it) }
                            amountFocused = f.isFocused
                        },
                        keyboardType = if (currency.decimals == 0) KeyboardType.Number else KeyboardType.Decimal)
                }
                if (AmountExpression.hasOperator(form.amount)) form.finalAmount?.let { value ->
                    Text("= ${Money.format(value, currency)}", color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall,
                        textAlign = TextAlign.End, modifier = Modifier.fillMaxWidth())
                }
                Text(str(R.string.the_total_you_actually_paid_tax_included), color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall)

                if (form.showsCharged(home)) {
                    Text(str(R.string.charged_to_card), color = XpenzesColors.text, style = MaterialTheme.typography.bodyMedium)
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text("${home.symbol} ${home.code}", color = XpenzesColors.textMuted, fontWeight = FontWeight.SemiBold)
                        XTextField(form.chargedDisplay(home, prefs.rates), { v ->
                            if (ExpenseMath.isUnsignedNumberInput(v)) form = form.copy(charged = v, chargedEdited = v.isNotBlank())
                        }, if (home.decimals == 0) "0" else "0.00", "finalize_charged_field",
                            keyboardType = if (home.decimals == 0) KeyboardType.Number else KeyboardType.Decimal)
                    }
                    Text(str(R.string.paid_by_card_enter_the_amount_on_your_statement), color = XpenzesColors.textMuted,
                        style = MaterialTheme.typography.labelSmall)
                }

                Text(str(R.string.new_shares), color = XpenzesColors.text, style = MaterialTheme.typography.bodyMedium)
                val shares = form.newShares
                Column(verticalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier.fillMaxWidth().background(XpenzesColors.background, RoundedCornerShape(Radii.md)).padding(14.dp)) {
                    form.oldShares.filter { it.second.signum() > 0 }.forEach { (id, old) ->
                        Row(Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}.testTag("finalize_share_$id")) {
                            Text(name(id), color = XpenzesColors.text, modifier = Modifier.weight(1f))
                            Text("≈${Money.format(old, currency)} → ${Money.format(shares[id] ?: BigDecimal.ZERO, currency)}", color = XpenzesColors.textMuted)
                        }
                    }
                }
                LinkButton(str(R.string.edit_split), "finalize_edit_split_button", onEditSplit)
                PrimaryButton(str(R.string.finalize), "finalize_save_button", ::save, isLoading = saving)
            }
            // Rule 5.1: the number keyboards have no operator keys.
            if (amountFocused) AmountOperatorBar { op -> onAmount(amountField.inserting(op)) }
        }
    }
    alert?.let { (title, message) ->
        AlertDialog(modifier = Modifier.exposeTestTags(), onDismissRequest = { alert = null }, title = { Text(title) }, text = { Text(message) },
            confirmButton = { TextButton(onClick = { alert = null }) { Text(str(R.string.ok)) } })
    }
}
