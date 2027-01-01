package com.hoshizora.xpenzes.feature.chat

import com.hoshizora.xpenzes.core.text.UserText
import io.github.jan.supabase.postgrest.exception.PostgrestRestException
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestCoroutineScheduler
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.ZonedDateTime

// QA: adversarial tests for group chat (specs/group-chat.md). Separate fakes so they can gate and delay every call.

private class AdvApi : ChatApi {
    val server = mutableListOf<ChatMessage>()
    val names = mutableMapOf<String, String?>()
    var nextId = 1000L
    val pageCalls = mutableListOf<Long?>()
    val firstPageGates = ArrayDeque<CompletableDeferred<Unit>>()
    val olderGates = ArrayDeque<CompletableDeferred<Unit>>()
    var olderOverride: List<ChatMessage>? = null
    val sendGates = ArrayDeque<CompletableDeferred<Unit>>()
    val sendErrors = ArrayDeque<Throwable?>()
    val sendLog = mutableListOf<String>()
    var sendInFlight = 0
    var maxSendInFlight = 0
    val editGates = ArrayDeque<CompletableDeferred<Unit>>()
    val deleteGates = ArrayDeque<CompletableDeferred<Unit>>()
    var deleteCalls = 0
    val muteGates = ArrayDeque<CompletableDeferred<Unit>>()
    val muteErrors = ArrayDeque<Throwable?>()
    val muteCalls = mutableListOf<Boolean>()
    val unreadGates = ArrayDeque<CompletableDeferred<Unit>>()
    var unreadRows = listOf<GroupUnread>()
    var unreadCalls = 0
    var markReads = 0
    val opens = mutableListOf<Boolean>()
    /** Virtual-time latency added to send (0 = none). */
    var sendLatency = 0L
    var muteLatencies = ArrayDeque<Long>()

    override suspend fun page(groupId: String, beforeId: Long?, limit: Int): List<ChatRow> {
        pageCalls += beforeId
        val sorted = server.sortedWith(compareByDescending<ChatMessage> { it.createdAt }.thenByDescending { it.id })
        val anchor = beforeId?.let { id -> server.first { it.id == id } }
        var rows = sorted.filter { anchor == null || it.createdAt < anchor.createdAt || (it.createdAt == anchor.createdAt && it.id < anchor.id) }
            .take(limit)
        if (beforeId != null) olderOverride?.let { rows = it }
        val out = rows.map { ChatRow(it, AuthorName(names[it.authorId], missing = it.authorId !in names)) }
        if (beforeId == null) firstPageGates.removeFirstOrNull()?.await() else olderGates.removeFirstOrNull()?.await()
        return out
    }

    override suspend fun send(groupId: String, body: String): ChatMessage {
        sendLog += body
        sendInFlight++; maxSendInFlight = maxOf(maxSendInFlight, sendInFlight)
        try {
            if (sendLatency > 0) delay(sendLatency)
            sendGates.removeFirstOrNull()?.await()
            sendErrors.removeFirstOrNull()?.let { throw it }
        } finally { sendInFlight-- }
        val m = ChatMessage(nextId, groupId, "me", body, Instant.EPOCH.plusSeconds(10_000 + nextId), null, null)
        nextId++
        server += m
        return m
    }

    override suspend fun edit(messageId: Long, body: String): ChatMessage {
        editGates.removeFirstOrNull()?.await()
        val old = server.first { it.id == messageId }
        return old.copy(body = body, editedAt = old.createdAt.plusSeconds(1)).also { n -> server[server.indexOf(old)] = n }
    }

    override suspend fun delete(messageId: Long): ChatMessage {
        deleteCalls++
        deleteGates.removeFirstOrNull()?.await()
        val old = server.first { it.id == messageId }
        return old.copy(body = "", deletedAt = old.createdAt.plusSeconds(2)).also { n -> server[server.indexOf(old)] = n }
    }

    override suspend fun unread(): List<GroupUnread> {
        unreadCalls++
        val rows = unreadRows // snapshot when the request is made
        unreadGates.removeFirstOrNull()?.await()
        return rows
    }

    override suspend fun markRead(groupId: String) { markReads++ }

    override suspend fun setMuted(groupId: String, muted: Boolean): Boolean {
        muteCalls += muted
        muteLatencies.removeFirstOrNull()?.let { delay(it) }
        muteGates.removeFirstOrNull()?.await()
        muteErrors.removeFirstOrNull()?.let { throw it }
        return muted
    }

    override suspend fun setOpen(groupId: String, open: Boolean) { opens += open }
    override suspend fun authorName(userId: String) = AuthorName(names[userId], missing = userId !in names)
}

private class AdvLive : ChatLive {
    var onMessage: (ChatMessage) -> Unit = {}
    var onUnread: () -> Unit = {}
    val unreadSubscriptions = mutableListOf<String>()
    var unreadStops = 0
    override fun messages(scope: CoroutineScope, groupId: String, onMessage: (ChatMessage) -> Unit, onJoined: () -> Unit): () -> Unit {
        this.onMessage = onMessage
        return {}
    }
    override fun unreadChanges(scope: CoroutineScope, userId: String, onChange: () -> Unit): () -> Unit {
        unreadSubscriptions += userId; onUnread = onChange
        return { unreadStops++ }
    }
}

private fun pgError(code: String): Throwable = mockk<PostgrestRestException> { every { this@mockk.code } returns code; every { message } returns "x"; every { error } returns "x" }
private fun offlineError(): Throwable = RuntimeException("offline")

// Pure logic

class ChatAdversarialLogicTest {
    private val ny = ZoneId.of("America/New_York")
    private val tokyo = ZoneId.of("Asia/Tokyo")

    @Test fun aStaleUpdateNeverResurrectsADeletedMessage() {
        val deleted = msg(5, "me", deleted = true)
        val stale = msg(5, "me", body = "hello") // an edit's realtime UPDATE that arrives after the delete response
        val list = ChatMerge.upsert(listOf(deleted), stale)
        assertTrue(list.single().isDeleted)
        assertEquals("", list.single().body)
    }

