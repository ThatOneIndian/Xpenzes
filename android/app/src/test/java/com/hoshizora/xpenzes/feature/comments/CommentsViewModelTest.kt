package com.hoshizora.xpenzes.feature.comments

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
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

private fun comment(id: Long, body: String = "b$id", author: String = "me") =
    ExpenseComment(id, 7, author, "Alex Kim", false, body, Instant.EPOCH.plusSeconds(id), null)

private class FakeApi : CommentsApi {
    var server = mutableListOf<ExpenseComment>()
    var loadError: Throwable? = null
    var writeError: Throwable? = null
    var nextId = 100L
    var loads = 0
    val inserted = mutableListOf<String>()
    val updated = mutableListOf<Pair<Long, String>>()
    val deleted = mutableListOf<Long>()
    var gate: CompletableDeferred<Unit>? = null
    var deleteGate: CompletableDeferred<Unit>? = null
    var updateGate: CompletableDeferred<Unit>? = null
    var updateError: Throwable? = null
    var loadGate: CompletableDeferred<Unit>? = null
    private val held = mutableListOf<CompletableDeferred<Unit>>()
    fun releaseHeldLoads() { held.forEach { it.complete(Unit) }; held.clear() }

    override suspend fun load(expenseId: Long): List<ExpenseComment> {
        loads++; loadError?.let { throw it }
        val snapshot = server.toList() // taken when the request is made, like a response computed before a later write
        loadGate?.let { held += it; it.await() }
        return snapshot
    }
    override suspend fun insert(expenseId: Long, body: String): ExpenseComment {
        gate?.await(); writeError?.let { throw it }
        inserted += body
        return comment(nextId++, body).also { server += it }
    }
    override suspend fun update(commentId: Long, body: String): ExpenseComment {
        updateGate?.await(); updateError?.let { throw it }
        writeError?.let { throw it }
        updated += commentId to body
        val u = server.first { it.id == commentId }.copy(body = body, editedAt = Instant.EPOCH)
        server = server.map { if (it.id == commentId) u else it }.toMutableList()
        return u
    }
    override suspend fun delete(commentId: Long) {
        deleted += commentId; deleteGate?.await(); writeError?.let { throw it }; server.removeAll { it.id == commentId }
    }
}

private class FakeLive : CommentsLive {
    var onChange: () -> Unit = {}
    var onDelete: (Long) -> Unit = {}
    var stopped = false
    override fun start(scope: CoroutineScope, expenseId: Long, onChange: () -> Unit, onDelete: (Long) -> Unit): () -> Unit {
        this.onChange = onChange; this.onDelete = onDelete
        return { stopped = true }
    }
}

@OptIn(ExperimentalCoroutinesApi::class)
class CommentsViewModelTest {
    @Before fun setUp() = Dispatchers.setMain(UnconfinedTestDispatcher())
    @After fun tearDown() = Dispatchers.resetMain()

    private val api = FakeApi()
    private val live = FakeLive()
    private fun vm() = CommentsViewModel(7, api, live)

    @Test fun loadsEmptyThenList() {
        assertEquals(CommentsUiState.Phase.Loaded, vm().state.value.phase)
        assertTrue(vm().state.value.comments.isEmpty())
        api.server += listOf(comment(1), comment(2))
        assertEquals(listOf(1L, 2L), vm().state.value.comments.map { it.id })
    }

    @Test fun loadFailureShowsErrorAndRetryRecovers() {
        api.loadError = RuntimeException("offline")
        val vm = vm()
        assertEquals(CommentsUiState.Phase.Error, vm.state.value.phase)
        api.loadError = null; api.server += comment(1)
        vm.load()
        assertEquals(CommentsUiState.Phase.Loaded, vm.state.value.phase)
        assertEquals(1, vm.state.value.comments.size)
    }

    @Test fun returningToTheSheetReloadsAndKeepsTheText() {
        val vm = vm()
        vm.onText("half typed")
        api.server += comment(1)
        vm.onResume()
        assertEquals(listOf(1L), vm.state.value.comments.map { it.id })
        assertEquals("half typed", vm.state.value.text)
        api.loadError = RuntimeException("offline")
        vm.onResume()
        assertEquals(CommentsUiState.Phase.Loaded, vm.state.value.phase)
    }

    @Test fun sendAppendsAndClears() {
        api.server += comment(1)
        val vm = vm()
        vm.onText("  I only had the salad \n")
        assertTrue(vm.state.value.canSend)
        vm.submit()
        assertEquals(listOf("I only had the salad"), api.inserted)
        assertEquals("", vm.state.value.text)
        assertFalse(vm.state.value.inFlight)
        assertEquals(listOf(1L, 100L), vm.state.value.comments.map { it.id })
    }

