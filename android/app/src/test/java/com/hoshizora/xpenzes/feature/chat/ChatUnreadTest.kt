package com.hoshizora.xpenzes.feature.chat

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.currentTime
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import kotlinx.coroutines.CoroutineScope
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class ThrottledRefresherTest {
    @Test fun firstRequestRunsAtOnce() = runTest {
        val calls = mutableListOf<Long>()
        val r = ThrottledRefresher(this, 1000, { currentTime }) { calls += currentTime }
        r.request(); runCurrent()
        assertEquals(listOf(0L), calls)
    }

    @Test fun aBurstCollapsesIntoOneTrailingCall() = runTest {
        val calls = mutableListOf<Long>()
        val r = ThrottledRefresher(this, 1000, { currentTime }) { calls += currentTime }
        r.request(); runCurrent()
        repeat(20) { r.request() } // 20 realtime events within the second
        advanceTimeBy(999); runCurrent()
        assertEquals(listOf(0L), calls)
        advanceTimeBy(1); runCurrent()
        assertEquals(listOf(0L, 1000L), calls)
        advanceTimeBy(10_000); runCurrent()
        assertEquals(2, calls.size)
    }

    @Test fun neverMoreThanOneCallPerSecond() = runTest {
        val calls = mutableListOf<Long>()
        val r = ThrottledRefresher(this, 1000, { currentTime }) { calls += currentTime }
        // An event every 100 ms for 5 seconds.
        repeat(50) { r.request(); advanceTimeBy(100); runCurrent() }
        advanceTimeBy(2000); runCurrent()
        assertTrue(calls.size in 5..7)
        calls.zipWithNext().forEach { (a, b) -> assertTrue("gap ${b - a}", b - a >= 1000) }
    }

    @Test fun aRequestAfterTheIntervalRunsImmediately() = runTest {
        val calls = mutableListOf<Long>()
        val r = ThrottledRefresher(this, 1000, { currentTime }) { calls += currentTime }
        r.request(); runCurrent()
        advanceTimeBy(5000)
        r.request(); runCurrent()
        assertEquals(listOf(0L, 5000L), calls)
    }
}

@OptIn(ExperimentalCoroutinesApi::class)
class ChatUnreadViewModelTest {
    private val dispatcher = UnconfinedTestDispatcher()
    @Before fun setUp() = Dispatchers.setMain(dispatcher)
    @After fun tearDown() = Dispatchers.resetMain()

    private class Api : ChatApi by object : ChatApi {
        override suspend fun page(groupId: String, beforeId: Long?, limit: Int) = emptyList<ChatRow>()
        override suspend fun send(groupId: String, body: String) = error("unused")
        override suspend fun edit(messageId: Long, body: String) = error("unused")
        override suspend fun delete(messageId: Long) = error("unused")
        override suspend fun unread() = emptyList<GroupUnread>()
        override suspend fun markRead(groupId: String) {}
        override suspend fun setMuted(groupId: String, muted: Boolean) = muted
        override suspend fun setOpen(groupId: String, open: Boolean) {}
        override suspend fun authorName(userId: String) = AuthorName(null)
    } {
        var rows = listOf<GroupUnread>()
        var calls = 0
        var fail = false
        override suspend fun unread(): List<GroupUnread> { calls++; if (fail) error("offline"); return rows }
    }

    private class Live : ChatLive {
        var onChange: () -> Unit = {}
        var subscribedFor = mutableListOf<String>()
        var stops = 0
        override fun messages(scope: CoroutineScope, groupId: String, onMessage: (ChatMessage) -> Unit, onJoined: () -> Unit): () -> Unit = {}
        override fun unreadChanges(scope: CoroutineScope, userId: String, onChange: () -> Unit): () -> Unit {
            this.onChange = onChange; subscribedFor += userId
            return { stops++ }
        }
    }

    private val scheduler get() = dispatcher.scheduler

    @Test fun loadsOnAppearAndOnRealtimeDebounced() {
        val api = Api().apply { rows = listOf(GroupUnread("g1", 3, false, null), GroupUnread("g2", 0, true, null)) }
        val live = Live()
        val vm = ChatUnreadViewModel(api, live) { scheduler.currentTime }
        vm.start("u1")
        assertEquals(1, api.calls)
        assertEquals(3, vm.unread.value["g1"]!!.unreadCount)
        assertTrue(vm.unread.value["g2"]!!.muted)
        assertEquals(listOf("u1"), live.subscribedFor)
        repeat(10) { live.onChange() }
        assertEquals(1, api.calls) // within the second
        api.rows = listOf(GroupUnread("g1", 4, false, null))
        scheduler.advanceTimeBy(1000); scheduler.runCurrent()
        assertEquals(2, api.calls)
        assertEquals(4, vm.unread.value["g1"]!!.unreadCount)
    }

    @Test fun startingAgainDoesNotResubscribe_andAFailureKeepsTheCounts() {
        val api = Api().apply { rows = listOf(GroupUnread("g1", 2, false, null)) }
        val live = Live()
        val vm = ChatUnreadViewModel(api, live) { scheduler.currentTime }
        vm.start("u1")
        scheduler.advanceTimeBy(1500); vm.start("u1")
        assertEquals(listOf("u1"), live.subscribedFor)
        api.fail = true
        scheduler.advanceTimeBy(1500); vm.start("u1")
        assertEquals(3, api.calls)
        assertEquals(2, vm.unread.value["g1"]!!.unreadCount)
    }
}