    @Test fun deleteStillReplacesALiveOrEditedRow() {
        assertTrue(ChatMerge.upsert(listOf(msg(5, "me")), msg(5, "me", deleted = true)).single().isDeleted)
        assertTrue(ChatMerge.upsert(listOf(msg(5, "me", edited = true)), msg(5, "me", deleted = true)).single().isDeleted)
    }

    @Test fun anOlderEditNeverReplacesANewerOne() {
        val at = Instant.EPOCH.plusSeconds(100)
        val v1 = ChatMessage(5, "g", "me", "v1", at, at.plusSeconds(1), null)
        val v2 = ChatMessage(5, "g", "me", "v2", at, at.plusSeconds(2), null)
        val original = ChatMessage(5, "g", "me", "orig", at, null, null)
        assertEquals("v2", ChatMerge.upsert(listOf(v2), v1).single().body)
        assertEquals("v2", ChatMerge.upsert(listOf(v2), original).single().body)
        assertEquals("v2", ChatMerge.upsert(listOf(v1), v2).single().body)
        assertEquals("v1", ChatMerge.upsert(listOf(original), v1).single().body)
        // The same version again (echo of my own save) is harmless.
        assertEquals("v2", ChatMerge.upsert(listOf(v2), v2).single().body)
    }

    @Test fun upsertOfAnUnknownIdBeforeItsInsertKeepsOrder() {
        val list = ChatMerge.upsert(listOf(msg(1), msg(3)), msg(2, edited = true))
        assertEquals(listOf(1L, 2L, 3L), list.map { it.id })
        assertTrue(list[1].editedAt != null)
    }

    @Test fun pageMergeWithDuplicatesAcrossPagesAndAnEmptyPage() {
        val first = ChatMerge.mergePage(emptyList(), (60 downTo 11).map { msg(it.toLong()) })
        assertEquals(50, first.size)
        val withOverlap = ChatMerge.mergePage(first, (30 downTo 5).map { msg(it.toLong(), body = "SERVER-$it") })
        assertEquals((5L..60L).toList(), withOverlap.map { it.id })
        assertEquals("m11", withOverlap.first { it.id == 11L }.body) // the row already shown wins
        assertEquals(withOverlap, ChatMerge.mergePage(withOverlap, emptyList()))
    }

    @Test fun sameCreatedAtOrdersById() {
        val t = Instant.EPOCH.plusSeconds(5)
        val merged = ChatMerge.mergePage(listOf(msg(7, at = t)), listOf(msg(9, at = t), msg(8, at = t)))
        assertEquals(listOf(7L, 8L, 9L), merged.map { it.id })
    }

    @Test fun separatorAtLocalMidnightBoundary() {
        val before = ZonedDateTime.of(2026, 12, 7, 23, 59, 59, 999_999_999, tokyo).toInstant()
        val after = ZonedDateTime.of(2026, 12, 8, 0, 0, 0, 0, tokyo).toInstant()
        val keys = ChatDisplay.build(listOf(msg(1, at = before), msg(2, at = after)), emptyList(), "me", tokyo).map { it.key }
        assertEquals(listOf("d_2026-12-07", "m_1", "d_2026-12-08", "m_2"), keys)
    }

    @Test fun springForwardDay() {
        // 2026-03-08 02:00 -> 03:00 in New York: the day has 23 hours but is still one calendar day.
        val a = ZonedDateTime.of(2026, 3, 7, 23, 30, 0, 0, ny).toInstant()
        val b = ZonedDateTime.of(2026, 3, 8, 0, 30, 0, 0, ny).toInstant()
        val c = ZonedDateTime.of(2026, 3, 8, 3, 30, 0, 0, ny).toInstant() // wall time after the gap
        val d = ZonedDateTime.of(2026, 3, 8, 23, 59, 0, 0, ny).toInstant()
        val e = ZonedDateTime.of(2026, 3, 9, 0, 0, 0, 0, ny).toInstant()
        val keys = ChatDisplay.build(listOf(msg(1, at = a), msg(2, at = b), msg(3, at = c), msg(4, at = d), msg(5, at = e)), emptyList(), "me", ny).map { it.key }
        assertEquals(listOf("d_2026-03-07", "m_1", "d_2026-03-08", "m_2", "m_3", "m_4", "d_2026-03-09", "m_5"), keys)
    }

    @Test fun fallBackDayHasOneSeparatorEvenThoughOneHourRepeats() {
        // 2026-11-01 01:30 happens twice in New York (EDT, then EST).
        val first = ZonedDateTime.of(2026, 11, 1, 1, 30, 0, 0, ny).withEarlierOffsetAtOverlap().toInstant()
        val second = ZonedDateTime.of(2026, 11, 1, 1, 30, 0, 0, ny).withLaterOffsetAtOverlap().toInstant()
        assertTrue(second > first)
        val keys = ChatDisplay.build(listOf(msg(1, at = first), msg(2, at = second)), emptyList(), "me", ny).map { it.key }
        assertEquals(listOf("d_2026-11-01", "m_1", "m_2"), keys)
        // 24h after midnight is not the next day in a 25 hour day.
        val lateNight = ZonedDateTime.of(2026, 11, 1, 23, 30, 0, 0, ny).toInstant()
        val next = ZonedDateTime.of(2026, 11, 2, 0, 5, 0, 0, ny).toInstant()
        val k2 = ChatDisplay.build(listOf(msg(1, at = lateNight), msg(2, at = next)), emptyList(), "me", ny).map { it.key }
        assertEquals(listOf("d_2026-11-01", "m_1", "d_2026-11-02", "m_2"), k2)
    }

    @Test fun emptyListsBuildNothing() {
        assertTrue(ChatDisplay.build(emptyList(), emptyList(), null).isEmpty())
        // Pending alone (first message in an empty chat) is just the local row.
        val p = PendingMessage("l1", "hi", PendingStatus.Sending)
        assertEquals(listOf("l_l1"), ChatDisplay.build(emptyList(), listOf(p), "me").map { it.key })
    }

