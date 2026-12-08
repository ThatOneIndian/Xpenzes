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

    override suspend fun load(expenseId: Long): List<ExpenseComment> { loads++; loadError?.let { throw it }; return server.toList() }
    override suspend fun insert(expenseId: Long, body: String): ExpenseComment {
        gate?.await(); writeError?.let { throw it }
        inserted += body
        return comment(nextId++, body).also { server += it }
    }
    override suspend fun update(commentId: Long, body: String): ExpenseComment {
        writeError?.let { throw it }
        updated += commentId to body
        val u = server.first { it.id == commentId }.copy(body = body, editedAt = Instant.EPOCH)
        server = server.map { if (it.id == commentId) u else it }.toMutableList()
        return u
    }
    override suspend fun delete(commentId: Long) { writeError?.let { throw it }; deleted += commentId; server.removeAll { it.id == commentId } }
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
}
