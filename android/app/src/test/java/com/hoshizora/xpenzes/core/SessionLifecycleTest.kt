package com.hoshizora.xpenzes.core

import androidx.lifecycle.LifecycleOwner
import io.github.jan.supabase.auth.Auth
import io.github.jan.supabase.auth.MemoryCodeVerifierCache
import io.github.jan.supabase.auth.MemorySessionManager
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.auth.status.SessionStatus
import io.github.jan.supabase.auth.user.UserSession
import io.github.jan.supabase.createSupabaseClient
import io.github.jan.supabase.postgrest.Postgrest
import io.github.jan.supabase.postgrest.from
import io.ktor.client.engine.mock.MockEngine
import io.ktor.client.engine.mock.respond
import io.ktor.http.HttpHeaders
import io.ktor.http.headersOf
import io.mockk.mockk
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.time.Clock
import kotlin.time.Duration.Companion.hours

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

    /** Back after the token expired: every request the screen makes waits for a new token. */
    @Test fun anExpiredSessionIsRefreshedWithoutLeavingTheScreen() = runBlocking {
        val tokens = CopyOnWriteArrayList<String?>()
        val statuses = CopyOnWriteArrayList<SessionStatus>()
        val engine = MockEngine { request ->
            val json = headersOf(HttpHeaders.ContentType, "application/json")
            if (request.url.encodedPath.endsWith("/token")) {
                delay(100)
                respond("""{"access_token":"new","refresh_token":"r2","expires_in":3600,"token_type":"bearer"}""", headers = json)
            } else {
                tokens += request.headers[HttpHeaders.Authorization]
                respond("[]", headers = json)
            }
        }
        val client = createSupabaseClient("http://127.0.0.1:9", "key") {
            httpEngine = engine
            install(Auth) {
                enableLifecycleCallbacks = false
                sessionManager = MemorySessionManager()
                codeVerifierCache = MemoryCodeVerifierCache()
            }
            install(Postgrest)
        }
        val auth = client.auth
        withTimeout(5_000) { auth.awaitInitialization() }
        val expired = UserSession(accessToken = "old", refreshToken = "r", expiresIn = 3600, tokenType = "bearer",
            expiresAt = Clock.System.now() - 1.hours)
        auth.importSession(expired, autoRefresh = false)
        val scope = CoroutineScope(Dispatchers.Default)
        val watcher = scope.launch { auth.sessionStatus.collect { statuses += it } }

        SessionLifecycle(auth, scope).onStart(owner)
        withTimeout(10_000) { (1..5).map { async(Dispatchers.Default) { client.from("groups").select() } }.awaitAll() }

        assertEquals(List(5) { "Bearer new" }, tokens.toList())
        assertTrue(statuses.toString(), statuses.all { it is SessionStatus.Authenticated })
        watcher.cancel()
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
