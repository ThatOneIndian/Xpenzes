package com.hoshizora.xpenzes.core

import io.github.jan.supabase.realtime.RealtimeChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.filter
import kotlinx.coroutines.flow.launchIn
import kotlinx.coroutines.flow.onEach

/**
 * Runs [action] every time this channel starts delivering events. The connection drops in the
 * background and takes several seconds to come back; what happened before that never arrives, so
 * the screen has to fetch it. [skipFirst] leaves out the join right after the screen loaded.
 */
fun RealtimeChannel.onJoined(scope: CoroutineScope, skipFirst: Boolean = false, action: () -> Unit) {
    status.joins(skipFirst).onEach { action() }.launchIn(scope)
}

internal fun Flow<RealtimeChannel.Status>.joins(skipFirst: Boolean): Flow<RealtimeChannel.Status> =
    filter { it == RealtimeChannel.Status.SUBSCRIBED }.drop(if (skipFirst) 1 else 0)
