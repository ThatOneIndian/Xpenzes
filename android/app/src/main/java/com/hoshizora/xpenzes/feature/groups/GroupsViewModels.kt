package com.hoshizora.xpenzes.feature.groups

import com.hoshizora.xpenzes.core.SavedScreens
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.ui.components.SavedState
import kotlinx.serialization.Serializable
import kotlinx.serialization.Transient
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

/** Everything the Groups list loads, and what is saved for the next start (specs/saved-data.md). */
@Serializable
data class GroupsData(
    val groups: List<GroupSummary> = emptyList(),
    val debts: List<PairDebt> = emptyList(),
    /** archive-group.md. null: couldn't be read (rule 9). */
    val archivedIds: Set<String>? = null,
    /** deleted-groups.md rule 8. null: couldn't be read. Not saved: the days left would be old. */
    @Transient val deleted: List<DeletedGroup>? = null,
)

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
    /** Set while this is what an earlier run saved; null once fresh data arrived. */
    val saved: SavedState? = null,
) {
    sealed interface Phase {
        data object Loading : Phase
        data object Loaded : Phase
        data class Failed(val message: String) : Phase
    }

    val sections: GroupArchive.Sections get() = GroupArchive.sections(groups, pins, archivedIds)
}

/** [initialUser]'s saved list shows from the first frame. */
class GroupsViewModel(
    app: Application,
    initialUser: String? = null,
    private val fetch: suspend (String) -> GroupsData = ::loadGroups,
    private val savedScreens: SavedScreens = SavedScreens.shared,
) : AndroidViewModel(app) {
    private val _state = MutableStateFlow(GroupsUiState())
    val state: StateFlow<GroupsUiState> = _state.asStateFlow()

    init {
        initialUser?.let { user ->
            savedScreens.read(SCREEN, user, GroupsData.serializer())?.let { saved ->
                val data = saved.data
                _state.value = GroupsUiState(GroupsUiState.Phase.Loaded, data.groups, data.debts, GroupPins(app, user).ids,
                    archivedIds = data.archivedIds.orEmpty(), saved = SavedState(saved.savedAt))
            }
        }
    }

    fun load(userId: String, pullToRefresh: Boolean = false) {
        _state.update { it.copy(pins = GroupPins(getApplication(), userId).ids, refreshing = pullToRefresh, saved = it.saved?.copy(failed = false)) }
        viewModelScope.launch {
            try {
                com.hoshizora.xpenzes.feature.groupdetail.ExpenseDeleteQueue.shared.flush() // undo-delete.md rule 5: balances without it
                val ticket = savedScreens.ticket
                val data = fetch(userId)
                _state.update {
                    // archive-group.md rule 9, deleted-groups.md rule 8: if it can't be read, keep what we last knew.
                    it.copy(phase = GroupsUiState.Phase.Loaded, groups = data.groups, debts = data.debts,
                        archivedIds = data.archivedIds ?: it.archivedIds, deleted = data.deleted ?: it.deleted,
                        refreshing = false, saved = null)
                }
                savedScreens.save(SCREEN, userId, GroupsData.serializer(), data.copy(archivedIds = _state.value.archivedIds), ticket)
            } catch (e: Throwable) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                _state.update {
                    if (it.phase == GroupsUiState.Phase.Loaded) it.copy(refreshing = false, saved = it.saved?.copy(failed = true))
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

    private companion object { const val SCREEN = "groups" }
}

private suspend fun loadGroups(userId: String): GroupsData = coroutineScope {
    val groups = async { GroupsApi.myGroups(userId) }
    val debts = async { BalancesApi.pairDebts() }
    // Best effort (archive-group.md rule 9, deleted-groups.md rule 8).
    val archived = async { runCatching { GroupArchiveApi.archivedIds() }.getOrNull() }
    val deleted = async { runCatching { DeletedGroupsApi.list() }.getOrNull() }
    GroupsData(groups.await(), debts.await(), archived.await(), deleted.await())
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