    @Test fun nameShownForOtherEvenWhenMeIsNull() {
        val items = ChatDisplay.build(listOf(msg(1, "bob")), emptyList(), null, tokyo)
        assertTrue((items[1] as ChatItem.Message).showName)
        assertFalse((items[1] as ChatItem.Message).mine)
    }

    @Test fun dayLabelsAroundMonthAndYearBoundaries() {
        val today = LocalDate.of(2027, 1, 1)
        assertEquals("Yesterday", ChatDisplay.dayLabel(LocalDate.of(2026, 12, 31), today))
        assertEquals("Today", ChatDisplay.dayLabel(today, today))
        // A message from the "future" (clock skew) is just a date, never "Today".
        assertFalse(ChatDisplay.dayLabel(today.plusDays(1), today) == "Today")
    }

    @Test fun trimSetIsExactNotThePlatformDefault() {
        // U+001C..U+001F are NOT in the set (Kotlin String.trim() would strip them).
        assertEquals("\u001Chi\u001F", (ChatValidation.validate("\u001Chi\u001F") as UserText.Result.Valid).body)
        // Zero-width and NEL are.
        assertEquals("hi", (ChatValidation.validate("\u0085​⁠﻿ hi  　 ") as UserText.Result.Valid).body)
        assertEquals(UserText.Result.Empty, ChatValidation.validate("​‌‍⁠﻿"))
        assertEquals(UserText.Result.Empty, ChatValidation.validate(""))
        // Inner whitespace and newlines are kept.
        assertEquals("a \n\n​ b", (ChatValidation.validate("  a \n\n​ b  ") as UserText.Result.Valid).body)
    }

    @Test fun lengthIsCountedInCodePointsAfterTrimming() {
        val emoji = "😀"
        assertTrue(ChatValidation.validate(emoji.repeat(2000)) is UserText.Result.Valid)
        assertEquals(UserText.Result.TooLong, ChatValidation.validate(emoji.repeat(2001)))
        // Padding outside the limit is trimmed away first.
        assertTrue(ChatValidation.validate(" ​" + "a".repeat(2000) + "\n\n") is UserText.Result.Valid)
        assertEquals(UserText.Result.TooLong, ChatValidation.validate("a".repeat(2000) + " b"))
        // A lone surrogate counts as one code point and does not crash.
        assertTrue(ChatValidation.validate("\uD83D" + "a".repeat(1999)) is UserText.Result.Valid)
        // Combining sequences are code points, not graphemes (server char_length).
        assertEquals(UserText.Result.TooLong, ChatValidation.validate("é".repeat(1001)))
    }

    @Test fun timestampEdgeCases() {
        assertEquals(Instant.parse("2026-12-08T15:00:00Z"), ChatTime.parse("2026-12-08T10:00:00-05"))
        assertEquals(Instant.parse("2026-12-08T04:30:00Z"), ChatTime.parse("2026-12-08 10:00:00+05:30"))
        assertEquals(Instant.parse("2026-12-08T10:00:00.123456789Z"), ChatTime.parse("2026-12-08T10:00:00.123456789+00:00"))
        assertEquals(Instant.parse("2026-12-08T10:00:00Z"), ChatTime.parse("  2026-12-08T10:00:00Z  "))
    }

    @Test fun realtimeRecordWithNullBodyAndSpaceTimestamps() {
        val record = buildJsonObject {
            put("id", 9); put("group_id", "g"); put("author_id", "u"); put("body", JsonNull)
            put("created_at", "2026-12-08 10:00:00.5+00"); put("edited_at", JsonNull); put("deleted_at", "2026-12-08 11:00:00+00")
        }
        val m = RealtimeRecords.message(record)!!
        assertEquals("", m.body)
        assertTrue(m.isDeleted)
        // Garbage in a timestamp drops the event instead of crashing the collector.
        assertNull(RealtimeRecords.message(buildJsonObject {
            put("id", 9); put("group_id", "g"); put("author_id", "u"); put("body", "x"); put("created_at", "not a date")
        }))
        assertNull(RealtimeRecords.message(buildJsonObject { put("id", "abc"); put("group_id", "g") }))
    }

    @Test fun errorsOtherThanGc429AreNotRateLimits() {
        for (code in listOf("23514", "42501", "PGRST301", "", "GC4290", "GC42")) assertFalse(code, ChatErrors.isRateLimit(pgError(code)))
        assertTrue(ChatErrors.isRateLimit(pgError("GC429")))
        assertFalse(ChatErrors.isRateLimit(IllegalStateException("GC429")))
    }

    @Test fun badgeBoundaries() {
        assertNull(ChatBadge.text(0)); assertEquals("1", ChatBadge.text(1)); assertEquals("99", ChatBadge.text(99))
        assertEquals("99+", ChatBadge.text(100)); assertEquals("99+", ChatBadge.text(Int.MAX_VALUE)); assertNull(ChatBadge.text(Int.MIN_VALUE))
    }
}

// ViewModel, deterministic (every call is gated by the test)

@OptIn(ExperimentalCoroutinesApi::class)
class ChatAdversarialViewModelTest {
    private val scheduler = TestCoroutineScheduler()
    private val dispatcher = UnconfinedTestDispatcher(scheduler)
    @Before fun setUp() = Dispatchers.setMain(dispatcher)
    @After fun tearDown() = Dispatchers.resetMain()

    private val api = AdvApi()
    private val live = AdvLive()
    private val online = MutableSharedFlow<Boolean>(replay = 1)
    private var ids = 0
    private fun vm() = ChatViewModel("g", "me", api, live, online, bestEffort = CoroutineScope(dispatcher), heartbeatMs = 30_000, newLocalId = { "local${++ids}" })
    private fun gate() = CompletableDeferred<Unit>()
    private fun seed(n: Int, author: String = "bob") { for (i in 1..n) api.server += msg(i.toLong(), author) }

    // Rapid repeats

