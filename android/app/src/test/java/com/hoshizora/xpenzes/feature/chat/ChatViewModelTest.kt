package com.hoshizora.xpenzes.feature.chat

import com.hoshizora.xpenzes.feature.groups.GroupGone
import io.github.jan.supabase.postgrest.exception.PostgrestRestException
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.test.TestCoroutineScheduler
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.time.Instant

private class FakeChatApi : ChatApi {
    val server = mutableListOf<ChatMessage>()
    val names = mutableMapOf<String, String?>()
    var nextId = 1000L
    var pageError: Throwable? = null
    /** The group is gone: every chat call answers like the server does. */
    var gone: Throwable? = null
    /** ... because it was deleted, not because I left. */
    var inDeletedList = false
    override suspend fun wasGroupDeleted(groupId: String) = inDeletedList
    val pageCalls = mutableListOf<Long?>()
    val gatedPages = ArrayDeque<CompletableDeferred<Unit>>()
    /** Each send waits for the next gate (when any) and then fails with the next error (when any). */
    val sendGates = ArrayDeque<CompletableDeferred<Unit>>()
    val sendErrors = ArrayDeque<Throwable?>()
    val sendLog = mutableListOf<String>()
    var sendInFlight = 0
    var maxSendInFlight = 0
    var editError: Throwable? = null
    var deleteError: Throwable? = null
    var muteError: Throwable? = null
    var muteGate: CompletableDeferred<Unit>? = null
    var unreadRows = listOf<GroupUnread>()
    var markReads = 0
    val opens = mutableListOf<Boolean>()
    val nameFetches = mutableListOf<String>()
    val muteCalls = mutableListOf<Boolean>()

    override suspend fun page(groupId: String, beforeId: Long?, limit: Int): List<ChatRow> {
        pageCalls += beforeId
        pageError?.let { throw it }
        gone?.let { throw it }
        // The response is computed when the request is made, like a server snapshot.
        val sorted = server.sortedWith(compareByDescending<ChatMessage> { it.createdAt }.thenByDescending { it.id })
        val anchor = beforeId?.let { id -> server.first { it.id == id } }
        val rows = sorted.filter { anchor == null || it.createdAt < anchor.createdAt || (it.createdAt == anchor.createdAt && it.id < anchor.id) }
            .take(limit).map { ChatRow(it, AuthorName(names[it.authorId], missing = it.authorId !in names)) }
        if (beforeId != null) gatedPages.removeFirstOrNull()?.await()
        return rows
    }

    override suspend fun send(groupId: String, body: String): ChatMessage {
        sendLog += body
        sendInFlight++; maxSendInFlight = maxOf(maxSendInFlight, sendInFlight)
        try {
            sendGates.removeFirstOrNull()?.await()
            sendErrors.removeFirstOrNull()?.let { throw it }
            gone?.let { throw it }
        } finally { sendInFlight-- }
        val m = ChatMessage(nextId++, groupId, "me", body, Instant.EPOCH.plusSeconds(10_000 + nextId), null, null)
        server += m
        return m
    }

    override suspend fun edit(messageId: Long, body: String): ChatMessage {
        editError?.let { throw it }
        val old = server.first { it.id == messageId }
        return old.copy(body = body, editedAt = old.createdAt.plusSeconds(1)).also { n -> server[server.indexOf(old)] = n }
    }

    override suspend fun delete(messageId: Long): ChatMessage {
        deleteError?.let { throw it }
        val old = server.first { it.id == messageId }
        return old.copy(body = "", deletedAt = old.createdAt.plusSeconds(2)).also { n -> server[server.indexOf(old)] = n }
    }

    override suspend fun unread(): List<GroupUnread> = unreadRows
    override suspend fun markRead(groupId: String) { markReads++; gone?.let { throw it } }
    override suspend fun setMuted(groupId: String, muted: Boolean): Boolean {
        muteCalls += muted
        muteGate?.await()
        muteError?.let { throw it }
        return muted
    }
    override suspend fun setOpen(groupId: String, open: Boolean) { opens += open; gone?.let { throw it } }
    override suspend fun authorName(userId: String): AuthorName {
        nameFetches += userId
        return AuthorName(names[userId], missing = userId !in names)
    }
}

