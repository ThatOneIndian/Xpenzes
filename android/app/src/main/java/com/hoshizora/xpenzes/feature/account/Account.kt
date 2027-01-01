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
import com.hoshizora.xpenzes.core.AppAppearance
import com.hoshizora.xpenzes.core.AppearanceStore
import com.hoshizora.xpenzes.core.Backend
import com.hoshizora.xpenzes.core.PRIVACY_POLICY_URL
import com.hoshizora.xpenzes.core.TERMS_URL
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.feature.auth.AuthApiError
import com.hoshizora.xpenzes.feature.auth.AuthValidation
import com.hoshizora.xpenzes.feature.auth.SessionViewModel
import com.hoshizora.xpenzes.feature.balances.PrefsViewModel
import com.hoshizora.xpenzes.feature.paylinks.PayLinkActions
import com.hoshizora.xpenzes.feature.paylinks.PayMethodsScreen
import com.hoshizora.xpenzes.ui.components.PrimaryButton
import com.hoshizora.xpenzes.ui.components.XTextField
import com.hoshizora.xpenzes.ui.theme.DisplayFont
import com.hoshizora.xpenzes.ui.theme.Radii
import com.hoshizora.xpenzes.ui.theme.XpenzesColors
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.auth.exception.AuthErrorCode
import io.github.jan.supabase.auth.exception.AuthRestException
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
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.AppLanguage
import com.hoshizora.xpenzes.core.l10n.LanguageStore
import com.hoshizora.xpenzes.core.l10n.str

/** specs/account.md */
object AccountLogic {
    const val MIN_PASSWORD_LENGTH = 8

    /** Rule 3, in order (re-authenticating is the last check, on the server). */
    fun passwordProblem(current: String, new: String, confirmation: String): Pair<String, String>? = when {
        current.isEmpty() -> str(R.string.missing_password) to str(R.string.enter_your_current_password)
        new.length < MIN_PASSWORD_LENGTH -> str(R.string.too_short) to str(R.string.your_new_password_needs_at_least_n_characters, MIN_PASSWORD_LENGTH)
        new != confirmation -> str(R.string.passwords_dont_match) to str(R.string.the_new_password_and_confirmation_must_be_the_same)
        new == current -> str(R.string.same_password) to str(R.string.choose_a_password_thats_different_from_your_current_one)
        else -> null
    }

    /** Rule 3: the server refused the password, as opposed to being offline or rate-limited. */
    fun isWrongPassword(e: Throwable): Boolean = e is AuthRestException && e.errorCode == AuthErrorCode.InvalidCredentials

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

    fun hasPasswordLogin(): Boolean = logins().let { (providers, identities) -> AccountLogic.hasPasswordLogin(providers, identities) }

    fun hasAppleLogin(): Boolean = logins().let { (providers, identities) -> "apple" in providers || "apple" in identities }

    /** The providers in the account's metadata, and those of its identities. */
    private fun logins(): Pair<List<String>, List<String>> {
        val user = Backend.client.auth.currentUserOrNull() ?: return emptyList<String>() to emptyList()
        val meta = user.appMetadata
        val providers = meta?.get("providers")?.jsonArray?.map { it.jsonPrimitive.content }
            ?: listOfNotNull(meta?.get("provider")?.jsonPrimitive?.content)
        return providers to user.identities.orEmpty().map { it.provider }
    }

    suspend fun profile(id: String): Profile =
        Backend.client.from("profiles").select(Columns.list("full_name", "username")) { filter { eq("id", id) } }.decodeSingle()

    suspend fun usernameTaken(username: String, by: String): Boolean =
        Backend.client.from("profiles").select(Columns.list("id")) { filter { eq("username", username); neq("id", by) }; limit(1) }
            .decodeList<IdRow>().isNotEmpty()

    suspend fun saveProfile(id: String, fullName: String, username: String, email: String, currentEmail: String?) {
        // The account first: it can refuse the email address, and then nothing else should have changed.
        Backend.client.auth.updateUser {
            if (!email.equals(currentEmail, ignoreCase = true)) this.email = email
            data { put("full_name", fullName) }
        }
        Backend.client.from("profiles").update(ProfileUpdate(fullName, username)) { filter { eq("id", id) } }
        runCatching { Backend.client.auth.refreshCurrentSession() }
    }

