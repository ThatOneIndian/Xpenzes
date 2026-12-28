package com.hoshizora.xpenzes.feature.safety

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.systemBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.PRIVACY_POLICY_URL
import com.hoshizora.xpenzes.core.TERMS_URL
import com.hoshizora.xpenzes.core.l10n.str
import com.hoshizora.xpenzes.feature.auth.SessionViewModel
import com.hoshizora.xpenzes.feature.paylinks.PayLinkActions
import com.hoshizora.xpenzes.ui.components.LinkButton
import com.hoshizora.xpenzes.ui.components.MessageText
import com.hoshizora.xpenzes.ui.components.PrimaryButton
import com.hoshizora.xpenzes.ui.components.ScreenTitle
import com.hoshizora.xpenzes.ui.theme.XpenzesColors
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/** Raise it when the terms change so much that everyone has to agree again (rule 19). */
const val TERMS_VERSION = 1

enum class TermsState { Checking, Needed, Accepted }

/** Whether an account accepted the current terms (rules 16-18). [readCache] / [writeCache] keep it on the device, per account. */
class TermsGate(
    private val api: SafetyApi,
    private val readCache: (userId: String) -> Int,
    private val writeCache: (userId: String, version: Int) -> Unit,
    private val timeoutMs: Long = 5_000,
) {
    fun known(userId: String): Boolean = readCache(userId) >= TERMS_VERSION

    suspend fun check(userId: String): TermsState {
        if (known(userId)) return TermsState.Accepted
        val accepted = try {
            // A pair, so that "none accepted" and "no answer in time" stay apart.
            withTimeoutOrNull(timeoutMs) { true to api.acceptedTerms(userId) }
        } catch (e: Throwable) {
            if (e is CancellationException) throw e
            null
        } ?: return TermsState.Accepted // couldn't ask: let them in, ask again at the next start
        if ((accepted.second ?: 0) < TERMS_VERSION) return TermsState.Needed
        writeCache(userId, TERMS_VERSION)
        return TermsState.Accepted
    }

    suspend fun accept(userId: String) {
        api.acceptTerms(TERMS_VERSION)
        writeCache(userId, TERMS_VERSION)
    }
}

@Composable
fun TermsScreen(session: SessionViewModel) {
    var saving by remember { mutableStateOf(false) }
    var failed by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    Column(
        verticalArrangement = Arrangement.spacedBy(16.dp),
        modifier = Modifier.fillMaxSize().systemBarsPadding().verticalScroll(rememberScrollState()).padding(24.dp).testTag("terms_screen"),
    ) {
        ScreenTitle(str(R.string.before_you_continue))
        Text(str(R.string.xpenzes_is_for_sharing_costs_with_people_you_know_to_use_it), color = XpenzesColors.text)
        listOf(
            R.string.be_respectful_no_harassment_threats_hate_speech_or_sexual_co, R.string.only_post_text_and_photos_you_have_the_right_to_share,
            R.string.you_can_report_content_and_block_people_at_any_time, R.string.we_remove_content_that_breaks_the_rules_and_can_suspend_acco,
        ).forEach { rule ->
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Text("•", color = XpenzesColors.accent)
                Text(str(rule), color = XpenzesColors.text)
            }
        }
        Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.fillMaxWidth()) {
            LinkButton(str(R.string.terms_of_use), "terms_link", { PayLinkActions.open(context, TERMS_URL) })
            LinkButton(str(R.string.privacy_policy), "terms_privacy_link", { PayLinkActions.open(context, PRIVACY_POLICY_URL) })
        }
        if (failed) MessageText(str(R.string.couldnt_save_your_choice_check_your_connection_and_try_again), isError = true, tag = "terms_error")
        PrimaryButton(str(R.string.agree_and_continue), "terms_agree_button", {
            saving = true
            failed = false
            scope.launch {
                failed = !session.acceptTerms()
                saving = false
            }
        }, isLoading = saving)
        Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.fillMaxWidth()) {
            LinkButton(str(R.string.sign_out), "terms_sign_out_button", session::signOut)
        }
    }
}