private class FakeChatLive : ChatLive {
    var onMessage: (ChatMessage) -> Unit = {}
    var onJoined: () -> Unit = {}
    var onEnded: () -> Unit = {}
    var stopped = false
    override fun messages(scope: CoroutineScope, groupId: String, onMessage: (ChatMessage) -> Unit, onJoined: () -> Unit): () -> Unit {
        this.onMessage = onMessage; this.onJoined = onJoined
        return { stopped = true }
    }
    override fun membershipEnded(scope: CoroutineScope, groupId: String, userId: String, onEnded: () -> Unit): () -> Unit {
        this.onEnded = onEnded
        return {}
    }
    override fun unreadChanges(scope: CoroutineScope, userId: String, onChange: () -> Unit): () -> Unit = {}
}

@OptIn(ExperimentalCoroutinesApi::class)
class ChatViewModelTest {
    private val scheduler = TestCoroutineScheduler()
    private val dispatcher = UnconfinedTestDispatcher(scheduler)
    @Before fun setUp() = Dispatchers.setMain(dispatcher)
    @After fun tearDown() = Dispatchers.resetMain()

    private val api = FakeChatApi()
    private val live = FakeChatLive()
    private val online = MutableSharedFlow<Boolean>(replay = 1)
    private var ids = 0
    private fun vm() = ChatViewModel(
        "g", "me", api, live, online, bestEffort = CoroutineScope(dispatcher), heartbeatMs = 30_000, newLocalId = { "local${++ids}" },
    )

    private fun seed(n: Int, author: String = "bob") { for (i in 1..n) api.server += msg(i.toLong(), author) }
    private fun failure(code: String? = null): Throwable = if (code == null) RuntimeException("offline") else mockk<PostgrestRestException> { every { this@mockk.code } returns code; every { message } returns "x"; every { error } returns "x" }

    // The group is gone (rule 20)

    private fun noAccess() = mockk<PostgrestRestException> {
        every { code } returns "42501"; every { error } returns "You can only use chats of your groups"; every { message } returns "x"
    }

    @Test fun deletingTheGroupClosesTheChat() {
        seed(1)
        val vm = vm()
        vm.onResume(); vm.onText("half typed")
        api.inDeletedList = true
        live.onEnded()
        assertEquals(GroupGone.Deleted, vm.state.value.closed)
        assertEquals("", vm.state.value.text)
        vm.onText("more"); vm.submit()
        assertTrue(api.sendLog.isEmpty())
        val beats = api.opens.size
        scheduler.advanceTimeBy(60_000); scheduler.runCurrent()
        assertEquals(beats, api.opens.size) // the heartbeat stopped
    }

    @Test fun aSendIntoAGoneGroupClosesTheChat() {
        val vm = vm()
        api.gone = noAccess()
        vm.onText("hello?"); vm.submit()
        assertEquals(GroupGone.NoAccess, vm.state.value.closed)
        assertTrue(vm.state.value.pending.isEmpty())
    }

    @Test fun aMissedDeletionIsNamedToo() {
        val vm = vm()
        api.gone = noAccess(); api.inDeletedList = true
        vm.onText("hello?"); vm.submit()
        assertEquals(GroupGone.Deleted, vm.state.value.closed)
    }

    @Test fun beingRemovedIsNotCalledADeletion() {
        val vm = vm()
        live.onEnded()
        assertEquals(GroupGone.NoAccess, vm.state.value.closed)
    }

    @Test fun theHeartbeatNoticesAMissedDeletion() {
        val vm = vm()
        vm.onResume()
        api.gone = noAccess()
        assertNull(vm.state.value.closed)
        scheduler.advanceTimeBy(30_001); scheduler.runCurrent()
        assertEquals(GroupGone.NoAccess, vm.state.value.closed)
        val beats = api.opens.size
        scheduler.advanceTimeBy(60_000); scheduler.runCurrent()
        assertEquals(beats, api.opens.size)
    }

    @Test fun openingTheChatOfAGoneGroupSaysSoInsteadOfOfferingRetry() {
        api.gone = noAccess()
        val vm = vm()
        assertEquals(GroupGone.NoAccess, vm.state.value.closed)
        assertFalse(vm.state.value.phase == ChatUiState.Phase.Error)
    }

