package com.hoshizora.xpenzes.feature.account

import com.hoshizora.xpenzes.BuildConfig
import com.hoshizora.xpenzes.core.Backend
import com.hoshizora.xpenzes.feature.auth.AuthApiError
import com.hoshizora.xpenzes.feature.auth.GoogleSignInFailure
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.auth.exception.AuthRestException
import io.github.jan.supabase.auth.providers.Google
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str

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
        val rows = mutableListOf(Method("email", str(R.string.email_and_password), "email" in has, canConnect = false, canDisconnect = false))
        listOf(Triple("google", "Google", googleAvailable), Triple("apple", "Apple", appleAvailable)).forEach { (id, title, available) ->
            val connected = id in has
            if (connected || available) rows += Method(id, title, connected, canConnect = !connected && available, canDisconnect = connected && canLeave)
        }
        return rows
    }

    /** Rule 7.4: the messages for the server's linking errors. */
    fun message(code: String?, provider: String, fallback: String): String = when (code) {
        "identity_already_exists" -> str(R.string.this_n_account_is_already_linked_to_another_xpenzes_account, provider)
        "manual_linking_disabled" -> str(R.string.connecting_sign_in_methods_isnt_available_right_now_please_t)
        "single_identity_not_deletable" -> str(R.string.you_cant_disconnect_your_only_way_to_sign_in)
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
        is GoogleSignInFailure -> e.message ?: str(R.string.google_sign_in_failed_please_try_again)
        else -> AuthApiError.from(e).userMessage
    }
}
