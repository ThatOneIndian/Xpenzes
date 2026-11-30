package com.hoshizora.xpenzes.feature.account

import com.hoshizora.xpenzes.ui.components.exposeTestTags
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowBack
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.hoshizora.xpenzes.core.Backend
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.feature.auth.AuthApiError
import com.hoshizora.xpenzes.feature.auth.AuthValidation
import com.hoshizora.xpenzes.feature.auth.SessionViewModel
import com.hoshizora.xpenzes.feature.balances.PrefsViewModel
import com.hoshizora.xpenzes.ui.components.PrimaryButton
import com.hoshizora.xpenzes.ui.components.XTextField
import com.hoshizora.xpenzes.ui.theme.DisplayFont
import com.hoshizora.xpenzes.ui.theme.Radii
import com.hoshizora.xpenzes.ui.theme.XpenzesColors
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.auth.providers.builtin.Email
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.postgrest
import io.github.jan.supabase.postgrest.query.Columns
import kotlinx.coroutines.launch
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put

/** specs/account.md */
object AccountLogic {
    const val MIN_PASSWORD_LENGTH = 8

    /** Rule 3, in order (re-authenticating is the last check, on the server). */
    fun passwordProblem(current: String, new: String, confirmation: String): Pair<String, String>? = when {
        current.isEmpty() -> "Missing Password" to "Enter your current password."
        new.length < MIN_PASSWORD_LENGTH -> "Too Short" to "Your new password needs at least $MIN_PASSWORD_LENGTH characters."
        new != confirmation -> "Passwords Don't Match" to "The new password and confirmation must be the same."
        new == current -> "Same Password" to "Choose a password that's different from your current one."
        else -> null
    }

    enum class DeleteOutcome { DELETED, WRONG_CONFIRMATION, TOO_MANY_ATTEMPTS, UNKNOWN }
    fun deleteOutcome(result: String) = when (result) {
        "deleted" -> DeleteOutcome.DELETED; "wrong_confirmation" -> DeleteOutcome.WRONG_CONFIRMATION
        "too_many_attempts" -> DeleteOutcome.TOO_MANY_ATTEMPTS; else -> DeleteOutcome.UNKNOWN
    }

    /** True when the account can sign in with email + password (legacy hasPasswordLogin). */
    fun hasPasswordLogin(providers: List<String>, identityProviders: List<String>) = "email" in providers || "email" in identityProviders
}

object AccountApi {
    @Serializable data class Profile(@SerialName("full_name") val fullName: String? = null, val username: String? = null)
    @Serializable private data class IdRow(val id: String)
    @Serializable private data class ProfileUpdate(@SerialName("full_name") val fullName: String, val username: String)

    fun hasPasswordLogin(): Boolean {
        val user = Backend.client.auth.currentUserOrNull() ?: return false
        val meta = user.appMetadata
        val providers = meta?.get("providers")?.jsonArray?.map { it.jsonPrimitive.content }
            ?: listOfNotNull(meta?.get("provider")?.jsonPrimitive?.content)
        return AccountLogic.hasPasswordLogin(providers, user.identities.orEmpty().map { it.provider })
    }

    suspend fun profile(id: String): Profile =
        Backend.client.from("profiles").select(Columns.list("full_name", "username")) { filter { eq("id", id) } }.decodeSingle()

    suspend fun usernameTaken(username: String, by: String): Boolean =
        Backend.client.from("profiles").select(Columns.list("id")) { filter { eq("username", username); neq("id", by) }; limit(1) }
            .decodeList<IdRow>().isNotEmpty()

    suspend fun saveProfile(id: String, fullName: String, username: String, email: String, currentEmail: String?) {
        Backend.client.from("profiles").update(ProfileUpdate(fullName, username)) { filter { eq("id", id) } }
        Backend.client.auth.updateUser {
            if (!email.equals(currentEmail, ignoreCase = true)) this.email = email
            data { put("full_name", fullName) }
        }
        runCatching { Backend.client.auth.refreshCurrentSession() }
    }

