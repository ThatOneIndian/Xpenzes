package com.hoshizora.xpenzes.core

import io.github.jan.supabase.auth.Auth
import io.github.jan.supabase.auth.status.SessionStatus
import io.ktor.client.plugins.api.ClientPlugin
import io.ktor.client.plugins.api.createClientPlugin
import io.ktor.http.HttpHeaders
import io.ktor.http.encodedPath
import java.io.IOException

/**
 * Data requests go out as the signed-in user or not at all (specs/auth.md rule 1.1, specs/saved-data.md
 * rule 4). The tabs can show while the stored session's token is still being refreshed; supabase-kt would
 * send those requests without a user, and the server would answer with empty lists.
 */
object SessionGate {
    private val DATA_PATHS = listOf("/rest/v1/", "/storage/v1/", "/functions/v1/")

    fun plugin(auth: () -> Auth): ClientPlugin<Unit> = createClientPlugin("SessionGate") {
        onRequest { request, _ ->
            if (DATA_PATHS.none { request.url.encodedPath.startsWith(it) }) return@onRequest
            auth().awaitInitialization()
            when (val status = auth().sessionStatus.value) {
                is SessionStatus.Authenticated -> request.headers[HttpHeaders.Authorization] = "Bearer ${status.session.accessToken}"
                is SessionStatus.RefreshFailure -> throw IOException("The session could not be refreshed")
                else -> Unit
            }
        }
    }
}