    @Test fun otherErrorsDoNotCloseTheChat() {
        assertFalse(ChatErrors.isNoAccess("42501", "permission denied for function get_group_messages"))
        assertFalse(ChatErrors.isNoAccess("GC429", "You're sending messages too fast"))
        assertTrue(ChatErrors.isNoAccess("42501", "You can only post in your groups"))
    }

    // Back from the background (rule 8)

    @Test fun returningToTheChatShowsWhatWasMissed() {
        seed(3)
        val vm = vm()
        vm.onResume(); vm.onText("half typed"); vm.onPause()
        api.server += msg(4, "bob")
        api.server[0] = api.server[0].copy(body = "", deletedAt = Instant.EPOCH.plusSeconds(9))
        vm.onResume()
        assertEquals(listOf(1L, 2L, 3L, 4L), vm.state.value.messages.map { it.id })
        assertTrue(vm.state.value.messages.first().isDeleted)
        assertEquals("half typed", vm.state.value.text)
        vm.onPause()
    }

    @Test fun aMessageSentWhileReconnectingShowsOnceReconnected() {
        seed(1)
        val vm = vm()
        vm.onResume(); vm.onPause(); vm.onResume()
        api.server += msg(2, "bob") // after the catch-up on return, before the connection is back
        val reads = api.markReads
        live.onJoined()
        assertEquals(listOf(1L, 2L), vm.state.value.messages.map { it.id })
        assertEquals(reads + 1, api.markReads)
        vm.onPause()
    }

    @Test fun returningAfterMoreThanAPageLeavesNoHole() {
        seed(3)
        val vm = vm()
        vm.onResume(); vm.onPause()
        for (i in 4..80) api.server += msg(i.toLong(), "bob")
        vm.onResume()
        assertEquals((31L..80L).toList(), vm.state.value.messages.map { it.id })
        assertTrue(vm.state.value.hasMore)
        vm.onPause()
    }

    // Paging

    @Test fun firstPageIsShownOldestFirstAndMarkedRead() {
        api.names["bob"] = "Bob Lee"; seed(3)
        val vm = vm()
        assertEquals(ChatUiState.Phase.Loaded, vm.state.value.phase)
        assertEquals(listOf(1L, 2L, 3L), vm.state.value.messages.map { it.id })
        assertEquals("Bob", vm.state.value.names["bob"]!!.firstName())
        assertFalse(vm.state.value.hasMore) // a page shorter than 50
        assertEquals(1, api.markReads)
        assertEquals(listOf<Long?>(null), api.pageCalls)
    }

    @Test fun emptyChatIsLoadedWithNoMessages() {
        val vm = vm()
        assertEquals(ChatUiState.Phase.Loaded, vm.state.value.phase)
        assertTrue(vm.state.value.messages.isEmpty())
    }

    @Test fun firstPageFailureThenRetry() {
        api.pageError = failure()
        val vm = vm()
        assertEquals(ChatUiState.Phase.Error, vm.state.value.phase)
        assertEquals(0, api.markReads)
        api.pageError = null; seed(2)
        vm.load()
        assertEquals(ChatUiState.Phase.Loaded, vm.state.value.phase)
        assertEquals(2, vm.state.value.messages.size)
    }

    @Test fun olderPagesPrependUntilAShortPage() {
        seed(120)
        val vm = vm()
        assertEquals((71L..120L).toList(), vm.state.value.messages.map { it.id })
        assertTrue(vm.state.value.hasMore)
        vm.loadOlder()
        assertEquals((21L..120L).toList(), vm.state.value.messages.map { it.id })
        assertTrue(vm.state.value.hasMore) // exactly 50 came back
        vm.loadOlder()
        assertEquals((1L..120L).toList(), vm.state.value.messages.map { it.id })
        assertFalse(vm.state.value.hasMore) // 20 < 50
        vm.loadOlder() // no more: no call
        assertEquals(listOf<Long?>(null, 71L, 21L), api.pageCalls)
        assertFalse(vm.state.value.loadingOlder)
    }

    @Test fun olderPageFailureShowsTryAgainAndRetrySucceeds() {
        seed(60)
        val vm = vm()
        api.pageError = failure()
        vm.loadOlder()
        assertTrue(vm.state.value.olderFailed); assertFalse(vm.state.value.loadingOlder)
        vm.loadOlder() // not retried automatically
        assertEquals(2, api.pageCalls.size)
        api.pageError = null
        vm.retryOlder()
        assertFalse(vm.state.value.olderFailed)
        assertEquals((1L..60L).toList(), vm.state.value.messages.map { it.id })
    }