    /** False if the current password is wrong. */
    suspend fun changePassword(email: String, current: String, new: String): Boolean {
        try { Backend.client.auth.signInWith(Email) { this.email = email; password = current } } catch (e: Throwable) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            return false
        }
        Backend.client.auth.updateUser { password = new }
        return true
    }

    suspend fun deleteAccount(confirmation: String): String =
        Backend.client.postgrest.rpc("delete_my_account", buildJsonObject { put("p_confirmation", confirmation) }).decodeAs()
}

@Composable
private fun Header(title: String, onBack: (() -> Unit)?) {
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().padding(4.dp)) {
        if (onBack != null) IconButton(onClick = onBack, modifier = Modifier.testTag("back_button")) { Icon(Icons.Filled.ArrowBack, "Back", tint = XpenzesColors.text) }
        Text(title, fontFamily = DisplayFont, fontWeight = FontWeight.SemiBold, fontSize = 28.sp, color = XpenzesColors.text,
            modifier = Modifier.padding(start = if (onBack == null) 16.dp else 0.dp))
    }
}

@Composable
private fun RowButton(text: String, tag: String, danger: Boolean = false, onClick: () -> Unit) =
    Text(text, color = if (danger) XpenzesColors.danger else XpenzesColors.text,
        modifier = Modifier.fillMaxWidth().background(XpenzesColors.surface, RoundedCornerShape(Radii.md)).clickable(onClick = onClick).padding(16.dp).testTag(tag))

@Composable
private fun Notice(alert: Triple<String, String, Boolean>?, onDismiss: (done: Boolean) -> Unit) {
    alert?.let { (t, m, done) -> AlertDialog(modifier = Modifier.exposeTestTags(), onDismissRequest = { onDismiss(done) }, title = { Text(t) }, text = { Text(m) },
        confirmButton = { TextButton(onClick = { onDismiss(done) }) { Text("OK") } }) }
}

