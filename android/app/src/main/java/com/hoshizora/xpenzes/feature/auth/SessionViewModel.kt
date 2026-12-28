package com.hoshizora.xpenzes.feature.auth

import android.app.Application
import android.content.Context
import androidx.core.content.edit
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.hoshizora.xpenzes.core.Backend
import io.github.jan.supabase.auth.SignOutScope
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.auth.status.SessionStatus
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.query.Columns
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str
import com.hoshizora.xpenzes.feature.safety.SupabaseSafetyApi
import com.hoshizora.xpenzes.feature.safety.TermsGate
import com.hoshizora.xpenzes.feature.safety.TermsState
import com.hoshizora.xpenzes.feature.widget.BalanceWidget

/** App-wide auth state and the routing gate (specs/auth.md rules 1, 2, 6 and 9). Activity-scoped. */
class SessionViewModel(app: Application) : AndroidViewModel(app) {
    private val client = Backend.client
    private val prefs = app.getSharedPreferences("xpenzes_auth", Context.MODE_PRIVATE)

    private val profile = MutableStateFlow<ProfileState>(ProfileState.Unknown)
    private val recovery = MutableStateFlow(RecoveryState.NONE)
    private val terms = MutableStateFlow(TermsState.Checking)
    private val termsGate = TermsGate(SupabaseSafetyApi,
        readCache = { prefs.getInt(TERMS_ACCEPTED + it, 0) },
        writeCache = { id, version -> prefs.edit { putInt(TERMS_ACCEPTED + id, version) } })
    /** False until the startup check (killed-mid-recovery sign out) has finished. */
    private val ready = MutableStateFlow(false)

    private val _userId = MutableStateFlow<String?>(null)
    val userId: StateFlow<String?> = _userId.asStateFlow()
    private val _email = MutableStateFlow<String?>(null)
    val email: StateFlow<String?> = _email.asStateFlow()
    /** The Google account name, pre-filled on Create account. */
    var suggestedName: String = ""
        private set

    /** A message shown after the screen that caused it is gone (e.g. "Account Deleted"). */
    val notice = MutableStateFlow<Pair<String, String>?>(null)

    /** The server deleted the account: clear the local session only and say so on Sign in. */
    fun accountDeleted() {
        notice.value = str(R.string.account_deleted) to str(R.string.your_account_has_been_deleted_sorry_to_see_you_go)
        viewModelScope.launch {
            runCatching { client.auth.signOut(SignOutScope.LOCAL) }
            prefs.edit { remove(RECOVERY_PENDING) }
            recovery.value = RecoveryState.NONE
        }
    }

    /** Set by "Send a new link"; the sign-in screen opens Forgot password and clears it. */
    val wantsForgotPassword = MutableStateFlow(false)

    val route: StateFlow<AppRoute> =
        combine(client.auth.sessionStatus, profile, recovery, ready, terms) { status, profile, recovery, ready, terms ->
            AuthGate.route(
                initialized = ready && status !is SessionStatus.Initializing,
                hasSession = status is SessionStatus.Authenticated || status is SessionStatus.RefreshFailure,
                profile = profile,
                recovery = recovery,
                terms = terms,
            )
        }.stateIn(viewModelScope, SharingStarted.Eagerly, AppRoute.Loading)

    init {
        viewModelScope.launch {
            // Rule 9.5: killed before a new password was set -> don't stay signed in.
            if (prefs.getBoolean(RECOVERY_PENDING, false)) {
                prefs.edit { remove(RECOVERY_PENDING) }
                client.auth.awaitInitialization()
                runCatching { client.auth.signOut(SignOutScope.LOCAL) }
            }
            ready.value = true
            client.auth.sessionStatus.collect { status ->
                when (status) {
                    is SessionStatus.Authenticated -> {
                        suggestedName = SocialAuth.profileName(status.session.user?.userMetadata)
                        onSession(status.session.user?.id, status.session.user?.email)
                    }
                    is SessionStatus.NotAuthenticated -> {
                        BalanceWidget.clear(getApplication()) // specs/balance-widget.md rule 5
                        _userId.value = null
                        _email.value = null
                        profile.value = ProfileState.Unknown
                        terms.value = TermsState.Checking
                    }
                    is SessionStatus.RefreshFailure -> profile.value = AuthGate.profileAfterRefreshFailure(profile.value)
                    is SessionStatus.Initializing -> Unit
                }
            }
        }
    }

    private suspend fun onSession(id: String?, email: String?) {
        val changed = id != _userId.value
        _userId.value = id
        _email.value = email
        if (changed) checkTerms(id)
        if (id != null && (changed || profile.value == ProfileState.Unknown)) checkProfile()
    }

    /** specs/chat-safety.md rules 16-18. Beside the profile check, so it adds no wait of its own. */
    private fun checkTerms(id: String?) {
        terms.value = if (id != null && termsGate.known(id)) TermsState.Accepted else TermsState.Checking
        if (id == null || terms.value == TermsState.Accepted) return
        viewModelScope.launch {
            val state = termsGate.check(id)
            if (_userId.value == id) terms.value = state
        }
    }

