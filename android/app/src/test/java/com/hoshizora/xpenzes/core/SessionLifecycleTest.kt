package com.hoshizora.xpenzes.core

import androidx.lifecycle.LifecycleOwner
import io.github.jan.supabase.auth.Auth
import io.github.jan.supabase.auth.MemoryCodeVerifierCache
import io.github.jan.supabase.auth.MemorySessionManager
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.auth.status.SessionStatus
import io.github.jan.supabase.auth.user.UserSession
import io.github.jan.supabase.createSupabaseClient
import io.mockk.mockk
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** specs/auth.md rule 11, against the real supabase-kt Auth plugin (no network: the token is fresh). */
class SessionLifecycleTest {
    private val owner = mockk<LifecycleOwner>()

    private fun auth(): Auth = createSupabaseClient("http://127.0.0.1:9", "key") {
        install(Auth) {
            enableLifecycleCallbacks = false
            sessionManager = MemorySessionManager()
            codeVerifierCache = MemoryCodeVerifierCache()
        }
    }.auth

    @Test fun theSessionStaysLoadedInTheBackground() = runBlocking {
        val auth = auth()
        withTimeout(5_000) { auth.awaitInitialization() }
        auth.importSession(UserSession(accessToken = "a", refreshToken = "r", expiresIn = 3600, tokenType = "bearer"))
        val lifecycle = SessionLifecycle(auth, CoroutineScope(Dispatchers.Default))

        lifecycle.onStop(owner)
        assertFalse(auth.isAutoRefreshRunning)
        assertTrue(auth.sessionStatus.value is SessionStatus.Authenticated)

        lifecycle.onStart(owner)
        withTimeout(5_000) { while (!auth.isAutoRefreshRunning) delay(10) }
        assertTrue(auth.sessionStatus.value is SessionStatus.Authenticated)
        auth.close()
    }

    @Test fun signedOutStaysSignedOut() = runBlocking {
        val auth = auth()
        withTimeout(5_000) { auth.awaitInitialization() }
        val lifecycle = SessionLifecycle(auth, CoroutineScope(Dispatchers.Default))
        lifecycle.onStop(owner)
        lifecycle.onStart(owner)
        delay(100)
        assertTrue(auth.sessionStatus.value is SessionStatus.NotAuthenticated)
        auth.close()
    }
}