    @Test fun doubleTapSendSendsOnce() {
        val vm = vm()
        val g = gate().also { api.sendGates += it }
        vm.onText("hello")
        vm.submit(); vm.submit(); vm.submit()
        assertEquals(listOf("hello"), api.sendLog)
        assertEquals(1, vm.state.value.pending.size)
        g.complete(Unit)
        assertEquals(1, vm.state.value.messages.size)
        assertTrue(vm.state.value.pending.isEmpty())
    }

    @Test fun doubleTapOnAFailedRowRetriesOnce() {
        val vm = vm()
        api.sendErrors += offlineError()
        vm.onText("x"); vm.submit()
        val g = gate().also { api.sendGates += it }
        vm.retry("local1"); vm.retry("local1"); vm.retry("local1")
        assertEquals(2, api.sendLog.size)
        g.complete(Unit)
        assertEquals(1, vm.state.value.messages.size)
        assertEquals(2, api.sendLog.size)
    }

    @Test fun doubleSaveSavesOnce() {
        api.server += msg(1, "me")
        val vm = vm()
        val g = gate().also { api.editGates += it }
        vm.startEdit(vm.state.value.messages.single())
        vm.onText("changed")
        vm.submit(); vm.submit()
        assertTrue(vm.state.value.saving)
        assertFalse(vm.state.value.canSend)
        g.complete(Unit)
        assertEquals("changed", vm.state.value.messages.single().body)
        assertNull(vm.state.value.editing)
    }

    @Test fun doubleDeleteCallsTheServerOnce() {
        api.server += msg(1, "me")
        val vm = vm()
        val g = gate().also { api.deleteGates += it }
        val m = vm.state.value.messages.single()
        vm.delete(m); vm.delete(m)
        assertEquals(1, api.deleteCalls)
        g.complete(Unit)
        assertTrue(vm.state.value.messages.single().isDeleted)
        vm.delete(vm.state.value.messages.single()) // already deleted: nothing
        assertEquals(1, api.deleteCalls)
    }

    @Test fun aFailedDeleteCanBeTriedAgain() {
        api.server += msg(1, "me")
        val vm = vm()
        val m = vm.state.value.messages.single()
        api.deleteGates += gate().also { it.completeExceptionally(offlineError()) }
        vm.delete(m)
        assertEquals(ComposerError.CouldntDelete, vm.state.value.composerError)
        vm.delete(m)
        assertEquals(2, api.deleteCalls)
        assertTrue(vm.state.value.messages.single().isDeleted)
    }

    @Test fun doubleTapTryAgainLoadsOnce() {
        val g1 = gate().also { api.firstPageGates += it }
        val vm = vm() // first load in flight
        assertEquals(ChatUiState.Phase.Loading, vm.state.value.phase)
        vm.load(); vm.load()
        assertEquals(1, api.pageCalls.size)
        g1.completeExceptionally(offlineError())
        assertEquals(ChatUiState.Phase.Error, vm.state.value.phase)
        val g2 = gate().also { api.firstPageGates += it }
        vm.load(); vm.load()
        assertEquals(2, api.pageCalls.size)
        g2.complete(Unit)
        assertEquals(ChatUiState.Phase.Loaded, vm.state.value.phase)
        assertEquals(1, api.markReads)
    }

    @Test fun rapidMuteTapsReachTheServerInOrderAndEndAtTheLastTap() {
        val vm = vm()
        val g1 = gate().also { api.muteGates += it }
        val g2 = gate().also { api.muteGates += it }
        val g3 = gate().also { api.muteGates += it }
        vm.toggleMute(); vm.toggleMute(); vm.toggleMute() // true, false, true
        assertTrue(vm.state.value.muted)
        assertEquals(listOf(true), api.muteCalls) // the rest wait their turn
        g1.complete(Unit)
        assertTrue(vm.state.value.muted) // the first response must not flip the toggle back
        assertEquals(listOf(true, false), api.muteCalls)
        g2.complete(Unit)
        assertTrue(vm.state.value.muted)
        g3.complete(Unit)
        assertEquals(listOf(true, false, true), api.muteCalls)
        assertTrue(vm.state.value.muted)
    }

    @Test fun aFailedFirstTapDoesNotMakeTheSecondFailureRevertToAWrongValue() {
        val vm = vm() // server: unmuted
        val g1 = gate().also { api.muteGates += it }
        val g2 = gate().also { api.muteGates += it }
        api.muteErrors += listOf(offlineError(), offlineError())
        vm.toggleMute() // -> muted (server call 1 will fail)
        vm.toggleMute() // -> unmuted (server call 2 will fail)
        g1.complete(Unit)
        assertFalse(vm.state.value.muted)
        g2.complete(Unit)
        // Neither call went through: the server still says unmuted, and so must the toggle.
        assertFalse(vm.state.value.muted)
    }

    @Test fun failureAfterASuccessRevertsToTheStoredValue() {
        val vm = vm()
        vm.toggleMute() // ok -> muted
        assertTrue(vm.state.value.muted)
        api.muteErrors += offlineError()
        vm.toggleMute() // fails -> back to muted
        assertTrue(vm.state.value.muted)
    }

    @Test fun savedDraftTypedAfterCancelIsNotWipedByTheSaveResponse() {
        api.server += msg(1, "me")
        val vm = vm()
        val g = gate().also { api.editGates += it }
        vm.startEdit(vm.state.value.messages.single())
        vm.onText("changed"); vm.submit()
        vm.cancelEdit()
        vm.onText("my next message")
        g.complete(Unit)
        assertEquals("my next message", vm.state.value.text)
        assertEquals("changed", vm.state.value.messages.single().body)
        assertNull(vm.state.value.editing)
    }

