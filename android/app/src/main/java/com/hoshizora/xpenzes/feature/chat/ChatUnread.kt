package com.hoshizora.xpenzes.feature.chat

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

/** Monotonic milliseconds: a wall-clock change must not freeze the badges. */
val MONOTONIC_MS: () -> Long = { System.nanoTime() / 1_000_000 }

/**
 * At most one [action] per [intervalMs] (rule 11). The first request runs at once; requests that
 * arrive within the interval collapse into one trailing run when it has passed. [now] is a
 * millisecond clock (virtual time in tests).
 */
class ThrottledRefresher(
    private val scope: CoroutineScope,
    private val intervalMs: Long = 1000,
    private val now: () -> Long = MONOTONIC_MS,
    private val action: suspend () -> Unit,
) {
    private var lastRun: Long? = null
    private var scheduled = false

    fun request() {
        if (scheduled) return
        scheduled = true
        // Never longer than one interval, whatever the clock does.
        val wait = lastRun?.let { (it + intervalMs - now()).coerceIn(0, intervalMs) } ?: 0L
        scope.launch {
            if (wait > 0) delay(wait)
            // Cleared before the call so a request made while it runs schedules the next one.
            scheduled = false
            lastRun = now()
            action()
        }
    }
}

/** Unread counts and mute state of all my groups, for the Groups tab and group detail badges. */
class ChatUnreadViewModel(
    private val api: ChatApi = SupabaseChatApi,
    private val live: ChatLive = SupabaseChatLive,
    now: () -> Long = MONOTONIC_MS,
) : ViewModel() {
    private val _unread = MutableStateFlow<Map<String, GroupUnread>>(emptyMap())
    val unread: StateFlow<Map<String, GroupUnread>> = _unread.asStateFlow()

    private var started = 0L

    private val refresher = ThrottledRefresher(viewModelScope, 1000, now) {
        val mine = ++started
        try {
            val rows = api.unread().associateBy { it.groupId }
            // A slow older response must not overwrite a newer one (calls can overlap).
            if (mine == started) _unread.value = rows
        } catch (e: Throwable) {
            if (e is CancellationException) throw e // otherwise keep what is shown
        }
    }

    private var stopLive: (() -> Unit)? = null
    private var liveFor: String? = null

    /** Call on appear: refreshes the counts and makes sure the realtime channel is open for [userId]. */
    fun start(userId: String?) {
        if (userId != null && liveFor != userId) {
            stopLive?.invoke()
            if (liveFor != null) _unread.value = emptyMap() // another account: never show the old counts
            liveFor = userId
            stopLive = live.unreadChanges(viewModelScope, userId) { refresher.request() }
        }
        refresher.request()
    }

    override fun onCleared() { stopLive?.invoke() }
}
