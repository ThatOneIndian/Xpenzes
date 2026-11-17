package com.hoshizora.xpenzes.feature.auth

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import com.hoshizora.xpenzes.ui.components.LinkButton
import com.hoshizora.xpenzes.ui.components.LogoMark
import com.hoshizora.xpenzes.ui.components.MessageText
import com.hoshizora.xpenzes.ui.components.PrimaryButton
import com.hoshizora.xpenzes.ui.components.ScreenTitle
import com.hoshizora.xpenzes.ui.components.XTextField
import com.hoshizora.xpenzes.ui.theme.XpenzesColors
import kotlinx.coroutines.delay

/** Scrollable, keyboard-aware column used by every auth screen. */
@Composable
private fun AuthColumn(tag: String, content: @Composable () -> Unit) {
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(12.dp),
        modifier = Modifier
            .fillMaxSize()
            .safeDrawingPadding()
            .imePadding()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 30.dp, vertical = 24.dp)
            .testTag(tag),
    ) { content() }
}

// Sign in / sign up, with Forgot password pushed on top.

@Composable
fun SignInFlow(session: SessionViewModel) {
    var showForgot by rememberSaveable { mutableStateOfBoolean(false) }
    val wantsForgot by session.wantsForgotPassword.collectAsStateWithLifecycle()
    val signIn: SignInViewModel = viewModel()
    val state by signIn.state.collectAsStateWithLifecycle()

    LaunchedEffect(wantsForgot) {
        if (wantsForgot) {
            session.wantsForgotPassword.value = false
            showForgot = true
        }
    }

    if (showForgot) {
        BackHandler { showForgot = false }
        ForgotPasswordScreen(initialEmail = state.email)
    } else {
        SignInScreen(signIn, state, onForgotPassword = { showForgot = true })
    }
}

@Composable
private fun SignInScreen(vm: SignInViewModel, state: SignInUiState, onForgotPassword: () -> Unit) {
    AuthColumn("sign_in_screen") {
        Spacer(Modifier.height(48.dp))
        LogoMark()
        ScreenTitle("Xpenzes", "split expenses, not friendships")
        Spacer(Modifier.height(16.dp))
        XTextField(state.email, vm::onEmail, "Email", "email_field", keyboardType = KeyboardType.Email)
        XTextField(state.password, vm::onPassword, "Password", "password_field", isPassword = true)
        state.error?.let { MessageText(it, isError = true) }
        state.info?.let { MessageText(it, isError = false) }
        PrimaryButton(
            title = if (state.isSignUp) "Create Account" else "Sign In",
            tag = if (state.isSignUp) "sign_up_button" else "sign_in_button",
            onClick = vm::submit,
            isLoading = state.isLoading,
        )
        LinkButton(
            if (state.isSignUp) "Already have an account? Sign In" else "Don't have an account? Sign Up",
            "auth_mode_toggle",
            vm::toggleMode,
        )
        if (!state.isSignUp) LinkButton("Forgot password?", "forgot_password_button", onForgotPassword)
        // Google sign-in is hidden until OAuth client IDs exist (specs/auth.md).
    }
}

@Composable
private fun ForgotPasswordScreen(initialEmail: String) {
    val vm: ForgotPasswordViewModel = viewModel { ForgotPasswordViewModel(initialEmail) }
    val state by vm.state.collectAsStateWithLifecycle()
    // Ticks once a second while the resend cooldown runs.
    var wait by remember { mutableIntStateOf(0) }
    LaunchedEffect(state.lastSentMillis) {
        do {
            wait = vm.secondsUntilResend()
            delay(1_000)
        } while (wait > 0)
    }

    AuthColumn("forgot_password_screen") {
        Spacer(Modifier.height(24.dp))
        ScreenTitle("Reset password", "We'll email you a link to set a new one.")
        Spacer(Modifier.height(16.dp))
        XTextField(state.email, vm::onEmail, "Email", "reset_email_field", keyboardType = KeyboardType.Email)
        state.error?.let { MessageText(it, isError = true) }
        val confirmation = state.confirmation
        if (confirmation != null) {
            MessageText(confirmation, isError = false, tag = "reset_confirmation")
            PrimaryButton(
                title = if (wait > 0) "Resend in ${wait}s" else "Resend",
                tag = "resend_reset_link_button",
                onClick = vm::send,
                isLoading = state.isSending,
                enabled = wait == 0,
            )
            Text("Open the link on this device.", color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall)
        } else {
            PrimaryButton("Send reset link", "send_reset_link_button", vm::send, isLoading = state.isSending)
        }
    }
}

