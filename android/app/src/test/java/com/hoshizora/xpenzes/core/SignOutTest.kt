package com.hoshizora.xpenzes.core

import io.github.jan.supabase.auth.Auth
import io.github.jan.supabase.auth.MemoryCodeVerifierCache
import io.github.jan.supabase.auth.MemorySessionManager
import io.github.jan.supabase.auth.SignOutScope
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.auth.status.SessionStatus
import io.github.jan.supabase.auth.user.UserSession
import io.github.jan.supabase.createSupabaseClient
import io.ktor.client.engine.mock.MockEngine
import io.ktor.client.engine.mock.MockRequestHandler
import io.ktor.client.engine.mock.respond
import io.ktor.http.HttpStatusCode
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.UnknownHostException

/** specs/auth.md rule 6, against the real supabase-kt Auth plugin with a fake network. */
class SignOutTest {
    private val sessions = MemorySessionManager()

    private suspend fun signedIn(handler: MockRequestHandler): Auth {
        val auth = createSupabaseClient("http://127.0.0.1:9", "key") {
            httpEngine = MockEngine(handler)
            install(Auth) {
                enableLifecycleCallbacks = false
                sessionManager = sessions
                codeVerifierCache = MemoryCodeVerifierCache()
            }
        }.auth
        withTimeout(5_000) { auth.awaitInitialization() }
        auth.importSession(UserSession(accessToken = "a", refreshToken = "r", expiresIn = 3600, tokenType = "bearer"))
        assertTrue(auth.sessionStatus.value is SessionStatus.Authenticated)
        return auth
    }

    private suspend fun assertSignedOut(auth: Auth) {
        assertTrue(auth.sessionStatus.value is SessionStatus.NotAuthenticated)
        assertTrue("the saved session is gone", runCatching { sessions.loadSession() }.isFailure)
        assertFalse(auth.isAutoRefreshRunning)
        auth.close()
    }

    @Test fun offlineStillSignsOutOnThisDevice() = runBlocking {
        for (scope in listOf(SignOutScope.GLOBAL, SignOutScope.LOCAL)) {
            val auth = signedIn { throw UnknownHostException("airplane mode") }
            auth.signOutOrClear(scope)
            assertSignedOut(auth)
        }
    }

    @Test fun aServerErrorStillSignsOutOnThisDevice() = runBlocking {
        val auth = signedIn { respond("{}", HttpStatusCode.InternalServerError) }
        auth.signOutOrClear()
        assertSignedOut(auth)
    }

    @Test fun onlineAlsoEndsTheSessionOnTheServer() = runBlocking {
        val calls = mutableListOf<String>()
        val auth = signedIn { calls += it.url.encodedPath; respond("", HttpStatusCode.NoContent) }
        auth.signOutOrClear()
        assertEquals(listOf("/auth/v1/logout"), calls)
        assertSignedOut(auth)
    }
}