    /** False if the current password is wrong; throws when it couldn't be checked. */
    suspend fun changePassword(email: String, current: String, new: String): Boolean {
        try { Backend.client.auth.signInWith(Email) { this.email = email; password = current } } catch (e: Throwable) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            if (AccountLogic.isWrongPassword(e)) return false
            throw e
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
        if (onBack != null) IconButton(onClick = onBack, modifier = Modifier.testTag("back_button")) { Icon(Icons.Filled.ArrowBack, str(R.string.back), tint = XpenzesColors.text) }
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
        confirmButton = { TextButton(onClick = { onDismiss(done) }) { Text(str(R.string.ok)) } }) }
}

@Composable
fun SettingsScreen(session: SessionViewModel, prefsVm: PrefsViewModel, onProfile: () -> Unit, onLanguage: () -> Unit, onChangePassword: () -> Unit, onDelete: () -> Unit,
                   onBlockedPeople: () -> Unit) {
    val userId by session.userId.collectAsStateWithLifecycle()
    val email by session.email.collectAsStateWithLifecycle()
    val prefs by prefsVm.prefs.collectAsStateWithLifecycle()
    var profile by remember { mutableStateOf<AccountApi.Profile?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var currencyOpen by remember { mutableStateOf(false) }
    var appearanceOpen by remember { mutableStateOf(false) }
    var showPayMethods by remember { mutableStateOf(false) }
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

    // specs/pay-links.md: Settings -> How to pay me (a screen inside Settings; fresh ViewModel per visit).
    if (showPayMethods) {
        androidx.activity.compose.BackHandler { showPayMethods = false }
        com.hoshizora.xpenzes.ui.ScreenViewModelScope { PayMethodsScreen(onBack = { showPayMethods = false }) }
        return
    }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).testTag("settings_screen")) {
        Header(str(R.string.settings), null)
        Column(verticalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.padding(20.dp)) {
            Column(Modifier.fillMaxWidth().background(XpenzesColors.surface, RoundedCornerShape(Radii.md)).padding(16.dp)) {
                Text(profile?.fullName ?: " ", color = XpenzesColors.text, fontWeight = FontWeight.SemiBold, style = MaterialTheme.typography.titleMedium)
                profile?.username?.let { Text("@$it", color = XpenzesColors.textMuted) }
                email?.let { Text(it, color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall) }
            }
            RowButton(str(R.string.edit_profile), "profile_button", onClick = onProfile)
            RowButton(str(R.string.how_to_pay_me), "pay_methods_button", onClick = { showPayMethods = true })
            RowButton(str(R.string.blocked_people), "blocked_people_button", onClick = onBlockedPeople)
            Text(str(R.string.preferences), color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(top = 8.dp))
            Box {
                Row(Modifier.fillMaxWidth().background(XpenzesColors.surface, RoundedCornerShape(Radii.md)).clickable { currencyOpen = true }
                    .padding(16.dp).testTag("home_currency_picker")) {
                    Text(str(R.string.home_currency), color = XpenzesColors.text, modifier = Modifier.weight(1f))
                    Text("${prefs.homeCurrency.symbol} ${prefs.homeCurrency.code}", color = XpenzesColors.accent)
                }
                DropdownMenu(modifier = Modifier.exposeTestTags(), expanded = currencyOpen, onDismissRequest = { currencyOpen = false }) {
                    Currency.entries.forEach { c ->
                        DropdownMenuItem(text = { Text("${c.symbol} ${c.code}") }, onClick = {
                            currencyOpen = false
                            val id = userId ?: return@DropdownMenuItem
                            // Rule 1: optimistic, rolled back by PrefsViewModel on failure.
                            scope.launch { runCatching { prefsVm.setHomeCurrency(c, id) }.onFailure { error = str(R.string.could_not_save_your_home_currency_please_try_again) } }
                        })
                    }
                }
            }
            // specs/localization.md rule 2: follow the phone, or pick a language here.
            Row(Modifier.fillMaxWidth().background(XpenzesColors.surface, RoundedCornerShape(Radii.md)).clickable(onClick = onLanguage)
                .padding(16.dp).testTag("language_picker")) {
                Text(str(R.string.language), color = XpenzesColors.text, modifier = Modifier.weight(1f))
                Text(LanguageStore.choice(context).nativeName ?: str(R.string.system_default), color = XpenzesColors.accent)
            }
            // specs/appearance.md rule 1.
            val activity = androidx.activity.compose.LocalActivity.current
            var appearance by remember { mutableStateOf(AppearanceStore.choice(context)) }
            Box {
                Row(Modifier.fillMaxWidth().background(XpenzesColors.surface, RoundedCornerShape(Radii.md)).clickable { appearanceOpen = true }
                    .padding(16.dp).testTag("appearance_picker")) {
                    Text(str(R.string.appearance), color = XpenzesColors.text, modifier = Modifier.weight(1f))
                    Text(appearanceLabel(appearance), color = XpenzesColors.accent)
                }
                DropdownMenu(modifier = Modifier.exposeTestTags(), expanded = appearanceOpen, onDismissRequest = { appearanceOpen = false }) {
                    AppAppearance.entries.forEach { option ->
                        DropdownMenuItem(text = { Text(appearanceLabel(option)) }, onClick = {
                            appearanceOpen = false
                            if (option != appearance && activity != null) {
                                appearance = option
                                AppearanceStore.select(activity, option)
                            }
                        })
                    }
                }
            }
            Text(str(R.string.sign_in_methods), color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(top = 8.dp))
            SignInMethods.rows(identities, SignInMethods.googleAvailable, appleAvailable = false).forEach { method ->
                Row(verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier.fillMaxWidth().background(XpenzesColors.surface, RoundedCornerShape(Radii.md))
                        .padding(horizontal = 16.dp, vertical = 6.dp).testTag("sign_in_method_${method.id}")) {
                    Text(method.title, color = XpenzesColors.text, modifier = Modifier.weight(1f))
                    Text(if (method.connected) str(R.string.connected) else str(R.string.not_set), color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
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
                        }) { Text(str(R.string.connect), color = XpenzesColors.accent) }
                        method.canDisconnect -> TextButton(modifier = Modifier.testTag("unlink_${method.id}_button"), onClick = { confirmDisconnect = method }) {
                            Text(str(R.string.disconnect), color = XpenzesColors.danger)
                        }
                        else -> Box(Modifier.height(48.dp))
                    }
                }
            }
            if (identities.none { it == "email" }) {
                Text(str(R.string.to_add_a_password_sign_out_and_use_forgot_password), color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall)
            }
            Text(str(R.string.security), color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(top = 8.dp))
            if (AccountApi.hasPasswordLogin()) RowButton(str(R.string.change_password), "change_password_button", onClick = onChangePassword)
            RowButton(str(R.string.delete_account), "delete_account_button", danger = true, onClick = onDelete)
            // Rule 9.
            Text(str(R.string.legal), color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(top = 8.dp))
            RowButton(str(R.string.privacy_policy), "privacy_policy_button", onClick = { PayLinkActions.open(context, PRIVACY_POLICY_URL) })
            RowButton(str(R.string.terms_of_use), "terms_of_use_button", onClick = { PayLinkActions.open(context, TERMS_URL) })
            RowButton(str(R.string.sign_out), "sign_out_button", danger = true, onClick = session::signOut)
        }
    }
    error?.let { AlertDialog(modifier = Modifier.exposeTestTags(), onDismissRequest = { error = null }, title = { Text(str(R.string.error)) }, text = { Text(it) },
        confirmButton = { TextButton(onClick = { error = null }) { Text(str(R.string.ok)) } }) }
    confirmDisconnect?.let { method ->
        AlertDialog(modifier = Modifier.exposeTestTags(), onDismissRequest = { confirmDisconnect = null },
            title = { Text(str(R.string.disconnect_n, method.title)) },
            text = { Text(str(R.string.you_wont_be_able_to_sign_in_with_n_any_more, method.title)) },
            confirmButton = { TextButton(onClick = { confirmDisconnect = null; runMethod(method) { SignInMethods.unlink(method.id) } }) {
                Text(str(R.string.disconnect), color = XpenzesColors.danger) } },
            dismissButton = { TextButton(onClick = { confirmDisconnect = null }) { Text(str(R.string.cancel)) } })
    }
}

