package com.hoshizora.xpenzes.feature.addexpense

import android.app.Application
import android.content.Context
import androidx.core.content.edit
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.hoshizora.xpenzes.core.Backend
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.ExpenseCategory
import com.hoshizora.xpenzes.core.money.Money
import com.hoshizora.xpenzes.core.money.RatesToUsd
import com.hoshizora.xpenzes.core.text.UserText
import com.hoshizora.xpenzes.feature.addexpense.ExpenseMath.SplitMode
import com.hoshizora.xpenzes.feature.auth.AuthApiError
import com.hoshizora.xpenzes.feature.comments.DELETED_USER_NAME
import com.hoshizora.xpenzes.feature.comments.memberDisplayName
import com.hoshizora.xpenzes.feature.groups.GroupCurrency
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.postgrest
import io.github.jan.supabase.postgrest.query.Columns
import io.github.jan.supabase.postgrest.query.Order
import io.github.jan.supabase.storage.storage
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.encodeToJsonElement
import kotlinx.serialization.json.put
import java.math.BigDecimal
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str

enum class ExpenseFrequency {
    NONE, WEEKLY, MONTHLY;

    val label: String get() = when (this) { NONE -> str(R.string.doesnt_repeat); WEEKLY -> str(R.string.weekly); MONTHLY -> str(R.string.monthly) }
}

/** The half-entered form, saved per group on the device (rule 10). Legacy key `@expense_draft_<groupId>`. */
@Serializable
data class ExpenseDraft(
    val description: String = "",
    val amount: String = "",
    val currency: String = "USD",
    val paidBy: String? = null,
    val splitMode: SplitMode = SplitMode.EQUAL,
    val customSplits: Map<String, String> = emptyMap(),
    val involvedMembers: List<String> = emptyList(),
    val category: String = "general",
    val isCategoryPicked: Boolean = false,
    val frequency: ExpenseFrequency = ExpenseFrequency.NONE,
    /** Rule 15. */
    val percentSplits: Map<String, String> = emptyMap(),
    /** Rule 17. */
    val shareSplits: Map<String, String> = emptyMap(),
    /** pending-expenses.md rule 1.6. */
    val isPending: Boolean = false,
    /** multiple-payers.md rule 1.5. */
    val severalPayers: Boolean = false,
    val payerAmounts: Map<String, String> = emptyMap(),
    /** expense-notes.md rule 5. */
    val note: String = "",
) {
    companion object {
        fun key(groupId: String) = "@expense_draft_$groupId"
        private val json = Json { ignoreUnknownKeys = true }
        fun load(context: Context, groupId: String): ExpenseDraft? =
            prefs(context).getString(key(groupId), null)?.let { runCatching { json.decodeFromString<ExpenseDraft>(it) }.getOrNull() }
        fun save(context: Context, groupId: String, draft: ExpenseDraft) = prefs(context).edit { putString(key(groupId), json.encodeToString(serializer(), draft)) }
        fun clear(context: Context, groupId: String) = prefs(context).edit { remove(key(groupId)) }
        private fun prefs(context: Context) = context.getSharedPreferences("xpenzes_drafts", Context.MODE_PRIVATE)
    }
}

/** specs/expense-notes.md rule 2: same trim set and code-point length as comments; the server repeats both. */
object ExpenseNote {
    const val MAX_LENGTH = 1000
    fun trim(text: String): String = UserText.trim(text)
    fun isTooLong(text: String): Boolean = UserText.length(trim(text)) > MAX_LENGTH
}

data class ExpenseMember(val id: String, val fullName: String) {
    val displayName: String get() = memberDisplayName(fullName)
    val isDeletedUser: Boolean get() = fullName == DELETED_USER_NAME
}

/** Rule 19: a new expense starts with everyone but deleted accounts, who can still be ticked. */
internal fun List<ExpenseMember>.startingInvolved(): Set<String> = filterNot { it.isDeletedUser }.map { it.id }.toSet()

