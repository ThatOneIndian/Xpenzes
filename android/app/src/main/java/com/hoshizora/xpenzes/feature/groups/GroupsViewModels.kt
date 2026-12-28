package com.hoshizora.xpenzes.feature.groups

import com.hoshizora.xpenzes.core.money.Currency
import android.app.Application
import android.content.Context
import androidx.core.content.edit
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.hoshizora.xpenzes.feature.auth.AuthApiError
import com.hoshizora.xpenzes.feature.balances.BalancesApi
import com.hoshizora.xpenzes.feature.balances.PairDebt
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str

/**
 * Invite links waiting to be opened. Every link is stored first and opened as soon as the main
 * tabs show, which covers both "signed in" and "opened while signed out" (auth rule 7). Persisted
 * so a link survives the sign-in screens; consumed exactly once.
 */
class InviteViewModel(app: Application) : AndroidViewModel(app) {
    private val prefs = app.getSharedPreferences("xpenzes_invite", Context.MODE_PRIVATE)
    private val _pending = MutableStateFlow(prefs.getString(KEY, null))
    val pending: StateFlow<String?> = _pending.asStateFlow()

    fun received(code: String) {
        prefs.edit { putString(KEY, code) }
        _pending.value = code
    }

    /** Returns the code once, clearing it. */
    fun take(): String? {
        val code = _pending.value ?: return null
        prefs.edit { remove(KEY) }
        _pending.value = null
        return code
    }

    private companion object { const val KEY = "pending_code" }
}

data class GroupsUiState(
    val phase: Phase = Phase.Loading,
    val groups: List<GroupSummary> = emptyList(),
    val debts: List<PairDebt> = emptyList(),
    val pins: List<String> = emptyList(),
    val refreshing: Boolean = false,
    /** archive-group.md */
    val archivedIds: Set<String> = emptySet(),
    /** deleted-groups.md */
    val deleted: List<DeletedGroup> = emptyList(),
    val restoringId: String? = null,
    val restoreError: String? = null,
) {
    sealed interface Phase {
        data object Loading : Phase
        data object Loaded : Phase
        data class Failed(val message: String) : Phase
    }

    val sections: GroupArchive.Sections get() = GroupArchive.sections(groups, pins, archivedIds)
}

class GroupsViewModel(app: Application) : AndroidViewModel(app) {
    private val _state = MutableStateFlow(GroupsUiState())
    val state: StateFlow<GroupsUiState> = _state.asStateFlow()

    fun load(userId: String, pullToRefresh: Boolean = false) {
        _state.update { it.copy(pins = GroupPins(getApplication(), userId).ids, refreshing = pullToRefresh) }
        viewModelScope.launch {
            try {
                com.hoshizora.xpenzes.feature.groupdetail.ExpenseDeleteQueue.shared.flush() // undo-delete.md rule 5: balances without it
                coroutineScope {
                    val groups = async { GroupsApi.myGroups(userId) }
                    val debts = async { BalancesApi.pairDebts() }
                    // Best effort (archive-group.md rule 9): if it can't be read, keep what we last knew.
                    val archived = async { runCatching { GroupArchiveApi.archivedIds() }.getOrNull() }
                    val deleted = async { runCatching { DeletedGroupsApi.list() }.getOrNull() } // the same (deleted-groups.md rule 8)
                    val (g, d, a) = Triple(groups.await(), debts.await(), archived.await())
                    val gone = deleted.await()
                    _state.update {
                        it.copy(phase = GroupsUiState.Phase.Loaded, groups = g, debts = d, archivedIds = a ?: it.archivedIds,
                            deleted = gone ?: it.deleted, refreshing = false)
                    }
                }
            } catch (e: Throwable) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                _state.update {
                    if (it.phase == GroupsUiState.Phase.Loaded) it.copy(refreshing = false)
                    else it.copy(phase = GroupsUiState.Phase.Failed(AuthApiError.from(e).userMessage), refreshing = false)
                }
            }
        }
    }

    /** deleted-groups.md rule 4: the reload moves it from the deleted list back among the groups. */
    fun restore(groupId: String, userId: String) {
        if (_state.value.restoringId != null) return
        _state.update { it.copy(restoringId = groupId) }
        viewModelScope.launch {
            val error = try {
                if (DeletedGroupsApi.restore(groupId)) null else str(R.string.this_group_cant_be_restored_anymore)
            } catch (e: Throwable) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                AuthApiError.from(e).userMessage
            }
            _state.update { it.copy(restoringId = null, restoreError = error) }
            load(userId)
        }
    }

    fun clearRestoreError() = _state.update { it.copy(restoreError = null) }

    fun togglePin(groupId: String, userId: String) {
        val pins = GroupPins(getApplication(), userId)
        pins.toggle(groupId)
        _state.update { it.copy(pins = pins.ids) }
    }
}

data class CreateGroupUiState(
    val name: String = "",
    val description: String = "",
    val friends: List<FriendProfile> = emptyList(),
    val selected: Set<String> = emptySet(),
    /** specs/group-currency.md rule 2: null = not picked yet, the home currency is shown. */
    val currency: Currency? = null,
    val isSaving: Boolean = false,
    val error: String? = null,
    val createdId: String? = null,
) {
    fun currencyOrHome(home: Currency): Currency = currency ?: home
}

class CreateGroupViewModel : ViewModel() {
    private val _state = MutableStateFlow(CreateGroupUiState())
    val state: StateFlow<CreateGroupUiState> = _state.asStateFlow()

    fun onName(v: String) = _state.update { it.copy(name = v) }
    fun onDescription(v: String) = _state.update { it.copy(description = v) }
    fun onCurrency(c: Currency) = _state.update { it.copy(currency = c) }
    fun toggle(id: String) = _state.update { it.copy(selected = if (id in it.selected) it.selected - id else it.selected + id) }

    fun loadFriends(userId: String) {
        viewModelScope.launch {
            runCatching { GroupsApi.friends(userId) }.onSuccess { f -> _state.update { it.copy(friends = f) } }
        }
    }

    fun create(creator: String?, homeCurrency: Currency) {
        val s = _state.value
        val name = s.name.trim()
        if (name.isEmpty()) { _state.update { it.copy(error = str(R.string.group_name_is_required)) }; return }
        if (creator == null) { _state.update { it.copy(error = str(R.string.you_need_to_be_signed_in)) }; return }
        _state.update { it.copy(isSaving = true, error = null) }
        viewModelScope.launch {
            try {
                val id = GroupsApi.createGroup(name, s.description.trim().ifEmpty { null }, s.currencyOrHome(homeCurrency), creator, s.selected.toList())
                _state.update { it.copy(isSaving = false, createdId = id) }
            } catch (e: Throwable) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                _state.update { it.copy(isSaving = false, error = AuthApiError.from(e).userMessage) }
            }
        }
    }
}

class JoinGroupViewModel(private val code: String) : ViewModel() {
    sealed interface State {
        data object Joining : State
        data class Joined(val groupId: String) : State
        data class Failed(val message: String) : State
    }

    private val _state = MutableStateFlow<State>(State.Joining)
    val state: StateFlow<State> = _state.asStateFlow()

    init {
        viewModelScope.launch {
            _state.value = try {
                State.Joined(GroupsApi.join(code))
            } catch (e: Throwable) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                State.Failed(AuthApiError.from(e).userMessage)
            }
        }
    }
}
