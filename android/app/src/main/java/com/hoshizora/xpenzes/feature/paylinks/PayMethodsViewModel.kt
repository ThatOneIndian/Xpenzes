package com.hoshizora.xpenzes.feature.paylinks

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

data class PayEditorState(
    /** Null when adding; the kind being edited otherwise (fixed, not pickable). */
    val editing: PayKind?,
    /** When adding: the kinds not used yet. */
    val availableKinds: List<PayKind>,
    val kind: PayKind,
    val handle: String = "",
    val error: HandleError? = null,
    val saving: Boolean = false,
)

data class PayMethodsUiState(
    val phase: Phase = Phase.Loading,
    val methods: List<PayMethod> = emptyList(),
    val editor: PayEditorState? = null,
    val confirmDelete: PayKind? = null,
    /** The generic failure alert (rule 6 / 20). */
    val failure: String? = null,
) {
    enum class Phase { Loading, Loaded, Error }

    /** Rule: hidden once all three kinds exist. */
    val canAdd: Boolean get() = methods.size < PayKind.entries.size
}

/** Settings -> Account -> How to pay me (specs/pay-links.md). */
class PayMethodsViewModel(private val api: PayMethodsApi = SupabasePayMethodsApi) : ViewModel() {
    private val _state = MutableStateFlow(PayMethodsUiState())
    val state: StateFlow<PayMethodsUiState> = _state.asStateFlow()

    /** A move's writes are in flight: further moves wait (they would build on a list that may be reverted). */
    private val moving = AtomicBoolean(false)

    /** Only the newest load may write the screen: an older, slower answer (or failure) is dropped. */
    private val loadGeneration = AtomicInteger(0)
    private var loadJob: Job? = null

    /** A reload answered while a move was in flight; it would have reverted the optimistic order, so it is redone after the move. */
    @Volatile private var reloadAfterMove = false

    init { load() }

    /** Spinner / error state; "Try again" uses this too. */
    fun load() {
        _state.update { it.copy(phase = PayMethodsUiState.Phase.Loading) }
        fetch(initial = true)
    }

    private fun fetch(initial: Boolean) {
        val generation = loadGeneration.incrementAndGet()
        loadJob?.cancel()
        loadJob = viewModelScope.launch {
            try {
                val list = api.loadMine()
                if (generation != loadGeneration.get()) return@launch
                if (moving.get()) { reloadAfterMove = true; return@launch }
                _state.update { it.copy(phase = PayMethodsUiState.Phase.Loaded, methods = list) }
            } catch (e: Throwable) {
                if (e is CancellationException) throw e
                if (generation != loadGeneration.get()) return@launch
                // A quiet reload after a failed write keeps what is on screen; but never leave the spinner up forever.
                _state.update { if (initial || it.phase == PayMethodsUiState.Phase.Loading) it.copy(phase = PayMethodsUiState.Phase.Error) else it }
            }
        }
    }

    // --- editor ---

    fun openAdd() {
        val s = _state.value
        val free = PayKind.entries.filter { k -> s.methods.none { it.kind == k } }
        if (free.isEmpty()) return
        _state.update { it.copy(editor = PayEditorState(editing = null, availableKinds = free, kind = free.first())) }
    }

    fun openEdit(kind: PayKind) {
        val current = _state.value.methods.firstOrNull { it.kind == kind } ?: return
        _state.update { it.copy(editor = PayEditorState(editing = kind, availableKinds = emptyList(), kind = kind, handle = current.handle)) }
    }

    fun selectKind(kind: PayKind) = updateEditor { if (editing == null && kind in availableKinds) copy(kind = kind, error = null) else this }

    /** The error clears when the text changes. */
    fun setHandle(text: String) = updateEditor { copy(handle = text, error = null) }

    fun cancelEditor() = _state.update { it.copy(editor = null) }

    private fun updateEditor(f: PayEditorState.() -> PayEditorState) = _state.update { s -> s.copy(editor = s.editor?.f()) }

    fun save() {
        val s = _state.value
        val e = s.editor ?: return
        if (e.saving) return
        val handle = when (val check = PayLinksLogic.check(e.kind, e.handle)) {
            is HandleCheck.Invalid -> { updateEditor { copy(error = check.error) }; return }
            is HandleCheck.Valid -> check.normalized
        }
        // Claim the save atomically: a double tap (or two threads) inserts once.
        while (true) {
            val cur = _state.value
            val ed = cur.editor ?: return
            if (ed.saving) return
            if (_state.compareAndSet(cur, cur.copy(editor = ed.copy(saving = true)))) break
        }
        viewModelScope.launch {
            try {
                if (e.editing == null) api.insert(e.kind, handle, nextSortOrder(s.methods)) else api.updateHandle(e.kind, handle)
                closeSavingEditor()
                fetch(initial = false)
            } catch (t: Throwable) {
                if (t is CancellationException) throw t
                // Rule 6: a duplicate kind (23505) or anything else: the generic alert, and reload.
                closeSavingEditor()
                _state.update { it.copy(failure = str(R.string.something_went_wrong_please_try_again)) }
                fetch(initial = false)
            }
        }
    }

    /** Closes the editor this save belongs to; an editor the user opened afterwards (not saving) stays. */
    private fun closeSavingEditor() = _state.update { if (it.editor?.saving == true) it.copy(editor = null) else it }

    // --- remove ---

    fun askDelete(kind: PayKind) = _state.update { it.copy(confirmDelete = kind) }
    fun cancelDelete() = _state.update { it.copy(confirmDelete = null) }

    fun confirmDelete() {
        val kind = _state.value.confirmDelete ?: return
        _state.update { it.copy(confirmDelete = null) }
        viewModelScope.launch {
            try {
                api.delete(kind)
            } catch (t: Throwable) {
                if (t is CancellationException) throw t
                _state.update { it.copy(failure = str(R.string.something_went_wrong_please_try_again)) }
            }
            fetch(initial = false)
        }
    }

    // --- order (rule 5) ---

    /** Swaps [kind] with its neighbour; optimistic, writes only the rows whose `sort_order` changed, reverted on failure. */
    fun move(kind: PayKind, up: Boolean) {
        if (!moving.compareAndSet(false, true)) return
        val before = _state.value.methods
        val i = before.indexOfFirst { it.kind == kind }
        val j = if (up) i - 1 else i + 1
        if (i < 0 || j !in before.indices) { moving.set(false); return }
        val swapped = before.toMutableList().also { it[i] = before[j]; it[j] = before[i] }
        val writes = PayLinksLogic.reorderWrites(before, swapped)
        val after = swapped.mapIndexed { n, m -> m.copy(sortOrder = n) }
        _state.update { it.copy(methods = after) }
        viewModelScope.launch {
            try {
                writes.forEach { api.updateSortOrder(it.kind, it.sortOrder) }
            } catch (t: Throwable) {
                if (t is CancellationException) throw t
                _state.update { it.copy(methods = before, failure = str(R.string.something_went_wrong_please_try_again)) }
                reloadAfterMove = false
                moving.set(false) // the reload below must be allowed to replace the reverted list
                fetch(initial = false)
            } finally {
                moving.set(false)
                if (reloadAfterMove) { reloadAfterMove = false; fetch(initial = false) }
            }
        }
    }

    fun dismissFailure() = _state.update { it.copy(failure = null) }
}

/** Rule 5: a new method goes after the highest `sort_order` (0 when none); a removal leaves a gap, so the count could collide. */
internal fun nextSortOrder(methods: List<PayMethod>): Int = (methods.maxOfOrNull { it.sortOrder } ?: -1) + 1
