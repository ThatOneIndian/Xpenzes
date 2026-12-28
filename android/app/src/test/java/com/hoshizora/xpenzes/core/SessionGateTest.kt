package com.hoshizora.xpenzes.core

import com.hoshizora.xpenzes.feature.auth.AuthApiError
import io.github.jan.supabase.SupabaseClient
import io.github.jan.supabase.annotations.SupabaseInternal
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
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.time.Clock
import kotlin.time.Duration.Companion.hours

/** specs/saved-data.md rule 4, against the real supabase-kt client: no data request goes out without a user. */
class SessionGateTest {
    private val sent = CopyOnWriteArrayList<List<String>?>()
    private val json = headersOf(HttpHeaders.ContentType, "application/json")

    @OptIn(SupabaseInternal::class)
    private fun client(stored: UserSession?, refresh: suspend () -> String): SupabaseClient {
        lateinit var client: SupabaseClient
        client = createSupabaseClient("http://127.0.0.1:9", "key") {
            httpEngine = MockEngine { request ->
                if (request.url.encodedPath.endsWith("/token")) respond(refresh(), headers = json)
                else {
                    sent += request.headers.getAll(HttpHeaders.Authorization)
                    respond("[]", headers = json)
                }
            }
            install(Auth) {
                enableLifecycleCallbacks = false
                sessionManager = MemorySessionManager(stored)
                codeVerifierCache = MemoryCodeVerifierCache()
            }
            install(Postgrest)
            httpConfig { install(SessionGate.plugin { client.auth }) }
        }
        return client
    }

    private val expired = UserSession(accessToken = "old", refreshToken = "r", expiresIn = 3600, tokenType = "bearer",
        expiresAt = Clock.System.now() - 1.hours)

    @Test fun requestsWaitForTheNewToken() = runBlocking {
        val server = CompletableDeferred<Unit>()
        val client = client(expired) {
            server.await()
            """{"access_token":"new","refresh_token":"r2","expires_in":3600,"token_type":"bearer"}"""
        }
        val request = async { client.from("groups").select() }
        delay(200)
        assertEquals(SessionStatus.Initializing, client.auth.sessionStatus.value)
        assertTrue(sent.isEmpty())
        server.complete(Unit)
        withTimeout(5_000) { request.await() }
        assertEquals(listOf(listOf("Bearer new")), sent.toList())
        client.auth.close()
    }

    @Test fun offlineFailsInsteadOfAskingWithoutAUser() = runBlocking {
        val client = client(expired) { throw IOException("offline") }
        val error = runCatching { withTimeout(5_000) { client.from("groups").select { noRetry() } } }.exceptionOrNull()
        assertEquals(AuthApiError.Network, error?.let(AuthApiError::from))
        assertTrue(client.auth.sessionStatus.first() is SessionStatus.RefreshFailure)
        assertTrue(sent.isEmpty())
        client.auth.close()
    }

    @Test fun signedOutRequestsStillGoOut() = runBlocking {
        val client = client(null) { error("no refresh expected") }
        withTimeout(5_000) { client.from("fx_rates").select() }
        assertEquals(1, sent.size)
        client.auth.close()
    }
}
