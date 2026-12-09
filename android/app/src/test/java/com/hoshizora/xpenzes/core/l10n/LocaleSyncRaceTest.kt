package com.hoshizora.xpenzes.core.l10n

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.delay
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.util.Collections
import java.util.Locale
import java.util.concurrent.atomic.AtomicInteger

/** Adversarial LocaleSync cases: rapid saves, user switch and reset while a call is in flight, request ordering. */
@OptIn(ExperimentalCoroutinesApi::class)
class LocaleSyncRaceTest {
    private val started = Collections.synchronizedList(mutableListOf<String>())
    private val finished = Collections.synchronizedList(mutableListOf<String>())

    @Before fun setUp() { LocaleSync.reset(); started.clear(); finished.clear() }
    @After fun tearDown() { LocaleSync.reset() }

    private fun tag(o: JsonObject) = o["p_locale"]!!.jsonPrimitive.content
    private fun TestScope.install(call: suspend (JsonObject) -> Unit) { LocaleSync.scope = this; LocaleSync.rpc = call }

    @Test fun aNewerLanguageIsNotSentUntilTheOlderCallFinished() = runTest {
        val gate = CompletableDeferred<Unit>()
        install { started += tag(it); if (tag(it) == "ja") gate.await(); finished += tag(it) }
        val ja = LocaleSync.save("u1", Locale.JAPAN)!!
        advanceUntilIdle()
        val en = LocaleSync.save("u1", Locale.US)!!
        advanceUntilIdle()
        assertEquals("en must wait for the slow ja call, or the server could end on ja", listOf("ja"), started.toList())
        gate.complete(Unit)
        joinAll(ja, en)
        assertEquals(listOf("ja", "en"), finished.toList())
    }

    @Test fun rapidAlternatingSavesArriveInCallOrder() = runTest {
        install { started += tag(it); delay(5); finished += tag(it) }
        val jobs = (0 until 40).mapNotNull { i -> LocaleSync.save("u1", if (i % 2 == 0) Locale.JAPAN else Locale.US) }
        assertEquals(40, jobs.size)
        joinAll(*jobs.toTypedArray())
        assertEquals((0 until 40).map { if (it % 2 == 0) "ja" else "en" }, finished.toList())
        // The newest value is remembered as sent.
        assertNull(LocaleSync.save("u1", Locale.US))
    }

    @Test fun repeatedIdenticalSavesCollapseToOneCall() = runTest {
        install { started += tag(it) }
        val results = (0 until 100).map { LocaleSync.save("u1", Locale.JAPAN) }
        assertEquals(1, results.count { it != null })
        advanceUntilIdle()
        assertEquals(listOf("ja"), started.toList())
    }

    @Test fun userSwitchWhileInFlightSendsBothInOrder() = runTest {
        val gate = CompletableDeferred<Unit>()
        var calls = 0
        install { calls++; started += tag(it); if (calls == 1) gate.await(); finished += tag(it) }
        val a = LocaleSync.save("userA", Locale.JAPAN)!!
        advanceUntilIdle()
        val b = LocaleSync.save("userB", Locale.JAPAN)
        assertNotNull("another user must still save the same language", b)
        gate.complete(Unit)
        joinAll(a, b!!)
        assertEquals(2, finished.size)
    }

    @Test fun userSwitchBackAndForthSendsEveryChange() = runTest {
        install { started += tag(it) }
        val jobs = listOf("a", "b", "a", "b").map { LocaleSync.save(it, Locale.JAPAN) }
        assertTrue(jobs.all { it != null })
    }

    @Test fun resetWhileInFlightAllowsAnImmediateResave() = runTest {
        val gate = CompletableDeferred<Unit>()
        var calls = 0
        install { calls++; started += tag(it); if (calls == 1) gate.await(); finished += tag(it) }
        val a = LocaleSync.save("u1", Locale.JAPAN)!!
        advanceUntilIdle()
        LocaleSync.reset() // sign-out
        val b = LocaleSync.save("u1", Locale.JAPAN) // signs in again
        assertNotNull("after reset the same value saves again, even with the old call in flight", b)
        gate.complete(Unit)
        joinAll(a, b!!)
        assertEquals(2, finished.size)
    }

    @Test fun resetThenOldCallFailsDoesNotCrashOrBlockLaterSaves() = runTest {
        val gate = CompletableDeferred<Unit>()
        var calls = 0
        install { calls++; if (calls == 1) { gate.await(); throw IllegalStateException("401") } else started += tag(it) }
        val a = LocaleSync.save("u1", Locale.JAPAN)!!
        advanceUntilIdle()
        LocaleSync.reset()
        gate.complete(Unit)
        a.join()
        LocaleSync.save("u2", Locale.US)!!.join()
        assertEquals(listOf("en"), started.toList())
    }

    @Test fun aFailedOrCancelledEarlierCallDoesNotBlockTheNextOne() = runTest {
        val gate = CompletableDeferred<Unit>()
        var calls = 0
        install { calls++; if (calls == 1) { gate.await(); throw IllegalStateException("boom") } else started += tag(it) }
        val first = LocaleSync.save("u1", Locale.JAPAN)!!
        advanceUntilIdle()
        val second = LocaleSync.save("u1", Locale.US)!!
        first.cancel() // the caller's scope goes away mid-call
        advanceUntilIdle()
        second.join()
        assertEquals(listOf("en"), started.toList())
    }

    @Test fun realThreadsNeverOverlapAndTheLastWriterWins() = runBlocking {
        val running = AtomicInteger()
        val maxRunning = AtomicInteger()
        LocaleSync.scope = CoroutineScope(Dispatchers.Default)
        LocaleSync.rpc = {
            maxRunning.accumulateAndGet(running.incrementAndGet()) { x, y -> maxOf(x, y) }
            delay(2)
            started += tag(it)
            running.decrementAndGet()
        }
        val locales = listOf(Locale.JAPAN, Locale.US, Locale.TAIWAN, Locale.SIMPLIFIED_CHINESE)
        val jobs = (0 until 200).map { i -> async(Dispatchers.Default) { LocaleSync.save("u", locales[i % 4]) } }.awaitAll().filterNotNull()
        joinAll(*jobs.toTypedArray())
        assertEquals(1, maxRunning.get())
        assertEquals(jobs.size, started.size)
        // Whatever won the race last is what the server holds, and is what is remembered.
        val last = started.last()
        val lastLocale = locales.first { AppLanguage.effective(it).tag == last }
        assertNull(LocaleSync.save("u", lastLocale))
    }
}