    @Test fun deleteArrivingDuringAnEditEndsItAndTheLateSaveResponseDoesNotRevive() {
        api.server += msg(1, "me")
        val vm = vm()
        val g = gate().also { api.editGates += it }
        vm.startEdit(vm.state.value.messages.single())
        vm.onText("changed"); vm.submit()
        live.onMessage(msg(1, "me", deleted = true)) // deleted elsewhere
        assertNull(vm.state.value.editing)
        assertEquals("", vm.state.value.text)
        g.complete(Unit) // the (racing) edit response still carries the old live row
        assertTrue(vm.state.value.messages.single().isDeleted)
        assertEquals("", vm.state.value.messages.single().body)
    }

    @Test fun cannotStartAnEditOnADeletedOrForeignMessage() {
        val vm = vm()
        vm.startEdit(msg(1, "me", deleted = true)); assertNull(vm.state.value.editing)
        vm.startEdit(msg(2, "bob")); assertNull(vm.state.value.editing)
        vm.delete(msg(2, "bob")); assertEquals(0, api.deleteCalls)
    }

    @Test fun editingTextIdenticalAfterTrimDoesNothingAndKeepsEditMode() {
        api.server += msg(1, "me", body = "same")
        val vm = vm()
        vm.startEdit(vm.state.value.messages.single())
        vm.onText("  same ​")
        vm.submit()
        assertFalse(vm.state.value.saving)
        assertEquals("same", vm.state.value.messages.single().body)
        assertNull(vm.state.value.messages.single().editedAt)
    }

    // Out-of-order realtime

    @Test fun updateBeforeInsertAndBeforeThePageIsNotLostOrOverwrittenByTheOlderPage() {
        seed(3)
        val g = gate().also { api.firstPageGates += it }
        val vm = vm()
        // The page snapshot (unedited 2) is already taken; the edit arrives through realtime first.
        live.onMessage(msg(2, "bob", edited = true, body = "edited2"))
        g.complete(Unit)
        val two = vm.state.value.messages.first { it.id == 2L }
        assertEquals("edited2", two.body)
        assertTrue(two.editedAt != null)
        assertEquals(listOf(1L, 2L, 3L), vm.state.value.messages.map { it.id })
    }

    @Test fun deleteEventBeforeAnOlderInsertEventStaysDeleted() {
        val vm = vm()
        live.onMessage(msg(7, "bob", deleted = true))
        live.onMessage(msg(7, "bob"))
        assertTrue(vm.state.value.messages.single().isDeleted)
    }

    @Test fun realtimeEventsForAMessageIKnowDoNotDuplicateOrReorder() {
        seed(5)
        val vm = vm()
        repeat(3) { live.onMessage(msg(3, "bob")) }
        assertEquals(listOf(1L, 2L, 3L, 4L, 5L), vm.state.value.messages.map { it.id })
    }

    @Test fun echoArrivingBeforeAndAfterTheSendResultCountsOnce() {
        val vm = vm()
        val g = gate().also { api.sendGates += it }
        vm.onText("hi"); vm.submit()
        val serverRow = ChatMessage(1000, "g", "me", "hi", Instant.EPOCH.plusSeconds(11_000), null, null)
        live.onMessage(serverRow)
        g.complete(Unit)
        live.onMessage(serverRow) // a second echo (reconnect replay)
        assertEquals(1, vm.state.value.messages.size)
        assertTrue(vm.state.value.pending.isEmpty())
    }

    @Test fun anIncomingMessageDuringAnOlderPageLoadIsKeptAndTheCursorStaysOnTheOldest() {
        seed(120)
        val vm = vm()
        assertEquals(50, vm.state.value.messages.size)
        val g = gate().also { api.olderGates += it }
        vm.loadOlder(); vm.loadOlder()
        assertEquals(listOf<Long?>(null, 71L), api.pageCalls)
        live.onMessage(msg(500, "bob"))
        g.complete(Unit)
        assertEquals(101, vm.state.value.messages.size)
        assertEquals(500L, vm.state.value.messages.last().id)
        assertEquals(21L, vm.state.value.messages.first().id)
    }

    // Paging

    @Test fun exactlyFiftyRowsThenAnEmptyOlderPageEndsPaging() {
        seed(50)
        val vm = vm()
        assertTrue(vm.state.value.hasMore) // a full page: maybe more
        vm.loadOlder()
        assertEquals(listOf<Long?>(null, 1L), api.pageCalls)
        assertFalse(vm.state.value.hasMore)
        assertFalse(vm.state.value.loadingOlder)
        assertFalse(vm.state.value.olderFailed)
        vm.loadOlder(); vm.retryOlder()
        assertEquals(2, api.pageCalls.size) // nothing more to load
        assertEquals(50, vm.state.value.messages.size)
    }

    @Test fun threePagesAreContiguousAndOrdered() {
        seed(120)
        val vm = vm()
        vm.loadOlder(); vm.loadOlder()
        assertEquals((1L..120L).toList(), vm.state.value.messages.map { it.id })
        assertFalse(vm.state.value.hasMore)
        assertEquals(listOf<Long?>(null, 71L, 21L), api.pageCalls)
    }

    @Test fun duplicateIdsAcrossPagesAreDeduped() {
        seed(60)
        val vm = vm()
        api.olderOverride = (30 downTo 5).map { msg(it.toLong()) } // overlaps ids 11..30 already shown
        vm.loadOlder()
        assertEquals((5L..60L).toList(), vm.state.value.messages.map { it.id })
        assertEquals(56, vm.state.value.messages.size)
    }

    @Test fun olderFailureBlocksAutoLoadButRetryWorksOnceEvenWhenTappedTwice() {
        seed(60)
        val vm = vm()
        api.olderGates += gate().also { it.completeExceptionally(offlineError()) }
        vm.loadOlder()
        assertTrue(vm.state.value.olderFailed)
        vm.loadOlder() // scrolling again must not spin on a dead network
        assertEquals(2, api.pageCalls.size)
        val g = gate().also { api.olderGates += it }
        vm.retryOlder(); vm.retryOlder()
        assertEquals(3, api.pageCalls.size)
        g.complete(Unit)
        assertEquals(60, vm.state.value.messages.size)
        assertFalse(vm.state.value.olderFailed)
    }

