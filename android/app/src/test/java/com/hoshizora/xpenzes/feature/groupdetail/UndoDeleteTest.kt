package com.hoshizora.xpenzes.feature.groupdetail

import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.feature.groupdetail.ExpenseDeleteQueue.Waiting
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException
import java.math.BigDecimal
import java.time.Instant

/** specs/undo-delete.md */
@OptIn(ExperimentalCoroutinesApi::class)
class UndoDeleteTest {
    private val deleted = mutableListOf<Long>()
    private val results = mutableListOf<Throwable?>()

    private fun TestScope.queue(fails: Boolean = false, exists: suspend (Long) -> Boolean = { true }) =
        ExpenseDeleteQueue(this, exists) { id ->
            if (fails) throw IOException("offline")
            deleted += id
        }

    private fun item(id: Long) = Waiting(id, "g1", isSettlement = false)

    @Test fun deletesWhenTheWindowEnds() = runTest {
        val q = queue()
        q.hold(item(1), 5_000) { results += it }
        assertEquals(item(1), q.state.value.waiting)
        assertTrue(q.state.value.isBusy("g1"))
        assertFalse(q.state.value.isBusy("g2"))
        advanceTimeBy(4_999); runCurrent()
        assertTrue(deleted.isEmpty())
        advanceTimeBy(1); runCurrent()
        assertEquals(listOf(1L), deleted)
        assertEquals(listOf<Throwable?>(null), results)
        assertNull(q.state.value.waiting)
        assertFalse(q.state.value.isBusy("g1"))
        assertEquals(setOf(1L), q.state.value.hidden) // a slow older load can't bring it back
    }

    @Test fun undoSendsNothing() = runTest {
        val q = queue()
        q.hold(item(1), 5_000) { results += it }
        q.undo()
        assertEquals(ExpenseDeleteQueue.State(), q.state.value)
        advanceTimeBy(10_000); q.flush()
        assertTrue(deleted.isEmpty())
        assertTrue(results.isEmpty())
    }

    @Test fun aSecondDeleteRunsTheFirst() = runTest {
        val q = queue()
        q.hold(item(1), 5_000) {}
        q.hold(item(2), 5_000) {}
        runCurrent()
        assertEquals(listOf(1L), deleted)
        assertEquals(item(2), q.state.value.waiting)
        q.undo()
        q.flush()
        assertEquals(listOf(1L), deleted)
        assertEquals(setOf(1L), q.state.value.hidden)
    }

    @Test fun flushRunsItNowAndOnlyOnce() = runTest {
        val q = queue()
        q.hold(item(1), 5_000) {}
        q.flush()
        assertEquals(listOf(1L), deleted)
        assertFalse(q.state.value.isBusy("g1"))
        advanceTimeBy(10_000); runCurrent()
        assertEquals(listOf(1L), deleted)
    }

    @Test fun aFailureShowsTheExpenseAgain() = runTest {
        val q = queue(fails = true)
        q.hold(item(1), 5_000) {
            assertTrue(q.state.value.hidden.isEmpty()) // visible again before the message shows
            results += it
        }
        q.flush()
        assertTrue(results.single() is IOException)
        assertEquals(ExpenseDeleteQueue.State(), q.state.value)
    }

    @Test fun aFailureWhenItsAlreadyGoneIsFine() = runTest {
        val q = queue(fails = true, exists = { false })
        q.hold(item(1), 5_000) { results += it }
        q.flush()
        assertEquals(listOf<Throwable?>(null), results)
        assertEquals(setOf(1L), q.state.value.hidden)
    }

    @Test fun aFailureThatCantBeCheckedIsShown() = runTest {
        val q = queue(fails = true, exists = { throw IOException("offline") })
        q.hold(item(1), 5_000) { results += it }
        q.flush()
        assertTrue(results.single() is IOException)
        assertTrue(q.state.value.hidden.isEmpty())
    }

    @Test fun deletedElsewhereSendsNothing() = runTest {
        val q = queue()
        q.hold(item(1), 5_000) {}
        q.dropWaiting()
        q.flush()
        assertTrue(deleted.isEmpty())
        assertFalse(q.state.value.isBusy("g1"))
    }

    @Test fun hidingRemovesTheExpenseAndItsShares() {
        fun expense(id: Long) = GroupExpense(id, "a", "Dinner", BigDecimal("60"), Currency.USD, "food", null, Instant.EPOCH)
        val data = GroupDetailData(
            GroupInfo("g1", "Trip", null, "a", false, null),
            expenses = listOf(expense(1), expense(2)),
            shares = listOf(ExpenseShare(1, "a", BigDecimal("60")), ExpenseShare(2, "a", BigDecimal("60"))),
        )
        val shown = data.hiding(setOf(1))
        assertEquals(listOf(2L), shown.expenses.map { it.id })
        assertEquals(listOf(2L), shown.shares.map { it.expenseId })
        assertSame(data, data.hiding(emptySet()))
        assertSame(data, data.hiding(setOf(9)))
        val state = GroupDetailUiState(loaded = data, deletes = ExpenseDeleteQueue.State(hidden = setOf(1)))
        assertEquals(listOf(2L), state.visibleExpenses.map { it.id })
    }
}