// Set new password (opened from the reset link)

@Composable
fun SetNewPasswordScreen(session: SessionViewModel) {
    val vm: SetNewPasswordViewModel = viewModel()
    val state by vm.state.collectAsStateWithLifecycle()
    LaunchedEffect(state.saved) { if (state.saved) session.passwordUpdated() }

    AuthColumn("set_new_password_screen") {
        Spacer(Modifier.height(48.dp))
        ScreenTitle("New password", "Choose a new password for your account.")
        Spacer(Modifier.height(16.dp))
        XTextField(state.password, vm::onPassword, "New password", "new_password_field", isPassword = true)
        XTextField(state.confirmation, vm::onConfirmation, "Confirm new password", "confirm_password_field", isPassword = true)
        state.error?.let { MessageText(it, isError = true) }
        PrimaryButton("Save password", "save_password_button", vm::save, isLoading = state.isSaving)
    }
}

@Composable
fun ResetLinkInvalidScreen(session: SessionViewModel) {
    AuthColumn("reset_link_invalid_screen") {
        Spacer(Modifier.height(96.dp))
        Text("🔗", style = MaterialTheme.typography.displayMedium)
        ScreenTitle("Link expired", "This reset link is no longer valid. Request a new one on this device.")
        Spacer(Modifier.height(8.dp))
        PrimaryButton("Send a new link", "send_new_link_button", session::requestNewResetLink)
    }
}

// Create account (profile setup)

@Composable
fun CreateProfileScreen(session: SessionViewModel, userId: String) {
    val vm: CreateProfileViewModel = viewModel(key = userId) { CreateProfileViewModel(userId) }
    val state by vm.state.collectAsStateWithLifecycle()
    val email by session.email.collectAsStateWithLifecycle()
    LaunchedEffect(state.created) { if (state.created) session.profileCreated() }

    AuthColumn("create_profile_screen") {
        Spacer(Modifier.height(48.dp))
        ScreenTitle("Complete your profile", email)
        Spacer(Modifier.height(16.dp))
        XTextField(state.username, vm::onUsername, "Choose a username", "username_field")
        XTextField(state.fullName, vm::onFullName, "Full name", "full_name_field")
        state.error?.let { MessageText(it, isError = true) }
        PrimaryButton("Save profile", "create_profile_button", vm::save, isLoading = state.isSaving)
        LinkButton("Sign out", "sign_out_button", session::signOut)
    }
}

// Loading and errors

@Composable
fun LoadingScreen() {
    Box(contentAlignment = Alignment.Center, modifier = Modifier.fillMaxSize().testTag("loading_screen")) {
        CircularProgressIndicator(color = XpenzesColors.accent)
    }
}

@Composable
fun ProfileErrorScreen(session: SessionViewModel, message: String) {
    AuthColumn("profile_error_screen") {
        Spacer(Modifier.height(96.dp))
        MessageText(message, isError = true)
        PrimaryButton("Try again", "retry_button", session::retryProfile)
        LinkButton("Sign out", "sign_out_button", session::signOut)
    }
}

private fun mutableStateOfBoolean(value: Boolean) = androidx.compose.runtime.mutableStateOf(value)
