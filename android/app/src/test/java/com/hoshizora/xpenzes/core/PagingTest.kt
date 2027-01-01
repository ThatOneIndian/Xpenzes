package com.hoshizora.xpenzes.core

import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Test

class PagingTest {
    private suspend fun load(count: Int): Pair<List<Int>, Int> {
        val server = (0 until count).toList()
        var requests = 0
        val rows = allRows(pageSize = 10) { from, to -> requests++; server.filter { it in from..to } }
        return rows to requests
    }

    @Test fun everyRowOnceInOrder() = runTest {
        assertEquals(emptyList<Int>() to 1, load(0))
        assertEquals((0 until 9).toList() to 1, load(9))
        assertEquals((0 until 10).toList() to 2, load(10))
        assertEquals((0 until 25).toList() to 3, load(25))
    }
}
