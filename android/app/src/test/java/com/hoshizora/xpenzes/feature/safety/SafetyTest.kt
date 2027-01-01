package com.hoshizora.xpenzes.feature.safety

import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

private class FakeSafetyApi : SafetyApi {
    val blockedIds = mutableListOf<String>()
    var error: Throwable? = null
    var accepted: Int? = null
    var hang = false
    var termsReads = 0
    override suspend fun block(userId: String) { error?.let { throw it }; blockedIds += userId }
    override suspend fun unblock(userId: String) { error?.let { throw it }; blockedIds -= userId }
    override suspend fun blocked(): List<BlockedPerson> { error?.let { throw it }; return blockedIds.map { BlockedPerson(it) } }
    override suspend fun report(target: ReportTarget, reason: ReportReason, details: String) = Unit
    override suspend fun acceptedTerms(userId: String): Int? {
        termsReads++
        error?.let { throw it }
        if (hang) awaitCancellation()
        return accepted
    }
    override suspend fun acceptTerms(version: Int) { error?.let { throw it }; accepted = version }
}

class BlockStoreTest {
    private val api = FakeSafetyApi()
    private val store = BlockStore(api)

    @Test fun loadsForTheAccountAndForgetsItOnSignOut() = runTest {
        api.blockedIds += "b"
        store.start("me")
        assertEquals(setOf("b"), store.ids.value)
        store.start(null)
        assertEquals(emptySet<String>(), store.ids.value)
    }

    @Test fun blockAndUnblockUpdateTheSet() = runTest {
        store.start("me")
        store.block("b")
        assertEquals(setOf("b"), store.ids.value)
        store.unblock("b")
        assertEquals(emptySet<String>(), store.ids.value)
    }

    @Test fun aFailedBlockChangesNothing() = runTest {
        store.start("me")
        api.error = java.io.IOException("offline")
        assertTrue(runCatching { store.block("b") }.isFailure)
        assertEquals(emptySet<String>(), store.ids.value)
    }

    @Test fun startOfflineIsNotAnError() = runTest {
        api.error = java.io.IOException("offline")
        store.start("me")
        assertEquals(emptySet<String>(), store.ids.value)
    }
}

class TermsGateTest {
    private val api = FakeSafetyApi()
    private val cache = mutableMapOf<String, Int>()
    private val gate = TermsGate(api, { cache[it] ?: 0 }, { id, v -> cache[id] = v })

    @Test fun neverAcceptedNeedsTheScreen() = runTest { assertEquals(TermsState.Needed, gate.check("me")) }

    @Test fun acceptedElsewhereIsRemembered() = runTest {
        api.accepted = TERMS_VERSION
        assertEquals(TermsState.Accepted, gate.check("me"))
        assertEquals(TermsState.Accepted, gate.check("me"))
        assertEquals(1, api.termsReads)
    }

    @Test fun anOlderVersionIsNotEnough() = runTest {
        api.accepted = TERMS_VERSION - 1
        assertEquals(TermsState.Needed, gate.check("me"))
    }

    @Test fun offlineLetsInButAsksAgain() = runTest {
        api.error = java.io.IOException("offline")
        assertEquals(TermsState.Accepted, gate.check("me"))
        api.error = null
        assertEquals(TermsState.Needed, gate.check("me"))
    }

    @Test fun aSlowServerLetsIn() = runTest {
        api.hang = true
        assertEquals(TermsState.Accepted, gate.check("me"))
        assertTrue(cache.isEmpty())
    }

    @Test fun acceptingIsPerAccount() = runTest {
        gate.accept("me")
        assertTrue(gate.known("me"))
        assertEquals(false, gate.known("other"))
    }

    @Test fun aFailedAcceptIsNotRemembered() = runTest {
        api.error = java.io.IOException("offline")
        assertTrue(runCatching { gate.accept("me") }.isFailure)
        assertEquals(false, gate.known("me"))
    }
}

class SafetyErrorTest {
    @Test fun codes() {
        assertEquals(SafetyError.Offensive, SafetyError.from("OC422"))
        assertEquals(SafetyError.NoContact, SafetyError.from("BL403"))
        assertEquals(SafetyError.Gone, SafetyError.from("RP404"))
        assertEquals(SafetyError.TooManyReports, SafetyError.from("RP429"))
        assertNull(SafetyError.from("GC429"))
        assertNull(SafetyError.from(null as String?))
    }

    /** The server's CHECK constraints (content_reports). */
    @Test fun serverNames() {
        assertEquals(listOf("message", "comment", "expense", "person"), ReportKind.entries.map { it.code })
        assertEquals(listOf("spam", "harassment", "hate", "sexual", "violence", "other"), ReportReason.entries.map { it.code })
    }
}