    @Test fun realtimeInsertWhileAnOlderPageIsLoadingIsNotLost() {
        seed(60)
        val vm = vm()
        val gate = CompletableDeferred<Unit>().also { api.gatedPages += it }
        vm.loadOlder()
        assertTrue(vm.state.value.loadingOlder)
        // A new message and an edit of a shown one arrive while the request is in flight.
        live.onMessage(msg(500, "bob", Instant.EPOCH.plusSeconds(500)))
        live.onMessage(msg(60, "bob", body = "edited", edited = true))
        gate.complete(Unit)
        val ids = vm.state.value.messages.map { it.id }
        assertEquals((1L..60L).toList() + 500L, ids)
        assertEquals("edited", vm.state.value.messages.first { it.id == 60L }.body)
        assertEquals(1L, ids.first()); assertEquals(500L, ids.last())
        assertFalse(vm.state.value.loadingOlder)
    }

    // Send, pending, retry

    @Test fun sendShowsPendingThenTheServerRow() {
        val vm = vm()
        val gate = CompletableDeferred<Unit>().also { api.sendGates += it }
        vm.onText("  Hi all \n")
        vm.submit()
        assertEquals("", vm.state.value.text)
        assertEquals(listOf(PendingMessage("local1", "Hi all", PendingStatus.Sending)), vm.state.value.pending)
        assertTrue(vm.state.value.messages.isEmpty())
        gate.complete(Unit)
        assertTrue(vm.state.value.pending.isEmpty())
        assertEquals(listOf("Hi all"), vm.state.value.messages.map { it.body })
        assertEquals(listOf("Hi all"), api.sendLog)
    }

    @Test fun realtimeEchoBeforeTheSendResultDoesNotDuplicate() {
        val vm = vm()
        val gate = CompletableDeferred<Unit>().also { api.sendGates += it }
        vm.onText("Hi"); vm.submit()
        val echo = ChatMessage(1000, "g", "me", "Hi", Instant.EPOCH.plusSeconds(11_001), null, null)
        live.onMessage(echo) // the echo wins the race
        gate.complete(Unit)
        assertEquals(1, vm.state.value.messages.count { it.body == "Hi" })
        assertTrue(vm.state.value.pending.isEmpty())
    }

    @Test fun failedSendKeepsARowAndTapRetries() {
        val vm = vm()
        api.sendErrors += failure()
        vm.onText("Hello"); vm.submit()
        assertEquals(PendingStatus.Failed, vm.state.value.pending.single().status)
        vm.retry("local1")
        assertTrue(vm.state.value.pending.isEmpty())
        assertEquals(listOf("Hello", "Hello"), api.sendLog)
        assertEquals(1, vm.state.value.messages.size)
        vm.retry("local1") // gone: nothing happens
        assertEquals(2, api.sendLog.size)
    }

    @Test fun invalidTextIsNeverSent() {
        val vm = vm()
        vm.onText("  \u3000\u200B"); vm.submit()
        vm.onText("a".repeat(2001)); vm.submit()
        assertTrue(api.sendLog.isEmpty())
        assertTrue(vm.state.value.tooLong); assertFalse(vm.state.value.canSend)
        vm.onText("a".repeat(2000)); assertTrue(vm.state.value.canSend)
    }

    @Test fun rateLimitMarksFailedShowsTheMessageAndNeverAutoRetries() {
        val vm = vm()
        online.tryEmit(true)
        api.sendErrors += failure("GC429")
        vm.onText("21st"); vm.submit()
        val p = vm.state.value.pending.single()
        assertEquals(PendingStatus.Failed, p.status); assertFalse(p.autoRetry)
        assertEquals(ComposerError.RateLimit, vm.state.value.composerError)
        online.tryEmit(false); online.tryEmit(true) // network comes back
        assertEquals(1, api.sendLog.size)
        assertEquals(PendingStatus.Failed, vm.state.value.pending.single().status)
        // Typing clears the message; a manual tap still retries.
        vm.onText("x"); assertNull(vm.state.value.composerError)
        vm.retry("local1")
        assertTrue(vm.state.value.pending.isEmpty())
    }

    // specs/chat-safety.md rules 2 and 14

