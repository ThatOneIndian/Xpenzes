package com.hoshizora.xpenzes.feature.groupdetail

import android.app.Application
import androidx.core.content.edit
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.hoshizora.xpenzes.core.AppScope
import com.hoshizora.xpenzes.core.Backend
import com.hoshizora.xpenzes.core.onJoined
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.feature.auth.AuthApiError
import com.hoshizora.xpenzes.feature.groups.DeletedGroupsApi
import com.hoshizora.xpenzes.feature.groups.FriendProfile
import com.hoshizora.xpenzes.feature.groups.GroupArchiveApi
import com.hoshizora.xpenzes.feature.groups.GroupGone
import com.hoshizora.xpenzes.feature.groups.GroupPins
import com.hoshizora.xpenzes.feature.groups.goneReason
import io.github.jan.supabase.realtime.PostgresAction
import io.github.jan.supabase.realtime.RealtimeChannel
import io.github.jan.supabase.realtime.channel
import io.github.jan.supabase.realtime.postgresChangeFlow
import io.github.jan.supabase.realtime.realtime
import io.github.jan.supabase.postgrest.query.filter.FilterOperator
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.launchIn
import kotlinx.coroutines.flow.onEach
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str

data class GroupDetailUiState(
    val phase: Phase = Phase.Loading,
    /** As loaded; [data] is what the screen shows. */
    val loaded: GroupDetailData? = null,
    /** specs/undo-delete.md */
    val deletes: ExpenseDeleteQueue.State = ExpenseDeleteQueue.State(),
    val query: String = "",
    val categoryFilter: String? = null,
    val actionError: String? = null,
    /** My friendships/requests, for the member chips' friend buttons. */
    val friendLinks: List<FriendLink> = emptyList(),
    /** False until friendships first load, so the controls stay hidden. */
    val friendLinksLoaded: Boolean = false,
    /** leave-group.md: set when leaving isn't allowed (the "You can't leave yet" dialog). */
    val leaveBlocker: LeaveGroupLogic.Blocker? = null,
    val leaving: Boolean = false,
    /** archive-group.md: null until it has been read; the button stays hidden (rule 9). */
    val archived: Boolean? = null,
    val savingArchived: Boolean = false,
    /** Rule 9: set once the group is deleted or I'm out of it; the screen then shows only a notice. */
    val closed: GroupGone? = null,
) {
    sealed interface Phase {
        data object Loading : Phase
        data object Loaded : Phase
        data class Failed(val message: String) : Phase
    }

    /** Without expenses whose delete is waiting or done (specs/undo-delete.md). */
    val data: GroupDetailData? = loaded?.hiding(deletes.hidden)

    val visibleExpenses: List<GroupExpense>
        get() = GroupDetailLogic.filter(data?.expenses.orEmpty(), data?.people.orEmpty(), query, categoryFilter)
}

