package com.hoshizora.xpenzes.feature.activity

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.IOException

private fun rows(ids: IntRange) = ids.reversed().map {
    ActivityEntry(id = it.toLong(), action = "added", description = "E$it", amount = "1", currency = "USD")
}

private class FakeApi(var total: Int) : ActivityApi {
    val befores = mutableListOf<Long?>()
    var fail = false
    override suspend fun load(groupId: String, before: Long?): List<ActivityEntry> {
        befores += before
        if (fail) throw IOException("offline")
        val top = before?.let { (it - 1).toInt() } ?: total
        return rows(maxOf(1, top - ActivityLogic.PAGE_SIZE + 1)..top).filter { it.id >= 1 }
    }
}

@OptIn(ExperimentalCoroutinesApi::class)
class ActivityViewModelTest {
    @Before fun setUp() { Dispatchers.setMain(UnconfinedTestDispatcher()) }
    @After fun tearDown() { Dispatchers.resetMain() }

    @Test fun pagesUntilAShortPage() {
        val api = FakeApi(80)
        val vm = ActivityViewModel("g", api)
        assertEquals(ActivityUiState.Phase.Loaded, vm.state.value.phase)
        assertEquals(50, vm.state.value.entries.size)
        assertTrue(vm.state.value.hasMore)
        vm.loadMore()
        assertEquals((80 downTo 1).map { it.toLong() }, vm.state.value.entries.map { it.id })
        assertFalse(vm.state.value.hasMore)
        assertEquals(listOf<Long?>(null, 31L), api.befores)
    }

    @Test fun failures() {
        val api = FakeApi(50).apply { fail = true }
        val vm = ActivityViewModel("g", api)
        assertEquals(ActivityUiState.Phase.Error, vm.state.value.phase)
        api.fail = false
        vm.load()
        assertEquals(ActivityUiState.Phase.Loaded, vm.state.value.phase)
        assertTrue(vm.state.value.hasMore)
        api.fail = true
        vm.loadMore()
        assertTrue(vm.state.value.moreFailed)
        assertEquals(50, vm.state.value.entries.size)
        vm.load() // a failed refresh keeps the list
        assertEquals(ActivityUiState.Phase.Loaded, vm.state.value.phase)
        assertEquals(50, vm.state.value.entries.size)
    }

    @Test fun emptyGroup() {
        val vm = ActivityViewModel("g", FakeApi(0))
        assertEquals(ActivityUiState.Phase.Loaded, vm.state.value.phase)
        assertTrue(vm.state.value.entries.isEmpty())
        assertFalse(vm.state.value.hasMore)
    }
}
