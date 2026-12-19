package com.hoshizora.xpenzes.feature.activity

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class ActivityUiState(
    val phase: Phase = Phase.Loading,
    val entries: List<ActivityEntry> = emptyList(),
    /** The last page came back full: "Load more" is shown. */
    val hasMore: Boolean = false,
    val loadingMore: Boolean = false,
    /** "Load more" failed: the list stays, the error shows under it. */
    val moreFailed: Boolean = false,
    val refreshing: Boolean = false,
) {
    enum class Phase { Loading, Loaded, Error }
}

/** The Activity sheet of one group (specs/activity-log.md). */
class ActivityViewModel(
    private val groupId: String,
    private val api: ActivityApi = SupabaseActivityApi,
) : ViewModel() {
    private val _state = MutableStateFlow(ActivityUiState())
    val state: StateFlow<ActivityUiState> = _state.asStateFlow()

    init { load() }

    /** First page: open, retry and pull to refresh. A refresh that fails keeps what is shown. */
    fun load() {
        val loaded = _state.value.phase == ActivityUiState.Phase.Loaded
        _state.update { if (loaded) it.copy(refreshing = true) else it.copy(phase = ActivityUiState.Phase.Loading) }
        viewModelScope.launch {
            try {
                val page = api.load(groupId, null)
                _state.update {
                    it.copy(phase = ActivityUiState.Phase.Loaded, entries = page, hasMore = page.size >= ActivityLogic.PAGE_SIZE,
                        moreFailed = false, refreshing = false)
                }
            } catch (e: Throwable) {
                if (e is CancellationException) throw e
                _state.update {
                    if (it.phase == ActivityUiState.Phase.Loaded) it.copy(refreshing = false)
                    else it.copy(phase = ActivityUiState.Phase.Error, refreshing = false)
                }
            }
        }
    }

    fun loadMore() {
        val s = _state.value
        val last = s.entries.lastOrNull() ?: return
        if (s.phase != ActivityUiState.Phase.Loaded || s.loadingMore) return
        _state.update { it.copy(loadingMore = true) }
        viewModelScope.launch {
            try {
                val page = api.load(groupId, last.id)
                _state.update {
                    it.copy(entries = ActivityLogic.merge(it.entries, page), hasMore = page.size >= ActivityLogic.PAGE_SIZE,
                        loadingMore = false, moreFailed = false)
                }
            } catch (e: Throwable) {
                if (e is CancellationException) throw e
                _state.update { it.copy(loadingMore = false, moreFailed = true) }
            }
        }
    }
}