    @Test fun olderLoadsAreIgnoredWhileTheFirstPageIsLoadingOrFailed() {
        seed(3)
        val g = gate().also { api.firstPageGates += it }
        val vm = vm()
        vm.loadOlder(); vm.retryOlder()
        assertEquals(1, api.pageCalls.size)
        g.completeExceptionally(offlineError())
        vm.loadOlder(); vm.retryOlder()
        assertEquals(1, api.pageCalls.size)
    }

    // Offline flapping

    @Test fun flappingNetworkNeverSendsAMessageTwiceNorOutOfOrder() {
        val vm = vm()
        online.tryEmit(false)
        api.sendErrors += listOf(offlineError(), offlineError())
        vm.onText("one"); vm.submit(); vm.onText("two"); vm.submit()
        api.sendLog.clear()
        val g = gate().also { api.sendGates += it }
        online.tryEmit(true) // batch 1: "one" is in flight
        online.tryEmit(false); online.tryEmit(true) // flap while it is in flight
        assertEquals(listOf("one"), api.sendLog)
        assertEquals(PendingStatus.Sending, vm.state.value.pending.first { it.body == "one" }.status)
        g.complete(Unit)
        assertEquals(listOf("one", "two"), api.sendLog)
        assertEquals(1, api.maxSendInFlight)
        assertEquals(listOf("one", "two"), vm.state.value.messages.map { it.body })
        assertTrue(vm.state.value.pending.isEmpty())
    }

    @Test fun flappingWhileTheRetryFailsRetriesEachMessageOnlyOnceInOrder() {
        val vm = vm()
        online.tryEmit(false)
        api.sendErrors += listOf(offlineError(), offlineError(), offlineError(), offlineError())
        vm.onText("one"); vm.submit(); vm.onText("two"); vm.submit()
        api.sendLog.clear()
        val g = gate().also { api.sendGates += it }
        online.tryEmit(true)
        online.tryEmit(false); online.tryEmit(true)
        g.complete(Unit) // batch 1: "one" and "two" fail again
        online.tryEmit(false); online.tryEmit(true)
        assertEquals(listOf("one", "two"), api.sendLog) // spec rule 3: once, then it takes a tap
        assertEquals(1, api.maxSendInFlight)
        vm.state.value.pending.forEach { vm.retry(it.localId) }
        assertTrue(vm.state.value.pending.isEmpty())
        assertEquals(listOf("one", "two"), vm.state.value.messages.map { it.body })
    }

    @Test fun startingOfflineThenGoingOnlineRetriesNothingAndDoesNotCrash() {
        val vm = vm()
        online.tryEmit(false); online.tryEmit(true)
        assertTrue(api.sendLog.isEmpty())
        assertFalse(vm.state.value.offline)
    }

    @Test fun repeatedOnlineEventsDoNotRetry() {
        val vm = vm()
        online.tryEmit(true)
        api.sendErrors += offlineError()
        vm.onText("x"); vm.submit()
        online.tryEmit(true); online.tryEmit(true)
        assertEquals(1, api.sendLog.size) // never offline, so no "network came back"
        assertEquals(PendingStatus.Failed, vm.state.value.pending.single().status)
    }

    @Test fun rateLimitedMessageIsSkippedByTheAutoRetryButOthersAreRetried() {
        val vm = vm()
        online.tryEmit(false)
        api.sendErrors += listOf(pgError("GC429"), offlineError())
        vm.onText("limited"); vm.submit()
        assertEquals(ComposerError.RateLimit, vm.state.value.composerError)
        vm.onText("plain"); vm.submit()
        api.sendLog.clear()
        online.tryEmit(true)
        assertEquals(listOf("plain"), api.sendLog)
        assertEquals(listOf("limited"), vm.state.value.pending.map { it.body })
    }

    @Test fun otherServerErrorsShowNoRateLimitText() {
        val vm = vm()
        for (code in listOf("42501", "23514", "PGRST301")) {
            api.sendErrors += pgError(code)
            vm.onText("x"); vm.submit()
        }
        assertNull(vm.state.value.composerError)
        assertTrue(vm.state.value.pending.all { it.status == PendingStatus.Failed && it.autoRetry })
    }

    @Test fun aRateLimitErrorSurvivesLaterSuccessfulSendsOnlyUntilTheUserTypes() {
        val vm = vm()
        api.sendErrors += pgError("GC429")
        vm.onText("a"); vm.submit()
        assertEquals(ComposerError.RateLimit, vm.state.value.composerError)
        vm.onText("b")
        assertNull(vm.state.value.composerError)
    }

    // Send validation / disabled rules

    @Test fun sendIsDisabledOnlyForEmptyOrTooLongOrWhileSaving() {
        val vm = vm()
        vm.onText(""); assertFalse(vm.state.value.canSend)
        vm.onText(" \n\t　‍"); assertFalse(vm.state.value.canSend)
        vm.onText("a"); assertTrue(vm.state.value.canSend)
        vm.onText("a".repeat(2000)); assertTrue(vm.state.value.canSend); assertFalse(vm.state.value.tooLong)
        vm.onText("a".repeat(2001)); assertFalse(vm.state.value.canSend); assertTrue(vm.state.value.tooLong)
        vm.onText("\n" + "a".repeat(2000) + "\n"); assertTrue(vm.state.value.canSend)
    }

    @Test fun sendingTrimsButKeepsInnerNewlines() {
        val vm = vm()
        vm.onText("\n  line1\n\nline3  ​"); vm.submit()
        assertEquals(listOf("line1\n\nline3"), api.sendLog)
    }

    @Test fun failedMessageKeepsItsTextAndOrderAcrossManyFailures() {
        val vm = vm()
        api.sendErrors += List(3) { offlineError() }
        for (t in listOf("a", "b", "c")) { vm.onText(t); vm.submit() }
        assertEquals(listOf("a", "b", "c"), vm.state.value.pending.map { it.body })
        assertEquals(listOf("local1", "local2", "local3"), vm.state.value.pending.map { it.localId })
    }

