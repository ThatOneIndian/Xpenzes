package com.hoshizora.xpenzes.feature.auth

import android.content.Context
import androidx.credentials.CredentialManager
import androidx.credentials.CustomCredential
import androidx.credentials.GetCredentialRequest
import androidx.credentials.exceptions.GetCredentialCancellationException
import androidx.credentials.exceptions.GetCredentialException
import androidx.credentials.exceptions.NoCredentialException
import com.google.android.libraries.identity.googleid.GetSignInWithGoogleOption
import com.google.android.libraries.identity.googleid.GoogleIdTokenCredential
import com.hoshizora.xpenzes.BuildConfig
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import java.security.MessageDigest
import java.security.SecureRandom
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str

/** Pure helpers for native third-party sign-in (specs/auth.md rule 4). */
object SocialAuth {
    private const val CHARSET = "0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._"
    private val random = SecureRandom()

    /**
     * A random nonce. Google gets its SHA-256 (embedded in the ID token); Supabase gets the raw
     * value and checks the hashes match, so a stolen token can't be replayed.
     */
    fun makeNonce(length: Int = 32): String =
        buildString(length) { repeat(length) { append(CHARSET[random.nextInt(CHARSET.length)]) } }

    fun sha256(input: String): String =
        MessageDigest.getInstance("SHA-256").digest(input.toByteArray()).joinToString("") { "%02x".format(it) }

    /** The name to pre-fill on Create account, from the provider's user metadata. */
    fun profileName(metadata: JsonObject?): String {
        for (key in listOf("full_name", "name")) {
            val value = (metadata?.get(key) as? JsonPrimitive)?.takeIf { it.isString }?.content?.trim()
            if (!value.isNullOrEmpty()) return value
        }
        return ""
    }
}

/** Shown when the Google sheet fails for a reason other than the user cancelling. */
class GoogleSignInFailure(message: String) : Exception(message)

/**
 * Opens Google's account sheet via Credential Manager and returns the ID token, or null when
 * the user cancels. Needs an Activity context.
 */
suspend fun fetchGoogleIdToken(context: Context, hashedNonce: String): String? {
    val option = GetSignInWithGoogleOption.Builder(BuildConfig.GOOGLE_WEB_CLIENT_ID)
        .setNonce(hashedNonce)
        .build()
    val request = GetCredentialRequest.Builder().addCredentialOption(option).build()
    return try {
        val credential = CredentialManager.create(context).getCredential(context, request).credential
        if (credential is CustomCredential && credential.type == GoogleIdTokenCredential.TYPE_GOOGLE_ID_TOKEN_CREDENTIAL) {
            GoogleIdTokenCredential.createFrom(credential.data).idToken
        } else {
            throw GoogleSignInFailure(str(R.string.google_sign_in_failed_please_try_again))
        }
    } catch (_: GetCredentialCancellationException) {
        null
    } catch (_: NoCredentialException) {
        throw GoogleSignInFailure(str(R.string.no_google_account_is_available_on_this_device))
    } catch (_: GetCredentialException) {
        throw GoogleSignInFailure(str(R.string.google_sign_in_failed_please_try_again))
    }
}