class GroupDetailViewModel(
    app: Application,
    private val groupId: String,
    private val deletes: ExpenseDeleteQueue = ExpenseDeleteQueue.shared,
) : AndroidViewModel(app) {
    private val _state = MutableStateFlow(GroupDetailUiState())
    val state: StateFlow<GroupDetailUiState> = _state.asStateFlow()

    private var channel: RealtimeChannel? = null
    private var refreshJob: Job? = null
    /** I'm deleting or leaving it from here, which goes back to Groups without the notice. */
    private var goingOnPurpose = false

    init {
        viewModelScope.launch { deletes.state.collect { d -> _state.update { it.copy(deletes = d) } } }
        load()
        startLive()
    }

    fun load() {
        if (_state.value.closed != null) return
        loadArchived()
        viewModelScope.launch { reload() }
    }

    private suspend fun reload() {
        try {
            val data = GroupDetailApi.load(groupId)
            _state.update { it.copy(phase = GroupDetailUiState.Phase.Loaded, loaded = data) }
            // undo-delete.md rule 8: already gone on the server.
            val waiting = deletes.state.value.waiting
            if (waiting?.groupId == groupId && data.expenses.none { it.id == waiting.expenseId }) deletes.dropWaiting()
        } catch (e: Throwable) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            val reason = goneReason(e) { DeletedGroupsApi.list().any { it.id.equals(groupId, ignoreCase = true) } }
            if (reason != null) { close(reason); return }
            _state.update {
                if (it.phase == GroupDetailUiState.Phase.Loaded) it
                else it.copy(phase = GroupDetailUiState.Phase.Failed(AuthApiError.from(e).userMessage))
            }
        }
    }

    /** Rule 9. */
    private fun close(reason: GroupGone) {
        if (goingOnPurpose) return
        if (deletes.state.value.waiting?.groupId == groupId) deletes.dropWaiting() // nothing left to delete it from
        _state.update { it.copy(closed = reason, actionError = null, leaveBlocker = null) }
    }

    fun onQuery(v: String) = _state.update { it.copy(query = v) }
    fun toggleCategory(id: String) = _state.update { it.copy(categoryFilter = if (it.categoryFilter == id) null else id) }
    fun clearError() = _state.update { it.copy(actionError = null) }
    fun showError(message: String) = _state.update { it.copy(actionError = message) }

    // Live updates (rule 6): batched, since an expense and its splits change together.

    private fun refreshSoon() {
        refreshJob?.cancel()
        refreshJob = viewModelScope.launch { delay(400); load() }
    }

    private fun startLive() {
        // A name per ViewModel: supabase-kt hands back an existing channel with the same name, and a
        // second detail screen for this group (e.g. reopened from its invite link) then crashed with
        // "You cannot call postgresChangeFlow after joining the channel".
        val ch = Backend.client.channel("group-$groupId-${java.util.UUID.randomUUID()}")
        ch.postgresChangeFlow<PostgresAction>(schema = "public") {
            table = "expenses"
            filter("group_id", FilterOperator.EQ, groupId)
        }.onEach { refreshSoon() }.launchIn(viewModelScope)
        // Deletes can't be filtered by group; check whether the row was one of ours.
        ch.postgresChangeFlow<PostgresAction.Delete>(schema = "public") { table = "expenses" }
            .onEach { action ->
                val id = action.oldRecord["id"]?.jsonPrimitive?.longOrNull
                if (id != null && _state.value.loaded?.expenses?.any { it.id == id } == true) refreshSoon()
            }.launchIn(viewModelScope)
        // Comment counts on the expense rows (expense-comments.md): any event for this group, plus
        // the unfiltered delete (under RLS the old record carries only the id, so just refresh).
        ch.postgresChangeFlow<PostgresAction>(schema = "public") {
            table = "expense_comments"
            filter("group_id", FilterOperator.EQ, groupId)
        }.onEach { if (it !is PostgresAction.Delete) refreshSoon() }.launchIn(viewModelScope)
        ch.postgresChangeFlow<PostgresAction.Delete>(schema = "public") { table = "expense_comments" }
            .onEach { if (shouldRefreshForCommentDelete(_state.value.data?.expenses.orEmpty())) refreshSoon() }.launchIn(viewModelScope)
        ch.postgresChangeFlow<PostgresAction>(schema = "public") {
            table = "group_members"
            filter("group_id", FilterOperator.EQ, groupId)
        }.onEach { refreshSoon() }.launchIn(viewModelScope)
        // Only the deleted row's id arrives, and it can't be filtered: someone left, or the group is gone.
        ch.postgresChangeFlow<PostgresAction.Delete>(schema = "public") { table = "group_members" }
            .onEach { action ->
                val id = action.oldRecord["id"]?.jsonPrimitive?.longOrNull
                if (id != null && _state.value.loaded?.members?.any { it.rowId == id } == true) refreshSoon()
            }.launchIn(viewModelScope)
        ch.onJoined(viewModelScope, skipFirst = true) { refreshSoon() }
        channel = ch
        viewModelScope.launch { runCatching { ch.subscribe() } }
    }

    override fun onCleared() {
        finishDeletes()
        val ch = channel ?: return
        // viewModelScope is already cancelled here; unsubscribe on the client's own scope.
        AppScope.launch { runCatching { Backend.client.realtime.removeChannel(ch) } }
    }

    // Actions

    private fun perform(after: () -> Unit = { load() }, block: suspend () -> Unit) {
        viewModelScope.launch {
            try {
                block()
                after()
            } catch (e: Throwable) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                _state.update { it.copy(actionError = AuthApiError.from(e).userMessage) }
            }
        }
    }

    /** Hides it now; the delete runs when the undo time is over (specs/undo-delete.md). */
    fun deleteExpense(expense: GroupExpense, windowMillis: Long) =
        deletes.hold(ExpenseDeleteQueue.Waiting(expense.id, groupId, expense.isSettlement), windowMillis) { error ->
            if (error != null) showError(AuthApiError.from(error).userMessage)
            reload()
        }

    fun undoDelete() = deletes.undo()

    /** undo-delete.md rule 5: the screen or the app is going away. */
    fun finishDeletes() {
        if (deletes.state.value.waiting?.groupId == groupId) deletes.runWaiting()
    }

    fun removeMember(member: GroupMember) = perform { GroupDetailApi.removeMember(member.rowId) }

    fun loadFriendLinks(me: String?) {
        if (me == null) return
        viewModelScope.launch {
            runCatching { GroupDetailApi.friendLinks(me) }.onSuccess { links -> _state.update { it.copy(friendLinks = links, friendLinksLoaded = true) } }
        }
    }

    /** Rule 5: send a friend request to another member (friends.md rule 2). */
    fun sendFriendRequest(member: GroupMember, me: String?) {
        if (me == null) return
        perform(after = { loadFriendLinks(me) }) { com.hoshizora.xpenzes.feature.friends.FriendsApi.sendRequest(member.userId, me) }
    }

    /** Rule 5: accept their pending request (friends.md rule 3). */
    fun acceptFriendRequest(requestId: Long, member: GroupMember, me: String?) {
        if (me == null) return
        val request = com.hoshizora.xpenzes.feature.notifications.NotificationsApi.FriendRequest(requestId, member.userId, member.fullName, null)
        perform(after = { loadFriendLinks(me) }) { com.hoshizora.xpenzes.feature.notifications.NotificationsApi.acceptFriend(request, me) }
    }
    fun invite(friend: FriendProfile, onDone: () -> Unit) = perform(after = onDone) { GroupDetailApi.invite(friend.id, groupId) }

    fun resetInvite() = perform {
        val code = GroupDetailApi.resetInvite(groupId)
        _state.update { s -> s.copy(loaded = s.loaded?.copy(info = s.loaded.info.copy(inviteCode = code))) }
    }

    /** Rule 4: name can't be empty. */
    fun update(name: String, description: String, defaultCurrency: Currency?, onDone: () -> Unit) {
        val n = name.trim()
        if (n.isEmpty()) { showError(str(R.string.group_name_cannot_be_empty)); return }
        val d = description.trim().ifEmpty { null }
        perform(after = onDone) {
            GroupDetailApi.update(groupId, n, d, defaultCurrency)
            _state.update { s -> s.copy(loaded = s.loaded?.copy(info = s.loaded.info.copy(name = n, description = d))) }
        }
    }

    /** Rule 3. Its pin and draft stay on the phone for a restore (deleted-groups.md rule 4). */
    fun deleteGroup(onDeleted: () -> Unit) = perform(after = onDeleted) {
        deletes.flush()
        goingOnPurpose = true
        try {
            GroupDetailApi.deleteGroup(groupId)
        } catch (e: Throwable) {
            goingOnPurpose = false
            throw e
        }
    }

    private fun forgetGroupLocally(userId: String?) {
        userId?.let { val pins = GroupPins(getApplication(), it); if (groupId in pins.ids) pins.toggle(groupId) }
        getApplication<Application>().getSharedPreferences("xpenzes_drafts", 0).edit { remove("@expense_draft_$groupId") }
    }

    // Archive (specs/archive-group.md)

    private fun loadArchived() {
        viewModelScope.launch {
            val ids = runCatching { GroupArchiveApi.archivedIds() }.getOrNull() ?: return@launch
            // A save in flight has the final say.
            _state.update { if (it.savingArchived) it else it.copy(archived = groupId in ids) }
        }
    }

    /** Rule 3: calls [onSaved] once saved. */
    fun setArchived(archived: Boolean, onSaved: () -> Unit = {}) {
        if (_state.value.savingArchived) return
        _state.update { it.copy(savingArchived = true) }
        viewModelScope.launch {
            try {
                if (archived) GroupArchiveApi.archive(groupId) else GroupArchiveApi.unarchive(groupId)
                _state.update { it.copy(archived = archived) }
                onSaved()
            } catch (e: Throwable) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                _state.update { it.copy(actionError = AuthApiError.from(e).userMessage) }
            } finally {
                _state.update { it.copy(savingArchived = false) }
            }
        }
    }

    // Leave (specs/leave-group.md)

    /** Rule 2 on what's loaded; the server checks again. */
    fun leaveCheck(me: String?): LeaveGroupLogic.Check? {
        val data = _state.value.data ?: return null
        return LeaveGroupLogic.check(me ?: return null, data)
    }

    fun showLeaveBlocker(blocker: LeaveGroupLogic.Blocker?) = _state.update { it.copy(leaveBlocker = blocker) }

    /** Rule 5: calls onLeft after leaving (the screen goes back to Groups). */
    fun leave(userId: String?, onLeft: () -> Unit) {
        if (_state.value.leaving) return
        _state.update { it.copy(leaving = true) }
        viewModelScope.launch {
            try {
                deletes.flush()
                goingOnPurpose = true
                when (val outcome = GroupDetailApi.leave(groupId)) {
                    LeaveGroupLogic.Outcome.Left -> { forgetGroupLocally(userId); onLeft(); return@launch }
                    is LeaveGroupLogic.Outcome.Blocked -> _state.update { it.copy(leaveBlocker = outcome.blocker) }
                    LeaveGroupLogic.Outcome.NotAllowed -> showError(str(R.string.you_cant_leave_this_group))
                }
                goingOnPurpose = false
                load()
            } catch (e: Throwable) {
                goingOnPurpose = false
                if (e is kotlinx.coroutines.CancellationException) throw e
                _state.update { it.copy(actionError = AuthApiError.from(e).userMessage) }
            } finally {
                _state.update { it.copy(leaving = false) }
            }
        }
    }
}

/**
 * An unfiltered `expense_comments` DELETE event (not RLS-filtered, so it fires for every comment
 * anywhere) can only change a visible count when some loaded expense has comments.
 */
internal fun shouldRefreshForCommentDelete(expenses: List<GroupExpense>): Boolean = expenses.any { it.commentCount > 0 }
