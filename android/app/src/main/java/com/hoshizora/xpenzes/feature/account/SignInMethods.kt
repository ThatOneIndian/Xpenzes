package com.hoshizora.xpenzes.feature.account

import com.hoshizora.xpenzes.BuildConfig
import com.hoshizora.xpenzes.core.Backend
import com.hoshizora.xpenzes.feature.auth.AuthApiError
import com.hoshizora.xpenzes.feature.auth.GoogleSignInFailure
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.auth.exception.AuthRestException
import io.github.jan.supabase.auth.providers.Google

/**
 * Settings → Sign-in methods (specs/account.md rule 7): which ways the account can sign in, and
 * connecting / disconnecting Google with Credential Manager (`linkIdentityWithIdToken`). Sign in
 * with Apple is iOS-only (auth.md rule 4.1), so Android only shows Apple when it's already linked.
 */
object SignInMethods {
    data class Method(val id: String, val title: String, val connected: Boolean, val canConnect: Boolean, val canDisconnect: Boolean)

    /** Rule 7.1. Same cases as iOS (SignInMethodsTests.swift). */
    fun rows(identities: List<String>, googleAvailable: Boolean, appleAvailable: Boolean): List<Method> {
        val has = identities.toSet()
        val canLeave = has.size >= 2
        val rows = mutableListOf(Method("email", "Email & password", "email" in has, canConnect = false, canDisconnect = false))
        listOf(Triple("google", "Google", googleAvailable), Triple("apple", "Apple", appleAvailable)).forEach { (id, title, available) ->
            val connected = id in has
            if (connected || available) rows += Method(id, title, connected, canConnect = !connected && available, canDisconnect = connected && canLeave)
        }
        return rows
    }

    /** Rule 7.4: the messages for the server's linking errors. */
    fun message(code: String?, provider: String, fallback: String): String = when (code) {
        "identity_already_exists" -> "This $provider account is already linked to another Xpenzes account."
        "manual_linking_disabled" -> "Connecting sign-in methods isn't available right now. Please try again later."
        "single_identity_not_deletable" -> "You can't disconnect your only way to sign in."
        else -> fallback
    }

    val googleAvailable: Boolean get() = BuildConfig.GOOGLE_WEB_CLIENT_ID.isNotBlank()

    fun identityProviders(): List<String> = Backend.client.auth.currentUserOrNull()?.identities.orEmpty().map { it.provider }

    /** Links the Google account whose ID token Credential Manager returned for `SHA-256(nonce)`. */
    suspend fun linkGoogle(idToken: String, nonce: String) {
        Backend.client.auth.linkIdentityWithIdToken(Google, idToken) { this.nonce = nonce }
        Backend.client.auth.retrieveUserForCurrentSession(updateSession = true)
    }

    suspend fun unlink(provider: String) {
        val identity = Backend.client.auth.retrieveUserForCurrentSession(updateSession = true)
            .identities.orEmpty().firstOrNull { it.provider == provider } ?: return
        Backend.client.auth.unlinkIdentity(identity.identityId ?: return)
        // The session's user still lists the old identity until it's fetched again.
        Backend.client.auth.retrieveUserForCurrentSession(updateSession = true)
    }

    fun errorMessage(e: Throwable, provider: String): String = when (e) {
        is AuthRestException -> message(e.errorCode?.value, provider, AuthApiError.from(e).userMessage)
        is GoogleSignInFailure -> e.message ?: "Google sign-in failed. Please try again."
        else -> AuthApiError.from(e).userMessage
    }
}