    @Test fun sendDisabledWhenEmptyTooLongOrInFlight() {
        val vm = vm()
        vm.onText("  \u3000\u200B"); assertFalse(vm.state.value.canSend)
        vm.onText("a".repeat(1001)); assertFalse(vm.state.value.canSend); assertTrue(vm.state.value.tooLong)
        vm.submit(); assertTrue(api.inserted.isEmpty())
        vm.onText("a".repeat(1000)); assertTrue(vm.state.value.canSend); assertFalse(vm.state.value.tooLong)
        api.gate = CompletableDeferred()
        vm.submit()
        assertTrue(vm.state.value.inFlight); assertFalse(vm.state.value.canSend)
        vm.submit() // second tap while in flight is ignored
        api.gate!!.complete(Unit)
        assertEquals(1, api.inserted.size)
    }

    @Test fun textTypedWhileSendingStays() {
        api.server += comment(1, "old")
        val vm = vm()
        api.gate = CompletableDeferred()
        vm.onText("first"); vm.submit()
        vm.onText("second")
        api.gate!!.complete(Unit)
        assertEquals(listOf("first"), api.inserted)
        assertEquals("second", vm.state.value.text)
        // The same for an edit that was cancelled while it was being saved.
        api.updateGate = CompletableDeferred()
        vm.startEdit(vm.state.value.comments.first())
        vm.onText("new"); vm.submit()
        vm.cancelEdit(); vm.onText("third")
        api.updateGate!!.complete(Unit)
        assertEquals("third", vm.state.value.text)
        assertEquals("new", vm.state.value.comments.first().body)
    }

    @Test fun sendFailureKeepsText() {
        val vm = vm()
        api.writeError = RuntimeException("boom")
        vm.onText("hello")
        vm.submit()
        assertEquals("hello", vm.state.value.text)
        assertEquals("Couldn't post your comment.", vm.state.value.actionError)
        assertFalse(vm.state.value.inFlight)
        assertTrue(vm.state.value.comments.isEmpty())
        vm.onText("hello!") // typing clears the message
        assertNull(vm.state.value.actionError)
    }

    @Test fun editSavesAndShowsEdited() {
        api.server += comment(1, "old")
        val vm = vm()
        vm.startEdit(vm.state.value.comments.first())
        assertEquals("old", vm.state.value.text)
        vm.onText("new body ")
        vm.submit()
        assertEquals(listOf(1L to "new body"), api.updated)
        assertNull(vm.state.value.editing)
        assertEquals("", vm.state.value.text)
        assertEquals("new body", vm.state.value.comments.single().body)
        assertTrue(vm.state.value.comments.single().editedAt != null)
    }

    @Test fun savingUnchangedTextDoesNothing() {
        api.server += comment(1, "same")
        val vm = vm()
        vm.startEdit(vm.state.value.comments.first())
        vm.onText("  same\n")
        vm.submit()
        assertTrue(api.updated.isEmpty())
        assertEquals(1L, vm.state.value.editing?.id)
    }

    @Test fun editFailureAndCancel() {
        api.server += comment(1, "old")
        val vm = vm()
        vm.startEdit(vm.state.value.comments.first())
        vm.onText("new")
        api.writeError = RuntimeException("x")
        vm.submit()
        assertEquals("Couldn't update your comment.", vm.state.value.actionError)
        assertEquals("new", vm.state.value.text)
        assertEquals(1L, vm.state.value.editing?.id)
        vm.cancelEdit()
        assertNull(vm.state.value.editing); assertEquals("", vm.state.value.text)
    }

    @Test fun deleteRemovesAndFailureKeeps() {
        api.server += listOf(comment(1), comment(2))
        val vm = vm()
        api.writeError = RuntimeException("x")
        vm.delete(vm.state.value.comments[0])
        assertEquals("Couldn't delete your comment.", vm.state.value.actionError)
        assertEquals(2, vm.state.value.comments.size)
        api.writeError = null
        vm.delete(vm.state.value.comments[0])
        assertEquals(listOf(2L), vm.state.value.comments.map { it.id })
        assertNull(vm.state.value.actionError)
    }

    @Test fun deletingTheCommentBeingEditedLeavesEditMode() {
        api.server += comment(1)
        val vm = vm()
        vm.startEdit(vm.state.value.comments.first())
        vm.delete(vm.state.value.comments.first())
        assertNull(vm.state.value.editing); assertEquals("", vm.state.value.text)
    }

    @Test fun realtimeChangeReloads() {
        val vm = vm()
        api.server += comment(5, author = "other")
        live.onChange()
        assertEquals(listOf(5L), vm.state.value.comments.map { it.id })
    }