data class AddExpenseUiState(
    val loading: Boolean = true,
    val saving: Boolean = false,
    val notFound: Boolean = false,
    val saved: Boolean = false,
    val alert: Pair<String, String>? = null,
    val members: List<ExpenseMember> = emptyList(),
    val description: String = "",
    val amount: String = "",
    val currency: Currency = Currency.USD,
    val paidBy: String? = null,
    val category: String = "general",
    val categoryPicked: Boolean = false,
    val involved: Set<String> = emptySet(),
    val mode: SplitMode = SplitMode.EQUAL,
    val custom: Map<String, String> = emptyMap(),
    val percents: Map<String, String> = emptyMap(),
    /** Rule 17: numbers of shares as typed (blank = 1). */
    val shareCounts: Map<String, String> = emptyMap(),
    val taxEnabled: Boolean = false,
    val tax: String = "",
    val frequency: ExpenseFrequency = ExpenseFrequency.NONE,
    /** A scanned receipt photo to upload with the expense (rule 9). */
    val receiptJpeg: ByteArray? = null,
    /** Saved, but an alert must be dismissed before leaving. */
    val savedWithNotice: Boolean = false,
    /** "Charged to card" as typed (rule 6). Only used once [chargedEdited]. */
    val charged: String = "",
    val chargedEdited: Boolean = false,
    /** pending-expenses.md rule 1: "Final amount not known yet". */
    val pending: Boolean = false,
    /** multiple-payers.md: "Several people" is chosen, with what each member paid as typed. */
    val severalPayers: Boolean = false,
    val payerAmounts: Map<String, String> = emptyMap(),
    /** expense-notes.md: optional free text. */
    val note: String = "",
    /** Rule 18: who takes the extra units next, and the edited expense's own equal shares. */
    val extraUnits: ExtraUnits = ExtraUnits(),
    val savedEqual: SavedEqualShares? = null,
) {
    /** multiple-payers.md rules 1 and 6.1. */
    val canHaveSeveralPayers get() = members.size > 1 && !pending
    val payersRemaining: BigDecimal get() = Payers.remaining(payerAmounts, memberIds, total, currency)
    val noteTooLong: Boolean get() = ExpenseNote.isTooLong(note)
    val memberIds get() = members.map { it.id }
    /** Nothing is being saved, or already saved. */
    val canSave: Boolean get() = !saving && !saved && !savedWithNotice
    val involvedInOrder get() = memberIds.filter { it in involved }
    val turnOrder: List<String> get() = extraUnits.turnOrder(memberIds, currency)
    private val involvedInTurn get() = turnOrder.filter { it in involved }
    /** Invalid tax counts as none in the preview; saving reports it. */
    val totalUnits: Long get() = ExpenseMath.totalUnits(ExpenseMath.amount(amount, currency) ?: BigDecimal.ZERO,
        if (taxEnabled) (ExpenseMath.taxPercent(tax) as? ExpenseMath.Tax.Ok)?.percent else null, currency)
    val total: BigDecimal get() = ExpenseMath.decimal(totalUnits, currency)
    val remaining: BigDecimal get() = ExpenseMath.remaining(amount, custom, involvedInOrder, currency)
    /** Rule 14: the custom amounts "Split remaining" would set, or null when it isn't offered. */
    val splitRemainingResult: Map<String, String>?
        get() = when (mode) {
            SplitMode.EQUAL, SplitMode.SHARES -> null
            SplitMode.CUSTOM -> ExpenseMath.splitRemaining(amount, custom, involvedInTurn, currency)
            SplitMode.PERCENT -> ExpenseMath.percentSplitRemaining(percents, involvedInTurn)
        }
    val totalShares: BigDecimal get() = ExpenseMath.totalShares(shareCounts, involvedInOrder)
    val remainingPercent: BigDecimal get() = ExpenseMath.remainingPercent(percents, involvedInOrder)
    val preview: Map<String, BigDecimal> get() =
        (if (mode == SplitMode.PERCENT) ExpenseMath.percentPreview(percents, involvedInOrder, totalUnits, currency) else null)
            ?: splitsForSave.toMap()
    val splitsForSave: List<Pair<String, BigDecimal>> get() =
        ExpenseMath.splitsForSave(memberIds, involvedInOrder.toSet(), mode, custom, totalUnits, currency, percents, shareCounts, turnOrder, savedEqual)

    /** receipt-scan.md rule 8: the form filled in from a scan. */
    fun filledFrom(scan: com.hoshizora.xpenzes.feature.receipt.ReceiptScanResult): AddExpenseUiState {
        val guessed = if (!categoryPicked) ExpenseCategory.guess(scan.merchant) else null
        return copy(
            description = scan.merchant.trim().ifEmpty { description },
            category = guessed ?: category,
            currency = scan.currency,
            amount = ExpenseMath.text(scan.total, scan.currency),
            taxEnabled = false,
            mode = SplitMode.CUSTOM,
            involved = scan.shares.keys,
            custom = scan.shares.mapValues { ExpenseMath.text(it.value, scan.currency) },
            receiptJpeg = scan.photoJpeg ?: receiptJpeg,
            // It was typed for the old amount.
            charged = "", chargedEdited = false,
        )
    }
}

