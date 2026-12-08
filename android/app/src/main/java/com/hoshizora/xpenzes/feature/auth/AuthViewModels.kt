package com.hoshizora.xpenzes.feature.auth

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str

private suspend fun <T> attempt(block: suspend () -> T): Result<T> =
    try { Result.success(block()) } catch (e: Throwable) {
        if (e is kotlinx.coroutines.CancellationException) throw e
        Result.failure(AuthApiError.from(e))
    }

private val Throwable.userMessage get() = AuthApiError.from(this).userMessage

// Sign in / sign up

data class SignInUiState(
    val email: String = "",
    val password: String = "",
    val isSignUp: Boolean = false,
    val isLoading: Boolean = false,
    /** The Google sheet or token exchange is in progress (rule 4). */
    val isGoogleLoading: Boolean = false,
    val error: String? = null,
    val info: String? = null,
) {
    val isBusy get() = isLoading || isGoogleLoading
}

class SignInViewModel(private val api: AuthApi = LiveAuthApi()) : ViewModel() {
    private val _state = MutableStateFlow(SignInUiState())
    val state: StateFlow<SignInUiState> = _state.asStateFlow()

    fun onEmail(value: String) = _state.update { it.copy(email = value) }
    fun onPassword(value: String) = _state.update { it.copy(password = value) }
    fun toggleMode() = _state.update { it.copy(isSignUp = !it.isSignUp, error = null, info = null) }

    /**
     * `fetchIdToken` opens Google's sheet with the hashed nonce and returns the ID token, or null
     * if the user cancelled (no message then). Passed in because it needs the Activity.
     */
    fun signInWithGoogle(fetchIdToken: suspend (hashedNonce: String) -> String?) {
        if (_state.value.isBusy) return
        _state.update { it.copy(isGoogleLoading = true, error = null, info = null) }
        viewModelScope.launch {
            val nonce = SocialAuth.makeNonce()
            attempt {
                val idToken = fetchIdToken(SocialAuth.sha256(nonce)) ?: return@attempt
                api.signInWithGoogle(idToken, nonce)
            }
                .onSuccess { _state.update { it.copy(isGoogleLoading = false) } }
                .onFailure { e -> _state.update { it.copy(isGoogleLoading = false, error = e.userMessage) } }
        }
    }

    fun submit() {
        val s = _state.value
        if (s.isGoogleLoading) return
        val email = s.email.trim()
        if (email.isEmpty() || s.password.isEmpty()) {
            _state.update { it.copy(error = str(R.string.please_enter_both_email_and_password), info = null) }
            return
        }
        _state.update { it.copy(isLoading = true, error = null, info = null) }
        viewModelScope.launch {
            if (s.isSignUp) {
                attempt { api.signUp(email, s.password) }
                    .onSuccess { signedIn ->
                        _state.update {
                            if (signedIn) it.copy(isLoading = false)
                            else it.copy(isLoading = false, isSignUp = false,
                                info = str(R.string.check_your_email_to_confirm_your_account_then_sign_in))
                        }
                    }
                    .onFailure { e -> _state.update { it.copy(isLoading = false, error = e.userMessage) } }
            } else {
                // On success the SessionViewModel sees the new session and the gate moves on.
                attempt { api.signIn(email, s.password) }
                    .onSuccess { _state.update { it.copy(isLoading = false) } }
                    .onFailure { e -> _state.update { it.copy(isLoading = false, error = e.userMessage) } }
            }
        }
    }
}

// Forgot password

data class ForgotPasswordUiState(
    val email: String = "",
    val code: String = "",
    val isSending: Boolean = false,
    val isVerifying: Boolean = false,
    val sentTo: String? = null,
    val lastSentMillis: Long? = null,
    val error: String? = null,
) {
    val confirmation: String? get() = sentTo?.let { str(R.string.if_an_account_exists_for_n_weve_sent_a_code, it) }
}