    @Test fun offensiveTextGoesBackIntoTheComposer() {
        val vm = vm()
        api.sendErrors += failure("OC422")
        vm.onText("bad words"); vm.submit()
        assertTrue(vm.state.value.pending.isEmpty())
        assertEquals("bad words", vm.state.value.text)
        assertEquals(ComposerError.Offensive, vm.state.value.composerError)
    }

    @Test fun refusedMessageNeverReplacesANewDraftOrRetriesByItself() {
        val vm = vm()
        online.tryEmit(true)
        val gate = CompletableDeferred<Unit>()
        api.sendGates += gate
        api.sendErrors += failure("BL403")
        vm.onText("first"); vm.submit()
        vm.onText("second")
        gate.complete(Unit)
        assertEquals("second", vm.state.value.text)
        val p = vm.state.value.pending.single()
        assertEquals("first", p.body); assertEquals(PendingStatus.Failed, p.status); assertFalse(p.autoRetry)
        assertEquals(ComposerError.NoContact, vm.state.value.composerError)
        online.tryEmit(false); online.tryEmit(true)
        assertEquals(1, api.sendLog.size)
    }

    @Test fun offensiveEditKeepsTheTextAndSaysWhy() {
        seed(1)
        api.server += msg(2, "me")
        val vm = vm()
        vm.startEdit(vm.state.value.messages.last())
        api.editError = failure("OC422")
        vm.onText("bad words"); vm.submit()
        assertEquals("bad words", vm.state.value.text)
        assertEquals(ComposerError.Offensive, vm.state.value.composerError)
    }

    @Test fun blockedPeoplesMessagesAreHidden() {
        api.server += msg(1, "bob"); api.server += msg(2, "me"); api.server += msg(3, "ana")
        val state = vm().state.value
        assertEquals(listOf(2L, 3L), state.without(setOf("bob")).messages.map { it.id })
        assertEquals(state, state.without(setOf("someone")))
    }

    @Test fun otherServerErrorsAreNotTheRateLimit() {
        val vm = vm()
        api.sendErrors += failure("42501")
        vm.onText("x"); vm.submit()
        assertTrue(vm.state.value.pending.single().autoRetry)
        assertNull(vm.state.value.composerError)
    }

    @Test fun offlineBannerFollowsConnectivity() {
        val vm = vm()
        online.tryEmit(true); assertFalse(vm.state.value.offline)
        online.tryEmit(false); assertTrue(vm.state.value.offline)
        online.tryEmit(true); assertFalse(vm.state.value.offline)
    }

    @Test fun failedMessagesAreRetriedOnceInOrderWhenTheNetworkReturns() {
        val vm = vm()
        online.tryEmit(false)
        api.sendErrors += listOf(failure(), failure(), failure())
        vm.onText("one"); vm.submit(); vm.onText("two"); vm.submit(); vm.onText("three"); vm.submit()
        assertEquals(listOf(PendingStatus.Failed, PendingStatus.Failed, PendingStatus.Failed), vm.state.value.pending.map { it.status })
        // Back online: "two" fails again, the others go through. Sends are sequential.
        api.sendErrors += listOf(null, failure(), null)
        api.sendLog.clear()
        online.tryEmit(true)
        assertEquals(listOf("one", "two", "three"), api.sendLog)
        assertEquals(1, api.maxSendInFlight)
        assertEquals(listOf("two"), vm.state.value.pending.map { it.body })
        assertEquals(PendingStatus.Failed, vm.state.value.pending.single().status)
        assertEquals(listOf("one", "three"), vm.state.value.messages.map { it.body })
        // No retry loop: nothing more is sent until the network changes again.
        scheduler.advanceTimeBy(120_000)
        assertEquals(3, api.sendLog.size)
        online.tryEmit(true) // same state again
        assertEquals(3, api.sendLog.size)
        online.tryEmit(false); online.tryEmit(true)
        assertEquals(3, api.sendLog.size) // once only: now it takes a tap
        vm.retry(vm.state.value.pending.single().localId)
        assertEquals(listOf("one", "two", "three", "two"), api.sendLog)
        assertTrue(vm.state.value.pending.isEmpty())
    }

