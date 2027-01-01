package com.hoshizora.xpenzes.feature.home

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.hoshizora.xpenzes.core.Backend
import com.hoshizora.xpenzes.core.BigDecimalAsText
import com.hoshizora.xpenzes.core.SavedScreens
import com.hoshizora.xpenzes.core.allRows
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.Money
import com.hoshizora.xpenzes.feature.addexpense.PayerRow
import com.hoshizora.xpenzes.feature.auth.AuthApiError
import com.hoshizora.xpenzes.feature.balances.BalancesApi
import com.hoshizora.xpenzes.feature.balances.PairDebt
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.query.Columns
import io.github.jan.supabase.postgrest.query.Order
import io.github.jan.supabase.postgrest.query.filter.FilterOperator
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.time.OffsetDateTime
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.feature.comments.memberDisplayName
import com.hoshizora.xpenzes.ui.components.SavedState
import com.hoshizora.xpenzes.core.l10n.str

object HomeApi {
    @Serializable private data class NameRow(@SerialName("full_name") val fullName: String? = null, val username: String? = null)
    @Serializable private data class GroupRow(@SerialName("group_id") val groupId: String)
    @Serializable private data class PaidRow(
        val amount: String? = null,
        val currency: String? = null,
        @SerialName("exchange_rate_to_usd") val rate: String? = null,
        val payers: List<PayerRow>? = null,
    ) {
        /** multiple-payers.md rule 7: only what this person paid. */
        fun paidBy(userId: String): MyExpenseActivity.Paid? =
            (if (payers.isNullOrEmpty()) Money.parse(amount) else PayerRow.parse(payers).firstOrNull { it.userId == userId }?.amount)
                ?.let { MyExpenseActivity.Paid(it, Currency.of(currency), Money.parse(rate)) }
    }
    @Serializable private data class ShareExpense(
        val currency: String? = null,
        @SerialName("exchange_rate_to_usd") val rate: String? = null,
        val category: String? = null,
        val description: String? = null,
        @SerialName("created_at") val createdAt: String,
    )
    @Serializable private data class ShareRow(@SerialName("amount_owed") val amountOwed: String? = null, val expenses: ShareExpense)

    suspend fun firstName(userId: String): String {
        val row = Backend.client.from("profiles").select(Columns.list("full_name", "username")) {
            filter { eq("id", userId) }
        }.decodeSingle<NameRow>()
        val name = listOfNotNull(row.fullName, row.username).map { it.trim() }.firstOrNull { it.isNotEmpty() } ?: str(R.string.there)
        return name.split(" ").first()
    }

    @Serializable private data class PersonRow(val id: String, @SerialName("full_name") val fullName: String? = null, val username: String? = null)

    /** Display names for the people on the "By person" card (rule 5). Missing rows are left out. */
    suspend fun names(ids: Collection<String>): Map<String, String> {
        if (ids.isEmpty()) return emptyMap()
        return Backend.client.from("profiles").select(Columns.list("id", "full_name", "username")) {
            filter { isIn("id", ids.toList()) }
        }.decodeList<PersonRow>().mapNotNull { r ->
            listOfNotNull(r.fullName, r.username).map { it.trim() }.firstOrNull { it.isNotEmpty() }?.let { r.id to memberDisplayName(it) }
        }.toMap()
    }

    @Serializable private data class PendingGroup(val name: String? = null, @SerialName("is_direct") val isDirect: Boolean? = null)
    @Serializable private data class PendingRow(
        val id: Long, @SerialName("group_id") val groupId: String, val description: String? = null,
        val amount: String? = null, val currency: String? = null, val groups: PendingGroup? = null,
    )

    /** pending-expenses.md rule 8: pending expenses the user paid or added, newest first. */
    suspend fun toFinalize(userId: String): List<PendingItem> =
        Backend.client.from("expenses").select(Columns.raw("id, group_id, description, amount::text, currency, groups(name, is_direct)")) {
            filter { eq("is_pending", true); or { eq("paid_by", userId); eq("created_by", userId) } }
            order("created_at", Order.DESCENDING)
        }.decodeList<PendingRow>().mapNotNull { r ->
            Money.parse(r.amount)?.let {
                PendingItem(r.id, r.groupId, if (r.groups?.isDirect == true) null else r.groups?.name, r.description ?: "", it, Currency.of(r.currency))
            }
        }

    suspend fun hasAcceptedGroups(userId: String): Boolean =
        Backend.client.from("group_members").select(Columns.list("group_id")) {
            filter { eq("user_id", userId); eq("status", "accepted") }
            limit(1)
        }.decodeList<GroupRow>().isNotEmpty()