class ForgotPasswordViewModel(
    initialEmail: String = "",
    private val api: AuthApi = LiveAuthApi(),
    private val clock: () -> Long = System::currentTimeMillis,
) : ViewModel() {
    private val _state = MutableStateFlow(ForgotPasswordUiState(email = initialEmail))
    val state: StateFlow<ForgotPasswordUiState> = _state.asStateFlow()

    fun onEmail(value: String) = _state.update { it.copy(email = value) }

    fun secondsUntilResend(): Int = ResendCooldown.secondsRemaining(_state.value.lastSentMillis, clock())

    fun onCode(value: String) = _state.update { it.copy(code = value) }

    /**
     * Rule 9.4: check the emailed code. [begin] enters recovery before the session arrives (so the
     * tabs never flash); [cancel] leaves it again if the code is rejected.
     */
    fun verify(begin: () -> Unit, cancel: () -> Unit) {
        val s = _state.value
        val email = s.sentTo ?: return
        if (s.isVerifying) return
        val code = AuthValidation.resetCode(s.code)
            ?: return _state.update { it.copy(error = str(R.string.enter_the_code_from_the_email)) }
        _state.update { it.copy(isVerifying = true, error = null) }
        begin()
        viewModelScope.launch {
            val error = attempt { api.verifyRecoveryCode(email, code) }.exceptionOrNull() as? AuthApiError
            if (error != null) cancel()
            _state.update {
                it.copy(
                    isVerifying = false,
                    error = when (error) {
                        null -> null
                        AuthApiError.RateLimited, AuthApiError.Network -> error.userMessage
                        else -> str(R.string.that_code_is_wrong_or_has_expired_check_the_email_or_send_a)
                    },
                )
            }
        }
    }

    fun send() {
        val email = _state.value.email.trim()
        if (!AuthValidation.isValidEmail(email)) {
            _state.update { it.copy(error = str(R.string.enter_a_valid_email_address)) }
            return
        }
        if (secondsUntilResend() > 0 || _state.value.isSending) return
        _state.update { it.copy(isSending = true, error = null) }
        viewModelScope.launch {
            val result = attempt { api.sendPasswordReset(email) }
            val error = result.exceptionOrNull() as? AuthApiError
            _state.update {
                when (error) {
                    // Only these two are shown; anything else gets the same confirmation, so the
                    // screen never reveals whether an account exists (rule 9.2).
                    AuthApiError.RateLimited, AuthApiError.Network ->
                        it.copy(isSending = false, error = error.userMessage)
                    else -> it.copy(isSending = false, sentTo = email, lastSentMillis = clock())
                }
            }
        }
    }
}

// Set new password

data class SetNewPasswordUiState(
    val password: String = "",
    val confirmation: String = "",
    val isSaving: Boolean = false,
    val error: String? = null,
    val saved: Boolean = false,
)

class SetNewPasswordViewModel(private val api: AuthApi = LiveAuthApi()) : ViewModel() {
    private val _state = MutableStateFlow(SetNewPasswordUiState())
    val state: StateFlow<SetNewPasswordUiState> = _state.asStateFlow()

    fun onPassword(value: String) = _state.update { it.copy(password = value) }
    fun onConfirmation(value: String) = _state.update { it.copy(confirmation = value) }

    fun save() {
        val s = _state.value
        AuthValidation.newPasswordError(s.password, s.confirmation)?.let { msg ->
            _state.update { it.copy(error = msg) }
            return
        }
        _state.update { it.copy(isSaving = true, error = null) }
        viewModelScope.launch {
            attempt { api.updatePassword(s.password) }
                .onSuccess { _state.update { it.copy(isSaving = false, saved = true) } }
                .onFailure { e -> _state.update { it.copy(isSaving = false, error = e.userMessage) } }
        }
    }
}

// Create profile

data class CreateProfileUiState(
    val username: String = "",
    val fullName: String = "",
    val isSaving: Boolean = false,
    val error: String? = null,
    val created: Boolean = false,
)

class CreateProfileViewModel(
    private val userId: String,
    /** From the Google account (user metadata), pre-filled. */
    suggestedName: String = "",
    private val api: AuthApi = LiveAuthApi(),
) : ViewModel() {
    private val _state = MutableStateFlow(CreateProfileUiState(fullName = suggestedName))
    val state: StateFlow<CreateProfileUiState> = _state.asStateFlow()

    fun onUsername(value: String) = _state.update { it.copy(username = value) }
    fun onFullName(value: String) = _state.update { it.copy(fullName = value) }

    fun save() {
        val username = AuthValidation.normalizedUsername(_state.value.username)
        if (username.isEmpty()) {
            _state.update { it.copy(error = str(R.string.please_enter_a_username)) }
            return
        }
        val name = _state.value.fullName.trim().ifEmpty { username }
        _state.update { it.copy(isSaving = true, error = null) }
        viewModelScope.launch {
            attempt {
                if (api.isUsernameTaken(username)) throw AuthApiError.UsernameTaken
                api.createProfile(userId, username, name)
            }
                .onSuccess { _state.update { it.copy(isSaving = false, created = true) } }
                .onFailure { e -> _state.update { it.copy(isSaving = false, error = e.userMessage) } }
        }
    }
}