    @Test fun messageStaysSendingWhileTheAutoRetryIsInFlight() {
        val vm = vm()
        online.tryEmit(false)
        api.sendErrors += failure()
        vm.onText("a"); vm.submit()
        val gate = CompletableDeferred<Unit>().also { api.sendGates += it }
        online.tryEmit(true)
        assertEquals(PendingStatus.Sending, vm.state.value.pending.single().status)
        vm.retry("local1") // a tap during the retry does nothing
        assertEquals(2, api.sendLog.size)
        gate.complete(Unit)
        assertTrue(vm.state.value.pending.isEmpty())
    }

    @Test fun messagesGoOutOneAtATimeInOrder() {
        val vm = vm()
        val gate = CompletableDeferred<Unit>().also { api.sendGates += it }
        vm.onText("one"); vm.submit(); vm.onText("two"); vm.submit()
        assertEquals(listOf("one"), api.sendLog)
        gate.complete(Unit)
        assertEquals(listOf("one", "two"), api.sendLog)
        assertEquals(1, api.maxSendInFlight)
    }

    // Live

    @Test fun anOldEditDuringTheFirstLoadDoesntSkipHistory() {
        val page = (120L downTo 71L).map { msg(it, "bob") }
        val merged = ChatMerge.firstPage(listOf(msg(5, "bob", edited = true), msg(90, "bob", body = "new", edited = true)), page)
        assertEquals((71L..120L).toList(), merged.map { it.id })
        assertEquals("new", merged.first { it.id == 90L }.body)
    }

    @Test fun changesToMessagesNotLoadedYetDontSkipHistory() {
        seed(120)
        val vm = vm()
        live.onMessage(msg(5, "bob", body = "edited", edited = true))
        live.onMessage(msg(6, "bob", deleted = true))
        live.onMessage(msg(7, "bob"))
        assertEquals((71L..120L).toList(), vm.state.value.messages.map { it.id })
        vm.loadOlder()
        assertEquals((21L..120L).toList(), vm.state.value.messages.map { it.id })
    }

    @Test fun liveMessagesAppearAndAUnknownAuthorNameIsFetchedOnce() {
        api.names["zoe"] = "Zoe Park"
        val vm = vm()
        live.onMessage(msg(1, "zoe")); live.onMessage(msg(2, "zoe"))
        assertEquals(listOf(1L, 2L), vm.state.value.messages.map { it.id })
        assertEquals(listOf("zoe"), api.nameFetches)
        assertEquals("Zoe", vm.state.value.names["zoe"]!!.firstName())
    }

    @Test fun knownAuthorsAreNotFetched() {
        api.names["bob"] = "Bob"; seed(1)
        val vm = vm()
        live.onMessage(msg(2, "bob"))
        assertTrue(api.nameFetches.isEmpty())
        assertEquals(2, vm.state.value.messages.size)
    }

    @Test fun liveSoftDeleteReplacesTheRowAndEndsAnEdit() {
        api.server += msg(1, "me"); val vm = vm()
        vm.startEdit(vm.state.value.messages.single())
        assertEquals("m1", vm.state.value.text)
        live.onMessage(msg(1, "me", deleted = true))
        assertTrue(vm.state.value.messages.single().isDeleted)
        assertNull(vm.state.value.editing); assertEquals("", vm.state.value.text)
    }

    @Test fun incomingMessageMarksReadOnlyWhileVisible() {
        val vm = vm()
        val base = api.markReads
        live.onMessage(msg(1, "bob"))
        assertEquals(base, api.markReads) // not visible
        vm.onResume()
        val afterResume = api.markReads
        live.onMessage(msg(2, "bob")); assertEquals(afterResume + 1, api.markReads)
        live.onMessage(msg(3, "me")); assertEquals(afterResume + 1, api.markReads) // own
        live.onMessage(msg(2, "bob", body = "edit", edited = true)); assertEquals(afterResume + 1, api.markReads) // not new
        live.onMessage(msg(4, "bob", deleted = true)); assertEquals(afterResume + 1, api.markReads) // deleted
    }

    // Edit and delete

    @Test fun editSavesAndMarksEdited_unchangedTextDoesNothing() {
        api.server += msg(1, "me", body = "old"); api.names["me"] = "Me"
        val vm = vm()
        vm.startEdit(vm.state.value.messages.single())
        assertEquals("old", vm.state.value.text)
        vm.onText("  old "); vm.submit() // unchanged after trimming
        assertNull(vm.state.value.composerError)
        assertTrue(api.server.none { it.editedAt != null }) // nothing was sent
        assertTrue(vm.state.value.editing != null)
        vm.onText("new"); vm.submit()
        assertNull(vm.state.value.editing); assertEquals("", vm.state.value.text)
        val m = vm.state.value.messages.single()
        assertEquals("new", m.body); assertTrue(m.editedAt != null)
    }

