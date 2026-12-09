package com.hoshizora.xpenzes.core.l10n

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Before
import org.junit.Test
import java.util.Locale
import java.util.concurrent.CancellationException

@OptIn(ExperimentalCoroutinesApi::class)
class LocaleSyncTest {
    private val sent = mutableListOf<JsonObject>()

    @Before fun setUp() { LocaleSync.reset(); sent.clear() }
    @After fun tearDown() { LocaleSync.reset() }

    private fun TestScope.install(call: suspend (JsonObject) -> Unit = { sent += it }) {
        LocaleSync.scope = this
        LocaleSync.rpc = call
    }

    @Test fun effectiveLanguageMapping() {
        fun tag(vararg parts: String) = AppLanguage.effective(Locale.forLanguageTag(parts.joinToString("-"))).tag
        assertEquals("en", tag("en", "US"))
        assertEquals("en", tag("en"))
        assertEquals("ja", tag("ja", "JP"))
        assertEquals("zh-Hans", tag("zh", "CN"))
        assertEquals("zh-Hant", tag("zh", "TW"))
        assertEquals("zh-Hant", tag("zh", "HK"))
        assertEquals("zh-Hant", tag("zh", "MO"))
        assertEquals("zh-Hant", tag("zh", "Hant"))
        assertEquals("zh-Hans", tag("zh", "Hans"))
        assertEquals("zh-Hans", tag("zh", "Hans", "SG"))
        assertEquals("zh-Hans", tag("zh"))
        assertEquals("en", tag("fr", "FR"))
        assertEquals("en", tag("ko"))
        assertEquals("en", tag("de", "DE"))
        assertEquals(AppLanguage.En, AppLanguage.effective(Locale("")))
        // Never System.
        for (l in listOf("en", "ja", "zh-CN", "zh-TW", "fr", "ko", "")) assertNotNull(AppLanguage.effective(Locale.forLanguageTag(l)).tag)
    }

    @Test fun payloadShape() {
        assertEquals("""{"p_locale":"ja"}""", LocaleSync.payload("ja").toString())
        assertEquals("""{"p_locale":"zh-Hant"}""", LocaleSync.payload("zh-Hant").toString())
    }

    @Test fun saveRunsTheRpcWithTheEffectiveTag() = runTest {
        install()
        val job = LocaleSync.save("u1", Locale.forLanguageTag("zh-TW"))
        assertNotNull(job)
        job!!.join()
        assertEquals(listOf("""{"p_locale":"zh-Hant"}"""), sent.map { it.toString() })
        // Unshipped phone language saves English.
        LocaleSync.save("u2", Locale.FRANCE)!!.join()
        assertEquals("""{"p_locale":"en"}""", sent.last().toString())
    }

    @Test fun sameUserAndLanguageIsSentOnce() = runTest {
        install()
        LocaleSync.save("u1", Locale.JAPAN)!!.join()
        assertNull(LocaleSync.save("u1", Locale.JAPAN))
        assertNull("another region of the same language", LocaleSync.save("u1", Locale.forLanguageTag("ja")))
        assertEquals(1, sent.size)
        // A change of language, then back, is sent again each time.
        LocaleSync.save("u1", Locale.US)!!.join()
        LocaleSync.save("u1", Locale.JAPAN)!!.join()
        assertEquals(listOf("ja", "en", "ja"), sent.map { it["p_locale"].toString().trim('"') })
        // Another user on the same phone saves too.
        LocaleSync.save("u2", Locale.JAPAN)!!.join()
        assertEquals(4, sent.size)
    }

    @Test fun inFlightCallIsNotDuplicated() = runTest {
        val gate = CompletableDeferred<Unit>()
        install { sent += it; gate.await() }
        val first = LocaleSync.save("u1", Locale.JAPAN)!!
        advanceUntilIdle()
        assertNull(LocaleSync.save("u1", Locale.JAPAN))
        gate.complete(Unit)
        first.join()
        assertEquals(1, sent.size)
    }

    @Test fun resetAllowsTheSameValueAgain() = runTest {
        install()
        LocaleSync.save("u1", Locale.JAPAN)!!.join()
        LocaleSync.reset()
        LocaleSync.save("u1", Locale.JAPAN)!!.join()
        assertEquals(2, sent.size)
    }

    @Test fun failureIsSwallowedAndRetriedNextTime() = runTest {
        var calls = 0
        install { calls++; if (calls == 1) throw IllegalStateException("offline") else sent += it }
        val job = LocaleSync.save("u1", Locale.JAPAN)!!
        job.join() // does not throw
        assertEquals(1, calls)
        assertEquals(0, sent.size)
        LocaleSync.save("u1", Locale.JAPAN)!!.join() // retried: the failure wasn't remembered
        assertEquals(1, sent.size)
        assertNull(LocaleSync.save("u1", Locale.JAPAN)) // success is remembered
    }

    @Test fun failureOfAnOlderCallDoesNotForgetANewerValue() = runTest {
        val gate = CompletableDeferred<Unit>()
        var first = true
        install { if (first) { first = false; gate.await(); throw IllegalStateException("late") } else sent += it }
        val slow = LocaleSync.save("u1", Locale.JAPAN)!!
        advanceUntilIdle()
        val newer = LocaleSync.save("u1", Locale.US)!!
        gate.complete(Unit) // calls run one at a time: the newer one waits for the older one to end
        slow.join()
        newer.join()
        assertEquals(1, sent.size)
        assertNull("en is still remembered as sent", LocaleSync.save("u1", Locale.US))
    }

    @Test fun cancellationIsNotSwallowedAndAllowsRetry() = runTest {
        val scope = CoroutineScope(StandardTestDispatcher(testScheduler))
        LocaleSync.scope = scope
        LocaleSync.rpc = { throw CancellationException("cancelled") }
        val job = LocaleSync.save("u1", Locale.JAPAN)!!
        advanceUntilIdle()
        assertEquals(true, job.isCancelled)
        LocaleSync.rpc = { sent += it }
        LocaleSync.save("u1", Locale.JAPAN)!!.join()
        assertEquals(1, sent.size)
    }

    @Test fun saveDoesNotBlockTheCaller() = runTest {
        val gate = CompletableDeferred<Unit>()
        install { gate.await(); sent += it }
        val job = LocaleSync.save("u1", Locale.JAPAN)!! // returns at once, rpc still pending
        assertEquals(0, sent.size)
        gate.complete(Unit)
        job.join()
        assertEquals(1, sent.size)
    }
}