class AddExpenseViewModel(
    app: Application,
    private val groupId: String,
    private val expenseId: Long?,
    /** "Add again" (specs/duplicate-expense.md): the expense a new one is filled in from. */
    private val copyFrom: Long? = null,
) : AndroidViewModel(app) {
    val isEditing = expenseId != null
    private val _state = MutableStateFlow(AddExpenseUiState())
    val state: StateFlow<AddExpenseUiState> = _state.asStateFlow()

    /** Edit mode keeps the expense's saved rate unless the currency changes. */
    private var savedRate: Pair<Currency, BigDecimal>? = null
    private var existingReceiptPath: String? = null

    /** Spec receipt-scan rule 8: fill the form from a scan. */
    fun applyScan(scan: com.hoshizora.xpenzes.feature.receipt.ReceiptScanResult) = update { it.filledFrom(scan) }
    private var draftReady = false

    @Serializable private data class ProfileName(@SerialName("full_name") val fullName: String? = null)
    @Serializable private data class MemberRow(@SerialName("user_id") val userId: String, val profiles: ProfileName? = null)
    @Serializable private data class ExpenseRow(
        val description: String? = null, val amount: String? = null, val currency: String? = null,
        @SerialName("exchange_rate_to_usd") val rate: String? = null, @SerialName("paid_by") val paidBy: String? = null,
        val category: String? = null,
        @SerialName("receipt_path") val receiptPath: String? = null,
        @SerialName("is_pending") val isPending: Boolean? = null,
        val payers: List<PayerRow>? = null,
        val note: String? = null,
    )
    @Serializable private data class ShareRow(@SerialName("user_id") val userId: String, @SerialName("amount_owed") val amount: String? = null)
    /** Money as text; Postgres parses it into numeric exactly. */
    @Serializable private data class ExpensePayload(
        @SerialName("group_id") val groupId: String, @SerialName("paid_by") val paidBy: String, val description: String,
        val amount: String, val currency: String, @SerialName("exchange_rate_to_usd") val rate: String, val category: String,
        @SerialName("receipt_path") val receiptPath: String? = null,
        /** pending-expenses.md rule 1: set on create only; the server ignores it on update. */
        @SerialName("is_pending") val isPending: Boolean? = null,
        /** Always sent: null says "one payer"; a missing key would mean an older app (multiple-payers.md rule 12). */
        val payers: List<PayerRow>? = null,
        /** expense-notes.md rule 3: always sent, "" clears it. (Without the key the server keeps the saved note.) */
        val note: String,
    )
    @Serializable private data class SplitPayload(@SerialName("user_id") val userId: String, @SerialName("amount_owed") val amount: String)

    private fun update(change: (AddExpenseUiState) -> AddExpenseUiState) {
        _state.update(change)
        saveDraft()
    }

    fun onDescription(v: String) = update { s ->
        // Rule 7: guess the category from the description until the user picks one.
        val guess = if (!s.categoryPicked && !isEditing) ExpenseCategory.guess(v) else null
        s.copy(description = v, category = guess ?: s.category)
    }
    fun onAmount(v: String) = update { it.copy(amount = v) }
    /** Rule 13: a valid expression becomes its result when the field loses focus. */
    fun onAmountFocusLost() = update { s -> ExpenseMath.evaluatedText(s.amount, s.currency)?.let { s.copy(amount = it) } ?: s }
    // A charged amount typed for another currency means nothing for this one.
    fun onCurrency(c: Currency) = update {
        if (c == it.currency) it else it.copy(currency = c, charged = "", chargedEdited = false)
    }

    /** Typing sets the value; clearing the field goes back to following the amount (rule 6). */
    fun onCharged(v: String) {
        if (ExpenseMath.isUnsignedNumberInput(v)) _state.update { it.copy(charged = v, chargedEdited = v.isNotBlank()) }
    }
    fun onPayer(id: String) = update { it.copy(paidBy = id, severalPayers = false) }
    /** An expense with several payers can't repeat (multiple-payers.md rule 6.2). */
    fun onSeveralPayers() = update {
        if (it.canHaveSeveralPayers) it.copy(severalPayers = true, frequency = ExpenseFrequency.NONE) else it
    }
    fun onPayerAmount(id: String, v: String) {
        if (ExpenseMath.isUnsignedNumberInput(v)) update { it.copy(payerAmounts = it.payerAmounts + (id to v)) }
    }
    fun onCategory(id: String) = update { it.copy(category = id, categoryPicked = true) }
    fun toggle(id: String) = update { it.copy(involved = if (id in it.involved) it.involved - id else it.involved + id) }
    fun onMode(m: SplitMode) = update { it.copy(mode = m) }
    fun onCustom(id: String, v: String) {
        if (ExpenseMath.isShareInput(v)) update { it.copy(custom = it.custom + (id to v)) }
    }
    /** Rule 16.3: a valid expression becomes its result when the share loses focus. */
    fun onCustomFocusLost(id: String) = update { s ->
        ExpenseMath.evaluatedShareText(s.custom[id].orEmpty(), s.currency)?.let { s.copy(custom = s.custom + (id to it)) } ?: s
    }
    fun onPercent(id: String, v: String) {
        if (ExpenseMath.isUnsignedNumberInput(v)) update { it.copy(percents = it.percents + (id to v)) }
    }
    fun onShareCount(id: String, v: String) {
        if (ExpenseMath.isUnsignedNumberInput(v)) update { it.copy(shareCounts = it.shareCounts + (id to v)) }
    }
    fun splitRemaining() = update { s ->
        val result = s.splitRemainingResult ?: return@update s
        if (s.mode == SplitMode.PERCENT) s.copy(percents = s.percents + result) else s.copy(custom = s.custom + result)
    }
    fun onTaxEnabled(on: Boolean) = _state.update { it.copy(taxEnabled = on) }
    fun onTax(v: String) {
        if (ExpenseMath.isUnsignedNumberInput(v)) _state.update { it.copy(tax = v) }
    }
    fun onFrequency(f: ExpenseFrequency) = update { it.copy(frequency = f) }
    /** A pending expense can't repeat; the switch can't change while editing (pending rule 1, 4). */
    fun onPending(on: Boolean) {
        if (!isEditing) update {
            it.copy(pending = on, frequency = if (on) ExpenseFrequency.NONE else it.frequency, severalPayers = it.severalPayers && !on)
        }
    }
    fun onNote(v: String) = update { it.copy(note = v) }
    fun dismissAlert() = _state.update { it.copy(alert = null, saved = it.savedWithNotice) }

    fun load(me: String?) {
        // A copy has no draft to come back to: don't refill it over what's been typed.
        if (copyFrom != null && !_state.value.loading) return
        viewModelScope.launch {
            try {
                // specs/group-currency.md rule 4: new expenses start in the group's default (best effort).
                val groupDefault = if (expenseId == null && copyFrom == null) async { GroupCurrency.load(groupId) } else null
                val extraUnits = async { ExtraUnits.load(groupId, excluding = expenseId) }
                val members = Backend.client.from("group_members").select(Columns.raw("user_id, profiles(full_name)")) {
                    filter { eq("group_id", groupId); eq("status", "accepted") }
                    order("id", Order.ASCENDING) // the group's member order
                }.decodeList<MemberRow>().map { ExpenseMember(it.userId, it.profiles?.fullName?.trim()?.takeIf(String::isNotEmpty) ?: str(R.string.unknown_user)) }
                val extras = extraUnits.await()
                _state.update { it.copy(members = members, extraUnits = extras) }
                if (expenseId != null) loadForEdit(expenseId, members)
                else if (copyFrom != null) loadCopy(copyFrom, members, me)
                else {
                    val draft = ExpenseDraft.load(getApplication(), groupId)
                    _state.update { it.copy(paidBy = me ?: members.firstOrNull()?.id, involved = members.startingInvolved()) }
                    draft?.let { restore(it, members) }
                    val draftCurrency = draft?.let { GroupCurrency.draftCurrency(it.description, it.amount, it.currency) }
                    val currency = GroupCurrency.starting(draftCurrency, groupDefault?.await())
                    _state.update { it.copy(currency = currency) }
                    draftReady = true
                }
                _state.update { it.copy(loading = false) }
            } catch (e: Throwable) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                _state.update { it.copy(loading = false, alert = str(R.string.error) to AuthApiError.from(e).userMessage) }
            }
        }
    }

    /** The expense and its shares, or null when it can't be loaded. */
    private suspend fun fetch(id: Long): Pair<ExpenseRow, List<ShareRow>>? = coroutineScope {
        val expense = async {
            Backend.client.from("expenses").select(Columns.raw("description, amount::text, currency, exchange_rate_to_usd::text, paid_by, category, receipt_path, is_pending, payers, note")) {
                filter { eq("id", id) }; limit(1)
            }.decodeList<ExpenseRow>().firstOrNull()
        }
        val shares = async {
            Backend.client.from("expense_splits").select(Columns.raw("user_id, amount_owed::text")) { filter { eq("expenses_id", id) } }.decodeList<ShareRow>()
        }
        val rows = shares.await()
        expense.await()?.let { it to rows }
    }

    /** Rule 11: "Not Found" if the expense can't be loaded. */
    private suspend fun loadForEdit(id: Long, members: List<ExpenseMember>) {
        val found = fetch(id)
        val e = found?.first
        val shares = found?.second.orEmpty()
        val amount = Money.parse(e?.amount)
        if (e == null || amount == null) { _state.update { it.copy(notFound = true) }; return }
        val currency = Currency.of(e.currency)
        Money.parse(e.rate)?.let { savedRate = currency to it }
        existingReceiptPath = e.receiptPath
        val ids = members.map { it.id }.toSet()
        val owed = shares.mapNotNull { s -> Money.parse(s.amount)?.takeIf { it.signum() > 0 && s.userId in ids }?.let { s.userId to it } }
        val units = owed.map { it.second.movePointRight(currency.decimals).toLong() }
        val equal = ExpenseMath.looksEqual(units)
        val payers = PayerRow.parse(e.payers)
        _state.update {
            it.copy(
                description = e.description ?: "", amount = ExpenseMath.text(amount, currency), currency = currency,
                paidBy = e.paidBy, category = e.category ?: "general", categoryPicked = true,
                involved = if (owed.isEmpty()) ids else owed.map { o -> o.first }.toSet(),
                mode = if (equal) SplitMode.EQUAL else SplitMode.CUSTOM,
                savedEqual = if (equal) SavedEqualShares(currency, owed.map { o -> o.first }.zip(units).toMap()) else null,
                custom = if (equal) emptyMap() else owed.associate { (u, a) -> u to ExpenseMath.text(a, currency) },
                pending = e.isPending == true,
                severalPayers = payers.isNotEmpty(),
                // multiple-payers.md rule 11: former members have no field.
                payerAmounts = payers.filter { p -> p.userId in ids }.associate { p -> p.userId to ExpenseMath.text(p.amount, currency) },
                note = e.note ?: "",
            )
        }
    }

    /** specs/duplicate-expense.md. [draftReady] stays off, so the group's own draft is left alone (rule 5). */
    private suspend fun loadCopy(id: Long, members: List<ExpenseMember>, me: String?) {
        val found = fetch(id)
        val e = found?.first
        val shares = found?.second.orEmpty()
        val amount = Money.parse(e?.amount)
        if (e == null || amount == null) { _state.update { it.copy(notFound = true) }; return }
        val source = ExpenseCopy.Source(
            description = e.description ?: "", amount = amount, currency = Currency.of(e.currency), paidBy = e.paidBy,
            category = e.category ?: "general", pending = e.isPending == true,
            shares = shares.mapNotNull { s -> Money.parse(s.amount)?.let { s.userId to it } },
            note = e.note ?: "", payers = PayerRow.parse(e.payers),
        )
        _state.update { ExpenseCopy.fill(it, source, me) }
    }

    private fun restore(d: ExpenseDraft, members: List<ExpenseMember>) {
        val ids = members.map { it.id }.toSet()
        _state.update { s ->
            s.copy(
                description = d.description, amount = d.amount, currency = Currency.of(d.currency),
                paidBy = d.paidBy?.takeIf { it in ids } ?: s.paidBy, mode = d.splitMode, custom = d.customSplits,
                percents = d.percentSplits, shareCounts = d.shareSplits,
                involved = d.involvedMembers.filter { it in ids }.toSet().ifEmpty { s.involved },
                category = d.category, categoryPicked = d.isCategoryPicked, frequency = d.frequency,
                pending = d.isPending,
                severalPayers = d.severalPayers && !d.isPending && members.size > 1,
                payerAmounts = d.payerAmounts,
                note = d.note,
            )
        }
    }

    /** Rule 10: new expenses only. */
    private fun saveDraft() {
        if (!draftReady || isEditing) return
        val s = _state.value
        ExpenseDraft.save(getApplication(), groupId, ExpenseDraft(s.description, s.amount, s.currency.code, s.paidBy, s.mode,
            s.custom, s.involvedInOrder, s.category, s.categoryPicked, s.frequency, percentSplits = s.percents, shareSplits = s.shareCounts,
            isPending = s.pending, severalPayers = s.severalPayers, payerAmounts = s.payerAmounts,
            note = s.note))
    }

    /** Rule 6: today's rate (edit keeps the saved rate if the currency is unchanged). */
    fun rate(today: RatesToUsd, currency: Currency): BigDecimal =
        savedRate?.takeIf { it.first == currency && it.second.signum() > 0 }?.second ?: today.rate(currency)

    fun save(today: RatesToUsd, home: Currency) {
        val s = _state.value
        if (!s.canSave) return // a second tap before the button turns off or the screen closes
        ExpenseMath.validate(s.description, s.amount, s.involvedInOrder, s.mode, s.custom, s.currency,
            taxText = if (s.taxEnabled) s.tax else null, percents = s.percents, shareCounts = s.shareCounts)?.let {
            _state.update { st -> st.copy(alert = it.title to it.message) }
            return
        }
        if (s.noteTooLong) {
            _state.update { it.copy(alert = str(R.string.note) to str(R.string.notes_can_be_at_most_1000_characters)) }
            return
        }
        // multiple-payers.md rules 2-3: one person's amount alone is an ordinary expense.
        val paid = if (s.severalPayers) Payers.resolve(s.payerAmounts, s.memberIds, s.total, s.currency) else null
        paid?.let { Payers.alert(it, s.currency) }?.let { alert ->
            _state.update { it.copy(alert = alert) }
            return
        }
        val rate = ChargedAmount.rateForSave(s, rate(today, s.currency), home, today) ?: run {
            _state.update { it.copy(alert = ChargedAmount.OFF_TITLE to ChargedAmount.OFF_MESSAGE) }
            return
        }
        val payer = (paid as? Payers.Ok)?.paidBy ?: s.paidBy ?: run { _state.update { it.copy(alert = str(R.string.missing_info) to str(R.string.choose_who_paid)) }; return }
        val splits = s.splitsForSave
            .map { (id, amount) -> SplitPayload(id, ExpenseMath.text(amount, s.currency)) }
        _state.update { it.copy(saving = true) }
        viewModelScope.launch {
            // Rule 9: upload a new receipt photo first; if that fails, still save the expense.
            var newPath: String? = null
            var photoFailed = false
            s.receiptJpeg?.let { jpeg ->
                runCatching { ReceiptStorage.upload(jpeg, groupId) }.onSuccess { newPath = it }.onFailure { photoFailed = true }
            }
            // A null receipt_path keeps an edited expense's existing photo (the server coalesces).
            val payload = ExpensePayload(groupId, payer, s.description.trim(), ExpenseMath.text(s.total, s.currency), s.currency.code,
                rate.toPlainString(), s.category, newPath, isPending = if (!isEditing && s.pending) true else null,
                payers = (paid as? Payers.Ok)?.payers?.takeIf { it.isNotEmpty() }?.map { PayerRow(it.userId, ExpenseMath.text(it.amount, s.currency)) },
                note = ExpenseNote.trim(s.note))
            try {
                val json = Json { encodeDefaults = true }
                if (expenseId != null) {
                    Backend.client.postgrest.rpc("update_expense_with_splits", buildJsonObject {
                        put("p_expense_id", expenseId)
                        put("p_expense", json.encodeToJsonElement(payload))
                        put("p_splits", json.encodeToJsonElement(splits))
                    })
                } else {
                    Backend.client.postgrest.rpc("create_expense_with_splits", buildJsonObject {
                        put("p_expense", json.encodeToJsonElement(payload))
                        put("p_splits", json.encodeToJsonElement(splits))
                        put("p_frequency", if (s.pending || s.severalPayers || s.frequency == ExpenseFrequency.NONE) null else s.frequency.name.lowercase())
                    })
                    // A field losing focus as the screen closes must not write the draft back.
                    draftReady = false
                    if (copyFrom == null) ExpenseDraft.clear(getApplication(), groupId)
                }
                // An edit that replaced the photo: remove the old one (best effort).
                if (isEditing && newPath != null) existingReceiptPath?.let { ReceiptStorage.remove(listOf(it)) }
                _state.update {
                    if (photoFailed) it.copy(saving = false, savedWithNotice = true,
                        alert = str(R.string.saved) to str(R.string.the_expense_was_saved_but_the_receipt_photo_couldnt_be_uploa))
                    else it.copy(saving = false, saved = true)
                }
            } catch (e: Throwable) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                // The save failed: don't leave an orphaned photo behind.
                newPath?.let { ReceiptStorage.remove(listOf(it)) }
                _state.update { it.copy(saving = false, alert = str(R.string.submission_error) to AuthApiError.from(e).userMessage) }
            }
        }
    }
}

/** Receipt photos in the private `receipts` bucket at `<groupId>/<uuid>.jpg` (legacy receiptStorage.ts). */
object ReceiptStorage {
    suspend fun upload(jpeg: ByteArray, groupId: String): String {
        val path = "$groupId/${java.util.UUID.randomUUID()}.jpg"
        Backend.client.storage.from("receipts").upload(path, jpeg) { contentType = io.ktor.http.ContentType.Image.JPEG }
        return path
    }

    /** Best effort; a leftover photo is harmless. */
    suspend fun remove(paths: List<String>) {
        if (paths.isNotEmpty()) runCatching { Backend.client.storage.from("receipts").delete(paths) }
    }
}