    @Test fun editFailureShowsCouldntUpdate() {
        api.server += msg(1, "me")
        val vm = vm()
        vm.startEdit(vm.state.value.messages.single())
        api.editError = failure(); vm.onText("x"); vm.submit()
        assertEquals(ComposerError.CouldntUpdate, vm.state.value.composerError)
        assertEquals("x", vm.state.value.text); assertTrue(vm.state.value.editing != null)
        vm.cancelEdit(); assertNull(vm.state.value.editing); assertEquals("", vm.state.value.text)
    }

    @Test fun onlyOwnLiveMessagesCanBeEditedOrDeleted() {
        api.server += msg(1, "bob"); api.server += msg(2, "me", deleted = true)
        val vm = vm()
        vm.startEdit(vm.state.value.messages[0]); vm.startEdit(vm.state.value.messages[1])
        assertNull(vm.state.value.editing)
        vm.delete(vm.state.value.messages[0]); vm.delete(vm.state.value.messages[1])
        assertFalse(vm.state.value.messages[0].isDeleted)
    }

    @Test fun deleteIsSoftAndFailureShowsCouldntDelete() {
        api.server += msg(1, "me")
        val vm = vm()
        api.deleteError = failure(); vm.delete(vm.state.value.messages.single())
        assertEquals(ComposerError.CouldntDelete, vm.state.value.composerError)
        assertFalse(vm.state.value.messages.single().isDeleted)
        api.deleteError = null; vm.delete(vm.state.value.messages.single())
        val m = vm.state.value.messages.single()
        assertTrue(m.isDeleted); assertEquals("", m.body)
    }

    // Mute

    @Test fun muteStartsFromTheServerValue() {
        api.unreadRows = listOf(GroupUnread("other", 0, false, null), GroupUnread("g", 3, true, null))
        assertTrue(vm().state.value.muted)
    }

    @Test fun muteIsOptimisticAndRevertsSilently() {
        val vm = vm()
        val gate = CompletableDeferred<Unit>().also { api.muteGate = it }
        vm.toggleMute()
        assertTrue(vm.state.value.muted) // before the server answered
        gate.complete(Unit)
        assertTrue(vm.state.value.muted)
        api.muteError = failure()
        vm.toggleMute()
        assertTrue(vm.state.value.muted) // reverted to the previous value
        assertNull(vm.state.value.composerError)
        assertEquals(listOf(true, false), api.muteCalls)
    }

    // Presence

    @Test fun presenceHeartbeatEvery30SecondsAndClosedOnPause() {
        val vm = vm()
        vm.onResume()
        assertEquals(listOf(true), api.opens)
        scheduler.advanceTimeBy(30_000); scheduler.runCurrent()
        assertEquals(listOf(true, true), api.opens)
        scheduler.advanceTimeBy(60_000); scheduler.runCurrent()
        assertEquals(4, api.opens.size)
        vm.onPause()
        assertEquals(false, api.opens.last())
        val n = api.opens.size
        scheduler.advanceTimeBy(120_000); scheduler.runCurrent()
        assertEquals(n, api.opens.size) // heartbeat stopped
        vm.onPause() // idempotent
        assertEquals(n, api.opens.size)
    }

    @Test fun returningToTheForegroundMarksRead() {
        seed(1)
        val vm = vm()
        vm.onResume(); val first = api.markReads
        vm.onPause(); vm.onResume()
        assertEquals(first + 1, api.markReads)
    }

    @Test fun presenceErrorsAreIgnored() {
        val vm = vm()
        vm.onResume()
        vm.onPause()
        assertEquals(ChatUiState.Phase.Loaded, vm.state.value.phase)
    }

    @Test fun clearingTheViewModelStopsTheRealtimeChannel() {
        val vm = vm()
        assertFalse(live.stopped)
        val m = ChatViewModel::class.java.getDeclaredMethod("onCleared").also { it.isAccessible = true }
        m.invoke(vm)
        assertTrue(live.stopped)
    }
}
