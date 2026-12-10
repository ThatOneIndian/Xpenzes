package com.hoshizora.xpenzes.feature.paylinks

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import java.util.concurrent.atomic.AtomicInteger

data class PayOptionsUiState(
    val phase: Phase = Phase.Loading,
    val methods: List<PayMethod> = emptyList(),
    /** Rule 16: a pay button was tapped during this visit of the sheet. */
    val opened: Boolean = false,
) {
    enum class Phase { Loading, Loaded, Error }
}

/**
 * Another person's methods for one visit of the Settle Up sheet or the profile card (rule 8): loaded
 * when the sheet opens, never cached (a new visit gets a new instance).
 */
class PayOptionsViewModel(private val target: String, private val api: PayMethodsApi = SupabasePayMethodsApi) : ViewModel() {
    private val _state = MutableStateFlow(PayOptionsUiState())
    val state: StateFlow<PayOptionsUiState> = _state.asStateFlow()

    /** Only the newest load may write the screen: an older, slower answer (or failure) is dropped. */
    private val generation = AtomicInteger(0)
    private var loadJob: Job? = null

    init { load() }

    fun load() {
        _state.update { it.copy(phase = PayOptionsUiState.Phase.Loading) }
        val mine = generation.incrementAndGet()
        loadJob?.cancel()
        loadJob = viewModelScope.launch {
            try {
                val list = api.loadFor(target)
                if (mine != generation.get()) return@launch
                _state.update { it.copy(phase = PayOptionsUiState.Phase.Loaded, methods = list) }
            } catch (e: Throwable) {
                if (e is CancellationException) throw e
                if (mine != generation.get()) return@launch
                _state.update { it.copy(phase = PayOptionsUiState.Phase.Error) }
            }
        }
    }

    /** Called when a pay button opens a link: shows the "Paid {1}?" prompt until the sheet closes. */
    fun markOpened() = _state.update { it.copy(opened = true) }
}