    // Presence and read state

    @Test fun repeatedResumeAndPauseAreIdempotent() {
        val vm = vm()
        vm.onResume(); vm.onResume()
        assertEquals(listOf(true), api.opens)
        vm.onPause(); vm.onPause()
        assertEquals(listOf(true, false), api.opens)
        vm.onResume()
        assertEquals(listOf(true, false, true), api.opens)
        scheduler.advanceTimeBy(30_000); scheduler.runCurrent()
        assertEquals(listOf(true, false, true, true), api.opens)
        vm.onPause()
    }

    @Test fun pauseBeforeResumeDoesNothing() {
        val vm = vm()
        vm.onPause()
        assertTrue(api.opens.isEmpty())
    }

    @Test fun backgroundingDuringTheFirstLoadMarksReadOnlyOnceOnReturn() {
        seed(2)
        val g = gate().also { api.firstPageGates += it }
        val vm = vm()
        vm.onResume() // visible while loading: no mark yet (first page not loaded)
        assertEquals(0, api.markReads)
        g.complete(Unit)
        assertEquals(1, api.markReads)
        vm.onPause(); vm.onResume()
        assertEquals(2, api.markReads)
        vm.onPause()
    }

    @Test fun ownDeletedAndBackgroundedMessagesNeverMarkRead() {
        seed(1)
        val vm = vm()
        vm.onResume()
        val base = api.markReads
        live.onMessage(msg(50, "me")) // my own
        live.onMessage(msg(51, "bob", deleted = true)) // a deleted one
        live.onMessage(msg(51, "bob", deleted = true)) // replay
        assertEquals(base, api.markReads)
        live.onMessage(msg(52, "bob"))
        assertEquals(base + 1, api.markReads)
        live.onMessage(msg(52, "bob", edited = true)) // an edit of a known message
        assertEquals(base + 1, api.markReads)
        vm.onPause()
        live.onMessage(msg(53, "bob"))
        assertEquals(base + 1, api.markReads)
    }

    @Test fun leavingTheChatWhileASendIsInFlightDoesNotCrash() {
        val vm = vm()
        val g = gate().also { api.sendGates += it }
        vm.onText("x"); vm.submit()
        vm.onPause()
        ChatViewModel::class.java.getDeclaredMethod("onCleared").also { it.isAccessible = true }.invoke(vm)
        g.complete(Unit)
        assertTrue(true)
    }

    // Author names (rule 16)

    @Test fun authorNameRule16EdgeCases() {
        assertEquals("Deleted user", AuthorName("Deleted user").firstName())
        assertEquals("Deleted user", AuthorName("Deleted user", missing = true).firstName())
        assertEquals("deleted", AuthorName("deleted user").firstName())
        assertEquals("Deleted", AuthorName("Deleted user ").firstName()) // not exactly the name
        assertEquals("Unknown member", AuthorName("").firstName())
        assertEquals("Unknown member", AuthorName("\t\n  ").firstName())
        assertEquals("Unknown member", AuthorName("　").firstName())
        assertEquals("Alex", AuthorName("  Alex\tKim ").firstName())
        assertEquals("😀", AuthorName("😀 Smile").firstName())
    }

    @Test fun anAuthorWithNoProfileRowIsADeletedUser() = assertEquals("Deleted user", AuthorName(null, missing = true).firstName())

    @Test fun unknownLiveAuthorIsFetchedAndShownAsDeletedWhenThereIsNoProfile() {
        val vm = vm()
        live.onMessage(msg(1, "ghost"))
        assertEquals("Deleted user", vm.state.value.names["ghost"]!!.firstName())
    }
}

// The real code path: virtual time, latencies, no hand-driven gates

@OptIn(ExperimentalCoroutinesApi::class)
class ChatAdversarialTimingTest {
    private val scheduler = TestCoroutineScheduler()
    @Before fun setUp() = Dispatchers.setMain(StandardTestDispatcher(scheduler))
    @After fun tearDown() = Dispatchers.resetMain()

    private val api = AdvApi()
    private val live = AdvLive()
    private val online = MutableSharedFlow<Boolean>(replay = 1)
    private fun vm(heartbeatMs: Long = 30_000) =
        ChatViewModel("g", "me", api, live, online, bestEffort = CoroutineScope(StandardTestDispatcher(scheduler)), heartbeatMs = heartbeatMs)

    @Test fun echoThatBeatsASlowSendIsNotDuplicatedAndPendingClearsWhenTheResultLands() = runTest(scheduler) {
        val vm = vm(); scheduler.runCurrent()
        api.sendLatency = 300
        vm.onText("hello"); vm.submit(); scheduler.runCurrent()
        launch {
            delay(100)
            live.onMessage(ChatMessage(1000, "g", "me", "hello", Instant.EPOCH.plusSeconds(10_000), null, null))
        }
        scheduler.advanceTimeBy(150); scheduler.runCurrent()
        assertEquals(1, vm.state.value.messages.size)
        assertEquals(1, vm.state.value.pending.size) // still "Sending" until the call returns
        scheduler.advanceTimeBy(200); scheduler.runCurrent()
        assertEquals(1, vm.state.value.messages.size)
        assertTrue(vm.state.value.pending.isEmpty())
    }

    @Test fun slowThenFastMuteTapsKeepServerAndUiInAgreement() = runTest(scheduler) {
        val vm = vm(); scheduler.runCurrent()
        api.muteLatencies += listOf(500L, 100L)
        vm.toggleMute(); scheduler.advanceTimeBy(10)
        vm.toggleMute(); scheduler.advanceTimeBy(10)
        assertFalse(vm.state.value.muted) // the second tap is the visible state
        scheduler.advanceTimeBy(1000); scheduler.runCurrent()
        assertEquals(listOf(true, false), api.muteCalls) // never reordered on the wire
        assertFalse(vm.state.value.muted)
    }

