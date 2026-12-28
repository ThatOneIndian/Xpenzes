package com.hoshizora.xpenzes.feature.widget

import com.hoshizora.xpenzes.core.money.Currency
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.math.BigDecimal
import java.time.Instant
import java.time.ZoneId

/** specs/balance-widget.md rules 2-6. */
class BalanceSnapshotTest {
    private class Memory : SnapshotStorage { override var text: String? = null }

    private val storage = Memory()
    private val store = BalanceSnapshotStore(storage)
    private val totals = BalanceTotals(BigDecimal("1234.56"), BigDecimal("0.1"), Currency.EUR)
    private val at = Instant.parse("2026-12-08T06:45:00Z")

    @Test fun roundTripsExactlyWithMoneyAsText() {
        store.save(totals, at)
        assertEquals(BalanceSnapshot(totals, at), store.snapshot)
        assertTrue(storage.text!!.contains("\"owed\":\"1234.56\""))
        assertTrue(storage.text!!.contains("\"owe\":\"0.1\""))
    }

    @Test fun unreadableDataCountsAsNoSnapshot() {
        assertNull(store.snapshot)
        listOf("", "nope", "{}", """{"owed":"x","owe":"1","currency":"USD","updatedAt":0}""",
            """{"owed":"1","owe":"1","currency":"XXX","updatedAt":0}""").forEach {
            storage.text = it
            assertNull(it, store.snapshot)
        }
    }

    @Test fun refreshSavesTheNewTotals() = runTest {
        assertTrue(store.refresh { totals })
        assertEquals(totals, store.snapshot?.totals)
    }

    @Test fun aFailedRefreshKeepsTheLastTotals() = runTest {
        store.save(totals, at)
        assertFalse(store.refresh { error("offline") })
        assertEquals(BalanceSnapshot(totals, at), store.snapshot)
    }

    @Test fun signOutClearsAndDropsAnUpdateInFlight() = runTest {
        store.save(totals, at)
        val reply = CompletableDeferred<BalanceTotals>()
        val refresh = async { store.refresh { reply.await() } }
        runCurrent()
        store.clear()
        reply.complete(totals)
        assertFalse(refresh.await())
        assertNull(store.snapshot)
    }

    @Test fun todayFollowsThePhonesTimeZone() {
        val snapshot = BalanceSnapshot(totals, at) // 15:45 in Tokyo
        val tokyo = ZoneId.of("Asia/Tokyo")
        assertTrue(isSameDay(snapshot.updatedAt, Instant.parse("2026-12-08T14:59:00Z"), tokyo))
        assertFalse(isSameDay(snapshot.updatedAt, Instant.parse("2026-12-08T15:00:00Z"), tokyo))
        assertTrue(isSameDay(snapshot.updatedAt, Instant.parse("2026-12-08T15:00:00Z"), ZoneId.of("UTC")))
    }
}