    /** False when it couldn't be saved. */
    suspend fun acceptTerms(): Boolean {
        val id = _userId.value ?: return false
        return try {
            termsGate.accept(id)
            if (_userId.value == id) terms.value = TermsState.Accepted
            true
        } catch (e: Throwable) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            false
        }
    }

    fun retryProfile() {
        viewModelScope.launch {
            if (_userId.value != null) return@launch checkProfile()
            // After a refresh failure there's no user yet: refresh again. Success arrives as
            // Authenticated, which checks the profile.
            profile.value = ProfileState.Checking
            try {
                client.auth.refreshCurrentSession()
            } catch (e: Throwable) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                profile.value = ProfileState.Failed(AuthApiError.from(e).userMessage)
            }
        }
    }

    private suspend fun checkProfile() {
        val id = _userId.value ?: return
        val known = prefs.getString(KNOWN_PROFILE, null) == id
        profile.value = AuthGate.profileWhileChecking(known)
        profile.value = try {
            val rows = client.from("profiles").select(Columns.list("id")) {
                filter { eq("id", id) }
                limit(1)
            }.decodeList<IdOnly>()
            if (_userId.value != id) return
            rememberProfile(id.takeIf { rows.isNotEmpty() })
            if (rows.isEmpty()) ProfileState.Missing else ProfileState.Exists
        } catch (e: Throwable) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            AuthGate.profileAfterFailedCheck(known, AuthApiError.from(e).userMessage)
        }
    }

    private fun rememberProfile(id: String?) = prefs.edit { if (id != null) putString(KNOWN_PROFILE, id) else remove(KNOWN_PROFILE) }

    fun profileCreated() {
        rememberProfile(_userId.value)
        profile.value = ProfileState.Exists
    }

    // Deep links

    fun handleLink(url: String) {
        viewModelScope.launch {
            // Rule 9.10: a link that cold-starts the app waits for the startup check, which would
            // otherwise sign out the recovery session this link is about to create.
            ready.first { it }
            when (AuthLink.classify(url)) {
                AuthLink.RESET_PASSWORD -> {
                    val code = AuthLink.params(url)["code"]
                    if (AuthLink.hasError(url) || code == null) {
                        recovery.value = RecoveryState.INVALID_LINK
                        return@launch
                    }
                    // Enter recovery before the session arrives so the tabs never flash.
                    recovery.value = RecoveryState.ACTIVE
                    prefs.edit { putBoolean(RECOVERY_PENDING, true) }
                    try {
                        client.auth.exchangeCodeForSession(code)
                    } catch (e: Throwable) {
                        if (e is kotlinx.coroutines.CancellationException) throw e
                        // Expired, used, or opened on another device (no PKCE verifier here).
                        prefs.edit { remove(RECOVERY_PENDING) }
                        recovery.value = RecoveryState.INVALID_LINK
                    }
                }
                AuthLink.CALLBACK -> {
                    val code = AuthLink.params(url)["code"] ?: return@launch
                    runCatching { client.auth.exchangeCodeForSession(code) }
                }
                AuthLink.OTHER -> Unit
            }
        }
    }

    fun passwordUpdated() {
        prefs.edit { remove(RECOVERY_PENDING) }
        recovery.value = RecoveryState.NONE
    }

    /** Rule 9.4 (code): enter recovery before verifying, so the tabs never flash. */
    fun beginCodeRecovery() {
        recovery.value = RecoveryState.ACTIVE
        prefs.edit { putBoolean(RECOVERY_PENDING, true) }
    }

    /** The code was rejected: leave recovery again. */
    fun cancelCodeRecovery() {
        prefs.edit { remove(RECOVERY_PENDING) }
        recovery.value = RecoveryState.NONE
    }

    /**
     * "Send a new link" on the invalid-link screen. Rule 9.7: when still signed in there's no Sign
     * in screen to open Forgot password on.
     */
    fun requestNewResetLink() {
        recovery.value = RecoveryState.NONE
        if (_userId.value != null) {
            notice.value = str(R.string.youre_signed_in) to
                str(R.string.to_change_your_password_go_to_settings_change_password_to_re)
        } else {
            wantsForgotPassword.value = true
        }
    }

    // Sign out (rule 6)

    fun signOut() {
        viewModelScope.launch {
            // notifications.md P3: delete this device's push token while still signed in.
            com.hoshizora.xpenzes.feature.notifications.PushRegistry.unregister()
            // A tapped push must not carry over to the next user.
            com.hoshizora.xpenzes.feature.notifications.PushRouter.take()
            try {
                client.auth.signOut()
            } catch (e: Throwable) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                // Offline or server error: still clear the session on this device.
                runCatching { client.auth.signOut(SignOutScope.LOCAL) }
            }
            prefs.edit { remove(RECOVERY_PENDING) }
            recovery.value = RecoveryState.NONE
        }
    }

    @Serializable
    private data class IdOnly(val id: String)

    private companion object {
        const val RECOVERY_PENDING = "recovery_pending"
        /** The last account whose profile was found (rule 1.1). */
        const val KNOWN_PROFILE = "known_profile"
        /** + user id: the terms version that account accepted on this device. */
        const val TERMS_ACCEPTED = "terms_accepted_"
    }
}