@Composable
fun SettingsScreen(session: SessionViewModel, prefsVm: PrefsViewModel, onProfile: () -> Unit, onChangePassword: () -> Unit, onDelete: () -> Unit) {
    val userId by session.userId.collectAsStateWithLifecycle()
    val email by session.email.collectAsStateWithLifecycle()
    val prefs by prefsVm.prefs.collectAsStateWithLifecycle()
    var profile by remember { mutableStateOf<AccountApi.Profile?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var currencyOpen by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(userId) { userId?.let { profile = runCatching { AccountApi.profile(it) }.getOrNull() } }
    // Rule 7: sign-in methods, refreshed after every connect / disconnect.
    var identities by remember(userId) { mutableStateOf(SignInMethods.identityProviders()) }
    var busyMethod by remember { mutableStateOf<String?>(null) }
    var confirmDisconnect by remember { mutableStateOf<SignInMethods.Method?>(null) }
    val context = androidx.compose.ui.platform.LocalContext.current
    fun runMethod(method: SignInMethods.Method, action: suspend () -> Unit) {
        if (busyMethod != null) return
        busyMethod = method.id
        scope.launch {
            try {
                action()
            } catch (e: Throwable) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                error = SignInMethods.errorMessage(e, method.title)
            } finally {
                identities = SignInMethods.identityProviders()
                busyMethod = null
            }
        }
    }

    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).testTag("settings_screen")) {
        Header("Settings", null)
        Column(verticalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.padding(20.dp)) {
            Column(Modifier.fillMaxWidth().background(XpenzesColors.surface, RoundedCornerShape(Radii.md)).padding(16.dp)) {
                Text(profile?.fullName ?: " ", color = XpenzesColors.text, fontWeight = FontWeight.SemiBold, style = MaterialTheme.typography.titleMedium)
                profile?.username?.let { Text("@$it", color = XpenzesColors.textMuted) }
                email?.let { Text(it, color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall) }
            }
            RowButton("Edit profile", "profile_button", onClick = onProfile)
            Text("Preferences", color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(top = 8.dp))
            Box {
                Row(Modifier.fillMaxWidth().background(XpenzesColors.surface, RoundedCornerShape(Radii.md)).clickable { currencyOpen = true }
                    .padding(16.dp).testTag("home_currency_picker")) {
                    Text("Home currency", color = XpenzesColors.text, modifier = Modifier.weight(1f))
                    Text("${prefs.homeCurrency.symbol} ${prefs.homeCurrency.code}", color = XpenzesColors.accent)
                }
                DropdownMenu(modifier = Modifier.exposeTestTags(), expanded = currencyOpen, onDismissRequest = { currencyOpen = false }) {
                    Currency.entries.forEach { c ->
                        DropdownMenuItem(text = { Text("${c.symbol} ${c.code}") }, onClick = {
                            currencyOpen = false
                            val id = userId ?: return@DropdownMenuItem
                            // Rule 1: optimistic, rolled back by PrefsViewModel on failure.
                            scope.launch { runCatching { prefsVm.setHomeCurrency(c, id) }.onFailure { error = "Could not save your home currency. Please try again." } }
                        })
                    }
                }
            }
            Text("Sign-in methods", color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(top = 8.dp))
            SignInMethods.rows(identities, SignInMethods.googleAvailable, appleAvailable = false).forEach { method ->
                Row(verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier.fillMaxWidth().background(XpenzesColors.surface, RoundedCornerShape(Radii.md))
                        .padding(horizontal = 16.dp, vertical = 6.dp).testTag("sign_in_method_${method.id}")) {
                    Text(method.title, color = XpenzesColors.text, modifier = Modifier.weight(1f))
                    Text(if (method.connected) "Connected" else "Not set", color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
                    when {
                        busyMethod == method.id -> androidx.compose.material3.CircularProgressIndicator(
                            color = XpenzesColors.accent, strokeWidth = 2.dp, modifier = Modifier.padding(start = 12.dp).height(20.dp))
                        method.canConnect -> TextButton(modifier = Modifier.testTag("link_${method.id}_button"), onClick = {
                            runMethod(method) {
                                val nonce = com.hoshizora.xpenzes.feature.auth.SocialAuth.makeNonce()
                                val token = com.hoshizora.xpenzes.feature.auth.fetchGoogleIdToken(
                                    context, com.hoshizora.xpenzes.feature.auth.SocialAuth.sha256(nonce)) ?: return@runMethod
                                SignInMethods.linkGoogle(token, nonce)
                            }
                        }) { Text("Connect", color = XpenzesColors.accent) }
                        method.canDisconnect -> TextButton(modifier = Modifier.testTag("unlink_${method.id}_button"), onClick = { confirmDisconnect = method }) {
                            Text("Disconnect", color = XpenzesColors.danger)
                        }
                        else -> Box(Modifier.height(48.dp))
                    }
                }
            }
            if (identities.none { it == "email" }) {
                Text("To add a password, sign out and use \u201CForgot password?\u201D.", color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall)
            }
            Text("Security", color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(top = 8.dp))
            if (AccountApi.hasPasswordLogin()) RowButton("Change password", "change_password_button", onClick = onChangePassword)
            RowButton("Delete account", "delete_account_button", danger = true, onClick = onDelete)
            RowButton("Sign out", "sign_out_button", danger = true, onClick = session::signOut)
        }
    }
    error?.let { AlertDialog(modifier = Modifier.exposeTestTags(), onDismissRequest = { error = null }, title = { Text("Error") }, text = { Text(it) },
        confirmButton = { TextButton(onClick = { error = null }) { Text("OK") } }) }
    confirmDisconnect?.let { method ->
        AlertDialog(modifier = Modifier.exposeTestTags(), onDismissRequest = { confirmDisconnect = null },
            title = { Text("Disconnect ${method.title}?") },
            text = { Text("You won't be able to sign in with ${method.title} any more.") },
            confirmButton = { TextButton(onClick = { confirmDisconnect = null; runMethod(method) { SignInMethods.unlink(method.id) } }) {
                Text("Disconnect", color = XpenzesColors.danger) } },
            dismissButton = { TextButton(onClick = { confirmDisconnect = null }) { Text("Cancel") } })
    }
}

