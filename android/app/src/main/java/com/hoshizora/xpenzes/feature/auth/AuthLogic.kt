package com.hoshizora.xpenzes.feature.auth

import com.hoshizora.xpenzes.feature.safety.TermsState
import com.hoshizora.xpenzes.core.URL_SCHEME
import java.net.URI
import java.net.URLDecoder
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str

/** Where the app should be, given the auth state (specs/auth.md rules 2 and 9.5). */
sealed interface AppRoute {
    data object Loading : AppRoute
    data object SignIn : AppRoute
    data object CreateProfile : AppRoute
    data object SetNewPassword : AppRoute
    data object ResetLinkInvalid : AppRoute
    data class ProfileError(val message: String) : AppRoute
    /** The terms of use to agree to before the tabs (specs/chat-safety.md rule 16). */
    data object Terms : AppRoute
    data object Main : AppRoute
}

sealed interface ProfileState {
    data object Unknown : ProfileState
    data object Checking : ProfileState
    data object Exists : ProfileState
    data object Missing : ProfileState
    data class Failed(val message: String) : ProfileState
}

enum class RecoveryState {
    NONE,
    /** Opened a valid reset link; a new password must be set before anything else. */
    ACTIVE,
    /** Opened an expired, used or other-device reset link. */
    INVALID_LINK,
}

object AuthGate {
    fun route(initialized: Boolean, hasSession: Boolean, profile: ProfileState, recovery: RecoveryState,
              terms: TermsState = TermsState.Accepted): AppRoute {
        if (!initialized) return AppRoute.Loading
        if (recovery == RecoveryState.INVALID_LINK) return AppRoute.ResetLinkInvalid
        if (!hasSession) return AppRoute.SignIn
        if (recovery == RecoveryState.ACTIVE) return AppRoute.SetNewPassword
        return when (profile) {
            ProfileState.Exists -> when (terms) {
                TermsState.Checking -> AppRoute.Loading
                TermsState.Needed -> AppRoute.Terms
                TermsState.Accepted -> AppRoute.Main
            }
            ProfileState.Missing -> AppRoute.CreateProfile
            is ProfileState.Failed -> AppRoute.ProfileError(profile.message)
            ProfileState.Unknown, ProfileState.Checking -> AppRoute.Loading
        }
    }

    /** Rule 1.1: an account whose profile was found on this device before opens at once, while the check runs. */
    fun profileWhileChecking(known: Boolean): ProfileState = if (known) ProfileState.Exists else ProfileState.Checking

    /** Rule 1.1: a check that couldn't run doesn't lock a known account out. */
    fun profileAfterFailedCheck(known: Boolean, message: String): ProfileState =
        if (known) ProfileState.Exists else ProfileState.Failed(message)

    /**
     * Rule 1.1: the tabs can open for the stored session's account before its token is refreshed. Only for an
     * account whose profile was found here; [storedId] is null when nobody is signed in.
     */
    fun opensAtOnce(storedId: String?, knownId: String?): Boolean = storedId != null && storedId == knownId

    /**
     * The stored session couldn't be refreshed (offline or a server error), so there's no user ID
     * to check the profile with. If the profile isn't known yet, show the error screen (Try again /
     * Sign out) instead of loading forever. A known profile stays as it is.
     */
    fun profileAfterRefreshFailure(current: ProfileState): ProfileState = when (current) {
        ProfileState.Unknown, ProfileState.Checking -> ProfileState.Failed(AuthApiError.Network.userMessage)
        else -> current
    }
}

/** Deep links the auth flow handles. Pure JVM (java.net.URI) so it unit-tests without Android. */
enum class AuthLink {
    RESET_PASSWORD, CALLBACK, OTHER;

    companion object {
        fun classify(url: String): AuthLink {
            val uri = runCatching { URI(url) }.getOrNull() ?: return OTHER
            if (uri.scheme != URL_SCHEME || uri.host != "auth") return OTHER
            return when (uri.path) {
                "/reset" -> RESET_PASSWORD
                "/callback" -> CALLBACK
                else -> OTHER
            }
        }

        /** Query and fragment parameters, decoded. */
        fun params(url: String): Map<String, String> {
            val uri = runCatching { URI(url) }.getOrNull() ?: return emptyMap()
            return listOfNotNull(uri.rawQuery, uri.rawFragment)
                .flatMap { it.split("&") }
                .filter { it.isNotEmpty() }
                .associate { pair ->
                    val (k, v) = pair.split("=", limit = 2).let { it[0] to it.getOrElse(1) { "" } }
                    decode(k) to decode(v)
                }
        }

        /** Supabase adds error / error_code / error_description to expired or used links. */
        fun hasError(url: String): Boolean =
            params(url).keys.any { it == "error" || it == "error_code" || it == "error_description" }

        // The (String, Charset) overload needs API 33; minSdk is 26.
        private fun decode(s: String): String = URLDecoder.decode(s, "UTF-8")
    }
}

object AuthValidation {
    private val email = Regex("[^\\s@]+@[^\\s@]+\\.[^\\s@]+")

    fun isValidEmail(value: String) = email.matches(value.trim())

    /** Usernames are stored trimmed and lowercased (legacy behavior). */
    fun normalizedUsername(raw: String) = raw.trim().lowercase()

    /** Rule 9.4: the reset code is 6-8 digits. Spaces and dashes (from copy/paste) are ignored. */
    fun resetCode(raw: String): String? {
        val digits = raw.filter { !it.isWhitespace() && it != '-' }
        return digits.takeIf { it.length in 6..8 && it.all { c -> c in '0'..'9' } }
    }

    fun newPasswordError(password: String, confirmation: String): String? = when {
        password.isEmpty() -> str(R.string.enter_a_new_password)
        password != confirmation -> str(R.string.the_passwords_dont_match)
        else -> null
    }
}

/** "Resend" is disabled for 60 seconds after each send (rule 9.3). Times in epoch millis. */
object ResendCooldown {
    const val SECONDS = 60

    fun secondsRemaining(lastSentMillis: Long?, nowMillis: Long): Int {
        if (lastSentMillis == null) return 0
        val elapsed = ((nowMillis - lastSentMillis) / 1000).toInt()
        return (SECONDS - elapsed).coerceAtLeast(0)
    }
}
