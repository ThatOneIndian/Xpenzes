package com.hoshizora.xpenzes.feature.groupdetail

import androidx.activity.compose.LocalActivity
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalAccessibilityManager
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str
import com.hoshizora.xpenzes.ui.theme.Radii
import com.hoshizora.xpenzes.ui.theme.XpenzesColors
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.launch

/**
 * specs/undo-delete.md: deletes wait here until the undo time is over, then run. App-wide, so Home
 * and Groups can finish a waiting delete before they load balances, and a delete outlives its
 * screen. Call it on the main thread.
 */
class ExpenseDeleteQueue(
    private val scope: CoroutineScope,
    /** Whether the server still has the expense; asked only after a failed delete. */
    private val exists: suspend (Long) -> Boolean,
    private val delete: suspend (Long) -> Unit,
) {
    data class Waiting(val expenseId: Long, val groupId: String, val isSettlement: Boolean)

    data class State(
        /** The delete that can still be undone (one at a time). */
        val waiting: Waiting? = null,
        /**
         * Expenses to leave out of the group: waiting, being deleted, or deleted. Ids are never
         * reused, so deleted ones stay here and a slow, older load can't bring them back.
         */
        val hidden: Set<Long> = emptySet(),
        /** Deletes being sent (or whose group is reloading): expense id to group id. */
        val running: Map<Long, String> = emptyMap(),
    ) {
        /** True while a group's balances still include an expense that is going away. */
        fun isBusy(groupId: String): Boolean = waiting?.groupId == groupId || groupId in running.values
    }

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()

    private var timer: Job? = null
    private var onFinished: suspend (Throwable?) -> Unit = {}
    private val jobs = mutableMapOf<Long, Job>()

    /**
     * Hides the expense and starts the undo time. [onFinished] gets null once it's deleted, or the
     * error (the expense is visible again by then).
     */
    fun hold(item: Waiting, windowMillis: Long, onFinished: suspend (Throwable?) -> Unit) {
        runWaiting() // rule 5: one delete waits at a time
        _state.update { it.copy(waiting = item, hidden = it.hidden + item.expenseId) }
        this.onFinished = onFinished
        timer = scope.launch { delay(windowMillis); runWaiting() }
    }

    /** Rule 3. */
    fun undo() {
        val item = _state.value.waiting ?: return
        _state.update { it.copy(hidden = it.hidden - item.expenseId) }
        clearWaiting()
    }

    /** Rule 8: someone else deleted it meanwhile, so there's nothing to send. */
    fun dropWaiting() = clearWaiting()

    /** Rule 5: runs the waiting delete now, without waiting for the result. */
    fun runWaiting() {
        val item = _state.value.waiting ?: return
        val finished = onFinished
        _state.update { it.copy(running = it.running + (item.expenseId to item.groupId)) }
        clearWaiting()
        // Lazy, so the job is in the map before it can finish.
        val job = scope.launch(start = CoroutineStart.LAZY) {
            try {
                // Rule 8: someone else's delete can win the race; the server then refuses ours with a
                // permission error, but the expense is gone, which is what was asked for.
                val error = runCatching { delete(item.expenseId) }.exceptionOrNull()
                    ?.takeUnless { runCatching { exists(item.expenseId) }.getOrNull() == false }
                if (error != null) _state.update { it.copy(hidden = it.hidden - item.expenseId) }
                finished(error)
            } finally {
                _state.update { it.copy(running = it.running - item.expenseId) }
                jobs.remove(item.expenseId)
            }
        }
        jobs[item.expenseId] = job
        job.start()
    }

    /** Rule 5: runs the waiting delete now and returns when no delete is running. */
    suspend fun flush() {
        runWaiting()
        jobs.values.toList().joinAll()
    }

    private fun clearWaiting() {
        timer?.cancel()
        timer = null
        onFinished = {}
        _state.update { it.copy(waiting = null) }
    }

    companion object {
        const val WINDOW_MILLIS = 5_000L

        val shared: ExpenseDeleteQueue by lazy {
            ExpenseDeleteQueue(
                CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate),
                exists = GroupDetailApi::expenseExists, delete = GroupDetailApi::deleteExpense,
            )
        }
    }
}

/** Without these expenses and their shares. */
fun GroupDetailData.hiding(ids: Set<Long>): GroupDetailData =
    if (expenses.none { it.id in ids }) this
    else copy(expenses = expenses.filter { it.id !in ids }, shares = shares.filter { it.expenseId !in ids })

/** Rule 1: 5 seconds, or longer when the person's accessibility settings ask for it. */
@Composable
fun undoWindowMillis(): Long = LocalAccessibilityManager.current?.calculateRecommendedTimeoutMillis(
    ExpenseDeleteQueue.WINDOW_MILLIS, containsIcons = false, containsText = true, containsControls = true,
) ?: ExpenseDeleteQueue.WINDOW_MILLIS

/** Rule 5: leaving the screen or the app runs a waiting delete now; rotating doesn't. */
@Composable
fun FinishDeletesOnStop(finish: () -> Unit) {
    val activity = LocalActivity.current
    LifecycleEventEffect(Lifecycle.Event.ON_STOP) {
        if (activity?.isChangingConfigurations != true) finish()
    }
}

/** The bar above "Add expense" while a delete can be undone. */
@Composable
fun UndoDeleteBar(waiting: ExpenseDeleteQueue.Waiting, onUndo: () -> Unit, modifier: Modifier = Modifier) {
    val shape = RoundedCornerShape(Radii.md)
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = modifier.fillMaxWidth().background(XpenzesColors.surface, shape).border(1.dp, XpenzesColors.border, shape)
            .padding(start = 16.dp, end = 4.dp, top = 4.dp, bottom = 4.dp).testTag("undo_delete_bar"),
    ) {
        Text(
            str(if (waiting.isSettlement) R.string.payment_deleted else R.string.expense_deleted), color = XpenzesColors.text,
            modifier = Modifier.weight(1f).semantics { liveRegion = LiveRegionMode.Polite },
        )
        TextButton(onClick = onUndo, modifier = Modifier.testTag("undo_delete_button")) {
            Text(str(R.string.undo), color = XpenzesColors.accent, fontWeight = FontWeight.SemiBold)
        }
    }
}