    @Test fun realtimeDeleteReloadsOnlyForKnownId() {
        api.server += listOf(comment(1), comment(2))
        val vm = vm()
        val before = api.loads
        live.onDelete(999) // not ours
        assertEquals(before, api.loads)
        api.server.removeAll { it.id == 2L }
        live.onDelete(2)
        assertEquals(before + 1, api.loads)
        assertEquals(listOf(1L), vm.state.value.comments.map { it.id })
    }

    @Test fun realtimeReloadFailureKeepsList() {
        api.server += comment(1)
        val vm = vm()
        api.loadError = RuntimeException("x")
        live.onChange()
        assertEquals(CommentsUiState.Phase.Loaded, vm.state.value.phase)
        assertEquals(1, vm.state.value.comments.size)
    }

    @Test fun remoteDeleteOfEditedCommentLeavesEditMode() {
        api.server += comment(1)
        val vm = vm()
        vm.startEdit(vm.state.value.comments.first())
        api.server.clear()
        live.onDelete(1)
        assertNull(vm.state.value.editing); assertEquals("", vm.state.value.text)
    }

    @Test fun upsertDedupesLiveInsert() {
        val list = listOf(comment(1), comment(2))
        assertEquals(2, list.upsert(comment(2, "x")).size)
        assertEquals("x", list.upsert(comment(2, "x"))[1].body)
        assertEquals(listOf(1L, 2L, 3L), list.upsert(comment(3)).map { it.id })
    }

    // ---- adversarial ----

    @Test fun rapidDoubleSubmitInsertsOnce() {
        val vm = vm()
        api.gate = CompletableDeferred()
        vm.onText("hello")
        vm.submit(); vm.submit(); vm.submit()
        api.gate!!.complete(Unit)
        assertEquals(listOf("hello"), api.inserted)
        assertEquals(1, vm.state.value.comments.size)
        assertEquals("", vm.state.value.text)
    }

    @Test fun doubleConfirmDeleteSendsOneRequestAndNoError() {
        api.server += comment(1)
        val vm = vm()
        val c = vm.state.value.comments.first()
        api.deleteGate = CompletableDeferred()
        vm.delete(c); vm.delete(c)
        api.deleteGate!!.complete(Unit)
        assertEquals(listOf(1L), api.deleted)
        assertNull(vm.state.value.actionError)
        assertTrue(vm.state.value.comments.isEmpty())
        // Third confirm after completion: row already gone, still no request, no error.
        vm.delete(c)
        assertEquals(listOf(1L), api.deleted)
        assertNull(vm.state.value.actionError)
    }

    @Test fun deleteOfRowAlreadyRemovedByReloadIsNotAnError() {
        api.server += comment(1)
        val vm = vm()
        val c = vm.state.value.comments.first()
        api.deleteGate = CompletableDeferred()
        api.writeError = RuntimeException("row not found")
        vm.delete(c)
        // The remote delete event reloads the list while our request is in flight.
        api.server.clear(); live.onDelete(1)
        api.deleteGate!!.complete(Unit)
        assertNull(vm.state.value.actionError)
        assertTrue(vm.state.value.comments.isEmpty())
    }

    @Test fun deleteFailureAllowsRetry() {
        api.server += comment(1)
        val vm = vm()
        val c = vm.state.value.comments.first()
        api.writeError = RuntimeException("x")
        vm.delete(c)
        assertEquals("Couldn't delete your comment.", vm.state.value.actionError)
        api.writeError = null
        vm.delete(c)
        assertTrue(vm.state.value.comments.isEmpty())
    }

    @Test fun submitWhileEditingThenRemoteDelete() {
        api.server += comment(1, "old")
        val vm = vm()
        vm.startEdit(vm.state.value.comments.first())
        vm.onText("new")
        api.updateGate = CompletableDeferred()
        vm.submit()
        // Another member's device deletes it (author-only in reality; simulate the server losing the row).
        api.server.clear(); api.updateError = RuntimeException("no rows")
        live.onDelete(1)
        api.updateGate!!.complete(Unit)
        assertFalse(vm.state.value.inFlight)
        assertNull(vm.state.value.editing)
        assertTrue(vm.state.value.comments.isEmpty())
        assertEquals("Couldn't update your comment.", vm.state.value.actionError)
    }

    @Test fun deleteEventBeforeInsertReturnsDoesNotLoseTheNewComment() {
        val vm = vm()
        api.gate = CompletableDeferred()
        vm.onText("mine")
        vm.submit()
        live.onDelete(555) // unrelated delete arrives first; ignored
        live.onChange()    // realtime echo of our insert reloads before insert() returns
        api.gate!!.complete(Unit)
        assertEquals(listOf(100L), vm.state.value.comments.map { it.id })
        assertEquals(listOf("mine"), api.inserted)
    }