    /** RLS limits both queries to accepted groups. Money is selected as text (::text). */
    suspend fun activity(userId: String): MyExpenseActivity = coroutineScope {
        val paid = async {
            // pending-expenses.md rule 2: pending expenses aren't counted until finalized.
            allRows { from, to ->
                Backend.client.from("expenses").select(Columns.raw("amount::text, currency, exchange_rate_to_usd::text, payers")) {
                    filter { eq("paid_by", userId); eq("is_pending", false) }
                    order("id", Order.ASCENDING); range(from, to)
                }.decodeList<PaidRow>()
            }
        }
        // Expenses someone else paid most of and the user paid part of (never pending).
        val paidPart = async {
            allRows { from, to ->
                Backend.client.from("expenses").select(Columns.raw("amount::text, currency, exchange_rate_to_usd::text, payers")) {
                    filter { neq("paid_by", userId); filter("payers", FilterOperator.CS, """[{"user_id":"$userId"}]""") }
                    order("id", Order.ASCENDING); range(from, to)
                }.decodeList<PaidRow>()
            }
        }
        val shares = async {
            allRows { from, to ->
                Backend.client.from("expense_splits")
                    .select(Columns.raw("amount_owed::text, expenses!inner(currency, exchange_rate_to_usd::text, category, description, created_at)")) {
                        filter { eq("user_id", userId); eq("expenses.is_pending", false) }
                        order("id", Order.ASCENDING); range(from, to)
                    }.decodeList<ShareRow>()
            }
        }
        MyExpenseActivity(
            paid = (paid.await() + paidPart.await()).mapNotNull { it.paidBy(userId) },
            shares = shares.await().mapNotNull { r ->
                Money.parse(r.amountOwed)?.let {
                    MyExpenseActivity.Share(
                        amount = it,
                        currency = Currency.of(r.expenses.currency),
                        category = r.expenses.category,
                        description = r.expenses.description,
                        createdAt = OffsetDateTime.parse(r.expenses.createdAt).toInstant(),
                        rateToUsd = Money.parse(r.expenses.rate),
                    )
                }
            },
        )
    }

    suspend fun load(userId: String): HomeData = coroutineScope {
        val name = async { firstName(userId) }
        val groups = async { hasAcceptedGroups(userId) }
        val debts = async { BalancesApi.pairDebts() }
        val activity = async { activity(userId) }
        // Best effort: Home still loads if this fails.
        val pending = async { runCatching { toFinalize(userId) }.getOrDefault(emptyList()) }
        // Only the names wait for another answer; everything else is requested at once.
        val loadedDebts = debts.await()
        val others = loadedDebts.flatMap { listOf(it.debtorId, it.creditorId) }.toSet() - userId
        // Best effort too: a missing name shows "Someone" rather than failing Home.
        val names = runCatching { names(others) }.getOrDefault(emptyMap())
        HomeData(name.await(), groups.await(), loadedDebts, activity.await(), names, pending.await())
    }
}

/** One row of Home's "To finalize" card (pending-expenses.md rule 8). */
@Serializable
data class PendingItem(
    val id: Long,
    val groupId: String,
    /** null for a direct (1:1) group. */
    val groupName: String?,
    val description: String,
    @Serializable(BigDecimalAsText::class) val amount: java.math.BigDecimal,
    val currency: Currency,
)

/** Everything Home loads, and what is saved for the next start (specs/saved-data.md). */
@Serializable
data class HomeData(
    val firstName: String = "",
    val hasGroups: Boolean = false,
    val debts: List<PairDebt> = emptyList(),
    val activity: MyExpenseActivity = MyExpenseActivity(),
    /** Names for everyone the user has an open debt with (rule 5). */
    val names: Map<String, String> = emptyMap(),
    /** pending-expenses.md rule 8. */
    val toFinalize: List<PendingItem> = emptyList(),
)

data class HomeUiState(
    val phase: Phase = Phase.Loading,
    val data: HomeData = HomeData(),
    val refreshing: Boolean = false,
    /** Set while [data] is what an earlier run saved; null once fresh data arrived. */
    val saved: SavedState? = null,
) {
    sealed interface Phase {
        data object Loading : Phase
        data object Loaded : Phase
        data class Failed(val message: String) : Phase
    }
}

/** [initialUser]'s saved data shows from the first frame. */
class HomeViewModel(
    initialUser: String? = null,
    private val fetch: suspend (String) -> HomeData = HomeApi::load,
    private val savedScreens: SavedScreens = SavedScreens.shared,
) : ViewModel() {
    private val _state = MutableStateFlow(HomeUiState())
    val state: StateFlow<HomeUiState> = _state.asStateFlow()

    /** The account the state belongs to. */
    private var userId: String? = null
    private var loadJob: Job? = null

    init {
        initialUser?.let(::open)
    }

    private fun open(userId: String) {
        if (userId == this.userId) return
        // Another account: never show the previous one's data, not even while loading.
        this.userId = userId
        val saved = savedScreens.read(SCREEN, userId, HomeData.serializer())
        _state.value = if (saved == null) HomeUiState()
        else HomeUiState(HomeUiState.Phase.Loaded, saved.data, saved = SavedState(saved.savedAt))
    }

    fun load(userId: String, pullToRefresh: Boolean = false) {
        open(userId)
        _state.update { it.copy(refreshing = pullToRefresh || it.refreshing, saved = it.saved?.copy(failed = false)) }
        // The newest load wins: an older, slower one can't overwrite it.
        loadJob?.cancel()
        loadJob = viewModelScope.launch {
            try {
                com.hoshizora.xpenzes.feature.groupdetail.ExpenseDeleteQueue.shared.flush() // undo-delete.md rule 5: balances without it
                val ticket = savedScreens.ticket
                val data = fetch(userId)
                _state.value = HomeUiState(HomeUiState.Phase.Loaded, data)
                savedScreens.save(SCREEN, userId, HomeData.serializer(), data, ticket)
            } catch (e: Throwable) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                // Keep the last good data on a failed refresh.
                _state.update {
                    if (it.phase == HomeUiState.Phase.Loaded) it.copy(refreshing = false, saved = it.saved?.copy(failed = true))
                    else it.copy(phase = HomeUiState.Phase.Failed(AuthApiError.from(e).userMessage), refreshing = false)
                }
            }
        }
    }

    private companion object { const val SCREEN = "home" }
}