private fun appearanceLabel(appearance: AppAppearance) = when (appearance) {
    AppAppearance.System -> str(R.string.system_default)
    AppAppearance.Light -> str(R.string.light)
    AppAppearance.Dark -> str(R.string.dark)
}

/** Settings › Language (specs/localization.md). Choosing recreates the app in that language. */
@Composable
fun LanguageScreen(onBack: () -> Unit) {
    val activity = androidx.activity.compose.LocalActivity.current ?: return
    val current = remember { LanguageStore.choice(activity) }
    Column(Modifier.fillMaxSize().testTag("language_screen")) {
        Header(str(R.string.language), onBack)
        Column(verticalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.padding(20.dp)) {
            (listOf(AppLanguage.System) + AppLanguage.shipped).forEach { option ->
                Row(Modifier.fillMaxWidth().background(XpenzesColors.surface, RoundedCornerShape(Radii.md))
                    .clickable {
                        if (option == current) return@clickable onBack()
                        // Rule 3: back on Settings, then the activity is recreated in the new language.
                        onBack()
                        LanguageStore.select(activity, option)
                    }
                    .padding(16.dp).testTag(option.testTag)) {
                    Text(option.nativeName ?: str(R.string.system_default), color = XpenzesColors.text, modifier = Modifier.weight(1f))
                    if (option == current) Text("✓", color = XpenzesColors.accent)
                }
            }
        }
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
        Header(str(R.string.profile), onBack)
        Column(verticalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.padding(20.dp)) {
            XTextField(name, { name = it }, str(R.string.full_name), "profile_name_field")
            XTextField(username, { username = it }, str(R.string.username), "profile_username_field")
            XTextField(email, { email = it }, str(R.string.email), "profile_email_field", keyboardType = KeyboardType.Email)
            PrimaryButton(str(R.string.save), "profile_save_button", {
                // Rule 2: all three required; username unique.
                val n = name.trim(); val u = AuthValidation.normalizedUsername(username); val m = email.trim().lowercase()
                if (n.isEmpty() || u.isEmpty() || m.isEmpty()) { alert = Triple(str(R.string.missing_fields), str(R.string.name_username_and_email_are_required), false); return@PrimaryButton }
                val id = userId ?: return@PrimaryButton
                saving = true
                scope.launch {
                    alert = try {
                        if (AccountApi.usernameTaken(u, id)) Triple(str(R.string.username_taken), str(R.string.this_username_is_already_taken_by_another_user), false)
                        else {
                            AccountApi.saveProfile(id, n, u, m, currentEmail)
                            Triple(str(R.string.saved), if (!m.equals(currentEmail, true)) str(R.string.check_your_new_email_address_to_confirm_the_change) else str(R.string.account_details_updated), true)
                        }
                    } catch (e: Throwable) {
                        if (e is kotlinx.coroutines.CancellationException) throw e
                        val err = AuthApiError.from(e)
                        Triple(if (err == AuthApiError.UsernameTaken) str(R.string.username_taken) else str(R.string.update_error), err.userMessage, false)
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
        Header(str(R.string.change_password), onBack)
        Column(verticalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.padding(20.dp)) {
            XTextField(current, { current = it }, str(R.string.current_password), "current_password_field", isPassword = true)
            XTextField(new, { new = it }, str(R.string.new_password_at_least_n_characters, AccountLogic.MIN_PASSWORD_LENGTH), "new_password_field", isPassword = true)
            XTextField(confirm, { confirm = it }, str(R.string.confirm_new_password), "confirm_password_field", isPassword = true)
            PrimaryButton(str(R.string.change_password), "change_password_submit", {
                AccountLogic.passwordProblem(current, new, confirm)?.let { (t, m) -> alert = Triple(t, m, false); return@PrimaryButton }
                val mail = email ?: return@PrimaryButton
                saving = true
                scope.launch {
                    alert = try {
                        if (AccountApi.changePassword(mail, current, new)) Triple(str(R.string.password_changed), str(R.string.your_password_has_been_updated), true)
                        else Triple(str(R.string.incorrect_password), str(R.string.your_current_password_is_incorrect), false)
                    } catch (e: Throwable) {
                        if (e is kotlinx.coroutines.CancellationException) throw e
                        Triple(str(R.string.couldnt_change_password), AuthApiError.from(e).userMessage, false)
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
    // Rule 10: there is no Apple sheet here, so the person is told how to finish at Apple.
    val hasApple = remember { AccountApi.hasAppleLogin() }
    var confirmation by remember { mutableStateOf("") }
    var deleting by remember { mutableStateOf(false) }
    var askFinal by remember { mutableStateOf(false) }
    var alert by remember { mutableStateOf<Triple<String, String, Boolean>?>(null) }
    val scope = rememberCoroutineScope()
    Column(Modifier.fillMaxSize().imePadding().verticalScroll(rememberScrollState()).testTag("delete_account_screen")) {
        Header(str(R.string.delete_account), onBack)
        Column(verticalArrangement = Arrangement.spacedBy(14.dp), modifier = Modifier.padding(20.dp)) {
            Text(str(R.string.this_cant_be_undone), fontFamily = DisplayFont, fontWeight = FontWeight.SemiBold, fontSize = 28.sp, color = XpenzesColors.text)
            Text(str(R.string.your_profile_chat_messages_photos_comments_and_notes_are_del),
                color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
            Text(if (hasPassword) str(R.string.enter_your_password_to_confirm) else str(R.string.type_n_to_confirm, email ?: str(R.string.your_email)), color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
            XTextField(confirmation, { confirmation = it }, if (hasPassword) str(R.string.password) else (email ?: str(R.string.email)), "delete_confirmation_field", isPassword = hasPassword)
            Button(
                onClick = {
                    if (confirmation.isEmpty()) alert = Triple(str(R.string.confirmation_needed), if (hasPassword) str(R.string.enter_your_password_to_continue) else str(R.string.type_your_email_to_continue), false)
                    else askFinal = true
                },
                enabled = !deleting,
                colors = ButtonDefaults.buttonColors(containerColor = XpenzesColors.danger),
                shape = RoundedCornerShape(Radii.md),
                modifier = Modifier.fillMaxWidth().height(52.dp).testTag("delete_account_submit"),
            ) { Text(if (deleting) str(R.string.deleting) else str(R.string.delete_my_account), fontWeight = FontWeight.SemiBold) }
        }
    }
    if (askFinal) AlertDialog(modifier = Modifier.exposeTestTags(), 
        onDismissRequest = { askFinal = false },
        title = { Text(str(R.string.delete_your_account)) }, text = { Text(str(R.string.this_is_permanent)) },
        confirmButton = { TextButton(onClick = {
            askFinal = false; deleting = true
            scope.launch {
                // Rule 5.
                alert = try {
                    when (AccountLogic.deleteOutcome(AccountApi.deleteAccount(confirmation))) {
                        AccountLogic.DeleteOutcome.DELETED -> { session.accountDeleted(hasApple); null }
                        AccountLogic.DeleteOutcome.WRONG_CONFIRMATION ->
                            if (hasPassword) Triple(str(R.string.incorrect_password), str(R.string.that_password_is_incorrect), false)
                            else Triple(str(R.string.email_doesnt_match), str(R.string.type_the_email_address_on_your_account_exactly), false)
                        AccountLogic.DeleteOutcome.TOO_MANY_ATTEMPTS -> Triple(str(R.string.too_many_attempts), str(R.string.please_wait_15_minutes_and_try_again), false)
                        AccountLogic.DeleteOutcome.UNKNOWN -> Triple(str(R.string.couldnt_delete_account), str(R.string.something_went_wrong_please_try_again), false)
                    }
                } catch (e: Throwable) {
                    if (e is kotlinx.coroutines.CancellationException) throw e
                    Triple(str(R.string.couldnt_delete_account), AuthApiError.from(e).userMessage, false)
                }
                deleting = false
            }
        }) { Text(str(R.string.delete_account), color = XpenzesColors.danger) } },
        dismissButton = { TextButton(onClick = { askFinal = false }) { Text(str(R.string.cancel)) } },
    )
    Notice(alert) { alert = null }
}
