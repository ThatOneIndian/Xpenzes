package com.hoshizora.xpenzes.feature.auth

import com.hoshizora.xpenzes.feature.safety.SafetyError
import com.hoshizora.xpenzes.core.AUTH_CALLBACK_URL
import com.hoshizora.xpenzes.core.Backend
import com.hoshizora.xpenzes.core.PASSWORD_RESET_URL
import io.github.jan.supabase.auth.OtpType
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.auth.exception.AuthErrorCode
import io.github.jan.supabase.auth.exception.AuthRestException
import io.github.jan.supabase.auth.exception.TokenExpiredException
import io.github.jan.supabase.auth.providers.Google
import io.github.jan.supabase.auth.providers.builtin.Email
import io.github.jan.supabase.auth.providers.builtin.IDToken
import io.github.jan.supabase.exceptions.HttpRequestException
import io.github.jan.supabase.exceptions.RestException
import io.github.jan.supabase.postgrest.exception.PostgrestRestException
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.query.Columns
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.io.IOException
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str

/** The auth and profile calls the auth screens make. An interface so ViewModels test with a fake. */
interface AuthApi {
    suspend fun signIn(email: String, password: String)
    /** True if signed in right away, false if the user must confirm their email first. */
    suspend fun signUp(email: String, password: String): Boolean
    suspend fun sendPasswordReset(email: String)
    /** Rule 9.4: the code from the reset email. Signs in on a recovery session. */
    suspend fun verifyRecoveryCode(email: String, code: String)
    /** Rule 4: exchanges a Google ID token for a session. `nonce` is the raw nonce Google got hashed. */
    suspend fun signInWithGoogle(idToken: String, nonce: String)
    suspend fun updatePassword(password: String)
    suspend fun isUsernameTaken(username: String): Boolean
    suspend fun createProfile(userId: String, username: String, fullName: String)
}

sealed class AuthApiError : Exception() {
    /** Read on use so it follows the app language. */
    abstract val userMessage: String
    override val message: String get() = userMessage

    /** Rule 9.2: shown as "try again in a minute". */
    data object RateLimited : AuthApiError() { override val userMessage get() = str(R.string.too_many_attempts_try_again_in_a_minute) }
    data object Network : AuthApiError() { override val userMessage get() = str(R.string.couldnt_reach_the_server_check_your_connection_and_try_again) }
    /** profiles.username unique violation. */
    data object UsernameTaken : AuthApiError() { override val userMessage get() = str(R.string.this_username_has_already_been_taken) }
    /** Anything else, with the server's own text (rule 3). */
    class Server(override val userMessage: String) : AuthApiError()

    companion object {
        fun from(e: Throwable): AuthApiError = when (e) {
            is AuthApiError -> e
            is AuthRestException -> when {
                e.errorCode == AuthErrorCode.OverEmailSendRateLimit ||
                    e.errorCode == AuthErrorCode.OverRequestRateLimit ||
                    e.statusCode == 429 -> RateLimited
                else -> Server(e.errorDescription)
            }
            // `message` on supabase-kt exceptions is a debug dump (URL, headers); `error` is the
            // server's own text, which is what users should see.
            is PostgrestRestException -> if (e.code == "23505") UsernameTaken else Server(SafetyError.from(e.code)?.message ?: e.error)
            is RestException -> Server(e.description?.takeIf { it.isNotBlank() } ?: e.error)
            // An expired session that can't be refreshed: offline, or the server can't be reached.
            is HttpRequestException, is IOException, is TokenExpiredException -> Network
            else -> Server(e.message ?: str(R.string.something_went_wrong_2))
        }
    }
}

@Serializable
private data class IdRow(val id: String)

@Serializable
private data class NewProfile(
    val id: String,
    val username: String,
    @SerialName("full_name") val fullName: String,
)

class LiveAuthApi : AuthApi {
    private val client get() = Backend.client

    private suspend fun <T> mapped(block: suspend () -> T): T =
        try { block() } catch (e: Throwable) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            throw AuthApiError.from(e)
        }

    override suspend fun signIn(email: String, password: String) = mapped {
        client.auth.signInWith(Email) { this.email = email; this.password = password }
    }

    override suspend fun signUp(email: String, password: String): Boolean = mapped {
        client.auth.signUpWith(Email, redirectUrl = AUTH_CALLBACK_URL) { this.email = email; this.password = password }
        client.auth.currentSessionOrNull() != null
    }

    override suspend fun signInWithGoogle(idToken: String, nonce: String) = mapped {
        client.auth.signInWith(IDToken) {
            this.idToken = idToken
            this.provider = Google
            this.nonce = nonce
        }
    }

    override suspend fun sendPasswordReset(email: String) = mapped {
        client.auth.resetPasswordForEmail(email, redirectUrl = PASSWORD_RESET_URL)
    }

    override suspend fun verifyRecoveryCode(email: String, code: String) = mapped {
        client.auth.verifyEmailOtp(type = OtpType.Email.RECOVERY, email = email, token = code)
        Unit
    }

    override suspend fun updatePassword(password: String) = mapped {
        client.auth.updateUser { this.password = password }
        Unit
    }

    override suspend fun isUsernameTaken(username: String): Boolean = mapped {
        client.from("profiles").select(Columns.list("id")) {
            filter { eq("username", username) }
            limit(1)
        }.decodeList<IdRow>().isNotEmpty()
    }

    override suspend fun createProfile(userId: String, username: String, fullName: String) = mapped {
        client.from("profiles").insert(NewProfile(userId, username, fullName))
        Unit
    }
}