@Composable
fun ProfileScreen(session: SessionViewModel, onBack: () -> Unit) {
    val userId by session.userId.collectAsStateWithLifecycle()
    val currentEmail by session.email.collectAsStateWithLifecycle()
    var name by remember { mutableStateOf("") }
    var username by remember { mutableStateOf("") }
    var email by remember { mutableStateOf("") }
    var saving by remember { mutableStateOf(false) }
    var alert by remember { mutableStateOf<Triple<String, String, Boolean>?>(null) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(userId) {
        val id = userId ?: return@LaunchedEffect
        runCatching { AccountApi.profile(id) }.onSuccess { name = it.fullName.orEmpty(); username = it.username.orEmpty(); email = currentEmail.orEmpty() }
    }
    Column(Modifier.fillMaxSize().imePadding().testTag("profile_screen")) {
        Header("Profile", onBack)
        Column(verticalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.padding(20.dp)) {
            XTextField(name, { name = it }, "Full name", "profile_name_field")
            XTextField(username, { username = it }, "Username", "profile_username_field")
            XTextField(email, { email = it }, "Email", "profile_email_field", keyboardType = KeyboardType.Email)
            PrimaryButton("Save", "profile_save_button", {
                // Rule 2: all three required; username unique.
                val n = name.trim(); val u = AuthValidation.normalizedUsername(username); val m = email.trim().lowercase()
                if (n.isEmpty() || u.isEmpty() || m.isEmpty()) { alert = Triple("Missing Fields", "Name, username and email are required.", false); return@PrimaryButton }
                val id = userId ?: return@PrimaryButton
                saving = true
                scope.launch {
                    alert = try {
                        if (AccountApi.usernameTaken(u, id)) Triple("Username Taken", "This username is already taken by another user.", false)
                        else {
                            AccountApi.saveProfile(id, n, u, m, currentEmail)
                            Triple("Saved", if (!m.equals(currentEmail, true)) "Check your new email address to confirm the change." else "Account details updated.", true)
                        }
                    } catch (e: Throwable) {
                        if (e is kotlinx.coroutines.CancellationException) throw e
                        val err = AuthApiError.from(e)
                        Triple(if (err == AuthApiError.UsernameTaken) "Username Taken" else "Update Error", err.userMessage, false)
                    }
                    saving = false
                }
            }, isLoading = saving)
        }
    }
    Notice(alert) { done -> alert = null; if (done) onBack() }
}

@Composable
fun ChangePasswordScreen(session: SessionViewModel, onBack: () -> Unit) {
    val email by session.email.collectAsStateWithLifecycle()
    var current by remember { mutableStateOf("") }
    var new by remember { mutableStateOf("") }
    var confirm by remember { mutableStateOf("") }
    var saving by remember { mutableStateOf(false) }
    var alert by remember { mutableStateOf<Triple<String, String, Boolean>?>(null) }
    val scope = rememberCoroutineScope()
    Column(Modifier.fillMaxSize().imePadding().testTag("change_password_screen")) {
        Header("Change password", onBack)
        Column(verticalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.padding(20.dp)) {
            XTextField(current, { current = it }, "Current password", "current_password_field", isPassword = true)
            XTextField(new, { new = it }, "New password (at least ${AccountLogic.MIN_PASSWORD_LENGTH} characters)", "new_password_field", isPassword = true)
            XTextField(confirm, { confirm = it }, "Confirm new password", "confirm_password_field", isPassword = true)
            PrimaryButton("Change password", "change_password_submit", {
                AccountLogic.passwordProblem(current, new, confirm)?.let { (t, m) -> alert = Triple(t, m, false); return@PrimaryButton }
                val mail = email ?: return@PrimaryButton
                saving = true
                scope.launch {
                    alert = try {
                        if (AccountApi.changePassword(mail, current, new)) Triple("Password Changed", "Your password has been updated.", true)
                        else Triple("Incorrect Password", "Your current password is incorrect.", false)
                    } catch (e: Throwable) {
                        if (e is kotlinx.coroutines.CancellationException) throw e
                        Triple("Couldn't Change Password", AuthApiError.from(e).userMessage, false)
                    }
                    saving = false
                }
            }, isLoading = saving)
        }
    }
    Notice(alert) { done -> alert = null; if (done) onBack() }
}

@Composable
fun DeleteAccountScreen(session: SessionViewModel, onBack: () -> Unit) {
    val email by session.email.collectAsStateWithLifecycle()
    val hasPassword = remember { AccountApi.hasPasswordLogin() }
    var confirmation by remember { mutableStateOf("") }
    var deleting by remember { mutableStateOf(false) }
    var askFinal by remember { mutableStateOf(false) }
    var alert by remember { mutableStateOf<Triple<String, String, Boolean>?>(null) }
    val scope = rememberCoroutineScope()
    Column(Modifier.fillMaxSize().imePadding().verticalScroll(rememberScrollState()).testTag("delete_account_screen")) {
        Header("Delete account", onBack)
        Column(verticalArrangement = Arrangement.spacedBy(14.dp), modifier = Modifier.padding(20.dp)) {
            Text("This can't be undone", fontFamily = DisplayFont, fontWeight = FontWeight.SemiBold, fontSize = 28.sp, color = XpenzesColors.text)
            Text("Your profile is anonymized and stays in your groups as \"Deleted user\" so their balances stay complete. Your friendships end, groups with nobody else left are deleted, and groups you own pass to their longest-standing member.",
                color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
            Text(if (hasPassword) "Enter your password to confirm" else "Type ${email ?: "your email"} to confirm", color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
            XTextField(confirmation, { confirmation = it }, if (hasPassword) "Password" else (email ?: "Email"), "delete_confirmation_field", isPassword = hasPassword)
            Button(
                onClick = {
                    if (confirmation.isEmpty()) alert = Triple("Confirmation Needed", if (hasPassword) "Enter your password to continue." else "Type your email to continue.", false)
                    else askFinal = true
                },
                enabled = !deleting,
                colors = ButtonDefaults.buttonColors(containerColor = XpenzesColors.danger),
                shape = RoundedCornerShape(Radii.md),
                modifier = Modifier.fillMaxWidth().height(52.dp).testTag("delete_account_submit"),
            ) { Text(if (deleting) "Deleting…" else "Delete my account", fontWeight = FontWeight.SemiBold) }
        }
    }
    if (askFinal) AlertDialog(modifier = Modifier.exposeTestTags(), 
        onDismissRequest = { askFinal = false },
        title = { Text("Delete your account?") }, text = { Text("This is permanent.") },
        confirmButton = { TextButton(onClick = {
            askFinal = false; deleting = true
            scope.launch {
                // Rule 5.
                alert = try {
                    when (AccountLogic.deleteOutcome(AccountApi.deleteAccount(confirmation))) {
                        AccountLogic.DeleteOutcome.DELETED -> { session.accountDeleted(); null }
                        AccountLogic.DeleteOutcome.WRONG_CONFIRMATION ->
                            if (hasPassword) Triple("Incorrect Password", "That password is incorrect.", false)
                            else Triple("Email Doesn't Match", "Type the email address on your account exactly.", false)
                        AccountLogic.DeleteOutcome.TOO_MANY_ATTEMPTS -> Triple("Too Many Attempts", "Please wait 15 minutes and try again.", false)
                        AccountLogic.DeleteOutcome.UNKNOWN -> Triple("Couldn't Delete Account", "Something went wrong. Please try again.", false)
                    }
                } catch (e: Throwable) {
                    if (e is kotlinx.coroutines.CancellationException) throw e
                    Triple("Couldn't Delete Account", AuthApiError.from(e).userMessage, false)
                }
                deleting = false
            }
        }) { Text("Delete account", color = XpenzesColors.danger) } },
        dismissButton = { TextButton(onClick = { askFinal = false }) { Text("Cancel") } },
    )
    Notice(alert) { alert = null }
}
