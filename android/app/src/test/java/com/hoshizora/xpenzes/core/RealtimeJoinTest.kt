package com.hoshizora.xpenzes.core

import io.github.jan.supabase.realtime.RealtimeChannel.Status.SUBSCRIBED
import io.github.jan.supabase.realtime.RealtimeChannel.Status.SUBSCRIBING
import io.github.jan.supabase.realtime.RealtimeChannel.Status.UNSUBSCRIBED
import kotlinx.coroutines.flow.count
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Test

class RealtimeJoinTest {
    private val reconnected = flowOf(UNSUBSCRIBED, SUBSCRIBING, SUBSCRIBED, UNSUBSCRIBED, SUBSCRIBING, SUBSCRIBED)

    @Test fun everyJoinCounts() = runTest { assertEquals(2, reconnected.joins(skipFirst = false).count()) }
    @Test fun theFirstCanBeSkipped() = runTest { assertEquals(1, reconnected.joins(skipFirst = true).count()) }
}