    @Test fun heartbeatTicksEveryThirtySecondsAndStopsWhenPaused() = runTest(scheduler) {
        val vm = vm(); scheduler.runCurrent()
        vm.onResume(); scheduler.runCurrent()
        scheduler.advanceTimeBy(95_000); scheduler.runCurrent()
        assertEquals(listOf(true, true, true, true), api.opens) // t = 0, 30, 60, 90
        vm.onPause(); scheduler.runCurrent()
        scheduler.advanceTimeBy(120_000); scheduler.runCurrent()
        assertEquals(listOf(true, true, true, true, false), api.opens)
    }

    @Test fun slowFirstPageWithRealtimeTrafficAndATwiceTappedRetry() = runTest(scheduler) {
        for (i in 1..3) api.server += msg(i.toLong(), "bob")
        val g = CompletableDeferred<Unit>().also { api.firstPageGates += it }
        val vm = vm(); scheduler.runCurrent()
        live.onMessage(msg(4, "bob"))
        vm.load(); vm.load(); scheduler.runCurrent()
        assertEquals(1, api.pageCalls.size)
        g.complete(Unit); scheduler.runCurrent()
        assertEquals(listOf(1L, 2L, 3L, 4L), vm.state.value.messages.map { it.id })
        assertEquals(ChatUiState.Phase.Loaded, vm.state.value.phase)
    }

    @Test fun twentyOneRapidSendsWithLatencyKeepEveryRowAndOrder() = runTest(scheduler) {
        val vm = vm(); scheduler.runCurrent()
        api.sendLatency = 50
        for (i in 1..21) { vm.onText("m$i"); vm.submit() }
        scheduler.runCurrent()
        assertEquals(21, vm.state.value.pending.size)
        scheduler.advanceTimeBy(21 * 50 + 10); scheduler.runCurrent() // one at a time
        assertTrue(vm.state.value.pending.isEmpty())
        assertEquals((1..21).map { "m$it" }, vm.state.value.messages.map { it.body })
    }
}

// Unread refresher / badges

@OptIn(ExperimentalCoroutinesApi::class)
class ChatAdversarialUnreadTest {
    private val scheduler = TestCoroutineScheduler()
    private val dispatcher = UnconfinedTestDispatcher(scheduler)
    @Before fun setUp() = Dispatchers.setMain(dispatcher)
    @After fun tearDown() = Dispatchers.resetMain()

    private val api = AdvApi()
    private val live = AdvLive()

    @Test fun anOlderSlowResponseCannotOverwriteANewerOne() {
        val vm = ChatUnreadViewModel(api, live) { scheduler.currentTime }
        val slow = CompletableDeferred<Unit>().also { api.unreadGates += it }
        api.unreadRows = listOf(GroupUnread("g", 1, false, null))
        vm.start("u") // call 1 hangs with the old snapshot (1)
        api.unreadRows = listOf(GroupUnread("g", 5, false, null))
        scheduler.advanceTimeBy(1000); scheduler.runCurrent()
        live.onUnread()
        scheduler.advanceTimeBy(1000); scheduler.runCurrent()
        assertEquals(2, api.unreadCalls)
        assertEquals(5, vm.unread.value["g"]!!.unreadCount)
        slow.complete(Unit) // the first response finally arrives
        assertEquals(5, vm.unread.value["g"]!!.unreadCount)
    }

    @Test fun switchingAccountsNeverShowsTheOldCounts() {
        val vm = ChatUnreadViewModel(api, live) { scheduler.currentTime }
        api.unreadRows = listOf(GroupUnread("g", 7, false, null))
        vm.start("alice")
        assertEquals(7, vm.unread.value["g"]!!.unreadCount)
        api.unreadRows = emptyList()
        scheduler.advanceTimeBy(2000)
        vm.start("bob")
        assertTrue(vm.unread.value.isEmpty())
        assertEquals(listOf("alice", "bob"), live.unreadSubscriptions)
        assertEquals(1, live.unreadStops)
    }

    @Test fun startWithoutAUserStillRefreshesButDoesNotSubscribe() {
        val vm = ChatUnreadViewModel(api, live) { scheduler.currentTime }
        vm.start(null)
        assertEquals(1, api.unreadCalls)
        assertTrue(live.unreadSubscriptions.isEmpty())
    }

    @Test fun aWallClockJumpBackwardsNeverFreezesTheRefresher() = runTest(scheduler) {
        var clock = 10_000_000L
        var runs = 0
        val r = ThrottledRefresher(CoroutineScope(StandardTestDispatcher(scheduler)), 1000, { clock }) { runs++ }
        r.request(); scheduler.runCurrent()
        assertEquals(1, runs)
        clock = 0 // the user changed the clock / NTP corrected it by hours
        r.request()
        scheduler.advanceTimeBy(1000); scheduler.runCurrent()
        assertEquals(2, runs)
    }

    @Test fun aSlowActionDoesNotDropARequestMadeWhileItRuns() = runTest(scheduler) {
        var started = 0
        val r = ThrottledRefresher(CoroutineScope(StandardTestDispatcher(scheduler)), 1000, { scheduler.currentTime }) { started++; delay(3000) }
        r.request(); scheduler.runCurrent()
        assertEquals(1, started)
        scheduler.advanceTimeBy(500)
        r.request(); r.request(); r.request()
        scheduler.advanceTimeBy(600); scheduler.runCurrent()
        assertEquals(2, started) // exactly one trailing call, not three
    }

    @Test fun badgeRowsKeepTheRealCountForTheAccessibilityLabel() {
        val vm = ChatUnreadViewModel(api, live) { scheduler.currentTime }
        api.unreadRows = listOf(GroupUnread("g", 100, true, null), GroupUnread("h", 0, false, null))
        vm.start("u")
        assertEquals(100, vm.unread.value["g"]!!.unreadCount)
        assertEquals("99+", ChatBadge.text(vm.unread.value["g"]!!.unreadCount))
        assertNull(ChatBadge.text(vm.unread.value["h"]!!.unreadCount))
        assertTrue(vm.unread.value["g"]!!.muted) // muted still shows the badge
    }
}