    @Test fun staleReloadDoesNotResurrectLocallyDeletedComment() {
        api.server += listOf(comment(1), comment(2))
        val vm = vm()
        // A reload starts (snapshot still has comment 1) and hangs while we delete comment 1.
        api.loadGate = CompletableDeferred()
        live.onChange()
        api.loadGate = null
        vm.delete(vm.state.value.comments.first { it.id == 1L })
        assertEquals(listOf(2L), vm.state.value.comments.map { it.id })
        api.releaseHeldLoads()
        assertEquals(listOf(2L), vm.state.value.comments.map { it.id })
    }

    @Test fun reloadFailingMidEditKeepsEditAndText() {
        api.server += comment(1, "old")
        val vm = vm()
        vm.startEdit(vm.state.value.comments.first())
        vm.onText("typing...")
        api.loadError = RuntimeException("net")
        live.onChange()
        assertEquals(CommentsUiState.Phase.Loaded, vm.state.value.phase)
        assertEquals(1L, vm.state.value.editing?.id)
        assertEquals("typing...", vm.state.value.text)
        assertNull(vm.state.value.actionError)
    }

    @Test fun reloadSucceedingMidEditKeepsTypedText() {
        api.server += comment(1, "old")
        val vm = vm()
        vm.startEdit(vm.state.value.comments.first())
        vm.onText("typing...")
        live.onChange()
        assertEquals("typing...", vm.state.value.text)
        assertEquals(1L, vm.state.value.editing?.id)
    }

    @Test fun retryAfterLoadErrorShowsSpinnerThenListAndCanFailAgain() {
        api.loadError = RuntimeException("offline")
        val vm = vm()
        assertEquals(CommentsUiState.Phase.Error, vm.state.value.phase)
        vm.load() // still offline
        assertEquals(CommentsUiState.Phase.Error, vm.state.value.phase)
        api.loadError = null; api.server += comment(1)
        vm.load()
        assertEquals(CommentsUiState.Phase.Loaded, vm.state.value.phase)
        assertEquals(1, vm.state.value.comments.size)
    }

    @Test fun liveChangeDuringErrorStateDoesNotHideTheError() {
        api.loadError = RuntimeException("offline")
        val vm = vm()
        live.onChange() // reload fails silently; the error state with its retry button stays
        assertEquals(CommentsUiState.Phase.Error, vm.state.value.phase)
    }

    @Test fun unchangedEditWithSurroundingWhitespaceIsNoOp() {
        api.server += comment(1, "hi")
        val vm = vm()
        vm.startEdit(vm.state.value.comments.first())
        vm.onText("  hi\u3000")
        vm.submit()
        assertTrue(api.updated.isEmpty())
        assertFalse(vm.state.value.inFlight)
        assertNull(vm.state.value.actionError)
        vm.onText("\u200Bhi\uFEFF")
        vm.submit()
        assertTrue(api.updated.isEmpty())
    }

    @Test fun editToWhitespaceOnlyIsRejectedLocally() {
        api.server += comment(1, "hi")
        val vm = vm()
        vm.startEdit(vm.state.value.comments.first())
        vm.onText(" \n ")
        assertFalse(vm.state.value.canSend)
        vm.submit()
        assertTrue(api.updated.isEmpty())
    }

    @Test fun submitSendsTrimmedBodyWithInnerWhitespaceKept() {
        val vm = vm()
        vm.onText("\u200B a \n  b\u3000")
        vm.submit()
        assertEquals(listOf("a \n  b"), api.inserted)
    }

    @Test fun insertTwiceAfterFailureWorks() {
        val vm = vm()
        api.writeError = RuntimeException("x")
        vm.onText("a"); vm.submit()
        assertFalse(vm.state.value.inFlight)
        api.writeError = null
        vm.submit()
        assertEquals(listOf("a"), api.inserted)
        assertEquals("", vm.state.value.text)
        assertNull(vm.state.value.actionError)
    }

    @Test fun cancellationIsNotReportedAsFailure() {
        // Closing the sheet mid-send cancels viewModelScope; the cancellation must propagate, not become an error string.
        val vm = vm()
        api.gate = CompletableDeferred()
        vm.onText("a"); vm.submit()
        api.gate!!.completeExceptionally(kotlinx.coroutines.CancellationException("closed"))
        assertNull(vm.state.value.actionError)
    }

    @Test fun clearingStopsRealtime() {
        val vm = vm()
        val m = CommentsViewModel::class.java.getDeclaredMethod("onCleared").apply { isAccessible = true }
        m.invoke(vm)
        assertTrue(live.stopped)
    }
}
